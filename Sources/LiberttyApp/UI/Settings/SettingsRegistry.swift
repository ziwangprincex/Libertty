import Foundation

/// Pages live either in the sidebar or one level below a sidebar page.
/// Their identity doesn't depend on the interface language.
enum SettingsPage: String, CaseIterable, Identifiable {
    case liberttyd, general, interface, themes, terminal, shortcuts, integrations, notifications, remoteHosts, advanced
    case tabs, panes, font

    static let sidebarGroups: [[Self]] = [
        [.liberttyd], [.general, .interface, .themes], [.terminal, .shortcuts, .integrations, .notifications, .remoteHosts], [.advanced],
    ]

    var parent: Self? {
        switch self {
        case .tabs, .panes: .interface
        case .font: .terminal
        default: nil
        }
    }

    var path: String { parent.map { $0.title + " › " + title } ?? title }

    var id: String { rawValue }

    var title: String { L10n.t(englishTitle) }

    var englishTitle: String {
        switch self {
        case .liberttyd: "liberttyd"
        case .general: "General"
        case .interface: "Interface"
        case .tabs: "Customize Tabs"
        case .panes: "Customize Panes"
        case .font: "Advanced Font Settings"
        case .themes: "Themes"
        case .terminal: "Terminal"
        case .shortcuts: "Shortcuts"
        case .integrations: "Integrations"
        case .notifications: "Notifications"
        case .remoteHosts: "Remote Hosts"
        case .advanced: "Advanced"
        }
    }

    var symbol: String {
        switch self {
        case .liberttyd: "server.rack"
        case .general: "gear"
        case .interface: "macwindow"
        case .tabs: "sidebar.left"
        case .panes: "square.grid.2x2"
        case .font: "textformat"
        case .themes: "paintpalette.fill"
        case .terminal: "apple.terminal.fill"
        case .shortcuts: "command"
        case .integrations: "puzzlepiece.extension.fill"
        case .notifications: "bell.badge.fill"
        case .remoteHosts: "globe"
        case .advanced: "hammer.fill"
        }
    }

    /// A page by its title or name, any case (the UI probe's `settings:page:`).
    init?(named name: String) {
        guard let page = Self.allCases.first(where: {
            $0.title.caseInsensitiveCompare(name) == .orderedSame || $0.englishTitle.caseInsensitiveCompare(name) == .orderedSame
                || $0.rawValue.caseInsensitiveCompare(name) == .orderedSame
        }) else { return nil }
        self = page
    }
}

/// One choice of a segmented control, pop-up or tiles: what it says and the
/// config value it writes.
struct SettingsOption: Hashable {
    var label: String
    var value: String
    var symbol: String? = nil
    /// Other values that mean this choice (`window-theme = system` is Auto).
    var also: [String] = []
}

/// One control of the Settings window, as data: where it is, what it says,
/// the config keys it edits and how. Search finds controls here, and the
/// unit tests check every key and value against `Config`.
struct SettingsItem: Identifiable {
    enum Kind {
        /// A switch: on writes `on`, off writes `off`; it's on unless the value is `off`.
        case toggle(on: String, off: String)
        case segmented([SettingsOption])
        case popup([SettingsOption])
        /// Pictures to pick from (Rex's Color scheme and Interface style).
        case tiles([SettingsOption])
        case slider(ClosedRange<Double>, step: Double, percent: Bool)
        case stepper(ClosedRange<Double>, step: Double, unit: String)
        case text(placeholder: String)
        /// Drawn by its page: the theme cards, the font chooser, a shortcut
        /// recorder, a program state's row… (`id` says which).
        case custom
        case link(SettingsPage)
    }

    var page: SettingsPage
    var section: String
    var title: String
    var help = ""
    /// The config keys it edits; the first is the one its value is read from.
    var keys: [String] = []
    var kind = Kind.custom
    /// Unique: a single key's control is called by its key.
    var id = ""
    /// More words Search finds it by.
    var keywords = ""

    var key: String? { keys.first }

    /// Binary action shared by the command palette and toggle_setting.
    /// The padding picker still offers its original two-state shortcut.
    var toggle: (title: String, on: String, off: String)? {
        if case .toggle(let on, let off) = kind { return (title, on, off) }
        if key == "window-padding-color" { return (L10n.t("Match program backgrounds"), "extend", "background") }
        return nil
    }

    /// The choices of a segmented control, pop-up or tiles.
    var options: [SettingsOption] {
        switch kind {
        case .segmented(let options), .popup(let options), .tiles(let options): options
        default: []
        }
    }

    /// Every value it can write, by key (for the tests: each must be accepted).
    var values: [(key: String, value: String)] {
        guard let key else { return [] }
        switch kind {
        case .toggle(let on, let off): return [(key, on), (key, off)]
        case .segmented(let options), .popup(let options), .tiles(let options): return options.map { (key, $0.value) }
        case .slider(let range, _, _), .stepper(let range, _, _):
            return [(key, Self.number(range.lowerBound)), (key, Self.number(range.upperBound))]
        case .text, .custom, .link: return []
        }
    }

    /// A whole number without its ".0" — as long as an Int holds it
    /// (`Int(_:)` would trap on 1e19 or infinity).
    static func number(_ d: Double) -> String {
        if d == d.rounded(), let whole = Int(exactly: d) { return String(whole) }
        return String(format: "%g", d)
    }
}

/// Every control of the Settings window, page by page, section by section.
enum SettingsRegistry {
    private static func item(_ page: SettingsPage, _ section: String, _ title: String, _ key: String, _ kind: SettingsItem.Kind,
                             help: String = "", keywords: String = "", id: String? = nil) -> SettingsItem {
        SettingsItem(page: page, section: section, title: title, help: help, keys: [key], kind: kind, id: id ?? key, keywords: keywords)
    }

    private static func custom(_ page: SettingsPage, _ section: String, _ title: String, id: String, keys: [String] = [],
                               help: String = "", keywords: String = "") -> SettingsItem {
        SettingsItem(page: page, section: section, title: title, help: help, keys: keys, kind: .custom, id: id, keywords: keywords)
    }

    private static func link(_ page: SettingsPage, _ section: String, to destination: SettingsPage, help: String) -> SettingsItem {
        SettingsItem(page: page, section: section, title: destination.englishTitle, help: help,
                     kind: .link(destination), id: "page:" + destination.id)
    }

