import AppKit
import LiberttyCore

/// One quiet SSH channel for the workspace visible in this window. UI state
/// and acknowledgements live on the main thread. The reader blocks off-main;
/// writes go in order and never block a pane or prompt for an SSH password.
final class WorkspaceViewLink {
    let workspace: UUID
    private let address: DaemonAddress
    private weak var controller: TerminalWindowController?
    private let writer = DispatchQueue(label: "libertty.workspace-view")
    private var connection: Connection?
    private var attempt: UUID?
    private var retryAfter = Date.distantPast
    private var revision: UUID?
    private var lastLocal: WorkspaceView?
    private var pending: WorkspaceView?
    private var inFlight: WorkspaceView?
    private var unapplied: WorkspaceView?
    private var closing = Set<String>()
    private var peerClosed = Set<String>()
    private var supportsTrees = false

    func didClose(_ panes: [TerminalView]) {
        closing.formUnion(panes.compactMap(\.session.persistentID))
    }

    init(workspace: UUID, address: DaemonAddress, controller: TerminalWindowController) {
        self.workspace = workspace
        self.address = address
        self.controller = controller
    }

    deinit { connection?.close() }

    func stop() {
        attempt = nil
        connection?.close()
        connection = nil
    }

    func refresh() {
        guard let controller, controller.currentSharedWorkspace == workspace else { return }
        let local = controller.workspaceView
        if attempt == nil {
            guard let local, Date() >= retryAfter else { return }
            connect(seed: local)
            return
        }
        observe(local)
        if pending == nil, inFlight == nil { applyReceived() }
        sendPending()
    }

    private func observe(_ local: WorkspaceView?) {
        guard let local, local != lastLocal else { return }
        // Unparking a pane makes a tree observable again. A newer host
        // tree deferred while it was parked must be installed first.
        if lastLocal?.tabs == nil, local.tabs != nil, unapplied?.tabs != nil {
            lastLocal = local
            return
        }
        lastLocal = local
        pending = local
        unapplied = nil
    }

    private func connect(seed: WorkspaceView) {
        let token = UUID()
        attempt = token
        revision = nil
        pending = nil
        inFlight = nil
        unapplied = nil
        lastLocal = seed
        let watch = WorkspaceViewRequest(workspace: workspace, view: seed)
        DispatchQueue.global(qos: .utility).async { [weak self, address] in
            var delay: TimeInterval = 2
            defer {
                let retry = Date().addingTimeInterval(delay)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.attempt == token else { return }
                    self.retryAfter = retry
                    self.stop()
                }
            }
            guard let c = address.connect() else { return }
            defer { c.close() }
            c.setSendTimeout(5)
            c.setReceiveTimeout(5)
            guard c.send(.hello, json: ["version": Wire.version, "client": "workspace view"]),
                  let hello = c.receive(), hello.kind == .welcome else { return }
            guard (hello.json["features"] as? [String])?.contains("workspaceViews") == true else { delay = 60; return }
            guard c.send(.workspaceView, encoding: watch) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.attempt == token else { c.close(); return }
                self.supportsTrees = (hello.json["features"] as? [String])?.contains("workspaceTrees") == true
                self.connection = c
            }
            while let frame = c.receive(), frame.kind == .event, let update = frame.decode(WorkspaceViewUpdate.self) {
                c.setReceiveTimeout(0)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.attempt == token else { return }
                    self.received(update)
                }
            }
        }
    }

    private func received(_ update: WorkspaceViewUpdate) {
        guard let controller, controller.currentSharedWorkspace == workspace else { return }
        guard update.view.validStructure else { connection?.close(); return }
        if let ids = update.closing { peerClosed.formUnion(ids) }
        observe(controller.workspaceView)
        // A local edit sampled while handling an unsolicited broadcast
        // still belongs to the revision shown before that broadcast.
        if !update.reply { sendPending() }
        revision = update.revision
        if update.reply {
            // A later local snapshot based on a rejected tree is stale too.
            if let sent = inFlight, let tree = sent.tabs, tree != update.view.tabs {
                pending = nil
                closing.removeAll()
            }
            inFlight = nil
        }
        if inFlight == nil, pending == update.view { pending = nil }
        if inFlight == nil, pending == nil {
            unapplied = update.view
            applyReceived()
        }
        sendPending()
    }

    private func applyReceived() {
        guard let view = unapplied, let controller, controller.applyWorkspaceView(view, closing: peerClosed) else { return }
        lastLocal = controller.workspaceView ?? view
        if view.tabs != nil && lastLocal?.tabs == nil { return }
        peerClosed.removeAll()
        unapplied = nil
    }

    private func sendPending() {
        guard inFlight == nil, let view = pending, let revision, let connection else { return }
        pending = nil
        var request = WorkspaceViewRequest(workspace: workspace, view: view, revision: revision)
        if !supportsTrees { request.view.tabs = nil }
        inFlight = request.view
        if let tabs = request.view.tabs, !closing.isEmpty {
            request.closing = closing.subtracting(tabs.flatMap(\.sessions))
            closing.removeAll()
        }
        let change = request
        writer.async {
            if !connection.send(.workspaceView, encoding: change) { connection.close() }
        }
    }
}

