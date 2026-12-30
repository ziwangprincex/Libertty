#if os(Linux)
import FoundationEssentials  // not Foundation: on Linux that brings 45 MB of ICU
#else
import Foundation
#endif

// The layout: windows, their workspaces and tabs, each terminal tab's split
// tree, the panes parked out of it. The app saves it (windows.json) and
// hands each machine's windows to that machine's liberttyd, which reads it
// (`+layout`, `+tabs`) and keeps it across a takeover and on disk.
//
// The JSON is the format windows.json has always had: the names here are
// its keys. What a liberttyd keeps it decodes, but keeps the bytes too, so a
// newer app's fields it doesn't know go back to that app untouched.
//
// Leaves are numbered in reading order (a split's first child before its
// second); a tab's focused and zoomed pane and a parked pane's anchor are
// such numbers. Every operation below keeps them pointing at the same panes.

/// Everything saved: the windows, and when.
public struct SavedState: Codable, Sendable, Equatable {
    public var version = 1
    public var windows: [SavedWindow] = []
    /// When it was saved: of two copies (the file, liberttyd's), the newer
    /// one is what the user last saw.
    public var savedAt: Double?

    public init(version: Int = 1, windows: [SavedWindow] = [], savedAt: Double? = nil) {
        self.version = version
        self.windows = windows
        self.savedAt = savedAt
    }
}

public struct SavedWindow: Codable, Sendable, Equatable {
    public var frame: String
    public var sidebar: Bool
    public var inspector: Bool
    public var fontSize: Double?
    public var selected: Int
    public var tabs: [SavedTab]
    /// The ssh destination the window's sessions run on (nil: this Mac).
    public var host: String?
    /// The sidebar's groups folded away (`sidebar-group`), by id.
    public var collapsedGroups: [String]?

    public init(frame: String, sidebar: Bool, inspector: Bool, fontSize: Double? = nil, selected: Int,
                tabs: [SavedTab], host: String? = nil, collapsedGroups: [String]? = nil) {
        self.frame = frame
        self.sidebar = sidebar
        self.inspector = inspector
        self.fontSize = fontSize
        self.selected = selected
        self.tabs = tabs
        self.host = host
        self.collapsedGroups = collapsedGroups
    }
}

public struct SavedTab: Codable, Sendable, Equatable {
    public var title: String?
    public var paneTitle: String?
    public var document: String?
    public var panes: SavedPane?
    /// Leaf index (reading order) of the focused / zoomed pane.
    public var focused: Int?
    public var zoomed: Int?
    /// Panes parked (taken out of the split, running on): where each stood.
    public var parked: [SavedParked]?
    /// The workspace (named set of tabs) it belongs to; nil: the only one.
    /// A window's tabs are saved grouped by workspace, in order.
    public var workspace: String?
    /// Stable across Macs that restore this workspace on the same host.
    public var workspaceID: UUID?
    /// The front tab of its workspace.
    public var front: Bool?
    /// The git worktree it was made in (New Tab in Worktree…).
    public var worktree: WorktreeInfo?
    /// Muted (Mute Tab); nil: not.
    public var muted: Bool?
    /// Marked unread (Mark Tab as Unread); nil: not.
    public var unread: Bool?

    public init(title: String? = nil, paneTitle: String? = nil, document: String? = nil, panes: SavedPane? = nil,
                focused: Int? = nil, zoomed: Int? = nil, parked: [SavedParked]? = nil, workspace: String? = nil,
                front: Bool? = nil, worktree: WorktreeInfo? = nil, muted: Bool? = nil, unread: Bool? = nil) {
        self.title = title
        self.paneTitle = paneTitle
        self.document = document
        self.panes = panes
        self.focused = focused
        self.zoomed = zoomed
        self.parked = parked
        self.workspace = workspace
        self.front = front
        self.worktree = worktree
        self.muted = muted
        self.unread = unread
    }
}

public struct SavedParked: Codable, Sendable, Equatable {
    public var pane: SavedPane
    /// The leaf (reading order) it stood beside, and on which side.
    public var anchor: Int?
    public var side: String?
    /// Shown live in a corner of the split, and which corner.
    public var card: Bool?
    public var corner: String?
    /// A floating pane's frame (x, y, width, height as fractions of the
    /// split), and whether it was minimized.
    public var float: [Double]?
    public var floatMinimized: Bool?

