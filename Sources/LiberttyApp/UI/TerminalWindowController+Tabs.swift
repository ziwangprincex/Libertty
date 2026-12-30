import AppKit
import LiberttyCore

/// Settings taking effect, and the window's tabs: new, attached, duplicated, selected, closed.
extension TerminalWindowController {
    // MARK: Settings

    func configDidChange(_ config: Config) {
        let old = self.config
        self.config = config
        // The app's looks (every window sets them alike): the panes' style,
        // the accent, the tab glyphs' colors.
        let accent = config.accent(with: config.resolvedTheme)
        let looksChanged = Layout.compact != (config.paneStyle == .compact) || Accent.custom != accent
            || Surfaces.current != config.resolvedTheme.surfaces
            || TileStack.colored != config.tabIconColor || config.glass != old.glass || config.interfaceTint != old.interfaceTint
        Layout.compact = config.paneStyle == .compact
        Accent.custom = accent
        Surfaces.current = config.resolvedTheme.surfaces
        TileStack.colored = config.tabIconColor
        if TileStack.cap != config.tabIcons { TileStack.cap = config.tabIcons; updateSidebar() }
        tabStrip.fill = config.tabFill
        // The panes take it when it changed — or its theme did (the theme's
        // file, the system's appearance), or Reload Configuration asked.
        let theme = config.resolvedTheme
        let requested = ConfigStore.shared.reloadingByRequest
        if config != old || theme != appliedTheme || requested {
            allPanes.forEach { $0.apply(config, resetFontSize: requested) }
        }
        let themeChanged = theme != appliedTheme
        appliedTheme = theme
        // Which program states tabs show and the Dock counts.
        if config.programStatusIndicator != old.programStatusIndicator { updateTitle() }
        if config.programStatusDockBadge != old.programStatusDockBadge { onAttentionChange?() }
        if config.programStatusNotify != old.programStatusNotify || config.programStatusSound != old.programStatusSound {
            rememberProgramStates()
        }
        // Editors follow their keys and the text size (documents get the
        // theme from applyWindowStyle).
        if config.editorKeymap != old.editorKeymap || config.fontSize != old.fontSize {
            documents(in: everyTab).forEach { $0.applyEditorSettings() }
        }
        applyWindowStyle()
        // Pane headers and dimmed documents are in the theme's colors; the
        // focused pane's border (or line) follows its settings.
        let borderChanged = config.activeBorder != old.activeBorder || config.activeBorderColor != old.activeBorderColor
            || config.activeBorderOpacity != old.activeBorderOpacity || config.activeBorderAnimation != old.activeBorderAnimation
        if themeChanged || borderChanged || looksChanged { updateDimming() }
        if borderChanged { everyTab.forEach { $0.container?.updateHeaders() } }
        if looksChanged { refreshLooks() }
        // The sidebar and inspector follow their settings when those change.
        if config.windowSidebar != old.windowSidebar {
            setCollapsed(sidebarItem, !config.windowSidebar)
        }
        if config.windowInspector != old.windowInspector {
            setCollapsed(inspectorItem, !config.windowInspector)
        }
        if config.sidebarShowHiddenFiles != old.sidebarShowHiddenFiles || config.sidebarFiles != old.sidebarFiles {
            updateSidebar(force: true)
        }
        // (The rows' one line or two, and their text size, are theirs to lay out.)
        if config.sidebarGroup != old.sidebarGroup || config.sidebarRows != old.sidebarRows
            || config.sidebarFontSize != old.sidebarFontSize {
            updateSidebar()
        }
        // The minimized floating panes' capsules to their corner; notification cards to theirs.
        if config.floatingMinimizedCorner != old.floatingMinimizedCorner { syncAllFloats() }
        notificationCards.corner = config.notificationPosition
        if config.tabBar != old.tabBar {
            arrangeColumns()
            updateTitleVisibility()
            updateSidebar()
            updateStage()
        }
        // Tabs in their strip and the files folded away: the sidebar has nothing
        // left, and comes back with the tabs (unless the user folded it).
        if config.tabBar.inStrip, !config.sidebarFiles, old.tabBar.inSidebar || old.sidebarFiles, isSidebarShown {
            foldedForTabBar = true
            setCollapsed(sidebarItem, true)
        } else if config.tabBar.inSidebar, foldedForTabBar {
            foldedForTabBar = false
            setCollapsed(sidebarItem, false)
        }
    }

