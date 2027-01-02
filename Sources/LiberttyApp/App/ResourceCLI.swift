import Foundation
import LiberttyCore

/// Resource commands share the same implementation, policy and exit codes
/// as the original verbs. Only the first word is a subcommand.
enum ResourceCLI {
    static let groups: [String: [String: String]] = [
        "+session": ["list": "+list-sessions", "ls": "+list-sessions", "inspect": "+inspect", "new": "+new-session",
                     "rename": "+rename-session", "kill": "+kill-session", "attach": "+attach", "wait": "+wait"],
        "+block": ["open": "+block-open", "install": "+block-install", "types": "+block-types", "list": "+list-sessions", "ls": "+list-sessions", "inspect": "+inspect", "focus": "+focus",
                   "new": "+run", "split": "+split", "capture": "+capture", "send": "+send", "send-key": "+send-key",
                   "zoom": "+zoom", "move": "+move-pane", "swap": "+swap-pane", "resize": "+resize-pane",
                   "kill": "+kill-session", "wait": "+wait", "ports": "+ports"],
        "+client": ["list": "+clients", "ls": "+clients", "inspect": "+inspect-client"],
        "+config": ["check": "+validate-config", "reload": "+action", "get": "+get", "show": "+show-config",
                    "set": "+set", "unset": "+unset"],
    ]

    static func verbs(_ command: String) -> [String] { (groups[command] ?? [:]).keys.sorted() }

    struct Route {
        let command: String
        var args: [String]
    }

    static func route(_ command: String, args: [String]) throws -> Route {
        if let verbs = groups[command] {
            let verb = args.first ?? (command == "+config" ? "show" : "list")
            guard let mapped = verbs[verb] else {
                throw AutomationAPI.Usage("usage: libertty \(command) " + verbs.keys.sorted().joined(separator: "|"))
            }
            if command == "+config", verb == "reload" {
                guard args.count == 1 else { throw AutomationAPI.Usage("usage: libertty +config reload") }
                return Route(command: mapped, args: ["reload_config"])
            }
            return Route(command: mapped, args: Array(args.dropFirst()))
        }
        let canonical = CLISpec.command(named: command)?.name ?? command
        return Route(command: canonical, args: args)
    }

    static func printJSON<T: Encodable>(_ object: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(object), as: UTF8.self))
    }

    /// Resolve all ID arguments against one snapshot. Stop at command and
    /// text arguments so that a label in a title or a script stays literal.
    static func resolved(_ route: Route, address: DaemonAddress,
                         sessions: (DaemonAddress) throws -> [SessionInfo] = SessionTarget.sessions) throws -> [String] {
        var args = route.args
        var snapshot: [SessionInfo]?
        func resolve(at index: Int) throws {
            guard args.indices.contains(index) else { return }
            let token = args[index]
            if token.isEmpty || token.hasPrefix("-") { return }
            if token.utf8.count == 8 && token.allSatisfy(\.isHexDigit) { return }
            // A pane outside liberttyd has a UUID and no daemon record.
            if UUID(uuidString: token) != nil { return }
            if snapshot == nil { snapshot = try sessions(address) }
            args[index] = try SessionTarget.find(token, in: snapshot ?? []).id
        }
        var index = 0
        switch route.command {
        case "+rename-session":
            if args.count == 2 { try resolve(at: 0) }
            return args
        case "+tab":
            guard let verb = args.first, ["new", "focus", "select", "inspect", "rename", "move", "close"].contains(verb),
                  verb != "rename" || args.count == 3 else { return args }
            index = 1
        case "+swap-pane":
            try resolve(at: 0)
            try resolve(at: 1)
            return args
        case "+send", "+send-key", "+capture", "+focus", "+split", "+move-pane", "+resize-pane", "+zoom",
             "+wait", "+ports", "+kill-session", "+attach", "+prompt", "+events": break
        default: return args
        }
        let flags = CLISpec.command(named: route.command)?.flags ?? []
        while index < args.count {
            let word = args[index]
            if let flag = flags.first(where: { $0.name == word }) {
                if flag.value == .command { break }
                if flag.value == .session { try resolve(at: index + 1) }
                index += flag.value == nil ? 1 : 2
            } else {
                if word.hasPrefix("-") { break }
                try resolve(at: index)
                if route.command != "+move-pane" { break }
                index += 1
            }
        }
        return args
    }

    static func inspect(_ args: [String]) throws -> Int32 {
        let words = args.filter { $0 != "--json" }
        guard words.count <= 1, let target = words.first ?? currentSession, !target.hasPrefix("-") else {
            throw AutomationAPI.Usage("usage: libertty +inspect [TARGET] [--json]")
        }
        let item = try SessionTarget.find(target, in: SessionTarget.sessions(at: CLI.daemon))
        if args.contains("--json") { try printJSON(item) }
        else {
            print("\(item.id)  \(item.label ?? item.title)  \(item.cols)×\(item.rows)  pid \(item.pid)  clients \(item.clients)")
            print(item.command)
            if let cwd = SessionInfo.directory(fromPwd: item.workingDirectory) { print(cwd) }
        }
        return 0
    }

    static var currentSession: String? {
        guard CLI.host == nil, let current = ProcessInfo.processInfo.environment["LIBERTTY_SESSION"], !current.isEmpty else { return nil }
        return current
    }

    static func target(_ args: [String]) throws -> Int32 {
        let words = args.filter { $0 != "--json" }
        let json = args.contains("--json")
        if words.first == "resolve", words.count == 2 {
            let id = try SessionTarget.resolve(words[1], address: CLI.daemon)
            if json { try printJSON(["id": id]) } else { print(id) }
        } else if words.first == "complete", words.count <= 2 {
            let prefix = words.dropFirst().first ?? ""
            let items = try SessionTarget.sessions(at: CLI.daemon).filter {
                if prefix.hasPrefix("@") { return $0.label?.hasPrefix(prefix.dropFirst()) == true }
                return prefix.isEmpty || $0.id.hasPrefix(prefix) || $0.id.hasSuffix(prefix) || ($0.label?.hasPrefix(prefix) == true)
            }
            if json { try printJSON(items) }
            else { for item in items { print(item.id + "\t" + (item.label ?? item.title)) } }
        } else { throw AutomationAPI.Usage("usage: libertty +target resolve TARGET | complete [PREFIX] [--json]") }
        return 0
    }

    static func whoami(_ args: [String]) throws -> Int32 {
        guard args.isEmpty || args == ["--json"] else { throw AutomationAPI.Usage("usage: libertty +whoami [--json]") }
        let sessions = DaemonClient.sessions(address: CLI.daemon)
        let mine = currentSession.flatMap { id in sessions?.first { $0.id == id } }
        struct Identity: Encodable {
            let user, host: String
            let connected: Bool
            let session: SessionInfo?
        }
        let result = Identity(user: NSUserName(), host: CLI.host?.destination ?? "local", connected: sessions != nil, session: mine)
        if args.contains("--json") { try printJSON(result) }
        else {
            print("Local user  \(result.user)")
            print("Server      \(result.host) (\(result.connected ? "connected" : "unavailable"))")
            if let mine { print("Session     \(mine.id)  \(mine.label ?? mine.title)") }
        }
        return CLI.host != nil && sessions == nil ? CLI.ExitCode.unreachable : 0
    }

    /// Clients are connections. One process can have several (one per pane).
    static func client(_ args: [String]) throws -> Int32 {
        let words = args.filter { $0 != "--json" }
        guard words.count == 1, let pid = Int32(words[0]), pid > 0 else {
            throw AutomationAPI.Usage("usage: libertty +client inspect PID [--json]")
        }
        let clients = try AutomationAPI.method("clients").call([:], address: CLI.daemon, client: "cli +client")
        let matches = (clients["clients"] as? [[String: Any]] ?? []).filter { ($0["pid"] as? NSNumber)?.int32Value == pid }
        guard !matches.isEmpty else { throw AutomationAPI.Failure("no client with pid \(pid)", CLI.ExitCode.notFound) }
        if args.contains("--json") {
            print(String(decoding: try JSONSerialization.data(withJSONObject: matches, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))
        } else {
            for row in matches {
                print("\(pid)  \(row["process"] as? String ?? "")  \(row["client"] as? String ?? "")  \(row["session"] as? String ?? "")")
            }
        }
        return 0
    }
}

