import AppKit
import LiberttyCore

/// ⌘⇧P (Ghostty's toggle_command_palette): type to find any command, a pane
/// of any window, a liberttyd session no window shows, or a theme; Return
/// runs it. ⌘P opens it on the panes alone (Go to Pane, after GoRex).
final class CommandPalette: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    /// What an item is: the scope chips and the section headings follow it.
    enum Kind: Equatable { case pane, conversation, folder, workspace, session, command, theme, setting, option }

    struct Item {
        var title: String
        var subtitle: String = ""
        var symbol: String
        var shortcut: String = ""
        var kind: Kind = .command
        /// Settings tried out in every window while the item is selected
        /// (themes, a picker's options); running it keeps them.
        var preview: [(key: String, value: String)] = []
        /// A setting's choices, listed in place of everything when it runs.
        var picker: SettingPicker?
        /// The title in its own font (the font picker's rows).
        var font: NSFont?
        /// ⌥↵: another way to run it (a folder: cd there in the focused pane).
        var alternate: (() -> Void)?
        /// A config key typed in place (any key without a picker).
        var editKey: String?
        /// A page of its own instead of running (Forward Port…).
        var page: Page?
        /// More words it's found by, not shown: a translated command's English.
        var keywords = ""
        /// Its place in a script's list (`libertty +pick`).
        var index: Int? = nil
        /// It only says something (a page's "Nothing is forwarded yet"):
        /// Return and a click do nothing, and the palette stays.
        var inert = false
        /// Changes what's there (a page's Close, its Undo Close): run only
        /// when picked, never the row selected as the page comes up.
        var manualOnly = false
        /// Found only by words its own begin with, not letters scattered
        /// through it (a row that flips a setting at once: "forward" mustn't
        /// bring up Turn Off Show the sidebar in new windows).
        var wordsOnly = false
        /// Its subtitle is words ("Reachable on this Mac afterwards.", "recent"),
        /// set as text: monospaced type is for keys, paths and values.
        var prose = false
        var run: () -> Void
    }

    /// A command that opens a page of its own: the palette lists what
    /// `rows` makes of the text typed there, and Return runs the selected
    /// row (Forward Port…: a port, host:port or URL on the pane's host).
    struct Page {
        var placeholder: String
        var rows: (String) -> [Item]
    }

    /// The chips under the field (Tern's All / Commands / Files / Sessions…).
    enum Scope: CaseIterable {
        case all, panes, conversations, folders, commands, workspaces, sessions, themes, settings
        var title: String {
            let english = switch self {
            case .all: "All"
            case .panes: "Panes"
            case .conversations: "Conversations"
            case .folders: "Folders"
            case .commands: "Commands"
            case .workspaces: "Workspaces"
            case .sessions: "Sessions"
            case .themes: "Themes"
            case .settings: "Settings"
            }
            return L10n.t(english)
        }
        func admits(_ kind: Kind) -> Bool {
            switch self {
            case .all: kind != .option
            case .panes: kind == .pane
            case .conversations: kind == .conversation
            case .folders: kind == .folder
            case .commands: kind == .command
            case .workspaces: kind == .workspace
            case .sessions: kind == .session
            case .themes: kind == .theme
            case .settings: kind == .setting
            }
        }
    }

    private enum Row {
        case group(String)
        case item(Item)
    }

    private static var current: CommandPalette?

    /// `scope`: the chip it opens on (Go to Directory: Folders).
    static func toggle(in controller: TerminalWindowController?, panesOnly: Bool = false, scope: Scope = .all) {
        // A script asking over this window has the palette's place: it comes forward instead.
        if let window = controller?.window, let asking = prompts.first(where: { $0.parent === window }) {
            asking.panel.makeKeyAndOrderFront(nil)
            return
        }
        if let open = current {
            open.close()
            // ⌘P with the commands open switches to the panes, and back
            // (whichever chip was picked since).
            if open.panesOnly == panesOnly, open.openedScope == scope { return }
        }
        guard let controller, let window = controller.window else { return }
        let palette = CommandPalette(controller: controller, parent: window, panesOnly: panesOnly, scope: scope)
        current = palette
        palette.show()
    }

    private weak var controller: TerminalWindowController?
    private weak var parent: NSWindow?
    private let panesOnly: Bool
    private let panel: QuickPanel
    /// (Dots, for a script asking for a secret: `+input --secure`.)
    private lazy var field: NSTextField = prompt?.secure == true ? NSSecureTextField() : NSTextField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private var all: [Item] = []
    private var shown: [Item] = []
    private var rows: [Row] = []
    private var scope = Scope.all
    /// The chip it opened on, which its shortcut toggles.
    private let openedScope: Scope
    /// The chips this window has: no Folders for a host's (they'd be that machine's).
    private var scopes: [Scope] {
        Scope.allCases.filter { $0 != .folders || controller?.host == nil }
    }
    private var chips: [(scope: Scope, button: ScopeChip)] = []
    private let searchIcon = NSImageView()
    private let topLine = NSView(), footerLine = NSView()
    private var footer: (hints: NSStackView, close: NSStackView)?
    private var topCap: KeyCap?
    private var dim: NSView?
    private var veilTint: NSView?
    private static let width: CGFloat = 640, itemHeight: CGFloat = 40, groupHeight: CGFloat = 32,
                       helpHeight: CGFloat = 22
    private static let topHeight: CGFloat = 54, chipsHeight: CGFloat = 34, footerHeight: CGFloat = 38
    private static let maxListHeight: CGFloat = 400

    private init(controller: TerminalWindowController, parent: NSWindow, panesOnly: Bool, scope: Scope) {
        self.controller = controller
        self.parent = parent
        self.panesOnly = panesOnly
        // No Folders for a host's window: it opens on everything instead
        // (its shortcut still closes it: `openedScope` is what was asked for).
        let shown = scope == .folders && controller.host != nil ? .all : scope
        self.scope = panesOnly ? .all : shown
        openedScope = scope
        Self.lastListing = nil
        panel = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 60),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        all = panesOnly ? Self.panes(around: controller) + Self.conversations(around: controller)
            : Self.panes(around: controller) + Self.conversations(around: controller) + Self.folders(around: controller) + items()
        build()
        filter("")
        if !panesOnly { askForSessions() }
    }

    /// Sessions this Mac's liberttyd keeps that no window shows (a host's
    /// window shows that machine's sessions only: not these), asked off the
    /// main thread: a liberttyd busy or stuck would hold the palette up for
    /// as long as it takes to give up on it. Their rows come with its
    /// answer, where they'd have been listed.
    private func askForSessions() {
        guard Persistence.enabled, controller?.host == nil else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let sessions = DaemonClient.sessions()
            DispatchQueue.main.async {
                guard let self, Self.current === self, let sessions else { return }
                self.add(sessions)
            }
        }
    }

    private func add(_ sessions: [SessionInfo]) {
        // But the Quick Terminal's, not down yet: it attaches that one itself.
        let quick = QuickTerminal.shared.sessionToAttach
        let controller = self.controller
        let items = sessions.filter { $0.clients == 0 && $0.id != quick }.map { s in
            let dir = SessionInfo.directory(fromPwd: s.workingDirectory).map { ($0 as NSString).abbreviatingWithTildeInPath } ?? ""
            return Item(title: "Show Session \(s.id)", subtitle: [s.title, dir].filter { !$0.isEmpty }.joined(separator: " · "),
                        symbol: "rectangle.stack", kind: .session) { [weak controller] in controller?.attachTab(s.id, on: nil) }
        }
        guard !items.isEmpty else { return }
        // After the workspaces, before the themes.
        func adding(to list: [Item]) -> [Item] {
            var list = list
            list.insert(contentsOf: items, at: list.firstIndex { $0.kind == .theme } ?? list.endIndex)
            return list
        }
        // A setting's choices (or a page) up meanwhile: with the list it goes back to.
        if var before = beforePicker {
            before.all = adding(to: before.all)
            beforePicker = before
            return
        }
        all = adding(to: all)
        guard scope.admits(.session) else { return }
        // Listed again, with the row picked still picked (new rows may come above it).
        let row = table.selectedRow
        var picked: Item?
        if !noMatches, rows.indices.contains(row), case .item(let item) = rows[row] { picked = item }
        filter(field.stringValue)
        if let picked, let again = rows.firstIndex(where: {
            if case .item(let item) = $0 { item.title == picked.title && item.subtitle == picked.subtitle && item.kind == picked.kind } else { false }
        }), again != table.selectedRow {
            table.selectRowIndexes([again], byExtendingSelection: false)
            table.scrollRowToVisible(again)
        }
    }

    // MARK: A script's question (libertty +pick, +input)

    /// The question this page asks, when it's one: its items in place of
    /// the palette's, or a line to type.
    private var prompt: ScriptPrompt?
    /// How it ended, said once.
    private var onAnswer: ((ScriptPrompt.Answer) -> Void)?
    /// `--multiple`: the items marked so far, by their place in the list.
    private var marked: Set<Int> = []
    private let promptTitle = NSTextField(labelWithString: "")
    private let promptAsker = NSTextField(labelWithString: "")
    /// Who asks, as `promptAsker` says it before any time left.
    private var asker = ""
    /// Asked from a muted tab (Mute Tab): it waits over its window without
    /// the Dock icon asking for you.
    private var askedQuietly = false
    /// The questions up now, a window each (the palette itself is `current`).
    private static var prompts: [CommandPalette] = []

    /// Ask `prompt` over `controller`'s window, as a page of the palette
    /// (the palette open there gives way); `answered` hears how it ended:
    /// Return, a click, Esc. Nil when the window has nowhere to show it.
    static func ask(_ prompt: ScriptPrompt, from asker: String, in controller: TerminalWindowController, quietly: Bool = false,
                    answered: @escaping (ScriptPrompt.Answer) -> Void) -> CommandPalette? {
        guard let window = controller.window, !prompts.contains(where: { $0.parent === window }) else { return nil }
        if let open = current, open.parent === window { open.close() }
        let page = CommandPalette(controller: controller, parent: window, prompt: prompt, asker: asker, answered: answered)
        page.askedQuietly = quietly
        prompts.append(page)
        page.show()
        return page
    }

    private init(controller: TerminalWindowController, parent: NSWindow, prompt: ScriptPrompt, asker: String,
                 answered: @escaping (ScriptPrompt.Answer) -> Void) {
        self.controller = controller
        self.parent = parent
        panesOnly = false
        openedScope = .all
        panel = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 60),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        self.prompt = prompt
        onAnswer = answered
        // `--multiple`: each row its box, empty until Tab (or a click) marks it.
        all = prompt.items.enumerated().map { i, item in
            Item(title: item.label, subtitle: item.detail, symbol: prompt.multiple ? Self.unmarked : "", kind: .option, index: i) {}
        }
        build()
        promptTitle.stringValue = Self.promptTitle(of: prompt)
        self.asker = asker.isEmpty ? "" : String(format: L10n.t("From %@"), asker)
        promptAsker.stringValue = self.asker
        switch prompt.kind {
        case .input:
            field.placeholderString = prompt.placeholder.isEmpty ? L10n.t("Type your answer") : prompt.placeholder
            field.stringValue = prompt.value
            // A line to write (a secret), not a list to search.
            searchIcon.image = LineIcons.image(prompt.secure ? "key" : "character.cursor.ibeam", pointSize: 15)
        case .pick:
            field.placeholderString = L10n.t(prompt.allowOther ? "Type to narrow the list, or your own answer" : "Type to narrow the list")
        }
        filter(field.stringValue)
    }

    /// What it asks: the script's words, else what kind of answer it wants.
    private static func promptTitle(of prompt: ScriptPrompt) -> String {
        guard prompt.title.isEmpty else { return prompt.title }
        switch prompt.kind {
        case .input: return L10n.t("A script asks for an answer")
        case .pick: return L10n.t(prompt.multiple ? "A script asks you to choose any of these" : "A script asks you to choose one")
        }
    }

    /// A click on a row: chosen (or, with `--multiple`, marked); the row
    /// for what's typed answers with it.
    private func pick(_ item: Item) {
        guard let prompt else { return }
        // `--allow-other`'s own answer: what its row says, without the spaces around it.
        guard let i = item.index else { return finish(.text(field.stringValue.trimmingCharacters(in: .whitespaces))) }
        if prompt.multiple { return toggleMark(i) }
        finish(.chosen([i]))
    }

    /// Return: what's typed, the item selected — or with marks, those.
    private func submitPrompt() {
        guard let prompt else { return }
        if prompt.kind == .input { return finish(.text(field.stringValue)) }
        if prompt.multiple, !marked.isEmpty { return finish(.chosen(marked.sorted())) }
        let row = table.selectedRow
        guard !noMatches, rows.indices.contains(row), case .item(let item) = rows[row] else { return NSSound.beep() }
        // `--allow-other`'s own answer: what its row says, without the spaces around it.
        guard let i = item.index else { return finish(.text(field.stringValue.trimmingCharacters(in: .whitespaces))) }
        finish(.chosen([i]))
    }

    /// Tab (`--multiple`): the selected item marked, or not any more, and
    /// on to the next (back, with ⇧).
    private func mark(then delta: Int) {
        guard prompt?.multiple == true else { return NSSound.beep() }
        let row = table.selectedRow
        guard !noMatches, rows.indices.contains(row), case .item(let item) = rows[row], let i = item.index else { return }
        toggleMark(i)
        move(delta)
    }

    private func toggleMark(_ i: Int) {
        if marked.remove(i) == nil { marked.insert(i) }
        all = all.map { item in
            var item = item
            item.symbol = item.index.map { marked.contains($0) } == true ? Self.marked : Self.unmarked
            return item
        }
        let row = table.selectedRow
        filter(field.stringValue)
        if rows.indices.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
    }

    /// A `--multiple` row's box, as a setting's switch rows draw theirs.
    private static let marked = "checkmark.square", unmarked = "square"

    /// What's left of its time, after who asks ("From Tab 1 · 9 s left"):
    /// a question with a timeout doesn't go without warning.
    func showTimeLeft(_ seconds: TimeInterval) {
        let before = promptAsker.intrinsicContentSize.width
        promptAsker.stringValue = [asker, Self.timeLeft(seconds)].filter { !$0.isEmpty }.joined(separator: " · ")
        if promptAsker.intrinsicContentSize.width != before { layout() }
    }

    /// "28 s left", "3 min left": whole seconds or minutes, up. (A time as
    /// long as `--timeout 1e19` is no Int; nobody waits past a year.)
    static func timeLeft(_ seconds: TimeInterval) -> String {
        let s = seconds.isNaN ? 0 : Int(min(max(0, seconds.rounded(.up)), 366 * 86400))
        return s < 120 ? String(format: L10n.t("%@ s left"), "\(s)")
            : String(format: L10n.t("%@ min left"), "\((s + 59) / 60)")
    }

    /// Answered: told, and the page goes.
    private func finish(_ answer: ScriptPrompt.Answer) {
        let told = onAnswer
        onAnswer = nil
        closePrompt(refocus: true)
        told?(answer)
    }

    /// Its window has the keyboard again: the question takes it.
    func takeKeyboard() {
        guard Self.prompts.contains(where: { $0 === self }), panel.isVisible, !panel.isKeyWindow else { return }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    /// Taken down without an answer (its time ran out, what it was for went
    /// away): nobody to tell. The keyboard goes back to the window only if
    /// it was here: a question that's over takes it from nobody.
    func withdraw() {
        onAnswer = nil
        closePrompt(refocus: false)
    }

    /// Gone, as cancelled unless an answer was told already.
    private func closePrompt(refocus: Bool) {
        guard let i = Self.prompts.firstIndex(where: { $0 === self }) else { return }
        Self.prompts.remove(at: i)
        let hadKeyboard = panel.isKeyWindow
        dim?.removeFromSuperview()
        dim = nil
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if refocus || hadKeyboard, let controller { controller.window?.makeKeyAndOrderFront(nil) }
        let told = onAnswer
        onAnswer = nil
        told?(.cancelled)
    }

    /// The question up over the probe's window, as it shows: its title,
    /// who asks, what's typed, and its rows (`--ui-probe`).
    static var shownPrompt: String? {
        guard let page = prompts.last else { return nil }
        let rows = page.noMatches ? [page.noMatchesText] : page.shown.map { ($0.symbol == marked ? "✓ " : "") + $0.title }
        return ([page.promptTitle.stringValue, page.promptAsker.stringValue, "[" + page.field.stringValue + "]"] + rows)
            .filter { !$0.isEmpty }.joined(separator: " | ")
    }

    // MARK: Contents

    /// Every pane of every window and of the quick terminal — terminals,
    /// documents beside them, document tabs — with its program (or name),
    /// its folder, and where it is. Picking one brings its window, tab and
    /// split forward. (Without the app's window list — a `--ui-probe` run —
    /// this window's.)
    private static func panes(around current: TerminalWindowController) -> [Item] {
        var windows = (NSApp.delegate as? AppDelegate)?.windowControllers ?? [current]
        let quick = QuickTerminal.shared.windowController
        if let quick, !windows.contains(where: { $0 === quick }) { windows.append(quick) }
        let named = windows.filter { $0 !== quick }.count > 1
        var out: [Item] = []
        for controller in windows {
            let isQuick = controller === quick
            let groups = controller.workspaceTabs
            let workspaceNames = controller.workspaceNames
            for (w, group) in groups.enumerated() {
              for (t, tab) in group.enumerated() {
                let tabWord = L10n.t("Tab") + " \(t + 1)"
                var place = !isQuick ? tabWord : group.count > 1 ? L10n.t("Quick Terminal") + " · " + tabWord : L10n.t("Quick Terminal")
                if groups.count > 1, !isQuick { place = workspaceNames[w] + " · " + place }
                // The name you gave the tab finds its panes too.
                if !tab.titleOverride.isEmpty { place += " · " + tab.titleOverride }
                if (tab.container?.views.count ?? 0) > 1 { place += " · " + L10n.t("split") }
                if named, !isQuick { place += " · " + (controller.window?.title ?? "") }
                func open(_ leaf: NSView?) -> () -> Void {
                    return { [weak controller, weak tab, weak leaf] in
                        guard let controller, let tab else { return }
                        if isQuick { QuickTerminal.shared.show() }
                        // Another window's pane brings Libertty's window forward too.
                        if controller.reveal(leaf, in: tab) { Probe.activateApp() }
                    }
                }
                if let doc = tab.document {
                    out.append(Item(title: doc.title, subtitle: place, symbol: symbol(of: doc), kind: .pane, run: open(nil)))
                    continue
                }
                for entry in tab.parked {
                    let pane = entry.pane
                    let label = controller.label(of: pane)
                    out.append(Item(title: label.name, subtitle: [label.detail, place, L10n.t("parked")].filter { !$0.isEmpty }.joined(separator: " · "),
                                    symbol: "tray.and.arrow.down", kind: .pane) { [weak controller, weak tab, weak pane] in
                        guard let controller, let tab, let pane else { return }
                        if isQuick { QuickTerminal.shared.show() }
                        if controller.reveal(pane, in: tab) { Probe.activateApp() }
                    })
                }
                for leaf in tab.container?.views ?? [] {
                    if let pane = leaf as? TerminalView {
                        let label = controller.label(of: pane)
                        let subtitle = [label.detail, place].filter { !$0.isEmpty }.joined(separator: " · ")
                        out.append(Item(title: label.name, subtitle: subtitle, symbol: controller.symbol(of: pane),
                                        kind: .pane, run: open(pane)))
                    } else if let doc = leaf as? DocumentView {
                        out.append(Item(title: doc.title, subtitle: place, symbol: symbol(of: doc), kind: .pane, run: open(doc)))
                    }
                }
              }
            }
        }
        return out
    }

    private static func symbol(of doc: DocumentView) -> String { doc.symbol }

    private func items() -> [Item] {
        let keybinds = ConfigStore.shared.keybinds
        // The window it was opened over: the palette itself is gone by the
        // time an item runs.
        weak var controller = self.controller
        var out: [Item] = []
        func command(_ title: String, _ action: Action, _ symbol: String, keywords: String = "") {
            var item = Item(title: L10n.t(title), symbol: symbol, shortcut: keybinds.keys(for: action) ?? "") {
                ActionDispatcher.perform(action, in: controller?.focusedTerminal, controller: controller)
            }
            // In another language, the English finds it too.
            item.keywords = [item.title != title ? title : "", keywords].filter { !$0.isEmpty }.joined(separator: " ")
            out.append(item)
        }
        command("New Window", .newWindow, "macwindow.badge.plus")
        command("New Tab", .newTab, "plus.square")
        command("Split Right", .newSplit(.right), "rectangle.split.2x1")
        command("Split Down", .newSplit(.down), "rectangle.split.1x2")
        command("Split Left", .newSplit(.left), "rectangle.leadinghalf.inset.filled")
        command("Split Up", .newSplit(.up), "rectangle.tophalf.inset.filled")
        command("Split Best Fit", .newSplitAuto, "rectangle.split.2x2")
        command("Close Pane", .closeSurface, "xmark")
        command("Close Tab", .closeTab, "xmark.square")
        command("Close Other Tabs", .closeOtherTabs, "xmark.square")
        command("Close Other Panes", .closeOtherPanes, "xmark")
        command("Close Window", .closeWindow, "xmark.rectangle")
        command("Close All Windows", .closeAllWindows, "xmark.rectangle.portrait")
        command("Restart Shell in Pane", .restartSurface, "arrow.counterclockwise")
        command("Park Pane", .parkSurface, "tray.and.arrow.down")
        command("Unpark Pane", .unparkSurface, "tray.and.arrow.up")
        command("Float Pane", .floatSurface, "pip.enter")
        command("New Floating Pane", .newFloatingPane, "macwindow.badge.plus")
        command("Toggle Floating Panes", .toggleFloatingPanes, "rectangle.on.rectangle")
        command("Move Pane to New Tab", .moveSurfaceToNewTab, "rectangle.portrait.and.arrow.right")
        command("Move Pane to New Window", .moveSurfaceToNewWindow, "macwindow.badge.plus")
        command("Move Tab to New Window", .moveTabToNewWindow, "uiwindow.split.2x1")
        // Each other tab the focused pane could join.
        for (i, tab) in (controller?.tabs ?? []).enumerated() where controller?.canMoveFocusedPane(toTab: i + 1) == true {
            command("Move Pane to Tab \(i + 1): \(controller?.label(of: tab).name ?? "")", .moveSurfaceToTab(i + 1),
                    "rectangle.portrait.and.arrow.right")
        }
        command("Git", .openGit, "arrow.triangle.branch")
        command("Browser", .openBrowser, "globe")
        command("Tasks", .openTasks, "gauge.with.dots.needle.33percent")
        command("New Canvas", .newCanvas, CanvasBlock.symbol)
        command("Profiler", .openProfiler, ProfilerBlock.symbol)
        command("Board", .openBoard, BoardBlock.symbol)
        command("Plugins", .openPlugins, PluginsBlock.symbol)
        command("Screen", .openScreen, ScreenShareBlock.symbol)
        // What the plugins that run offer.
        PluginHost.shared.start()
        for c in PluginHost.shared.commands {
            out.append(Item(title: "\(c.plugin.title): \(c.title)", symbol: PluginsBlock.symbol) { c.plugin.runCommand(c.title) })
        }
        command("New Workspace…", .newWorkspace, "square.stack.3d.up")
        command("Rename Workspace…", .renameWorkspace, "pencil")
        command("Close Workspace", .closeWorkspace, "xmark.square")
        command("Next Workspace", .nextWorkspace, "chevron.right.2")
        command("Previous Workspace", .previousWorkspace, "chevron.left.2")
        command("Go to Pane…", .gotoPane, "rectangle.3.group")
        command("Jump to Pane Needing You", .gotoAttention, "exclamationmark.bubble")
        // Focus history: where focus was before, in any window.
        command("Go Back a Pane", .focusBack(.pane), "arrow.uturn.backward.square", keywords: "focus history previous last navigate")
        command("Go Back a Tab", .focusBack(.tab), "arrow.uturn.backward.circle", keywords: "focus history previous last navigate")
        command("Go Forward a Pane", .focusForward(.pane), "arrow.uturn.forward.square", keywords: "focus history next navigate")
        command("Go Forward a Tab", .focusForward(.tab), "arrow.uturn.forward.circle", keywords: "focus history next navigate")
        command("Toggle Recent Pane", .focusRecent(.pane), "arrow.left.arrow.right.square", keywords: "focus history last switch")
        command("Toggle Recent Tab", .focusRecent(.tab), "arrow.left.arrow.right.circle", keywords: "focus history last switch")
        command("Resume Conversation…", .resumeConversation, "bubble.left.and.text.bubble.right")
        command("Compose Prompt…", .toggleComposer, "square.and.pencil")
        command("Prompt Queue…", .togglePromptQueue, "text.line.first.and.arrowtriangle.forward")
        if controller?.host == nil { command("Fork Conversation", .forkConversation(.split), "arrow.triangle.branch") }
        command("Toggle Dark Mode", .toggleAppearance, "circle.lefthalf.filled")
        if controller?.host == nil { command("New Tab in Worktree…", .newTabInWorktree, "arrow.triangle.branch") }
        // Keep the Mac awake (keep-awake), each choice but the one it is.
        let awake = ConfigStore.shared.config.keepAwake
        for (mode, title) in [(KeepAwake.Mode.always, "Always"), (.agents, "While Agents Work"), (.never, "Never")] where mode != awake {
            out.append(Item(title: L10n.t("Keep Mac Awake: \(title)"), symbol: mode == .never ? "moon.zzz" : "cup.and.saucer") {
                MainActor.assumeIsolated { _ = SettingsModel.shared.write("keep-awake", mode.rawValue) }
            })
        }
        command("Go to Directory…", .gotoDirectory, "folder")
        // The sidebar's activity filter, and back to every tab.
        // (Not the one it shows: show_tabs again would undo it.)
        if let shown = controller?.sidebarActivity {
            for (activity, title) in [(TabActivity.working, "Working Tabs"), (.waiting, "Tabs Waiting for You"),
                                      (.attention, "Finished or Failed Tabs"), (.all, "All Tabs")] where activity != shown {
                command(L10n.t("Sidebar") + ": " + L10n.t(title), .showTabs(activity), "line.3.horizontal.decrease.circle")
            }
            // Its groups (sidebar-group): the other ways than now.
            let grouping = ConfigStore.shared.config.sidebarGroup
            for (mode, title) in [(SidebarGrouping.project, "Group Tabs by Project"), (.host, "Group Tabs by Host"),
                                  (.none, "Don't Group Tabs")] where mode != grouping {
                out.append(Item(title: L10n.t("Sidebar") + ": " + L10n.t(title), symbol: "rectangle.3.group") {
                    MainActor.assumeIsolated { _ = SettingsModel.shared.write("sidebar-group", mode.rawValue) }
                })
            }
        }
        command("Zoom Split", .toggleSplitZoom, "arrow.up.left.and.arrow.down.right")
        command("Equalize Splits", .equalizeSplits, "square.split.2x2")
        command("Next Pane", .gotoSplit(.next), "arrow.right.square")
        command("Previous Pane", .gotoSplit(.previous), "arrow.left.square")
        command("Select Split Left", .gotoSplit(.direction(.left)), "arrow.left")
        command("Select Split Right", .gotoSplit(.direction(.right)), "arrow.right")
        command("Select Split Above", .gotoSplit(.direction(.up)), "arrow.up")
        command("Select Split Below", .gotoSplit(.direction(.down)), "arrow.down")
        command("Move Divider Left", .resizeSplit(.left, 10), "arrow.left.to.line")
        command("Move Divider Right", .resizeSplit(.right, 10), "arrow.right.to.line")
        command("Move Divider Up", .resizeSplit(.up, 10), "arrow.up.to.line")
        command("Move Divider Down", .resizeSplit(.down, 10), "arrow.down.to.line")
        command("Swap Pane Left", .swapSplit(.left), "arrow.left.arrow.right")
        command("Swap Pane Right", .swapSplit(.right), "arrow.left.arrow.right")
        command("Swap Pane Up", .swapSplit(.up), "arrow.up.arrow.down")
        command("Swap Pane Down", .swapSplit(.down), "arrow.up.arrow.down")
        command("Show All Tabs", .toggleTabOverview, "square.grid.2x2")
        command("Next Tab", .nextTab, "chevron.right")
        command("Previous Tab", .previousTab, "chevron.left")
        command("Move Tab Left", .moveTab(-1), "arrow.left.arrow.right", keywords: "reorder tab order")
        command("Move Tab Right", .moveTab(1), "arrow.left.arrow.right", keywords: "reorder tab order")
        command("Move Tab to Next Workspace", .moveTabToWorkspace(.next), "square.stack.3d.up", keywords: "send tab workspace")
        command("Move Tab to Previous Workspace", .moveTabToWorkspace(.previous), "square.stack.3d.up", keywords: "send tab workspace")
        command("Find…", .startSearch, "magnifyingglass")
        command("Find Selection", .searchSelection, "text.magnifyingglass")
        command("Copy", .copyToClipboard, "doc.on.doc")
        command("Copy Output of Last Command", .copyCommandOutput, "text.append")
        command("Copy Pane ID", .copyPaneID, "doc.on.doc", keywords: "session id paste script")
        command("Copy Session Link", .copySessionLink, "link", keywords: "url link share session")
        command("Copy Debug Info", .copyDebugInfo, "info.circle", keywords: "bug report diagnostics support version")
        command("Copy Mode", .toggleCopyMode, "character.cursor.ibeam")
        command("Hint Mode", .toggleHintMode, "character.textbox")
        command("Quick Look", .quickLook, "eye")
        command("Show Completions", .showCompletions, "text.line.first.and.arrowtriangle.forward")
        command("Clear Autocomplete History", .clearAutocompleteHistory, "clock.arrow.circlepath")
        command("Broadcast Input to All Panes", .toggleBroadcastInput, "dot.radiowaves.left.and.right")
        // What it does to the tab in front now: mute it, or unmute it.
        if let tab = controller?.selectedTab, tab.isTerminal {
            command(tab.muted ? "Unmute Tab" : "Mute Tab", .toggleTabMute, tab.muted ? "speaker.wave.2" : TabMute.symbol)
        }
        if let tab = controller?.selectedTab {
            command(tab.unread ? "Mark Tab as Read" : "Mark Tab as Unread", .toggleTabUnread, tab.unread ? "circle" : "circle.fill",
                    keywords: "unread read later come back remind")
        }
        command("Export Text As…", .writeScrollbackFile("save"), "square.and.arrow.up")
        command("Open Scrollback in Tab", .writeScrollbackFile("open"), "doc.text")
        command("Paste", .pasteFromClipboard, "doc.on.clipboard")
        command("Paste and Match Style", .pasteMatchingStyle, "doc.on.clipboard", keywords: "plain text")
        // Only where a terminal takes the paths (not a document, not read-only).
        if controller?.insertionPane != nil {
            command("Attach Files…", .insertFile, "doc.badge.plus", keywords: "insert file folder path")
            command("Attach from Photos…", .insertPhoto, "photo.badge.plus", keywords: "insert photo image picture video")
        }
        command("Select All", .selectAll, "selection.pin.in.out")
        command("Clear Screen and Scrollback", .clearScreen, "clear")
        command("Reset Input Modes", .resetInputModes, "arrow.counterclockwise")
        command("Undo Close", .undo, "arrow.uturn.backward")
        command("Scroll to Top", .scrollToTop, "arrow.up.to.line")
        command("Scroll to Bottom", .scrollToBottom, "arrow.down.to.line")
        command("Previous Prompt", .jumpToPrompt(-1), "chevron.up")
        command("Next Prompt", .jumpToPrompt(1), "chevron.down")
        command("Bigger Text", .increaseFontSize(1), "textformat.size.larger")
        command("Smaller Text", .decreaseFontSize(1), "textformat.size.smaller")
        command("Actual Size", .resetFontSize, "textformat.size")
        command("Change Terminal Title…", .promptSurfaceTitle, "character.cursor.ibeam")
        command("Change Tab Title…", .promptTabTitle, "character.cursor.ibeam")
        command("Terminal Read-only", .toggleReadonly, "lock")
        command("Show/Hide Sidebar", .toggleSidebar, "sidebar.left")
        if controller?.toolbarConcealed == true { command("Show Toolbar", .revealToolbar, "rectangle.topthird.inset.filled") }
        command("Show/Hide Inspector", .toggleInspector, "sidebar.right")
        command("Show Markdown Source", .toggleMarkdownSource, "doc.plaintext")
        command("Quick Terminal", .toggleQuickTerminal, "rectangle.topthird.inset.filled")
        command("Connect to Host…", .connectToHost, "network")
        // The ports this window's host carries, either way (CommandPalette+Forward).
        if let host = controller?.host {
            out.append(Item(title: L10n.t("Forward Port…"), subtitle: host.destination, symbol: "arrow.left.arrow.right",
                            page: Self.forwardPage(on: host, controller: controller),
                            keywords: "port forward tunnel localhost ssh") {})
            out.append(Item(title: L10n.t("Share a Port with %@…").replacingOccurrences(of: "%@", with: host.destination),
                            symbol: "arrow.up.arrow.down", page: Self.sharePage(on: host, controller: controller),
                            keywords: "port share reverse tunnel ssh") {})
        }
        command("Picture in Picture", .togglePictureInPicture, "pip")
        command("Toggle Full Screen", .toggleFullscreen, "arrow.up.left.and.arrow.down.right.rectangle")
        command("Float on Top", .toggleWindowFloatOnTop, "pin")
        command("Return to Default Size", .resetWindowSize, "arrow.down.right.and.arrow.up.left")
        command("Secure Keyboard Entry", .toggleSecureInput, "lock.display")
        command("Settings…", .openSettings, "gear")
        command("Open Config File", .openConfig, "doc.text")
        command("Reload Configuration", .reloadConfig, "arrow.clockwise")
        command("Theme Editor…", .openThemeEditor, "paintbrush")
        command("Show/Hide All Terminals", .toggleVisibility, "eye")

        if let controller {
            out.append(Item(title: L10n.t("Agent Inbox"), symbol: AgentInboxBlock.symbol, keywords: "reply approve waiting") {
                controller.openDocument(Blocks.url("inbox"))
            })
            if controller.host == nil {
                out.append(Item(title: L10n.t("Run Agent Team…"), symbol: "rectangle.3.group", keywords: "run team plan review") {
                    controller.runTeamPanel()
                })
                for package in BlockPackage.installed {
                    out.append(Item(title: package.title, subtitle: package.id, symbol: InstalledBlock.symbol, keywords: "block") {
                        controller.openDocument(Blocks.url(package.id))
                    })
                }
                out.append(Item(title: L10n.t("Save Project Workspace…"), symbol: "square.and.arrow.up", keywords: "export template") {
                    controller.projectPanel(save: true)
                })
                out.append(Item(title: L10n.t("Open Project Workspace…"), symbol: "folder", keywords: "import template") {
                    controller.projectPanel(save: false)
                })
            }
        }

        // Workspaces of this window: pick one to show it.
        if let controller, controller.workspaceNames.count > 1 {
            let counts = controller.workspaceTabs.map(\.count)
            for (i, name) in controller.workspaceNames.enumerated() {
                let current = i == controller.activeWorkspace
                out.append(Item(title: name, subtitle: "\(counts[i]) tab\(counts[i] == 1 ? "" : "s")" + (current ? " · current" : ""),
                                symbol: current ? "checkmark" : "square.stack.3d.up", kind: .workspace) {
                    controller.switchWorkspace(to: i)
                })
            }
        }
        // (Panes come first, from `panes()`: tabs are reached through them.
        // Sessions no window shows come once liberttyd answers: `askForSessions`.)
        // Themes: built-in, ~/.config/libertty/themes, and Ghostty's.
        var names = Theme.all.map(\.name)
        let known = Set(names.map { $0.lowercased() })
        names += ThemeLibrary.shared.entries.map(\.name).filter { !known.contains($0.lowercased()) }
        for name in names {
            let value = name.contains(",") ? "\"\(name)\"" : name
            out.append(Item(title: L10n.t("Theme") + L10n.t(": ") + name, symbol: "paintpalette", kind: .theme, preview: [("theme", value)],
                            keywords: "Theme") {
                ConfigStore.shared.set("theme", value)
            })
        }
        // Settings changed in place, each tried out as it's picked (Rex's
        // Change Terminal Font…, Change Cursor Style…).
        for picker in SettingPicker.all {
            // The theme's and the font's names are their labels: not every
            // theme and font listed (and each set on a Config) to find it.
            let now = picker.labelIsValue ? picker.currentLabel
                : picker.options().first { Self.isCurrent($0, of: picker) }.map { L10n.t($0.label) } ?? picker.current
            out.append(Item(title: String(format: L10n.t("Change %@…"), L10n.t(picker.title)), subtitle: now, symbol: picker.symbol,
                            kind: .setting, picker: picker, keywords: "Change \(picker.title)") {})
        }
        // Every other key, typed in place: the whole config from here, not
        // only the file. (Not the repeatable ones, nor what +set refuses.)
        let picked = Set(SettingPicker.all.map(\.key))
        let config = ConfigStore.shared.savedConfig
        // A setting that's simply on or off, flipped where it stands: the
        // rows above open an editor for a value, which a yes-or-no setting
        // doesn't need. Only the turn it can take now, found by the name
        // Settings gives it and the words Search knows it by. Listed with
        // the settings, so a search finds one and an empty palette has none.
        for item in SettingsRegistry.items {
            // (A switch is on unless its value is the off one, or none, as Settings reads it.)
            guard let key = item.key, let (title, onValue, offValue) = item.toggle else { continue }
            let now = config.values(of: key).first ?? ""
            let on = now != offValue && !now.isEmpty
            let action = Action.toggleSetting(key)
            var row = Item(title: L10n.t(on ? "Turn Off" : "Turn On") + " " + title, subtitle: key,
                           symbol: on ? "checkmark.square" : "square", kind: .setting,
                           preview: [(key, on ? offValue : onValue)],
                           keywords: [item.keywords, key, item.section].joined(separator: " ")) {
                SettingActions.perform(action)
            }
            row.wordsOnly = true
            out.append(row)
        }
        for (key, _) in Config.documentation where !picked.contains(key) && !Config.repeatable.contains(key)
            && !["config-file", "browser-automation"].contains(key) {
            let value = config.values(of: key).first ?? ""
            out.append(Item(title: key, subtitle: value.isEmpty ? "unset" : value, symbol: "slider.horizontal.3",
                            kind: .setting, editKey: key) {})
        }
        return out
    }

    // MARK: A value typed in

    /// The key whose value is being typed, if one is.
    private var editing: String?

    private func enterEditor(_ key: String) {
        beforePicker = (all, scope, field.stringValue)
        editing = key
        all = []
        field.stringValue = ConfigStore.shared.savedConfig.values(of: key).first ?? ""
        field.placeholderString = "\(key) = …  (empty: the default)"
        field.currentEditor()?.selectAll(nil)
        for (_, chip) in chips { chip.isHidden = true }
        updateFooter()
        filter(field.stringValue)
    }

    /// What the typed value would do: the line it writes, or why not; and
    /// what the key is for.
    private func editRows(_ typed: String) -> [Item] {
        guard let key = editing else { return [] }
        let value = typed.trimmingCharacters(in: .whitespaces)
        var probe = ConfigStore.shared.savedConfig
        let problem = probe.set(key, value)
        let doc = Config.documentation.first { $0.key == key }?.doc ?? ""
        let head = problem.map { Item(title: $0, subtitle: "not \(key)'s kind of value", symbol: "exclamationmark.triangle") {} }
            ?? Item(title: value.isEmpty ? "\(key): back to the default" : "\(key) = \(value)",
                    subtitle: "↵ writes it to the config", symbol: "checkmark") {}
        // The help, a line at a time (the rows don't wrap).
        var lines: [String] = [], line = ""
        for word in doc.split(separator: " ") {
            if line.count + word.count > 90 { lines.append(line); line = "" }
            line += (line.isEmpty ? "" : " ") + word
        }
        if !line.isEmpty { lines.append(line) }
        return [head] + lines.map { Item(title: $0, symbol: "", kind: .option) {} }
    }

    /// Return while typing: written when it's a value the key takes.
    private func commitEdit() {
        guard let key = editing else { return }
        let value = field.stringValue.trimmingCharacters(in: .whitespaces)
        var probe = ConfigStore.shared.savedConfig
        guard probe.set(key, value) == nil else { return NSSound.beep() }
        ConfigStore.shared.set(key, value.isEmpty ? nil : value)
        close()
    }

    /// Whether the files' config has this option now (a default written or
    /// left out alike).
    private static func isCurrent(_ option: SettingPicker.Option, of picker: SettingPicker) -> Bool {
        if picker.key == "theme" { return isThemeInUse(option.value) }
        var c = Config()
        _ = c.set(picker.key, option.value.replacingOccurrences(of: "\"", with: ""))
        return c.values(of: picker.key) == ConfigStore.shared.savedConfig.values(of: picker.key)
    }

    /// Whether the theme `value` names (quoted or not) is the one the
    /// windows show: `theme = light:A,dark:B`'s half for the appearance in
    /// use, its name in any case (`theme = dracula` is Dracula's).
    static func isThemeInUse(_ value: String, spec: ThemeSpec = ConfigStore.shared.savedConfig.theme,
                             dark: Bool = SystemAppearance.isDark) -> Bool {
        value.replacingOccurrences(of: "\"", with: "").caseInsensitiveCompare(spec.name(dark: dark)) == .orderedSame
    }

    // MARK: A page of its own

    /// The page whose rows follow what's typed, while one is open.
    private var page: Page?

    private func enterPage(_ page: Page) {
        beforePicker = (all, scope, field.stringValue)
        self.page = page
        all = []
        field.stringValue = ""
        field.placeholderString = page.placeholder
        for (_, chip) in chips { chip.isHidden = true }
        updateFooter()
        filter("")
    }

    // MARK: Pickers

    /// The setting whose choices are listed now, and what was listed before.
    private var picker: SettingPicker?
    private var beforePicker: (all: [Item], scope: Scope, query: String)?

    private func enterPicker(_ picker: SettingPicker) {
        beforePicker = (all, scope, field.stringValue)
        self.picker = picker
        all = picker.options().map { option in
            let current = Self.isCurrent(option, of: picker)
            // (A theme's or a font's name has no translation: it stays itself.)
            return Item(title: L10n.t(option.label), subtitle: L10n.t(option.detail), symbol: current ? "checkmark" : "",
                        kind: .option, preview: [(picker.key, option.value)], font: option.font) {
                ConfigStore.shared.set(picker.key, option.value.isEmpty ? nil : option.value)
            }
        }
        field.stringValue = ""
        field.placeholderString = String(format: L10n.t("%@: ↑ ↓ to try one, ↵ to keep it"), L10n.t(picker.title))
        for (_, chip) in chips { chip.isHidden = true }
        // The window as it'll look, not dimmed behind the palette.
        dim?.isHidden = true
        updateFooter()
        // (It starts on the choice in use.)
        filter("")
    }

    /// Esc while picking: back to how it was, and to the list.
    private func leavePicker() {
        guard let before = beforePicker else { return }
        ConfigStore.shared.endPreview()
        picker = nil
        editing = nil
        page = nil
        beforePicker = nil
        all = before.all
        field.stringValue = before.query
        field.placeholderString = Self.placeholder(panesOnly: panesOnly)
        for (_, chip) in chips { chip.isHidden = false }
        dim?.isHidden = false
        scope = before.scope
        for (s, button) in chips { button.isOn = s == scope }
        updateFooter()
        filter(before.query)
    }

    /// The selected item's settings, tried out; none for the others. Only
    /// while picking one, or browsing themes: a search for a command that
    /// happens to match a theme's name doesn't repaint every window.
    private func previewSelected() {
        let row = table.selectedRow
        if picker != nil || scope == .themes, !noMatches, rows.indices.contains(row), case .item(let item) = rows[row],
           !item.preview.isEmpty {
            ConfigStore.shared.preview(item.preview)
        } else {
            ConfigStore.shared.endPreview()
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // (A script's items try nothing out: what another window's palette tries stays.)
        if prompt == nil, !startingSelection { previewSelected() }
        // The footer is framed to what it shows.
        if updateRunHint() { layout() }
    }

    /// On a page, "↵ run" only while Return runs something: not on a row
    /// that only explains, nor with none picked.
    /// True when that changed what the footer shows.
    @discardableResult
    private func updateRunHint() -> Bool {
        guard let (hints, _) = footer, page != nil, prompt == nil else { return false }
        let row = table.selectedRow
        var runs = false
        if !noMatches, rows.indices.contains(row), case .item(let item) = rows[row] { runs = !item.inert }
        guard hints.views[3].isHidden == runs else { return false }
        hints.views[3].isHidden = !runs
        hints.views[4].isHidden = !runs
        return true
    }

    // MARK: Folders (Go to Directory, after Rex)

    /// The folders a new tab could start in: where this Mac's panes are, then
    /// where its shells have been lately. A host's window has none (they're
    /// that machine's, not this Mac's).
    private static func folders(around current: TerminalWindowController) -> [Item] {
        guard current.host == nil else { return [] }
        let windows = (NSApp.delegate as? AppDelegate)?.windowControllers ?? [current]
        var seen = Set<String>(), out: [Item] = []
        let here = windows.filter { $0.host == nil }.flatMap(\.workingDirectories)
        for path in here + RecentFolders.shared.paths where seen.insert(path).inserted {
            out.append(folderItem(path, subtitle: L10n.t(here.contains(path) ? "a pane is here" : "recent"), in: current))
        }
        return out
    }

    /// A folder's entries, the last one asked for kept (typing a path asks
    /// again at every key).
    private static func listing(of folder: String) -> [(name: String, isDirectory: Bool)] {
        if let last = lastListing, last.folder == folder { return last.entries }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: folder, isDirectory: true), includingPropertiesForKeys: Array(keys))) ?? []
        let entries = urls.map { url -> (name: String, isDirectory: Bool) in
            let values = try? url.resourceValues(forKeys: keys)
            // A link to a folder is one too.
            var isDirectory = values?.isDirectory == true
            if values?.isSymbolicLink == true {
                var followed: ObjCBool = false
                isDirectory = FileManager.default.fileExists(atPath: url.path, isDirectory: &followed) && followed.boolValue
            }
            return (url.lastPathComponent, isDirectory)
        }
        lastListing = (folder, entries)
        return entries
    }
    private static var lastListing: (folder: String, entries: [(name: String, isDirectory: Bool)])?

    private static func folderItem(_ path: String, subtitle: String, in controller: TerminalWindowController) -> Item {
        Item(title: (path as NSString).abbreviatingWithTildeInPath, subtitle: subtitle, symbol: "folder", kind: .folder,
             alternate: { [weak controller] in controller?.changeDirectory(to: path) }, prose: true) {
            [weak controller] in
            controller?.newTab(workingDirectory: path)
        }
    }

    /// A path being typed (`/`, `~`): the folders it could go on to.
    private func typedFolders(_ query: String) -> [Item] {
        guard let controller, controller.host == nil, query.hasPrefix("/") || query.hasPrefix("~") else { return [] }
        let expanded = (query as NSString).expandingTildeInPath
        let (parent, prefix) = expanded.hasSuffix("/")
            ? (expanded, "") : ((expanded as NSString).deletingLastPathComponent, (expanded as NSString).lastPathComponent)
        var out: [Item] = []
        // The folder typed, first ("~/src/" too, before what's in it).
        var isDirectory: ObjCBool = false
        let itself = expanded.count > 1 && expanded.hasSuffix("/") ? String(expanded.dropLast()) : expanded
        if FileManager.default.fileExists(atPath: itself, isDirectory: &isDirectory), isDirectory.boolValue {
            out.append(Self.folderItem(itself, subtitle: L10n.t("new tab here"), in: controller))
        }
        // Then the folders in its parent that it could go on to. The listing
        // is the parent's once while typing in it: a folder may hold many.
        let entries = Self.listing(of: parent)
        let lower = prefix.lowercased()
        let names = entries.filter { $0.name.lowercased().hasPrefix(lower) && $0.name.lowercased() != lower
            && (prefix.hasPrefix(".") || !$0.name.hasPrefix(".")) && $0.isDirectory }.map(\.name)
        for name in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }).prefix(30) {
            out.append(Self.folderItem((parent as NSString).appendingPathComponent(name), subtitle: L10n.t("new tab here"), in: controller))
        }
        return out
    }

    // MARK: Matching

    /// Fuzzy match: every typed character in order. Consecutive runs and
    /// word starts score higher; nil if it doesn't match. Where the query
    /// is there as typed (at a word's start, best), the match starts there:
    /// "beta" is …/sub-beta's, not letters picked from the path before it.
    /// Whether every word of `query` begins a word of `text` ("cop sel"
    /// for "Copy on select", "clip" for "clipboard-write"). Chinese puts no
    /// spaces between its words, so a word of it is found anywhere ("侧栏"
    /// in "新窗口显示侧栏").
    static func wordsBegin(_ query: String, _ text: String) -> Bool {
        func words(_ s: String) -> [Substring] { s.lowercased().split { !$0.isLetter && !$0.isNumber } }
        let theirs = words(text), whole = text.lowercased()
        return words(query).allSatisfy { mine in
            mine.contains { $0.unicodeScalars.first?.properties.isIdeographic == true }
                ? whole.contains(mine) : theirs.contains { $0.hasPrefix(mine) }
        }
    }

    static func score(_ query: String, _ text: String) -> Int? {
        guard !query.isEmpty else { return 0 }
        let q = Array(query.lowercased()), t = Array(text.lowercased())
        var start = 0
        if t.count >= q.count {
            let found = (0...(t.count - q.count)).filter { t[$0..<($0 + q.count)].elementsEqual(q) }
            start = found.first { $0 == 0 || !t[$0 - 1].isLetter && !t[$0 - 1].isNumber } ?? found.first ?? 0
        }
        var qi = 0, score = 0, run = 0
        for (i, c) in t.enumerated() where i >= start && qi < q.count {
            guard c == q[qi] else { run = 0; continue }
            let wordStart = i == 0 || !t[i - 1].isLetter && !t[i - 1].isNumber
            score += 1 + run * 3 + (wordStart ? 8 : 0) + (i == qi ? 4 : 0)
            run += 1
            qi += 1
        }
        guard qi == q.count else { return nil }
        return score - t.count / 8
    }

    private func filter(_ query: String) {
        if let page {
            shown = page.rows(query)
            rows = shown.map { .item($0) }
            noMatches = shown.isEmpty
            noMatchesText = L10n.t("Nothing here")
            table.reloadData()
            // Return on arriving (or after typing) never closes something:
            // the first row that doesn't, else none until one is picked.
            if let first = shown.firstIndex(where: { !$0.manualOnly }) {
                table.selectRowIndexes([first], byExtendingSelection: false)
            } else {
                table.deselectAll(nil)
            }
            updateRunHint()
            return layout()
        }
        if editing != nil {
            shown = editRows(query)
            rows = shown.map { .item($0) }
            noMatches = false
            table.reloadData()
            table.selectRowIndexes([0], byExtendingSelection: false)
            return layout()
        }
        let q = query.trimmingCharacters(in: .whitespaces)
        if prompt?.kind == .input {
            // A line typed: nothing to list.
            shown = []
            rows = []
            noMatches = false
            table.reloadData()
            return layout()
        }
        let inScope = picker != nil || prompt != nil ? all : all.filter { scope.admits($0.kind) }
        if q.isEmpty {
            // Themes, folders and settings only when asked for (their chip,
            // or a search): there are many. A picker lists its options.
            shown = inScope.filter { (scope == .themes || $0.kind != .theme) && (scope == .folders || $0.kind != .folder)
                && (scope == .settings || $0.kind != .setting) }
            // The last few conversations, but all of them under their chip (a search finds any).
            if scope != .conversations {
                var recent = 0
                shown = shown.filter { item in
                    guard item.kind == .conversation else { return true }
                    recent += 1
                    return recent <= Self.recentConversations
                }
            }
        } else {
            // A path being typed lists where it leads first (not in Go to Pane).
            let typed = scope.admits(.folder) && !panesOnly && prompt == nil ? typedFolders(q) : []
            let typedTitles = Set(typed.map(\.title))
            let candidates = inScope.filter { $0.kind != .folder || !typedTitles.contains($0.title) }
            let scored: [(Item, Int)] = candidates.compactMap { item -> (Item, Int)? in
                // A setting's subtitle is its value: what it's called is what's searched.
                let named: String = item.kind == .setting ? item.title : item.title + " " + item.subtitle
                let text: String = item.keywords.isEmpty ? named : named + " " + item.keywords
                if item.wordsOnly, !Self.wordsBegin(q, text) { return nil }
                guard let score = Self.score(q, text) else { return nil }
                return (item, score)
            }
            shown = typed + scored.sorted { $0.1 > $1.1 }.prefix(60).map(\.0)
        }
        // Sections (Panes, Sessions, Commands…) when browsing; a search
        // lists by how well things match, with no headings between.
        rows = []
        // `+pick --allow-other`: what's typed can be the answer too.
        if prompt?.allowOther == true, !q.isEmpty {
            shown.append(Item(title: String(format: L10n.t("Answer “%@”"), q), symbol: "character.cursor.ibeam", kind: .option) {})
        }
        let sectioned = q.isEmpty && !panesOnly && scope == .all && picker == nil && prompt == nil
        var last: Kind?
        for item in shown {
            if sectioned, item.kind != last { rows.append(.group(Self.heading(item.kind))) }
            last = item.kind
            rows.append(.item(item))
        }
        noMatches = shown.isEmpty
        noMatchesText = L10n.t(q.isEmpty ? "Nothing here" : "No matches")
        table.reloadData()
        // The quiet "No matches" row is never the one Return would run.
        // Browsing themes, or a setting's choices, starts at the one in use,
        // and tries nothing out: nothing changes until you move (what's
        // typed is tried as it narrows them).
        let inUse = q.isEmpty
            ? rows.firstIndex { row in
                guard case .item(let item) = row else { return false }
                if picker != nil { return item.symbol == "checkmark" }
                return scope == .themes && item.kind == .theme && Self.isThemeInUse(item.preview.first?.value ?? "")
            }
            : nil
        startingSelection = q.isEmpty
        if let first = inUse ?? rows.firstIndex(where: { if case .item = $0 { true } else { false } }) {
            table.selectRowIndexes([first], byExtendingSelection: false)
            table.scrollRowToVisible(inUse ?? 0)
        } else {
            table.deselectAll(nil)
        }
        startingSelection = false
        if q.isEmpty, prompt == nil { ConfigStore.shared.endPreview() }
        layout()
    }

    /// The selection the list starts on is being made: it tries nothing out.
    private var startingSelection = false

    private static func heading(_ kind: Kind) -> String { L10n.t(englishHeading(kind)) }

    private static func englishHeading(_ kind: Kind) -> String {
        switch kind {
        case .pane: "Panes"
        case .conversation: "Recent Conversations"
        case .folder: "Folders"
        case .workspace: "Workspaces"
        case .session: "Sessions"
        case .command: "Commands"
        case .theme: "Themes"
        case .setting: "Settings"
        case .option: "Options"
        }
    }

    /// Nothing to list: one quiet row says so, rather than the palette
    /// shrinking to the field.
    private var noMatches = false
    private var noMatchesText = "No matches"

    private func setScope(_ new: Scope) {
        guard new != scope else { return }
        scope = new
        for (s, button) in chips { button.isOn = s == new }
        updateFooter()
        filter(field.stringValue)
    }

    private func cycleScope(_ delta: Int) {
        guard !panesOnly, picker == nil, editing == nil, page == nil else { return }
        let all = scopes
        let i = all.firstIndex(of: scope) ?? 0
        setScope(all[(i + delta + all.count) % all.count])
    }

    // MARK: Panel

    private func build() {
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.cornerRadius = Radius.panel - 2
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 0.5
        effect.layer?.borderColor = NSColor.separatorColor.cgColor
        panel.contentView = effect
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self

        searchIcon.image = LineIcons.image("magnifyingglass", pointSize: 15)
        searchIcon.contentTintColor = .secondaryLabelColor
        searchIcon.hideFromAccessibility()
        effect.addSubview(searchIcon)
        panel.setAccessibilityTitle(prompt.map(Self.promptTitle(of:)) ?? L10n.t(panesOnly ? "Go to Pane" : "Command Palette"))

        field.placeholderString = Self.placeholder(panesOnly: panesOnly)
        field.font = Typeface.ui(16)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        effect.addSubview(field)
        let esc = KeyCap("esc", mono: true)
        effect.addSubview(esc)
        topCap = esc

        for line in [topLine, footerLine] {
            line.wantsLayer = true
            line.layer?.backgroundColor = NSColor.separatorColor.cgColor
            effect.addSubview(line)
        }

        if !panesOnly, prompt == nil {
            for s in scopes {
                let chip = ScopeChip(s.title)
                chip.isOn = s == scope
                chip.onClick = { [weak self] in self?.setScope(s) }
                effect.addSubview(chip)
                chips.append((s, chip))
            }
        }

        let column = NSTableColumn(identifier: .init("item"))
        table.addTableColumn(column)
        table.headerView = nil
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.floatsGroupRows = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        effect.addSubview(scroll)

        var hintViews: [NSView] = [
            KeyCap("↑"), KeyCap("↓"), Self.hint("navigate"), KeyCap("↵"), Self.hint("run"),
            KeyCap("⌥↵"), Self.hint("cd here"),
        ]
        // `+pick --multiple`: Tab marks one.
        let marks = prompt?.multiple == true
        if marks { hintViews += [KeyCap("tab", mono: true), Self.hint("mark")] }
        let hints = NSStackView(views: hintViews)
        hints.spacing = 6
        hints.setCustomSpacing(12, after: hints.views[2])
        hints.setCustomSpacing(12, after: hints.views[4])
        // ("tab mark" shows only for a prompt, which hides "cd here": the
        // gap after "run" is the one before it.)
        let close = NSStackView(views: [KeyCap("esc", mono: true), Self.hint("close")])
        close.spacing = 6
        for bar in [hints, close] {
            bar.alignment = .centerY
            effect.addSubview(bar)
        }
        footer = (hints, close)
        if prompt != nil {
            // What's asked, where the chips would be, and who asks.
            promptTitle.font = Typeface.ui(13, .semibold)
            promptTitle.textColor = .labelColor
            promptTitle.lineBreakMode = .byTruncatingTail
            promptAsker.font = Typeface.secondary
            promptAsker.textColor = Ink.secondary
            promptAsker.lineBreakMode = .byTruncatingMiddle
            promptAsker.alignment = .right
            effect.addSubview(promptTitle)
            effect.addSubview(promptAsker)
        }
        updateFooter()
    }

    /// How many conversations show before a search or their chip asks for more.
    static let recentConversations = 5

    /// Agents' conversations that ran in panes (Kero's): the last to run
    /// first; picking one goes to the pane running it, or resumes it in a
    /// new tab. (This Mac's: a host's window lists none.)
    private static func conversations(around controller: TerminalWindowController?) -> [Item] {
        guard let controller, controller.host == nil else { return [] }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return Conversations.load().filter { Conversations.resumeCommand($0) != nil }.map { c in
            let running = controller.pane(running: c) != nil
            let folder = (c.directory as NSString).abbreviatingWithTildeInPath
            let when = running ? "running" : formatter.localizedString(for: Date(timeIntervalSince1970: c.active), relativeTo: Date())
            return Item(title: c.label, subtitle: [c.agentName, folder, when].joined(separator: " · "),
                        symbol: c.agent == "codex" ? "wand.and.stars" : "sparkles", kind: .conversation) { [weak controller] in
                controller?.resume(c)
            }
        }
    }

    private static func placeholder(panesOnly: Bool) -> String {
        L10n.t(panesOnly ? "Go to a pane: type its program, folder or tab" : "Run a command or go to a pane…")
    }

    /// The footer's words: a picker's options are tried and kept, Esc goes back.
    private func updateFooter() {
        guard let (hints, close) = footer else { return }
        if let prompt {
            // A line typed has no list to walk; a list's Return chooses (with marks: is done).
            for view in hints.views[0...2] { view.isHidden = prompt.kind == .input }
            (hints.views[4] as? NSTextField)?.stringValue = L10n.t(prompt.kind == .input ? "answer" : prompt.multiple ? "finish" : "choose")
            hints.views[5].isHidden = true
            hints.views[6].isHidden = true
            (close.views[1] as? NSTextField)?.stringValue = L10n.t("cancel")
            return layout()
        }
        let picking = picker != nil || editing != nil
        // A page of its own still navigates and runs; only Esc means "back".
        let onPage = page != nil
        (hints.views[2] as? NSTextField)?.stringValue = L10n.t(picking ? "try" : "navigate")
        for view in hints.views[0...2] { view.isHidden = editing != nil }
        (hints.views[4] as? NSTextField)?.stringValue = L10n.t(editing != nil ? "set" : picking ? "keep" : scope == .folders ? "new tab" : "run")
        hints.views[3].isHidden = false
        hints.views[4].isHidden = false
        (close.views[1] as? NSTextField)?.stringValue = L10n.t(picking || onPage ? "back" : "close")
        // Folders: ⌥↵ goes there in the focused pane instead.
        let folders = scope == .folders && !picking && !onPage
        hints.views[5].isHidden = !folders
        hints.views[6].isHidden = !folders
        updateRunHint()
        layout()
    }

    /// A footer word ("navigate", "run"), in the interface's language.
    private static func hint(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: L10n.t(text))
        label.font = Typeface.secondary
        label.textColor = .secondaryLabelColor
        return label
    }

    private var listHeight: CGFloat {
        let content = noMatches ? Self.itemHeight : rows.indices.reduce(0) { $0 + height(of: $1) }
        return min(Self.maxListHeight, content)
    }

    private func layout() {
        guard let parent else { return }
        let width = min(Self.width, parent.frame.width - 40)
        let list = listHeight
        let chipsH = prompt != nil ? Self.chipsHeight : chips.isEmpty || picker != nil || editing != nil || page != nil ? 0 : Self.chipsHeight
        let height = Self.topHeight + chipsH + (list > 0 ? list + 12 : 0) + Self.footerHeight
        let content = parent.contentLayoutRect
        let top = parent.frame.minY + content.maxY - 12
        let frame = NSRect(x: parent.frame.midX - width / 2, y: top - height, width: width, height: height)
        panel.setFrame(frame, display: true)

        // A script's question comes first, its answer under it; else the
        // field is on top and the chips under it.
        let topY = height - Self.topHeight - (prompt != nil ? chipsH : 0)
        searchIcon.frame = NSRect(x: 18, y: topY + (Self.topHeight - 20) / 2, width: 20, height: 20)
        if let cap = topCap {
            let size = cap.intrinsicContentSize
            cap.frame = NSRect(x: width - 16 - size.width, y: topY + (Self.topHeight - size.height) / 2,
                               width: size.width, height: size.height)
        }
        field.frame = NSRect(x: 48, y: topY + (Self.topHeight - 24) / 2, width: width - 48 - 70, height: 24)
        topLine.frame = NSRect(x: 0, y: topY, width: width, height: 1)

        // Every chip in the row: when their words don't fit with the usual
        // room around them (nine in English), the room shrinks, not the row.
        let shown = chips.map(\.1).filter { !$0.isHidden }
        let words = shown.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width - ScopeChip.padding }
        let room = width - 20 - CGFloat(max(0, shown.count - 1)) * 2
        let padding = shown.isEmpty ? ScopeChip.padding
            : min(ScopeChip.padding, max(6, floor((room - words) / CGFloat(shown.count))))
        var x: CGFloat = 10
        for (_, chip) in chips {
            let size = chip.intrinsicContentSize
            let w = size.width - ScopeChip.padding + padding
            chip.frame = NSRect(x: x, y: topY - chipsH + (chipsH - size.height) / 2 - 1, width: w, height: size.height)
            x += w + 2
        }

        if prompt != nil {
            let band = height - chipsH
            let asker = promptAsker.intrinsicContentSize, title = promptTitle.intrinsicContentSize
            let askerWidth = min(ceil(asker.width), width * 0.4)
            promptAsker.frame = NSRect(x: width - 18 - askerWidth, y: band + (chipsH - asker.height) / 2, width: askerWidth, height: asker.height)
            promptTitle.frame = NSRect(x: 18, y: band + (chipsH - title.height) / 2,
                                       width: max(0, width - 36 - askerWidth - (askerWidth > 0 ? 12 : 0)), height: title.height)
        }
        footerLine.frame = NSRect(x: 0, y: Self.footerHeight, width: width, height: 1)
        if let (hints, close) = footer {
            let h = hints.fittingSize, c = close.fittingSize
            hints.frame = NSRect(x: 16, y: (Self.footerHeight - h.height) / 2, width: h.width, height: h.height)
            close.frame = NSRect(x: width - 16 - c.width, y: (Self.footerHeight - c.height) / 2, width: c.width, height: c.height)
        }
        scroll.frame = NSRect(x: 0, y: Self.footerHeight + 6, width: width, height: max(0, list))
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    private func show() {
        guard let parent else { return }
        // Libertty comes forward first: the palette must never take the keyboard
        // from another app (as it would, asked for from a script while you type elsewhere).
        // A script's question doesn't bring it forward: what's typed elsewhere
        // could answer it. It waits over its window, the Dock icon asking once
        // (not for a muted tab's script).
        if prompt == nil || NSApp.isActive {
            Probe.activateApp()
        } else if !askedQuietly {
            Notifier.shared.bounceDock()
        }
        parent.makeKeyAndOrderFront(nil)
        // Its blur and text follow the window's light or dark, not the system's.
        panel.appearance = parent.appearance
        // (Its lines too: a layer's color is resolved once, in the appearance then.)
        (parent.appearance ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance {
            panel.contentView?.layer?.borderColor = NSColor.separatorColor.cgColor
            for line in [topLine, footerLine] { line.layer?.backgroundColor = NSColor.separatorColor.cgColor }
        }
        // Mostly opaque over the blur (Tern's 0.98): readable on any desktop.
        let dark = parent.appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let tint = dark ? NSColor(srgbRed: 40 / 255, green: 43 / 255, blue: 52 / 255, alpha: 0.92)
            : NSColor(white: 1, alpha: 0.92)
        // (A plain view: the blur view draws over its own layer's color.)
        if let effect = panel.contentView, veilTint == nil {
            let layer = NSView(frame: effect.bounds)
            layer.autoresizingMask = [.width, .height]
            layer.wantsLayer = true
            effect.addSubview(layer, positioned: .below, relativeTo: nil)
            veilTint = layer
        }
        veilTint?.layer?.backgroundColor = tint.cgColor
        // The window recedes behind it.
        if let frame = parent.contentView?.superview {
            let veil = PaletteVeil(frame: frame.bounds)
            veil.autoresizingMask = [.width, .height]
            frame.addSubview(veil, positioned: .above, relativeTo: nil)
            dim = veil
        }
        parent.addChildWindow(panel, ordered: .above)
        layout()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    /// `refocus`: the window it was opened over takes the keyboard back (Esc,
    /// Return, toggling it); not when the keyboard went elsewhere on its own,
    /// to another window or app, which keeps it.
    private func close(refocus: Bool = true) {
        if prompt != nil { return closePrompt(refocus: refocus) }
        guard Self.current === self else { return }
        Self.current = nil
        ConfigStore.shared.endPreview()
        dim?.removeFromSuperview()
        dim = nil
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if refocus, let controller { controller.window?.makeKeyAndOrderFront(nil) }
        // The keyboard went elsewhere: over the Quick Terminal, it goes away now.
        if !refocus { controller?.autohideIfAway() }
    }

    private func runSelected(alternate: Bool = false) { run(row: table.selectedRow, alternate: alternate) }

    private func run(row: Int, alternate: Bool = false) {
        guard !noMatches, rows.indices.contains(row), case .item(let item) = rows[row] else { return }
        if item.inert { return NSSound.beep() }
        if prompt != nil { return alternate ? NSSound.beep() : pick(item) }
        if editing != nil { return commitEdit() }
        if alternate {
            guard let other = item.alternate else { return NSSound.beep() }
            close()
            DispatchQueue.main.async { other() }
            return
        }
        if let picker = item.picker { return enterPicker(picker) }
        if let key = item.editKey { return enterEditor(key) }
        if let page = item.page { return enterPage(page) }
        if !item.preview.isEmpty {
            // Written while it's still shown: no flash of the old setting between.
            item.run()
            return close()
        }
        close()
        // After the palette is gone, so the action sees the real focus.
        DispatchQueue.main.async { item.run() }
    }

    /// The row clicked, not the one selected: a heading can't be selected,
    /// and clicking one would run the item hovered last.
    @objc private func clicked(_ sender: Any?) { run(row: table.clickedRow) }

    /// The palette's panel, while one is open (`--ui-probe` types into it).
    static var openPanel: NSWindow? { current?.panel ?? prompts.last?.panel }
    /// The rows it shows now, as "title · subtitle" (`--ui-probe` checks them).
    static var shownRows: [String]? {
        guard let current = current ?? prompts.last else { return nil }
        if current.noMatches { return [current.noMatchesText] }
        return current.shown.map { $0.subtitle.isEmpty ? $0.title : "\($0.title) · \($0.subtitle)" }
    }
    /// The row Return would run, as `shownRows` writes it; nil when none is
    /// picked (`--ui-probe`).
    /// `client.list.next` / `client.list.previous` (Rex): move the highlight
    /// of the open list — the command palette, or a prompt over it — to the
    /// next or previous row, as ↓ and ↑ do. False when none is open.
    static func moveSelection(_ delta: Int) -> Bool {
        guard let open = current ?? prompts.last else { return false }
        open.move(delta)
        return true
    }
    static var selectedRow: String? {
        guard let current = current ?? prompts.last, current.rows.indices.contains(current.table.selectedRow),
              case .item(let item) = current.rows[current.table.selectedRow] else { return nil }
        return item.subtitle.isEmpty ? item.title : "\(item.title) · \(item.subtitle)"
    }
    /// The chips and which one is on (`--ui-probe`).
    static var shownScopes: [String]? {
        guard let current else { return nil }
        return current.chips.map { ($0.button.isOn ? "[\($0.scope.title)]" : $0.scope.title) }
    }

    func windowDidResignKey(_ notification: Notification) {
        // A probe's app is never active, so its panel never stays key. A
        // script's question waits for its answer, wherever the keyboard went.
        guard !Probe.running, prompt == nil else { return }
        close(refocus: false)
    }

    // MARK: Field

    func controlTextDidChange(_ obj: Notification) { filter(field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): if prompt != nil { submitPrompt() } else { runSelected() }
        // ⌥↵: the selected item's other way (a folder: cd there).
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): runSelected(alternate: true)
        case #selector(NSResponder.cancelOperation(_:)):
            if picker != nil || editing != nil || page != nil { leavePicker() } else { close() }
        // Tab walks the chips: All, Panes, Commands…
        case #selector(NSResponder.insertTab(_:)): if prompt != nil { mark(then: 1) } else { cycleScope(1) }
        case #selector(NSResponder.insertBacktab(_:)): if prompt != nil { mark(then: -1) } else { cycleScope(-1) }
        default: return false
        }
        return true
    }

    /// To the next row that can run (headings are skipped), wrapping around.
    private func move(_ delta: Int) {
        let selectable = rows.indices.filter { if case .item = rows[$0] { true } else { false } }
        guard !selectable.isEmpty else { return }
        // Nothing selected yet (a page whose rows all close something): the
        // first one down, the last one up.
        let row: Int
        if let at = selectable.firstIndex(of: table.selectedRow) {
            row = selectable[(at + delta + selectable.count) % selectable.count]
        } else {
            row = delta > 0 ? selectable[0] : selectable[selectable.count - 1]
        }
        table.selectRowIndexes([row], byExtendingSelection: false)
        // The heading above the first row belongs in view with it.
        table.scrollRowToVisible(row == selectable.first ? 0 : row)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { noMatches ? 1 : rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { height(of: row) }

    /// A setting's help, under the value being typed, reads as one paragraph:
    /// its lines close together.
    private func height(of row: Int) -> CGFloat {
        guard !noMatches, rows.indices.contains(row) else { return Self.itemHeight }
        if case .group = rows[row] { return Self.groupHeight }
        if case .item(let item) = rows[row], PaletteCell.isStacked(item) {
            return max(Self.itemHeight, PaletteCell.stackedHeight(item, width: table.bounds.width > 0 ? table.bounds.width : Self.width))
        }
        return editing != nil && row > 0 ? Self.helpHeight : Self.itemHeight
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if noMatches {
            let cell = tableView.makeView(withIdentifier: PaletteCell.identifier, owner: nil) as? PaletteCell ?? PaletteCell()
            cell.show(Item(title: noMatchesText, symbol: "") {}, dim: true)
            return cell
        }
        switch rows[row] {
        case .group(let title):
            let cell = tableView.makeView(withIdentifier: PaletteGroupCell.identifier, owner: nil) as? PaletteGroupCell ?? PaletteGroupCell()
            cell.title.stringValue = title
            return cell
        case .item(let item):
            let cell = tableView.makeView(withIdentifier: PaletteCell.identifier, owner: nil) as? PaletteCell ?? PaletteCell()
            // A key's help, under what the typed value does: quieter.
            cell.show(item, dim: editing != nil && item.symbol.isEmpty, marks: picker != nil || prompt?.multiple == true)
            return cell
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard !noMatches, rows.indices.contains(row), case .item = rows[row] else { return false }
        return true
    }

    // The row under the pointer is the one Return would run: hovering
    // selects it, as menus do.
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = HoverRowView()
        view.onHover = { [weak self, weak tableView] in
            guard let self, let tableView, !self.noMatches, self.rows.indices.contains(row),
                  case .item = self.rows[row] else { return }
            tableView.selectRowIndexes([row], byExtendingSelection: false)
        }
        return view
    }
}

/// The window behind the palette, dimmed (Tern's scrim). It lets every
/// click through: the palette closes when it loses the keyboard.
private final class PaletteVeil: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.28).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A scope chip under the field: the one on is a tinted pill in the accent.
/// VoiceOver has it as one of a set of radio buttons.
private final class ScopeChip: NSView {
    var onClick: (() -> Void)?
    var isOn = false { didSet { update() } }
    private let label: NSTextField