    private static func bool(_ page: SettingsPage, _ section: String, _ title: String, _ key: String,
                             help: String = "", keywords: String = "") -> SettingsItem {
        item(page, section, title, key, .toggle(on: "true", off: "false"), help: help, keywords: keywords)
    }

    private static func options(_ list: [(String, String)]) -> [SettingsOption] {
        list.map { SettingsOption(label: $0.0, value: $0.1) }
    }

    /// The program states Notifications lists, each with a page of its own.
    static let programStates: [ProgramStatusStore.State] = [.working, .blocked, .error, .done]

    /// The bell's features, as `bell-features` names them.
    static let bellFeatures: [(name: String, title: String)] = [
        ("system", "Play the alert sound"), ("attention", "Bounce the Dock icon"),
        ("title", "Show 🔔 in the tab's title"), ("border", "Flash the pane's edge"),
    ]

    static let items: [SettingsItem] = {
        var all: [SettingsItem] = []
        // Unset, the update channel is the build's own: a beta's is beta (Updater.channel).
        let betaBuild = Version(Updater.currentVersion).isPrerelease

        // liberttyd (Rex's Server)
        all += [
            custom(.liberttyd, "", "liberttyd", id: "daemon", keywords: "server daemon sessions running"),
            bool(.liberttyd, "Sessions", "Keep sessions running in liberttyd", "session-persistence",
                 help: "Programs keep running when Libertty quits, crashes or updates. Takes effect at the next launch.", keywords: "persist daemon"),
            item(.liberttyd, "Web Access", "Web Access", "web-access", .popup(options([
                ("Off", "off"), ("This Mac only", "local"), ("This Mac and the local network", "network"),
                ("My tailnet (Tailscale, HTTPS)", "tailscale"),
            ])), help: "Show this Mac's panes in a browser; every page needs the link's secret.", keywords: "browser phone remote"),
            item(.liberttyd, "Web Access", "Port", "web-access-port", .text(placeholder: "7682")),
            bool(.liberttyd, "Web Access", "Allow typing from the browser", "web-access-input"),
            custom(.liberttyd, "Web Access", "Link and QR code", id: "web-access-link", keywords: "qr code url"),
            custom(.liberttyd, "System Permissions", "System Permissions", id: "permissions",
                   keywords: "privacy full disk access screen recording camera microphone local network tcc grant"),
        ]

        // General
        all += [
            item(.general, "Language", "Language", "language", .popup(options([
                ("As macOS uses", "auto"), ("English", "en"), ("简体中文", "zh-Hans"),
            ])), help: "The interface's language. Takes effect when Libertty restarts.", keywords: "chinese english locale 中文"),
            item(.general, "Updates", "Updates", "auto-update", .popup(options([
                ("Check and offer", "check"), ("Download in the background", "download"), ("Off", "off"),
            ])), keywords: "update version"),
            item(.general, "Updates", "Channel", "auto-update-channel", .popup([
                SettingsOption(label: "Stable releases", value: "stable", also: betaBuild ? [] : [""]),
                SettingsOption(label: "Betas too", value: "beta", also: betaBuild ? [""] : []),
            ]), help: "Betas come first and may break; they get every stable release too.", keywords: "beta prerelease preview"),
            item(.general, "Updates", "Install a downloaded update", "auto-update-restart",
                 .popup(options([("When I restart", "ask"), ("When idle", "idle")])),
                 help: "When idle: Libertty restarts into it once no program runs in a pane and it isn't in front. Sessions keep running.",
                 keywords: "relaunch automatic"),
            item(.general, "App Icon", "Show in the Dock and ⌘-Tab", "macos-hidden", .toggle(on: "never", off: "always"),
                 help: "Off: Libertty's icon shows in the menu bar instead, its menu the way back to the windows.",
                 keywords: "dock hide app switcher menu bar only accessory"),
            bool(.general, "App Icon", "Show in the menu bar", "menu-bar-icon",
                 help: "The icon fills while programs wait for you; its menu goes to them, and opens the Quick Terminal.",
                 keywords: "tray status item menubar"),
            custom(.general, "Launch", "Open at login", id: "open-at-login", keys: ["open-at-login"],
                   help: "Open Libertty when you log in to this Mac.", keywords: "startup login launch autostart start"),
            bool(.general, "Launch", "Open windows at launch", "initial-window",
                 help: "Off: Libertty starts in the background, its sessions running on. The Dock icon, the menu bar or a hotkey brings last time's windows back.",
                 keywords: "startup login background hidden window"),
            item(.general, "Launch", "Reopen windows", "window-save-state", .popup(options([
                ("As macOS says", "default"), ("Never", "never"), ("Always", "always"),
            ])), keywords: "restore layout"),
            bool(.general, "Command Line", "Let commands drive Libertty", "remote-control",
                 help: "libertty +split, +send, +focus and the like, from scripts and agents. Off, they can still read: +capture, +list-sessions, +events.",
                 keywords: "cli remote control automation agents scripts security"),
        ]

        // Interface
        all += [
            item(.interface, "Appearance", "Color scheme", "window-theme", .tiles([
                SettingsOption(label: "Auto", value: "auto", also: ["system"]),
                SettingsOption(label: "Light", value: "light"), SettingsOption(label: "Dark", value: "dark"),
            ]), keywords: "light dark appearance mode"),
            item(.interface, "Appearance", "Interface style", "interface-style", .tiles(options([("Classic", "classic"), ("Glass", "glass")])),
                 keywords: "glass translucent blur"),
            bool(.interface, "Appearance", "Tint with theme", "interface-tint", help: "Glass takes the theme's color."),
            item(.interface, "Toolbar", "Tab style", "tab-bar", .segmented([
                SettingsOption(label: "Above", value: "top", symbol: "rectangle.topthird.inset.filled"),
                SettingsOption(label: "Below", value: "bottom", symbol: "rectangle.bottomthird.inset.filled"),
                SettingsOption(label: "Left Side", value: "left", symbol: "sidebar.left", also: ["sidebar"]),
                SettingsOption(label: "Right Side", value: "right", symbol: "sidebar.right"),
            ]), keywords: "toolbar layout tab bar sidebar vertical horizontal strip"),
            item(.interface, "Toolbar", "Show the toolbar", "toolbar", .segmented(options([
                ("Always", "always"), ("On Hover", "hover"), ("Hidden", "hidden"),
            ])), help: "On Hover shows the toolbar when the pointer reaches the top edge.",
                 keywords: "toolbar titlebar title bar top row hide auto-hide traffic lights"),
            link(.interface, "Toolbar", to: .tabs, help: "Icons, sidebar rows and what happens when the last tab closes."),
            item(.interface, "Panes", "Pane style", "pane-style", .segmented(options([("Comfortable", "comfortable"), ("Compact", "compact")]))),
            item(.interface, "Panes", "Show pane headers", "pane-headers", .popup(options([("Never", "never"), ("In Splits", "split"), ("Always", "always")])),
                 help: "A pane's program, folder and size, with buttons to float, zoom and close it."),
            link(.interface, "Panes", to: .panes, help: "Padding, focus, inactive panes and floating panes."),
            item(.interface, "Window", "Tab name size", "sidebar-font-size", .stepper(10...20, step: 0.5, unit: "pt"),
                 help: "The tabs' names in the sidebar, and the lines under them; the rows grow and shrink with them.",
                 keywords: "sidebar text size font larger smaller tabs"),
            bool(.interface, "Window", "Show the sidebar in new windows", "window-sidebar"),
            bool(.interface, "Window", "Show files in the sidebar", "sidebar-files", keywords: "file tree"),
            item(.interface, "Window", "Swipe for the sidebar", "sidebar-swipe",
                 .popup(options([("Option-swipe", "option"), ("Swipe", "swipe"), ("Off", "off")])),
                 help: "A two-finger swipe sideways over a terminal shows or hides the sidebar.", keywords: "gesture"),
            bool(.interface, "Closing", "Confirm before closing a running program", "confirm-close", keywords: "quit close ask"),
            item(.interface, "Closing", "Undo close time limit", "undo-timeout", .popup(options([
                ("Off", "0"), ("5 seconds", "5"), ("15 seconds", "15"), ("30 seconds", "30"),
                ("1 minute", "1m"), ("5 minutes", "5m"),
            ])), help: "Closed programs keep running until the time is up, so Undo Close (⌘Z) can bring them back. Off ends them at once.",
                 keywords: "undo close reopen restore closed tab pane session bring back timeout"),
            bool(.interface, "Gestures", "Use trackpad gestures", "trackpad-gestures",
                 help: "Spread two fingers over a pane to zoom it and pinch them to restore it.", keywords: "pinch zoom swipe magnify"),
            bool(.interface, "Gestures", "Zoom with Control-Scroll", "ctrl-scroll-zoom",
                 help: "Hold Control and scroll over a pane to change the text's size by 1 point per line; a program tracking the mouse gets no wheel report then.",
                 keywords: "zoom font size wheel scroll ctrl"),
            item(.interface, "Animation", "Animation style", "animation", .segmented(options([("Snappy", "snappy"), ("Natural", "natural"), ("Off", "off")])),
                 keywords: "motion"),
            item(.interface, "Quick Terminal", "Comes from", "quick-terminal-position", .popup(options([
                ("Top", "top"), ("Bottom", "bottom"), ("Left", "left"), ("Right", "right"), ("Center", "center"),
            ])), keywords: "quick terminal position"),
            item(.interface, "Quick Terminal", "Size", "quick-terminal-size", .slider(0.2...1, step: 0.05, percent: true), keywords: "quick terminal"),
            bool(.interface, "Quick Terminal", "Put it away when you click elsewhere", "quick-terminal-autohide", keywords: "quick terminal hide"),
            item(.interface, "Diffs", "Diff layout", "diff-layout", .segmented(options([
                ("Auto", "auto"), ("Unified", "unified"), ("Side by Side", "split"),
            ])), help: "Auto shows a diff side by side once there's room for it.", keywords: "split unified git"),
        ]

        // Customize Tabs
        all += [
            item(.tabs, "Tab Icons", "Show tab icons", "tab-icons", .slider(0...5, step: 1, percent: false),
                 help: "How many of a tab's programs show as icons on it."),
            bool(.tabs, "Tab Icons", "Use color for tab icons", "tab-icon-color"),
            item(.tabs, "Sidebar", "Sidebar rows", "sidebar-rows", .segmented(options([
                ("Comfortable", "comfortable"), ("Compact", "compact"),
            ])), help: "Comfortable adds a second line: what the program reports, else its branch and changes, else its folder.",
                 keywords: "two lines subtitle branch"),
            item(.tabs, "Sidebar", "Group sidebar tabs", "sidebar-group", .popup(options([
                ("Don't Group", "none"), ("By Project", "project"), ("By Host", "host"),
            ])), help: "Grouped, tabs sit under their git repository or folder, or under the machine they run on, with the sessions there that no window shows.",
                 keywords: "projects hosts sessions detached kero folders"),
            bool(.tabs, "Sidebar", "Show git status", "git-status",
                 help: "Branches and changes in pane headers and tab rows (Libertty runs git in panes' folders).",
                 keywords: "branch changes diff"),
            bool(.tabs, "Tabs", "Fill available space", "tab-fill", help: "Tabs above or below the panes share their strip's whole width."),
            item(.tabs, "Tabs", "Closing last tab", "closing-last-tab", .popup(options([
                ("Close session", "close"), ("Keep session open", "keep"),
            ])), help: "Close session ends it and its window; Keep session leaves it open with no tabs, a new one opening with ⌘T. Applies when the last tab's program exits too.",
                 keywords: "last tab final empty session keep open exit destroy"),
        ]

        // Customize Panes
        all += [
            item(.panes, "Padding", "Horizontal padding", "window-padding-x", .stepper(0...100, step: 1, unit: "pt")),
            item(.panes, "Padding", "Vertical padding", "window-padding-y", .stepper(0...100, step: 1, unit: "pt")),
            item(.panes, "Padding", "Padding color", "window-padding-color", .popup(options([
                ("Background", "background"), ("Extend", "extend"), ("Extend Always", "extend-always"),
            ])), help: "Background uses the pane's background. Extend carries the edge cells' colors out to the pane's edges.",
                 keywords: "match program backgrounds fill with program colors " + L10n.t("Match program backgrounds")),
            bool(.panes, "Active Pane", "Highlight the active pane's edges", "active-border",
                 help: "A border round the focused pane of a split that follows focus; fainter while the window isn't in front.",
                 keywords: "focus border outline highlight"),
            item(.panes, "Active Pane", "Highlight color", "active-border-color", .popup(options([("Accent", "accent"), ("Text", "text")]))),
            item(.panes, "Active Pane", "Highlight opacity", "active-border-opacity", .slider(0.1...1, step: 0.05, percent: true)),
            item(.panes, "Active Pane", "Highlight animation", "active-border-animation",
                 .segmented(options([("Move", "move"), ("Fade", "fade"), ("Off", "off")])),
                 help: "Move glides it to the newly focused pane, Fade crossfades it there, Off switches at once."),
            bool(.panes, "Inactive Panes", "Fade inactive panes", "inactive-pane-fade"),
            item(.panes, "Inactive Panes", "Inactive pane opacity", "unfocused-split-opacity", .slider(0.3...1, step: 0.05, percent: true),
                 keywords: "unfocused dim"),
            bool(.panes, "Splits and Focus", "Autobalance splits", "split-autobalance", help: "The panes even out after every split, close and move."),
            bool(.panes, "Splits and Focus", "Focus follows mouse", "focus-follows-mouse", help: "The pane under the pointer gets the keyboard, without a click."),
            item(.panes, "Floating Panes", "Minimized floating panes show at", "floating-minimized-corner", .popup(options([
                ("Bottom Right", "bottom-right"), ("Bottom Center", "bottom-center"), ("Bottom Left", "bottom-left"),
                ("Top Right", "top-right"), ("Top Center", "top-center"), ("Top Left", "top-left"),
            ])), help: "Each shows there as a small capsule, its program still running; click one to bring it back, or drag them to another corner.",
                 keywords: "floating minimize hidden capsule corner position"),
        ]

        // Themes
        all += [
            custom(.themes, "Light Mode", "Light Mode theme", id: "themes-light", keys: ["theme"], keywords: "color scheme"),
            custom(.themes, "Dark Mode", "Dark Mode theme", id: "themes-dark", keys: ["theme"], keywords: "color scheme"),
            bool(.themes, "Extended Palette", "Use extended theme palette", "palette-generate",
                 help: "Make colors 16–255 from the theme's own; off, they're xterm's standard set.", keywords: "256 colors"),
            custom(.themes, "Import Theme", "Import a Ghostty or iTerm theme file", id: "theme-import", keywords: "itermcolors"),
        ]

        // Terminal
        all += [
            custom(.terminal, "Typography", "Preview", id: "font-preview"),
            custom(.terminal, "Typography", "Terminal font", id: "font-family", keys: ["font-family"], keywords: "typeface"),
            item(.terminal, "Typography", "Font size", "font-size", .stepper(6...72, step: 1, unit: "pt"), keywords: "text size"),
            custom(.terminal, "Typography", "Regular style", id: "font-style", keys: ["font-style"],
                   help: "Which of the font's faces each kind of text uses.", keywords: "weight light medium face"),
            // (Their labels in the interface's language here: a number in the words.)
            item(.terminal, "Typography", "Line height", "adjust-cell-height", .popup([SettingsOption(label: "The font's own", value: "")]
                + ["-10%", "-5%", "5%", "10%", "15%", "20%", "25%", "30%", "40%", "50%"].map {
                    SettingsOption(label: $0.hasPrefix("-") ? String(format: L10n.t("%@ shorter"), String($0.dropFirst()))
                                       : String(format: L10n.t("+%@ taller"), $0), value: $0)
                }), keywords: "cell height spacing"),
            link(.terminal, "Typography", to: .font, help: "Bold and italic faces, spacing and ligatures."),
            item(.terminal, "Colors", "Minimum text contrast", "minimum-contrast", .popup(options([
                ("Off", "1"), ("1.1 · no invisible text", "1.1"), ("3 · easy to read", "3"), ("4.5 · WCAG AA", "4.5"), ("7 · WCAG AAA", "7"),
            ])), help: "Text that reads worse than this against its background is drawn white or black.", keywords: "improve readable"),
            bool(.terminal, "Colors", "Keep text to the theme's colors", "force-theme-palette",
                 help: "Text a program colors itself (24-bit or 256 colors) takes the nearest of the theme's colors.",
                 keywords: "palette truecolor 256 force nearest"),
            item(.terminal, "Colors", "Display P3 colors", "window-colorspace", .toggle(on: "display-p3", off: "srgb"),
                 help: "Reads the theme's and programs' colors as Display P3: more saturated on a wide-gamut screen.",
                 keywords: "colorspace color space wide gamut srgb p3"),
            item(.terminal, "Colors", "Bold text uses bright colors", "bold-bright", .popup(options([
                ("Off", "off"), ("Always", "always"), ("Light themes", "light"), ("Dark themes", "dark"),
            ])), help: "Draw bold text in the theme's bright ANSI colors always, or for light or dark themes.",
                 keywords: "bold bright bold-is-bright emphasis ansi bold-color"),
            custom(.terminal, "Cursor", "Preview", id: "cursor-preview", keywords: "cursor preview shape thickness"),
            item(.terminal, "Cursor", "Cursor style", "cursor-style", .popup(options([
                ("Block", "block"), ("Bar", "bar"), ("Underline", "underline"), ("Hollow Block", "block_hollow"),
            ]))),
            item(.terminal, "Cursor", "Blink speed", "cursor-blink-speed",
                 .popup(options(Config.BlinkSpeed.allCases.map { ($0.title, $0.rawValue) })), keywords: "cursor blink rate flashing steady"),
            item(.terminal, "Cursor", "Blinking", "cursor-style-blink", .popup(options([("As programs ask", ""), ("Blink", "true"), ("Steady", "false")])),
                 keywords: "cursor blink"),
            item(.terminal, "Cursor", "Blink interval", "cursor-blink-interval", .stepper(100...2000, step: 50, unit: "ms"),
                 help: "How long the blinking cursor stays on, and off. 1000 is slow, 350 fast.", keywords: "cursor blink speed rate"),
            bool(.terminal, "Cursor", "Keep the cursor's style", "cursor-style-force",
                 help: "Programs can't change the cursor's shape, such as an editor's bar while you type.",
                 keywords: "force cursor shape decscusr"),
            item(.terminal, "Cursor", "Thickness", "cursor-thickness", .stepper(0.5...3, step: 0.5, unit: "px"),
                 help: "The cursor's stroke: a bar or underline's width, and a block's edge. 0.5 to 3 pixels.",
                 keywords: "cursor thickness stroke width adjust-cursor-thickness"),
            bool(.terminal, "Cursor", "Rounded cursor", "cursor-rounded",
                 help: "Round the cursor's corners.", keywords: "cursor rounded corners radius capsule pill square"),
            bool(.terminal, "Cursor", "Smooth cursor movement", "cursor-smooth",
                 help: "Glide the cursor between cells instead of jumping. Off while Reduce Motion is on.",
                 keywords: "cursor glide slide animate animation motion ease jump caret"),
            custom(.terminal, "Cursor", "Cursor shader", id: "cursor-shader", keys: ["cursor-trail-style", "cursor-trail"],
                   help: "Choose an effect to play when the cursor moves. Off while Reduce Motion is on.",
                   keywords: "cursor shaders trail effect animation " + TerminalRenderer.TrailStyle.allCases.map(\.rawValue).joined(separator: " ")),
            bool(.terminal, "Cursor", "Click to move the cursor", "cursor-click-to-move",
                 help: "A click in the command you're typing moves the cursor there.", keywords: "prompt click arrow"),
            bool(.terminal, "Keyboard", "Show the keys that can follow", "key-sequence-hints",
                 help: "After a sequence's first key (ctrl+b>v), what each next key does.", keywords: "which key prefix hints"),
            item(.terminal, "Keyboard", "Option key", "macos-option-as-alt", .popup(options([
                ("Types characters", "false"), ("Acts as Alt", "true"), ("Left Option is Alt", "left"), ("Right Option is Alt", "right"),
            ])), help: "Which Option keys act as Alt (Meta) instead of typing accents and symbols.", keywords: "meta alt"),
            bool(.terminal, "Scrolling", "Smooth scrolling", "scroll-smooth", help: "Trackpad scrolling follows your fingers point by point."),
            bool(.terminal, "Selection", "Copy on selection", "copy-on-select"),
            bool(.terminal, "Selection", "Rounded corners", "selection-round-corners",
                 help: "The selection's corners are rounded, where it steps in and out across lines too.", keywords: "selection round"),
            bool(.terminal, "Selection", "Shine when copying", "copy-shine",
                 help: "A light sweeps across what you copy. Off while Reduce Motion is on.", keywords: "copy animation flash"),
            bool(.terminal, "Autocomplete", "Suggest as you type", "autocomplete",
                 help: "At the shell's prompt, the likeliest way to go on from your history shows dimmed; → takes it. ⌃⇧Space lists more.",
                 keywords: "autosuggest ghost text completion history"),
            bool(.terminal, "Autocomplete", "Remember commands", "autocomplete-history",
                 help: "Kept on this Mac only, never lines that start with a space or look like they hold a secret.",
                 keywords: "history autocomplete"),
            custom(.terminal, "Autocomplete", "Forget remembered commands", id: "autocomplete-history-clear",
                   keywords: "clear history autocomplete"),
            item(.terminal, "Permissions", "Programs may set the clipboard", "clipboard-write", .toggle(on: "allow", off: "deny"),
                 help: "OSC 52: vim, tmux and remote shells use it.", keywords: "osc 52 copy"),
            item(.terminal, "Permissions", "Programs may read the clipboard", "clipboard-read", .popup(options([
                ("Ask first", "ask"), ("Always", "allow"), ("Never", "deny"),
            ])), help: "Denied by default: anything you copied would be readable. Ask first prompts once per program; Always Allow then applies to all hosts.",
                 keywords: "osc 52 paste allow ask deny"),
            item(.terminal, "Permissions", "Links that open other apps", "app-links", .popup(options([
                ("Ask first", "ask"), ("Open them", "allow"), ("Never open them", "deny"),
            ])), help: "A program's link to another app (vscode:, slack:, zoommtg:). A link to a file that would run always asks.",
                 keywords: "url scheme vscode slack zoom deep link open"),
            bool(.terminal, "Permissions", "Secure Keyboard Entry at password prompts", "secure-input-on-password",
                 help: "While a pane reads a password (sudo, ssh), other apps can't read the keys you type.",
                 keywords: "secure input password keyboard"),
            bool(.terminal, "Programs", "Programs may draw panels", "surfaces",
                 help: "Buttons, lists, progress and forms a program shows in its output (OSC 7502); each says which program drew it.",
                 keywords: "surface native ui osc 7502 protocol"),
            bool(.terminal, "Programs", "Lists of what commands found", "command-lenses",
                 help: "git status's files, a compiler's errors, grep's matches: offered as a list on the command's line.",
                 keywords: "lens lenses diagnostics errors git status grep"),
            item(.terminal, "New Sessions", "Working directory", "working-directory", .text(placeholder: "inherit"),
                 help: "Where new panes start: inherit (the focused pane's folder), home, or a path.", keywords: "folder cwd"),
            item(.terminal, "Shell", "Startup command", "command", .text(placeholder: "Your login shell"),
                 help: "Run this instead of your login shell (through /bin/sh -c).", keywords: "shell program"),
            item(.terminal, "Shell", "TERM", "term", .text(placeholder: "xterm-ghostty"), keywords: "terminfo"),
            item(.terminal, "Shell", "Scrollback", "scrollback-limit", .popup(options([
                ("1 MB", "1000000"), ("10 MB", "10000000"), ("50 MB", "50000000"), ("100 MB", "100000000"), ("500 MB", "500000000"),
            ])), help: "History kept per terminal; 10 MB is about 10 000 lines of 120 columns.", keywords: "history lines"),
        ]

        // Advanced Font Settings
        all += [
            custom(.font, "Font Faces", "Bold style", id: "font-style-bold", keys: ["font-style-bold"], keywords: "weight semibold face"),
            custom(.font, "Font Faces", "Italic style", id: "font-style-italic", keys: ["font-style-italic"], keywords: "slant oblique face"),
            custom(.font, "Font Faces", "Bold italic style", id: "font-style-bold-italic", keys: ["font-style-bold-italic"],
                   keywords: "weight slant face"),
            bool(.font, "Font Faces", "Faux bold and italic", "font-synthetic-style",
                 help: "When the font has no bold or italic of its own, draws them anyway: heavier, or slanted. Off, such text looks regular.",
                 keywords: "synthetic synthesize oblique slant weight"),
            item(.font, "Spacing", "Cell width", "adjust-cell-width", .popup([SettingsOption(label: "The font's own", value: "")]
                + ["-10%", "-5%", "3%", "5%", "10%", "20%", "50%", "100%"].map {
                    SettingsOption(label: $0.hasPrefix("-") ? String(format: L10n.t("%@ narrower"), String($0.dropFirst()))
                                       : String(format: L10n.t("+%@ wider"), $0), value: $0)
                }), help: "Wider or narrower columns, the text's size unchanged.", keywords: "letter spacing columns"),
            custom(.font, "Spacing", "Ligatures", id: "ligatures", keys: ["font-feature"], help: "Programming ligatures such as -> != ===.",
                   keywords: "calt liga"),
            bool(.font, "Weight", "Thicken text", "font-thicken",
                 help: "Draws text with a heavier stroke: thin fonts read better on a low-resolution screen.", keywords: "bold weight stroke"),
        ]

        // Shortcuts: one recorder per action, then the keys that work from any app.
        for group in SettingsShortcuts.groups {
            for entry in group.actions {
                all.append(custom(.shortcuts, group.title, entry.title, id: "shortcut:" + entry.action, keys: ["keybind"],
                                  keywords: entry.action.replacingOccurrences(of: "_", with: " ")))
            }
        }
        all += [
            custom(.shortcuts, "From Any App", "Show or hide Libertty", id: "global-hotkey", keys: ["global-hotkey"], keywords: "global hotkey"),
            custom(.shortcuts, "From Any App", "New window", id: "global-new-window-hotkey", keys: ["global-new-window-hotkey"], keywords: "global hotkey"),
            custom(.shortcuts, "From Any App", "Quick terminal", id: "quick-terminal-hotkey", keys: ["quick-terminal-hotkey"], keywords: "global hotkey dropdown"),
        ]

        // Integrations
        all += [
            custom(.integrations, "Coding Agents", "Integrate with available agents", id: "agent-setup",
                   help: "Installs a Libertty skill and session hooks for Claude Code and Codex.", keywords: "claude codex hooks skill"),
            bool(.integrations, "Agent Behavior", "Let agents name sessions", "agent-session-names",
                 help: "The tab shows the name an agent gives its task.", keywords: "claude codex"),
            bool(.integrations, "Agent Behavior", "Tell agents' states from their screens", "agent-screen-status",
                 help: "Working, waiting for you or done, from what Codex, Gemini, OpenCode, Amp and other agents show.",
                 keywords: "status detect codex gemini opencode"),
            bool(.integrations, "Agent Behavior", "Resume conversations after a restart", "resume-agents",
                 help: "A pane that comes back without its program picks up Claude Code's or Codex's conversation again.",
                 keywords: "resume reboot claude codex history"),
            item(.integrations, "Agent Behavior", "Keep the Mac awake", "keep-awake", .popup(options([
                ("Never", "never"), ("While agents work", "agents"), ("Always", "always"),
            ])), help: "The display still sleeps.", keywords: "sleep caffeinate awake"),
            item(.integrations, "Worktrees", "New worktrees branch from", "worktree-base", .popup(options([
                ("The default branch", "default"), ("The branch you're on", "current"),
            ])), help: "File ▸ New Tab in Worktree… (⌥⌘T) makes a branch in a folder of its own.", keywords: "git worktree branch"),
            item(.integrations, "Worktrees", "Folder", "worktree-dir", .text(placeholder: ".libertty/worktrees"),
                 help: "Relative to the repository, or a path. Inside it, git is told to ignore them (.git/info/exclude).",
                 keywords: "git worktree folder"),
        ]

        // Notifications
        all += [
            bool(.notifications, "System Notifications", "Terminal notifications", "desktop-notifications",
                 help: "Programs can send notifications with OSC 9 or OSC 777, and say when they need you.", keywords: "osc alerts"),
            item(.notifications, "Where Notifications Show", "Show notifications as", "notification-style", .popup(options([
                ("macOS Banners", "system"), ("Cards in the Window", "window"), ("Banners and Cards", "both"),
            ])), help: "A card shows in Libertty's window in front; a click on it goes to its pane, as a banner's does. It stays while you're in another app, and goes a few seconds after you're back.",
                 keywords: "banner floating card toast in-app overlay"),
            item(.notifications, "Where Notifications Show", "Cards show at", "notification-position", .popup(options([
                ("Top Right", "top-right"), ("Top Center", "top-center"), ("Top Left", "top-left"),
                ("Bottom Right", "bottom-right"), ("Bottom Center", "bottom-center"), ("Bottom Left", "bottom-left"),
            ])), keywords: "card corner position floating notification"),
        ]
        for state in programStates {
            all.append(custom(.notifications, "Program Activity", state.englishTitle, id: "program-state:\(state.name)",
                              keys: ["program-status-indicator", "program-status-notify", "program-status-dock-badge", "program-status-sound"],
                              keywords: "agent status osc 7501 dock badge sound"))
        }
        all.append(item(.notifications, "Program Activity", "Sound volume", "program-status-sound-volume",
                        .slider(0...1, step: 0.05, percent: true),
                        help: "How loud the states' sounds play.", keywords: "sound volume loud quiet activity"))
        all += [
            item(.notifications, "Long-Running Commands", "Notify when a command finishes", "notify-on-command-finish", .popup(options([
                ("Never", "never"), ("When Libertty isn't in front", "unfocused"), ("Always", "always"),
            ])), help: "Needs shell integration.", keywords: "done finished"),
            item(.notifications, "Long-Running Commands", "After running for", "notify-on-command-finish-after", .popup(options([
                ("5 seconds", "5s"), ("10 seconds", "10s"), ("30 seconds", "30s"), ("1 minute", "60s"), ("5 minutes", "300s"),
            ]))),
        ]
        for feature in bellFeatures {
            all.append(custom(.notifications, "Bell", feature.title, id: "bell:\(feature.name)", keys: ["bell-features"], keywords: "bell beep bel"))
        }

        // Remote Hosts
        all.append(custom(.remoteHosts, "", "Remote Hosts", id: "remote-hosts", keywords: "ssh connect host server"))
        all += [
            bool(.remoteHosts, "ssh in a Pane", "Send TERM=xterm-256color", "ssh-env",
                 help: "Hosts without Libertty's terminfo still work; hosts that have it keep xterm-ghostty.", keywords: "ssh term terminfo"),
            bool(.remoteHosts, "ssh in a Pane", "Install Libertty's terminfo on a host the first time", "ssh-terminfo",
                 help: "When you ssh to a host to log in: once, in its ~/.terminfo, with its own tic.", keywords: "ssh terminfo tic xterm-ghostty"),
            // The page draws this one itself, so that it offers only the
            // agents really on this Mac (SSHAgentRow); the list here is every
            // value the setting takes.
            item(.remoteHosts, "Keys", "SSH agent", "ssh-agent", .popup(options([
                ("Whatever ssh chooses", "system"), ("1Password", "1password"), ("Secretive", "secretive"),
                ("Bitwarden", "bitwarden"), ("YubiKey", "yubikey"), ("GnuPG", "gpg"), ("Custom…", "custom"),
            ])), help: "Which agent ssh asks for keys when Libertty connects to a host. An IdentityAgent in ~/.ssh/config comes first.",
                 keywords: "ssh agent keys identityagent ssh-auth-sock 1password secretive bitwarden yubikey gpg"),
            item(.remoteHosts, "Keys", "Agent socket", "ssh-agent-socket", .text(placeholder: "~/.ssh/agent.sock"),
                 help: "Where the custom agent listens.", keywords: "ssh agent socket path identityagent"),
            item(.remoteHosts, "Proxy", "SSH proxy", "ssh-proxy", .text(placeholder: "socks5://host:port or http://user:pass@host:port"),
                 help: "Libertty's ssh connections to remote hosts go through this proxy. Your own ssh outside Libertty is not changed.",
                 keywords: "proxy socks5 http connect socks ssh tunnel"),
        ]

        // Advanced
        all += [
            custom(.advanced, "Configuration", "Config file", id: "config-file", keywords: "open reload edit text"),
            bool(.advanced, "Rendering", "Sync to the display", "window-vsync",
                 help: "Never tears, but types up to two frames later.", keywords: "vsync latency"),
        ]
        return all.map(localized)
    }()