    public init(pane: SavedPane, anchor: Int? = nil, side: String? = nil, card: Bool? = nil, corner: String? = nil,
                float: [Double]? = nil, floatMinimized: Bool? = nil) {
        self.pane = pane
        self.anchor = anchor
        self.side = side
        self.card = card
        self.corner = corner
        self.float = float
        self.floatMinimized = floatMinimized
    }
}

public struct SavedPane: Codable, Sendable, Equatable {
    // A leaf: a terminal…
    public var session: String?
    public var directory: String?
    /// Its own text size (⌘+/⌘− are per pane); nil: the window's.
    public var fontSize: Double?
    // …or a split.
    public var axis: String?
    public var ratio: Double?
    public var children: [SavedPane]?
    // …or a document beside a terminal: a file's path, or a page's address.
    public var document: String?
    /// What ran in it when its window closed, to start again when the
    /// window comes back: a program's recorded resume command (OSC 7577),
    /// its arguments as they are, and the directory it ran in.
    public var resume: [String]?
    public var resumeCwd: String?
    /// Or an agent conversation's resume line (`claude --resume …`), as the
    /// hooks recorded it (resume-agents).
    public var resumeCommand: String?

    public init(session: String? = nil, directory: String? = nil, document: String? = nil,
                axis: String? = nil, ratio: Double? = nil, children: [SavedPane]? = nil,
                resume: [String]? = nil, resumeCwd: String? = nil, resumeCommand: String? = nil) {
        self.session = session
        self.directory = directory
        self.document = document
        self.axis = axis
        self.ratio = ratio
        self.children = children
        self.resume = resume
        self.resumeCwd = resumeCwd
        self.resumeCommand = resumeCommand
    }

    fileprivate mutating func clearFontSizes() {
        fontSize = nil
        if var nodes = children {
            for i in nodes.indices { nodes[i].clearFontSizes() }
            children = nodes
        }
    }

    public var isLeaf: Bool { children == nil }

    /// Its leaves in reading order.
    public var leaves: [SavedPane] {
        guard let children else { return [self] }
        return children.flatMap(\.leaves)
    }

    /// This pane with sessions outside `detached` dropped (a fresh shell in
    /// their folder instead), and documents only with `documents`. Nil when
    /// nothing of it is left.
    public func keeping(_ detached: Set<String>, documents: Bool) -> SavedPane? {
        if let children {
            let kept = children.compactMap { $0.keeping(detached, documents: documents) }
            guard kept.count == children.count else { return kept.first }
            var copy = self
            copy.children = kept
            return copy
        }
        if document != nil { return documents ? self : nil }
        var copy = self
        if let id = session, !detached.contains(id) { copy.session = nil }
        return copy
    }
}

/// The git worktree a tab was made in (New Tab in Worktree…): the
/// repository it was made from, its folder, and its branch.
public struct WorktreeInfo: Codable, Sendable, Equatable {
    public var root: String
    public var path: String
    public var branch: String

    public init(root: String, path: String, branch: String) {
        self.root = root
        self.path = path
        self.branch = branch
    }
}

/// Where a new pane goes beside another, and where a parked one stood.
public enum LayoutSide: String, Codable, Sendable, CaseIterable {
    case left, right, up, down

    /// "h": side by side; "v": stacked.
    public var axis: String { self == .left || self == .right ? "h" : "v" }
    /// The new pane is its split's first child (left of, or above, the other).
    public var first: Bool { self == .left || self == .up }
}

// MARK: - Windows

extension SavedWindow {
    /// The name a window's single workspace goes by when it was never named.
    public static let defaultWorkspace = "Default"

    /// Whether any of its panes' sessions is among `live`: a window whose
    /// programs have all ended isn't worth bringing back as fresh shells.
    public func livesIn(_ live: Set<String>) -> Bool {
        tabs.contains { !$0.sessions.isDisjoint(with: live) }
    }

