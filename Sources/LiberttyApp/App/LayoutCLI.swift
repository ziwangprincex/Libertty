import AppKit
import LiberttyCore

/// `+tabs` and `+layout`: the windows liberttyd keeps for its sessions
/// (`storeLayout`) — this Mac's own, or with `--host` the ones a Mac shows
/// that host's sessions in. What the app saved last: a running one is asked
/// to save first, so a `+split` just done shows.
enum LayoutCLI {
    /// One Mac's windows, as a liberttyd keeps them.
    struct Kept: Decodable, Equatable {
        var client: String
        var local: Bool
        var at: Double
        var revision: String?
        /// Nil: none this version can read (another version's).
        var state: SavedState?

        init(client: String, local: Bool, at: Double, state: SavedState?) {
            self.client = client
            self.local = local
            self.at = at
            self.state = state
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            client = try c.decode(String.self, forKey: .client)
            local = try c.decodeIfPresent(Bool.self, forKey: .local) ?? false
            at = try c.decodeIfPresent(Double.self, forKey: .at) ?? 0
            revision = try c.decodeIfPresent(String.self, forKey: .revision)
            // One unreadable layout doesn't hide the others.
            state = try? c.decodeIfPresent(SavedState.self, forKey: .state)
        }

        private enum CodingKeys: String, CodingKey { case client, local, at, revision, state }
    }

    static func tabs(_ args: [String]) -> Int32 { run(args, command: "+tabs") }
    static func layout(_ args: [String]) -> Int32 { run(args, command: "+layout") }

    private static func run(_ args: [String], command: String) -> Int32 {
        guard args.allSatisfy({ $0 == "--json" || $0 == "--all" }) else {
            CLI.fail("usage: libertty \(command) [--all] [--json]")
            return CLI.ExitCode.usage
        }
        saveFirst()
        return show(command, all: args.contains("--all"), json: args.contains("--json"),
                    client: Restoration.clientID, address: CLI.daemon) { print($0) }
    }

