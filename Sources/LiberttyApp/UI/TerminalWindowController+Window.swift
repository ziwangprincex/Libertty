import AppKit
import LiberttyCore

/// The window itself: its frame, closing it, NSWindowDelegate, the toolbar.
extension TerminalWindowController {
    // MARK: Window

    func toggleFloatOnTop() {
        guard let window else { return }
        window.level = window.level == .floating ? .normal : .floating
    }

    var isFloatingOnTop: Bool { window?.level == .floating }

    /// Window ▸ Return To Default Size: the grid back to `window-columns` ×
    /// `window-rows`, keeping the side columns as they are.
    func resetWindowSize() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        let grid = focusedTerminal.contentSize(cols: config.windowColumns, rows: config.windowRows)
        let sides = window.frame.width - area.frame.width
        let titlebar = window.frame.height - window.contentLayoutRect.height
        var frame = window.frame
        let size = NSSize(width: grid.width + sides, height: grid.height + titlebar)
        frame.origin.y += frame.height - size.height
        frame.size = size
        window.setFrame(frame, display: true, animate: !Motion.reduced)
    }

    /// Close Window (close_window): the window and all its tabs.
    func closeWindowAndTabs() { window?.performClose(nil) }

    /// Undo Close: this window can take back what it closed — brought up
    /// first if it's in the Dock. Not once it has gone (closed for good, or
    /// hidden for its own Undo Close).
    func canTakeBack() -> Bool {
        guard window?.isVisible == true || window?.isMiniaturized == true, !isHiddenForUndo else { return false }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        return true
    }

    /// Undo Close Pane: `tab` in front to take its pane back — its workspace
    /// first if that isn't the one shown. False once the tab has gone.
    func takeBack(_ tab: TerminalTab) -> Bool {
        guard canTakeBack() else { return false }
        if !tabs.contains(where: { $0 === tab }), let i = workspaces.firstIndex(where: { $0.tabs.contains { $0 === tab } }) {
            switchWorkspace(to: i)
        }
        return tabs.contains { $0 === tab }
    }
    var hasRunningPrograms: Bool { allPanes.contains { $0.session.hasForegroundProgram } }
    /// Running programs that quitting would end even with persistence: those
    /// in panes liberttyd doesn't hold (it was slow to start, or refused one).
    var hasRunningLocalPrograms: Bool {
        allPanes.contains { $0.session.persistentID == nil && $0.session.host == nil && $0.session.hasForegroundProgram }
    }

    // MARK: Closing

    func confirmIfBusy(_ panes: [TerminalView], noun: String, verb: String = "Close",
                               then proceed: @escaping () -> Void) {
        guard config.confirmClose, let window, panes.contains(where: { $0.session.hasForegroundProgram }) else {
            proceed()
            return
        }
        let alert = NSAlert()
        alert.messageText = "\(verb) this \(noun)?"
        alert.informativeText = Self.closeWarning(panes.filter { $0.session.hasForegroundProgram }.map(running(in:)))
        alert.addButton(withTitle: verb)
        alert.addButton(withTitle: "Cancel")
        lastCloseWarning = alert.informativeText
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { proceed() }
        }
    }

    /// What runs in a pane, as a close's question names it: the program, and
    /// whether it's a coding agent at work or waiting on you.
    struct Running: Equatable {
        var program: String
        var agent: Bool
        var state: ProgramStatusStore.State?
    }

    func running(in pane: TerminalView) -> Running {
        let key = ObjectIdentifier(pane.session)
        let headline = pane.session.programStatus.headline
        let reportedAgent = headline.flatMap { ProgramBadge.agentKey(pane.session.programStatus.effectiveApp(of: $0)) }
        let tile = programs[key]
        let agent = tile?.agent ?? reportedAgent
        // An agent its report names, under another program in front (its
        // hook's shell, a wrapper): by the agent's name.
        let name = tile?.agent != nil ? tile?.name : (agent.flatMap { ProgramBadge.agents[$0]?.name } ?? tile?.name)
        return Running(program: name ?? Self.title(ofPane: pane), agent: agent != nil, state: headline?.state)
    }

    /// This window's panes whose programs say how they're doing, as
    /// Activity's By State lists them: the program (an agent by its name)
    /// and what it last said, else the folder it's in.
    func activityItems() -> [ActivityItem] {
        allPanes.compactMap { pane -> ActivityItem? in
            guard let record = pane.session.programStatus.headline, record.state != .idle else { return nil }
            let said = [record.message, record.title].map(ProgramStatusStore.sanitize).first { !$0.isEmpty }
            let folder = pane.session.workingDirectory.map { ($0 as NSString).abbreviatingWithTildeInPath }
            return ActivityItem(paneID: pane.paneID, title: running(in: pane).program,
                                detail: said ?? folder ?? "", state: record.state)
        }
    }

    /// What a close would end, said plainly (Rex's "Did you mean to close"):
    /// an agent still working, or waiting on your answer, by name; else that
    /// a program is running.
    static func closeWarning(_ running: [Running]) -> String {
        var agents: [String] = []
        for r in running where r.agent {
            switch r.state {
            case .blocked?: agents.append("\(r.program) is waiting for your answer.")
            case .working?: agents.append("\(r.program) is still working.")
            default: break
            }
        }
        guard !agents.isEmpty else {
            return running.count > 1 ? "\(running.count) programs are still running and will be ended."
                : "A program is still running and will be ended."
        }
        var said = Array(agents.prefix(2))
        if agents.count > 2 { said.append("\(agents.count - 2) more agents are working or waiting.") }
        let rest = running.count - agents.count
        let ended = rest > 0 ? " \(rest) other program\(rest == 1 ? "" : "s") will be ended too." : ""
        return said.joined(separator: " ") + " Closing ends \(agents.count == 1 ? "it" : "them")." + ended
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        updateDimming()  // the active border draws at its full strength
        focusedTerminal.session.setFocused(true)
        // The pane with the keyboard tells its program (focus reporting).
        (window?.firstResponder as? TerminalView)?.session.reportFocus(true)
        selectedTab.panes.forEach { $0.setNeedsRender(force: true) }
        // Another window in front (clicked, ⌘`, one closing): where focus is now.
        noteFocusHistory()
        updateSidebar()
    }

    func windowWillEnterFullScreen(_ notification: Notification) { savedNonFullScreenFrame = window?.frame }
    func windowDidEnterFullScreen(_ notification: Notification) { allPanes.forEach { $0.updateDisplaySync() } }
    func windowDidExitFullScreen(_ notification: Notification) { allPanes.forEach { $0.updateDisplaySync() } }

    func windowDidResignKey(_ notification: Notification) {
        updateDimming()  // the active border fades
        (window?.firstResponder as? TerminalView)?.session.reportFocus(false)
        selectedTab.panes.forEach { $0.setNeedsRender(force: true) }
        autohideIfAway()
    }

    /// The quick terminal goes away when you click elsewhere — not for its
    /// own sheets, nor for a window of its own on top (the palette opened over
    /// it: that one asks again when it closes).
    func autohideIfAway() {
        guard isQuick, config.quickTerminalAutohide, window?.attachedSheet == nil, window?.isVisible == true else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.isKeyWindow == false, NSApp.modalWindow == nil,
                  NSApp.keyWindow?.parent !== self.window else { return }
            QuickTerminal.shared.hide(restoreFocus: false)
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !skipCloseConfirmation, !unsavedConfirmed, !unsavedDocuments.isEmpty {
            confirmUnsaved(unsavedDocuments) { [weak self] in
                self?.unsavedConfirmed = true
                sender.performClose(nil)
            }
            return false
        }
        // Asked once for this close; the next close asks again.
        unsavedConfirmed = false
        if !skipCloseConfirmation, config.confirmClose, hasRunningPrograms {
            confirmIfBusy(allPanes, noun: "window") { [weak self] in
                self?.skipCloseConfirmation = true
                _ = self?.windowShouldClose(sender)
            }
            return false
        }
        // Its worktrees: whether they go too, asked once the rest is settled
        // (Cancel keeps the window as it was). Quitting and Close All don't
        // come here: their sessions' worktrees stay.
        if worktreesOnClose == nil, confirmWindowWorktrees(cancelled: { [weak self] in self?.skipCloseConfirmation = false }, then: { [weak self] in
            // Again from the top, with what was asked already answered.
            self?.unsavedConfirmed = true
            _ = self?.windowShouldClose(sender)
        }) {
            return false
        }
        // Undoable: hide it for `undo-timeout`, then really close it — not
        // when its worktrees are to go with it.
        guard CloseUndo.shared.enabled, !isQuick, (worktreesOnClose ?? []).isEmpty,
              allPanes.contains(where: { !$0.session.hasExited }) else {
            if skipCloseConfirmation { sender.close() }
            return !skipCloseConfirmation
        }
        sender.orderOut(nil)
        isHiddenForUndo = true
        onHide?(self)
        // Strong: while it can come back, nothing else keeps this controller alive.
        closeUndoEntry = CloseUndo.shared.closed("Close Window", restore: { [self] in
            self.closeUndoEntry = nil
            // Closed for good meanwhile (its programs all ended, which closes
            // it): nothing to bring back.
            guard let window = self.window, !self.closedForGood, self.allPanes.contains(where: { !$0.session.hasExited })
            else { return nil }
            // Back as it was: its next close asks as any close does.
            self.skipCloseConfirmation = false
            self.worktreesOnClose = nil
            self.isHiddenForUndo = false
            self.onUnhide?(self)
            window.makeKeyAndOrderFront(nil)
            // Redo closes it again, the usual way; it doesn't keep the window alive.
            return { [weak self] in
                guard let self, let window = self.window else { return }
                _ = self.windowShouldClose(window)
            }
        }, expire: {
            self.closeUndoEntry = nil
            guard !self.closedForGood else { return }
            self.skipCloseConfirmation = true
            self.window?.close()
        })
        return false
    }

    /// Every window shares the close-undo stack (Edit ▸ Undo Close Window).
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        MainActor.assumeIsolated { CloseUndo.shared.manager }
    }

    func windowWillClose(_ notification: Notification) {
        closedForGood = true
        // AppKit can close every window after applicationWillTerminate saved
        // the layout. A normal Quit detaches those daemon sessions; closing a
        // window explicitly still ends its sessions and offers Undo.
        if (NSApp.delegate as? AppDelegate)?.keepingSessionsOnQuit == true {
            allPanes.filter { $0.session.persistentID == nil }.forEach { $0.session.terminate() }
            return
        }
        documentsClosed(documents(in: everyTab))
        // The worktrees it was asked to take with it, once its programs end.
        removeWorktreesOnClose()
        if let observer = inboxObserver { NotificationCenter.default.removeObserver(observer) }
        inboxObserver = nil
        if let observer = groupsObserver { NotificationCenter.default.removeObserver(observer) }
        groupsObserver = nil
        // What can start again (a program's resume record, an agent's
        // conversation): kept before the sessions end and take their records
        // with them, so reopening brings the window back with the
        // conversation resumed (ClosedWindows).
        if !isQuick, host == nil, let saved = savedForReopen() { ClosedWindows.add(saved) }
        allPanes.forEach { $0.session.terminate() }
        onClose?(self)
    }

    /// The window as it would be saved, and for each pane that can start
    /// again what it ran: a program's recorded resume command (OSC 7577) or
    /// an agent's conversation (resume-agents). Nil when nothing can.
    private func savedForReopen() -> SavedWindow? {
        guard let saved = savedState() else { return nil }
        let config = ConfigStore.shared.config
        let conversations = config.resumeAgents ? Conversations.load() : []
        let store = ProgramResume.Store(directory: ProgramResume.directory)
        var bySession: [String: SavedPane] = [:]
        for pane in allPanes {
            guard let id = pane.session.persistentID, !pane.session.hasExited else { continue }
            var info = SavedPane()
            if let record = store.ledger(for: id).chosen,
               ProgramResume.ownerAlive(pid: record.pid, started: record.started),
               case .trusted = ProgramResume.trust(record, enabled: config.programResume, rules: Set(config.programResumeTrust)) {
                info.resume = record.argv
                info.resumeCwd = record.cwd
            } else if let conversation = Conversations.running(in: id, among: conversations),
                      let command = Conversations.resumeCommand(conversation) {
                info.resumeCommand = command
            }
            if info.resume != nil || info.resumeCommand != nil { bySession[id] = info }
        }
        guard !bySession.isEmpty else { return nil }
        func annotate(_ node: SavedPane) -> SavedPane {
            if let children = node.children {
                var copy = node
                copy.children = children.map(annotate)
                return copy
            }
            guard let id = node.session, let info = bySession[id] else { return node }
            var copy = node
            copy.resume = info.resume
            copy.resumeCwd = info.resumeCwd
            copy.resumeCommand = info.resumeCommand
            return copy
        }
        var result = saved
        result.tabs = saved.tabs.map { tab in
            var copy = tab
            copy.panes = tab.panes.map(annotate)
            copy.parked = tab.parked?.map { entry in
                var e = entry
                e.pane = annotate(entry.pane)
                return e
            }
            return copy
        }
        return result
    }

    // MARK: Chrome (Rex's: no toolbar items, the window's own buttons)

    static let chromeToolbar = "libertty.window.rex"

    /// An empty toolbar: it only puts the traffic lights where Rex has
    /// them, in a 46-point band; the buttons are the window's (`chrome`).
    func installToolbar() {
        guard let window, !isQuick, window.toolbar?.identifier != Self.chromeToolbar else { return }
        let toolbar = NSToolbar(identifier: Self.chromeToolbar)
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        // `toolbar = hover | hidden`: the band shown over the panes, and the
        // strip at the top edge that shows it; notification cards over all.
        (splitController.splitView as? FrameSplitView)?.overlays = [toolbarEdge, notificationCards, toolbarOverlay]
        area.onLayout = { [weak self] in self?.notificationCards.needsLayout = true }
        // The activity button lights up with unread news.
        if let old = inboxObserver { NotificationCenter.default.removeObserver(old) }
        inboxObserver = NotificationCenter.default.addObserver(forName: Notifier.inboxChanged, object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.chrome.show(unread: Notifier.shared.unread > 0) }
        }
    }

    /// Where things sit for the tab style, the pane style and which columns
    /// show (Rex's layouts): the panes' insets, the band over them (or the
    /// tabs' under them), and the window's buttons — in the sidebar's top
    /// row while it's on the left.
    func updateStage() {
        guard !isQuick else { return }
        let sidebarShown = isSidebarShown
        let onRight = config.tabBar == .right
        let leftColumn = sidebarShown && !onRight
        let rightColumn = (sidebarShown && onRight) || !inspectorItem.isCollapsed
        let outer = Layout.stageInset
        // `toolbar = hover | hidden`: no top row in the layout; it shows
        // over the panes when asked (the overlay holds its buttons then).
        let concealed = toolbarConcealed
        // A band only for the tabs along the top; otherwise the traffic
        // lights and buttons share the panes' top row (their headers).
        let band = config.tabBar == .top && !concealed
        // The tabs under the panes: a band of their own along the bottom.
        let below = config.tabBar == .bottom
        let mid = WindowChrome.trafficLightMid(in: window)
        area.bandHeight = band ? WindowChrome.bandHeight : 0
        area.bottomBandHeight = below ? WindowChrome.bottomBandHeight : 0
        area.bandClearance = leftColumn || concealed ? 9 : WindowChrome.trafficLightRoom
        area.bandMid = mid
        area.insets = NSEdgeInsets(top: band ? 0 : outer, left: leftColumn ? 0 : outer, bottom: below ? 0 : outer,
                                   right: rightColumn ? 0 : outer)
        chrome.show(hostChip: host == nil ? nil : hostChip.view)
        chrome.show(unread: Notifier.shared.unread > 0)
        chrome.sidebarToggle.toolTip = Self.tip(sidebarShown ? "Hide Sidebar" : "Show Sidebar", .toggleSidebar)
        // (VoiceOver says what a press does now, too.)
        chrome.sidebarToggle.setAccessibleLabel(L10n.t(sidebarShown ? "Hide Sidebar" : "Show Sidebar"))
        // (With the tabs on top, their band holds them, after the tabs.)
        let trailingInSidebar = sidebarShown && config.tabBar != .top && !concealed
        let leadingInSidebar = leftColumn && !concealed
        let clearance = leftColumn ? WindowChrome.trafficLightRoom + 10 : 9
        sidebar.setChrome(leading: leadingInSidebar ? chrome.leading : nil, trailing: trailingInSidebar ? chrome.trailing : nil, mid: mid,
                          clearance: clearance, rowHeight: concealed ? Self.concealedRow : WindowChrome.bandHeight)
        // Never narrower than its top row's buttons: at 180 points, Show
        // Activity sat on the sidebar's toggle. (A host's chip makes it wider.)
        let minimum = Self.sidebarMinimum(clearance: clearance, leading: leadingInSidebar ? chrome.leading.fittingSize.width : nil,
                                          trailing: trailingInSidebar ? chrome.trailing.fittingSize.width : nil)
        if sidebarItem.minimumThickness != minimum { sidebarItem.minimumThickness = minimum }
        // (The overlay's first: a view going from it to the band, or back, is
        // only taken out by the place it leaves while it's still there.)
        toolbarOverlay.set(leading: concealed ? chrome.leading : nil, middle: concealed && config.tabBar == .top ? tabStrip : nil,
                           trailing: concealed ? chrome.trailing : nil)
        toolbarOverlay.mid = mid
        area.setBand(left: leftColumn || concealed ? nil : chrome.leading, middle: band ? tabStrip : nil,
                     right: trailingInSidebar || concealed ? nil : chrome.trailing, bottom: below ? tabStrip : nil)
        showToolbar()
        (splitController.splitView as? FrameSplitView)?.line = Layout.compact ? Surfaces.current.stroke.nsColor : nil
        everyTab.forEach { $0.container?.glassBehind = config.glass }
    }

    /// The sidebar's least width: 180 points, or what its top row needs for
    /// the buttons it holds, from `clearance` (after the traffic lights):
    /// the leading group, a gap, the trailing group, the edge's margin.
    static func sidebarMinimum(clearance: CGFloat, leading: CGFloat?, trailing: CGFloat?) -> CGFloat {
        guard let trailing else { return 180 }
        let start = clearance + (leading.map { $0 + 8 } ?? 0)
        return max(180, (start + trailing + 9).rounded(.up))
    }

    /// The room around the grid as `updateStage` lays it out: the band or
    /// the top inset, the tabs' band or the bottom inset, the side insets, a
    /// pane's header.
    func stageExtra() -> NSSize {
        Self.stageExtra(config, sidebar: isSidebarShown, inspector: !inspectorItem.isCollapsed)
    }

    static func stageExtra(_ config: Config, sidebar: Bool, inspector: Bool) -> NSSize {
        let outer: CGFloat = config.paneStyle == .compact ? 0 : 8
        let onRight = config.tabBar == .right
        let leftColumn = sidebar && !onRight
        let rightColumn = (sidebar && onRight) || inspector
        // (No top row: nothing over the panes' headers, which then show as configured.)
        let concealed = config.toolbar != .always
        let band = config.tabBar == .top && !concealed
        let below = config.tabBar == .bottom
        let header: CGFloat = config.paneHeaders == .always || (!band && !leftColumn && !concealed) ? PaneHeader.height : 0
        return NSSize(width: (leftColumn ? 0 : outer) + (rightColumn ? 0 : outer),
                      height: (band ? WindowChrome.bandHeight : outer) + (below ? WindowChrome.bottomBandHeight : outer) + header)
    }

    /// The sidebar goes to the side the tab style says.
    func arrangeColumns() {
        let items = splitController.splitViewItems
        guard let content = items.first(where: { $0.viewController === areaController }) else { return }
        let wanted = config.tabBar == .right ? [content, inspectorItem, sidebarItem] : [sidebarItem, content, inspectorItem]
        guard items.map(ObjectIdentifier.init) != wanted.map(ObjectIdentifier.init) else { return }
        splitController.splitViewItems = wanted
    }

    @objc func chromeToggleSidebar(_ sender: Any?) { toggleSidebar() }
    @objc func chromeNewTab(_ sender: Any?) { newTab() }
    @objc func chromePalette(_ sender: Any?) { CommandPalette.toggle(in: self) }

    // MARK: Notification cards (`notification-style = window | both`)

    /// A card for this notification over this window's panes, at
    /// `notification-position`; false when the window can't show one now
    /// (it isn't on screen).
    func showNotificationCard(_ entry: Notifier.Entry) -> Bool {
        guard let window, window.isVisible || Probe.running, !isHiddenForUndo else { return false }
        let cards = notificationCards
        cards.corner = config.notificationPosition
        cards.region = { [weak self, weak cards] in
            guard let self, let cards else { return .zero }
            let area = self.area
            return area.convert(area.cardRegion, to: cards)
        }
        cards.show(title: entry.title, body: entry.body, pane: entry.pane)
        return true
    }

    /// How far the panes' column starts from the window's top (`--ui-probe`).
    var panesTop: CGFloat {
        guard let window, let content = area.content, let root = window.contentView else { return -1 }
        return root.bounds.height - content.convert(content.bounds, to: root).maxY
    }

    /// Which corner of the panes' column the newest card is in, as
    /// `notification-position` names them (`--ui-probe`).
    var notificationCardCorner: String? {
        let cards = notificationCards
        guard let card = cards.cards.first, let region = cards.region?() else { return nil }
        let f = card.frame
        // The stack is flipped: a small y is the top.
        let top = abs(f.minY - region.minY) < abs(region.maxY - f.maxY)
        let side = abs(f.midX - region.midX) < 2 ? "center" : f.midX < region.midX ? "left" : "right"
        return (top ? "top-" : "bottom-") + side
    }

    // MARK: The toolbar shown over the panes (`toolbar = hover | hidden`)

    /// The sidebar's top row while the toolbar is concealed: room enough
    /// that its first row doesn't touch the window's edge.
    static let concealedRow: CGFloat = 6

    /// Whether the top row is out of the layout (`toolbar = hover | hidden`).
    var toolbarConcealed: Bool { !isQuick && config.toolbar != .always }

    /// Whether the window's top row shows now: in the layout, or over it.
    var toolbarShown: Bool { !toolbarConcealed || toolbarRevealed }

    /// The overlay, the edge that asks for it and the traffic lights, as
    /// the mode and the pointer have them.
    func showToolbar() {
        guard let window, !isQuick else { return }
        let concealed = toolbarConcealed
        if !concealed {
            toolbarRevealed = false
            toolbarConcealWork?.cancel()
        }
        let shown = !concealed || toolbarRevealed
        for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = !shown
        }
        toolbarEdge.isHidden = !(concealed && config.toolbar == .hover && !toolbarRevealed)
        let surfaces = config.resolvedTheme.surfaces
        toolbarOverlay.apply(canvas: surfaces.canvas, stroke: surfaces.stroke)
        let overlayShown = concealed && toolbarRevealed
        guard toolbarOverlay.isHidden == overlayShown else { return }
        if overlayShown {
            toolbarOverlay.alphaValue = 0
            toolbarOverlay.isHidden = false
            toolbarOverlay.needsLayout = true
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.duration(0.15)
                toolbarOverlay.animator().alphaValue = 1
            }
        } else {
            toolbarOverlay.isHidden = true
        }
    }

    /// Show the toolbar over the panes: the pointer reached the window's top
    /// edge (`hover`), or `reveal_toolbar` asked. It goes once the pointer
    /// has left it — or, never reached, a few seconds on.
    func revealToolbar() {
        guard toolbarConcealed else { return }
        toolbarConcealWork?.cancel()
        if !toolbarRevealed {
            toolbarRevealed = true
            showToolbar()
        }
        // Asked for by a key, the pointer elsewhere: it goes by itself.
        if !pointerInToolbar { concealToolbarSoon(after: 3) }
    }

    /// The pointer came into the overlay, or left it.
    func toolbarPointer(inside: Bool) {
        if inside { toolbarConcealWork?.cancel() } else { concealToolbarSoon(after: 0.4) }
    }

    func concealToolbarSoon(after seconds: TimeInterval) {
        toolbarConcealWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.toolbarRevealed else { return }
            // Not from under the pointer, nor while its activity popover is open.
            if self.pointerInToolbar || self.inboxPopover.isShown { return self.concealToolbarSoon(after: 0.4) }
            self.concealToolbar()
        }
        toolbarConcealWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func concealToolbar() {
        toolbarConcealWork?.cancel()
        guard toolbarRevealed else { return }
        toolbarRevealed = false
        showToolbar()
    }

    /// Whether the pointer is over the shown toolbar (a probe's never is:
    /// the real pointer is wherever the person running it left it).
    private var pointerInToolbar: Bool {
        guard !Probe.running, let window, !toolbarOverlay.isHidden else { return false }
        let p = toolbarOverlay.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return toolbarOverlay.bounds.contains(p)
    }

    @objc func chromeActivity(_ sender: Any?) {
        let button = chrome.activity
        if inboxPopover.isShown { inboxPopover.performClose(nil) } else {
            inboxPopover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    @objc func toolbarFind(_ sender: Any?) { isSearching ? _ = endSearch() : startSearch() }
}
