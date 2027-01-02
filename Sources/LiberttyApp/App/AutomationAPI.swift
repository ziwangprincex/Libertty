import Foundation
import LiberttyCore

/// The operations scripts may call. The CLI, Lua and JS plugins use the
/// same descriptions, argument checks and requests. Wire operations
/// absent here (takeover, shutdown, etc.) aren't available by name.
enum AutomationAPI {
    static let maxBytes = 16 << 20

    struct Usage: LocalizedError, CustomStringConvertible {
        var errorDescription: String? { description }
        let description: String
        init(_ message: String) { description = message }
    }

    /// A valid call that couldn't be completed. Lua returns nil and this
    /// message, whereas an invalid call raises a Lua error.
    struct Failure: LocalizedError {
        var errorDescription: String? { message }
        let message: String
        let code: Int32
        init(_ message: String, _ code: Int32 = CLI.ExitCode.failure) {
            self.message = message
            self.code = code
        }
    }

    enum Argument {
        case id, optionalID, text, optionalText, keys, flag(Bool), moveTarget
        case choice([String], required: Bool = false)
        case integer(ClosedRange<Int>, default: Int? = nil)

        var required: Bool {
            switch self {
            case .id, .text, .keys, .moveTarget, .choice(_, required: true), .integer(_, nil): true
            default: false
            }
        }

        static let movePattern = #"^(new-tab|new-window|tab:[1-9][0-9]*|beside:.+)$"#

        var schema: [String: Any] {
            switch self {
            case .id, .optionalID: ["type": "string", "minLength": 1]
            case .text, .optionalText: ["type": "string"]
            case .moveTarget: ["type": "string", "pattern": Self.movePattern]
            case .keys: ["type": "array", "items": ["type": "string", "minLength": 1] as [String: Any], "minItems": 1]
            case .flag(let value): ["type": "boolean", "default": value]
            case .choice(let values, true): ["type": "string", "enum": values]
            case .choice(let values, false): ["type": "string", "enum": values, "default": values[0]]
            case .integer(let range, let value):
                Self.integerSchema(range, value)
            }
        }

        private static func integerSchema(_ range: ClosedRange<Int>, _ value: Int?) -> [String: Any] {
            var schema: [String: Any] = ["type": "integer", "minimum": range.lowerBound, "maximum": range.upperBound]
            schema["default"] = value
            return schema
        }

