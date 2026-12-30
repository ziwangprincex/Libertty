#if os(Linux)
import FoundationEssentials
#else
import Foundation
#endif

/// The front terminal in a host workspace. Session IDs survive a reconnect
/// and do not depend on a Mac's local tab order, documents or window numbers.
public struct WorkspaceView: Codable, Equatable, Sendable {
    public var session: String
    public var zoomed: Bool
    /// Ordered terminal tabs. Older clients only exchange focus and zoom.
    public var tabs: [SavedTab]?

    public init(session: String, zoomed: Bool, tabs: [SavedTab]? = nil) {
        self.session = session
        self.zoomed = zoomed
        self.tabs = tabs
    }

    /// Only session IDs, split geometry and user-assigned titles can travel
    /// here. In particular, never restore a path or a launch command from a peer.
    public var validStructure: Bool {
        guard let tabs else { return true }
        var seen = Set<String>()
        func valid(_ pane: SavedPane, depth: Int) -> Bool {
            guard depth <= 64 else { return false }
            if let id = pane.session {
                return !id.isEmpty && pane == SavedPane(session: id) && seen.insert(id).inserted
            }
            guard let children = pane.children, children.count == 2,
                  let axis = pane.axis, axis == "h" || axis == "v",
                  let ratio = pane.ratio, ratio > 0, ratio < 1,
                  children.allSatisfy({ valid($0, depth: depth + 1) }) else { return false }
            return pane == SavedPane(axis: axis, ratio: ratio, children: children)
        }
        for tab in tabs {
            guard let root = tab.panes, valid(root, depth: 0), tab == SavedTab(title: tab.title, panes: root),
                  tab.title.map({ SavedTab.displayTitle($0) == $0 }) ?? true else { return false }
            if zoomed && root.session == session { return false }
        }
        return seen.contains(session)
    }

    /// A process may have exited between a checkpoint and the next join.
    /// Collapse its split rather than creating a shell for the old ID.
    func liveView(in live: Set<String>) -> WorkspaceView? {
        guard let tabs else { return live.contains(session) ? self : nil }
        let kept = tabs.compactMap { tab -> SavedTab? in
            var copy = tab
            for (index, leaf) in tab.leaves.enumerated().reversed() where !live.contains(leaf.session ?? "") {
                if copy.leaves.count == 1 { return nil }
                _ = copy.remove(index)
            }
            return SavedTab(title: copy.title, panes: copy.panes)
        }
        guard let first = kept.first?.leaves.first?.session else { return nil }
        let focus = live.contains(session) ? session : first
        let zoom = zoomed && focus == session && !kept.contains { $0.panes?.session == focus }
        return WorkspaceView(session: focus, zoomed: zoom, tabs: kept)
    }
}

extension SavedWindow {
    /// On a fresh connection a Mac's last saved tabs may all be gone. Apply
    /// the host tree before deciding which sessions are available to attach.
    /// Workspaces are contiguous in a saved window. Leave document and parked
    /// panes alone, as the live window does.
    mutating func restoreWorkspaces(_ lookup: (UUID) -> WorkspaceView?) {
        var restored: [SavedTab] = []
        let originalSelection = selected
        var start = 0
        while start < tabs.count {
            let id = tabs[start].workspaceID
            let end = tabs[start...].firstIndex { $0.workspaceID != id } ?? tabs.endIndex
            let group = tabs[start..<end]
            defer { start = end }
            if group.indices.contains(originalSelection) { selected = restored.count + originalSelection - start }
            guard let id, let view = lookup(id), let shared = view.tabs,
                  group.allSatisfy({ tab in
                      tab.document == nil && tab.parked?.isEmpty != false && tab.leaves.allSatisfy { $0.session != nil }
                  }) else {
                restored.append(contentsOf: group)
                continue
            }
            var leaves: [String: SavedPane] = [:]
            for leaf in group.flatMap(\.leaves) {
                if let session = leaf.session { leaves[session] = leaf }
            }
            func localPane(_ node: SavedPane) -> SavedPane {
                if let session = node.session { return leaves[session] ?? node }
                var split = node
                split.children = node.children?.map(localPane)
                return split
            }
            var available = Array(group)
            for tree in shared {
                let sessions = tree.sessions
                let match = available.firstIndex { !$0.sessions.isDisjoint(with: sessions) }
                var tab = match.map { available.remove(at: $0) } ?? SavedTab()
                tab.workspaceID = id
                tab.workspace = group.first?.workspace
                tab.title = tree.title
                tab.panes = tree.panes.map(localPane)
                tab.focused = tree.leaf(session: view.session)
                tab.zoomed = view.zoomed ? tab.focused : nil
                tab.front = tab.focused != nil
                if tab.focused != nil && group.indices.contains(originalSelection) { selected = restored.count }
                restored.append(tab)
            }
        }
        tabs = restored
    }
}

/// The first request watches the workspace. Later requests on that socket
/// compare the revision received by the window before replacing the view.
public struct WorkspaceViewRequest: Codable, Sendable {
    public var workspace: UUID
    public var view: WorkspaceView
    public var revision: UUID?
    public var closing: Set<String>?

    public init(workspace: UUID, view: WorkspaceView, revision: UUID? = nil) {
        self.workspace = workspace
        self.view = view
        self.revision = revision
    }
}

public struct WorkspaceViewUpdate: Codable, Sendable {
    public var revision: UUID
    public var view: WorkspaceView
    public var reply: Bool
    public var closing: Set<String>?
}