    init(_ title: String) {
        label = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Radius.card
        layer?.cornerCurve = .continuous
        label.font = Typeface.ui(12, .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.hideFromAccessibility()
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(title)
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Room on both sides of its word, together.
    static let padding: CGFloat = 20

    override var intrinsicContentSize: NSSize { NSSize(width: ceil(label.intrinsicContentSize.width) + Self.padding, height: 24) }

    private func update() {
        label.textColor = isOn ? Accent.color : .secondaryLabelColor
        layer?.backgroundColor = (isOn ? Accent.color.withAlphaComponent(0.16) : .clear).cgColor
        setAccessibilityValue(isOn)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        update()
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
    override var mouseDownCanMoveWindow: Bool { false }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

/// A key drawn as a key: a small rounded cap with its legend (Tern's kbd).
final class KeyCap: NSView {
    private let label: NSTextField

    init(_ text: String, mono: Bool = false) {
        label = NSTextField(labelWithString: text)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.borderWidth = 0.5
        label.font = mono ? .monospacedSystemFont(ofSize: 10.5, weight: .medium) : Typeface.ui(10.5, .medium)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: max(19, ceil(label.intrinsicContentSize.width) + 10), height: 19)
    }

    /// In the cap's own light or dark (the palette's is the theme's, which
    /// may not be the system's): a layer's color is resolved once.
    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
            layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    /// "⌘⇧P" as caps: each modifier its own, the key (a name or a glyph) last.
    static func caps(for shortcut: String) -> [KeyCap] {
        let modifiers = Set("⌘⇧⌥⌃")
        var out: [KeyCap] = []
        var rest = Substring(shortcut)
        while let c = rest.first, modifiers.contains(c) {
            out.append(KeyCap(String(c)))
            rest = rest.dropFirst()
        }
        if !rest.isEmpty { out.append(KeyCap(String(rest))) }
        return out
    }
}

/// A row: the selected one is a lifted bar with a mark at its edge.
private final class HoverRowView: NSTableRowView {
    var onHover: (() -> Void)?
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let new = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(new)
        area = new
    }

    override func mouseEntered(with event: NSEvent) { onHover?() }

    override func drawSelection(in dirtyRect: NSRect) {
        let bar = NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 1), xRadius: Radius.control, yRadius: Radius.control)
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        bar.fill()
        // Tern's accent mark at the bar's left edge.
        let mark = NSBezierPath(roundedRect: NSRect(x: 8, y: bounds.midY - 8, width: 2.5, height: 16), xRadius: 1.25, yRadius: 1.25)
        Accent.color.setFill()
        mark.fill()
    }