    /// What of it Connect to Host brings back: nil unless one of its
    /// sessions runs there with no window showing it (`detached`). A
    /// session some window shows gets a fresh shell in its place rather
    /// than a second window on it; another Mac's documents (`documents`
    /// false) stay on that Mac.
    public func forConnect(detached: Set<String>, documents: Bool) -> SavedWindow? {
        guard livesIn(detached) else { return nil }
        var copy = self
        copy.tabs = []
        for (i, tab) in tabs.enumerated() {
            if tab.document != nil, !documents { continue }
            var kept = tab
            if tab.document == nil {
                guard let panes = tab.panes?.keeping(detached, documents: documents) else { continue }
                kept.panes = panes
                // Parked panes come back only if their session is there to attach to.
                kept.parked = tab.parked?.compactMap { entry in
                    entry.pane.keeping(detached, documents: documents).flatMap {
                        $0.session != nil ? SavedParked(pane: $0, anchor: nil, side: entry.side, card: entry.card, corner: entry.corner) : nil
                    }
                }
                // Leaf numbers count the documents that stayed behind.
                if !documents { kept.focused = nil; kept.zoomed = nil }
            }
            if i == selected { copy.selected = copy.tabs.count }
            copy.tabs.append(kept)
        }
        copy.selected = min(copy.selected, max(0, copy.tabs.count - 1))
        return copy.tabs.isEmpty ? nil : copy
    }

    /// A second Mac joining a host workspace starts with its own display
    /// settings; directory and split geometry still describe host sessions.
    public mutating func useLocalAppearance(sidebar: Bool, inspector: Bool) {
        frame = ""
        self.sidebar = sidebar
        self.inspector = inspector
        collapsedGroups = nil
        fontSize = nil
        for i in tabs.indices {
            tabs[i].panes?.clearFontSizes()
            if var parked = tabs[i].parked {
                for j in parked.indices { parked[j].pane.clearFontSizes() }
                tabs[i].parked = parked
            }
        }
    }

    /// The workspace a tab belongs to, by name.
    public func workspace(of tab: Int) -> String {
        tabs.indices.contains(tab) ? (tabs[tab].workspace ?? Self.defaultWorkspace) : Self.defaultWorkspace
    }

    /// Its workspaces' names, in order.
    public var workspaces: [String] {
        var names: [String] = []
        for i in tabs.indices where !names.contains(workspace(of: i)) { names.append(workspace(of: i)) }
        return names
    }

    /// A workspace's tabs (their indices), in order.
    public func tabs(in workspace: String) -> [Int] {
        tabs.indices.filter { self.workspace(of: $0) == workspace }
    }

    /// The workspace showing (the selected tab's).
    public var activeWorkspace: String { workspace(of: selected) }

    /// A workspace's front tab: the one marked front, else the selected
    /// tab if it's there, else its first.
    public func front(of workspace: String) -> Int? {
        let members = tabs(in: workspace)
        return members.first { tabs[$0].front == true } ?? (members.contains(selected) ? selected : members.first)
    }

    /// Bring a tab forward: the window's selected tab, and its workspace's front one.
    public mutating func select(_ tab: Int) {
        guard tabs.indices.contains(tab) else { return }
        let name = workspace(of: tab)
        for i in tabs(in: name) { tabs[i].front = i == tab ? true : nil }
        selected = tab
    }

    /// A new tab after `after` (default: the end of the selected tab's
    /// workspace), in that workspace; brought forward unless `background`.
    /// Its index.
    @discardableResult
    public mutating func insert(_ tab: SavedTab, after: Int? = nil, background: Bool = false) -> Int {
        let anchor = after.flatMap { tabs.indices.contains($0) ? $0 : nil } ?? tabs(in: activeWorkspace).last
        var tab = tab
        tab.front = nil
        guard let anchor else {
            tabs.append(tab)
            select(tabs.count - 1)
            return tabs.count - 1
        }
        tab.workspace = tabs[anchor].workspace
        tabs.insert(tab, at: anchor + 1)
        if selected > anchor { selected += 1 }
        if !background { select(anchor + 1) }
        return anchor + 1
    }

