import AppKit
import LiberttyCore
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    private var controllers: [TerminalWindowController] = []
    /// Windows closed and hidden a while for Undo, oldest first: each goes
    /// when it comes back or closes for good.
    private var hiddenForUndo: [TerminalWindowController] = []
    private var configToken: AnyObject?
    private var menuKeybinds: Keybinds?
    private var globalKeybinds: [Keybinds.Binding]?
    private var shownWarnings: [String] = []
    /// Finder/`open` asked for a folder or script before launch finished:
    /// that window replaces the usual first one.
    private var openedDocument = false
    private var launched = false
    /// `initial-window = false`: launch left last time's windows (and the
    /// sessions no window showed) for later — the first window asked for
    /// brings them back. Nothing is saved meanwhile: the layout waits as it was.
    private(set) var windowsHeldBack = false
    /// `macos-hidden = always` as last applied: out of the Dock and ⌘-Tab.
    private var hiddenFromDock = false

    /// `Libertty [--cols N --rows N] -e COMMAND...` runs COMMAND in the first
    /// window instead of the login shell (benchmarks, `open -a Libertty --args -e ...`).
    private lazy var launch: (command: String?, cols: Int?, rows: Int?) = {
        let args = CommandLine.arguments
        func int(_ name: String) -> Int? {
            args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? Int(args[$0 + 1]) : nil }
        }
        let command = args.firstIndex(of: "-e").map { args[($0 + 1)...].joined(separator: " ") }
        return (command?.isEmpty == false ? command : nil, int("--cols"), int("--rows"))
    }()

    /// One command (`-e`) or a measurement: nothing to keep or bring back.
    private var oneShot: Bool { launch.command != nil || Self.traceRequested }

    /// `--resize-trace`, `--latency-trace` (debug builds: Probes/).
    private static var traceRequested: Bool {
        #if LIBERTTY_PROBES
        ResizeTrace.requested || LatencyTrace.requested || StartupBench.requested
        #else
        false
        #endif
    }
    private var saveTimer: Timer?
    private lazy var windowActions = WindowActions { [weak self] info in self?.handleRemoteRequest(info) }
    // Held from before restoration until process exit. A CLI edit already in
    // progress finishes before startup chooses the layout it will render.
    private var layoutOwner: Int32?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // A held key repeats (vim's hjkl), as in every terminal, rather than
        // offering accents (macOS's press and hold). As Ghostty; a setting of
        // the user's own, in Libertty's domain or everywhere, still wins.
        UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])
        // Before any window: folders opened at launch get persistent sessions too.
        let config = ConfigStore.shared.config
        layoutOwner = LayoutOwner.acquire(editing: false)
        // The interface's language, before any menu or window says a word.
        L10n.start(config.language)
        TerminalWindowController.oneShot = oneShot
        Persistence.setUp(wanted: (config.sessionPersistence && !oneShot) || CommandLine.arguments.contains("--persist"))
        // Out of the Dock before anything shows (a one-off run as it was started).
        if !oneShot { applyDockPresence(config) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if LIBERTTY_PROBES
        StartupBench.mark("launched")
        #endif
        launched = true
        // AppleScript: the windows front to back (the Quick Terminal's too), and new ones as File ▸ New Window opens them.
        Scripting.host = Scripting.Host(controllers: { [unowned self] in
            let all = self.controllers + [QuickTerminal.shared.windowController].compactMap { $0 }
            let order = NSApp.orderedWindows
            return all.sorted { a, b in
                (a.window.flatMap { order.firstIndex(of: $0) } ?? .max) < (b.window.flatMap { order.firstIndex(of: $0) } ?? .max)
            }
        }, openWindow: { [unowned self] command, directory in
            let made = self.open(tabbedInto: nil, command: command, workingDirectory: directory)
            if made != nil { self.activate() }
            return made
        })
        Notifier.shared.onActivate = { [weak self] pane in _ = self?.reveal(paneID: pane) }
        // `notification-style = window | both`: a card in the window in front.
        Notifier.shared.onCard = { [weak self] entry in
            guard let controller = self?.frontController else { return false }
            return controller.showNotificationCard(entry)
        }
        Notifier.shared.onClear = { [weak self] pane in
            self?.allControllers.forEach { $0.notificationCards.clear(pane: pane) }
        }
        _ = SecureInput.shared
        NSApp.servicesProvider = ServiceProvider()
        // Plugins that are on start with the app (their commands, their events).
        PluginHost.shared.start()
        // What +agent-setup installed, current with this version.
        if !oneShot { AgentCLI.refreshInstalled() }
        if !oneShot { MainActor.assumeIsolated { MenuBarIcon.shared.apply(ConfigStore.shared.config.showsMenuBarIcon) } }
        configToken = ConfigStore.shared.observe { [weak self] _ in self?.configDidChange() }
        // liberttyd came up late, or went: Quit and End Sessions comes or goes.
        NotificationCenter.default.addObserver(forName: Persistence.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let keybinds = self.menuKeybinds else { return }
                NSApp.mainMenu = self.makeMainMenu(keybinds)
            }
        }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(remoteRequest(_:)), name: RemoteControl.notification, object: nil,
            suspensionBehavior: .deliverImmediately)

        // What Finder opened as Libertty launched came before the saved
        // windows: it goes back in front of them.
        let openedAtLaunch = controllers
        // Libertty used on this Mac before: a config, or windows it saved.
        let hadUsedBefore = FileManager.default.fileExists(atPath: Restoration.url.path)
            || FileManager.default.fileExists(atPath: ConfigStore.shared.url.path)
        // `libertty +open` when Libertty wasn't running: its requests ride on the
        // launch arguments (a notification would arrive before anyone listens).
        let opens = Self.launchOpenRequests()
        // `libertty +new-window`/`+new-tab` when Libertty wasn't running: that
        // window (or tab) after the saved ones, in place of the usual first one.
        // remote-control = false refuses it as it refuses the same request
        // sent to a running Libertty (`open --args` reaches here too).
        let asked = CLI.newWindowRequest(launchArguments: CommandLine.arguments)
            .flatMap { RemoteControlPolicy.refuses($0, config: ConfigStore.shared.config) ? nil : $0 }
        // initial-window = false: no window at launch — unless one was asked
        // for (a folder from Finder, +new-window, +open), or an update
        // restarted a Libertty that had windows open.
        windowsHeldBack = Self.holdsWindowsBack(initialWindow: ConfigStore.shared.config.initialWindow, oneShot: oneShot,
                                                asked: openedDocument || !openedAtLaunch.isEmpty || asked != nil || !opens.isEmpty,
                                                arguments: CommandLine.arguments)
        if !oneShot && !windowsHeldBack { restoreWindows() }
        restoring = false
        if openedDocument { openedAtLaunch.forEach { $0.window?.makeKeyAndOrderFront(nil) } }
        if !windowsHeldBack && !openedDocument && controllers.isEmpty && asked == nil && !opens.contains(where: { $0["split"] != "1" }) {
            open(tabbedInto: nil, command: launch.command, cols: launch.cols, rows: launch.rows)
        }
        if let asked {
            open(tabbedInto: asked["tab"] == "1" ? frontController?.window : nil, command: asked["command"],
                 workingDirectory: asked["cwd"])
        }
        opens.forEach(handleOpen)
        if !oneShot {
            MainActor.assumeIsolated { WelcomeWindowController.showIfNew(hadUsedBefore: hadUsedBefore) }
            MainActor.assumeIsolated { WebAccess.shared.apply(ConfigStore.shared.config) }
            windowActions.listen()
            saveTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                self?.windowActions.listen()
                self?.saveWindows()
            }
            MainActor.assumeIsolated { UpdateController.shared.start() }
            // The menu item says "Restart to Update" once one is downloaded.
            NotificationCenter.default.addObserver(forName: UpdateController.readyChanged, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let keybinds = self.menuKeybinds else { return }
                    NSApp.mainMenu = self.makeMainMenu(keybinds)
                }
            }
            // What the palette and Settings list (the themes, the monospaced
            // fonts), read in the background now: not at the first ⌘⇧P.
            ThemeLibrary.shared.warm()
            DispatchQueue.global(qos: .utility).async { _ = FontSet.monospacedFamilies() }
        }
        // Launching is an explicit request to use Libertty; started from a shell,
        // cooperative activation would leave the window behind (or in Stage
        // Manager's strip). Not a restart into an update while you were in
        // another app: it opens behind that one, and stays there.
        // Held back, it stays behind, as a launch at login would.
        if !CommandLine.arguments.contains(Updater.relaunchedInBackground) && !windowsHeldBack { activate() }
    }

    /// Whether a launch leaves the windows for later (`initial-window =
    /// false`): not for a one-off run, a window asked for, or an update's
    /// restart from a Libertty with windows open (`relaunchedWithWindows`).
    static func holdsWindowsBack(initialWindow: Bool, oneShot: Bool, asked: Bool, arguments: [String]) -> Bool {
        !initialWindow && !oneShot && !asked && !arguments.contains(Updater.relaunchedWithWindows)
    }

    /// The windows launch held back (`initial-window = false`), back as they
    /// were: whether any came. Once only; after it, windows are saved again.
    @discardableResult
    private func takeBackHeldWindows() -> Bool {
        guard windowsHeldBack else { return false }
        windowsHeldBack = false
        restoreWindows()
        return !controllers.isEmpty
    }

    /// A window asked for with nothing in it (the Dock icon, the menu bar's
    /// Open Libertty, New Window, a hotkey): the ones launch held back if it
    /// did, else a closed window with something to start again (ClosedWindows),
    /// else a new one.
    private func openWindowAsked() {
        if takeBackHeldWindows() {
            frontController?.window?.makeKeyAndOrderFront(nil)
            return
        }
        // Closed a moment ago and still waiting for Undo (`undo-timeout`):
        // it comes back as it was, its programs still running.
        if controllers.isEmpty, let hidden = hiddenForUndo.last, let entry = hidden.closeUndoEntry,
           MainActor.assumeIsolated({ CloseUndo.shared.undo(entry) }), controllers.contains(where: { $0 === hidden }) {
            return
        }
        if controllers.isEmpty, let controller = reopenClosedWindow() {
            show(controller)
            return
        }
        open(tabbedInto: nil)
    }

    /// A window closed with a conversation (or a program's resume record) in
    /// it comes back, the conversation resumed — as it does when Libertty
    /// reopens. Nil when none was kept.
    private func reopenClosedWindow() -> TerminalWindowController? {
        let config = ConfigStore.shared.config
        guard config.windowSaveState != .never, let saved = ClosedWindows.take() else { return nil }
        let live = Set(Persistence.enabled ? (DaemonClient.sessions() ?? []).map(\.id) : [])
        return TerminalWindowController.restore(saved, live: live, config: config)
    }

    /// `macos-hidden`: in the Dock and ⌘-Tab (a regular app), or not (an
    /// accessory, its icon in the menu bar instead). A change while in front
    /// keeps the window that had the keyboard, and the menu bar follows: the
    /// app goes back and forth once, as macOS shows a policy change only then.
    private func applyDockPresence(_ config: Config) {
        let hide = config.macosHidden == .always
        guard hide != hiddenFromDock else { return }
        hiddenFromDock = hide
        let wasActive = NSApp.isActive, key = NSApp.keyWindow
        NSApp.setActivationPolicy(hide ? .accessory : .regular)
        guard launched, wasActive, !Probe.running else { return }
        NSApp.deactivate()
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            key?.makeKeyAndOrderFront(nil)
        }
    }

    /// The layout to bring back: the file, unless this Mac's liberttyd holds
    /// a newer one — the file was lost or failed to write. The newer copy
    /// is the one saved later. Host windows come from the file either way
    /// (their own liberttyd is asked when they connect).
    private static func bestLayout(live: Set<String>) -> SavedState? {
        let file = Restoration.load()
        guard Persistence.enabled, !Restoration.isPrivate,
              case .layout(let held, mine: true, sharedViews: _) = Restoration.held(at: .local, local: true, timeout: 1),
              (held.savedAt ?? 0) > (file?.savedAt ?? 0) else { return file }
        // liberttyd's windows for this Mac, the file's for hosts.
        var merged = held
        merged.windows = held.windows.filter { $0.host == nil } + (file?.windows.filter { $0.host != nil } ?? [])
        return merged
    }
    /// Edit ▸ Undo with no window open: the last closed window comes back.
    @objc func undo(_ sender: Any?) { MainActor.assumeIsolated { CloseUndo.shared.manager.undo() } }
    @objc func redo(_ sender: Any?) { MainActor.assumeIsolated { CloseUndo.shared.manager.redo() } }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { CloseUndo.shared.expireAll() }
        RecentFolders.shared.flush()
        CommandHistory.shared.flush()
        closeForwards()
        // A one-off run (`-e`, a measurement) brings nothing back: end its sessions.
        if oneShot {
            for c in controllers { c.endAllSessions() }
            return
        }
        // Quitting keeps liberttyd's sessions running; the layout says where they go.
        saveWindows()
        LayoutStore.shared.flushLocalOnQuit()
        keepingSessionsOnQuit = !endingSessions
    }

    /// A window closed: the ports it asked its host to carry were for its
    /// panes, so the host's last window going takes them back.
    private func forgetForwards(of controller: TerminalWindowController) {
        guard let destination = controller.host?.destination,
              !controllers.contains(where: { $0.host?.destination == destination }) else { return }
        PortForwarder.shared.closeSoon(on: destination)
    }

    /// Quitting: take the ports back from the hosts' ssh connections, so no
    /// listener on this Mac outlives Libertty (their masters would hold the
    /// forwards for ControlPersist seconds yet). Bounded — a host that
    /// doesn't answer isn't worth holding up the quit for, and its master
    /// takes the forward with it when it goes.
    private func closeForwards() {
        guard !PortForwarder.shared.all.isEmpty else { return }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            PortForwarder.shared.closeAll()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    private func saveWindows() {
        // (Held back, the layout waits as it was for the windows to come back.)
        guard !oneShot, !windowsHeldBack else { return }
        if !Restoration.isPrivate, !keepingSessionsOnQuit { controllers.forEach { $0.refreshWorkspaceView() } }
        if ConfigStore.shared.config.windowSaveState == .never {
            if !controllers.isEmpty || FileManager.default.fileExists(atPath: Restoration.url.path) {
                Restoration.save([])
            }
            return
        }
        Restoration.save(controllers)
    }

    /// Last time's windows, and any liberttyd session no window shows.
    private func restoreWindows() {
        let config = ConfigStore.shared.config
        let sessions = Persistence.enabled ? (DaemonClient.sessions() ?? []) : []
        let live = Set(sessions.map(\.id))
        if config.windowSaveState != .never, let state = Self.bestLayout(live: live) {
            for saved in state.windows {
                guard let controller = TerminalWindowController.restore(saved, live: live, config: config) else { continue }
                show(controller)
            }
        }
        // No saved window came back, but one was closed with a conversation
        // (or a program's resume record) in it: it comes back, resumed.
        if controllers.isEmpty, let controller = reopenClosedWindow() { show(controller) }
        // Programs still running that no saved window holds (the layout was
        // saved before they started, or isn't restored): a window of tabs.
        // Not the Quick Terminal's: it attaches that one when it comes down.
        let shown = Set(allControllers.flatMap(\.persistentSessionIDs) + [QuickTerminal.shared.sessionToAttach].compactMap { $0 })
        let orphans = sessions.filter { !shown.contains($0.id) && $0.clients == 0 }
        guard !orphans.isEmpty else { return }
        let saved = SavedWindow(frame: "", sidebar: config.windowSidebar, inspector: config.windowInspector, fontSize: nil,
                                selected: 0, tabs: orphans.map { SavedTab(panes: SavedPane(session: $0.id)) })
        if let controller = TerminalWindowController.restore(saved, live: live, config: config) { show(controller) }
    }

    private func show(_ controller: TerminalWindowController) {
        register(controller)
        controller.showWindow(nil)
        try? controller.start()
    }

    /// Every terminal window (Web Access lists their panes).
    var windowControllers: [TerminalWindowController] { controllers }

    private func register(_ controller: TerminalWindowController) {
        controller.onClose = { [weak self] c in
            c.stopWorkspaceView()
            self?.controllers.removeAll { $0 === c }
            self?.hiddenForUndo.removeAll { $0 === c }
            self?.updateDockBadge()
            self?.forgetForwards(of: c)
        }
        // Hidden for undo: not a window to save or count; back on undo.
        controller.onHide = { [weak self] c in
            c.stopWorkspaceView()
            self?.controllers.removeAll { $0 === c }
            self?.hiddenForUndo.append(c)
            self?.updateDockBadge()
        }
        controller.onUnhide = { [weak self] c in
            guard let self else { return }
            self.hiddenForUndo.removeAll { $0 === c }
            guard !self.controllers.contains(where: { $0 === c }) else { return }
            self.controllers.append(c)
            self.updateDockBadge()
        }
        controller.onAttentionChange = { [weak self] in self?.updateDockBadge() }
        controller.onLayoutChange = { [weak self] in self?.saveSoon() }
        controllers.append(controller)
    }

    /// A layout change is saved shortly after it (coalesced: a burst of
    /// title updates is one write, and an unchanged layout none at all).
    /// Not before the saved windows are all back: a half-restored layout
    /// mustn't replace the one being restored.
    private var pendingSave: DispatchWorkItem?
    private var restoring = true
    private func saveSoon() {
        guard pendingSave == nil, !restoring else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.pendingSave = nil
            self?.saveWindows()
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// Bring the pane with this id forward, in whichever window has it —
    /// the Quick Terminal's too (it's no window of the list), brought down for it.
    func reveal(paneID: String) -> Bool {
        // The update's "is ready" notification names no pane: it offers the update.
        if paneID == UpdateController.readyNotice {
            activate()
            MainActor.assumeIsolated { UpdateController.shared.showReady() }
            return true
        }
        if !controllers.contains(where: { $0.reveal(paneID: paneID) }) {
            guard let quick = QuickTerminal.shared.windowController, quick.pane(showing: paneID) != nil else { return false }
            QuickTerminal.shared.show()
            _ = quick.reveal(paneID: paneID)
        }
        activate()
        return true
    }

    /// The Dock icon counts panes whose programs are in a state it counts
    /// (`program-status-dock-badge`; by default, waiting for you) — the
    /// Quick Terminal's too, and a session two windows show once.
    func updateDockBadge() {
        let n = TabMute.badgeCount(allControllers.flatMap(\.badgePanes), counting: ConfigStore.shared.config.programStatusDockBadge)
        NSApp.dockTile.badgeLabel = n > 0 ? String(n) : nil
        updateKeepAwake()
        MainActor.assumeIsolated { MenuBarIcon.shared.update(waiting: n) }
    }

    /// `keep-awake`: held while it says so (with agents: while one works, in any window).
    func updateKeepAwake() {
        let mode = ConfigStore.shared.config.keepAwake
        let working = mode == .agents && allControllers.contains { controller in
            controller.allPanes.contains { pane in
                KeepAwake.agentWorks(status: pane.session.programStatus,
                                     tileAgent: controller.programs[ObjectIdentifier(pane.session)]?.agent)
            }
        }
        KeepAwake.shared.update(mode: mode, agentsWorking: working)
    }

    /// Libertty ▸ Quit and End Sessions: what quitting does without persistence.
    @objc func quitEndingSessions(_ sender: Any?) {
        guard confirmUnsavedEverywhere(quitting: true), confirmEndingPrograms(title: "Quit and end every program?", all: true) else { return }
        // Ended on purpose: no window kept to come back to, resumed.
        ClosedWindows.isSuspended = true
        ClosedWindows.clear()
        for c in controllers {
            c.skipCloseConfirmation = true
            c.window?.close()
        }
        // The Quick Terminal's too (it's no window of the list), down or not yet.
        QuickTerminal.shared.endSessions()
        endingSessions = true
        NSApp.terminate(nil)
    }

    private var endingSessions = false
    private(set) var keepingSessionsOnQuit = false

    /// Quitting keeps liberttyd's programs running, so it needs no question;
    /// without persistence it ends them, so (as in Ghostty) it asks first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Unsaved edits first, whatever happens to the programs (Quit and End
        // Sessions asked already: its windows are gone by now). The Quick
        // Terminal's documents too: quitting closes them as well.
        let unsaved = endingSessions ? [] : allControllers.flatMap(\.unsavedDocuments)
        if !oneShot, !unsaved.isEmpty {
            switch askAboutUnsaved(unsaved, quitting: true) {
            case .alertFirstButtonReturn:
                TerminalWindowController.saveAll(unsaved) { [weak self] ok in
                    // Saved: the programs' question still comes, as it would have.
                    let programsOK = ok && (self?.endingSessions == true
                        || self?.confirmEndingPrograms(title: "Quit Libertty?") == true)
                    sender.reply(toApplicationShouldTerminate: programsOK)
                }
                return .terminateLater
            case .alertThirdButtonReturn: break
            default: return .terminateCancel
            }
        }
        if oneShot || endingSessions { return .terminateNow }
        return confirmEndingPrograms(title: "Quit Libertty?") ? .terminateNow : .terminateCancel
    }

    /// Save, Cancel, Don't Save about unsaved documents (app-wide, so modal).
    private func askAboutUnsaved(_ unsaved: [DocumentView], quitting: Bool) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        let what = unsaved.count == 1 ? "“\(unsaved[0].url.lastPathComponent)”" : "\(unsaved.count) files"
        alert.messageText = "Save changes to \(what)" + (quitting ? " before quitting?" : "?")
        alert.informativeText = "Your changes are lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save")
        return alert.runModal()
    }

    /// Before closing every window without the windows' own questions:
    /// unsaved documents anywhere, saved (and waited for) or let go —
    /// quitting, the Quick Terminal's too (Close All Windows leaves it).
    private func confirmUnsavedEverywhere(quitting: Bool) -> Bool {
        let unsaved = (quitting ? allControllers : controllers).flatMap(\.unsavedDocuments)
        guard !unsaved.isEmpty else { return true }
        switch askAboutUnsaved(unsaved, quitting: quitting) {
        case .alertFirstButtonReturn:
            var result: Bool?
            TerminalWindowController.saveAll(unsaved) { result = $0 }
            // Saves finish on the main run loop (the editor hands its text over),
            // and may ask first (changed on disk, couldn't save): a sheet,
            // whose buttons need events delivered, not only the run loop turned.
            while result == nil {
                if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            }
            return result == true
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    /// With persistence, only programs in panes liberttyd doesn't hold end
    /// (Quit and End Sessions ends them all, and asks about all) — the
    /// Quick Terminal's as well as the windows'.
    private func confirmEndingPrograms(title: String, all: Bool = false) -> Bool {
        let ending: (TerminalWindowController) -> Bool = Persistence.enabled && !all ? \.hasRunningLocalPrograms : \.hasRunningPrograms
        guard ConfigStore.shared.config.confirmClose, allControllers.contains(where: ending) else { return true }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "Programs are still running and will be ended."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Stay running without windows (the global hotkeys keep working), unless
    /// configured otherwise or launched for one command (`-e`, benchmarks).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        ConfigStore.shared.config.quitAfterLastWindowClosed || launch.command != nil || Self.traceRequested
    }

    /// Clicking the Dock icon with no windows open opens one.
    /// `libertty://session/<id>` (Copy Session Link), from Finder, a browser or `open`.
    func application(_ application: NSApplication, open urls: [URL]) {
        let ids = urls.compactMap(SessionLink.sessionID(from:))
        guard !ids.isEmpty else { return }
        // Once the event loop runs: the saved windows are back by then.
        DispatchQueue.main.async { [weak self] in
            for id in ids { self?.revealSession(id: id) }
        }
    }

    /// Bring session `id` forward: its pane if a window has it, else the
    /// session liberttyd keeps (attached in the front local window, or a
    /// window of its own). Returns whether it was found.
    @discardableResult
    func revealSession(id: String) -> Bool {
        if reveal(paneID: id) { return true }
        if Persistence.enabled, let sessions = DaemonClient.sessions(), sessions.contains(where: { $0.id == id }) {
            let local = frontController?.host == nil ? frontController : controllers.first { $0.host == nil }
            if let local, local.attachTab(id, on: nil) {
                local.window?.makeKeyAndOrderFront(nil)
                activate()
                return true
            }
            let config = ConfigStore.shared.config
            let saved = SavedWindow(frame: "", sidebar: config.windowSidebar, inspector: config.windowInspector,
                                    fontSize: nil, selected: 0, tabs: [SavedTab(panes: SavedPane(session: id))])
            if let controller = TerminalWindowController.restore(saved, live: [id], config: config) {
                show(controller)
                activate()
                return true
            }
        }
        let alert = NSAlert()
        alert.messageText = L10n.t("Couldn't open session link")
        alert.informativeText = L10n.t("The session isn't running on this Mac, or another Mac keeps it.")
        alert.runModal()
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Only when there's no window at all: minimized ones count as none
        // visible, and AppKit brings one of them back itself (as Ghostty lets it).
        if !flag, controllers.isEmpty { openWindowAsked() }
        return true
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "New Window", action: #selector(newWindow(_:)), keyEquivalent: "").target = self
        return menu
    }

    private func configDidChange() {
        let store = ConfigStore.shared
        Motion.style = store.config.animation
        // `window-theme`: the whole app's appearance, so the theme's light or
        // dark half follows it (SystemAppearance reads NSApp's).
        let appearance: NSAppearance? = switch store.config.windowTheme {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .auto, .system: nil
        }
        if NSApp.appearance?.name != appearance?.name { NSApp.appearance = appearance }
        if launched { updateKeepAwake() }
        if launched, !oneShot { MainActor.assumeIsolated { UpdateController.shared.restartSettingChanged() } }
        if launched, !oneShot { MainActor.assumeIsolated { MenuBarIcon.shared.apply(store.config.showsMenuBarIcon) } }
        if launched, !oneShot { applyDockPresence(store.config) }
        if launched, !oneShot { MainActor.assumeIsolated { WebAccess.shared.apply(store.config) } }
        if launched, !oneShot { LoginItem.apply(store.config.openAtLogin) }
        let keybinds = store.keybinds
        // Key modes: a mode the new keybinds no longer define takes its frame
        // with it, and a sequence under way may no longer exist.
        KeyModes.shared.prune(against: keybinds)
        PendingKeys.shared.reset()
        if keybinds != menuKeybinds {
            menuKeybinds = keybinds
            NSApp.mainMenu = makeMainMenu(keybinds)
        }
        if keybinds.global != globalKeybinds {
            globalKeybinds = keybinds.global
            GlobalHotkeys.shared.bind(keybinds.global.map { binding in
                (binding.trigger.configString, { [weak self] in self?.performGlobal(binding.action) })
            })
        }
        if store.warnings != shownWarnings {
            shownWarnings = store.warnings
            ConfigurationErrorsController.shared.update(store.warnings)
        }
    }

    // MARK: Windows

    @objc func newWindow(_ sender: Any?) {
        openWindowAsked()
    }

    /// The tab bar's "+": a new tab in the key window's tab group.
    @objc func newWindowForTab(_ sender: Any?) {
        newTab(in: NSApp.keyWindow)
    }

    func newTab(in window: NSWindow?) {
        open(tabbedInto: window ?? frontController?.window)
    }

    private func controller(for window: NSWindow?) -> TerminalWindowController? {
        window?.windowController as? TerminalWindowController
    }

    /// The terminal window the user was last in, even while another app is active.
    var frontController: TerminalWindowController? {
        // Only the app's windows: `orderedWindows` also lists one hidden for
        // Undo Close (it closes for good at its timeout), or not shown yet.
        NSApp.orderedWindows.lazy.compactMap { $0.windowController as? TerminalWindowController }
            .first { c in self.controllers.contains { $0 === c } }
    }

    /// Every window's controller, in the order they opened, then the Quick Terminal's.
    var allControllers: [TerminalWindowController] {
        controllers + [QuickTerminal.shared.windowController].compactMap { $0 }
    }

    /// Close All Windows: one confirmation for everything still running.
    func closeAllWindows() {
        guard confirmUnsavedEverywhere(quitting: false) else { return }
        let all = controllers
        let close = { for c in all { c.skipCloseConfirmation = true; c.window?.close() } }
        guard ConfigStore.shared.config.confirmClose, all.contains(where: \.hasRunningPrograms) else { return close() }
        let alert = NSAlert()
        alert.messageText = "Close All Windows?"
        alert.informativeText = "Programs are still running in some windows and will be ended."
        alert.addButton(withTitle: "Close All")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { close() }
    }

    @discardableResult
    private func open(tabbedInto host: NSWindow?, command: String? = nil, cols: Int? = nil, rows: Int? = nil,
                      workingDirectory: String? = nil) -> TerminalWindowController? {
        // The first window since a launch that held them back brings them back too.
        takeBackHeldWindows()
        // A tab goes into that window's sidebar.
        if let host = controller(for: host) {
            let tab = host.newTab(command: command, workingDirectory: workingDirectory)
            host.window?.makeKeyAndOrderFront(nil)
            return tab == nil ? nil : host
        }
        do {
            let source = frontController
            // New windows keep the current zoom (⌘+/⌘-) and directory.
            let fontSize = (source?.window?.firstResponder as? TerminalView)?.fontSize
            let controller = try TerminalWindowController(
                config: ConfigStore.shared.config, fontSize: fontSize, cols: cols, rows: rows)
            register(controller)
            // Cascaded from the window in front, as macOS places a new
            // document's window: centered, each would hide the one before
            // exactly. Back to the screen's top left when it would go off it.
            if let from = source?.window, from.isVisible, !from.styleMask.contains(.fullScreen),
               let window = controller.window, let visible = from.screen?.visibleFrame {
                let size = window.frame.size
                var frame = NSRect(x: from.frame.minX + 28, y: from.frame.maxY - 28 - size.height,
                                   width: size.width, height: size.height)
                if frame.maxX > visible.maxX || frame.minY < visible.minY {
                    frame.origin = NSPoint(x: visible.minX + 28, y: visible.maxY - 28 - size.height)
                }
                window.setFrame(window.constrainFrameRect(frame, to: from.screen), display: false)
            }
            #if LIBERTTY_PROBES
            if let window = controller.window { StartupBench.place(window) }
            #endif
            controller.showWindow(nil)
            try controller.start(command: command, workingDirectory: workingDirectory, inherited: source?.focusedWorkingDirectory)
            #if LIBERTTY_PROBES
            if StartupBench.requested, controllers.count == 1 { StartupBench.start(controller: controller) }
            if ResizeTrace.requested, controllers.count == 1, let window = controller.window {
                ResizeTrace.start(window: window, controller: controller)
            }
            if LatencyTrace.requested, controllers.count == 1 { LatencyTrace.start(controller: controller) }
            #endif
            return controller
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }
    }

    /// A window for a tab another window gave up (Move Tab to New Window, a
    /// tab dragged out of its window): the same machine and size as
    /// `source`, cascaded from it or with its top left at `origin`.
    @discardableResult
    func openWindow(with tab: TerminalTab, like source: TerminalWindowController, at origin: NSPoint?) -> TerminalWindowController {
        let config = ConfigStore.shared.config
        // One workspace, named as new ones are, whatever the tab was in.
        tab.restoredWorkspace = nil
        tab.restoredSelected = false
        var frame: NSRect?
        if let from = source.window?.frame, source.window?.styleMask.contains(.fullScreen) != true {
            frame = origin.map { NSRect(x: $0.x, y: $0.y - from.height, width: from.width, height: from.height) }
                ?? from.offsetBy(dx: 28, dy: -28)
        }
        let controller = TerminalWindowController(restoring: [tab], selected: 0, frame: frame,
                                                  showSidebar: config.windowSidebar, showInspector: config.windowInspector,
                                                  config: config)
        controller.markRestored(unstarted: [])
        if let host = source.host { controller.bind(to: host) }
        register(controller)
        if let window = controller.window, let screen = window.screen ?? source.window?.screen {
            window.setFrame(window.constrainFrameRect(window.frame, to: screen), display: false)
        }
        controller.showWindow(nil)
        try? controller.start()
        updateDockBadge()
        return controller
    }

    @objc private func showWebAccess(_ sender: Any?) {
        MainActor.assumeIsolated { WebAccessPanel.shared.show(sender) }
    }

    /// A menu's icons, as it first opens; Window ▸ Move Pane to Tab: the
    /// tabs of the window in front, filled in as it opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if let pending = menuSymbols.removeValue(forKey: ObjectIdentifier(menu)) {
            for (item, symbol, title) in pending.items {
                item.image = LineIcons.image(symbol, description: title)
            }
        }
        guard menu.title == Self.movePaneMenuTitle else { return }
        menu.removeAllItems()
        // The key window's tabs: what its items act on (menuAction).
        let controller = NSApp.keyWindow?.windowController as? TerminalWindowController
        for (i, tab) in (controller?.tabs ?? []).enumerated() where tab.isTerminal && tab !== controller?.selectedTab {
            let name = controller?.label(of: tab).name ?? ""
            let item = menu.addItem(withTitle: "\(i + 1)  \(name)", action: #selector(menuAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = ActionBox(.moveSurfaceToTab(i + 1))
        }
        if menu.items.isEmpty { menu.addItem(withTitle: "No Other Tabs", action: nil, keyEquivalent: "").isEnabled = false }
    }

    static let movePaneMenuTitle = "Move Pane to Tab"

    /// Names for documents about to open (`libertty +diff` shows "git diff").
    private var pendingDisplayNames: [URL: String] = [:]
    func takeDisplayName(for url: URL) -> String? { pendingDisplayNames.removeValue(forKey: url.standardizedFileURL) }

    /// Connect to Host. `held` (read off the main thread; nil when windows
    /// aren't restored): what the host's liberttyd keeps, and its sessions.
    /// Its windows come back where they have a session no window shows,
    /// and any other such session as a tab — unless this Mac shows that
    /// host already, when connecting again means a new window.
    func openWindows(on host: RemoteHost, held: (Restoration.Held, [SessionInfo]?)?) {
        if let (layout, sessions) = held {
            // Couldn't be read (either part): nothing comes back, and what
            // it keeps stays as it is for now.
            var read = sessions != nil
            if case .unknown = layout { read = false }
            if read { Restoration.unreadHosts.remove(host.destination) } else { Restoration.unreadHosts.insert(host.destination) }
            if let sessions, !controllers.contains(where: { $0.host?.destination == host.destination }),
               restore(layout, sessions: sessions, on: host) {
                return activate()
            }
        }
        _ = openWindow(on: host)
    }

    /// Bring a host's windows back; whether any came.
    private func restore(_ layout: Restoration.Held, sessions: [SessionInfo], on host: RemoteHost) -> Bool {
        let config = ConfigStore.shared.config
        // Sessions there that no window on any Mac shows.
        let detached = Set(sessions.filter { $0.clients == 0 }.map(\.id))
        var opened = false
        if case .layout(let state, let mine, let sharedViews) = layout {
            for saved in state.windows {
                // Only a modern, identified workspace can join panes that
                // another Mac is already showing. Legacy layouts keep their
                // detached-session behavior.
                let mirroring = sharedViews && saved.tabs.allSatisfy { $0.workspaceID != nil }
                let available = mirroring ? Set(sessions.map(\.id)) : detached
                guard var window = saved.forConnect(detached: available, documents: mine) else { continue }
                if mirroring && !mine {
                    window.useLocalAppearance(sidebar: config.windowSidebar, inspector: config.windowInspector)
                }
                window.host = host.destination
                guard let controller = TerminalWindowController.restore(window, live: available, config: config) else { continue }
                show(controller)
                opened = true
            }
        }
        // Programs still running there that no window holds: a window of tabs.
        let shown = Set(controllers.flatMap(\.persistentSessionIDs))
        let orphans = sessions.filter { $0.clients == 0 && !shown.contains($0.id) }
        if !orphans.isEmpty {
            let saved = SavedWindow(frame: "", sidebar: config.windowSidebar, inspector: config.windowInspector, fontSize: nil,
                                    selected: 0, tabs: orphans.map { SavedTab(panes: SavedPane(session: $0.id)) },
                                    host: host.destination)
            if let controller = TerminalWindowController.restore(saved, live: detached, config: config) {
                show(controller)
                opened = true
            }
        }
        return opened
    }

    /// A window showing session `id` of `host`'s liberttyd (nil: this Mac's),
    /// as its one tab (a sidebar's row of a session not open here).
    func openWindow(showing id: String, on host: String?, directory: String? = nil) {
        let config = ConfigStore.shared.config
        let saved = SavedWindow(frame: "", sidebar: config.windowSidebar, inspector: config.windowInspector, fontSize: nil,
                                selected: 0, tabs: [SavedTab(panes: SavedPane(session: id, directory: directory))], host: host)
        if let controller = TerminalWindowController.restore(saved, live: [id], config: config) { show(controller) }
        activate()
    }

    /// A window whose sessions run on `host` (set up already, see ConnectPanel).
    @discardableResult
    func openWindow(on host: RemoteHost, command: String? = nil) -> TerminalWindowController? {
        do {
            let controller = try TerminalWindowController(config: ConfigStore.shared.config)
            controller.bind(to: host)
            register(controller)
            controller.showWindow(nil)
            try controller.start(command: command)
            activate()
            return controller
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }
    }

    /// A file shown in the front window (a new window if there is none).
    func openDocument(_ url: URL, line: Int? = nil, edit: Bool? = nil, waitToken: String? = nil) {
        let controller = frontController ?? open(tabbedInto: nil)
        controller?.openDocument(url, line: line, edit: edit, waitToken: waitToken)
        controller?.window?.makeKeyAndOrderFront(nil)
        activate()
    }

    /// Finder Services ▸ New Libertty Window/Tab Here.
    func openHere(_ directories: [String], tab: Bool) {
        for dir in directories { open(tabbedInto: tab ? frontController?.window : nil, workingDirectory: dir) }
        activate()
    }

    // MARK: Opening folders and scripts (default terminal, Finder, `open -a Libertty`)

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        // `-e` arguments that are paths also arrive here; they're the command.
        if CommandLine.arguments.dropFirst().contains(filename) { return true }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: filename, isDirectory: &isDirectory) else { return false }
        if !launched { openedDocument = true }

        if isDirectory.boolValue {
            open(tabbedInto: nil, workingDirectory: filename)
            activate()
            return true
        }
        // Text (README.md, notes, source): show it. Scripts run, as in Terminal.
        let url = URL(fileURLWithPath: filename)
        let scripts: Set<String> = ["command", "tool", "sh", "zsh", "csh", "pl", "bash"]
        if !scripts.contains(url.pathExtension.lowercased()), DocumentView.canShow(url) {
            openDocument(url)
            return true
        }
        // A script: run it in the user's shell, so their profile (PATH,
        // Homebrew...) applies, by typing its quoted path at the prompt.
        // Control characters would act as keys while typed, and are
        // invisible in the dialog, so such paths are refused.
        guard !filename.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            let alert = NSAlert()
            alert.messageText = "Cannot Execute File"
            alert.informativeText = "This file's path contains hidden control characters, which could make Libertty run a different command than the one shown."
            alert.alertStyle = .warning
            alert.runModal()
            return false
        }
        let alert = NSAlert()
        alert.messageText = "Allow Libertty to execute \"\(filename)\"?"
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        let quoted = "'" + filename.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let controller = open(tabbedInto: nil, workingDirectory: (filename as NSString).deletingLastPathComponent)
        controller?.focusedTerminal.sendInput(quoted + "\n")
        activate()
        return true
    }

    @objc func makeDefaultTerminal(_ sender: Any?) {
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: .unixExecutable) { error in
            guard let error else { return }
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Failed to Set Default Terminal"
                alert.informativeText = "Libertty could not be set as the default terminal application.\n\nError: \(error.localizedDescription)"
                alert.alertStyle = .warning
                alert.runModal()
            }
        }
    }

    private var isDefaultTerminal: Bool {
        NSWorkspace.shared.urlForApplication(toOpen: .unixExecutable)?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    // MARK: Config file

    /// Settings… (open_config): the config file in the user's text editor,
    /// created from the template the first time.
    static func openConfigFile() {
        let store = ConfigStore.shared
        store.ensureFile()
        let editor = NSWorkspace.shared.urlForApplication(toOpen: store.url)
            ?? NSWorkspace.shared.urlForApplication(toOpen: .plainText)
        if let editor {
            NSWorkspace.shared.open([store.url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([store.url])
        }
    }

    /// Help ▸ Get Started with Libertty…: the welcome guide.
    @objc func showWelcome(_ sender: Any?) { MainActor.assumeIsolated { WelcomeWindowController.shared.show() } }

    /// Help ▸ Migrate Keybindings with an Agent…: the prompt, to copy.
    @objc func showMigrationPrompt(_ sender: Any?) { MainActor.assumeIsolated { MigrationPrompt.copy() } }

    /// Help ▸ Libertty Help: every option, action and default keybind, as a text file.
    @objc func showHelp(_ sender: Any?) {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dev.libertty.terminal")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("Libertty Reference.txt")
        try? CLI.reference().write(to: url, atomically: true, encoding: .utf8)
        if let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText) {
            NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: Global hotkeys

    /// A `global:` keybind fired while any app may be in front.
    private func performGlobal(_ action: Action) {
        switch action {
        case .toggleVisibility:
            toggleVisibility()
        case .newWindow:
            openWindowAsked()
            activate()
        case .toggleQuickTerminal:
            // Its own panel: no window to bring forward (that would also take
            // the keyboard from it, so the next press could never put it away).
            QuickTerminal.shared.toggle()
        case .openSettings, .openConfig, .reloadConfig, .openThemeEditor, .connectToHost:
            // About the app, not a window.
            ActionDispatcher.perform(action)
        default:
            // Everything else acts on Libertty's front window, brought forward first.
            if frontController == nil { open(tabbedInto: nil) }
            showFrontWindow()
            ActionDispatcher.perform(action)
        }
    }

    /// Show/Hide All Terminals (toggle_visibility): hide Libertty when it is in
    /// front, otherwise bring its last window forward (onto the current
    /// Space) or open one.
    func toggleVisibility() {
        if NSApp.isActive, NSApp.keyWindow?.windowController is TerminalWindowController {
            NSApp.hide(nil)
            return
        }
        showFrontWindow()
    }

    private func showFrontWindow() {
        NSApp.unhide(nil)
        takeBackHeldWindows()
        guard let window = frontController?.window ?? controllers.last?.window else {
            open(tabbedInto: nil)
            return activate()
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        if !window.isOnActiveSpace {
            // Come to the user rather than switching their Space away.
            let behavior = window.collectionBehavior
            window.collectionBehavior.insert(.moveToActiveSpace)
            window.makeKeyAndOrderFront(nil)
            window.collectionBehavior = behavior
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        activate()
    }

    private func activate() {
        // A hotkey or launch is the user's own request to switch apps, which
        // is exactly the case cooperative activation may otherwise decline.
        Probe.activateApp()
    }

    // MARK: Remote control (`libertty +action`, `libertty +new-window`)

    /// `libertty +open [--split] FILE[:LINE]`: as a tab, or beside the front
    /// window's terminal (a new window when there is none).
    private func handleOpen(_ info: [String: String]) {
        guard let path = info["path"] else { return }
        let url = path.hasPrefix("http://") || path.hasPrefix("https://") ? URL(string: path) : URL(fileURLWithPath: path)
        // `--edit`/`--wait`: any text file, in the editor (a commit message has no extension).
        let edit = info["edit"] == "1"
        let wait = info["wait"].flatMap { $0.isEmpty ? nil : $0 }
        guard let url, edit ? EditorAssets.canEdit(url) : DocumentView.canShow(url) else {
            if let wait { EditorWait.post(wait) }  // nothing to wait for
            return
        }
        if let name = info["name"], !name.isEmpty { pendingDisplayNames[url.standardizedFileURL] = name }
        let line = info["line"].flatMap { Int($0) }
        guard let controller = frontController ?? open(tabbedInto: nil) else {
            if let wait { EditorWait.post(wait) }  // no window to show it in: nothing to wait for
            return
        }
        if info["split"] == "1" {
            controller.openDocumentInSplit(url, line: line, edit: edit ? true : nil, waitToken: wait)
            controller.window?.makeKeyAndOrderFront(nil)
            activate()
        } else {
            openDocument(url, line: line, edit: edit ? true : nil, waitToken: wait)
        }
    }

    /// `--open-document PATH LINE SPLIT` (from `libertty +open`, see CLI.openFiles).
    private static func launchOpenRequests() -> [[String: String]] {
        let args = CommandLine.arguments
        return args.indices.compactMap { i in
            guard args[i] == "--open-document", i + 3 < args.count else { return nil }
            // Older launchers pass three values; `--edit`/`--wait` add two more.
            var request = ["kind": "open", "path": args[i + 1], "line": args[i + 2], "split": args[i + 3]]
            if i + 5 < args.count, args[i + 4].hasPrefix("edit=") {
                request["edit"] = String(args[i + 4].dropFirst(5))
                request["wait"] = args[i + 5].hasPrefix("wait=") ? String(args[i + 5].dropFirst(5)) : ""
            }
            return request
        }
    }

    @objc private func remoteRequest(_ note: Notification) {
        guard let info = note.userInfo as? [String: String], RemoteControl.isForUs(info) else { return }
        handleRemoteRequest(info)
    }

    private func handleRemoteRequest(_ info: [String: String]) {
        // remote-control = false: what drives Libertty is refused here too, not only by the command.
        if RemoteControlPolicy.refuses(info, config: ConfigStore.shared.config) {
            return RemoteControl.answer(info, ["result": "refused", "message": RemoteControlPolicy.message])
        }
        if info["kind"] == "open" { return handleOpen(info) }
        if info["kind"] == "browser" {
            // A window to open one in: the front one, or a new one when there's none.
            BrowserAutomation.handle(info, in: allControllers, front: frontController, newWindow: { open(tabbedInto: nil) },
                                     activate: { activate() })
            return
        }
        if info["kind"] == "save-layout" {
            // `+tabs`, `+layout`: the windows as they are, with liberttyd
            // before it's asked (`host`: the one it asks, "" this Mac's).
            saveWindows()
            return LayoutStore.shared.whenSent(host: info["host"] ?? "") { RemoteControl.answer(info, ["result": "saved"]) }
        }
        if info["kind"] == "connect", let destination = info["host"] {
            return MainActor.assumeIsolated { ConnectPanel.shared.show(destination: destination) }
        }
        if info["kind"] == "new-window" {
            let command = info["command"].flatMap { $0.isEmpty ? nil : $0 }
            open(tabbedInto: info["tab"] == "1" ? frontController?.window : nil, command: command,
                 workingDirectory: info["cwd"])
            return activate()
        }
        // The Quick Terminal's pane can be split too (it's no window of the list).
        if PaneRequests.handle(info, in: controllers + [QuickTerminal.shared.windowController].compactMap { $0 }) { return }
        if ForwardRequests.handle(info, in: controllers) { return }
        if info["kind"] == "attach", let id = info["id"] {
            // `libertty +attach ID`: one of this Mac's liberttyd sessions in
            // a tab (or window) here — a window of this Mac's (the front
            // one's, unless that runs on a host: its tabs are the host's).
            let local = frontController?.host == nil ? frontController : controllers.first { $0.host == nil }
            if info["tab"] == "1", let window = local {
                window.attachTab(id, on: nil)
                window.window?.makeKeyAndOrderFront(nil)
            } else {
                let config = ConfigStore.shared.config
                let saved = SavedWindow(frame: "", sidebar: config.windowSidebar, inspector: config.windowInspector,
                                        fontSize: nil, selected: 0, tabs: [SavedTab(panes: SavedPane(session: id))])
                if let controller = TerminalWindowController.restore(saved, live: [id], config: config) { show(controller) }
            }
            return activate()
        }
        // An action is a request without a kind (`libertty +action`); one of
        // a kind not handled above does nothing.
        guard info["kind"] == nil || info["kind"] == "action", let text = info["action"], let action = Action(text),
              ActionDispatcher.allowedRemotely(action) else { return }
        ActionDispatcher.perform(action)
    }

    // MARK: Menu

    @objc func menuAction(_ sender: NSMenuItem) {
        guard let action = (sender.representedObject as? ActionBox)?.action else { return }
        // The window the menu was validated for (the key one): with a find
        // field or a document focused there, `frontController` could be
        // another window (one floating on top), or none (the Quick Terminal's panel).
        ActionDispatcher.perform(action, in: NSApp.keyWindow?.firstResponder as? TerminalView,
                                 controller: NSApp.keyWindow?.windowController as? TerminalWindowController)
    }

    /// View ▸ Customize View: one of a setting's choices, written as Settings writes it.
    @objc func chooseSetting(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? SettingChoice else { return }
        MainActor.assumeIsolated { _ = SettingsModel.shared.write(choice.key, choice.option.value) }
    }

    @objc func useFloatAsDefault(_ sender: Any?) {
        let floating = (NSApp.keyWindow?.windowController as? TerminalWindowController)?.isFloatingOnTop ?? false
        UserDefaults.standard.set(floating, forKey: TerminalWindowController.floatDefaultsKey)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let choice = item.representedObject as? SettingChoice {
            let now = ConfigStore.shared.savedConfig.values(of: choice.key).first ?? ""
            item.state = SettingsModel.matches(choice.option, now, of: choice.key) ? .on : .off
            return true
        }
        if item.action == #selector(undo(_:)) || item.action == #selector(redo(_:)) {
            let manager = MainActor.assumeIsolated { CloseUndo.shared.manager }
            let undo = item.action == #selector(undo(_:))
            item.title = undo ? manager.undoMenuItemTitle : manager.redoMenuItemTitle
            return undo ? manager.canUndo : manager.canRedo
        }
        if let action = (item.representedObject as? ActionBox)?.action, action == .toggleBroadcastInput {
            item.state = (NSApp.keyWindow?.windowController as? TerminalWindowController)?.isBroadcasting == true ? .on : .off
        }
        let controller = NSApp.keyWindow?.windowController as? TerminalWindowController
        if item.action == #selector(makeDefaultTerminal(_:)) {
            return Bundle.main.bundleURL.pathExtension == "app" && !isDefaultTerminal
        }
        if item.action == #selector(useFloatAsDefault(_:)) { return controller != nil }
        guard let action = (item.representedObject as? ActionBox)?.action else { return true }
        switch action {
        case .forkConversation:
            // (The palette and a key say why it can't; the menu only greys out.)
            guard let controller else { return false }
            return controller.whyNotFork(controller.focusedTerminal) == nil
        case .toggleSecureInput:
            item.state = SecureInput.shared.requested ? .on : .off
            return true
        case .toggleReadonly:
            let view = NSApp.keyWindow?.firstResponder as? TerminalView
            item.state = view?.isReadOnly == true ? .on : .off
            return view != nil
        case .insertFile, .insertPhoto:
            // A terminal has the keyboard and takes input.
            return controller?.insertionPane != nil
        case .toggleWindowFloatOnTop:
            item.state = controller?.isFloatingOnTop == true ? .on : .off
            return controller != nil
        case .toggleSidebar:
            item.title = controller?.isSidebarShown == false ? "Show Sidebar" : "Hide Sidebar"
            return controller != nil
        case .toggleInspector:
            item.title = controller?.isInspectorShown == true ? "Hide Inspector" : "Show Inspector"
            return controller != nil
        case .endSearch, .navigateSearch:
            return controller?.isSearching == true
        case .toggleMarkdownSource:
            let doc = controller?.selectedDocument
            item.state = doc?.showsSource == true ? .on : .off
            return doc?.isMarkdown == true
        case .toggleEditor:
            let doc = controller?.selectedDocument
            item.state = doc?.isEditing == true ? .on : .off
            return doc?.kind == .text
        case .toggleSplitZoom:
            // A check while zoomed: otherwise nothing says the other panes are there.
            item.state = controller?.isZoomed == true ? .on : .off
            return (controller?.selectedPaneCount ?? 0) > 1
        case .restartSurface:
            return controller?.canRestartFocusedPane == true
        case .parkSurface:
            return controller?.canParkFocusedPane == true
        case .moveSurfaceToNewTab, .moveSurfaceToNewWindow:
            return controller?.canMoveFocusedPaneOut == true
        case .moveSurfaceToTab(let n):
            return controller?.canMoveFocusedPane(toTab: n) == true
        case .moveTabToNewWindow:
            return controller?.canMoveSelectedTabOut == true
        case .unparkSurface:
            return controller?.parkedPanes.isEmpty == false
        case .closeWorkspace, .nextWorkspace, .previousWorkspace, .moveTabToWorkspace:
            return (controller?.workspaceNames.count ?? 0) > 1
        case .floatSurface:
            let floating = controller?.hasFloatingPane == true
            item.title = floating ? "Bring Back Floating Pane" : "Float Pane"
            return floating || controller?.canParkFocusedPane == true
        case .newWindow, .newTab, .closeAllWindows, .toggleVisibility, .openSettings, .openConfig, .reloadConfig, .openThemeEditor, .quit,
             .copyDebugInfo:
            return true
        default:
            return controller != nil
        }
    }

    /// Menu items' icons, set as their menu first opens (menuNeedsUpdate):
    /// loading some eighty symbol images took a dozen milliseconds of launch.
    private var menuSymbols: [ObjectIdentifier: (menu: NSMenu, items: [(NSMenuItem, String, String)])] = [:]

    /// Ghostty's menus (macos/Sources/App/MainMenu.xib), item for item, with
    /// its menu icons, for what Libertty has. Key equivalents come from the
    /// keybind table, so a rebound key shows (and works) in the menu, and an
    /// unbound one leaves it.
    private func makeMainMenu(_ keybinds: Keybinds) -> NSMenu {
        let main = NSMenu()
        menuSymbols = [:]

        @discardableResult
        func item(_ title: String, _ action: Action? = nil, selector: Selector? = nil, key: String = "",
                  mods: NSEvent.ModifierFlags = [.command], symbol: String? = nil, in menu: NSMenu) -> NSMenuItem {
            let item = menu.addItem(withTitle: L10n.t(title), action: selector ?? #selector(menuAction(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            if let action {
                if selector == nil {
                    item.target = self
                    item.representedObject = ActionBox(action)
                }
                if let trigger = keybinds.trigger(for: action) {
                    (item.keyEquivalent, item.keyEquivalentModifierMask) = trigger.menuEquivalent
                } else {
                    item.keyEquivalent = ""
                }
            }
            // Menu icons are the norm from macOS 26 on, as in Ghostty.
            if let symbol, #available(macOS 26, *) {
                menuSymbols[ObjectIdentifier(menu), default: (menu, [])].items.append((item, symbol, title))
                menu.delegate = self
            }
            return item
        }

        let app = submenu("Libertty", in: main)
        item("About Libertty", selector: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), symbol: "info.circle", in: app)
        let update = item(MainActor.assumeIsolated { UpdateController.shared.isReady } ? "Restart to Update…" : "Check for Updates…",
                          selector: #selector(UpdateController.checkForUpdates(_:)), symbol: "arrow.down.circle", in: app)
        update.target = MainActor.assumeIsolated { UpdateController.shared }
        app.addItem(.separator())
        item("Settings…", .openSettings, symbol: "gear", in: app)
        item("Open Config File", .openConfig, symbol: "doc.text", in: app)
        item("Reload Configuration", .reloadConfig, symbol: "arrow.trianglehead.2.clockwise.rotate.90", in: app)
        item("Theme Editor…", .openThemeEditor, symbol: "paintbrush", in: app)
        item("Secure Keyboard Entry", .toggleSecureInput, symbol: "lock.display", in: app)
        // (Its panel and controls are made when it's first chosen, not at launch.)
        item("Web Access…", selector: #selector(showWebAccess(_:)), symbol: "globe", in: app).target = self
        item("Make Libertty the Default Terminal", selector: #selector(makeDefaultTerminal(_:)), symbol: "star.fill", in: app)
            .target = self
        app.addItem(.separator())
        let services = NSMenu(title: "Services")
        app.addItem(withTitle: "Services", action: nil, keyEquivalent: "").submenu = services
        NSApp.servicesMenu = services
        app.addItem(.separator())
        item("Hide Libertty", selector: #selector(NSApplication.hide(_:)), key: "h", in: app)
        item("Hide Others", selector: #selector(NSApplication.hideOtherApplications(_:)), key: "h",
             mods: [.command, .option], in: app)
        item("Show All", selector: #selector(NSApplication.unhideAllApplications(_:)), in: app)
        app.addItem(.separator())
        item("Quit Libertty", .quit, selector: #selector(NSApplication.terminate(_:)), in: app)
        if Persistence.enabled {
            // Quitting keeps the programs running; this one ends them first.
            let end = item("Quit and End Sessions", selector: #selector(quitEndingSessions(_:)), key: "q",
                           mods: [.command, .option], in: app)
            end.target = self
            end.isAlternate = true
        }

        let file = submenu("File", in: main)
        item("New Window", .newWindow, symbol: "macwindow.badge.plus", in: file)
        item("New Tab", .newTab, symbol: "macwindow", in: file)
        item("Go to Directory…", .gotoDirectory, symbol: "folder", in: file)
        item("Resume Conversation…", .resumeConversation, symbol: "bubble.left.and.text.bubble.right", in: file)
        item("Fork Conversation", .forkConversation(.split), symbol: "arrow.triangle.branch", in: file)
        item("New Tab in Worktree…", .newTabInWorktree, symbol: "arrow.triangle.branch", in: file)
        item("Connect to Host…", .connectToHost, symbol: "network", in: file)
        file.addItem(.separator())
        item("Split Right", .newSplit(.right), symbol: "rectangle.righthalf.inset.filled", in: file)
        item("Split Left", .newSplit(.left), symbol: "rectangle.leadinghalf.inset.filled", in: file)
        item("Split Down", .newSplit(.down), symbol: "rectangle.bottomhalf.inset.filled", in: file)
        item("Split Up", .newSplit(.up), symbol: "rectangle.tophalf.inset.filled", in: file)
        item("Split Best Fit", .newSplitAuto, symbol: "rectangle.split.2x2", in: file)
        file.addItem(.separator())
        item("Close", .closeSurface, symbol: "xmark", in: file)
        item("Close Tab", .closeTab, in: file)
        item("Close Window", .closeWindow, in: file)
        item("Close All Windows", .closeAllWindows, in: file)
        file.addItem(.separator())
        item("Close Other Panes", .closeOtherPanes, in: file)
        item("Close Other Tabs", .closeOtherTabs, in: file)
        file.addItem(.separator())
        // To whatever has the keyboard: a document in the editor saves (DocumentView.saveDocument).
        item("Save", selector: #selector(DocumentView.saveDocument(_:)), key: "s", symbol: "square.and.arrow.down", in: file)
        file.addItem(.separator())
        item("Quick Look", .quickLook, symbol: "eye", in: file)
        item("Export Text As…", .writeScrollbackFile("save"), symbol: "square.and.arrow.up", in: file)
        item("Open Scrollback in Tab", .writeScrollbackFile("open"), symbol: "doc.text", in: file)

        let edit = submenu("Edit", in: main)
        // Standard selectors, so text fields (the title prompts) edit as usual.
        item("Undo", selector: #selector(undo(_:)), key: "z", in: edit)
        item("Redo", selector: #selector(redo(_:)), key: "z", mods: [.command, .shift], in: edit)
        edit.addItem(.separator())
        item("Copy", .copyToClipboard, selector: #selector(NSText.copy(_:)), in: edit)
        item("Paste", .pasteFromClipboard, selector: #selector(NSText.paste(_:)), in: edit)
        item("Paste and Match Style", .pasteMatchingStyle, symbol: "doc.on.clipboard", in: edit)
        item("Attach Files…", .insertFile, symbol: "doc.badge.plus", in: edit)
        item("Attach from Photos…", .insertPhoto, symbol: "photo.badge.plus", in: edit)
        item("Select All", .selectAll, selector: #selector(NSResponder.selectAll(_:)), in: edit)
        item("Copy Output of Last Command", .copyCommandOutput, symbol: "text.append", in: edit)
        item("Copy Pane ID", .copyPaneID, symbol: "doc.on.doc", in: edit)
        item("Copy Session Link", .copySessionLink, symbol: "link", in: edit)
        item("Copy Mode", .toggleCopyMode, symbol: "character.cursor.ibeam", in: edit)
        item("Hint Mode", .toggleHintMode, symbol: "character.textbox", in: edit)
        item("Compose Prompt…", .toggleComposer, symbol: "square.and.pencil", in: edit)
        item("Prompt Queue…", .togglePromptQueue, symbol: "text.line.first.and.arrowtriangle.forward", in: edit)
        edit.addItem(.separator())
        let find = NSMenu(title: "Find")
        let findParent = edit.addItem(withTitle: "Find", action: nil, keyEquivalent: "")
        findParent.submenu = find
        if #available(macOS 26, *) {
            findParent.image = LineIcons.image("text.page.badge.magnifyingglass", description: "Find")
        }
        item("Find...", .startSearch, symbol: "magnifyingglass", in: find)
        item("Find Next", .navigateSearch(next: true), in: find)
        item("Find Previous", .navigateSearch(next: false), in: find)
        find.addItem(.separator())
        item("Hide Find Bar", .endSearch, in: find)
        find.addItem(.separator())
        item("Use Selection for Find", .searchSelection, in: find)

        edit.addItem(.separator())
        // Lets the system put Emoji & Symbols, AutoFill… here too.
        item("Emoji & Symbols", selector: #selector(NSApplication.orderFrontCharacterPalette(_:)), key: " ",
             mods: [.command, .control], symbol: "face.smiling", in: edit)

        let view = submenu("View", in: main)
        item("Command Palette", .toggleCommandPalette, symbol: "filemenu.and.selection", in: view)
        item("Go to Pane...", .gotoPane, symbol: "rectangle.3.group", in: view)
        item("Jump to Pane Needing You", .gotoAttention, symbol: "exclamationmark.bubble", in: view)
        item("Toggle Dark Mode", .toggleAppearance, symbol: "circle.lefthalf.filled", in: view)
        view.addItem(.separator())
        item("Show Sidebar", .toggleSidebar, symbol: "sidebar.left", in: view)
        item("Show Inspector", .toggleInspector, symbol: "sidebar.right", in: view)
        // Rex's View ▸ Customize View: the look, without opening Settings.
        let customize = NSMenu(title: L10n.t("Customize View"))
        let customizeItem = view.addItem(withTitle: L10n.t("Customize View"), action: nil, keyEquivalent: "")
        customizeItem.submenu = customize
        if #available(macOS 26, *) {
            customizeItem.image = LineIcons.image("slider.horizontal.3", description: "Customize View")
        }
        for (title, key) in [("Color Scheme", "window-theme"), ("Tab Style", "tab-bar"), ("Pane Style", "pane-style"),
                             ("Interface Style", "interface-style"), ("Toolbar", "toolbar")] {
            let choices = NSMenu(title: title)
            customize.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = choices
            for option in SettingsRegistry.item(key)?.options ?? [] {
                let choice = choices.addItem(withTitle: option.label, action: #selector(chooseSetting(_:)), keyEquivalent: "")
                choice.target = self
                choice.representedObject = SettingChoice(key: key, option: option)
            }
        }
        view.addItem(.separator())
        item("Reset Font Size", .resetFontSize, symbol: "textformat.size", in: view)
        item("Increase Font Size", .increaseFontSize(1), symbol: "textformat.size.larger", in: view)
        item("Decrease Font Size", .decreaseFontSize(1), symbol: "textformat.size.smaller", in: view)
        view.addItem(.separator())
        item("Change Tab Title...", .promptTabTitle, symbol: "pencil.line", in: view)
        item("Change Terminal Title...", .promptSurfaceTitle, in: view)
        item("Terminal Read-only", .toggleReadonly, symbol: "eye.fill", in: view)
        item("Show Markdown Source", .toggleMarkdownSource, symbol: "chevron.left.forwardslash.chevron.right", in: view)
        item("Edit Document", .toggleEditor, symbol: "pencil", in: view)
        view.addItem(.separator())
        item("Git", .openGit, symbol: "arrow.triangle.branch", in: view)
        item("Browser", .openBrowser, symbol: "globe", in: view)
        item("Tasks", .openTasks, symbol: "gauge.with.dots.needle.33percent", in: view)
        item("New Canvas", .newCanvas, symbol: CanvasBlock.symbol, in: view)
        item("Profiler", .openProfiler, symbol: ProfilerBlock.symbol, in: view)
        item("Board", .openBoard, symbol: BoardBlock.symbol, in: view)
        item("Plugins", .openPlugins, symbol: PluginsBlock.symbol, in: view)
        item("Screen", .openScreen, symbol: ScreenShareBlock.symbol, in: view)

        let window = submenu("Window", in: main)
        item("Minimize", selector: #selector(NSWindow.performMiniaturize(_:)), key: "m", in: window)
        item("Zoom", selector: #selector(NSWindow.performZoom(_:)), in: window)
        window.addItem(.separator())
        // Not taken from the keybinds (as in Ghostty): a custom key here
        // would disable macOS's own full-screen shortcut.
        item("Toggle Full Screen", selector: #selector(NSWindow.toggleFullScreen(_:)), key: "f",
             mods: [.command, .control], symbol: "square.arrowtriangle.4.outward", in: window)
        item("Show/Hide All Terminals", .toggleVisibility, symbol: "eye", in: window)
        item("Quick Terminal", .toggleQuickTerminal, symbol: "rectangle.topthird.inset.filled", in: window)
        item("Picture in Picture", .togglePictureInPicture, symbol: "pip", in: window)
        window.addItem(.separator())
        item("Broadcast Input to All Panes", .toggleBroadcastInput, symbol: "dot.radiowaves.left.and.right", in: window)
        item("Show All Tabs", .toggleTabOverview, symbol: "square.grid.2x2", in: window)
        item("Show Previous Tab", .previousTab, in: window)
        item("Show Next Tab", .nextTab, in: window)
        window.addItem(.separator())
        item("Zoom Split", .toggleSplitZoom, symbol: "arrow.up.left.and.arrow.down.right", in: window)
        item("Restart Shell in Pane", .restartSurface, symbol: "arrow.counterclockwise", in: window)
        item("Park Pane", .parkSurface, symbol: "tray.and.arrow.down", in: window)
        item("Unpark Pane", .unparkSurface, symbol: "tray.and.arrow.up", in: window)
        item("Float Pane", .floatSurface, symbol: "pip.enter", in: window)
        item("New Floating Pane", .newFloatingPane, symbol: "macwindow.badge.plus", in: window)
        item("Toggle Floating Panes", .toggleFloatingPanes, symbol: "rectangle.on.rectangle", in: window)
        item("Move Pane to New Tab", .moveSurfaceToNewTab, symbol: "rectangle.portrait.and.arrow.right", in: window)
        let movePane = NSMenu(title: Self.movePaneMenuTitle)
        movePane.delegate = self
        window.addItem(withTitle: Self.movePaneMenuTitle, action: nil, keyEquivalent: "").submenu = movePane
        item("Move Pane to New Window", .moveSurfaceToNewWindow, symbol: "macwindow.badge.plus", in: window)
        item("Move Tab to New Window", .moveTabToNewWindow, symbol: "uiwindow.split.2x1", in: window)
        item("Move Tab Left", .moveTab(-1), symbol: "arrow.left.arrow.right", in: window)
        item("Move Tab Right", .moveTab(1), in: window)
        item("Move Tab to Next Workspace", .moveTabToWorkspace(.next), symbol: "square.stack.3d.up", in: window)
        item("Move Tab to Previous Workspace", .moveTabToWorkspace(.previous), in: window)
        window.addItem(.separator())
        item("New Workspace…", .newWorkspace, symbol: "square.stack.3d.up", in: window)
        item("Rename Workspace…", .renameWorkspace, in: window)
        item("Close Workspace", .closeWorkspace, in: window)
        item("Show Next Workspace", .nextWorkspace, in: window)
        item("Show Previous Workspace", .previousWorkspace, in: window)
        window.addItem(.separator())
        item("Select Previous Split", .gotoSplit(.previous), symbol: "chevron.backward.2", in: window)
        item("Select Next Split", .gotoSplit(.next), symbol: "chevron.forward.2", in: window)
        let select = NSMenu(title: "Select Split")
        window.addItem(withTitle: "Select Split", action: nil, keyEquivalent: "").submenu = select
        item("Select Split Above", .gotoSplit(.direction(.up)), symbol: "arrow.up", in: select)
        item("Select Split Below", .gotoSplit(.direction(.down)), symbol: "arrow.down", in: select)
        item("Select Split Left", .gotoSplit(.direction(.left)), symbol: "arrow.left", in: select)
        item("Select Split Right", .gotoSplit(.direction(.right)), symbol: "arrow.right", in: select)
        let resize = NSMenu(title: "Resize Split")
        window.addItem(withTitle: "Resize Split", action: nil, keyEquivalent: "").submenu = resize
        item("Equalize Splits", .equalizeSplits,
             symbol: "inset.filled.topleft.topright.bottomleft.bottomright.rectangle", in: resize)
        resize.addItem(.separator())
        item("Move Divider Up", .resizeSplit(.up, 10), symbol: "arrow.up.to.line", in: resize)
        item("Move Divider Down", .resizeSplit(.down, 10), symbol: "arrow.down.to.line", in: resize)
        item("Move Divider Left", .resizeSplit(.left, 10), symbol: "arrow.left.to.line", in: resize)
        item("Move Divider Right", .resizeSplit(.right, 10), symbol: "arrow.right.to.line", in: resize)
        window.addItem(.separator())
        item("Return To Default Size", .resetWindowSize, in: window)
        window.addItem(.separator())
        item("Float on Top", .toggleWindowFloatOnTop, symbol: "square.filled.on.square", in: window)
        item("Use as Default", selector: #selector(useFloatAsDefault(_:)), in: window).target = self
        window.addItem(.separator())
        item("Bring All to Front", selector: #selector(NSApplication.arrangeInFront(_:)), in: window)
        NSApp.windowsMenu = window

        let help = submenu("Help", in: main)
        item("Libertty Help", selector: #selector(showHelp(_:)), key: "?", in: help).target = self
        item("Get Started with Libertty…", selector: #selector(showWelcome(_:)), in: help).target = self
        item("Migrate Keybindings with an Agent…", selector: #selector(showMigrationPrompt(_:)), in: help).target = self
        help.addItem(.separator())
        item("Copy Debug Info", .copyDebugInfo, symbol: "info.circle", in: help)
        NSApp.helpMenu = help

        return main
    }

    private func submenu(_ title: String, in main: NSMenu) -> NSMenu {
        let item = main.addItem(withTitle: L10n.t(title), action: nil, keyEquivalent: "")
        let menu = NSMenu(title: L10n.t(title))
        item.submenu = menu
        return menu
    }
}

/// Finder Services ▸ New Libertty Tab/Window Here (declared in Info.plist).
final class ServiceProvider: NSObject {
    @objc func openTab(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        open(pasteboard, tab: true, error: error)
    }

    @objc func openWindow(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        open(pasteboard, tab: false, error: error)
    }

    private func open(_ pasteboard: NSPasteboard, tab: Bool, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else {
            error.pointee = "Could not load any folder from the selection."
            return
        }
        // Files open in their folder.
        let dirs = Set(urls.map { url -> String in
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? url.hasDirectoryPath
            return (isDir ? url : url.deletingLastPathComponent()).path
        })
        (NSApp.delegate as? AppDelegate)?.openHere(dirs.sorted(), tab: tab)
    }
}
