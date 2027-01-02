import AppKit
import LiberttyCore

/// A portable layout contains no daemon IDs, transcripts or shell history.
/// Paths are relative to the folder containing the template.
struct ProjectTemplate: Codable {
    var name: String
    var selected: Int?
    var tabs: [Tab]
    struct Tab: Codable {
        var title: String?
        var focused: Int?
        var root: Pane
    }
    struct Pane: Codable {
        var cwd: String?
        var command: [String]?
        var block: String?
        var file: String?
        var url: String?
        var axis: String?
        var ratio: Double?
        var children: [Pane]?

        func document(in base: URL) throws -> URL? {
            if let block {
                switch block {
                case "board": return Blocks.url(block, ["file": try ProjectTemplate.resolve(file ?? "BOARD.md", in: base).path])
                case "git": return Blocks.url(block, ["root": try ProjectTemplate.resolve(cwd ?? ".", in: base).path])
                case "inbox", "tasks", "plugins", "profiler", "screen": return Blocks.url(block)
                default:
                    guard BlockPackage.named(block) != nil else { throw AutomationAPI.Usage("unknown project block: \(block)") }
                    return Blocks.url(block)
                }
            }
            if let file {
                let path = try ProjectTemplate.resolve(file, in: base)
                guard (try? path.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, DocumentView.canShow(path) else {
                    throw AutomationAPI.Usage("unavailable document: \(file)")
                }
                return Blocks.address(forFile: path) ?? path
            }
            if let url {
                guard let page = URL(string: url), ["http", "https"].contains(page.scheme), page.host != nil,
                      page.user == nil, page.password == nil else { throw AutomationAPI.Usage("invalid project web address") }
                return page
            }
            return nil
        }
    }

    static func resolve(_ path: String, in base: URL) throws -> URL {
        let folder = base.resolvingSymlinksInPath().standardizedFileURL
        let file = folder.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
        guard !path.hasPrefix("/"), !path.utf8.contains(0), file.path == folder.path || file.path.hasPrefix(folder.path + "/") else {
            throw AutomationAPI.Usage("expected a path within the project: \(path)")
        }
        return file
    }

    /// Validate the whole tree before starting even the first command.
    func validate(in base: URL) throws -> [String] {
        var leaves = 0
        var commands: [String] = []
        let invalid = AutomationAPI.Usage("invalid workspace: expected two children per split, at most 64 panes and at least one terminal")
        func check(_ pane: Pane, depth: Int) throws -> Int {
            guard depth < 16 else { throw invalid }
            if let children = pane.children {
                guard children.count == 2, pane.axis == "h" || pane.axis == "v", (0.1...0.9).contains(pane.ratio ?? 0.5),
                      pane.file == nil, pane.url == nil, pane.cwd == nil, pane.command == nil, pane.block == nil else { throw invalid }
                return try children.reduce(0) { try $0 + check($1, depth: depth + 1) }
            }
            leaves += 1
            guard leaves <= 64, pane.axis == nil, pane.ratio == nil else { throw invalid }
            if try pane.document(in: base) != nil {
                guard pane.command == nil, pane.block == nil || pane.url == nil,
                      pane.file == nil || (pane.url == nil && (pane.block == nil || pane.block == "board")),
                      pane.cwd == nil || pane.block == "git" else { throw invalid }
                return 0
            }
            let directory = try Self.resolve(pane.cwd ?? ".", in: base)
            guard try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw invalid }
            if let argv = pane.command {
                guard let first = argv.first, !first.isEmpty, !first.hasPrefix("-"), !argv.contains(where: { $0.utf8.contains(0) }) else { throw invalid }
                commands.append(argv.map(RemoteHost.quote).joined(separator: " "))
            }
            return 1
        }
        var terminals = 0
        for tab in tabs {
            let previous = leaves
            let n = try check(tab.root, depth: 0)
            guard (0..<(leaves - previous)).contains(tab.focused ?? 0) else { throw invalid }
            if n == 0 && tab.root.children != nil { throw invalid }
            terminals += n
        }
        guard terminals > 0, tabs.indices.contains(selected ?? 0),
              !ProgramStatusStore.sanitize(name).isEmpty else { throw invalid }
        return commands
    }