    /// Close a tab: its workspace's front passes to the tab beside it, and
    /// a workspace left with nothing in it is gone. The tab, or nil when it
    /// was the window's last (a window isn't left empty: close it instead).
    @discardableResult
    public mutating func remove(_ tab: Int) -> SavedTab? {
        guard tabs.indices.contains(tab), tabs.count > 1 else { return nil }
        let name = workspace(of: tab)
        let members = tabs(in: name)
        let wasFront = front(of: name) == tab
        let wasSelected = selected == tab
        let removed = tabs.remove(at: tab)
        if selected > tab { selected -= 1 }
        // Its neighbour in the same workspace, the next one if there is.
        let k = members.firstIndex(of: tab)!
        let neighbour = k + 1 < members.count ? members[k + 1] - 1 : (k > 0 ? members[k - 1] : nil)
        if wasFront, let neighbour { tabs[neighbour].front = true }
        if wasSelected {
            if let neighbour {
                selected = neighbour
            } else {
                // Its workspace is gone: the next one's front tab (the tab
                // now where it was is that one's first), else the last one's.
                let next = tab < tabs.count ? workspace(of: tab) : workspace(of: tabs.count - 1)
                selected = front(of: next) ?? 0
            }
        }
        selected = min(max(0, selected), tabs.count - 1)
        return removed
    }

    /// `move_tab:N`: a tab `offset` places along its workspace's tabs,
    /// round again past either end. False when there's nowhere to go.
    @discardableResult
    public mutating func moveTab(_ tab: Int, by offset: Int) -> Bool {
        guard tabs.indices.contains(tab) else { return false }
        let members = tabs(in: workspace(of: tab))
        guard members.count > 1, let k = members.firstIndex(of: tab) else { return false }
        let to = ((k + offset) % members.count + members.count) % members.count
        guard to != k else { return false }
        let wasSelected = selected == tab
        let selectedTab = selected
        let moving = tabs.remove(at: tab)
        // Workspaces are kept together: its new place is among its own.
        let target = members[to] - (members[to] > tab ? 1 : 0)
        let at = to > k ? target + 1 : target
        tabs.insert(moving, at: at)
        if wasSelected {
            selected = at
        } else {
            var s = selectedTab
            if s > tab { s -= 1 }
            if s >= at { s += 1 }
            selected = s
        }
        return true
    }

    /// A tab into another workspace, as its last tab and its front one; a
    /// workspace left with nothing is gone. The tab's new index, or nil
    /// when there's nothing to do.
    @discardableResult
    public mutating func moveTab(_ tab: Int, toWorkspace name: String) -> Int? {
        guard tabs.indices.contains(tab), workspace(of: tab) != name else { return nil }
        let wasSelected = selected == tab
        // Into the workspace showing, from behind: its front stays the tab you're on.
        let intoShowing = !wasSelected && activeWorkspace == name
        let from = workspace(of: tab)
        var moving = tabs[tab]
        let fromMembers = tabs(in: from)
        if front(of: from) == tab, fromMembers.count > 1 {
            let k = fromMembers.firstIndex(of: tab)!
            tabs[fromMembers[k + 1 < fromMembers.count ? k + 1 : k - 1]].front = true
        }
        tabs.remove(at: tab)
        if selected > tab { selected -= 1 }
        moving.workspace = name == Self.defaultWorkspace && !workspaces.contains(where: { $0 != Self.defaultWorkspace }) ? nil : name
        moving.front = nil
        let members = tabs(in: name)
        let at = (members.last ?? (tabs.count - 1)) + 1
        tabs.insert(moving, at: at)
        if wasSelected {
            selected = at
        } else if selected >= at {
            selected += 1
        }
        // It's its workspace's front now (the window's selected tab too, if it was).
        if !intoShowing {
            for i in tabs(in: name) { tabs[i].front = i == at ? true : nil }
        }
        return at
    }
}

// MARK: - Tabs: the split tree

extension SavedTab {
    /// Its panes in reading order (a document tab has none).
    public var leaves: [SavedPane] { panes?.leaves ?? [] }

    /// Every session it runs: in the split and parked.
    public var sessions: Set<String> {
        Set((leaves + (parked ?? []).flatMap(\.pane.leaves)).compactMap(\.session))
    }