    /// The bar carries only controls while the tabs are named elsewhere
    /// (the sidebar, the top; Tern's); with the sidebar folded away and
    /// no tabs on top, the title says which tab is in front.
    func updateTitleVisibility() {
        // Rex's window says nothing in its top row: the tabs and headers do.
        window?.titleVisibility = .hidden
    }

    func applyWindowStyle() {
        guard let window else { return }
        let theme = config.resolvedTheme
        let surfaces = theme.surfaces
        // Glass: the desktop shows through the window, blurred (Rex's).
        let glass = config.glass
        let opaque = config.backgroundOpacity >= 1 && !glass
        window.isOpaque = opaque
        // One surface under the columns and around the panes, a step below
        // the terminals (Rex's canvas).
        window.backgroundColor = opaque ? surfaces.canvas.nsColor : .clear
        // Controls follow the terminal's theme.
        window.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        (splitController.splitView as? FrameSplitView)?.backdrop.apply(
            canvas: surfaces.canvas, opacity: config.backgroundOpacity, blurred: config.backgroundBlur,
            glass: glass, tinted: config.interfaceTint)
        area.apply(background: surfaces.canvas, opacity: config.backgroundOpacity, blurred: config.backgroundBlur, glass: glass)
        sidebar.apply(frame: surfaces.canvas, opacity: 0)
        inspector.apply(frame: surfaces.canvas, opacity: 0)
        updateStage()
        everyTab.forEach { $0.document?.apply(theme: theme, renderMarkdown: config.markdownRendered) }
        everyTab.flatMap(\.documentPanes).forEach { $0.apply(theme: theme, renderMarkdown: config.markdownRendered) }
    }

    /// After `pane-style`, `accent-color`, `tab-icon-color` or `pane-glass`
    /// changed: everything laid out and colored again — views take their
    /// colors when their appearance changes, so that's what they're told.
    private func refreshLooks() {
        guard let content = window?.contentView?.superview ?? window?.contentView else { return }
        func visit(_ view: NSView) {
            // Libertty's own views (AppKit's follow the system's accent).
            if String(reflecting: type(of: view)).hasPrefix("LiberttyApp.") { view.viewDidChangeEffectiveAppearance() }
            view.needsLayout = true
            view.needsDisplay = true
            view.subviews.forEach(visit)
        }
        visit(content)
        everyTab.forEach { $0.container?.layoutPanes() }
        allPanes.forEach { $0.setNeedsRender(force: true) }
        updateDimming()
        updateSidebar(force: true)
    }

    // MARK: Tabs

    /// ⌘T: a new tab after the selected one, in the focused pane's directory.
    @discardableResult
    func newTab(command: String? = nil, workingDirectory: String? = nil) -> TerminalTab? {
        do {
            let tab = try makeTab(inheriting: focusedTerminal, command: command, workingDirectory: workingDirectory)
            let index = (tabs.firstIndex { $0 === selectedTab } ?? tabs.count - 1) + 1
            tabs.insert(tab, at: index)
            select(tab)
            return tab
        } catch {
            showError(error)
            return nil
        }
    }

    /// Start before inserting, so a failed launch leaves no empty tab. A
    /// script can inherit from a pane other than the one with the keyboard.
    func makeTab(inheriting source: TerminalView, command: String? = nil, workingDirectory: String? = nil) throws -> TerminalTab {
        let size = source.session.size
        let pane = try Self.makePane(config: config, cols: Int(size.cols), rows: Int(size.rows))
        pane.fontSize = source.fontSize
        adopt(pane)
        try startSession(of: pane, command: command, workingDirectory: workingDirectory ?? source.session.workingDirectory,
                         keepDirectory: workingDirectory != nil)
        return TerminalTab(pane: pane)
    }

    /// Insert in the anchor's own workspace without bringing that workspace
    /// forward. The caller decides whether to reveal the new tab.
    func insertTab(after anchor: TerminalTab, inheriting source: TerminalView, title: String, command: String?) throws -> TerminalTab? {
        for (index, group) in workspaceTabs.enumerated() {
            guard let position = group.firstIndex(where: { $0 === anchor }) else { continue }
            let tab = try makeTab(inheriting: source, command: command)
            tab.titleOverride = ProgramStatusStore.sanitize(title)
            if index == activeWorkspace { tabs.insert(tab, at: position + 1) }
            else { workspaces[index].tabs.insert(tab, at: position + 1) }
            updateSidebar()
            return tab
        }
        return nil
    }