        /// NSNumber bridges 0 and 1 to Bool, and booleans to Int. Check the
        /// underlying type for both JSON input and native Lua values.
        func problem(_ value: Any) -> String? {
            switch self {
            case .id, .optionalID:
                guard let s = value as? String, !s.isEmpty else { return "a nonempty ID" }
            case .text, .optionalText:
                guard value is String else { return "a string" }
            case .keys:
                guard let keys = value as? [String], !keys.isEmpty, keys.allSatisfy({ !$0.isEmpty }) else {
                    return "a nonempty list of key names"
                }
            case .flag:
                guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return "a boolean" }
            case .moveTarget:
                guard let to = value as? String, to.range(of: Self.movePattern, options: .regularExpression) != nil,
                      !to.hasPrefix("tab:") || Int(to.dropFirst(4)) != nil else {
                    return "new-tab, new-window, tab:N or beside:ID"
                }
            case .choice(let values, _):
                guard let s = value as? String, values.contains(s) else { return "one of " + values.joined(separator: ", ") }
            case .integer(let range, _):
                guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      let number = n as? Int, range.contains(number) else {
                    return "an integer from \(range.lowerBound) to \(range.upperBound)"
                }
            }
            return nil
        }
    }

    enum Access { case read, drive }

    enum Target: Equatable {
        case daemon(Wire.Kind)
        case script(String)
        case app(LayoutOperation)
        case resolve
    }

    struct Method {
        let name: String
        let target: Target
        let access: Access
        let summary: String
        let arguments: [String: Argument]
        let feature: String?
        let output: [String: String]

        init(_ name: String, _ target: Target, _ access: Access, _ summary: String,
             _ arguments: [String: Argument] = [:], feature: String? = nil, output: [String: String] = [:]) {
            self.name = name
            self.target = target
            self.access = access
            self.summary = summary
            self.arguments = arguments
            self.feature = feature
            self.output = output
        }

        /// Layout commands require an exact session ID. Only tabInspect is read-only.
        init(_ operation: LayoutOperation, _ summary: String, _ options: [String: Argument] = [:]) {
            var args = options
            args["id"] = .id
            self.init(operation.rawValue, .app(operation), operation == .tabInspect ? .read : .drive,
                      summary, args, output: operation.output)
        }

        /// Successful results may gain extra fields as liberttyd evolves.
        var description: [String: Any] {
            let input: [String: Any] = [
                "type": "object", "properties": arguments.mapValues(\.schema),
                "required": arguments.filter { $0.value.required }.keys.sorted(), "additionalProperties": false,
            ]
            var fields = output
            if target != .daemon(.list) { fields["ok"] = "boolean" }
            let result: [String: Any] = ["type": "object", "properties": fields.mapValues { ["type": $0] }]
            var entry: [String: Any] = ["name": name, "description": summary, "read_only": access == .read,
                                        "input_schema": input, "output_schema": result]
            if let feature { entry["feature"] = feature }
            if case .app(let operation) = target {
                entry["requires_app"] = !operation.editsSavedLayout
                if operation.editsSavedLayout { entry["requires_app_on_host"] = true }
                entry["supports_host"] = true
            }
            return entry
        }

        func validate(_ args: [String: Any]) throws {
            if let unknown = args.keys.first(where: { arguments[$0] == nil }) {
                throw Usage("\(name): unknown argument \(unknown)")
            }
            for (key, type) in arguments {
                guard let value = args[key] else {
                    if type.required { throw Usage("\(name): \(key) is required") }
                    continue
                }
                if let problem = type.problem(value) { throw Usage("\(name): \(key) must be \(problem)") }
            }
        }

        func call(_ args: [String: Any], address: DaemonAddress, client: String, deadline: Date? = nil) throws -> [String: Any] {
            try validate(args)
            switch target {
            case .resolve:
                guard let selector = args["target"] as? String else { throw Usage("targetResolve: target is required") }
                return ["ok": true, "id": try SessionTarget.resolve(selector, address: address)]
            case .app(let operation):
                return try operation.call(args, address: address, deadline: deadline)
            case .script(let operation):
                var request = args
                request["op"] = operation
                return try askDaemon(.script, args: request, address: address, client: client, deadline: deadline)
            case .daemon(let kind):
                return try askDaemon(kind, args: args, address: address, client: client, deadline: deadline)
            }
        }

        private func askDaemon(_ kind: Wire.Kind, args: [String: Any], address: DaemonAddress, client: String,
                               deadline: Date?) throws -> [String: Any] {
            let reply: DaemonClient.Reply
            let timeout = min(5, max(0.001, deadline?.timeIntervalSinceNow ?? 5))
            if kind == .wait, let feature {
                // Only the handshake has a short timeout. The answer can take
                // as long as the session itself, unless Lua has a deadline.
                guard let connection = address.connect() else { throw unreachable(address) }
                connection.setReceiveTimeout(timeout)
                connection.send(.hello, json: ["version": Wire.version, "client": client])
                guard let welcome = connection.receive(), welcome.kind == .welcome else { throw unreachable(address) }
                guard (welcome.json["features"] as? [String] ?? []).contains(feature) else {
                    throw Failure("this liberttyd only waits for the end; restart Libertty to update it")
                }
                connection.send(.wait, json: args)
                connection.setReceiveTimeout(deadline.map { max(0.001, $0.timeIntervalSinceNow) } ?? 0)
                guard let frame = connection.receive() else { throw Failure("liberttyd went away", CLI.ExitCode.unreachable) }
                reply = .answered(frame)
            } else if let feature {
                reply = DaemonClient.request(kind, json: args, needing: feature, timeout: timeout, address: address)
            } else {
                reply = DaemonClient.request(kind, json: args, timeout: timeout, address: address).map { .answered($0) } ?? .unanswered
            }
            switch reply {
            case .unanswered: throw unreachable(address)
            case .unsupported: throw Failure("this liberttyd can't \(name); restart Libertty to update it")
            case .answered(let frame):
                guard frame.kind == .result else { throw unreachable(address) }
                guard frame.payload.count <= maxBytes else { throw Failure("the answer is over \(maxBytes >> 20) MB") }
                let json = frame.json
                guard !json.isEmpty else { throw Failure("liberttyd sent an invalid reply") }
                if json["ok"] as? Bool == false {
                    let message = json["error"] as? String ?? "failed"
                    throw Failure(message, CLI.isMissing(message) ? CLI.ExitCode.notFound : CLI.ExitCode.failure)
                }
                return json
            }
        }

        private func unreachable(_ address: DaemonAddress) -> Failure {
            Failure(address.isRemote ? "can't reach liberttyd on \(address.host)" : "liberttyd isn't running or didn't answer",
                    CLI.ExitCode.unreachable)
        }
    }

    private static let directions = ["right", "left", "down", "up"]

    static let methods = [
        Method("list", .daemon(.list), .read, "List sessions in creation order.", output: ["sessions": "array"]),
        Method("targetResolve", .resolve, .read, "Resolve a session ID, abbreviation, label, @label or #number.",
               ["target": .id], output: ["id": "string"]),
        Method("capture", .daemon(.capture), .read, "Read a session's screen and optionally its history.",
               ["id": .id, "scrollback": .flag(false), "format": .choice(["plain", "ansi", "html"]),
                "trim": .flag(true), "unwrap": .flag(true)], output: ["text": "string", "format": "string"]),
        Method("send", .daemon(.send), .drive, "Send text literally, including any newlines.", ["id": .id, "text": .text]),
        Method("sendKey", .daemon(.sendKey), .drive, "Press keys in order, such as ctrl+c or enter.",
               ["id": .id, "keys": .keys], feature: "sendKey"),
        Method("kill", .daemon(.kill), .drive, "End a session's program.", ["id": .id]),
        Method("rename", .daemon(.rename), .drive, "Name a session. An empty label clears the name.",
               ["id": .id, "label": .text], feature: "label", output: ["label": "string"]),
        Method("listPorts", .daemon(.listPorts), .read, "List listening TCP ports for one session or all sessions.",
               ["id": .optionalID], feature: "ports", output: ["sessions": "array"]),
        Method("info", .daemon(.info), .read, "Inspect liberttyd and its supported features.", feature: "admin",
               output: ["pid": "integer", "version": "integer", "build": "string", "features": "array",
                        "sessions": "integer", "clients": "integer", "shown": "integer", "started": "number", "socket": "string"]),
        Method("clients", .daemon(.clients), .read, "List other clients connected to liberttyd.",
               feature: "admin", output: ["clients": "array"]),
        Method("wait", .daemon(.wait), .read, "Wait for exit, a prompt, or idleMs of quiet. Returns reached or an exit status.",
               ["id": .id, "until": .choice(["exit", "prompt", "idle"]), "idleMs": .integer(1...86_400_000, default: 1000)],
               feature: "waitUntil", output: ["status": "integer", "reached": "string", "ended": "boolean"]),
        Method("layouts", .daemon(.layouts), .read, "Read the last saved layouts, optionally for one client ID.",
               ["client": .optionalID], feature: "layouts", output: ["layouts": "array"]),
        Method("scriptList", .script("list"), .read, "List init.lua command names, one per line.",
               feature: "scripts", output: ["text": "string"]),
        Method("scriptReload", .script("reload"), .drive, "Reload the daemon's init.lua and list its commands.",
               feature: "scripts", output: ["text": "string"]),
        Method("scriptRun", .script("run"), .drive, "Run a registered init.lua command with optional text.",
               ["name": .id, "text": .optionalText], feature: "scripts", output: ["text": "string"]),
        Method(.focus, "Focus a pane."),
        Method(.zoom, "Zoom a pane in its tab or restore the split.", ["mode": .choice(["toggle", "on", "off"])]),
        Method(.tabNew, "Open a new tab after this pane's tab.", ["title": .optionalText, "focus": .flag(true)]),
        Method(.tabRename, "Set the tab title. An empty title restores automatic naming.", ["title": .text]),
        Method(.tabSelect, "Select a tab, keeping its last focused pane."),
        Method(.tabInspect, "Inspect a tab and its panes."),
        Method(.tabMove, "Move a tab to a 1-based position within its workspace.", ["to": .integer(1...Int.max)]),
        Method(.tabClose, "Request a tab close. The app may still be waiting for confirmation."),
        Method(.split, "Split a pane. The ratio is the new pane's share in percent.",
               ["direction": .choice(directions), "ratio": .integer(10...90, default: 50),
                "focus": .flag(true), "label": .optionalText]),
        Method(.movePane, "Move a pane to new-tab, new-window, tab:N or beside:ID.",
               ["to": .moveTarget, "direction": .choice(directions)]),
        Method(.swapPane, "Swap two panes in one split.", ["with": .id]),
        Method(.resizePane, "Move the divider by points, or equalize the split.",
               ["direction": .choice(directions + ["equalize"], required: true),
                "points": .integer(1...Int.max, default: 10)]),
    ]

    static func method(_ name: String) throws -> Method {
        guard let method = methods.first(where: { $0.name == name }) else {
            throw Usage("unknown method \(name): \(methods.map(\.name).joined(separator: ", "))")
        }
        return method
    }
}