    /// The leaf running `session`.
    public func leaf(session: String) -> Int? { leaves.firstIndex { $0.session == session } }

    /// Split leaf `index`: `pane` goes toward `side`, with `share` of the
    /// place. The zoom ends, as it does in the window. The new pane's index.
    @discardableResult
    public mutating func split(_ index: Int, with pane: SavedPane, toward side: LayoutSide, share: Double = 0.5,
                               focus: Bool = true) -> Int? {
        let added = -1
        return rebuild(focusing: focus ? added : nil, zoom: .clear) { tree in
            tree.replacing(leaf: index) { old in
                let new = LayoutNode.leaf(pane, added)
                let ratio = min(0.9, max(0.1, side.first ? share : 1 - share))
                return .split(axis: side.axis, ratio: ratio, side.first ? new : old, side.first ? old : new)
            }
        }.flatMap { $0[added] }
    }

    /// Close leaf `index`: its sibling takes the place. The focus, if it
    /// was there, goes to the pane that took it, the nearest in reading
    /// order. The pane, or nil when it's the last one.
    @discardableResult
    public mutating func remove(_ index: Int) -> SavedPane? {
        let all = leaves
        guard all.count > 1, all.indices.contains(index) else { return nil }
        let heir = LayoutNode(panes!).heir(of: index)
        guard rebuild(focusing: focused == index ? heir : nil, zoom: zoomed == index ? .clear : .keep, { tree in
            tree.removing(leaf: index)
        }) != nil else { return nil }
        return all[index]
    }

    /// Two leaves trade places, each place keeping its size; the focus
    /// stays with the pane it was on, the zoom ends.
    public mutating func swap(_ a: Int, _ b: Int) {
        let all = leaves
        guard a != b, all.indices.contains(a), all.indices.contains(b) else { return }
        rebuild(zoom: .clear) { tree in
            tree.mapLeaves { pane, token in
                token == a ? .leaf(all[b], b) : token == b ? .leaf(all[a], a) : .leaf(pane, token)
            }
        }
    }

    /// Leaf `index` leaves its place and goes beside `target`, toward
    /// `side`, halving `target`'s place.
    public mutating func move(_ index: Int, beside target: Int, toward side: LayoutSide) {
        let all = leaves
        guard index != target, all.indices.contains(index), all.indices.contains(target) else { return }
        rebuild(zoom: .clear) { tree in
            tree.removing(leaf: index)?.replacing(leaf: target) { old in
                let moved = LayoutNode.leaf(all[index], index)
                return .split(axis: side.axis, ratio: 0.5, side.first ? moved : old, side.first ? old : moved)
            }
        }
    }

    /// Fill the tab with leaf `index`, or with nil go back. One pane alone isn't zoomed.
    public mutating func zoom(_ index: Int?) {
        guard let index else { zoomed = nil; return }
        zoomed = leaves.count > 1 && leaves.indices.contains(index) ? index : nil
    }

    /// Give leaf `index` the keyboard.
    public mutating func focus(_ index: Int) {
        if leaves.indices.contains(index) { focused = index }
    }

    /// Move the divider on leaf `index`'s `side` by `fraction` of its
    /// split's extent (the nearest enclosing split along that axis),
    /// keeping each side at least a tenth.
    public mutating func resize(_ index: Int, toward side: LayoutSide, by fraction: Double) {
        guard let panes, leaves.indices.contains(index) else { return }
        self.panes = LayoutNode(panes).resizing(leaf: index, axis: side.axis,
                                                by: side == .right || side == .down ? fraction : -fraction).saved
    }

    /// Even out the panes: a split's share follows how many panes lie along
    /// its axis on each side (three side by side get a third each).
    public mutating func equalize() {
        guard let panes else { return }
        self.panes = LayoutNode(panes).equalized().saved
    }