    static func load(_ file: URL) throws -> Self {
        let data = try Data(contentsOf: file)
        guard data.count <= 1_048_576 else { throw AutomationAPI.Usage("workspace exceeds 1 MB") }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    static func export(_ controller: TerminalWindowController, base: URL) throws -> Data {
        func relative(_ path: String?) -> String {
            guard let path else { return "." }
            let root = base.resolvingSymlinksInPath().path + "/"
            let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            return target.hasPrefix(root) ? String(target.dropFirst(root.count)) : "."
        }
        func document(_ url: URL) throws -> Pane {
            if url.isFileURL { return Pane(file: relative(url.path)) }
            if let name = Blocks.name(of: url) {
                if let file = Blocks.parameter("file", of: url) {
                    guard relative(file) != "." else { throw AutomationAPI.Usage("save the template in a folder containing its documents") }
                    return Pane(block: name == "board" ? name : nil, file: relative(file))
                }
                if name == "git" { return Pane(cwd: relative(Blocks.parameter("root", of: url)), block: name) }
                return Pane(block: name)
            }
            return Pane(url: url.absoluteString)
        }
        func convert(_ node: PaneNode) throws -> Pane {
            if let terminal = node.pane as? TerminalView {
                return Pane(cwd: relative(terminal.session.workingDirectory), command: terminal.projectCommand)
            }
            if let page = node.pane as? DocumentView { return try document(page.pageURL) }
            return Pane(axis: node.axis == .horizontal ? "h" : "v", ratio: Double(node.ratio),
                        children: try node.children.map(convert))
        }
        let tabs = try controller.tabs.map { tab -> Tab in
            guard tab.parked.isEmpty else { throw AutomationAPI.Usage("return floating and parked panes to the split before exporting") }
            let title = tab.titleOverride.isEmpty ? nil : tab.titleOverride
            if let page = tab.document { return Tab(title: title, root: try document(page.pageURL)) }
            guard let container = tab.container else { throw AutomationAPI.Usage("missing tab layout") }
            let focus = container.views.firstIndex { $0 === tab.focusedLeaf }
            return Tab(title: title, focused: focus, root: try convert(container.root))
        }
        let project = Self(name: controller.workspaceNames[controller.activeWorkspace],
                           selected: controller.tabs.firstIndex { $0 === controller.selectedTab }, tabs: tabs)
        _ = try project.validate(in: base)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(project)
    }
}

extension TerminalWindowController {
    func openProject(_ project: ProjectTemplate, base: URL) throws {
        _ = try project.validate(in: base)
        let label = ProgramStatusStore.sanitize(project.name)
        var launched: [TerminalView] = []
        var leaves: [NSView] = []
        func build(_ pane: ProjectTemplate.Pane) throws -> PaneNode {
            if let children = pane.children {
                return try PaneNode(axis: pane.axis == "v" ? .vertical : .horizontal,
                                    ratio: CGFloat(pane.ratio ?? 0.5), first: build(children[0]), second: build(children[1]))
            }
            let view: NSView
            if let url = try pane.document(in: base) {
                view = DocumentView(url: url, theme: config.resolvedTheme, renderMarkdown: config.markdownRendered)
            } else {
                let cwd = try ProjectTemplate.resolve(pane.cwd ?? ".", in: base)
                let terminal = try Self.makePane(config: config, cols: config.windowColumns, rows: config.windowRows)
                terminal.projectCommand = pane.command
                terminal.session.keepsPaneAfterExit = pane.command != nil
                let command = pane.command.map { "exec " + $0.map(RemoteHost.quote).joined(separator: " ") }
                try startSession(of: terminal, command: command, workingDirectory: cwd.path, keepDirectory: true)
                launched.append(terminal)
                view = terminal
            }
            leaves.append(view)
            return PaneNode(pane: view)
        }
        do {
            let newTabs = try project.tabs.map { plan -> TerminalTab in
                leaves.removeAll()
                let root = try build(plan.root)
                let tab: TerminalTab
                if let document = root.pane as? DocumentView { tab = TerminalTab(document: document) }
                else {
                    let index = plan.focused ?? 0
                    tab = TerminalTab(root: root, focused: leaves.indices.contains(index) ? leaves[index] : nil)
                }
                tab.titleOverride = plan.title ?? ""
                return tab
            }
            guard let terminal = newTabs.first(where: \.isTerminal) else { throw AutomationAPI.Usage("missing terminal") }
            newTabs.forEach(adoptAll)
            var name = label
            var n = 2
            while workspaceNames.contains(name) {
                name = "\(label) \(n)"
                n += 1
            }
            let index = activeWorkspace + 1
            workspaces.insert(Workspace(name: name, tabs: newTabs, selected: newTabs[project.selected ?? 0], terminal: terminal), at: index)
            switchWorkspace(to: index)
        } catch {
            for pane in launched { pane.session.terminate() }
            throw error
        }
    }

    func runTeamPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.directoryURL = focusedWorkingDirectory.map { URL(fileURLWithPath: $0) }
        guard panel.runModal() == .OK, let file = panel.url, let executable = Bundle.main.executablePath else { return }
        do {
            let plan = try TeamPlan.load(file)
            let alert = NSAlert()
            alert.messageText = "Run \(plan.tasks.count) tasks in \(file.deletingLastPathComponent().lastPathComponent)?"
            alert.informativeText = plan.tasks.map { $0.id + " · " + $0.command.map(RemoteHost.quote).joined(separator: " ") }.joined(separator: "\n")
            alert.addButton(withTitle: "Run")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let command = "exec " + [executable, "+team", "run", file.path].map(RemoteHost.quote).joined(separator: " ")
            guard let tab = newTab(command: command, workingDirectory: file.deletingLastPathComponent().path) else { return }
            tab.focusedPane?.session.keepsPaneAfterExit = true
            rename(tab, to: file.deletingPathExtension().lastPathComponent)
            openDocumentInSplit(Blocks.url("inbox", ["view": "teams"]))
        } catch { showError(error) }
    }

    func projectPanel(save: Bool) {
        let panel = save ? NSSavePanel() : NSOpenPanel()
        panel.nameFieldStringValue = "workspace.json"
        panel.allowedContentTypes = [.json]
        panel.directoryURL = focusedWorkingDirectory.map { URL(fileURLWithPath: $0) }
        guard panel.runModal() == .OK, let file = panel.url else { return }
        let base = file.deletingLastPathComponent()
        do {
            if save {
                try ProjectTemplate.export(self, base: base).write(to: file, options: .atomic)
            } else {
                let project = try ProjectTemplate.load(file)
                let commands = try project.validate(in: base)
                if !commands.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = "Run workspace commands?"
                    alert.informativeText = commands.joined(separator: "\n")
                    alert.addButton(withTitle: "Run")
                    alert.addButton(withTitle: "Cancel")
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
                }
                try openProject(project, base: base)
            }
        } catch { showError(error) }
    }
}