    /// What it says, in the interface's language (L10n): its title, section,
    /// help and choices; its keys and values as they are.
    private static func localized(_ item: SettingsItem) -> SettingsItem {
        var item = item
        // A translated interface still finds the English names used in guides.
        if L10n.language != "en" {
            item.keywords += " " + [item.title, item.section, item.page.englishTitle, item.page.parent?.englishTitle ?? ""].joined(separator: " ")
        }
        item.title = L10n.t(item.title)
        item.section = L10n.t(item.section)
        item.help = L10n.t(item.help)
        func labels(_ options: [SettingsOption]) -> [SettingsOption] {
            options.map { var o = $0; o.label = L10n.t(o.label); return o }
        }
        switch item.kind {
        case .segmented(let o): item.kind = .segmented(labels(o))
        case .popup(let o): item.kind = .popup(labels(o))
        case .tiles(let o): item.kind = .tiles(labels(o))
        default: break
        }
        return item
    }

    static func items(on page: SettingsPage) -> [SettingsItem] { items.filter { $0.page == page } }

    static func item(_ id: String) -> SettingsItem? { items.first { $0.id == id } }

    /// Exact keys and titles come first, then title prefixes, then matches
    /// in the rest of the text, including the full path to each subpage.
    static func search(_ query: String) -> [SettingsItem] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        func haystack(_ item: SettingsItem) -> String {
            [item.title, item.section, item.help, item.keywords, item.page.path, item.keys.joined(separator: " ")]
                .joined(separator: " ").lowercased()
        }
        let phrase = words.joined(separator: " ")
        var exact: [SettingsItem] = [], prefixed: [SettingsItem] = [], other: [SettingsItem] = []
        for item in items {
            let text = haystack(item)
            guard words.allSatisfy(text.contains) else { continue }
            let title = item.title.lowercased()
            if item.keys.contains(phrase) || title == phrase { exact.append(item) }
            else if title.hasPrefix(words[0]) { prefixed.append(item) }
            else { other.append(item) }
        }
        return exact + prefixed + other
    }
}