    /// Take leaf `index` out of the split, running on (park): it's kept
    /// with the pane it stood beside and on which side, for putting back.
    @discardableResult
    public mutating func park(_ index: Int) -> Bool {
        guard leaves.count > 1, leaves.indices.contains(index), let panes else { return false }
        let tree = LayoutNode(panes)
        let heir = tree.heir(of: index)
        let side = tree.side(of: index)
        let pane = leaves[index]
        // Parked first, so its anchor is remapped with the others.
        parked = (parked ?? []) + [SavedParked(pane: pane, anchor: heir, side: side.rawValue)]
        rebuild(focusing: focused == index ? heir : nil, zoom: zoomed == index ? .clear : .keep) { $0.removing(leaf: index) }
        return true
    }

    /// Put parked pane `entry` back where it stood (beside leaf 0 if that
    /// pane is gone). Its leaf index.
    @discardableResult
    public mutating func unpark(_ entry: Int) -> Int? {
        guard var list = parked, list.indices.contains(entry), panes != nil else { return nil }
        let back = list.remove(at: entry)
        parked = list.isEmpty ? nil : list
        let anchor = back.anchor.flatMap { leaves.indices.contains($0) ? $0 : nil } ?? 0
        return split(anchor, with: back.pane, toward: back.side.flatMap(LayoutSide.init(rawValue:)) ?? .right)
    }

    enum ZoomChange { case keep, clear }

    /// Apply `change` to the numbered tree, then renumber the focus, the
    /// zoom and the parked panes' anchors to where their panes went (a
    /// removed pane's: nil; `focusing` names a token to focus instead). The
    /// tokens' new indices, or nil when nothing changed.
    @discardableResult
    mutating func rebuild(focusing: Int? = nil, zoom: ZoomChange, _ change: (LayoutNode) -> LayoutNode?) -> [Int: Int]? {
        guard let panes, let changed = change(LayoutNode(panes)) else { return nil }
        var map: [Int: Int] = [:]
        for (i, token) in changed.tokens.enumerated() { map[token] = i }
        self.panes = changed.saved
        focused = (focusing ?? focused).flatMap { map[$0] } ?? focused.flatMap { map[$0] } ?? 0
        zoomed = zoom == .clear ? nil : zoomed.flatMap { map[$0] }
        if changed.tokens.count < 2 { zoomed = nil }
        parked = parked.map { $0.map { var p = $0; p.anchor = p.anchor.flatMap { map[$0] }; return p } }
        return map
    }
}