extension TerminalWindowController {
    var currentSharedWorkspace: UUID? {
        guard host != nil, !isHiddenForUndo, !closedForGood, workspaces.indices.contains(activeWorkspace) else { return nil }
        return workspaces[activeWorkspace].id
    }

    var workspaceView: WorkspaceView? {
        guard focusedFloatingPane == nil, let pane = selectedTab.focusedLeaf as? TerminalView,
              let id = pane.session.persistentID, let split = selectedTab.container,
              split.contains(pane), split.zoomed == nil || split.zoomed === pane else { return nil }
        let terminals = tabs.filter(\.isTerminal)
        guard terminals.allSatisfy({ $0.panes.allSatisfy { $0.session.hasConnectedOnce && !$0.session.hasExited } }) else { return nil }
        var view = WorkspaceView(session: id, zoomed: split.zoomed != nil)
        let trees = terminals.compactMap { $0.sharedTab }
        if trees.count == terminals.count {
            view.tabs = trees
            if !view.validStructure { view.tabs = nil }
        }
        return view
    }

    func refreshWorkspaceView() {
        guard let id = currentSharedWorkspace, let host else { stopWorkspaceView(); return }
        if sharedViewLink?.workspace != id {
            stopWorkspaceView()
            sharedViewLink = WorkspaceViewLink(workspace: id, address: host.quietAddress, controller: self)
        }
        sharedViewLink?.refresh()
    }

    func stopWorkspaceView() {
        sharedViewLink?.stop()
        sharedViewLink = nil
    }

    /// Only a single visible terminal in this workspace may be targeted.
    /// Never activate the application, raise its window, or unpark a pane.
    func applyWorkspaceView(_ view: WorkspaceView, closing: Set<String>) -> Bool {
        guard let local = workspaceView else { return false }
        if local == view { return true }
        if local.tabs == nil, local.session == view.session, local.zoomed == view.zoomed { return true }
        guard focusedFloatingPane == nil, selectedTab.focusedLeaf is TerminalView,
              window?.attachedSheet == nil, !(window?.firstResponder is NSTextView) else { return false }
        if let shared = view.tabs, shared != local.tabs, local.tabs != nil {
            guard installSharedTabs(shared, selected: view.session, closing: closing) else { return false }
        }
        let matches = tabs.flatMap { tab in tab.panes.filter { $0.session.persistentID == view.session }.map { (tab, $0) } }
        guard matches.count == 1, let (tab, pane) = matches.first, let split = tab.container,
              !view.zoomed || split.views.count > 1 else { return false }
        if tab !== selectedTab { select(tab) }
        if let previous = split.zoomed, previous !== pane || !view.zoomed { split.toggleZoom(previous) }
        if view.zoomed && split.zoomed == nil { split.toggleZoom(pane) }
        focusLeaf(pane)
        updateSidebar()
        return true
    }
}

