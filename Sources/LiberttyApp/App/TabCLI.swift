import Foundation
import LiberttyCore

/// A session identifies the tab containing it, even in another workspace.
/// The window and tab numbers from +tabs can change between two requests.
enum TabCLI {
    static func tab(_ args: [String]) -> Int32 {
        if args.first == "list" || args.first == "ls" { return LayoutCLI.tabs(Array(args.dropFirst())) }
        return run("tab", args, usage: """
        usage: libertty +tab list [--all] [--json] | inspect [ID] [--json]
               libertty +tab new [ID] [--title NAME] [--no-focus] [-e COMMAND...]
               libertty +tab rename [ID] NAME | select [ID] | move [ID] --to N | close [ID]
        """)
    }

    static func zoom(_ args: [String]) -> Int32 {
        run("zoom", args, usage: "usage: libertty +zoom [ID] [--on|--off]")
    }

    static func request(_ kind: String, _ args: [String], session: String?, host: String?) -> [String: String]? {
        guard kind == "tab" || kind == "zoom", host?.isEmpty != true else { return nil }
        var info = ["kind": kind, "host": host ?? ""]
        var words = args[...]
        if kind == "tab" {
            guard let op = words.popFirst(), ["new", "rename", "select", "focus", "move", "close", "inspect"].contains(op)
            else { return nil }
            info["op"] = op == "focus" ? "select" : op
            if op == "inspect" { info["kind"] = "inspect-tab" }
            if op == "rename" {
                guard let title = words.popLast(), !title.hasPrefix("--") else { return nil }
                info["title"] = title
            }
        }
        while let word = words.popFirst() {
            switch word {
            case "--on", "--off":
                guard kind == "zoom", info["mode"] == nil else { return nil }
                info["mode"] = String(word.dropFirst(2))
            case "--no-focus":
                guard info["op"] == "new", info["focus"] == nil else { return nil }
                info["focus"] = "0"
            case "--title":
                guard info["op"] == "new", info["title"] == nil, let title = words.popFirst(),
                      !title.hasPrefix("--"), title != "-e" else { return nil }
                info["title"] = title
            case "-e":
                guard info["op"] == "new", let first = words.first,
                      !first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                // Like +split, -e consumes the rest as one shell command.
                info["command"] = words.joined(separator: " ")
                words = []
            case "--to":
                guard info["op"] == "move", info["to"] == nil, let word = words.popFirst(),
                      let position = Int(word), position > 0 else { return nil }
                info["to"] = String(position)
            case "--json":
                guard info["op"] == "inspect", info["json"] == nil else { return nil }
                info["json"] = "1"
            default:
                guard info["id"] == nil, !word.hasPrefix("-"), !word.isEmpty else { return nil }
                info["id"] = word
            }
        }
        if info["op"] == "move" && info["to"] == nil { return nil }
        // A local pane's ID has no meaning on another host.
        if info["id"] == nil {
            guard host == nil, let session, !session.isEmpty else { return nil }
            info["id"] = session
        }
        return info
    }

    /// Keep UI actions (including confirmation and Undo) in the running
    /// window. On a private socket an unrelated installed app can also be
    /// running: probe the receiver before sending any non-idempotent action.
    static func send(_ info: [String: String], address: DaemonAddress, timeout: Double) -> [String: String]? {
        let deadline = Date().addingTimeInterval(timeout)
        if CLI.liberttyRunning {
            let privateSocket = !Wire.usesDefaultSocket && (ProcessInfo.processInfo.environment["LIBERTTY_SESSION"] ?? "").isEmpty
            if !privateSocket || RemoteControl.request(["kind": "list-panes"], timeout: min(timeout, 0.5)) != nil {
                guard deadline.timeIntervalSinceNow > 0 else { return ["result": "unreachable", "message": "out of time"] }
                return RemoteControl.request(info, timeout: deadline.timeIntervalSinceNow)
            }
        }
        guard !address.isRemote, info["kind"] == "zoom" || (info["kind"] == "tab" && ["rename", "move", "select"].contains(info["op"])) else {
            return ["result": "unreachable", "message": "this action needs a running Libertty window"]
        }
        let config = CLI.store.config
        guard config.sessionPersistence, config.windowSaveState != .never else {
            return ["result": "refused", "message": "editing after quit needs session persistence and saved windows"]
        }
        guard let owner = LayoutOwner.acquire(editing: true) else {
            return ["result": "busy", "message": "another client is using the layout; retry"]
        }
        defer { close(owner) }
        var request: [String: Any] = ["client": Restoration.clientID, "local": true, "action": info]
        // A quit or crash may have written windows.json before the last
        // daemon save finished. Never promote an older tree over that file.
        if Wire.usesDefaultSocket, !Restoration.isPrivate,
           let file = try? Data(contentsOf: Restoration.url),
           var state = try? JSONSerialization.jsonObject(with: file) as? [String: Any],
           let windows = state["windows"] as? [[String: Any]] {
            state["windows"] = windows.filter { ($0["host"] as? String) == nil }
            if let local = try? JSONSerialization.data(withJSONObject: state) { request["localFile"] = local.base64EncodedString() }
        }
        guard deadline.timeIntervalSinceNow > 0 else { return ["result": "unreachable", "message": "out of time"] }
        switch DaemonClient.request(.editLayout, json: request, needing: "layoutEdits", timeout: deadline.timeIntervalSinceNow, address: address) {
        case .unsupported: return ["result": "unreachable", "message": "this liberttyd needs a running Libertty window to edit layouts"]
        case .unanswered: return ["result": "unreachable", "message": "liberttyd didn't answer the layout edit"]
        case .answered(let frame):
            let reply = frame.json
            if reply["ok"] as? Bool == true { return ["result": "ok"] }
            let result = reply["result"] as? String ?? "error"
            return ["result": result == "conflict" ? "busy" : result, "message": reply["error"] as? String ?? "layout edit failed"]
        }
    }

    private static func run(_ kind: String, _ args: [String], usage: String) -> Int32 {
        let session = ProcessInfo.processInfo.environment["LIBERTTY_SESSION"]
        guard let info = request(kind, args, session: session, host: CLI.host?.destination), let id = info["id"] else {
            CLI.fail(usage + " (give ID outside a Libertty pane or with --host)")
            return CLI.ExitCode.usage
        }
        let answer = send(info, address: CLI.daemon, timeout: 10)
        switch answer?["result"] {
        case "made":
            if let id = answer?["session"], !id.isEmpty { print(id) }
            else { CLI.fail("tab opened outside liberttyd, with no session ID") }
            return CLI.ExitCode.ok
        case "ok":
            if let text = answer?["text"] { print(text) }
            return CLI.ExitCode.ok
        case "no-pane", "ambiguous":
            CLI.fail(answer?["message"] ?? "no window shows session \(id) (libertty +tabs --json)")
            return CLI.ExitCode.notFound
        case "unreachable":
            CLI.fail(answer?["message"] ?? "Libertty didn't answer")
            return CLI.ExitCode.unreachable
        case "busy":
            CLI.fail(answer?["message"] ?? "the window is waiting for a response")
            return CLI.ExitCode.busy
        case "refused", "error":
            CLI.fail(answer?["message"] ?? "Libertty refused it")
            return CLI.ExitCode.failure
        default:
            CLI.fail("Libertty didn't answer (one older than this command?)")
            return CLI.ExitCode.unreachable
        }
    }
}