/// +run passes a program and its literal arguments across the existing
/// shell-command transport. Only an explicit sh -c interprets shell syntax.
struct RunRequest {
    var options: [String] = []
    var wait = false
    var focus = true
    var json = false
    var split: String?
    let command: String

    init(_ args: [String], current: String? = ResourceCLI.currentSession) throws {
        let usage = AutomationAPI.Usage("usage: libertty +run [--wait] [--json] [--no-focus] [--cwd DIR] [--env NAME=VALUE] [--label NAME] [--split TARGET|DIRECTION [--block TARGET] [--ratio PERCENT] [--keep-open]] -- PROGRAM [ARG...]")
        var words = args[...]
        var placement: String?, anchor: String?, ratio: Int?, keep = false
        let directions = ["right": "--right", "left": "--left", "above": "--up", "below": "--down",
                          "up": "--up", "down": "--down"]
        while let flag = words.popFirst() {
            switch flag {
            case "--wait": wait = true
            case "--json": json = true
            case "--no-focus", "--focus=false": focus = false
            case "--focus", "--focus=true": focus = true
            case "--keep-open": keep = true
            case "--cwd", "-c", "--label", "--env":
                guard let value = words.popFirst(), !value.isEmpty else { throw usage }
                options += [flag == "-c" ? "--cwd" : flag, value]
            case "-b", "--block":
                guard anchor == nil, let value = words.popFirst(), !value.isEmpty, !value.hasPrefix("-") else { throw usage }
                anchor = value
            case "--ratio":
                guard let value = words.popFirst(), let n = Int(value), (10...90).contains(n), ratio == nil else { throw usage }
                ratio = n
            case "--split":
                guard placement == nil, let value = words.popFirst(), !value.isEmpty, !value.hasPrefix("-") else { throw usage }
                placement = value
            case let value where value.hasPrefix("--split="):
                let direction = String(value.dropFirst("--split=".count))
                guard placement == nil, directions[direction] != nil else { throw usage }
                placement = direction
            case "--", "-e":
                guard let program = words.first, !program.isEmpty, !program.hasPrefix("-") else { throw usage }
                if let placement {
                    if let direction = directions[placement] {
                        guard let target = anchor ?? current else {
                            throw AutomationAPI.Usage("give --block TARGET outside a Libertty pane or with --host")
                        }
                        split = target
                        options.append(direction)
                    } else {
                        guard anchor == nil else { throw usage }
                        split = placement
                    }
                    if let ratio { options += ["--ratio", String(ratio)] }
                    if keep { options.append("--keep-open") }
                } else if anchor != nil || ratio != nil || keep { throw usage }
                command = "exec " + words.map(RemoteHost.quote).joined(separator: " ")
                return
            default: throw usage
            }
        }
        throw usage
    }
}