private extension TerminalTab {
    /// A mixed document split or a parked pane has Mac-local state. Keep
    /// focus sync, and wait for an unambiguous terminal tree to share geometry.
    var sharedTab: SavedTab? {
        guard let container, parked.isEmpty, documentPanes.isEmpty else { return nil }
        // Finish split animations before sampling ratios, including background tabs.
        guard let pane = focusedPane, container.contains(pane) else { return nil }
        func tree(_ node: PaneNode) -> SavedPane {
            if let terminal = node.pane as? TerminalView { return SavedPane(session: terminal.session.persistentID) }
            return SavedPane(axis: node.axis == .horizontal ? "h" : "v", ratio: Double(node.ratio),
                             children: node.children.map(tree))
        }
        let title = SavedTab.displayTitle(titleOverride)
        return SavedTab(title: title.isEmpty ? nil : title, panes: tree(container.root))
    }
}

private extension TerminalWindowController {
    /// Stage every attachment and validate every tree before moving views.
    /// Reuse each existing tab at most once, including when a pane changes tabs.
    func installSharedTabs(_ shared: [SavedTab], selected: String, closing: Set<String>) -> Bool {
        guard let host else { return false }
        let old = tabs.filter(\.isTerminal)
        var panes: [String: TerminalView] = [:]
        for pane in old.flatMap(\.panes) {
            guard let id = pane.session.persistentID, panes[id] == nil else { return false }
            panes[id] = pane
        }
        let wanted = Set(shared.flatMap(\.sessions))
        let source = focusedTerminal
        for id in wanted where panes[id] == nil {
            guard let session = try? TerminalSession.reattach(id, host: host, size: source.session.size,
                                                             workingDirectory: nil, config: config, createIfMissing: false),
                  let pane = try? TerminalView(session: session, config: config) else { return false }
            pane.fontSize = source.fontSize
            adopt(pane)
            panes[id] = pane
        }
        func node(_ saved: SavedPane) -> PaneNode? {
            if let id = saved.session { return panes[id].map(PaneNode.init(pane:)) }
            guard let children = saved.children, children.count == 2, let ratio = saved.ratio,
                  let first = node(children[0]), let second = node(children[1]) else { return nil }
            return PaneNode(axis: saved.axis == "v" ? .vertical : .horizontal, ratio: CGFloat(ratio), first: first, second: second)
        }
        let roots = shared.compactMap { $0.panes.flatMap(node) }
        guard roots.count == shared.count, let target = panes[selected],
              let index = roots.firstIndex(where: { $0.find(target) != nil }) else { return false }
        var available = old
        var ordered: [TerminalTab] = []
        for (saved, root) in zip(shared, roots) {
            let tab: TerminalTab
            if let match = available.firstIndex(where: { tab in tab.panes.contains { root.find($0) != nil } }) {
                tab = available.remove(at: match)
                if tab.sharedTab?.panes != saved.panes {
                    tab.broadcasting = false
                    tab.container?.installSharedTree(root)
                }
            } else {
                tab = TerminalTab(root: root, focused: nil)
            }
            tab.titleOverride = saved.title ?? ""
            if root.find(target) != nil { tab.focusedPane = target }
            else if tab.focusedPane.map({ root.find($0) == nil }) ?? true { tab.focusedPane = tab.panes.first }
            ordered.append(tab)
        }
        let front = ordered[index]
        // Document-only tabs keep their local slots.
        for (position, tab) in tabs.enumerated() where !tab.isTerminal {
            ordered.insert(tab, at: min(position, ordered.count))
        }
        tabs = ordered
        select(front, read: false)
        syncActiveWorkspace()
        updateBroadcastBorders()
        for (id, pane) in panes where !wanted.contains(id) {
            PictureInPicture.paneClosed(pane)
            Notifier.shared.clear(pane: pane.paneID)
            pane.session.leaveMirror(closed: closing.contains(id))
        }
        return true
    }
}
