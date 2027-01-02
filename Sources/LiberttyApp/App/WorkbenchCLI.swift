import AppKit

/// Keep file creation in the caller and mutations in the app. A workspace
/// request must travel through the same-user daemon, never a broadcast.
enum WorkbenchCLI {
    static func run(_ command: String, _ args: [String]) throws -> Int32 {
        var request = ["kind": "workbench", "id": ResourceCLI.currentSession ?? ""]
        var destination: URL?
        if command == "+block-open" {
            guard let name = args.first, args.count == 1 || args.dropFirst() == ["--split"] else {
                throw AutomationAPI.Usage("usage: libertty +block open NAME [--split]")
            }
            request["op"] = "block"
            request["name"] = name
            request["split"] = args.count == 2 ? "1" : "0"
        } else {
            guard args.count == 2, ["open", "save", "check"].contains(args[0]) else {
                throw AutomationAPI.Usage("usage: libertty +workspace open|save|check FILE.json")
            }
            var file = URL(fileURLWithPath: args[1]).standardizedFileURL
            if file.hasDirectoryPath { file.appendPathComponent("workspace.json") }
            let base = file.deletingLastPathComponent()
            if args[0] == "check" {
                let commands = try ProjectTemplate.load(file).validate(in: base)
                print("Valid workspace · \(commands.count) commands")
                commands.forEach { print($0) }
                return 0
            }
            if args[0] == "save" { destination = file }
            request["op"] = args[0]
            request["file"] = file.path
        }
        guard let answer = WindowActions.request(request, timeout: 20) else {
            throw AutomationAPI.Failure("open a window in the matching Libertty app first", CLI.ExitCode.unreachable)
        }
        guard answer["result"] == "ok" else { throw AutomationAPI.Failure(answer["message"] ?? "workspace request failed") }
        if let destination {
            guard let json = answer["json"] else { throw AutomationAPI.Failure("no layout returned") }
            try Data(json.utf8).write(to: destination, options: .withoutOverwriting)
        }
        return 0
    }

    static func handle(_ info: [String: String], in controllers: [TerminalWindowController]) -> [String: String] {
        guard info["reply"]?.hasPrefix("ui:") == true else { return ["result": "refused"] }
        let id = info["id"] ?? ""
        let local = controllers.filter { $0.host == nil }
        let matching = local.filter { $0.allPanes.contains { $0.paneID == id } }
        let front = (NSApp.delegate as? AppDelegate)?.frontController
        let current = local.first { $0 === front } ?? (local.count == 1 ? local.first : nil)
        guard let controller = id.isEmpty ? current : (matching.count == 1 ? matching.first : nil) else {
            return ["result": "no-pane", "message": "select a local workspace or run from a pane in it"]
        }
        do {
            if !id.isEmpty, let index = controller.workspaceTabs.firstIndex(where: { tabs in
                tabs.contains { $0.everyPane.contains { $0.paneID == id } }
            }), index != controller.activeWorkspace {
                throw AutomationAPI.Usage("the requesting pane's workspace is not active")
            }
            switch info["op"] {
            case "block":
                let pane = ProjectTemplate.Pane(block: info["name"])
                let anchor = controller.allPanes.first { $0.paneID == id }
                let base = URL(fileURLWithPath: anchor?.session.workingDirectory ?? controller.focusedWorkingDirectory ?? NSHomeDirectory())
                guard let url = try pane.document(in: base) else { throw AutomationAPI.Usage("missing block") }
                if info["split"] == "1" {
                    if !id.isEmpty { _ = controller.reveal(paneID: id) }
                    controller.openDocumentInSplit(url)
                } else { controller.openDocument(url) }
            case "open", "save":
                guard let path = info["file"], path.hasPrefix("/") else { throw AutomationAPI.Usage("invalid file") }
                let file = URL(fileURLWithPath: path)
                let base = file.deletingLastPathComponent()
                if info["op"] == "save" {
                    let data = try ProjectTemplate.export(controller, base: base)
                    return ["result": "ok", "json": String(decoding: data, as: UTF8.self)]
                }
                try controller.openProject(ProjectTemplate.load(file), base: base)
            default: throw AutomationAPI.Usage("invalid workspace operation")
            }
            return ["result": "ok"]
        } catch let e as AutomationAPI.Usage { return ["result": "error", "message": e.description] }
        catch { return ["result": "error", "message": error.localizedDescription] }
    }
}
