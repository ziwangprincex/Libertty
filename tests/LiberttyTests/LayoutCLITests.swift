import CPty
import Foundation
import Testing
@testable import LiberttyApp
@testable import LiberttyCore

/// `+tabs` and `+layout`: which Mac's windows they show, and how.
struct LayoutCLITests {
    private func session(_ id: String, title: String = "", label: String? = nil, pwd: String = "", command: String = "-zsh") -> SessionInfo {
        SessionInfo(id: id, pid: 1, title: title, workingDirectory: pwd, cols: 80, rows: 24, clients: 1, created: 0,
                    command: command, label: label)
    }

    private func sessions(_ id: String) -> SessionInfo? {
        switch id {
        case "a": session("a", label: "server", command: "-zsh")
        case "b": session("b", title: "vim notes.md", command: "/bin/zsh")
        case "c": session("c", pwd: "file://mac/usr/local")
        default: nil
        }
    }

    /// Three tabs: a split of three panes (b focused), a document, and one
    /// in another workspace, muted, with a parked pane.
    private var state: SavedState {
        let split = SavedPane(axis: "h", ratio: 0.6, children: [
            SavedPane(session: "a"),
            SavedPane(axis: "v", ratio: 0.5, children: [SavedPane(session: "b"), SavedPane(session: "c")]),
        ])
        var third = SavedTab(panes: SavedPane(session: "gone", directory: "/var"), workspace: "Work")
        third.muted = true
        third.parked = [SavedParked(pane: SavedPane(session: "c"), anchor: 0, side: "right")]
        let window = SavedWindow(frame: "", sidebar: true, inspector: false, selected: 0, tabs: [
            SavedTab(panes: split, focused: 1),
            SavedTab(title: "Docs", document: "/tmp/README.md"),
            third,
        ])
        return SavedState(windows: [window])
    }

    @Test func picksThisMacsOwnWindowsOrAHostsLatest() {
        let kept = [
            LayoutCLI.Kept(client: "other", local: false, at: 30, state: nil),
            LayoutCLI.Kept(client: "me", local: true, at: 10, state: nil),
            LayoutCLI.Kept(client: "third", local: false, at: 20, state: nil),
        ]
        // This Mac's liberttyd: this Mac's own windows, never another's.
        #expect(LayoutCLI.pick(kept, client: "me", local: true)?.client == "me")
        #expect(LayoutCLI.pick(kept, client: "nobody", local: true) == nil)
        // A host's: this Mac's there, else what any Mac kept last.
        let mine = kept + [LayoutCLI.Kept(client: "me", local: false, at: 5, state: nil)]
        #expect(LayoutCLI.pick(mine, client: "me", local: false)?.at == 5)
        #expect(LayoutCLI.pick(kept, client: "me", local: false)?.client == "other")
    }