    /// A tab showing a session liberttyd already runs (`libertty +attach`, a
    /// sidebar row of one not open here), on `machine` (nil: this Mac) —
    /// which must be this window's: every tab of a window runs where the
    /// window does, and an ID is only its own machine's. Shown elsewhere
    /// too, it mirrors. Whether a tab came.
    @discardableResult
    func attachTab(_ id: String, on machine: String?) -> Bool {
        guard machine == host?.destination else { return false }
        do {
            let session: TerminalSession
            if let host {
                // Shown once the host answers (a new shell if it no longer has it).
                session = try TerminalSession.reattach(id, host: host, size: focusedTerminal.session.size,
                                                       workingDirectory: nil, config: config)
            } else {
                session = try TerminalSession.attach(id, config: config)
            }
            let pane = try TerminalView(session: session, config: config)
            pane.fontSize = focusedTerminal.fontSize
            adopt(pane)
            let tab = TerminalTab(pane: pane)
            let index = (tabs.firstIndex { $0 === selectedTab } ?? tabs.count - 1) + 1
            tabs.insert(tab, at: index)
            select(tab)
            return true
        } catch {
            showError(error)
            return false
        }
    }

    func duplicateTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        if let doc = tabs[index].document { return openDocument(doc.url, reuse: false) }
        newTab(workingDirectory: tabs[index].focusedPane?.session.workingDirectory)
    }

    /// A file from the sidebar or a link: shown in a tab (one per file).
    /// `edit`: in the editor whatever the file (`+open --wait`); `waitToken`:
    /// who to tell when it closes.
    func openDocument(_ url: URL, reuse: Bool = true, line: Int? = nil, edit: Bool? = nil, waitToken: String? = nil) {
        // A file a block edits (a drawing) opens in it, unless it's asked for as text.
        let url = edit == true ? url : Blocks.address(forFile: url) ?? url
        if reuse, let open = tabs.first(where: { $0.document?.url.standardizedFileURL == url.standardizedFileURL }) {
            select(open)
            if edit == true { open.document?.setEditing(true) }
            // Someone else may wait on it already: each hears when it closes.
            open.document?.addWaiter(waitToken)
            if let line { open.document?.reveal(line: line) }
            return
        }
        let doc = makeDocument(url, edit: edit)
        doc.addWaiter(waitToken)
        if let line { doc.reveal(line: line) }
        let tab = TerminalTab(document: doc)
        let index = (tabs.firstIndex { $0 === selectedTab } ?? tabs.count - 1) + 1
        tabs.insert(tab, at: index)
        select(tab)
    }

    func selectTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        select(tabs[index])
    }

    /// Tab N (1-based), or the last with nil — as the sidebar lists them.
    func selectTab(_ n: Int?) {
        let listed = tabsAsListed
        let i = n.map { $0 - 1 } ?? listed.count - 1
        guard listed.indices.contains(i) else { return }
        select(listed[i])
    }

    func selectTab(offset: Int) {
        let listed = tabsAsListed
        guard let i = listed.firstIndex(where: { $0 === selectedTab }), listed.count > 1 else { return }
        select(listed[(i + offset + listed.count) % listed.count])
    }

    /// Bring `tab` forward. Come to from another tab, it's read (Mark Tab
    /// as Unread); not `read` when it only came back (moved here, Undo Close).
    func select(_ tab: TerminalTab, read: Bool = true) {
        dismissOverview()
        let changed = tab !== selectedTab
        tab.rang = false
        if changed, read { tab.unread = false }
        if changed, area.findBar.isHidden == false { _ = endSearch() }
        selectedTab = tab
        if tab.isTerminal { terminalTab = tab }
        area.show(tab.content)
        tab.container?.layoutPanes()
        window?.makeFirstResponder(tab.focusTarget)
        tab.panes.forEach { $0.setNeedsRender(force: true) }
        updateDimming()
        updateTitle()
        updateSidebar(force: changed)
    }

    func moveTab(from: Int, to: Int) {
        guard tabs.indices.contains(from), from != to else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: max(0, min(tabs.count, to)))
        updateSidebar()
    }

    /// A script addresses the tab by its session, and the destination by
    /// its position within that workspace. Leave the front tab alone.
    func moveTab(_ tab: TerminalTab, toPosition position: Int) -> Bool {
        for (workspace, group) in workspaceTabs.enumerated() {
            guard let from = group.firstIndex(where: { $0 === tab }) else { continue }
            guard position > 0, position <= group.count else { return false }
            if workspace == activeWorkspace {
                moveTab(from: from, to: position - 1)
            } else if from != position - 1 {
                workspaces[workspace].tabs.remove(at: from)
                workspaces[workspace].tabs.insert(tab, at: position - 1)
                updateSidebar()
            }
            return true
        }
        return false
    }

    /// `move_tab:N` (Ghostty's): the tab in front `offset` places along the
    /// tabs as they're listed, round again past either end. In a grouped
    /// sidebar it moves among its group's tabs, as the sidebar's Move Up and
    /// Down do: a tab's group is its project's or machine's, not a place in
    /// a list. The tab stays in front. Nowhere to go (it's alone): a beep.
    func moveSelectedTab(by offset: Int) {
        guard let i = tabs.firstIndex(where: { $0 === selectedTab }) else { return }
        let mode = sidebarGrouping
        let group = mode == .none ? Array(tabs.indices)
            : SidebarGroups.groups(mode, places: tabs.map(place(of:)), elsewhere: []).first { $0.tabs.contains(i) }?.tabs
                ?? Array(tabs.indices)
        guard group.count > 1, let k = group.firstIndex(of: i) else { return NSSound.beep() }
        let to = Self.wrapped(k + offset, count: group.count)
        guard to != k else { return }
        // (Before the `to`th of the group, counted with the tab still in it.)
        moveTab(i, within: group, before: to > k ? to + 1 : to)
    }

    /// `index` round into 0..<count, either way (-1 is the last).
    static func wrapped(_ index: Int, count: Int) -> Int { ((index % count) + count) % count }

    /// The name a tab was given (empty: it names itself).
    func tabNameOverride(at index: Int) -> String {
        tabs.indices.contains(index) ? tabs[index].titleOverride : ""
    }

    func tab(at index: Int) -> TerminalTab? { tabs.indices.contains(index) ? tabs[index] : nil }

    /// Name a tab; empty goes back to the automatic name.
    func renameTab(at index: Int, to name: String) {
        guard tabs.indices.contains(index) else { return }
        rename(tabs[index], to: name)
    }

    func rename(_ tab: TerminalTab, to name: String) {
        guard everyTab.contains(where: { $0 === tab }) else { return }  // closed meanwhile
        tab.titleOverride = ProgramStatusStore.sanitize(name)
        updateTitle()
    }

    /// The keyboard back to the tab in front, after the sidebar had it.
    func focusTerminal() {
        if let target = selectedTab.focusTarget { window?.makeFirstResponder(target) }
    }

    func closeTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        let tab = tabs[index]
        confirmUnsaved(documentsClosing(with: tab)) { [weak self] in
            self?.confirmIfBusy(tab.everyPane, noun: "tab") { [weak self] in
                self?.confirmWorktree(tab) { removing in self?.removeTab(tab, undoable: !removing, unsavedAsked: true) }
            }
        }
    }

    /// Close Tab (close_tab).
    func closeSelectedTab() {
        guard let i = tabs.firstIndex(where: { $0 === selectedTab }) else { return }
        closeTab(at: i)
    }

    /// `close_other_tabs`: every tab but the one in front, as its menu's
    /// Close Other Tabs does. None to close: a beep.
    func closeOtherTabs() {
        guard let i = tabs.firstIndex(where: { $0 === selectedTab }),
              tabs.contains(where: { $0 !== selectedTab && (selectedTab.isTerminal || $0 !== terminalTab) })
        else { return NSSound.beep() }
        closeOtherTabs(keeping: i)
    }

    func closeOtherTabs(keeping index: Int) {
        guard tabs.indices.contains(index) else { return }
        let keep = tabs[index]
        // A document can't hold the window (or workspace) on its own: the
        // terminal tab it was opened from stays with it.
        let others = tabs.filter { $0 !== keep && (keep.isTerminal || $0 !== terminalTab) }
        confirmUnsaved(documents(in: others)) { [weak self] in
            self?.confirmIfBusy(others.flatMap(\.everyPane), noun: "tabs") { [weak self] in
                others.forEach { self?.removeTab($0, unsavedAsked: true) }
            }
        }
    }

    func removeTab(_ tab: TerminalTab, undoable: Bool = true, unsavedAsked: Bool = false) {
        guard let i = tabs.firstIndex(where: { $0 === tab }) else { return }
        // A program ending by itself takes no unsaved text along without asking.
        if !unsavedAsked, documentsClosing(with: tab).contains(where: \.hasUnsavedChanges) {
            return confirmUnsaved(documentsClosing(with: tab)) { [weak self] in
                self?.removeTab(tab, undoable: undoable, unsavedAsked: true)
            }
        }
        // Documents ride along with terminals: the last terminal tab closes the
        // window — or, with Closing Last Tab ▸ Keep session open, leaves the
        // session open with no tabs (the workspace stays until ⌘T).
        let keeping = config.closingLastTab == .keep
        guard keeping || tabs.contains(where: { $0 !== tab && $0.isTerminal }) else {
            // Its workspace ends with it, when the window has others.
            if workspaces.count > 1 { return endWorkspace(workspaces[activeWorkspace].id, undoable: undoable) }
            // Its documents and its programs were asked about (closing the
            // tab or its pane): the window doesn't ask again. Its worktree,
            // asked about too, isn't either (kept, Libertty forgets it;
            // removing, the tab isn't undoable).
            skipCloseConfirmation = true
            guard undoable else {
                window?.close()
                return
            }
            // Once the question's sheet has gone: a window with a sheet
            // attached doesn't close (it beeps, and everything stayed open).
            // (Asked twice meanwhile, a second ⌘W: it closes once.)
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isHiddenForUndo, !self.closedForGood else { return }
                self.window?.performClose(nil)
            }
            return
        }
        let home = workspaces[activeWorkspace].id
        // The tab to show instead: the next as the sidebar lists them (a
        // grouped one's order), else the one before.
        let next = tab === selectedTab ? SidebarGroups.successor(of: i, in: tabOrderAsListed).map { tabs[$0] } : nil
        sharedViewLink?.didClose(tab.panes)
        tabs.remove(at: i)
        if tab === terminalTab, let other = tabs.last(where: \.isTerminal) { terminalTab = other }
        if tab === selectedTab {
            if let next { select(next) }
            else if let other = tabs.first { select(other) }
            else { keepEmptySession(tab) }
        } else { updateSidebar() }
        tab.content.removeFromSuperview()
        tab.everyPane.forEach { PictureInPicture.paneClosed($0) }
        documentsClosed(documents(in: [tab]))
        let ending = tab.everyPane.filter { !$0.session.hasExited }
        guard undoable, CloseUndo.shared.enabled, !ending.isEmpty || tab.document != nil else {
            ending.forEach { $0.session.terminate() }
            return
        }
        CloseUndo.shared.closed("Close Tab", restore: { [weak self] in
            guard let self, tab.document != nil || tab.everyPane.contains(where: { !$0.session.hasExited }),
                  self.canTakeBack() else { return nil }
            // Back in the workspace it was closed in, if that's still here.
            if let w = self.workspaces.firstIndex(where: { $0.id == home }) { self.switchWorkspace(to: w) }
            self.tabs.insert(tab, at: min(i, self.tabs.count))
            self.select(tab, read: false)
            if self.selectedTab === tab { self.updateSidebar(force: true) }
            // Programs that ended meanwhile take their panes with them.
            self.clearExited(in: tab)
            return { [weak self] in self?.removeTab(tab) }
        }, expire: { ending.forEach { $0.session.terminate() } })
    }

    /// Rex's Closing Last Tab ▸ Keep session open: the last tab went and the
    /// workspace stays, open with no tabs, until ⌘T or the button opens one.
    /// The tab that left stays the controller's stand-in for the focused
    /// terminal (its size and folder) until the new tab takes its place.
    private func keepEmptySession(_ tab: TerminalTab) {
        selectedTab = tab
        if tab.isTerminal { terminalTab = tab }
        area.show(emptySessionView)
        window?.makeFirstResponder(nil)
        updateDimming()
        updateTitle()
        updateSidebar(force: true)
    }
}