/// A split tree whose leaves carry the index they had before a change
/// (a token; a new leaf's is negative), so the change's renumbering can
/// be read off it after.
indirect enum LayoutNode {
    case leaf(SavedPane, Int)
    case split(axis: String, ratio: Double, LayoutNode, LayoutNode)

    init(_ pane: SavedPane) {
        var next = 0
        func build(_ p: SavedPane) -> LayoutNode {
            if let c = p.children, c.count == 2 {
                return .split(axis: p.axis ?? "h", ratio: p.ratio ?? 0.5, build(c[0]), build(c[1]))
            }
            if let c = p.children, let only = c.first { return build(only) }
            defer { next += 1 }
            return .leaf(p, next)
        }
        self = build(pane)
    }

    var saved: SavedPane {
        switch self {
        case .leaf(let pane, _): return pane
        case .split(let axis, let ratio, let a, let b):
            return SavedPane(axis: axis, ratio: ratio, children: [a.saved, b.saved])
        }
    }

    var tokens: [Int] {
        switch self {
        case .leaf(_, let t): return [t]
        case .split(_, _, let a, let b): return a.tokens + b.tokens
        }
    }

    func mapLeaves(_ f: (SavedPane, Int) -> LayoutNode) -> LayoutNode {
        switch self {
        case .leaf(let pane, let t): return f(pane, t)
        case .split(let axis, let ratio, let a, let b): return .split(axis: axis, ratio: ratio, a.mapLeaves(f), b.mapLeaves(f))
        }
    }

    func replacing(leaf token: Int, with f: (LayoutNode) -> LayoutNode) -> LayoutNode? {
        guard tokens.contains(token) else { return nil }
        return mapLeaves { pane, t in t == token ? f(.leaf(pane, t)) : .leaf(pane, t) }
    }

    /// Without leaf `token`: its sibling takes the parent's place. Nil when
    /// it's the only leaf, or not here.
    func removing(leaf token: Int) -> LayoutNode? {
        guard case .split(let axis, let ratio, let a, let b) = self, tokens.contains(token) else { return nil }
        if case .leaf(_, let t) = a, t == token { return b }
        if case .leaf(_, let t) = b, t == token { return a }
        if a.tokens.contains(token) { return a.removing(leaf: token).map { .split(axis: axis, ratio: ratio, $0, b) } }
        return b.removing(leaf: token).map { .split(axis: axis, ratio: ratio, a, $0) }
    }

    /// The leaf that takes `token`'s place when it goes: the nearest of
    /// its sibling's, in reading order (the sibling's first leaf if it was
    /// before it, its last if after).
    func heir(of token: Int) -> Int? {
        guard case .split(_, _, let a, let b) = self else { return nil }
        if case .leaf(_, let t) = a, t == token { return b.tokens.first }
        if case .leaf(_, let t) = b, t == token { return a.tokens.last }
        return a.tokens.contains(token) ? a.heir(of: token) : b.heir(of: token)
    }

    /// Which side of its sibling leaf `token` stands on.
    func side(of token: Int) -> LayoutSide {
        guard case .split(let axis, _, let a, let b) = self else { return .right }
        if case .leaf(_, let t) = a, t == token { return axis == "h" ? .left : .up }
        if case .leaf(_, let t) = b, t == token { return axis == "h" ? .right : .down }
        return a.tokens.contains(token) ? a.side(of: token) : b.side(of: token)
    }

    /// The nearest split along `axis` enclosing `token` moves its divider by `delta`.
    func resizing(leaf token: Int, axis: String, by delta: Double) -> LayoutNode {
        func walk(_ node: LayoutNode) -> (LayoutNode, done: Bool) {
            guard case .split(let ax, let ratio, let a, let b) = node else { return (node, false) }
            let inFirst = a.tokens.contains(token)
            guard inFirst || b.tokens.contains(token) else { return (node, false) }
            let (child, done) = walk(inFirst ? a : b)
            if done { return (.split(axis: ax, ratio: ratio, inFirst ? child : a, inFirst ? b : child), true) }
            guard ax == axis else { return (.split(axis: ax, ratio: ratio, inFirst ? child : a, inFirst ? b : child), false) }
            return (.split(axis: ax, ratio: min(0.9, max(0.1, ratio + delta)), a, b), true)
        }
        return walk(self).0
    }

    /// How many panes it lays side by side along `axis`.
    func span(_ axis: String) -> Int {
        guard case .split(let ax, _, let a, let b) = self else { return 1 }
        return ax == axis ? a.span(axis) + b.span(axis) : max(a.span(axis), b.span(axis))
    }

    func equalized() -> LayoutNode {
        guard case .split(let axis, _, let a, let b) = self else { return self }
        let first = a.span(axis), second = b.span(axis)
        return .split(axis: axis, ratio: Double(first) / Double(max(1, first + second)), a.equalized(), b.equalized())
    }
}

// MARK: - Finding things

/// Where a pane is: its window and tab, and its leaf (or, parked, its place
/// among the tab's parked panes).
public struct LayoutPlace: Sendable, Equatable {
    public var window: Int
    public var tab: Int
    public var leaf: Int?
    public var parked: Int?

    public init(window: Int, tab: Int, leaf: Int? = nil, parked: Int? = nil) {
        self.window = window
        self.tab = tab
        self.leaf = leaf
        self.parked = parked
    }
}

extension SavedState {
    /// Every session a window shows (or keeps parked).
    public var sessions: Set<String> { Set(windows.flatMap { $0.tabs.flatMap(\.sessions) }) }

    /// Where `session` is shown, if anywhere.
    public func place(of session: String) -> LayoutPlace? {
        for (w, window) in windows.enumerated() {
            for (t, tab) in window.tabs.enumerated() {
                if let leaf = tab.leaf(session: session) { return LayoutPlace(window: w, tab: t, leaf: leaf) }
                if let p = tab.parked?.firstIndex(where: { $0.pane.leaves.contains { $0.session == session } }) {
                    return LayoutPlace(window: w, tab: t, parked: p)
                }
            }
        }
        return nil
    }
}