    /// Feed the replies in advance, then inspect the requests on the wire.
    /// Every extra dial would be an extra ssh channel on a host.
    @Test func asksOnlyForWhatItDisplays() throws {
        func check(_ command: String, json: Bool, all: Bool = false, remote: Bool = false,
                   layout: SavedState?, list: Bool = false) throws {
            var fds = [Int32](repeating: 0, count: 2)
            try #require(libertty_socketpair(&fds) == 0)
            let app = Connection(fd: fds[0]), daemon = Connection(fd: fds[1])
            daemon.setReceiveTimeout(1)
            let address = DaemonAddress(host: remote ? "host" : "") { app }
            var entry: [String: Any] = ["client": remote ? "other" : "me", "local": !remote]
            if let layout { entry["state"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(layout)) }
            try #require(daemon.send(.welcome, json: ["features": ["layouts"]]))
            try #require(daemon.send(.result, json: ["ok": true, "layouts": [entry]]))
            try #require(daemon.send(.result, json: ["sessions": []]))
            var lines: [String] = []
            let status = LayoutCLI.show(command, all: all, json: json, client: "me", address: address) { lines.append($0) }
            #expect(status == 0)
            if json {
                let result = try #require(try JSONSerialization.jsonObject(with: Data(lines.joined().utf8)) as? [[String: Any]])
                if command == "+layout" {
                    #expect(result.first?["mine"] as? Bool == !remote)
                } else {
                    #expect(result.count == layout?.windows.flatMap(\.tabs).count)
                }
            } else {
                #expect(!lines.isEmpty)
            }
            app.close()
            #expect(daemon.receive()?.kind == .hello)
            let request = try #require(daemon.receive())
            #expect(request.kind == .layouts)
            #expect(request.json["client"] as? String == (all || remote ? nil : "me"))
            if list { #expect(daemon.receive()?.kind == .list) }
            #expect(daemon.receive() == nil)
        }
        try check("+layout", json: true, layout: state)
        try check("+layout", json: true, all: true, layout: state)
        try check("+tabs", json: false, layout: nil)
        try check("+tabs", json: true, remote: true, layout: SavedState())
        try check("+tabs", json: true, remote: true, layout: state, list: true)
        var named = state
        named.windows[0].tabs[0].title = "Shell"
        named.windows[0].tabs[2].title = "Work"
        try check("+tabs", json: false, layout: named)
        try check("+layout", json: false, layout: named, list: true)
    }

    @Test func aLayoutItCantReadHidesNoOther() throws {
        let json = #"{"layouts":[{"client":"x","local":false,"at":1,"state":{"windows":"nonsense"}},"#
            + #"{"client":"y","local":true,"at":2,"state":{"version":1,"windows":[]}},{"client":"z","at":3}]}"#
        struct Answer: Decodable { var layouts: [LayoutCLI.Kept] }
        let answer = try JSONDecoder().decode(Answer.self, from: Data(json.utf8))
        #expect(answer.layouts.map(\.client) == ["x", "y", "z"])
        #expect(answer.layouts[0].state == nil)
        #expect(answer.layouts[1].state == SavedState(windows: []))
        #expect(answer.layouts[2].local == false)
    }

    @Test func eachTabIsARow() {
        let rows = LayoutCLI.rows(state, sessions: sessions)
        #expect(rows.map(\.tab) == [1, 2, 3])
        #expect(rows.map(\.selected) == [true, false, false])
        #expect(rows.map(\.workspace) == ["Default", "Default", "Work"])
        #expect(rows[0].sessions == ["a", "b", "c"])
        #expect(rows[0].focused == "b")
        #expect(rows[0].panes == 3)
        // The focused pane names the tab: its session's title.
        #expect(rows[0].title == "vim notes.md")
        #expect(rows[1].title == "Docs" && rows[1].panes == 0 && rows[1].document == "/tmp/README.md")
        // A parked pane's session is the tab's too.
        #expect(rows[2].sessions == ["gone", "c"])
        #expect(rows[2].parked == 1 && rows[2].muted)
        #expect(rows[2].title == "/var")
    }

    @Test func onlyBackgroundWorkspacesHaveAFrontRow() {
        var saved = state
        saved.windows[0].tabs += [SavedTab(workspace: "Extra"), SavedTab(workspace: "Work", front: true),
                                  SavedTab(workspace: "Extra"), SavedTab(workspace: "Work", front: true)]
        for selected in saved.windows[0].tabs.indices {
            saved.windows[0].selected = selected
            let window = saved.windows[0]
            let rows = LayoutCLI.rows(saved, sessions: sessions)
            for (index, row) in rows.enumerated() {
                let front = row.workspace != window.activeWorkspace && window.front(of: row.workspace) == index
                #expect(row.front == front)
            }
        }
    }

    @Test func aPaneIsNamedByItsLabelThenTitleThenFolder() {
        #expect(LayoutCLI.describe(SavedPane(session: "a"), sessions: sessions) == "server")
        #expect(LayoutCLI.describe(SavedPane(session: "b"), sessions: sessions) == "vim notes.md")
        #expect(LayoutCLI.describe(SavedPane(session: "c"), sessions: sessions) == "/usr/local")
        #expect(LayoutCLI.describe(SavedPane(session: "gone"), sessions: sessions) == "(ended)")
        #expect(LayoutCLI.describe(SavedPane(document: "https://example.com/a/b"), sessions: sessions) == "example.com")
    }

    @Test func theTable() {
        let table = LayoutCLI.table(LayoutCLI.rows(state, sessions: sessions))
        #expect(table == """
            WIN  TAB  WORKSPACE  PANES  TITLE
            1    1*   Default    3      vim notes.md
            1    2    Default    doc    Docs
            1    3    Work       1      /var  (1 parked, muted)
            """)
        // One workspace, the default: no column for it.
        var plain = state
        plain.windows[0].tabs.removeLast()
        #expect(LayoutCLI.table(LayoutCLI.rows(plain, sessions: sessions)).hasPrefix("WIN  TAB  PANES  TITLE\n1    1*   3"))
        #expect(LayoutCLI.table([]) == "")
    }

    @Test func theTree() {
        #expect(LayoutCLI.tree(state, sessions: sessions) == """
            window 1 — 3 tabs
            ├─ tab 1* [Default]  vim notes.md
            │  └─ side by side 60/40
            │     ├─ pane 1  a  server  [zsh]
            │     └─ stacked 50/50
            │        ├─ pane 2  b  vim notes.md  [zsh]  (focused)
            │        └─ pane 3  c  /usr/local  [zsh]
            ├─ tab 2 [Default]  Docs
            │  └─ /tmp/README.md
            └─ tab 3 [Work]  /var
               ├─ pane 1  gone  (ended)
               └─ parked 1, beside pane 1: c  /usr/local  [zsh]
            """)
    }

    /// The app answers `save-layout` once what it saved has gone: with
    /// nothing to send, at once.
    @Test func nothingToSendIsSentAtOnce() async {
        let store = LayoutStore()
        let answered = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            store.whenSent(host: "nowhere") { done.resume(returning: Thread.isMainThread) }
        }
        #expect(answered)
    }

    @Test func whoseAndWhen() {
        let now = Date(timeIntervalSince1970: 10_000)
        let entry = LayoutCLI.Kept(client: "0123456789abcdef", local: false, at: 10_000 - 300, state: nil)
        #expect(LayoutCLI.heading(entry, mine: false, now: now) == "Mac 01234567: windows showing these sessions, saved 5 min ago")
        #expect(LayoutCLI.heading(LayoutCLI.Kept(client: "me", local: true, at: 9_999, state: nil), mine: true, now: now)
            == "this Mac: its own windows, saved just now")
        #expect(LayoutCLI.ago(10_000 - 7200, now: now) == "2 h ago")
    }
}
