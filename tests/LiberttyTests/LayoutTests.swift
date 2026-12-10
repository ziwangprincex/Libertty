import Foundation
import Testing
import LiberttyCore

/// The layout's model (LiberttyCore's Layout.swift): what liberttyd keeps
/// and the app shows. Trees are written as the UI probe writes them:
/// `h50(a,v50(b,c))` — h side by side, v stacked, the first child's share
/// in percent, each leaf by its session.
struct LayoutTests {
    static func leaf(_ s: String) -> SavedPane { SavedPane(session: s) }
    static func h(_ a: SavedPane, _ b: SavedPane, _ r: Double = 0.5) -> SavedPane { SavedPane(axis: "h", ratio: r, children: [a, b]) }
    static func v(_ a: SavedPane, _ b: SavedPane, _ r: Double = 0.5) -> SavedPane { SavedPane(axis: "v", ratio: r, children: [a, b]) }

    static func describe(_ p: SavedPane?) -> String {
        guard let p else { return "-" }
        guard let c = p.children else { return p.session ?? p.document ?? "?" }
        return (p.axis ?? "h") + "\(Int(((p.ratio ?? 0.5) * 100).rounded()))(" + c.map { describe($0) }.joined(separator: ",") + ")"
    }

    static func tab(_ panes: SavedPane, focused: Int? = 0) -> SavedTab { SavedTab(panes: panes, focused: focused) }

    // MARK: windows.json

