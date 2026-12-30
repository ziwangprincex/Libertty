import Foundation
import LiberttyCore

extension AutomationAPI {
    /// Layout operations target a session and its host (empty for local panes).
    enum LayoutOperation: String {
        case focus, zoom, tabNew, tabRename, tabSelect, tabInspect, tabMove, tabClose
        case split, movePane, swapPane, resizePane

        var editsSavedLayout: Bool {
            switch self {
            case .zoom, .tabRename, .tabSelect, .tabMove: true
            default: false
            }
        }

        private var success: String {
            switch self {
            case .focus: "focused"
            case .zoom, .tabRename, .tabSelect, .tabInspect, .tabMove, .tabClose: "ok"
            case .tabNew, .split: "made"
            case .movePane: "moved"
            case .swapPane: "swapped"
            case .resizePane: "resized"
            }
        }

        var output: [String: String] {
            switch self {
            case .tabNew, .split: ["session": "string"]
            case .tabInspect: ["tab": "object"]
            case .tabClose: ["pendingConfirmation": "boolean"]
            default: [:]
            }
        }

        /// Translate only the fields understood by the corresponding
        /// PaneRequests handler. The caller never chooses a kind or op.
        func request(_ args: [String: Any], host: String) throws -> [String: String] {
            guard let id = args["id"] as? String else { throw Usage("\(rawValue): id is required") }
            let focus = args["focus"] as? Bool == false ? "0" : "1"
            let direction = args["direction"] as? String ?? "right"
            switch self {
            case .focus:
                return ["kind": "focus", "host": host, "id": id]
            case .zoom:
                var request = ["kind": "zoom", "host": host, "id": id]
                if let mode = args["mode"] as? String, mode != "toggle" { request["mode"] = mode }
                return request
            case .tabNew:
                return ["kind": "tab", "host": host, "id": id, "op": "new",
                        "title": args["title"] as? String ?? "", "focus": focus]
            case .tabRename:
                return ["kind": "tab", "host": host, "id": id, "op": "rename", "title": args["title"] as? String ?? ""]
            case .tabSelect:
                return ["kind": "tab", "host": host, "id": id, "op": "select"]
            case .tabInspect:
                return ["kind": "inspect-tab", "host": host, "id": id, "json": "1"]
            case .tabMove:
                guard let to = args["to"] as? Int else { throw Usage("tabMove: to is required") }
                return ["kind": "tab", "host": host, "id": id, "op": "move", "to": String(to)]
            case .tabClose:
                return ["kind": "tab", "host": host, "id": id, "op": "close"]
            case .split:
                let ratio = args["ratio"] as? Int ?? 50
                return ["kind": "split", "host": host, "beside": id, "direction": direction, "share": String(Double(ratio) / 100),
                        "label": args["label"] as? String ?? "", "focus": focus]
            case .movePane:
                return ["kind": "move-pane", "host": host, "id": id, "to": args["to"] as? String ?? "", "side": direction]
            case .swapPane:
                return ["kind": "swap-pane", "host": host, "id": id, "with": args["with"] as? String ?? ""]
            case .resizePane:
                return ["kind": "resize-pane", "host": host, "id": id, "direction": direction,
                        "points": String(args["points"] as? Int ?? 10)]
            }
        }

        func call(_ args: [String: Any], address: DaemonAddress, deadline: Date?) throws -> [String: Any] {
            let info = try request(args, host: address.host)
            let timeout = min(10, deadline?.timeIntervalSinceNow ?? 10)
            guard timeout > 0 else { throw Failure("out of time", CLI.ExitCode.timeout) }
            let answer = TabCLI.send(info, address: address, timeout: timeout)
            return try result(answer, info: info)
        }

        func result(_ answer: [String: String]?, info: [String: String]) throws -> [String: Any] {
            switch answer?["result"] {
            case success:
                if self == .tabClose {
                    return ["ok": true, "pendingConfirmation": answer?["text"] != nil]
                }
                if self == .tabInspect {
                    guard let text = answer?["text"], text.utf8.count <= maxBytes,
                          let tab = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
                    else { throw Failure("Libertty returned an invalid tab") }
                    return ["ok": true, "tab": tab]
                }
                if success == "made" { return ["ok": true, "session": answer?["session"] ?? ""] }
                return ["ok": true]
            case "no-pane", "ambiguous":
                let id = answer?["missing"] ?? info["id"] ?? info["beside"] ?? ""
                throw Failure(answer?["message"] ?? "no window shows session \(id)", CLI.ExitCode.notFound)
            case "refused", "error":
                throw Failure(answer?["message"] ?? "Libertty refused \(rawValue)")
            case "unreachable":
                throw Failure(answer?["message"] ?? "Libertty didn't answer", CLI.ExitCode.unreachable)
            case "busy":
                throw Failure(answer?["message"] ?? "the window is waiting for a response", CLI.ExitCode.busy)
            default:
                throw Failure("Libertty didn't answer", CLI.ExitCode.unreachable)
            }
        }
    }
}