    override var isEmphasized: Bool { get { false } set {} }
}

private final class PaletteGroupCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("PaletteGroupCell")
    let title = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        title.font = Typeface.ui(11.5, .medium)
        title.textColor = .secondaryLabelColor
        title.translatesAutoresizingMaskIntoConstraints = false
        addSubview(title)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            title.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// A row of the palette: words only — what it is, a quieter detail, its
/// keys. No picture: a list of glyphs and Libertty's own colored icons side
/// by side read as noise. Only a list where a row's state matters (a
/// setting's choices, a script's any-of-these) keeps a mark in a column of
/// its own: the one in use, the ones ticked.
private final class PaletteCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("PaletteCell")
    /// The state mark, in a list that has them.
    private let icon = NSImageView()
    private var titleLeading: NSLayoutConstraint!
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let keys = NSStackView()
    /// The subtitle beside the title (a key, a path), or under it: a row
    /// that only explains says its sentence whole, on lines of its own.
    private var inline: [NSLayoutConstraint] = []
    private var stacked: [NSLayoutConstraint] = []
    private var isStacked = false

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        icon.contentTintColor = .secondaryLabelColor
        title.font = Typeface.row
        title.lineBreakMode = .byTruncatingTail
        subtitle.font = Typeface.hint
        subtitle.textColor = .tertiaryLabelColor
        subtitle.lineBreakMode = .byTruncatingMiddle
        keys.spacing = 3
        // The row reads by its words; its mark is a picture of its state (said with the row).
        icon.hideFromAccessibility()
        for v in [icon, title, subtitle, keys] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        keys.setContentHuggingPriority(.required, for: .horizontal)
        titleLeading = title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.textInset)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: leadingAnchor, constant: Self.textInset + Self.markWidth / 2),
            icon.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            titleLeading,
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: keys.leadingAnchor, constant: -10),
            keys.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            keys.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        inline = [
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            subtitle.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 8),
            subtitle.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
        ]
        stacked = [
            title.topAnchor.constraint(equalTo: topAnchor, constant: Self.stackedPadding),
            title.trailingAnchor.constraint(lessThanOrEqualTo: keys.leadingAnchor, constant: -10),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: Self.stackedGap),
        ]
        NSLayoutConstraint.activate(inline)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    static let stackedPadding: CGFloat = 9, stackedGap: CGFloat = 2, stackedLines = 2
    /// From the row's leading edge to the title (where a group's heading
    /// starts too), and after the subtitle.
    static let textInset: CGFloat = 20, trailingInset: CGFloat = 18 + 10
    /// A mark's column, before the title, in a list that has marks.
    static let markWidth: CGFloat = 16, markGap: CGFloat = 8
    /// The marks a row can wear: a choice in use, a box ticked or not.
    static let marks: Set<String> = ["checkmark", "checkmark.square", "square"]

    /// A row that only explains: its sentence under the title, whole.
    static func isStacked(_ item: CommandPalette.Item) -> Bool { item.inert && !item.subtitle.isEmpty }

    /// How tall that row is at `width`: the title, then its sentence on as
    /// many lines as it takes (two at most).
    static func stackedHeight(_ item: CommandPalette.Item, width: CGFloat) -> CGFloat {
        let font = Typeface.secondary
        let room = max(100, width - textInset - trailingInset)
        let line = ceil(font.ascender - font.descender + font.leading)
        let text = (item.subtitle as NSString).boundingRect(with: NSSize(width: room, height: .greatestFiniteMagnitude),
                                                             options: [.usesLineFragmentOrigin], attributes: [.font: font])
        let lines = min(CGFloat(stackedLines), max(1, ceil(text.height / line)))
        let title = ceil(Typeface.row.ascender - Typeface.row.descender + Typeface.row.leading)
        return stackedPadding * 2 + title + stackedGap + lines * line
    }

    override func layout() {
        // A sentence wraps at the row's width.
        subtitle.preferredMaxLayoutWidth = isStacked ? max(100, bounds.width - titleLeading.constant - Self.trailingInset) : 0
        super.layout()
    }

    /// `marks`: the list keeps a column for marks (a setting's choices, a
    /// script's any-of-these), whether this row wears one or not.
    func show(_ item: CommandPalette.Item, dim: Bool = false, marks: Bool = false) {
        let mark = marks && Self.marks.contains(item.symbol)
        icon.image = mark ? LineIcons.image(item.symbol, pointSize: 13) : nil
        icon.isHidden = !mark
        titleLeading.constant = Self.textInset + (marks ? Self.markWidth + Self.markGap : 0)
        title.font = item.font ?? Typeface.row
        title.stringValue = item.title
        title.textColor = dim ? .secondaryLabelColor : .labelColor
        subtitle.stringValue = item.subtitle
        let stack = Self.isStacked(item)
        if stack != isStacked {
            isStacked = stack
            NSLayoutConstraint.deactivate(stack ? inline : stacked)
            NSLayoutConstraint.activate(stack ? stacked : inline)
        }
        subtitle.font = stack || item.prose ? Typeface.secondary : Typeface.hint
        subtitle.textColor = stack ? .secondaryLabelColor : .tertiaryLabelColor
        subtitle.lineBreakMode = stack ? .byWordWrapping : .byTruncatingMiddle
        subtitle.maximumNumberOfLines = stack ? Self.stackedLines : 1
        subtitle.cell?.truncatesLastVisibleLine = true
        needsLayout = true
        keys.arrangedSubviews.forEach { keys.removeArrangedSubview($0); $0.removeFromSuperview() }
        KeyCap.caps(for: item.shortcut).forEach { keys.addArrangedSubview($0) }
    }
}