    static func show(_ command: String, all: Bool, json: Bool, client me: String, address: DaemonAddress,
                     output: (String) -> Void) -> Int32 {
        // A host may need another Mac's layout as a fallback. Locally keep
        // the other Macs' snapshots out of the reply altogether.
        let filter = all || address.isRemote ? [:] : ["client": me]
        let kept: [Kept]
        switch DaemonClient.request(.layouts, json: filter, needing: "layouts", address: address) {
        case .unanswered:
            // This Mac's liberttyd not running: no sessions, so no windows of them.
            guard address.isRemote else {
                output(json ? "[]" : "no windows (liberttyd isn't running)")
                return CLI.ExitCode.ok
            }
            CLI.fail("can't reach liberttyd on \(address.host)")
            return CLI.ExitCode.unreachable
        case .unsupported:
            CLI.fail("this liberttyd doesn't say which windows show its sessions; restart Libertty to update it")
            return CLI.ExitCode.failure
        case .answered(let frame):
            // Decode the potentially large layout just once. Only failures
            // need CLI.status to read the error message from the frame.
            struct Answer: Decodable { var ok: Bool?; var layouts: [Kept] }
            guard let answer = frame.decode(Answer.self), answer.ok != false else {
                let answered = CLI.status(frame)
                return answered == CLI.ExitCode.ok ? CLI.ExitCode.failure : answered
            }
            kept = answer.layouts
        }
        let shown = all ? kept : pick(kept, client: me, local: !address.isRemote).map { [$0] } ?? []
        // Ask for sessions only when a pane needs its name or program.
        // +layout --json, empty layouts and named tabs need no second link.
        lazy var byID: [String: SessionInfo] = {
            var result: [String: SessionInfo] = [:]
            for s in DaemonClient.sessions(address: address) ?? [] { result[s.id] = s }
            return result
        }()
        func sessions(_ id: String) -> SessionInfo? { byID[id] }
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data: Data?
            if command == "+tabs" {
                data = try? encoder.encode(shown.flatMap { entry in
                    rows(entry.state ?? SavedState(), sessions: sessions).map {
                        var row = $0
                        if all { row.client = entry.client; row.mine = entry.client == me; row.local = entry.local }
                        return row
                    }
                })
            } else {
                data = try? encoder.encode(shown.map { JSONEntry($0, mine: $0.client == me) })
            }
            output(String(decoding: data ?? Data(), as: UTF8.self))
            return CLI.ExitCode.ok
        }
        if shown.isEmpty {
            let whose = all ? "" : address.isRemote ? " this Mac shows here" : " of this Mac's"
            output("no windows\(whose) (liberttyd keeps none)")
            return CLI.ExitCode.ok
        }
        for (n, entry) in shown.enumerated() {
            if all || entry.client != me {
                if n > 0 { output("") }
                output(heading(entry, mine: entry.client == me))
            }
            guard let state = entry.state else {
                output("  (a layout this version can't read)")
                continue
            }
            let text = command == "+tabs" ? table(rows(state, sessions: sessions)) : tree(state, sessions: sessions)
            if !text.isEmpty { output(text) }
        }
        return CLI.ExitCode.ok
    }

    /// Which Mac's windows: this Mac's own (`local`) on its own liberttyd;
    /// on a host's, this Mac's there, else the latest any Mac kept — what
    /// this Mac would show on connecting (`loadLayout`).
    static func pick(_ kept: [Kept], client: String, local: Bool) -> Kept? {
        if let mine = kept.first(where: { $0.client == client && $0.local == local }) { return mine }
        return local ? nil : kept.filter { !$0.local }.max { $0.at < $1.at }
    }

    /// Whose windows these are, over them (`--all`, or another Mac's).
    static func heading(_ entry: Kept, mine: Bool, now: Date = Date()) -> String {
        let who = mine ? "this Mac" : "Mac " + entry.client.prefix(8)
        let what = entry.local ? "its own windows" : "windows showing these sessions"
        return "\(who): \(what), saved \(ago(entry.at, now: now))"
    }

    static func ago(_ time: Double, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince1970 - time))
        switch seconds {
        case ..<5: return "just now"
        case ..<60: return "\(seconds) s ago"
        case ..<3600: return "\(seconds / 60) min ago"
        case ..<86_400: return "\(seconds / 3600) h ago"
        default: return "\(seconds / 86_400) d ago"
        }
    }

    // MARK: +tabs

    /// One tab of `+tabs`.
    struct TabRow: Encodable, Equatable {
        /// Its window and its place there, from 1 in the order they're saved.
        var window: Int
        var tab: Int
        var workspace: String
        var title: String
        /// The window's selected tab (its workspace showing).
        var selected: Bool
        /// The one its workspace shows when switched to.
        var front: Bool
        var panes: Int
        var sessions: [String]
        /// The session of the pane with the keyboard.
        var focused: String?
        var zoomed: Bool
        var parked: Int
        var muted: Bool
        var unread: Bool
        var document: String?
        var branch: String?
        /// The host its window shows (`--host`: the host itself).
        var host: String?
        /// Whose windows (`--all`).
        var client: String?
        var mine: Bool?
        var local: Bool?
        /// 1-based within this workspace, for +tab move --to.
        var position: Int?
    }

    typealias SessionLookup = (String) -> SessionInfo?

    static func rows(_ state: SavedState, sessions: SessionLookup) -> [TabRow] {
        var rows: [TabRow] = []
        for (w, window) in state.windows.enumerated() {
            let shown = window.activeWorkspace
            // SavedWindow.front(of:) scans the whole window. Find each
            // background workspace's marked (else first) tab in one pass.
            let fronts = Dictionary(grouping: window.tabs.indices, by: window.workspace(of:)).compactMapValues { members in
                members.first { window.tabs[$0].front == true } ?? members.first
            }
            var positions: [String: Int] = [:]
            for (t, tab) in window.tabs.enumerated() {
                let leaves = tab.leaves
                let focused = tab.focused.flatMap { leaves.indices.contains($0) ? leaves[$0] : nil }
                let ids = leaves.compactMap(\.session) + (tab.parked ?? []).flatMap { $0.pane.leaves.compactMap(\.session) }
                let workspace = window.workspace(of: t)
                positions[workspace, default: 0] += 1
                rows.append(TabRow(
                    window: w + 1, tab: t + 1, workspace: workspace, title: title(of: tab, leaves: leaves, sessions: sessions),
                    selected: t == window.selected, front: workspace != shown && fronts[workspace] == t,
                    panes: tab.document != nil ? 0 : leaves.count, sessions: ids, focused: focused?.session,
                    zoomed: tab.zoomed != nil, parked: tab.parked?.count ?? 0, muted: tab.muted == true,
                    unread: tab.unread == true, document: tab.document, branch: tab.worktree?.branch, host: window.host,
                    position: positions[workspace]))
            }
        }
        return rows
    }

    /// What the sidebar would call it: its own title, else its document's,
    /// else the focused pane's.
    static func title(of tab: SavedTab, leaves: [SavedPane]? = nil, sessions: SessionLookup) -> String {
        if let title = tab.title, !title.isEmpty { return title }
        if let document = tab.document { return name(ofDocument: document) }
        let leaves = leaves ?? tab.leaves
        let focused = tab.focused.flatMap { leaves.indices.contains($0) ? leaves[$0] : nil } ?? leaves.first
        return focused.map { describe($0, sessions: sessions) } ?? ""
    }

    /// A pane in a word or two: its session's name, else its title, else
    /// its folder.
    static func describe(_ pane: SavedPane, sessions: SessionLookup) -> String {
        if let document = pane.document { return name(ofDocument: document) }
        let session = pane.session.flatMap(sessions)
        if let label = session?.label, !label.isEmpty { return label }
        if let title = session?.title, !title.isEmpty { return title }
        let folder = session.flatMap { SessionInfo.directory(fromPwd: $0.workingDirectory) } ?? pane.directory
        if let folder { return (folder as NSString).abbreviatingWithTildeInPath }
        return pane.session == nil ? "" : "(ended)"
    }

    static func name(ofDocument saved: String) -> String {
        if saved.hasPrefix("/") { return (saved as NSString).lastPathComponent }
        return URL(string: saved)?.host ?? saved
    }

    static func table(_ rows: [TabRow]) -> String {
        guard !rows.isEmpty else { return "" }
        // A workspace column only when a non-default name occurs.
        let workspaces = rows.contains { $0.workspace != SavedWindow.defaultWorkspace }
        func cell(_ text: String, _ width: Int) -> String { text.padding(toLength: max(width, text.count), withPad: " ", startingAt: 0) }
        let wsWidth = max(9, rows.map(\.workspace.count).max() ?? 0)
        var lines = ["WIN  TAB  " + (workspaces ? cell("WORKSPACE", wsWidth) + "  " : "") + "PANES  TITLE"]
        for row in rows {
            var marks: [String] = []
            if row.zoomed { marks.append("zoomed") }
            if row.parked > 0 { marks.append("\(row.parked) parked") }
            if row.muted { marks.append("muted") }
            if row.unread { marks.append("unread") }
            if let branch = row.branch { marks.append("⎇ " + branch) }
            let tab = "\(row.tab)" + (row.selected ? "*" : "")
            let panes = row.document != nil ? "doc" : "\(row.panes)"
            lines.append(cell("\(row.window)", 3) + "  " + cell(tab, 3) + "  "
                         + (workspaces ? cell(row.workspace, wsWidth) + "  " : "") + cell(panes, 5) + "  " + row.title
                         + (marks.isEmpty ? "" : "  (" + marks.joined(separator: ", ") + ")"))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: +layout

    /// Every window's tabs, and each tab's panes as the splits nest them.
    static func tree(_ state: SavedState, sessions: SessionLookup) -> String {
        var lines: [String] = []
        for (w, window) in state.windows.enumerated() {
            let named = window.tabs.indices.contains { window.workspace(of: $0) != SavedWindow.defaultWorkspace }
            lines.append("window \(w + 1)" + (window.host.map { " on \($0)" } ?? "")
                         + " — \(window.tabs.count) tab" + (window.tabs.count == 1 ? "" : "s"))
            let tabs = window.tabs.enumerated().map { t, tab in
                var head = "tab \(t + 1)" + (t == window.selected ? "*" : "")
                if named { head += " [\(window.workspace(of: t))]" }
                return Branch(head + "  " + title(of: tab, sessions: sessions), panes(of: tab, sessions: sessions))
            }
            lines += render(tabs)
        }
        return lines.joined(separator: "\n")
    }

    /// A line of a tree, and the lines under it.
    struct Branch {
        var text: String
        var children: [Branch] = []
        init(_ text: String, _ children: [Branch] = []) {
            self.text = text
            self.children = children
        }
    }

    static func render(_ branches: [Branch], prefix: String = "") -> [String] {
        var lines: [String] = []
        for (i, branch) in branches.enumerated() {
            let last = i == branches.count - 1
            lines.append(prefix + (last ? "└─ " : "├─ ") + branch.text)
            lines += render(branch.children, prefix: prefix + (last ? "   " : "│  "))
        }
        return lines
    }

    /// A tab's panes: its splits, then what's parked (or floats).
    private static func panes(of tab: SavedTab, sessions: SessionLookup) -> [Branch] {
        if let document = tab.document { return [Branch(document)] }
        var counter = 0
        var branches = tab.panes.map { [node($0, tab: tab, counter: &counter, sessions: sessions)] } ?? []
        for (p, parked) in (tab.parked ?? []).enumerated() {
            let how = parked.float != nil ? "floating" : parked.card == true ? "card" : "parked"
            let beside = parked.anchor.map { ", beside pane \($0 + 1)" } ?? ""
            let leaves = parked.pane.leaves.map { Branch(leafText($0, sessions: sessions)) }
            branches.append(leaves.count == 1 ? Branch("\(how) \(p + 1)\(beside): " + leaves[0].text)
                                              : Branch("\(how) \(p + 1)\(beside)", leaves))
        }
        return branches
    }

    /// A split, or a pane numbered as the tab's leaves are (`counter`).
    private static func node(_ pane: SavedPane, tab: SavedTab, counter: inout Int, sessions: SessionLookup) -> Branch {
        guard let children = pane.children, !children.isEmpty else {
            let index = counter
            counter += 1
            var marks: [String] = []
            if tab.focused == index { marks.append("focused") }
            if tab.zoomed == index { marks.append("zoomed") }
            return Branch("pane \(index + 1)  " + leafText(pane, sessions: sessions)
                          + (marks.isEmpty ? "" : "  (" + marks.joined(separator: ", ") + ")"))
        }
        let percent = Int(((pane.ratio ?? 0.5) * 100).rounded())
        let shares = children.count == 2 ? " \(percent)/\(100 - percent)" : ""
        var nested: [Branch] = []
        for child in children { nested.append(node(child, tab: tab, counter: &counter, sessions: sessions)) }
        return Branch((pane.axis == "v" ? "stacked" : "side by side") + shares, nested)
    }

    /// A pane's session, what it runs and where.
    private static func leafText(_ pane: SavedPane, sessions: SessionLookup) -> String {
        if let document = pane.document { return document }
        guard let id = pane.session else { return (pane.directory.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "") }
        guard let session = sessions(id) else { return id + "  (ended)" }
        var parts = [id]
        let program = session.command.split(separator: " ").first.map { ($0 as NSString).lastPathComponent } ?? ""
        let shown = describe(pane, sessions: sessions)
        if !shown.isEmpty { parts.append(shown) }
        if !program.isEmpty, program != shown { parts.append("[" + program.trimmingCharacters(in: CharacterSet(charactersIn: "-")) + "]") }
        return parts.joined(separator: "  ")
    }

    /// `+layout --json`: whose, and the windows.
    private struct JSONEntry: Encodable {
        var client: String
        var local: Bool
        var at: Double
        var mine: Bool
        var revision: String?
        var windows: [SavedWindow]?
        init(_ entry: Kept, mine: Bool) {
            client = entry.client
            local = entry.local
            at = entry.at
            revision = entry.revision
            self.mine = mine
            windows = entry.state?.windows
        }
    }

    // MARK: The running app

    /// A running Libertty saves its windows now and hands them over, so
    /// what's read is what's on the screen. Asked only where one is likely
    /// to be listening (in one of its panes, or on its usual socket), and
    /// not waited for long: one that doesn't answer saves within 2 s anyway.
    private static func saveFirst() {
        let environment = ProcessInfo.processInfo.environment
        let inPane = !(environment["LIBERTTY_SESSION"] ?? "").isEmpty
        let usualSocket = (environment["LIBERTTY_DAEMON_SOCKET"] ?? "").isEmpty
        guard inPane || (usualSocket && CLI.liberttyRunning) else { return }
        _ = RemoteControl.request(["kind": "save-layout", "host": CLI.host?.destination ?? ""], timeout: 1)
    }
}