extension ProgramStatusStore.State {
    /// As the Settings window says it.
    var title: String { L10n.t(englishTitle) }

    var englishTitle: String {
        switch self {
        case .idle: "Idle"
        case .working: "Working"
        case .blocked: "Blocked"
        case .error: "Error"
        case .done: "Done"
        }
    }
}

/// The actions the Shortcuts page lists, by group, with the names the menus
/// give them.
enum SettingsShortcuts {
    struct Entry { var title: String; var action: String }
    struct Group { var title: String; var actions: [Entry] }

    private static func e(_ title: String, _ action: String) -> Entry { Entry(title: L10n.t(title), action: action) }

    static let groups: [Group] = [
        Group(title: "Window", actions: [
            e("New Window", "new_window"), e("Close Window", "close_window"), e("Close All Windows", "close_all_windows"),
            e("Toggle Full Screen", "toggle_fullscreen"), e("Float on Top", "toggle_window_float_on_top"),
            e("Return to Default Size", "reset_window_size"), e("Show/Hide All Terminals", "toggle_visibility"),
            e("Show/Hide Sidebar", "toggle_sidebar"), e("Show/Hide Inspector", "toggle_inspector"),
            e("Show Toolbar", "reveal_toolbar"), e("Picture in Picture", "toggle_picture_in_picture"),
        ]),
        Group(title: "App", actions: [
            e("Command Palette…", "toggle_command_palette"), e("Settings…", "open_settings"), e("Open Config File", "open_config"),
            e("Reload Configuration", "reload_config"), e("Theme Editor…", "open_theme_editor"),
            e("Connect to Host…", "connect_to_host"), e("Quick Terminal", "toggle_quick_terminal"),
            e("Show Key Hints", "show_key_hints"), e("Select Next List Item", "list_next"),
            e("Select Previous List Item", "list_previous"),
            e("Secure Keyboard Entry", "toggle_secure_input"), e("Copy Debug Info", "copy_debug_info"), e("Quit Libertty", "quit"),
        ]),
        Group(title: "Tabs", actions: [
            e("New Tab", "new_tab"), e("Close Tab", "close_tab"), e("Close Other Tabs", "close_other_tabs"),
            e("Show Previous Tab", "previous_tab"), e("Show Next Tab", "next_tab"),
            e("Move Tab Left", "move_tab:-1"), e("Move Tab Right", "move_tab:1"),
            e("Show Last Tab", "last_tab"),
        ] + (1...8).map { e("Show Tab \($0)", "goto_tab:\($0)") } + [
            e("Show All Tabs", "toggle_tab_overview"), e("Change Tab Title…", "prompt_tab_title"),
            e("Move Tab to New Window", "move_tab_to_new_window"), e("Go to Directory…", "go_to_directory"),
            e("Mute/Unmute Tab", "toggle_tab_mute"), e("Mark Tab as Unread/Read", "toggle_tab_unread"),
            e("Go Back a Tab", "focus_back:tab"), e("Go Forward a Tab", "focus_forward:tab"), e("Toggle Recent Tab", "focus_recent:tab"),
        ]),
        Group(title: "Panes", actions: [
            e("Split Right", "new_split:right"), e("Split Left", "new_split:left"), e("Split Down", "new_split:down"),
            e("Split Up", "new_split:up"), e("Split Best Fit", "new_split:auto"), e("Close", "close_surface"),
            e("Close Other Panes", "close_other_panes"), e("Copy Pane ID", "copy_pane_id"),
            e("Copy Session Link", "copy_session_link"),
            e("Select Previous Split", "goto_split:previous"), e("Select Next Split", "goto_split:next"),
            e("Select Split Above", "goto_split:up"), e("Select Split Below", "goto_split:down"),
            e("Select Split Left", "goto_split:left"), e("Select Split Right", "goto_split:right"),
            e("Move Divider Up", "resize_split:up,10"), e("Move Divider Down", "resize_split:down,10"),
            e("Move Divider Left", "resize_split:left,10"), e("Move Divider Right", "resize_split:right,10"),
            e("Swap Pane Left", "swap_split:left"), e("Swap Pane Right", "swap_split:right"),
            e("Swap Pane Up", "swap_split:up"), e("Swap Pane Down", "swap_split:down"),
            e("Equalize Splits", "equalize_splits"), e("Zoom Split", "toggle_split_zoom"), e("Go to Pane…", "goto_pane"),
            e("Jump to Pane Needing You", "goto_attention"), e("Go Back a Pane", "focus_back:pane"),
            e("Go Forward a Pane", "focus_forward:pane"), e("Toggle Recent Pane", "focus_recent:pane"), e("Resume Conversation…", "resume_conversation"),
            e("Fork Conversation", "fork_conversation"), e("Compose Prompt…", "toggle_composer"),
            e("Prompt Queue…", "toggle_prompt_queue"),
            e("New Tab in Worktree…", "new_tab_in_worktree"), e("Toggle Dark Mode", "toggle_appearance"),
            e("Restart Shell in Pane", "restart_surface"), e("Park Pane", "park_surface"), e("Unpark Pane", "unpark_surface"),
            e("Float Pane", "float_surface"), e("Move Pane to New Tab", "move_surface_to_new_tab"),
            e("Move Pane to New Window", "move_surface_to_new_window"), e("Broadcast Input to All Panes", "toggle_broadcast_input"),
            e("Bring Back Closed Pane", "undo"), e("Close It Again", "redo"),
        ]),
        Group(title: "Text", actions: [
            e("Copy", "copy_to_clipboard"), e("Paste", "paste_from_clipboard"),
            e("Paste and Match Style", "paste_matching_style"), e("Select All", "select_all"),
            e("Attach Files…", "insert_file"), e("Attach from Photos…", "insert_photo"),
            e("Clear Screen", "clear_screen"), e("Copy Output of Last Command", "copy_command_output"),
            e("Reset Input Modes", "reset_input_modes"),
            e("Copy Mode", "toggle_copy_mode"), e("Hint Mode", "toggle_hint_mode"),
            e("Show Completions", "show_completions"),
            e("Increase Font Size", "increase_font_size:1"), e("Decrease Font Size", "decrease_font_size:1"),
            e("Reset Font Size", "reset_font_size"), e("Change Terminal Title…", "prompt_surface_title"),
            e("Terminal Read-only", "toggle_readonly"), e("Export Text As…", "write_scrollback_file:save"),
            e("Open Scrollback in Tab", "write_scrollback_file:open"),
        ]),
        Group(title: "Scrolling", actions: [
            e("Scroll to Top", "scroll_to_top"), e("Scroll to Bottom", "scroll_to_bottom"),
            e("Scroll Page Up", "scroll_page_up"), e("Scroll Page Down", "scroll_page_down"),
            e("Jump to Previous Prompt", "jump_to_prompt:-1"), e("Jump to Next Prompt", "jump_to_prompt:1"),
        ]),
        Group(title: "Find", actions: [
            e("Find…", "start_search"), e("Find Next", "navigate_search:next"), e("Find Previous", "navigate_search:previous"),
            e("Hide Find Bar", "end_search"), e("Use Selection for Find", "search_selection"),
        ]),
        Group(title: "Workspaces", actions: [
            e("New Workspace…", "new_workspace"), e("Rename Workspace…", "rename_workspace"), e("Close Workspace", "close_workspace"),
            e("Show Next Workspace", "next_workspace"), e("Show Previous Workspace", "previous_workspace"),
            e("Move Tab to Next Workspace", "move_tab_to_workspace:next"),
            e("Move Tab to Previous Workspace", "move_tab_to_workspace:previous"),
        ]),
        Group(title: "Documents and Tools", actions: [
            e("Show Markdown Source", "toggle_markdown_source"), e("Edit Document", "toggle_editor"),
            e("Git", "open_git"), e("Browser", "open_browser"), e("Browser Address Bar", "focus_address"), e("Tasks", "open_tasks"),
            e("New Canvas", "new_canvas"), e("Profiler", "open_profiler"), e("Board", "open_board"), e("Plugins", "open_plugins"),
            e("Screen", "open_screen"),
        ]),
    ]
}