    @Test func aSavedLayoutReadsAndWritesAsItAlwaysHas() throws {
        // windows.json as 0.7.12 wrote it.
        let json = """
        {"savedAt":1765000000,"version":1,"windows":[{"collapsedGroups":["repo"],"fontSize":13,"frame":"{{10, 20}, {900, 600}}",
        "inspector":false,"selected":1,"sidebar":true,"tabs":[{"document":"/tmp/notes.md","unread":true},
        {"focused":1,"muted":true,"panes":{"axis":"h","children":[{"directory":"/tmp","fontSize":14,"session":"s1"},
        {"document":"https://example.com"}],"ratio":0.4},"parked":[{"anchor":0,"pane":{"session":"s2"},"side":"down",
        "float":[0.1,0.1,0.5,0.5],"floatMinimized":true}],"title":"Build","workspace":"Work","front":true,
        "worktree":{"branch":"fix","path":"/r/.libertty/worktrees/fix","root":"/r"}}]}]}
        """
        let state = try JSONDecoder().decode(SavedState.self, from: Data(json.utf8))
        let w = try #require(state.windows.first)
        #expect(w.tabs.count == 2 && w.selected == 1 && w.collapsedGroups == ["repo"])
        #expect(w.tabs[1].panes?.children?[0].fontSize == 14)
        #expect(w.tabs[1].parked?.first?.floatMinimized == true)
        #expect(w.tabs[1].worktree == WorktreeInfo(root: "/r", path: "/r/.libertty/worktrees/fix", branch: "fix"))
        let again = try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(state))
        #expect(again == state)
        #expect(w.tabs[1].sessions == ["s1", "s2"])
        #expect(state.place(of: "s2") == LayoutPlace(window: 0, tab: 1, leaf: nil, parked: 0))
        #expect(state.place(of: "s1")?.leaf == 0)
    }

    // MARK: splits

    @Test func aSplitGoesTowardItsSideAndTakesTheFocus() {
        var t = Self.tab(Self.leaf("a"))
        let r1 = t.split(0, with: Self.leaf("b"), toward: .right)
        #expect(r1 == 1)
        #expect(Self.describe(t.panes) == "h50(a,b)" && t.focused == 1)
        let r2 = t.split(0, with: Self.leaf("c"), toward: .up, share: 0.3)
        #expect(r2 == 0)
        #expect(Self.describe(t.panes) == "h50(v30(c,a),b)" && t.focused == 0)
    }

    @Test func aSplitInTheBackgroundLeavesTheFocusOnItsPane() {
        var t = Self.tab(Self.h(Self.leaf("a"), Self.leaf("b")), focused: 1)
        t.zoomed = 1
        let r3 = t.split(0, with: Self.leaf("c"), toward: .right, focus: false)
        #expect(r3 == 1)
        #expect(Self.describe(t.panes) == "h50(h50(a,c),b)")
        // b is the third leaf now, and still has the keyboard; the zoom ends.
        #expect(t.focused == 2 && t.zoomed == nil)
    }

    @Test func closingAPaneHandsItsPlaceAndFocusToItsNeighbour() {
        var t = Self.tab(Self.h(Self.leaf("a"), Self.v(Self.leaf("b"), Self.leaf("c"))), focused: 2)
        let r4 = t.remove(2)
        #expect(r4?.session == "c")
        #expect(Self.describe(t.panes) == "h50(a,b)" && t.focused == 1)
        // A pane behind the focused one closing: the focus stays where it was.
        var u = Self.tab(Self.h(Self.leaf("a"), Self.v(Self.leaf("b"), Self.leaf("c"))), focused: 2)
        u.remove(0)
        #expect(Self.describe(u.panes) == "v50(b,c)" && u.focused == 1)
        // The last pane doesn't close this way.
        var one = Self.tab(Self.leaf("a"))
        let r5 = one.remove(0)
        #expect(r5 == nil && Self.describe(one.panes) == "a")
    }

    @Test func aZoomOutlivesAnotherPaneClosingButNotItsOwn() {
        var t = Self.tab(Self.h(Self.leaf("a"), Self.v(Self.leaf("b"), Self.leaf("c"))))
        t.zoom(2)
        t.remove(0)
        #expect(t.zoomed == 1)
        t.remove(1)
        // One pane alone isn't zoomed.
        #expect(t.zoomed == nil)
    }

    @Test func swappedPanesTradePlacesAndKeepTheFocus() {
        var t = Self.tab(Self.h(Self.leaf("a"), Self.v(Self.leaf("b"), Self.leaf("c")), 0.3), focused: 0)
        t.swap(0, 2)
        #expect(Self.describe(t.panes) == "h30(c,v50(b,a))" && t.focused == 2)
    }

    @Test func aMovedPaneLeavesItsPlaceAndHalvesItsTarget() {
        var t = Self.tab(Self.h(Self.leaf("a"), Self.v(Self.leaf("b"), Self.leaf("c"), 0.7)), focused: 0)
        t.move(0, beside: 2, toward: .down)
        #expect(Self.describe(t.panes) == "v70(b,v50(c,a))" && t.focused == 2)
        t.move(2, beside: 0, toward: .left)
        #expect(Self.describe(t.panes) == "v70(h50(a,b),c)" && t.focused == 0)
    }

    @Test func resizingMovesTheNearestDividerAlongItsAxis() {
        var t = Self.tab(Self.v(Self.h(Self.leaf("a"), Self.leaf("b")), Self.leaf("c")))
        t.resize(1, toward: .right, by: 0.1)
        #expect(Self.describe(t.panes) == "v50(h60(a,b),c)")
        // Down from a: the stacked split around it.
        t.resize(0, toward: .down, by: 0.2)
        #expect(Self.describe(t.panes) == "v70(h60(a,b),c)")
        // Never past a tenth either way.
        t.resize(2, toward: .up, by: 5)
        #expect(Self.describe(t.panes) == "v10(h60(a,b),c)")
    }

    @Test func equalizingCountsThePanesAlongEachAxis() {
        var three = Self.tab(Self.h(Self.leaf("a"), Self.h(Self.leaf("b"), Self.leaf("c"), 0.2), 0.8))
        three.equalize()
        #expect(Self.describe(three.panes) == "h33(a,h50(b,c))")
        var mixed = Self.tab(Self.v(Self.h(Self.leaf("a"), Self.leaf("b")), Self.leaf("c"), 0.9))
        mixed.equalize()
        #expect(Self.describe(mixed.panes) == "v50(h50(a,b),c)")
    }

    @Test func aParkedPaneComesBackWhereItStood() {
        var t = Self.tab(Self.h(Self.leaf("a"), Self.v(Self.leaf("b"), Self.leaf("c"))), focused: 2)
        let r6 = t.park(2)
        #expect(r6)
        #expect(Self.describe(t.panes) == "h50(a,b)" && t.focused == 1)
        #expect(t.parked == [SavedParked(pane: Self.leaf("c"), anchor: 1, side: "down")])
        #expect(t.sessions == ["a", "b", "c"])
        // Its anchor follows the pane it stood beside as the split changes.
        t.split(0, with: Self.leaf("d"), toward: .left, focus: false)
        #expect(t.parked?.first?.anchor == 2)
        let r7 = t.unpark(0)
        #expect(r7 == 3)
        #expect(Self.describe(t.panes) == "h50(h50(d,a),v50(b,c))" && t.parked == nil)
    }

    // MARK: tabs and workspaces

    static func window(_ names: [(String, String?)], selected: Int = 0) -> SavedWindow {
        SavedWindow(frame: "", sidebar: true, inspector: false, selected: selected,
                    tabs: names.map { SavedTab(title: $0.0, panes: leaf($0.0), workspace: $0.1) })
    }
    static func order(_ w: SavedWindow) -> String { w.tabs.map { $0.title ?? "?" }.joined() }

    @Test func aNewTabGoesAtTheEndOfTheWorkspaceShowing() {
        var w = Self.window([("A", "Default"), ("B", "Default"), ("X", "Build")], selected: 2)
        let r8 = w.insert(SavedTab(title: "C", panes: Self.leaf("C")))
        #expect(r8 == 3)
        #expect(Self.order(w) == "ABXC" && w.selected == 3 && w.workspace(of: 3) == "Build")
        // After a given tab, in its workspace; in the background the selection stays.
        let r9 = w.insert(SavedTab(title: "D", panes: Self.leaf("D")), after: 0, background: true)
        #expect(r9 == 1)
        #expect(Self.order(w) == "ADBXC" && w.selected == 4 && w.workspace(of: 1) == "Default")
    }

    @Test func closingATabSelectsItsNeighbourInItsWorkspace() {
        var w = Self.window([("A", nil), ("B", nil), ("C", nil)], selected: 1)
        let r10 = w.remove(1)
        #expect(r10?.title == "B")
        #expect(Self.order(w) == "AC" && w.selected == 1 && w.tabs[1].front == true)
        w.remove(1)
        #expect(Self.order(w) == "A" && w.selected == 0)
        // A window's last tab doesn't close this way.
        let r11 = w.remove(0)
        #expect(r11 == nil)
        // The last tab of a workspace: the next workspace shows.
        var x = Self.window([("A", "Default"), ("X", "Build"), ("Y", "Ops")], selected: 1)
        x.remove(1)
        #expect(Self.order(x) == "AY" && x.workspaces == ["Default", "Ops"] && x.selected == 1)
    }

    @Test func movingATabGoesRoundPastEitherEndWithinItsWorkspace() {
        var w = Self.window([("A", nil), ("B", nil), ("C", nil)])
        let r12 = w.moveTab(0, by: 1)
        #expect(r12)
        #expect(Self.order(w) == "BAC" && w.selected == 1)
        w.moveTab(1, by: -2)
        #expect(Self.order(w) == "BCA" && w.selected == 2)
        w.moveTab(2, by: 1)
        #expect(Self.order(w) == "ABC" && w.selected == 0)
        // Another tab moving past the selected one: the selection follows its tab.
        w.moveTab(1, by: -1)
        #expect(Self.order(w) == "BAC" && w.selected == 1)
        // Workspaces stay together, and a tab alone in its own can't move.
        var x = Self.window([("A", "Default"), ("B", "Default"), ("X", "Build"), ("Y", "Build")])
        x.moveTab(3, by: 1)
        #expect(Self.order(x) == "ABYX")
        var alone = Self.window([("A", "Default"), ("X", "Build")])
        let r13 = alone.moveTab(1, by: 1)
        #expect(!r13)
    }

    @Test func aTabMovedToAnotherWorkspaceIsItsFront() {
        var w = Self.window([("A", "Default"), ("B", "Default"), ("X", "Build")], selected: 1)
        let r14 = w.moveTab(1, toWorkspace: "Build")
        #expect(r14 == 2)
        #expect(Self.order(w) == "AXB" && w.selected == 2 && w.tabs[2].front == true && w.tabs[1].front == nil)
        #expect(w.front(of: "Default") == 0)
        // From behind into the workspace showing: you stay on your tab.
        w.moveTab(0, toWorkspace: "Build")
        #expect(Self.order(w) == "XBA" && w.selected == 1 && w.front(of: "Build") == 1)
        #expect(w.workspaces == ["Build"])
        // To a workspace that isn't there yet: it is now.
        w.moveTab(2, toWorkspace: "Ops")
        #expect(w.workspaces == ["Build", "Ops"] && w.front(of: "Ops") == 2)
        let r15 = w.moveTab(2, toWorkspace: "Ops")
        #expect(r15 == nil)
    }

    @Test func selectingATabMakesItItsWorkspacesFront() {
        var w = Self.window([("A", "Default"), ("B", "Default"), ("X", "Build")], selected: 0)
        w.select(1)
        w.select(2)
        #expect(w.selected == 2 && w.front(of: "Default") == 1 && w.activeWorkspace == "Build")
    }
}
