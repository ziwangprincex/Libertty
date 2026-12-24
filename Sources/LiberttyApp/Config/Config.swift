import AppKit
import LiberttyCore

/// User settings, read from `~/.config/libertty/config`: Ghostty's format,
/// `key = value` lines with `#` comments. Every key is optional; missing or
/// invalid values keep their defaults. `palette`, `keybind` and
/// `config-file` may repeat.
struct Config: Equatable {
    enum CursorStyle: String, CaseIterable { case block, bar, underline, block_hollow }
    /// Rex's Bold Text Uses Bright Colors: bold text in the theme's bright
    /// ANSI colors always, or for light or dark themes (off: never).
    enum BoldBright: String, CaseIterable { case off, always, light, dark }
    /// Rex's Closing Last Tab: close the session when its last tab closes,
    /// or keep it open with no tabs (when its program exits too).
    enum ClosingLastTab: String, CaseIterable { case close, keep }
    /// OSC 52: what a program reading the clipboard does: allow, ask once
    /// per program, or deny.
    enum ClipboardRead: String, CaseIterable { case allow, ask, deny }
    enum OptionAsAlt: String, CaseIterable { case `false`, `true`, left, right }
    enum SaveState: String, CaseIterable { case `default`, never, always }
    /// A program's link to another app (vscode:, slack:, zoommtg:…): ask
    /// first, open it, or never (Rex's Links That Open Apps).
    enum AppLinks: String, CaseIterable { case ask, allow, deny }
    /// Ghostty's `macos-hidden`: whether Libertty stays out of the Dock and ⌘-Tab.
    enum MacosHidden: String, CaseIterable { case never, always }
    enum NotifyWhen: String, CaseIterable { case never, unfocused, always }
    enum QuickPosition: String, CaseIterable { case top, bottom, left, right, center }
    /// When panes wear a header (Tern's `pane-headers`).
    enum PaneHeaders: String, CaseIterable { case never, split, always }
    /// Where the tabs are listed (Rex's Tab style): a sidebar on the left or
    /// the right, or a strip along the top or under the panes. `sidebar` is
    /// read as `left`.
    enum TabBar: String, CaseIterable {
        case left, right, top, bottom
        var inSidebar: Bool { !inStrip }
        /// In the strip of tabs, above the panes or below them.
        var inStrip: Bool { self == .top || self == .bottom }
    }
    /// Rex's Interface style: a solid window, or glass.
    enum InterfaceStyle: String, CaseIterable { case classic, glass }
    /// Ghostty's `window-theme`: follow macOS (auto, system) or force light or dark.
    enum WindowTheme: String, CaseIterable { case auto, system, light, dark }
    /// Ghostty's `window-colorspace`: which color space a terminal's colors are in.
    enum WindowColorspace: String, CaseIterable {
        case srgb
        case displayP3 = "display-p3"

        var cgColorSpace: CGColorSpace {
            CGColorSpace(name: self == .displayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
        }
    }
    /// Rex's Animation style.
    enum AnimationStyle: String, CaseIterable { case natural, snappy, off }
    /// The window's top row (the traffic lights, its buttons, the tabs
    /// when they're along the top; Rex's Toolbar behavior): always there,
    /// shown while the pointer is at the window's top edge, or hidden.
    enum ToolbarMode: String, CaseIterable { case always, hover, hidden }
    /// Where notifications show: macOS's banners, a card in Libertty's
    /// window (Rex's floating notifications), or both.
    enum NotificationStyle: String, CaseIterable { case system, window, both
        var banners: Bool { self != .window }
        var cards: Bool { self != .system }
    }
    enum AutoUpdate: String, CaseIterable { case off, check, download }
    /// Rex's pane styles: cards with room around them, or edge to edge.
    enum PaneStyle: String, CaseIterable { case comfortable, compact }
    /// Where a tab's minimized floating panes sit, each a capsule (Rex's
    /// taskbar): a corner of the split, or the middle of its top or bottom edge.
    enum MinimizedCorner: String, CaseIterable {
        case bottomRight = "bottom-right", bottomCenter = "bottom-center", bottomLeft = "bottom-left"
        case topRight = "top-right", topCenter = "top-center", topLeft = "top-left"

        var top: Bool { self == .topLeft || self == .topCenter || self == .topRight }
        /// -1 at the left edge, 0 in the middle, 1 at the right.
        var side: Int {
            switch self {
            case .topLeft, .bottomLeft: -1
            case .topCenter, .bottomCenter: 0
            case .topRight, .bottomRight: 1
            }
        }

        init(top: Bool, side: Int) {
            self = switch (top, side) {
            case (true, ..<0): .topLeft
            case (true, 0): .topCenter
            case (true, _): .topRight
            case (false, ..<0): .bottomLeft
            case (false, 0): .bottomCenter
            default: .bottomRight
            }
        }
    }

    var theme = ThemeSpec(light: "Libertty Light", dark: Theme.defaultName)
    /// `font-family` lines since the last empty one, as in Ghostty: the font,
    /// then fallbacks for characters it lacks. None: the bundled JetBrains
    /// Mono Nerd Font.
    var fontFamilies: [String] = []
    var fontFamily: String { fontFamilies.first ?? "" }
    var fontFallbacks: [String] { Array(fontFamilies.dropFirst()) }

    /// The font as Settings or the palette set it: the first `font-family`,
    /// the fallbacks after it kept (empty: the bundled font, by its name
    /// when there are fallbacks to keep after it).
    mutating func setPrimaryFont(_ family: String) {
        let rest = fontFallbacks
        if family.isEmpty, rest.isEmpty { fontFamilies = []; return }
        fontFamilies = [family.isEmpty ? FontRegistry.bundledFamily : family] + rest
    }
    /// Ghostty's `font-style` keys: which of the font's faces each kind of
    /// text uses, by style name ("Medium", "SemiBold Italic"); empty, the
    /// font's own; for bold and italic, "false" draws them as regular.
    var fontStyles = FontStyles()
    /// Ghostty's `font-feature` lines; `-calt`/`-liga` turn ligatures off.
    var fontFeatures: [String] = []
    var ligatures: Bool {
        // HarfBuzz feature syntax, as Ghostty reads it: `-calt`, `+calt`,
        // `calt`, `calt=0`, `calt off`, several per line with commas. The
        // last setting of a tag wins.
        var on = ["calt": true, "liga": true]
        for line in fontFeatures {
            for item in line.split(separator: ",") {
                var text = item.trimmingCharacters(in: .whitespaces).lowercased()
                var value = true
                if text.hasPrefix("-") { value = false; text.removeFirst() } else if text.hasPrefix("+") { text.removeFirst() }
                let parts = text.split(whereSeparator: { $0 == "=" || $0 == " " }).map(String.init)
                guard let tag = parts.first, on[tag] != nil else { continue }
                if parts.count > 1 { value = !["0", "off", "false"].contains(parts[1]) && value }
                on[tag] = value
            }
        }
        return on.values.allSatisfy { $0 }
    }
    var fontSize: Double = 13
    /// Ghostty's `adjust-cell-height`: pixels or a percentage added to the
    /// font's line height (Rex's line height), the text kept centered.
    var adjustCellHeight = MetricAdjust.none
    /// Ghostty's `adjust-cell-width`: pixels or a percentage added to the
    /// columns' width (Kero's cell width), the text's size unchanged.
    var adjustCellWidth = MetricAdjust.none
    /// Ghostty's `minimum-contrast`: text below this WCAG contrast ratio
    /// against its background is drawn white or black (1: never).
    var minimumContrast: Double = 1
    var background: RGB?
    var foreground: RGB?
    var cursorColor: RGB?
    var cursorText: RGB?
    var selectionBackground: RGB?
    var selectionForeground: RGB?
    var palette: [Int: RGB] = [:]
    /// Ghostty's `palette-generate` / `palette-harmonious`: colors 16–255
    /// made from the theme's own (see `Theme.generatedPalette256`). Nil: as
    /// the theme file says (off unless it says so).
    var paletteGenerate: Bool?
    var paletteHarmonious: Bool?
    /// Text a program colors itself (24-bit RGB, or palette entries 16–255)
    /// is drawn in the nearest of the theme's colors (Rex's Force Theme Palette).
    var forceThemePalette = false
    /// Ghostty's `window-colorspace`: the terminal's colors as sRGB values
    /// (default) or as Display P3's, which are more saturated on a wide-gamut screen.
    var windowColorspace = WindowColorspace.srgb
    var cursorStyle = CursorStyle.block
    var backgroundOpacity: Double = 1
    var backgroundBlur = true
    var windowPaddingX: Double = 10
    var windowPaddingY: Double = 6
    /// Ghostty's `window-padding-color`: background, extend or extend-always.
    var windowPaddingColor = TerminalRenderer.PaddingColor.background
    var windowColumns = 100
    var windowRows = 30
    var unfocusedSplitOpacity: Double = 0.65
    var paneHeaders = PaneHeaders.always
    /// Rex's Autobalance splits: the panes even out after every split, close and move.
    var splitAutobalance = false
    var floatingMinimizedCorner = MinimizedCorner.bottomRight
    var paneStyle = PaneStyle.comfortable
    /// Rex's Use glass for panes: the terminals let the desktop through,
    /// blurred, while the frame around them stays solid.
    var paneGlass = false
    /// `system`, `theme` (Rex's Use theme accent) or a color.
    var accentColor = "system"
    /// Rex's Use color for tab icons: each program's glyph in its color.
    var tabIconColor = false
    var tabBar = TabBar.left
    /// Rex's Fill available space: the tabs along the top share its width.
    var tabFill = false
    /// Rex's Show tab icons: how many of a tab's programs it shows, 0–5.
    var tabIcons = 3
    /// Unset: `pane-glass` decides (older configs); set, it wins over it.
    var interfaceStyleSet: InterfaceStyle?
    var interfaceStyle: InterfaceStyle { interfaceStyleSet ?? (paneGlass ? .glass : .classic) }
    /// Rex's Tint with theme: glass takes the theme's color.
    var interfaceTint = true
    var windowTheme = WindowTheme.auto
    /// Rex's Fade inactive panes (by `unfocused-split-opacity`).
    var inactivePaneFade = true
    var animation = AnimationStyle.natural
    /// Ghostty's `scrollback-limit`: bytes of history per terminal.
    var scrollbackLimit = 10_000_000
    var optionAsAlt = OptionAsAlt.false
    var copyOnSelect = false
    var confirmClose = true
    var command = ""  // empty: the login shell
    /// `inherit` (the focused pane's directory), `home`, or a path.
    var workingDirectory = "inherit"
    /// Brings Libertty forward from any app (opening a window if there is none),
    /// or hides it when it is in front. Empty for none, as in Tern: the
    /// obvious keys (⌃`, ⌥Space) belong to editors and launchers.
    var globalHotkey = ""
    /// Opens a new window from any app. ⌃⌥T is the "open a terminal" key on
    /// Linux desktops and unused by macOS.
    var globalNewWindowHotkey = "ctrl+alt+t"
    /// Keep running without windows (so the global hotkeys still work), as
    /// macOS terminals do.
    var quitAfterLastWindowClosed = false
    /// Ghostty's `initial-window`: open windows at launch (false: only the
    /// Dock, the menu bar or a hotkey brings them — Rex's Show Window on Launch).
    var initialWindow = true
    /// Ghostty's `macos-hidden = always`: no Dock icon and nothing in ⌘-Tab;
    /// the menu bar's icon shows instead, whatever `menu-bar-icon` says.
    var macosHidden = MacosHidden.never
    /// Whether the menu bar shows Libertty's icon: asked for, or the only
    /// way to it left with the Dock's gone (`macos-hidden`).
    var showsMenuBarIcon: Bool { menuBarIcon || macosHidden == .always }
    /// `keybind` lines in file order, applied over the defaults.
    var keybinds: [String] = []
    /// New windows show the sidebar (tabs and files) / the inspector.
    var windowSidebar = true
    var windowInspector = false
    var sidebarShowHiddenFiles = true
    var sidebarFiles = false
    /// Markdown files open rendered (Tern's markdown_rendered); off shows the source.
    var markdownRendered = true
    /// Text files open in the editor (CodeMirror 6); false shows them as pages.
    var editSourceFiles = true
    /// The editor's keys: `default` (macOS) or `vim`.
    var editorKeymap = "default"
    /// What the browser's bar searches with: `%s` is the words typed.
    var browserSearch = "https://duckduckgo.com/?q=%s"
    /// The notebook block's `jupyter` (empty: the login shell's).
    var jupyter = ""
    /// `libertty +browser` may read and act in pages (text, eval, click…).
    var browserAutomation = false
    /// `libertty` commands may drive Libertty (split, focus, type into
    /// sessions…); false leaves them reading only (RemoteControlPolicy).
    var remoteControl = true
    /// Programs may draw native UI in their output (OSC 7502, SurfaceProtocol).
    var surfaces = true
    /// Which lenses finished commands may offer (CommandLenses); empty: none.
    var commandLenses = Set(CommandLenses.Kind.allCases)
    /// Ghostty's `window-vsync`. Off: frames go to the screen as soon as
    /// they're drawn (full screen always syncs). On: never tears, but types
    /// up to two frames later.
    var windowVsync = false
    /// Shells live in liberttyd: quitting (or a crash, or an update) keeps them
    /// running, and the next launch shows them again.
    var sessionPersistence = true
    /// Ghostty's `window-save-state`: reopen last time's windows at launch.
    var windowSaveState = SaveState.default
    /// OSC 9 / OSC 777 notifications, and programs (OSC 7501) that need you.
    var desktopNotifications = true
    /// Ghostty's notify-on-command-finish(-after): long commands that end
    /// while you're elsewhere tell you so.
    var notifyOnCommandFinish = NotifyWhen.unfocused
    var notifyOnCommandFinishAfter: Double = 10
    /// Each way a program's state (OSC 7501) gets your attention follows the
    /// states its setting names, apart from the others (after Rex): the
    /// tab's mark, notifications (with the pane's lit edge), the Dock badge,
    /// a sound.
    var programStatusIndicator = Set(ProgramStatusStore.State.allCases)
    var programStatusNotify: Set<ProgramStatusStore.State> = [.blocked, .done, .error]
    var programStatusDockBadge: Set<ProgramStatusStore.State> = [.blocked]
    /// A state's sound, by name ("" for the alert sound).
    var programStatusSound: [ProgramStatusStore.State: String] = [:]
    /// How loud those sounds play, 0 to 1 (Rex's Activity sound volume).
    var programStatusSoundVolume: Double = 1
    /// Notifications as macOS's banners, as cards in the window, or both;
    /// where in the window the cards show.
    var notificationStyle = NotificationStyle.system
    var notificationPosition = MinimizedCorner.topRight
    /// Agents set up by `libertty +agent-setup` are asked to name their
    /// session after their task (Rex's "Let agents name sessions").
    var agentSessionNames = true
    /// Coding agents' states told from what their screens show (herdr's
    /// rules, AgentScreen), for agents that report none themselves.
    var agentScreenStatus = true
    /// Kero's Keep computer awake: hold off idle sleep never, always, or
    /// while a coding agent in a pane works (the display still sleeps).
    var keepAwake = KeepAwake.Mode.never
    /// A pane whose liberttyd session was lost (a reboot) while Claude Code or
    /// Codex ran in it picks the conversation up again (Conversations).
    var resumeAgents = true
    /// Where New Tab in Worktree… puts worktrees: relative to the repository,
    /// or a path of its own; empty is .libertty/worktrees inside it.
    var worktreeDir = ""
    /// What a new worktree's branch starts from: the default branch, or the
    /// focused pane's current one.
    var worktreeBase = "default"
    /// Panes say their repository's branch and changes (headers, sidebar rows):
    /// Libertty runs git in the folders panes are in.
    var gitStatus = true
    /// The sidebar's tab rows: a second line (what the program reports, else
    /// its branch and changes, else its folder), or compact: one line.
    var sidebarRows = "comfortable"
    /// The size of the tabs' names in the sidebar, in points (Rex's Sidebar
    /// text size); what goes with them, and the rows, follow it.
    var sidebarFontSize: Double = 13.5
    /// The window's top row: always, while the pointer is at the top, or hidden.
    var toolbar = ToolbarMode.always
    /// The sidebar's tabs in groups (Kero's): none, under their projects, or
    /// under their machines — with the sessions there not open here.
    var sidebarGroup = SidebarGrouping.none
    /// Libertty in the menu bar (Kero's tray): what waits for you, the Quick
    /// Terminal, Keep Mac Awake, Settings.
    var menuBarIcon = false
    /// The interface's language: auto (as macOS uses), en, zh-Hans (L10n).
    var language = "auto"
    /// Diffs (+diff's pages, the Git block): side by side once wide (auto),
    /// or always unified, or always side by side.
    var diffLayout = "auto"
    /// Ghostty's `cursor-style-blink`: nil blinks by default (and lets DEC
    /// mode 12 decide), true/false fix the default; programs can still change it.
    var cursorStyleBlink: Bool?
    /// Ghostty's `undo-timeout`: how long a closed pane, tab or window can
    /// be brought back with ⌘Z (its programs keep running meanwhile); 0 ends them at once.
    var undoTimeout: Double = 5
    /// Ghostty's `wait-after-command`: a pane stays when its program ends,
    /// until a key is pressed in it.
    var waitAfterCommand = false
    /// Ghostty's `focus-follows-mouse`: the pane under the pointer gets the keyboard.
    var focusFollowsMouse = false
    /// Ghostty's `cursor-click-to-move`: a click in the command being typed
    /// puts the shell's cursor there (arrow keys, at an OSC 133 prompt).
    var cursorClickToMove = true
    /// After a sequence's first key, what can follow is listed (which-key).
    var keySequenceHints = true
    /// Ghostty's `abnormal-command-exit-runtime` (ms): a program that fails
    /// sooner than this keeps its pane, so its error can be read (Rex too).
    var abnormalCommandExitRuntime = 250
    /// Libertty ▸ Web Access: off, local (this Mac only) or network.
    var webAccess = "off"
    var webAccessPort = 7682
    /// Whether a browser may type, or only watch.
    var webAccessInput = true
    /// Ghostty's `mouse-hide-while-typing`.
    var mouseHideWhileTyping = false
    /// Autocomplete's ghost text at the shell's prompt (fish's suggestions):
    /// the likeliest line from your history, dimmed after the cursor.
    var autocomplete = true
    /// Remember the commands your shells run, for autocomplete.
    var autocompleteHistory = true
    /// The keys that take a suggestion whole, and one word of it (only while
    /// one shows; otherwise they're the program's as ever).
    var autocompleteAccept = [Trigger("arrow_right")!, Trigger("end")!, Trigger("ctrl+f")!]
    var autocompleteAcceptWord = [Trigger("alt+arrow_right")!]
    /// Trackpad scrolling moves the content by points, not whole rows.
    var scrollSmooth = true
    /// ⌃ and the wheel over a pane change the text's size, as increase_font_size does.
    var ctrlScrollZoom = true
    /// Trackpad gestures over a terminal: pinch to zoom a pane, swipe for the sidebar (Rex's).
    var trackpadGestures = true
    var sidebarSwipe = TrackpadGestures.SidebarSwipe.option
    /// A border round the focused pane of a split (Rex's active pane highlight).
    var activeBorder = false
    /// accent, text, or a color.
    var activeBorderColor = "accent"
    var activeBorderOpacity: Double = 0.8
    var activeBorderAnimation = "move"
    /// A downloaded update: ask before restarting into it, or restart when idle.
    var autoUpdateRestart = "ask"
    /// Draw the font with a heavier stroke (Ghostty's font-thicken).
    var fontThicken = false
    var fontThickenStrength = 255
    /// A short fading trail behind the cursor as it moves.
    var cursorTrail = false
    /// The selected cursor shader, remembered when effects are off.
    var cursorTrailStyle = TerminalRenderer.TrailStyle.fade
    /// Milliseconds between the cursor's blinks, on and off (Rex's blink speed).
    var cursorBlinkInterval = 600
    enum BlinkSpeed: String, CaseIterable {
        case program, off, slow, normal, fast, custom
        var title: String { self == .program ? "As programs ask" : rawValue.capitalized }
    }
    var cursorBlinkSpeed = BlinkSpeed.program
    var effectiveBlinkInterval: Int {
        switch cursorBlinkSpeed {
        case .slow: 1000
        case .normal: 600
        case .fast: 350
        case .program, .off, .custom: cursorBlinkInterval
        }
    }
    var defaultCursorBlinks: Bool {
        cursorBlinkSpeed == .program ? cursorStyleBlink ?? true : cursorBlinkSpeed != .off
    }
    /// `cursor-style` whatever shape a program asks for (DECSCUSR) — Rex's Force Cursor Style.
    var cursorStyleForce = false
    /// Rex's Cursor Thickness: 0.5 to 3 pixels — a bar or underline cursor's
    /// width, and a block's edge (a hollow block's too).
    var cursorThickness: Double = 1.5
    /// Rex's Rounded Cursor: round the cursor's corners.
    var cursorRounded = false
    /// Rex's Smooth Cursor Movement: glide the cursor between cells instead
    /// of jumping. Off while Reduce Motion is on.
    var cursorSmooth = false
    /// Rex's Bold Text Uses Bright Colors: bold text in the theme's bright
    /// ANSI colors always, or for light or dark themes.
    var boldBright = BoldBright.off
    /// Rex's Closing Last Tab: close the session (its window) when its last
    /// tab closes, or keep it open with no tabs.
    var closingLastTab = ClosingLastTab.close
    /// Rex's Open at Login: start Libertty when you log in to this Mac.
    var openAtLogin = false
    /// The selection drawn with rounded corners, its steps' inner corners too (Rex's).
    var selectionRoundCorners = true
    /// A light sweeps across the selection as it's copied (Rex's Play Animation on Copy).
    var copyShine = true
    /// Ghostty's `bell-features`: system (the macOS alert sound), attention
    /// (bounce the Dock icon), title (🔔 in the tab title), border (flash the pane).
    var bellFeatures: Set<String> = ["attention", "title"]
    /// Ghostty's `scrollbar`: system (an overlay scroller while scrolling) or never.
    var scrollbar = "system"
    /// Ghostty's `auto-update`: look for a new version daily and offer it
    /// (check), fetch it in the background too (download), or never (off).
    var autoUpdate = AutoUpdate.check
    /// Which releases updates come from: stable ones, or betas too. Empty:
    /// beta for a beta build (it keeps getting betas), else stable.
    var autoUpdateChannel = ""
    /// Ghostty's quick terminal: a terminal that drops down from a screen edge.
    var quickTerminalPosition = QuickPosition.top
    /// Share of the screen it covers (height for top/bottom, width for left/right).
    var quickTerminalSize: Double = 0.45
    /// Put it away when another window or app takes focus.
    var quickTerminalAutohide = true
    /// Shorthand for keybind = global:KEY=toggle_quick_terminal.
    var quickTerminalHotkey = ""
    /// Ghostty's `term`: what TERM shells get. xterm-ghostty uses the
    /// terminfo Libertty ships; programs then know about undercurl, sync output…
    var term = "xterm-ghostty"
    /// With xterm-ghostty, ssh gets TERM=xterm-256color, which every host knows.
    var sshEnv = true
    /// Ghostty's `ssh-terminfo` (a shell-integration feature there): install
    /// xterm-ghostty's terminfo on a host the first time you ssh to it.
    var sshTerminfo = false
    /// Which agent ssh asks for keys when Libertty connects to a host:
    /// `system` (ssh's own choice), an agent by name (`1password`,
    /// `secretive`, `bitwarden`, `yubikey`, `gpg`), `custom` with
    /// `ssh-agent-socket`, or a socket path. An `IdentityAgent` in
    /// ~/.ssh/config for that host comes first either way.
    var sshAgent = "system"
    /// The socket of the agent `ssh-agent = custom` means.
    var sshAgentSocket = ""
    /// The proxy Libertty's ssh connections go through: socks5://host:port
    /// or http://[user:pass@]host:port (empty: none).
    var sshProxy = ""
    /// OSC 52: programs (vim over ssh, tmux) setting / reading the clipboard.
    var clipboardWrite = true
    var clipboardRead = ClipboardRead.deny
    var appLinks = AppLinks.ask
    /// Secure Keyboard Entry by itself while the pane with the keyboard reads
    /// a password (Otty's Auto Secure Input).
    var secureInputOnPassword = true

    /// The effective key table, including the global-hotkey shorthands:
    /// after the last `keybind = clear`, which clears keybind lines, not
    /// settings of their own (Settings shows them set), and before the
    /// lines after it, which can still unbind their keys.
    /// OSC 7577 (Program Resume): let programs in panes say how to start
    /// again after a restart. Off: no token is given and no report is read.
    /// On: reports are recorded; a record is only ever run for a program
    /// named in `program-resume-trust`.
    var programResume = false
    /// The programs whose recorded command a restored pane may run without
    /// asking: each is an argv[0] exactly as the program reports it — a bare
    /// command name, or an absolute path.
    var programResumeTrust: [String] = []
    var keybindTable: Keybinds {
        var entries = keybinds
        let at = (entries.lastIndex { $0.trimmingCharacters(in: .whitespaces) == "clear" }).map { $0 + 1 } ?? 0
        if !globalNewWindowHotkey.isEmpty { entries.insert("global:\(globalNewWindowHotkey)=new_window", at: at) }
        if !globalHotkey.isEmpty { entries.insert("global:\(globalHotkey)=toggle_visibility", at: at) }
        if !quickTerminalHotkey.isEmpty { entries.insert("global:\(quickTerminalHotkey)=toggle_quick_terminal", at: at) }
        return Keybinds(entries: entries)
    }

    /// The theme for the current system appearance, with this config's color
    /// overrides applied.
    var resolvedTheme: Theme { resolvedTheme(dark: SystemAppearance.isDark) }

    func resolvedTheme(dark: Bool) -> Theme {
        var t = Theme.named(theme.name(dark: dark))
        if let background { t.background = background }
        if let foreground { t.foreground = foreground }
        if let cursorColor { t.cursor = cursorColor }
        if let cursorText { t.cursorText = cursorText }
        if let selectionBackground { t.selection = selectionBackground }
        if let selectionForeground { t.selectionForeground = selectionForeground }
        if let paletteGenerate { t.paletteGenerate = paletteGenerate }
        if let paletteHarmonious { t.paletteHarmonious = paletteHarmonious }
        for (i, c) in palette { if i < 16 { t.ansi[i] = c } else { t.extendedPalette[i] = c } }
        return t
    }

    /// The accent `accent-color` asks for with this theme; nil for the system's.
    func accent(with theme: Theme) -> RGB? {
        switch accentColor {
        case "system": nil
        case "theme": Accent.of(theme)
        default: RGB(string: accentColor)
        }
    }

    /// How opaque the terminals' own background is: `background-opacity`,
    /// or with glass panes at most 0.7 (they're glass whatever the window).
    /// Glass terminals are Rex's 70%, whatever background-opacity says
    /// (at 0 a pane would vanish into the glass); classic ones follow it.
    var paneOpacity: Double { glass ? 0.7 : backgroundOpacity }
    /// Glass panes: `interface-style = glass`, or the older `pane-glass`.
    var glass: Bool { interfaceStyle == .glass }

    /// A terminal's color (the theme's background, say) as AppKit draws it
    /// beside or over the pane: in `window-colorspace`, as the pane draws it.
    func terminalColor(_ c: RGB, alpha: CGFloat = 1) -> NSColor {
        switch windowColorspace {
        case .srgb: c.nsColor.withAlphaComponent(alpha)
        case .displayP3: NSColor(displayP3Red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: alpha)
        }
    }

    var padding: NSEdgeInsets {
        NSEdgeInsets(top: windowPaddingY, left: windowPaddingX, bottom: windowPaddingY + 2, right: windowPaddingX)
    }

    // MARK: Keys

    static let repeatable: Set<String> = ["palette", "keybind", "config-file", "font-feature", "font-family",
                                          "program-resume-trust"]

    /// Every key, in documentation order, with its help text.
    static let documentation: [(key: String, doc: String)] = [
        ("theme", "A theme name (libertty +list-themes), or light:NAME,dark:NAME to follow the system appearance."),
        ("font-family", "A monospaced font family (libertty +list-fonts). Repeatable, as in Ghostty: the first is the font, the ones after it fallbacks for characters it lacks; an empty one starts over. None: the bundled JetBrainsMono Nerd Font."),
        ("font-style", "As in Ghostty: the face of the font for ordinary text, by its style name (Light, Medium, SemiBold…; libertty +list-fonts --styles). Empty: the font's regular."),
        ("font-style-bold", "The face for bold text, by its style name (SemiBold, ExtraBold…); false draws bold text in the regular face. Empty: the font's own bold."),
        ("font-style-italic", "The face for italic text, by its style name (Light Italic…); false draws italic text upright. Empty: the font's own italic."),
        ("font-style-bold-italic", "The face for bold italic text, by its style name; false draws it in the regular face. Empty: the font's own."),
        ("font-synthetic-style", "As in Ghostty: draw bold, italic and bold italic text faux (stroked heavier, slanted) when the font has no face of its own for them. true (default) or false for all three, or a comma-separated list of changes: no-bold, no-italic, no-bold-italic (bold italic is its own: no-bold leaves it). Off, such text is drawn in the regular face."),
        ("font-feature", "As in Ghostty: -calt (or -liga) turns programming ligatures (-> != ===) off. Repeatable."),
        ("font-size", "Points, 6–72."),
        ("adjust-cell-height", "Make the line height taller or shorter, as in Ghostty: a number of pixels (2, -1) or a percentage (20%) added to the font's own; the text stays centered, and box drawing and powerline glyphs follow the cell."),
        ("adjust-cell-width", "Make the columns wider or narrower, as in Ghostty: a number of pixels (1, -1) or a percentage (3%) added to the font's own; the text keeps its size, at the left of each cell. Cells take whole pixels, so small steps can look uneven."),
        ("minimum-contrast", "The least contrast text may have against its background, as in Ghostty: a WCAG ratio from 1 (anything, default) to 21; text below it is drawn white or black. 1.1 keeps text from vanishing, 3 or more keeps it easy to read. Not box drawing, powerline glyphs or emoji."),
        ("background", "Override the theme's background (#rrggbb)."),
        ("foreground", "Override the theme's text color."),
        ("cursor-color", "Override the theme's cursor color."),
        ("cursor-text", "Override the theme's color for the text under a block cursor (default: the background)."),
        ("selection-background", "Override the theme's selection color."),
        ("selection-foreground", "Override the theme's color for selected text (default: the text keeps its own)."),
        ("palette", "Override one palette entry: palette = N=#rrggbb, N in 0–255. Repeatable."),
        ("palette-generate", "Make the 256-color palette's colors 16–255 from the theme's own (as in Ghostty): its cube blends the background, the six base hues and the foreground, its grays run from the background to the foreground. Entries set with palette stay as set. Unset: as the theme says, else off (some programs expect xterm's fixed colors)."),
        ("force-theme-palette", "Draw text a program colors itself — 24-bit colors and palette entries 16–255 — in the nearest of the theme's 16 colors and its text color (nearest as the eye sees it, in OKLab), so every program's output keeps to the theme. Backgrounds and the theme's own 16 colors stay as they are. Off by default."),
        ("palette-harmonious", "With palette-generate, keep a light theme's cube in its own order (background to foreground) instead of dark to light, as in Ghostty. Unset: as the theme says."),
        ("cursor-style", "block, bar, underline or block_hollow. Programs may still change it."),
        ("background-opacity", "0.1–1. Below 1 the window is translucent."),
        ("background-blur", "Blur what shows through a translucent window."),
        ("window-padding-x", "Points between the window's sides and the text."),
        ("window-padding-y", "Points above and below the text."),
        ("window-padding-color", "The padding's color: background, or extend (the edge cells' colors carried out to the pane's edges; not above or below a prompt, a row with default-colored cells or powerline glyphs, except in full-screen programs), or extend-always."),
        ("window-columns", "Width of new windows, in cells."),
        ("window-rows", "Height of new windows, in cells."),
        ("unfocused-split-opacity", "Opacity of the panes you're not typing in, 0.3–1."),
        ("inactive-pane-fade", "Fade the panes you're not typing in, to unfocused-split-opacity (Rex's Fade inactive panes)."),
        ("animation", "natural (default), snappy (shorter) or off (Rex's Animation style): the interface's motion. macOS's Reduce Motion turns it off too."),
        ("tab-bar", "left, right, top or bottom (Rex's Tab style): list the tabs in a sidebar on the left or the right, or in a strip along the top of the window or under its panes (the sidebar then shows the files, if sidebar-files). sidebar is read as left."),
        ("tab-fill", "With tab-bar = top or bottom, the tabs share their strip's whole width (Rex's Fill available space)."),
        ("tab-icons", "How many of a tab's programs show as icons on it, 0–5 (Rex's Show tab icons). Default 3."),
        ("pane-headers", "never, split or always: when a pane shows a header with its program, folder and size, and buttons to float, zoom and close it."),
        ("split-autobalance", "Even out the panes after every split, close and move (Rex's Autobalance splits): three side by side get a third each."),
        ("floating-minimized-corner", "Where a tab's minimized floating panes sit, each a small capsule with its program and what it's doing (a click brings it back): bottom-right (default), bottom-center, bottom-left, top-right, top-center or top-left. Dragging the capsules elsewhere sets it."),
        ("pane-style", "comfortable (cards with room around them, default) or compact (panes edge to edge with a hairline between them, square, out to the window's edges), as Rex's pane styles."),
        ("interface-style", "classic (a solid window, default) or glass (Rex's Interface style): the desktop shows through the window and the terminals, blurred, as much as in Rex (the terminals at 70%; background-opacity is for classic)."),
        ("interface-tint", "With interface-style = glass, tint the glass with the theme's color (Rex's Tint with theme); false leaves macOS's own."),
        ("pane-glass", "true is interface-style = glass, unless interface-style is set (kept for older configs)."),
        ("window-colorspace", "As in Ghostty: srgb (default) or display-p3, the color space the terminal's colors are read in — the theme's and those programs ask for. On a wide-gamut display (every recent Mac's), display-p3 shows the same values more saturated."),
        ("window-theme", "auto or system (follow macOS, default), light or dark: the window's appearance, and which half of theme = light:…,dark:… is used (Rex's Color scheme, Ghostty's window-theme)."),
        ("accent-color", "The interface's accent (the focused pane's line, selections, rings): system (default), theme (the theme's cursor color when it's a color, else its blue; Rex's Use theme accent) or #rrggbb."),
        ("tab-icon-color", "Draw each program's glyph on the tabs in its color (Rex's Use color for tab icons); off, they're all the label's gray."),
        ("scrollback-limit", "Bytes of scrollback per terminal, as in Ghostty (10000000 ≈ 10 MB, about 10 000 lines of 120 columns; idle history is compressed). Values under 100000 are taken as lines."),
        ("macos-option-as-alt", "false, true, left or right: which Option keys act as Alt (Meta) instead of typing characters."),
        ("copy-on-select", "Copy text to the clipboard as soon as it is selected."),
        ("confirm-close", "Ask before closing a pane or window with a running program."),
        ("command", "Run this instead of your login shell (through /bin/sh -c)."),
        ("working-directory", "Where new panes start: inherit (the focused pane's directory), home, or a path."),
        ("keybind", "TRIGGER=ACTION, e.g. cmd+d=new_split:right, ctrl+shift+c=copy_to_clipboard, cmd+k=unbind. "
            + "Prefix global: to make it work from any app. `clear` drops the defaults. Repeatable. "
            + "KEY>KEY=ACTION is a sequence, keys pressed one after another (a prefix key, as tmux has): "
            + "ctrl+b>v=new_split:right; ctrl+b>ctrl+b=text:\\x02 still sends the prefix itself. Nothing times out; "
            + "a key that isn't part of the sequence sends the keys so far to the program. In terminal panes. "
            + "Key modes: MODE/KEY=ACTION binds a key in the named mode (a mode exists as soon as a key is bound in it), "
            + "KEY=enter_mode:MODE turns it on (enter_mode:MODE:once: off again after one of its keys has acted), "
            + "exit_mode and exit_all_modes turn it off, and Escape leaves the innermost mode unless the mode binds it. "
            + "A mode's keys are looked up before the others, innermost mode first; a key no mode binds does what it does "
            + "outside the mode, unless mode:MODE=exclusive says the mode ignores every key it doesn't bind. "
            + "MODE/KEY=unbind removes a key from a mode and blocks it there; mode:MODE=unbind removes the mode. "
            + "See libertty +list-keybinds and libertty +list-actions."),
        ("global-hotkey", "Show or hide Libertty from any app (shorthand for keybind = global:KEY=toggle_visibility)."),
        ("global-new-window-hotkey", "Open a new window from any app (shorthand for keybind = global:KEY=new_window)."),
        ("quit-after-last-window-closed", "Quit when the last window closes, instead of staying ready in the background."),
        ("initial-window", "Open windows when Libertty starts (as in Ghostty). false: it starts in the background, its sessions kept running in liberttyd; the Dock icon, the menu bar's Open Libertty, a global hotkey or File ▸ New Window brings last time's windows back (window-save-state), else a new one."),
        ("macos-hidden", "never (default) or always (as in Ghostty): always keeps Libertty out of the Dock and ⌘-Tab, and its icon shows in the menu bar instead, whatever menu-bar-icon says — its menu is the way back to the windows. Its windows, menus and shortcuts work as usual while it's in front."),
        ("window-sidebar", "Show the sidebar (tabs, and files of the focused pane's directory) in new windows."),
        ("window-inspector", "Show the inspector (directory, git, processes, ports) in new windows."),
        ("sidebar-show-hidden-files", "List dotfiles in the sidebar's file tree."),
        ("sidebar-files", "Show the file tree in the sidebar (the chevron on its header toggles this)."),
        ("window-vsync", "Wait for the display's refresh before showing a frame. false (default) cuts typing latency a lot (median 8.5 ms vs 30 ms at 120 Hz); full screen always syncs."),
        ("edit-source-files", "Open text and source files in the editor (⌘S saves); false shows them read-only. Markdown opens rendered either way; its source is the editor."),
        ("editor-keymap", "default or vim: the editor's keys."),
        ("browser-search", "The browser's search, %s standing for the words typed (default DuckDuckGo)."),
        ("jupyter", "The jupyter command notebooks run their cells with (default: the one on your login shell's PATH)."),
        ("browser-automation", "Let libertty +browser read and act in the browser's pages (snapshot, text, click, type, wait, eval, screenshot, cookies…) — for scripts and agents. Off by default: a page may be one you're signed in to."),
        ("remote-control", "Let libertty commands (scripts, coding agents) drive Libertty: +tab, +zoom, +split, +focus, +move-pane, +do, +api writes, +action, +new-window, +send, +send-key, +prompt, +pick, +input, +new-session, +kill-session, +resume, +daemon stop and restart, +set, +unset, +import-ghostty, and AppleScript's commands. false: they may still read (+list-sessions, +capture, +wait, +events) and name their own session. It keeps well-behaved tools out; it's no sandbox. Set it in Settings or here: +set doesn't change it."),
        ("markdown-rendered", "Show Markdown files rendered; false shows their source (View ▸ Show Markdown Source toggles one)."),
        ("surfaces", "Let programs draw native panels in their output or over their pane (OSC 7502, Libertty's surface protocol: docs/surface-protocol.md) — buttons, lists, tables, progress, forms — and hear what you click. Each says which program drew it. false: the sequence does nothing, as in a terminal without it."),
        ("command-lenses", "Offer a list view of what finished commands printed, on their command line: git-status (files to open, diff, stage), diagnostics (compiler errors and warnings: swift, cargo, tsc, go, clang, make), search (rg, grep -n, git grep). true (all), false, or some of them: git-status,diagnostics."),
        ("session-persistence", "Keep shells and programs running in liberttyd when Libertty quits (or crashes, or updates); the next launch shows them again. Closing a pane or window still ends it. Takes effect at the next launch."),
        ("desktop-notifications", "Show notifications programs ask for (OSC 9, OSC 777), and when a program reports it needs you (OSC 7501: approval, a question, sign-in) or finished, while you're elsewhere."),
        ("notify-on-command-finish", "never, unfocused or always: notify when a command that ran at least notify-on-command-finish-after ends (needs shell integration)."),
        ("notify-on-command-finish-after", "How long a command must run to be notified about: seconds, or with a unit (30s, 2m)."),
        ("notification-style", "Where notifications show: system (default; macOS's banners), window (a card in Libertty's window in front, at notification-position; it stays while Libertty is in the background and goes a few seconds after you're back) or both. A card's click goes to its pane, as a banner's does."),
        ("notification-position", "Where in the window notification cards show: top-right (default), top-center, top-left, bottom-right, bottom-center or bottom-left."),
        ("program-status-indicator", "Which program states (OSC 7501) a tab and the window's subtitle show, comma-separated from idle, working, blocked (waiting for you), done and error; all (default) or none."),
        ("program-status-notify", "Which program states notify you while you're elsewhere (with desktop-notifications) and light the pane's edge. Default blocked,done,error."),
        ("program-status-dock-badge", "Which program states the Dock icon's badge counts. Default blocked."),
        ("agent-session-names", "Ask coding agents to name their session after their task (libertty +agent-setup installs what asks them); the tab shows the name."),
        ("agent-screen-status", "Tell what coding agents (Codex, Gemini, OpenCode, Amp, Cursor, Qwen…) are doing from what their screens show — working, waiting for you, done — when they don't report it themselves (Claude Code with libertty +agent-setup does)."),
        ("keep-awake", "Keep the Mac from going to sleep: never (default), always, or agents (while a coding agent in a pane is working). The display still sleeps."),
        ("resume-agents", "When a pane comes back without its program (liberttyd ended, as at a reboot) and Claude Code or Codex was running in it, resume the conversation in a new shell there (needs libertty +agent-setup)."),
        ("worktree-dir", "Where New Tab in Worktree… (and +new-session --worktree) makes worktrees: a folder relative to the repository, or a path; empty (default) is .libertty/worktrees inside it, which git is told to ignore through .git/info/exclude."),
        ("worktree-base", "What a new worktree's branch starts from: default (the repository's default branch, as a pull request is made against) or current (the branch of the pane you're in)."),
        ("git-status", "Show each pane's git branch and the lines its changes add and remove (in pane headers and sidebar rows); false stops Libertty running git for them."),
        ("sidebar-rows", "comfortable (default): each tab's row has a second line, what its program reports (OSC 7501), else its branch and changes, else its folder; compact: one line."),
        ("sidebar-font-size", "The size of the tabs' names in the sidebar, in points, 10 to 20 (default 13.5); their second lines, group headers and rows grow and shrink with it."),
        ("toolbar", "The window's top row — the traffic lights, its buttons, and the tabs while they're along the top: always (default), hover (hidden; the pointer at the window's top edge shows it over the panes) or hidden (reveal_toolbar shows it for a moment). Hidden, the panes and the sidebar take its room."),
        ("sidebar-group", "Group the sidebar's tabs: none (default, one list), project (under the git repository each tab's folder is in — a worktree with its repository — else the folder; a host's tabs under host · folder) or host (under the machine each runs on: this Mac, a window's host, a host an ssh in a pane went to). Grouped, the sidebar also lists the sessions this Mac's liberttyd and those of the hosts a window here is on keep that no window shows; a click shows one in a tab. A header's chevron folds its group, its + opens a tab there."),
        ("menu-bar-icon", "Show Libertty in the menu bar: the icon fills (with a count) while programs wait for you; its menu goes to them, drops the Quick Terminal down, keeps the Mac awake, opens Settings."),
        ("language", "The interface's language: auto (default, as macOS uses), en (English) or zh-Hans (简体中文): menus, the command palette, Settings and the sidebar. Takes effect when Libertty restarts."),
        ("diff-layout", "How diffs lay out, in +diff's pages and the Git block: auto (default: side by side once there's room, else unified), unified or split (side by side)."),
        ("program-status-sound", "Which program states play a sound as they begin while you're elsewhere: e.g. blocked:Ping,error:Basso,done — a state alone plays the alert sound; the names are macOS's sounds (System Settings ▸ Sound). A state with a sound here doesn't also sound its notification. Default none."),
        ("program-status-sound-volume", "How loud program-status-sound's sounds play: 0 to 1, or a percentage like 40% (default 1, the volume macOS plays them at)."),
        ("cursor-style-blink", "Whether the cursor blinks by default: empty (blinks, and programs may turn it off with DEC mode 12), true or false. Programs can still change it (DECSCUSR)."),
        ("focus-follows-mouse", "Give the keyboard to the pane under the pointer, without a click (as in Ghostty): from one terminal pane to another of the window in front."),
        ("cursor-click-to-move", "A click in the command you're typing moves the shell's cursor there (as in Ghostty): Libertty presses ← or → for you. Needs shell integration (OSC 133); not while a program has the mouse."),
        ("key-sequence-hints", "After the first key of a key sequence (keybind = ctrl+b>v=…), list the keys that can follow and what each does, at the pane's corner."),
        ("wait-after-command", "Keep a pane open when its program ends, until a key is pressed in it (as in Ghostty). Off: only a program that fails at once keeps it (abnormal-command-exit-runtime)."),
        ("abnormal-command-exit-runtime", "Milliseconds: a program that fails (exits non-zero) sooner keeps its pane open with its error, until a key is pressed in it. 0 turns that off. Default 250."),
        ("undo-timeout", "How long Edit ▸ Undo (⌘Z) can bring back a closed pane, tab or window, programs still running: seconds or e.g. 30s; 0 ends them on close."),
        ("web-access", "Show this Mac's panes in a browser (Libertty ▸ Web Access…): off, local (this Mac only; reach it through ssh -L), network (the local network too, plain HTTP) or tailscale (your tailnet, over HTTPS, by tailscale serve at this Mac's tailnet name). Every page needs the link's secret."),
        ("web-access-port", "The port Web Access listens on."),
        ("web-access-input", "Whether a browser may type into panes (false: watch only)."),
        ("mouse-hide-while-typing", "Hide the mouse pointer while you type; moving it brings it back."),
        ("autocomplete", "At the shell's prompt (with shell integration), show the likeliest way to finish what you type, from your history, dimmed after the cursor; autocomplete-accept takes it. Nothing is sent until you do. The completion list (show_completions, ⌃⇧Space) works either way."),
        ("autocomplete-history", "Remember the command lines your shells run (in which folder, how often), privately in Libertty's data folder, for autocomplete. Lines starting with a space and ones that look like they hold a secret (a token, a password, KEY=…) are never kept."),
        ("autocomplete-accept", "The keys that take autocomplete's suggestion, comma-separated (default arrow_right,end,ctrl+f). Only while one shows: otherwise they reach the program as ever."),
        ("autocomplete-accept-word", "The keys that take the suggestion's next word (default alt+arrow_right)."),
        ("scroll-smooth", "Trackpad scrolling follows your fingers point by point (true) or moves whole rows (false)."),
        ("ctrl-scroll-zoom", "Hold Control and scroll over a pane to change the text's size by 1 point per line scrolled (a trackpad gathers its points until there is a line's worth). A program that tracks the mouse then gets no wheel report for that scroll: plain scrolling still reaches it. macOS's Accessibility zoom (Use scroll gesture with modifier keys to zoom) takes Control for the whole screen first when it's on, and then Libertty never sees it."),
        ("trackpad-gestures", "Trackpad gestures over a terminal: spread two fingers over a pane of a split to zoom it, pinch to restore it, and swipe sideways, either way, to show or hide the sidebar (sidebar-swipe)."),
        ("sidebar-swipe", "How a two-finger swipe sideways over a terminal shows or hides the sidebar: option (with Option held, the default), swipe (any swipe), or off."),
        ("active-border", "Draw a border round the focused pane of a split (in place of the line along its top), in active-border-color."),
        ("active-border-color", "The focused pane's border: accent (default), text (the terminal's text color), or a color such as #FF9F0A."),
        ("active-border-opacity", "How strongly the focused pane's border draws, 0.1 to 1 (default 0.8); halved while the window isn't in front."),
        ("active-border-animation", "How the border goes to a newly focused pane: move (glides there, the default), fade (crossfades), or off."),
        ("auto-update-restart", "When an update has downloaded (auto-update = download): ask (default; Libertty ▸ Restart to Update), or idle: restart into it once no program is running in a pane and Libertty isn't in front. Sessions keep running either way."),
        ("font-thicken", "Draw text with a heavier stroke, as Ghostty's font-thicken does: thin fonts on a low-resolution screen read better."),
        ("font-thicken-strength", "How much heavier font-thicken draws, 0 to 255 (default 255)."),
        ("cursor-trail", "A short trail fades behind the cursor as it moves, so a jump is easy to follow. Off while Reduce Motion is on."),
        ("cursor-trail-style", "The effect drawn when cursor-trail is on. Choose " + TerminalRenderer.TrailStyle.allCases.map(\.rawValue).joined(separator: ", ") + ". Default fade."),
        ("cursor-blink-speed", "Cursor blink speed. Off keeps the cursor steady. Slow, normal and fast use 1000, 600 and 350 ms. Custom uses cursor-blink-interval. The default, program, follows cursor-style-blink and cursor-blink-interval."),
        ("cursor-blink-interval", "How long the blinking cursor stays on, and off: 100 to 2000 milliseconds (default 600; 1000 is slow, 350 fast)."),
        ("cursor-style-force", "Always draw cursor-style: programs asking for another shape (an editor's bar in insert mode, DECSCUSR) are ignored. Whether the cursor blinks is still theirs to say."),
        ("cursor-thickness", "The cursor's stroke in pixels, 0.5 to 3 (default 1.5): the width of a bar or underline cursor, and the edge of a block or hollow cursor (Rex's Cursor Thickness)."),
        ("cursor-rounded", "Draw the cursor with rounded corners (Rex's Rounded Cursor); off, square."),
        ("cursor-smooth", "Glide the cursor from cell to cell instead of jumping (Rex's Smooth Cursor Movement). Off while Reduce Motion is on."),
        ("bold-bright", "off (default), always, light or dark: draw bold text in the theme's bright ANSI colors always, or only for light or dark themes (Rex's Bold Text Uses Bright Colors)."),
        ("closing-last-tab", "close (default) or keep: what closing a session's last tab does. close ends the session and its window; keep leaves it open with no tabs, a new one opening with ⌘T or the New Tab button. Applies when the last tab's program exits too (Rex's Closing Last Tab)."),
        ("open-at-login", "Open Libertty when you log in to this Mac (Rex's Open at Login). macOS adds it to Login Items; turning it off removes it. Not available in development builds."),
        ("selection-round-corners", "Round the selection's corners, its inner corners too where a selection across lines steps in or out (default true)."),
        ("copy-shine", "A light sweeps across the selection as it's copied, so you see the copy happen (default true). Off while Reduce Motion is on."),
        ("bell-features", "What the bell (BEL) does, comma-separated, no- turns one off: system (the alert sound), attention (bounce the Dock icon), title (🔔 in the tab title until you look), border (flash the pane's edge). Default attention,title."),
        ("scrollbar", "system (an overlay scrollbar while scrolling, or when the pointer is at the right edge) or never."),
        ("auto-update", "check (default), download or off: look for a new Libertty once a day and offer it; download fetches and verifies it in the background, then waits for Restart to Update. Libertty ▸ Check for Updates… works either way."),
        ("auto-update-channel", "stable or beta: which releases updates come from. Beta also gets every stable release, and goes back to stable ones only when one is newer. Default: beta on a beta build, else stable."),
        ("quick-terminal-hotkey", "Drop the quick terminal down from any app, e.g. ctrl+grave_accent or alt+space (shorthand for keybind = global:KEY=toggle_quick_terminal). Window ▸ Quick Terminal works without one."),
        ("quick-terminal-position", "top, bottom, left, right or center: where the quick terminal comes from."),
        ("quick-terminal-size", "How much of the screen it covers: 0.2–1, or a percentage like 40%."),
        ("quick-terminal-autohide", "Put the quick terminal away when you click elsewhere."),
        ("term", "TERM for new shells: xterm-ghostty (default; Libertty ships its terminfo, since Libertty's terminal is Ghostty's) or any other name, e.g. xterm-256color."),
        ("ssh-env", "With term = xterm-ghostty, have ssh send TERM=xterm-256color, so hosts without Ghostty's terminfo still work (needs shell integration)."),
        ("ssh-terminfo", "The first time you ssh to a host (to log in, not to run a command), install xterm-ghostty's terminfo there (~/.terminfo, by the host's own tic) and keep TERM=xterm-ghostty for it after (needs shell integration). Off by default; libertty +terminfo setup HOST does it for one host."),
        ("ssh-agent", "Which SSH agent ssh asks for keys when Libertty connects to a host: system (default; ssh's own choice, which honours IdentityAgent in ~/.ssh/config), 1password, secretive, bitwarden, yubikey, gpg, custom (with ssh-agent-socket), or the path of an agent's socket. An IdentityAgent set for a host in ~/.ssh/config always wins."),
        ("ssh-agent-socket", "The socket of the agent ssh-agent = custom means, e.g. ~/.ssh/agent.sock."),
        ("ssh-proxy", "A proxy for Libertty's ssh connections to remote hosts: socks5://host:port, or http://host:port (http://user:pass@host:port for Basic authentication). ssh carries each connection through it with ProxyCommand; your own ssh outside Libertty is not changed (Rex's SSH proxy)."),
        ("clipboard-write", "allow or deny programs setting the clipboard (OSC 52; vim, tmux and remote shells use it)."),
        ("clipboard-read", "allow, ask or deny programs reading the clipboard (OSC 52). Denied by default: anything you copied would be readable. ask: a prompt once per program, with Allow and Always Allow (for the program until Libertty quits); a program in a remote host's pane asks there too, and Always Allow applies to all hosts."),
        ("app-links", "What ⌘-clicking a program's link to another app does — a scheme other than http, https, mailto or ftp (vscode:, slack:, zoommtg:): ask (default) first, allow (open it at once) or deny (never open it). A link to a file that would run (an app, a script, an installer) asks whatever this says."),
        ("secure-input-on-password", "Turn on Secure Keyboard Entry while the pane you type in reads a password (sudo, ssh, read -s), and off again after: other apps can't read the keys you type there. On by default."),
        ("window-save-state", "default, never or always: reopen the windows, tabs and splits you had. With session-persistence the programs come back as they were; without, a new shell starts in each pane's last directory."),
        ("config-file", "Also load this file (relative to this one); a leading ? makes a missing file fine. Repeatable."),
        ("program-resume", "Let programs in panes say how to start again after a restart (OSC 7577). Off (default): nothing is given to programs and no report is read. On: a program's signed report is recorded, but a record is never run unless the program is named in program-resume-trust."),
        ("program-resume-trust", "Programs whose recorded command a pane may run by itself when it comes back without its program: each line names one program exactly as it reports itself (a bare command name such as claude, or an absolute path). Empty (default): nothing is ever run."),
    ]

    /// Current values in config syntax. Repeatable keys give one string per line.
    func values(of key: String) -> [String] {
        func color(_ c: RGB?) -> [String] { [c?.hexString ?? ""] }
        // (Int(exactly:): a whole number past any Int, which Int(_:) traps on, prints as a Double.)
        func num(_ d: Double) -> String {
            if d == d.rounded(), let whole = Int(exactly: d) { return String(whole) }
            return String(d)
        }
        switch key {
        case "theme": return [theme.configString]
        case "font-family": return fontFamilies
        case "font-style": return [fontStyles.regular]
        case "font-style-bold": return [fontStyles.bold]
        case "font-style-italic": return [fontStyles.italic]
        case "font-style-bold-italic": return [fontStyles.boldItalic]
        case "font-synthetic-style": return [fontStyles.synthesis.configString]
        case "font-feature": return fontFeatures
        case "font-size": return [num(fontSize)]
        case "adjust-cell-height": return [adjustCellHeight.configString]
        case "adjust-cell-width": return [adjustCellWidth.configString]
        case "minimum-contrast": return [num(minimumContrast)]
        case "background": return color(background)
        case "foreground": return color(foreground)
        case "cursor-color": return color(cursorColor)
        case "cursor-text": return color(cursorText)
        case "selection-background": return color(selectionBackground)
        case "selection-foreground": return color(selectionForeground)
        case "palette": return palette.keys.sorted().map { "\($0)=\(palette[$0]!.hexString)" }
        case "palette-generate": return [paletteGenerate.map(String.init) ?? ""]
        case "palette-harmonious": return [paletteHarmonious.map(String.init) ?? ""]
        case "force-theme-palette": return [String(forceThemePalette)]
        case "window-colorspace": return [windowColorspace.rawValue]
        case "cursor-style": return [cursorStyle.rawValue]
        case "background-opacity": return [num(backgroundOpacity)]
        case "background-blur": return [String(backgroundBlur)]
        case "window-padding-x": return [num(windowPaddingX)]
        case "window-padding-y": return [num(windowPaddingY)]
        case "window-padding-color": return [windowPaddingColor.rawValue]
        case "window-columns": return [String(windowColumns)]
        case "window-rows": return [String(windowRows)]
        case "unfocused-split-opacity": return [num(unfocusedSplitOpacity)]
        case "pane-headers": return [paneHeaders.rawValue]
        case "split-autobalance": return [String(splitAutobalance)]
        case "floating-minimized-corner": return [floatingMinimizedCorner.rawValue]
        case "pane-style": return [paneStyle.rawValue]
        case "pane-glass": return [String(paneGlass)]
        case "accent-color": return [accentColor]
        case "tab-icon-color": return [String(tabIconColor)]
        case "tab-bar": return [tabBar.rawValue]
        case "tab-fill": return [String(tabFill)]
        case "tab-icons": return [String(tabIcons)]
        case "interface-style": return [interfaceStyle.rawValue]
        case "interface-tint": return [String(interfaceTint)]
        case "window-theme": return [windowTheme.rawValue]
        case "inactive-pane-fade": return [String(inactivePaneFade)]
        case "animation": return [animation.rawValue]
        case "scrollback-limit": return [String(scrollbackLimit)]
        case "macos-option-as-alt": return [optionAsAlt.rawValue]
        case "copy-on-select": return [String(copyOnSelect)]
        case "confirm-close": return [String(confirmClose)]
        case "command": return [command]
        case "working-directory": return [workingDirectory]
        case "keybind": return keybinds
        case "global-hotkey": return [globalHotkey]
        case "global-new-window-hotkey": return [globalNewWindowHotkey]
        case "quit-after-last-window-closed": return [String(quitAfterLastWindowClosed)]
        case "initial-window": return [String(initialWindow)]
        case "macos-hidden": return [macosHidden.rawValue]
        case "window-sidebar": return [String(windowSidebar)]
        case "window-inspector": return [String(windowInspector)]
        case "sidebar-show-hidden-files": return [String(sidebarShowHiddenFiles)]
        case "sidebar-files": return [String(sidebarFiles)]
        case "markdown-rendered": return [String(markdownRendered)]
        case "edit-source-files": return [String(editSourceFiles)]
        case "editor-keymap": return [editorKeymap]
        case "browser-search": return [browserSearch]
        case "jupyter": return [jupyter]
        case "browser-automation": return [String(browserAutomation)]
        case "remote-control": return [String(remoteControl)]
        case "surfaces": return [String(surfaces)]
        case "command-lenses": return [CommandLenses.settingValue(commandLenses)]
        case "window-vsync": return [String(windowVsync)]
        case "session-persistence": return [String(sessionPersistence)]
        case "window-save-state": return [windowSaveState.rawValue]
        case "desktop-notifications": return [String(desktopNotifications)]
        case "notify-on-command-finish": return [notifyOnCommandFinish.rawValue]
        case "notify-on-command-finish-after": return [num(notifyOnCommandFinishAfter) + "s"]
        case "agent-session-names": return [String(agentSessionNames)]
        case "agent-screen-status": return [String(agentScreenStatus)]
        case "keep-awake": return [keepAwake.rawValue]
        case "resume-agents": return [String(resumeAgents)]
        case "worktree-dir": return [worktreeDir]
        case "worktree-base": return [worktreeBase]
        case "git-status": return [String(gitStatus)]
        case "sidebar-rows": return [sidebarRows]
        case "sidebar-font-size": return [num(sidebarFontSize)]
        case "toolbar": return [toolbar.rawValue]
        case "program-status-sound-volume": return [num(programStatusSoundVolume)]
        case "notification-style": return [notificationStyle.rawValue]
        case "notification-position": return [notificationPosition.rawValue]
        case "sidebar-group": return [sidebarGroup.rawValue]
        case "menu-bar-icon": return [String(menuBarIcon)]
        case "language": return [language]
        case "diff-layout": return [diffLayout]
        case "program-status-indicator": return [Self.statesString(programStatusIndicator)]
        case "program-status-notify": return [Self.statesString(programStatusNotify)]
        case "program-status-dock-badge": return [Self.statesString(programStatusDockBadge)]
        case "program-status-sound":
            return [ProgramStatusStore.State.named.compactMap { name, state in
                programStatusSound[state].map { $0.isEmpty ? name : "\(name):\($0)" }
            }.joined(separator: ",")]
        case "term": return [term]
        case "ssh-env": return [String(sshEnv)]
        case "ssh-terminfo": return [String(sshTerminfo)]
        case "ssh-agent": return [sshAgent]
        case "ssh-agent-socket": return [sshAgentSocket]
        case "ssh-proxy": return [sshProxy]
        case "cursor-style-blink": return [cursorStyleBlink.map(String.init) ?? ""]
        case "undo-timeout": return [num(undoTimeout) + "s"]
        case "wait-after-command": return [String(waitAfterCommand)]
        case "focus-follows-mouse": return [String(focusFollowsMouse)]
        case "cursor-click-to-move": return [String(cursorClickToMove)]
        case "key-sequence-hints": return [String(keySequenceHints)]
        case "abnormal-command-exit-runtime": return [String(abnormalCommandExitRuntime)]
        case "web-access": return [webAccess]
        case "web-access-port": return [String(webAccessPort)]
        case "web-access-input": return [String(webAccessInput)]
        case "mouse-hide-while-typing": return [String(mouseHideWhileTyping)]
        case "autocomplete": return [String(autocomplete)]
        case "autocomplete-history": return [String(autocompleteHistory)]
        case "autocomplete-accept": return [autocompleteAccept.map(\.configString).joined(separator: ",")]
        case "autocomplete-accept-word": return [autocompleteAcceptWord.map(\.configString).joined(separator: ",")]
        case "scroll-smooth": return [String(scrollSmooth)]
        case "ctrl-scroll-zoom": return [String(ctrlScrollZoom)]
        case "trackpad-gestures": return [String(trackpadGestures)]
        case "sidebar-swipe": return [sidebarSwipe.rawValue]
        case "active-border": return [String(activeBorder)]
        case "active-border-color": return [activeBorderColor]
        case "active-border-opacity": return [num(activeBorderOpacity)]
        case "active-border-animation": return [activeBorderAnimation]
        case "auto-update-restart": return [autoUpdateRestart]
        case "font-thicken": return [String(fontThicken)]
        case "font-thicken-strength": return [String(fontThickenStrength)]
        case "cursor-trail": return [String(cursorTrail)]
        case "cursor-trail-style": return [cursorTrailStyle.rawValue]
        case "cursor-blink-speed": return [cursorBlinkSpeed.rawValue]
        case "cursor-blink-interval": return [String(cursorBlinkInterval)]
        case "cursor-style-force": return [String(cursorStyleForce)]
        case "cursor-thickness": return [num(cursorThickness)]
        case "cursor-rounded": return [String(cursorRounded)]
        case "cursor-smooth": return [String(cursorSmooth)]
        case "bold-bright": return [boldBright.rawValue]
        case "closing-last-tab": return [closingLastTab.rawValue]
        case "open-at-login": return [String(openAtLogin)]
        case "selection-round-corners": return [String(selectionRoundCorners)]
        case "copy-shine": return [String(copyShine)]
        case "bell-features": return [["system", "attention", "title", "border"].filter(bellFeatures.contains).joined(separator: ",")]
        case "scrollbar": return [scrollbar]
        case "auto-update": return [autoUpdate.rawValue]
        case "auto-update-channel": return [autoUpdateChannel]
        case "quick-terminal-hotkey": return [quickTerminalHotkey]
        case "quick-terminal-position": return [quickTerminalPosition.rawValue]
        case "quick-terminal-size": return [num(quickTerminalSize)]
        case "quick-terminal-autohide": return [String(quickTerminalAutohide)]
        case "clipboard-write": return [clipboardWrite ? "allow" : "deny"]
        case "clipboard-read": return [clipboardRead.rawValue]
        case "app-links": return [appLinks.rawValue]
        case "secure-input-on-password": return [String(secureInputOnPassword)]
        case "config-file": return []
        case "program-resume": return [String(programResume)]
        case "program-resume-trust": return programResumeTrust
        default: return []
        }
    }

    // MARK: Parsing

    struct Problem: Error { var message: String }

    /// "blocked,done", "all" or "none" → states.
    static func states(_ text: String) -> Result<Set<ProgramStatusStore.State>, Problem> {
        switch text.lowercased() {
        case "all": return .success(Set(ProgramStatusStore.State.allCases))
        case "none": return .success([])
        default: break
        }
        var states = Set<ProgramStatusStore.State>()
        for raw in text.split(separator: ",") {
            let name = raw.trimmingCharacters(in: .whitespaces)
            if name.isEmpty { continue }
            guard let state = ProgramStatusStore.State(name: name) else {
                return .failure(Problem(message: "unknown state “\(name)” (idle, working, blocked, done, error, all or none)"))
            }
            states.insert(state)
        }
        return .success(states)
    }

    static func statesString(_ states: Set<ProgramStatusStore.State>) -> String {
        if states.isEmpty { return "none" }
        if states.count == ProgramStatusStore.State.allCases.count { return "all" }
        return ProgramStatusStore.State.named.filter { states.contains($0.state) }.map(\.name).joined(separator: ",")
    }

    /// Why `text` can't be a value in the config file, or nil. A value is the
    /// rest of its line: a line break in it would start a line of its own
    /// (`command = x`, then `remote-control = true`), and no setting takes
    /// a control character.
    static func lineProblem(_ text: String) -> String? {
        let breaks = text.unicodeScalars.contains { s in
            s != "\t" && [.control, .lineSeparator, .paragraphSeparator].contains(s.properties.generalCategory)
        }
        return breaks ? "a line break or control character (a value is one line)" : nil
    }

    /// "10", "10s", "2m", "1h", "1m30s" → seconds, a week at most: no
    /// setting waits longer, and a number past what an Int holds trapped
    /// where it was printed (values(of:)). Infinity is no duration.
    static func duration(_ text: String) -> Double? {
        func held(_ seconds: Double) -> Double? { seconds.isFinite && seconds >= 0 ? min(seconds, 7 * 24 * 3600) : nil }
        if let n = Double(text) { return held(n) }
        var total = 0.0, number = ""
        for ch in text {
            if ch.isNumber || ch == "." { number.append(ch); continue }
            guard let n = Double(number) else { return nil }
            switch ch {
            case "h": total += n * 3600
            case "m": total += n * 60
            case "s": total += n
            default: return nil
            }
            number = ""
        }
        return number.isEmpty ? held(total) : nil
    }

    /// Parse config text. Unknown keys and bad values are reported, not
    /// fatal. `config-file` lines are returned for the loader to follow.
    mutating func apply(_ text: String, source: String? = nil) -> (warnings: [String], includes: [String]) {
        var warnings: [String] = []
        var includes: [String] = []
        let prefix = source.map { "\($0): " } ?? ""
        // \r\n is one Character: split at every kind of line end.
        for (n, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let eq = line.firstIndex(of: "=") else {
                warnings.append("\(prefix)line \(n + 1): expected key = value")
                continue
            }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            if key == "config-file" {
                if !value.isEmpty { includes.append(value) }
                continue
            }
            if let problem = set(key, value) {
                warnings.append("\(prefix)line \(n + 1): \(key): \(problem)")
            }
        }
        return (warnings, includes)
    }

    static func parse(_ text: String) -> (Config, [String]) {
        var c = Config()
        let (warnings, _) = c.apply(text)
        return (c, warnings)
    }

    /// Load `url` and every `config-file` it pulls in (depth first, each
    /// once). Returns the files read, so the store can watch them.
    static func load(_ url: URL) -> (config: Config, warnings: [String], files: [URL]) {
        var config = Config()
        var warnings: [String] = []
        var files: [URL] = []
        var seen = Set<String>()
        func visit(_ file: URL, optional: Bool, label: String?) {
            let path = file.standardizedFileURL.path
            guard !seen.contains(path) else { return warnings.append("\(label ?? path): included more than once; skipped") }
            seen.insert(path)
            files.append(file)
            guard let text = try? String(contentsOf: file, encoding: .utf8) else {
                if !optional { warnings.append("\(label ?? path): can't read the file") }
                return
            }
            let (w, includes) = config.apply(text, source: label)
            warnings += w
            for spec in includes {
                var s = spec
                let optional = s.hasPrefix("?")
                if optional { s.removeFirst() }
                s = (s as NSString).expandingTildeInPath
                let target = s.hasPrefix("/") ? URL(fileURLWithPath: s)
                    : file.deletingLastPathComponent().appendingPathComponent(s)
                visit(target, optional: optional, label: (target.path as NSString).abbreviatingWithTildeInPath)
            }
        }
        visit(url, optional: true, label: nil)
        // A key that enters a key mode that isn't there does nothing: say so
        // once every file is in (a mode's keys may be in a file included after).
        warnings += undefinedModeWarnings(config.keybindTable)
        return (config, warnings, files)
    }

    /// What to say about `enter_mode:NAME` lines naming a mode `keybinds` has no table for.
    static func undefinedModeWarnings(_ keybinds: Keybinds) -> [String] {
        keybinds.undefinedModes.map {
            "keybind: enter_mode:\($0) names no mode: bind a key in it (keybind = \($0)/KEY=ACTION)"
        }
    }

    /// Apply one key. Returns a problem description, or nil when accepted.
    /// An empty value resets the key to its default.
    mutating func set(_ key: String, _ v: String) -> String? {
        if let problem = Self.lineProblem(v) { return problem }
        let defaults = Config()
        func double(_ range: ClosedRange<Double>) -> Double? { Double(v).map { min(range.upperBound, max(range.lowerBound, $0)) } }
        func int(_ range: ClosedRange<Int>) -> Int? { Int(v).map { min(range.upperBound, max(range.lowerBound, $0)) } }
        func bool() -> Bool? { ["true", "yes", "on", "1"].contains(v.lowercased()) ? true
            : ["false", "no", "off", "0"].contains(v.lowercased()) ? false : nil }
        func color() -> RGB?? { v.isEmpty ? .some(nil) : RGB(string: v).map { .some($0) } }
        let reset = v.isEmpty

        switch key {
        case "theme":
            if reset { theme = defaults.theme; return nil }
            guard let spec = ThemeSpec(v) else { return "expected a theme name or light:NAME,dark:NAME" }
            for name in Set([spec.light, spec.dark]) where !Theme.exists(name) {
                return "no theme named “\(name)” (libertty +list-themes)"
            }
            theme = spec
        case "font-family":
            if reset { fontFamilies = []; return nil }
            if !fontFamilies.contains(v) { fontFamilies.append(v) }
        case "font-style":
            guard v.lowercased() != "false" else { return "a style of the font, such as Medium (empty: its regular)" }
            fontStyles.regular = v
        case "font-style-bold": fontStyles.bold = v.lowercased() == "false" ? "false" : v
        case "font-style-italic": fontStyles.italic = v.lowercased() == "false" ? "false" : v
        case "font-style-bold-italic": fontStyles.boldItalic = v.lowercased() == "false" ? "false" : v
        case "font-synthetic-style":
            if reset { fontStyles.synthesis = defaults.fontStyles.synthesis; return nil }
            guard let x = FontSynthesis(v) else { return "true, false, or a list such as no-bold,no-italic,no-bold-italic" }
            fontStyles.synthesis = x
        case "font-feature":
            if reset { fontFeatures = []; return nil }
            fontFeatures.append(v)
        case "font-size":
            if reset { fontSize = defaults.fontSize; return nil }
            guard let x = double(6...72) else { return "not a number" }; fontSize = x
        case "adjust-cell-height":
            if reset { adjustCellHeight = defaults.adjustCellHeight; return nil }
            guard let x = MetricAdjust(v) else { return "a number of pixels (2, -1) or a percentage (20%)" }; adjustCellHeight = x
        case "adjust-cell-width":
            if reset { adjustCellWidth = defaults.adjustCellWidth; return nil }
            guard let x = MetricAdjust(v), x.applied(to: 10) > 0 else { return "a number of pixels (1, -1) or a percentage (3%)" }
            adjustCellWidth = x
        case "minimum-contrast":
            if reset { minimumContrast = defaults.minimumContrast; return nil }
            guard let x = double(1...21) else { return "a contrast ratio from 1 to 21" }; minimumContrast = x
        case "background": guard let x = color() else { return "not a color" }; background = x
        case "foreground": guard let x = color() else { return "not a color" }; foreground = x
        case "cursor-color": guard let x = color() else { return "not a color" }; cursorColor = x
        case "cursor-text": guard let x = color() else { return "not a color" }; cursorText = x
        case "selection-background": guard let x = color() else { return "not a color" }; selectionBackground = x
        case "selection-foreground": guard let x = color() else { return "not a color" }; selectionForeground = x
        case "palette":
            if reset { palette = [:]; return nil }
            let parts = v.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let i = Int(parts[0]), (0..<256).contains(i), let c = RGB(string: parts[1]) else {
                return "expected N=#rrggbb"
            }
            palette[i] = c
        case "palette-generate":
            if reset { paletteGenerate = defaults.paletteGenerate; return nil }
            guard let x = bool() else { return "true or false" }; paletteGenerate = x
        case "palette-harmonious":
            if reset { paletteHarmonious = defaults.paletteHarmonious; return nil }
            guard let x = bool() else { return "true or false" }; paletteHarmonious = x
        case "force-theme-palette":
            if reset { forceThemePalette = defaults.forceThemePalette; return nil }
            guard let x = bool() else { return "true or false" }; forceThemePalette = x
        case "window-colorspace":
            if reset { windowColorspace = defaults.windowColorspace; return nil }
            guard let x = WindowColorspace(rawValue: v.lowercased()) else { return "srgb or display-p3" }; windowColorspace = x
        case "cursor-style":
            if reset { cursorStyle = defaults.cursorStyle; return nil }
            guard let x = CursorStyle(rawValue: v) else { return "block, bar, underline or block_hollow" }; cursorStyle = x
        case "background-opacity":
            if reset { backgroundOpacity = 1; return nil }
            guard let x = double(0.1...1) else { return "not a number" }; backgroundOpacity = x
        case "background-blur":
            if reset { backgroundBlur = defaults.backgroundBlur; return nil }
            guard let x = bool() else { return "true or false" }; backgroundBlur = x
        case "window-padding-x":
            if reset { windowPaddingX = defaults.windowPaddingX; return nil }
            guard let x = double(0...100) else { return "not a number" }; windowPaddingX = x
        case "window-padding-y":
            if reset { windowPaddingY = defaults.windowPaddingY; return nil }
            guard let x = double(0...100) else { return "not a number" }; windowPaddingY = x
        case "window-columns":
            if reset { windowColumns = defaults.windowColumns; return nil }
            guard let x = int(20...500) else { return "not a number" }; windowColumns = x
        case "window-rows":
            if reset { windowRows = defaults.windowRows; return nil }
            guard let x = int(5...300) else { return "not a number" }; windowRows = x
        case "pane-headers":
            if reset { paneHeaders = defaults.paneHeaders; return nil }
            guard let x = PaneHeaders(rawValue: v) else { return "never, split or always" }; paneHeaders = x
        case "split-autobalance":
            if reset { splitAutobalance = defaults.splitAutobalance; return nil }
            guard let x = bool() else { return "true or false" }; splitAutobalance = x
        case "floating-minimized-corner":
            if reset { floatingMinimizedCorner = defaults.floatingMinimizedCorner; return nil }
            guard let x = MinimizedCorner(rawValue: v) else { return "bottom-right, bottom-center, bottom-left, top-right, top-center or top-left" }
            floatingMinimizedCorner = x
        case "pane-style":
            if reset { paneStyle = defaults.paneStyle; return nil }
            guard let x = PaneStyle(rawValue: v) else { return "comfortable or compact" }; paneStyle = x
        case "pane-glass":
            if reset { paneGlass = defaults.paneGlass; return nil }
            guard let x = bool() else { return "true or false" }; paneGlass = x
        case "accent-color":
            if reset { accentColor = defaults.accentColor; return nil }
            guard ["system", "theme"].contains(v.lowercased()) || RGB(string: v) != nil else { return "system, theme or #rrggbb" }
            accentColor = RGB(string: v)?.hexString ?? v.lowercased()
        case "tab-icon-color":
            if reset { tabIconColor = defaults.tabIconColor; return nil }
            guard let x = bool() else { return "true or false" }; tabIconColor = x
        case "tab-bar":
            if reset { tabBar = defaults.tabBar; return nil }
            guard let x = v == "sidebar" ? .left : TabBar(rawValue: v) else { return "left, right, top or bottom" }; tabBar = x
        case "tab-fill":
            if reset { tabFill = defaults.tabFill; return nil }
            guard let x = bool() else { return "true or false" }; tabFill = x
        case "tab-icons":
            if reset { tabIcons = defaults.tabIcons; return nil }
            guard let x = int(0...5) else { return "a number, 0–5" }; tabIcons = x
        case "interface-style":
            if reset { interfaceStyleSet = nil; return nil }
            guard let x = InterfaceStyle(rawValue: v) else { return "classic or glass" }; interfaceStyleSet = x
        case "interface-tint":
            if reset { interfaceTint = defaults.interfaceTint; return nil }
            guard let x = bool() else { return "true or false" }; interfaceTint = x
        case "window-theme":
            if reset { windowTheme = defaults.windowTheme; return nil }
            guard let x = WindowTheme(rawValue: v) else { return "auto, system, light or dark" }; windowTheme = x
        case "inactive-pane-fade":
            if reset { inactivePaneFade = defaults.inactivePaneFade; return nil }
            guard let x = bool() else { return "true or false" }; inactivePaneFade = x
        case "animation":
            if reset { animation = defaults.animation; return nil }
            guard let x = AnimationStyle(rawValue: v) else { return "natural, snappy or off" }; animation = x
        case "unfocused-split-opacity":
            if reset { unfocusedSplitOpacity = defaults.unfocusedSplitOpacity; return nil }
            guard let x = double(0.3...1) else { return "not a number" }; unfocusedSplitOpacity = x
        case "scrollback-limit":
            if reset { scrollbackLimit = defaults.scrollbackLimit; return nil }
            guard let x = int(0...4_000_000_000) else { return "a number of bytes" }; scrollbackLimit = x
        case "macos-option-as-alt":
            if reset { optionAsAlt = defaults.optionAsAlt; return nil }
            guard let x = OptionAsAlt(rawValue: v) else { return "false, true, left or right" }; optionAsAlt = x
        case "copy-on-select":
            if reset { copyOnSelect = defaults.copyOnSelect; return nil }
            guard let x = bool() else { return "true or false" }; copyOnSelect = x
        case "confirm-close":
            if reset { confirmClose = defaults.confirmClose; return nil }
            guard let x = bool() else { return "true or false" }; confirmClose = x
        case "command": command = v
        case "working-directory": workingDirectory = v.isEmpty ? "inherit" : v
        case "keybind":
            if reset { keybinds = []; return nil }
            if let problem = Keybinds.validate(v) { return problem }
            keybinds.append(v)
        case "global-hotkey":
            guard v.isEmpty || Shortcut(v) != nil else { return "not a shortcut (e.g. ctrl+grave, cmd+shift+space)" }
            globalHotkey = v
        case "global-new-window-hotkey":
            guard v.isEmpty || Shortcut(v) != nil else { return "not a shortcut (e.g. ctrl+alt+t)" }
            globalNewWindowHotkey = v
        case "quit-after-last-window-closed":
            if reset { quitAfterLastWindowClosed = defaults.quitAfterLastWindowClosed; return nil }
            guard let x = bool() else { return "true or false" }; quitAfterLastWindowClosed = x
        case "initial-window":
            if reset { initialWindow = defaults.initialWindow; return nil }
            guard let x = bool() else { return "true or false" }; initialWindow = x
        case "macos-hidden":
            if reset { macosHidden = defaults.macosHidden; return nil }
            guard let x = MacosHidden(rawValue: v) else { return "never or always" }; macosHidden = x
        case "window-sidebar":
            if reset { windowSidebar = defaults.windowSidebar; return nil }
            guard let x = bool() else { return "true or false" }; windowSidebar = x
        case "window-inspector":
            if reset { windowInspector = defaults.windowInspector; return nil }
            guard let x = bool() else { return "true or false" }; windowInspector = x
        case "sidebar-show-hidden-files":
            if reset { sidebarShowHiddenFiles = defaults.sidebarShowHiddenFiles; return nil }
            guard let x = bool() else { return "true or false" }; sidebarShowHiddenFiles = x
        case "sidebar-files":
            if reset { sidebarFiles = defaults.sidebarFiles; return nil }
            guard let x = bool() else { return "true or false" }; sidebarFiles = x
        case "window-vsync":
            if reset { windowVsync = defaults.windowVsync; return nil }
            guard let x = bool() else { return "true or false" }; windowVsync = x
        case "session-persistence":
            if reset { sessionPersistence = defaults.sessionPersistence; return nil }
            guard let x = bool() else { return "true or false" }; sessionPersistence = x
        case "window-save-state":
            if reset { windowSaveState = defaults.windowSaveState; return nil }
            guard let x = SaveState(rawValue: v) else { return "default, never or always" }; windowSaveState = x
        case "desktop-notifications":
            if reset { desktopNotifications = defaults.desktopNotifications; return nil }
            guard let x = bool() else { return "true or false" }; desktopNotifications = x
        case "notify-on-command-finish":
            if reset { notifyOnCommandFinish = defaults.notifyOnCommandFinish; return nil }
            guard let x = NotifyWhen(rawValue: v) else { return "never, unfocused or always" }; notifyOnCommandFinish = x
        case "notify-on-command-finish-after":
            if reset { notifyOnCommandFinishAfter = defaults.notifyOnCommandFinishAfter; return nil }
            guard let x = Self.duration(v) else { return "a duration like 10, 10s or 2m" }; notifyOnCommandFinishAfter = x
        case "agent-session-names":
            if reset { agentSessionNames = defaults.agentSessionNames; return nil }
            guard let x = bool() else { return "true or false" }; agentSessionNames = x
        case "agent-screen-status":
            if reset { agentScreenStatus = defaults.agentScreenStatus; return nil }
            guard let x = bool() else { return "true or false" }; agentScreenStatus = x
        case "keep-awake":
            if reset { keepAwake = defaults.keepAwake; return nil }
            guard let x = KeepAwake.Mode(rawValue: v.lowercased()) else { return "never, always or agents" }; keepAwake = x
        case "resume-agents":
            if reset { resumeAgents = defaults.resumeAgents; return nil }
            guard let x = bool() else { return "true or false" }; resumeAgents = x
        case "worktree-dir":
            worktreeDir = reset ? defaults.worktreeDir : v
        case "worktree-base":
            if reset { worktreeBase = defaults.worktreeBase; return nil }
            guard ["default", "current"].contains(v.lowercased()) else { return "default or current" }; worktreeBase = v.lowercased()
        case "git-status":
            if reset { gitStatus = defaults.gitStatus; return nil }
            guard let x = bool() else { return "true or false" }; gitStatus = x
        case "sidebar-rows":
            if reset { sidebarRows = defaults.sidebarRows; return nil }
            guard ["comfortable", "compact"].contains(v.lowercased()) else { return "comfortable or compact" }; sidebarRows = v.lowercased()
        case "sidebar-font-size":
            if reset { sidebarFontSize = defaults.sidebarFontSize; return nil }
            guard let x = double(10...20) else { return "a size in points from 10 to 20" }; sidebarFontSize = (x * 2).rounded() / 2
        case "toolbar":
            if reset { toolbar = defaults.toolbar; return nil }
            guard let x = ToolbarMode(rawValue: v.lowercased()) else { return "always, hover or hidden" }; toolbar = x
        case "program-status-sound-volume":
            if reset { programStatusSoundVolume = defaults.programStatusSoundVolume; return nil }
            let percent = v.hasSuffix("%") ? Double(v.dropLast().trimmingCharacters(in: .whitespaces)).map { $0 / 100 } : nil
            guard let x = percent ?? Double(v), x >= 0, x <= 1 else { return "a volume from 0 to 1, or a percentage like 40%" }
            programStatusSoundVolume = x
        case "notification-style":
            if reset { notificationStyle = defaults.notificationStyle; return nil }
            guard let x = NotificationStyle(rawValue: v.lowercased()) else { return "system, window or both" }; notificationStyle = x
        case "notification-position":
            if reset { notificationPosition = defaults.notificationPosition; return nil }
            guard let x = MinimizedCorner(rawValue: v.lowercased()) else {
                return "top-right, top-center, top-left, bottom-right, bottom-center or bottom-left"
            }
            notificationPosition = x
        case "sidebar-group":
            if reset { sidebarGroup = defaults.sidebarGroup; return nil }
            guard let x = SidebarGrouping(rawValue: v.lowercased()) else { return "none, project or host" }; sidebarGroup = x
        case "menu-bar-icon":
            if reset { menuBarIcon = defaults.menuBarIcon; return nil }
            guard let x = bool() else { return "true or false" }; menuBarIcon = x
        case "language":
            if reset { language = defaults.language; return nil }
            guard ["auto", "en", "zh-hans"].contains(v.lowercased()) else { return "auto, en or zh-Hans" }
            language = v.lowercased() == "zh-hans" ? "zh-Hans" : v.lowercased()
        case "diff-layout":
            if reset { diffLayout = defaults.diffLayout; return nil }
            guard ["auto", "unified", "split"].contains(v.lowercased()) else { return "auto, unified or split" }; diffLayout = v.lowercased()
        case "program-status-indicator":
            if reset { programStatusIndicator = defaults.programStatusIndicator; return nil }
            switch Self.states(v) { case .success(let s): programStatusIndicator = s; case .failure(let why): return why.message }
        case "program-status-notify":
            if reset { programStatusNotify = defaults.programStatusNotify; return nil }
            switch Self.states(v) { case .success(let s): programStatusNotify = s; case .failure(let why): return why.message }
        case "program-status-dock-badge":
            if reset { programStatusDockBadge = defaults.programStatusDockBadge; return nil }
            switch Self.states(v) { case .success(let s): programStatusDockBadge = s; case .failure(let why): return why.message }
        case "program-status-sound":
            if reset || v.lowercased() == "none" { programStatusSound = [:]; return nil }
            var sounds: [ProgramStatusStore.State: String] = [:]
            for raw in v.split(separator: ",") {
                let item = raw.trimmingCharacters(in: .whitespaces)
                if item.isEmpty { continue }
                let parts = item.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                guard let state = ProgramStatusStore.State(name: parts[0]) else { return "unknown state “\(parts[0])”" }
                let sound = parts.count > 1 ? parts[1] : ""
                if !sound.isEmpty, NSSound(named: NSSound.Name(sound)) == nil { return "no sound named “\(sound)”" }
                sounds[state] = sound
            }
            programStatusSound = sounds
        case "term":
            if reset { term = defaults.term; return nil }
            guard v.allSatisfy({ $0.isLetter || $0.isNumber || "-._+".contains($0) }) else { return "a terminal type name like xterm-256color" }
            term = v
        case "ssh-env":
            if reset { sshEnv = defaults.sshEnv; return nil }
            guard let x = bool() else { return "true or false" }; sshEnv = x
        case "ssh-terminfo":
            if reset { sshTerminfo = defaults.sshTerminfo; return nil }
            guard let x = bool() else { return "true or false" }; sshTerminfo = x
        case "ssh-agent":
            if reset { sshAgent = defaults.sshAgent; return nil }
            // A name, `custom` (the socket is its own setting), or a path.
            guard ["system", "custom"].contains(v.lowercased()) || SSHAgent(token: v) != nil else {
                return "system, 1password, secretive, bitwarden, yubikey, gpg, custom or a socket path"
            }
            sshAgent = v.hasPrefix("/") || v.hasPrefix("~") ? v : v.lowercased()
        case "ssh-agent-socket":
            if reset { sshAgentSocket = defaults.sshAgentSocket; return nil }
            sshAgentSocket = (v as NSString).expandingTildeInPath
        case "ssh-proxy":
            if reset { sshProxy = defaults.sshProxy; return nil }
            if !v.isEmpty, SSHProxy.parse(v) == nil { return "a proxy address: socks5://host:port or http://user:pass@host:port" }
            sshProxy = v
        case "cursor-style-blink":
            if reset { cursorStyleBlink = nil; return nil }
            guard let x = bool() else { return "true, false or empty" }; cursorStyleBlink = x
        case "focus-follows-mouse":
            if reset { focusFollowsMouse = defaults.focusFollowsMouse; return nil }
            guard let x = bool() else { return "true or false" }; focusFollowsMouse = x
        case "cursor-click-to-move":
            if reset { cursorClickToMove = defaults.cursorClickToMove; return nil }
            guard let x = bool() else { return "true or false" }; cursorClickToMove = x
        case "key-sequence-hints":
            if reset { keySequenceHints = defaults.keySequenceHints; return nil }
            guard let x = bool() else { return "true or false" }; keySequenceHints = x
        case "wait-after-command":
            if reset { waitAfterCommand = defaults.waitAfterCommand; return nil }
            guard let x = bool() else { return "true or false" }; waitAfterCommand = x
        case "abnormal-command-exit-runtime":
            if reset { abnormalCommandExitRuntime = defaults.abnormalCommandExitRuntime; return nil }
            guard let x = int(0...60_000) else { return "milliseconds, 0 to 60000" }; abnormalCommandExitRuntime = x
        case "undo-timeout":
            if reset { undoTimeout = defaults.undoTimeout; return nil }
            guard let x = Self.duration(v) else { return "a duration like 5, 5s or 1m" }; undoTimeout = min(x, 3600)
        case "web-access":
            if reset { webAccess = defaults.webAccess; return nil }
            guard ["off", "local", "network", "tailscale"].contains(v) else { return "off, local, network or tailscale" }; webAccess = v
        case "web-access-port":
            if reset { webAccessPort = defaults.webAccessPort; return nil }
            guard let x = Int(v), (1024...65535).contains(x) else { return "a port from 1024 to 65535" }; webAccessPort = x
        case "web-access-input":
            if reset { webAccessInput = defaults.webAccessInput; return nil }
            guard let x = bool() else { return "true or false" }; webAccessInput = x
        case "mouse-hide-while-typing":
            if reset { mouseHideWhileTyping = defaults.mouseHideWhileTyping; return nil }
            guard let x = bool() else { return "true or false" }; mouseHideWhileTyping = x
        case "autocomplete":
            if reset { autocomplete = defaults.autocomplete; return nil }
            guard let x = bool() else { return "true or false" }; autocomplete = x
        case "autocomplete-history":
            if reset { autocompleteHistory = defaults.autocompleteHistory; return nil }
            guard let x = bool() else { return "true or false" }; autocompleteHistory = x
        case "autocomplete-accept", "autocomplete-accept-word":
            let word = key == "autocomplete-accept-word"
            if reset {
                if word { autocompleteAcceptWord = defaults.autocompleteAcceptWord } else { autocompleteAccept = defaults.autocompleteAccept }
                return nil
            }
            // "none" (or "false"): no key takes it.
            var keys: [Trigger] = []
            if !["none", "false"].contains(v.lowercased()) {
                for part in v.split(separator: ",") {
                    guard let t = Trigger(String(part)) else { return "keys like arrow_right,end,ctrl+f (or none)" }
                    keys.append(t)
                }
            }
            if word { autocompleteAcceptWord = keys } else { autocompleteAccept = keys }
        case "scroll-smooth":
            if reset { scrollSmooth = defaults.scrollSmooth; return nil }
            guard let x = bool() else { return "true or false" }; scrollSmooth = x
        case "ctrl-scroll-zoom":
            if reset { ctrlScrollZoom = defaults.ctrlScrollZoom; return nil }
            guard let x = bool() else { return "true or false" }; ctrlScrollZoom = x
        case "trackpad-gestures":
            if reset { trackpadGestures = defaults.trackpadGestures; return nil }
            guard let x = bool() else { return "true or false" }; trackpadGestures = x
        case "sidebar-swipe":
            if reset { sidebarSwipe = defaults.sidebarSwipe; return nil }
            guard let x = TrackpadGestures.SidebarSwipe(rawValue: v.lowercased()) else { return "option, swipe or off" }; sidebarSwipe = x
        case "active-border":
            if reset { activeBorder = defaults.activeBorder; return nil }
            guard let x = bool() else { return "true or false" }; activeBorder = x
        case "active-border-color":
            if reset { activeBorderColor = defaults.activeBorderColor; return nil }
            let lower = v.lowercased()
            guard lower == "accent" || lower == "text" || RGB(string: v) != nil else { return "accent, text or a color" }
            activeBorderColor = lower == "accent" || lower == "text" ? lower : v
        case "active-border-opacity":
            if reset { activeBorderOpacity = defaults.activeBorderOpacity; return nil }
            guard let x = double(0.1...1) else { return "a number from 0.1 to 1" }; activeBorderOpacity = x
        case "active-border-animation":
            if reset { activeBorderAnimation = defaults.activeBorderAnimation; return nil }
            guard ["move", "fade", "off"].contains(v.lowercased()) else { return "move, fade or off" }; activeBorderAnimation = v.lowercased()
        case "auto-update-restart":
            if reset { autoUpdateRestart = defaults.autoUpdateRestart; return nil }
            guard ["ask", "idle"].contains(v.lowercased()) else { return "ask or idle" }; autoUpdateRestart = v.lowercased()
        case "font-thicken":
            if reset { fontThicken = defaults.fontThicken; return nil }
            guard let x = bool() else { return "true or false" }; fontThicken = x
        case "font-thicken-strength":
            if reset { fontThickenStrength = defaults.fontThickenStrength; return nil }
            guard let x = int(0...255) else { return "a whole number from 0 to 255" }; fontThickenStrength = x
        case "cursor-trail":
            if reset { cursorTrail = defaults.cursorTrail; return nil }
            guard let x = bool() else { return "true or false" }; cursorTrail = x
        case "cursor-trail-style":
            if reset { cursorTrailStyle = defaults.cursorTrailStyle; return nil }
            guard let x = TerminalRenderer.TrailStyle(rawValue: v.lowercased().replacingOccurrences(of: "_", with: "-")) else {
                return TerminalRenderer.TrailStyle.allCases.map(\.rawValue).joined(separator: ", ")
            }
            cursorTrailStyle = x
        case "cursor-blink-speed":
            if reset { cursorBlinkSpeed = defaults.cursorBlinkSpeed; return nil }
            guard let speed = BlinkSpeed(rawValue: v.lowercased()) else { return "program, off, slow, normal, fast or custom" }
            cursorBlinkSpeed = speed
        case "cursor-blink-interval":
            if reset { cursorBlinkInterval = defaults.cursorBlinkInterval; return nil }
            guard let x = int(100...2000) else { return "milliseconds, 100 to 2000" }; cursorBlinkInterval = x
        case "cursor-style-force":
            if reset { cursorStyleForce = defaults.cursorStyleForce; return nil }
            guard let x = bool() else { return "true or false" }; cursorStyleForce = x
        case "cursor-thickness":
            if reset { cursorThickness = defaults.cursorThickness; return nil }
            var text = v
            if text.hasSuffix("px") { text.removeLast(2) }
            guard let x = Double(text), x.isFinite, (0.5...3).contains(x) else { return "pixels from 0.5 to 3" }
            cursorThickness = x
        case "cursor-rounded":
            if reset { cursorRounded = defaults.cursorRounded; return nil }
            guard let x = bool() else { return "true or false" }; cursorRounded = x
        case "cursor-smooth":
            if reset { cursorSmooth = defaults.cursorSmooth; return nil }
            guard let x = bool() else { return "true or false" }; cursorSmooth = x
        case "bold-bright":
            if reset { boldBright = defaults.boldBright; return nil }
            guard let x = BoldBright(rawValue: v.lowercased()) else { return "off, always, light or dark" }
            boldBright = x
        case "closing-last-tab":
            if reset { closingLastTab = defaults.closingLastTab; return nil }
            switch v.lowercased() {
            case "close", "close-session": closingLastTab = .close
            case "keep", "keep-session": closingLastTab = .keep
            default: return "close or keep"
            }
        case "open-at-login":
            if reset { openAtLogin = defaults.openAtLogin; return nil }
            guard let x = bool() else { return "true or false" }; openAtLogin = x
        case "selection-round-corners":
            if reset { selectionRoundCorners = defaults.selectionRoundCorners; return nil }
            guard let x = bool() else { return "true or false" }; selectionRoundCorners = x
        case "copy-shine":
            if reset { copyShine = defaults.copyShine; return nil }
            guard let x = bool() else { return "true or false" }; copyShine = x
        case "bell-features":
            if reset { bellFeatures = defaults.bellFeatures; return nil }
            var features = defaults.bellFeatures, listed = Set<String>()
            for raw in v.split(separator: ",") {
                let item = raw.trimmingCharacters(in: .whitespaces).lowercased()
                var name = item.hasPrefix("no-") ? String(item.dropFirst(3)) : item
                guard ["system", "audio", "attention", "title", "border"].contains(name) else { return "unknown bell feature “\(name)”" }
                // Ghostty's audio is the alert sound here too: one feature, as
                // Settings shows it and writes it back.
                if name == "audio" { name = "system" }
                if item.hasPrefix("no-") { features.remove(name) } else { features.insert(name); listed.insert(name) }
            }
            // A plain list (no no-) means exactly those.
            if !v.contains("no-") { features = listed }
            bellFeatures = features
        case "window-padding-color":
            if reset { windowPaddingColor = defaults.windowPaddingColor; return nil }
            guard let color = TerminalRenderer.PaddingColor(rawValue: v) else { return "background, extend or extend-always" }
            windowPaddingColor = color
        case "scrollbar":
            if reset { scrollbar = defaults.scrollbar; return nil }
            guard ["system", "never"].contains(v) else { return "system or never" }; scrollbar = v
        case "auto-update":
            if reset { autoUpdate = defaults.autoUpdate; return nil }
            guard let x = AutoUpdate(rawValue: v) else { return "off, check or download" }; autoUpdate = x
        case "auto-update-channel":
            if reset { autoUpdateChannel = defaults.autoUpdateChannel; return nil }
            guard ["stable", "beta", ""].contains(v.lowercased()) else { return "stable or beta" }; autoUpdateChannel = v.lowercased()
        case "quick-terminal-hotkey":
            guard v.isEmpty || Shortcut(v) != nil else { return "not a shortcut (e.g. ctrl+grave_accent)" }
            quickTerminalHotkey = v
        case "quick-terminal-position":
            if reset { quickTerminalPosition = defaults.quickTerminalPosition; return nil }
            guard let x = QuickPosition(rawValue: v) else { return "top, bottom, left, right or center" }; quickTerminalPosition = x
        case "quick-terminal-size":
            if reset { quickTerminalSize = defaults.quickTerminalSize; return nil }
            let text = v.hasSuffix("%") ? String(v.dropLast()) : v
            guard var x = Double(text) else { return "a fraction like 0.4 or a percentage like 40%" }
            if v.hasSuffix("%") || x > 1 { x /= 100 }
            quickTerminalSize = min(1, max(0.2, x))
        case "quick-terminal-autohide":
            if reset { quickTerminalAutohide = defaults.quickTerminalAutohide; return nil }
            guard let x = bool() else { return "true or false" }; quickTerminalAutohide = x
        case "clipboard-write":
            if reset { clipboardWrite = defaults.clipboardWrite; return nil }
            guard ["allow", "deny"].contains(v) else { return "allow or deny" }
            clipboardWrite = v == "allow"
        case "clipboard-read":
            if reset { clipboardRead = defaults.clipboardRead; return nil }
            guard let x = ClipboardRead(rawValue: v) else { return "allow, ask or deny" }
            clipboardRead = x
        case "app-links":
            if reset { appLinks = defaults.appLinks; return nil }
            guard let x = AppLinks(rawValue: v) else { return "ask, allow or deny" }; appLinks = x
        case "secure-input-on-password":
            if reset { secureInputOnPassword = defaults.secureInputOnPassword; return nil }
            guard let x = bool() else { return "true or false" }; secureInputOnPassword = x
        case "markdown-rendered":
            if reset { markdownRendered = defaults.markdownRendered; return nil }
            guard let x = bool() else { return "true or false" }; markdownRendered = x
        case "edit-source-files":
            if reset { editSourceFiles = defaults.editSourceFiles; return nil }
            guard let x = bool() else { return "true or false" }; editSourceFiles = x
        case "editor-keymap":
            if reset { editorKeymap = defaults.editorKeymap; return nil }
            guard ["default", "vim"].contains(v) else { return "default or vim" }; editorKeymap = v
        case "jupyter":
            if reset { jupyter = defaults.jupyter; return nil }
            jupyter = (v as NSString).expandingTildeInPath
            return nil
        case "browser-search":
            if reset { browserSearch = defaults.browserSearch; return nil }
            guard v.contains("%s"), let u = URL(string: v.replacingOccurrences(of: "%s", with: "x")), ["http", "https"].contains(u.scheme ?? "") else {
                return "an http(s) address with %s for the words"
            }
            browserSearch = v
        case "browser-automation":
            if reset { browserAutomation = defaults.browserAutomation; return nil }
            guard let x = bool() else { return "true or false" }; browserAutomation = x
        case "remote-control":
            if reset { remoteControl = defaults.remoteControl; return nil }
            guard let x = bool() else { return "true or false" }; remoteControl = x
        case "surfaces":
            if reset { surfaces = defaults.surfaces; return nil }
            guard let x = bool() else { return "true or false" }; surfaces = x
        case "command-lenses":
            if reset { commandLenses = defaults.commandLenses; return nil }
            guard let x = CommandLenses.parseSetting(v) else {
                return "true, false, or some of " + CommandLenses.Kind.allCases.map(\.rawValue).joined(separator: ", ")
            }
            commandLenses = x
        case "program-resume":
            if reset { programResume = defaults.programResume; return nil }
            guard let x = bool() else { return "true or false" }; programResume = x
        case "program-resume-trust":
            if reset { programResumeTrust = []; return nil }
            // Repeatable, like font-family: one line each, a name once.
            guard ProgramResume.isProgramName(v) else {
                return "a bare command name (claude) or an absolute path, as the program reports itself"
            }
            if !programResumeTrust.contains(v) { programResumeTrust.append(v) }
        default:
            return "unknown key (libertty +show-config --default lists them)"
        }
        return nil
    }

    /// What a new config file starts as (Ghostty's template, for Libertty): it
    /// sets nothing, since every option has a sensible default.
    static func template(path: String) -> String {
        """
        # This is the configuration file for Libertty.
        #
        # This template file has been automatically created at the following
        # path since Libertty couldn't find any existing config file:
        #
        #   \(path)
        #
        # The template does not set any default options, since Libertty ships
        # with sensible defaults for all options. Only set the options you
        # actually need.
        #
        # Run `libertty +show-config --default --docs` to view a list of
        # all available config options and their default values.
        # `libertty +list-themes`, `libertty +list-fonts`, `libertty +list-keybinds` and
        # `libertty +list-actions` list the values some options take.
        #
        # Libertty reloads this file as soon as it is saved. You can also reload
        # it from the menu or with the bound key (default: Command + Shift + comma).
        # Scripts can change it with `libertty +set key=value`.

        # Config syntax crash course
        # ==========================
        # # The config file consists of simple key-value pairs,
        # # separated by equals signs.
        # font-family = Menlo
        # window-padding-x = 2
        #
        # # Spacing around the equals sign does not matter.
        # # All of these are identical:
        # key=value
        # key= value
        # key =value
        # key = value
        #
        # # Any line beginning with a # is a comment. It's not possible to put
        # # a comment after a config option, since it would be interpreted as a
        # # part of the value. For example, this will have a value of "#123abc":
        # background = #123abc
        #
        # # Empty values are used to reset config keys to default.
        # key =
        #
        # # Some config options have unique syntaxes for their value,
        # # which is explained in the docs for that config option.
        # # Just for example:
        # keybind = cmd+shift+k=clear_screen
        # theme = light:Catppuccin Latte,dark:Catppuccin Mocha

        """
    }
}

/// Whether the system is in Dark Mode, also outside a running app (the CLI).
enum SystemAppearance {
    static var isDark: Bool {
        if let app = NSApp {
            return app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }
}

/// Owns the live config: loads it (and its `config-file` includes), watches
/// the files, and notifies observers on the main thread when anything
/// changes. Settings and `libertty +set` write through `set`/`add`/`unset`,
/// which edit lines in place so comments and ordering survive.
final class ConfigStore {
    static let shared = ConfigStore()

    static var directory: URL {
        let base = configHome(ProcessInfo.processInfo.environment)
        let current = base.appendingPathComponent("libertty")
        // Libertty was called Lumen: a folder of that name (with a config in
        // it) becomes Libertty's, once — moved, nothing rewritten. Should
        // that fail, it's read where it is.
        let earlier = base.appendingPathComponent("lumen")
        let fm = FileManager.default
        if !fm.fileExists(atPath: current.path), fm.fileExists(atPath: earlier.appendingPathComponent("config").path),
           (try? fm.moveItem(at: earlier, to: current)) == nil {
            return earlier
        }
        return current
    }

    /// `$XDG_CONFIG_HOME`, else ~/.config. Empty or relative, it's ignored,
    /// as the XDG spec says: relative, `+set` from a shell would write
    /// ./libertty/config in whatever folder it was in.
    static func configHome(_ environment: [String: String]) -> URL {
        if let xdg = environment["XDG_CONFIG_HOME"], xdg.hasPrefix("/") { return URL(fileURLWithPath: xdg) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
    }

    private(set) var config = Config()
    /// The config as its files say, without what's being tried out.
    private(set) var savedConfig = Config()
    /// Settings tried out, not written (the command palette's pickers, the
    /// theme editor): observers see them over the files' until `endPreview`.
    private var previews: [(key: String, value: String)] = []
    private(set) var keybinds = Keybinds(entries: [])
    private(set) var warnings: [String] = []
    let url: URL

    private var observers: [UUID: (Config) -> Void] = [:]
    /// Files and folders watched, by path, with which file or folder each is.
    private var watchers: [String: (source: DispatchSourceFileSystemObject, identity: FileIdentity)] = [:]
    private var pendingReload: DispatchWorkItem?
    private var watching = false
    private var appearanceObservation: NSKeyValueObservation?
    private var lastFiles: [String: String] = [:]
    /// The themes the config names, light and dark, as their files say.
    private var lastThemes: [Theme] = []
    /// Reload Config is notifying: panes go back to `font-size` too.
    private(set) var reloadingByRequest = false

    private init() {
        url = Self.directory.appendingPathComponent("config")
        reload()
    }

    /// A store of another file, never watched (unit tests edit a file of their own).
    init(url: URL, watch: Bool) {
        self.url = url
        reload()
    }

    var theme: Theme { config.resolvedTheme }

    /// Call `handler` now and on every change until the returned token is released.
    func observe(_ handler: @escaping (Config) -> Void) -> AnyObject {
        if !watching {
            watching = true
            watchFiles(themes: Self.requestedTheme(in: lastFiles.keys.map { URL(fileURLWithPath: $0) }, lastFiles) ?? config.theme)
        }
        // `theme = light:A,dark:B` follows the system appearance.
        if appearanceObservation == nil, let app = NSApp {
            appearanceObservation = app.observe(\.effectiveAppearance) { _, _ in
                DispatchQueue.main.async { ConfigStore.shared.notify() }
            }
        }
        let id = UUID()
        observers[id] = handler
        handler(config)
        return Token { [weak self] in self?.observers[id] = nil }
    }

    private final class Token {
        let cancel: () -> Void
        init(_ cancel: @escaping () -> Void) { self.cancel = cancel }
        deinit { cancel() }
    }

    /// Re-read every file — and the theme files the config names. Observers
    /// hear about it only when something changed, unless `force`.
    func reload(force: Bool = false) {
        ThemeLibrary.shared.invalidate()
        let (parsed, problems, files) = Config.load(url)
        var contents: [String: String] = [:]
        for f in files { contents[f.path] = (try? String(contentsOf: f, encoding: .utf8)) ?? "" }
        let themes = [parsed.resolvedTheme(dark: false), parsed.resolvedTheme(dark: true)]
        let changed = contents != lastFiles || parsed != savedConfig || problems != warnings || themes != lastThemes
        lastFiles = contents
        lastThemes = themes
        // What to watch follows what was read, every time (a file written
        // anew is another file; a theme briefly gone may be back).
        if watching { watchFiles(themes: Self.requestedTheme(in: files, contents) ?? parsed.theme) }
        guard force || changed else { return }
        warnings = problems
        savedConfig = parsed
        config = previewed(parsed)
        SSHAgent.keep(config)
        SSHProxy.keep(config)
        keybinds = parsed.keybindTable
        notify()
    }

    // MARK: Trying settings out

    /// Show every window `settings` (a key may repeat: `palette`) over the
    /// files' own, without writing them; replaces what was tried before.
    func preview(_ settings: [(key: String, value: String)]) {
        previews = settings
        let next = previewed(savedConfig)
        guard next != config else { return }
        config = next
        SSHAgent.keep(config)
        SSHProxy.keep(config)
        notify()
    }

    func preview(_ key: String, _ value: String) { preview([(key, value)]) }

    /// Back to the files' settings.
    func endPreview() {
        guard !previews.isEmpty else { return }
        previews = []
        guard config != savedConfig else { return }
        config = savedConfig
        SSHAgent.keep(config)
        SSHProxy.keep(config)
        notify()
    }

    var isPreviewing: Bool { !previews.isEmpty }

    private func previewed(_ base: Config) -> Config {
        guard !previews.isEmpty else { return base }
        var c = base
        // A repeatable key tried out replaces the files' lines of it (a
        // font tried out, the first: its fallbacks stay).
        for key in Set(previews.map(\.key)) where Config.repeatable.contains(key) && key != "font-family" { _ = c.set(key, "") }
        for (key, value) in previews {
            if key == "font-family" { c.setPrimaryFont(value) } else { _ = c.set(key, value) }
        }
        return c
    }

    func notify() {
        for handler in observers.values { handler(config) }
    }

    /// Libertty ▸ Reload Configuration: everything again, from the files as
    /// they are, the text size of every pane too (⌘+/⌘- zoom ends).
    func reloadByRequest() {
        reloadingByRequest = true
        defer { reloadingByRequest = false }
        reload(force: true)
    }

    // MARK: Editing the file

    /// Set `key` (replacing its line in place), or with nil remove it.
    /// For repeatable keys this replaces every line with one.
    func set(_ key: String, _ value: String?) {
        // One line each, whoever writes it (Config.lineProblem).
        if let value, Config.lineProblem(key + value) != nil { return }
        if key == "font-family" { return setPrimaryFont(value ?? "") }
        edit { Self.replace(key, with: value, in: &$0) }
    }

    /// One selection in Settings updates the two existing trail keys in one file write.
    func setCursorShader(_ style: TerminalRenderer.TrailStyle?) -> Bool {
        edit { lines in
            Self.replace("cursor-trail", with: style == nil ? "false" : "true", in: &lines)
            if let style { Self.replace("cursor-trail-style", with: style.rawValue, in: &lines) }
        }
    }

    private static func replace(_ key: String, with value: String?, in lines: inout [String]) {
        if let i = lines.firstIndex(where: { Self.key(of: $0) == key }) {
            if let value { lines[i] = "\(key) = \(value)" } else { lines.remove(at: i) }
            // A key set twice: the first now wins; drop the stale later ones.
            lines = lines.enumerated().filter { $0.offset <= i || Self.key(of: $0.element) != key }.map(\.element)
            if value == nil { lines.removeAll { Self.key(of: $0) == key } }
        } else if let value {
            Self.append("\(key) = \(value)", to: &lines)
        }
    }

    /// The font (Settings, the palette's picker, `+set font-family=`): the
    /// first `font-family` line, the fallbacks' lines after it as they were.
    private func setPrimaryFont(_ family: String) {
        var probe = savedConfig
        probe.setPrimaryFont(family)
        edit { lines in
            guard let primary = probe.fontFamilies.first else {
                lines.removeAll { Self.key(of: $0) == "font-family" }
                return
            }
            // The font is the first line naming one after the last empty one.
            var first: Int?, last: Int?
            for (i, line) in lines.enumerated() where Self.key(of: line) == "font-family" {
                last = i
                if Self.value(of: line).isEmpty { first = nil } else if first == nil { first = i }
            }
            if let first { lines[first] = "font-family = \(primary)" }
            else if let last { lines.insert("font-family = \(primary)", at: last + 1) }
            else { Self.append("font-family = \(primary)", to: &lines) }
        }
    }

    /// Write `key = value` as `libertty +set` and set_setting do. A key of
    /// many lines (a keybind, a palette color, a font feature each) gets
    /// this one in place of the line for the same keys, color or feature,
    /// and keeps the others — `set` would leave one line of it in all. Any
    /// other key is set in place.
    func put(_ key: String, _ value: String) {
        guard ["keybind", "palette", "font-feature"].contains(key), !value.isEmpty else {
            return set(key, value.isEmpty ? nil : value)
        }
        let same: (String) -> Bool
        switch key {
        case "keybind":
            guard let (keys, _, isGlobal) = Keybinds.parse(value) else { return add(key, value) }
            same = { v in Keybinds.parse(v).map { $0.0 == keys && $0.2 == isGlobal } ?? false }
        case "palette":
            func index(_ v: String) -> Int? { v.split(separator: "=").first.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } }
            same = { index($0) != nil && index($0) == index(value) }
        default:
            same = { $0 == value }
        }
        guard Config.lineProblem(key + value) == nil else { return }
        edit { lines in
            lines.removeAll { Self.key(of: $0) == key && same(Self.value(of: $0)) }
            Self.append("\(key) = \(value)", to: &lines)
        }
    }

    /// Append another line for a repeatable key (`keybind`, `palette`).
    func add(_ key: String, _ value: String) {
        guard Config.lineProblem(key + value) == nil else { return }
        edit { lines in Self.append("\(key) = \(value)", to: &lines) }
    }

    /// Lines at the end of the file, a blank line before them (`+import-ghostty`).
    /// False if the file couldn't be written.
    @discardableResult
    func appendBlock(_ block: [String]) -> Bool {
        edit { lines in
            while lines.last == "" { lines.removeLast() }
            if !lines.isEmpty { lines.append("") }
            lines += block
            lines.append("")
        }
    }

    /// The keys the file sets itself, and its lines of repeatable keys.
    var fileEntries: (keys: Set<String>, lines: Set<String>) {
        let lines = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).map(String.init)
        var keys = Set<String>(), repeated = Set<String>()
        for line in lines {
            guard let key = Self.key(of: line) else { continue }
            keys.insert(key)
            if Config.repeatable.contains(key) { repeated.insert("\(key) = \(Self.value(of: line))") }
        }
        return (keys, repeated)
    }

    /// Remove lines of `key`; for repeatable keys, only those whose value
    /// matches `where` when given.
    func unset(_ key: String, where match: ((String) -> Bool)? = nil) {
        edit { lines in
            lines.removeAll { line in
                guard Self.key(of: line) == key else { return false }
                return match.map { $0(Self.value(of: line)) } ?? true
            }
        }
    }

    /// Rebind `action` to `trigger` (nil: leave it unbound), keeping the
    /// file tidy: earlier user lines for the same trigger or action go
    /// (a sequence bound to the action too).
    func rebind(_ action: Action, from old: Trigger?, to new: Trigger?) {
        edit { lines in
            lines.removeAll { line in
                guard Self.key(of: line) == "keybind", let (keys, a, isGlobal) = Keybinds.parse(Self.value(of: line)),
                      !isGlobal else { return false }
                return keys == old.map { [$0] } || keys == new.map { [$0] } || a == action
            }
            // Every key the action still has goes too: a default's second
            // (⌘↩ and ⌃⌘F both toggle full screen) would stay the action's,
            // shown in the menu and the recorder in place of the new one.
            let left = Keybinds(entries: lines.compactMap { Self.key(of: $0) == "keybind" ? Self.value(of: $0) : nil })
            var unbound = left.local.filter { $0.action == action }.map(\.trigger)
            if let old, !unbound.contains(old), Keybinds(entries: []).local.contains(where: { $0.trigger == old }) {
                unbound.append(old)
            }
            for trigger in unbound where trigger != new {
                Self.append("keybind = \(trigger.configString)=unbind", to: &lines)
            }
            if let new { Self.append("keybind = \(new.configString)=\(action.configString)", to: &lines) }
        }
    }

    /// Create the file from the commented template if it doesn't exist yet.
    func ensureFile() {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        write(Config.template(path: url.path))
    }

    /// Change the file's lines; a new file starts from the template. One
    /// that's there but can't be read as text is left alone (false).
    @discardableResult
    private func edit(_ change: (inout [String]) -> Void) -> Bool {
        let text: String
        if let read = try? String(contentsOf: url, encoding: .utf8) {
            text = read
        } else if FileManager.default.fileExists(atPath: url.path) {
            return false
        } else {
            text = Config.template(path: url.path)
        }
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        change(&lines)
        // In the file's own line endings (its first one's): CRLF and a lone
        // CR stay what they were.
        let ending = text.first(where: \.isNewline).map { ["\r\n", "\r"].contains($0) ? String($0) : "\n" } ?? "\n"
        return write(lines.joined(separator: ending))
    }

    private static func append(_ line: String, to lines: inout [String]) {
        while lines.last == "" { lines.removeLast() }
        lines.append(line)
        lines.append("")
    }

    static func key(of line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard !t.hasPrefix("#"), let eq = t.firstIndex(of: "=") else { return nil }
        return t[..<eq].trimmingCharacters(in: .whitespaces)
    }

    static func value(of line: String) -> String {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard let eq = t.firstIndex(of: "=") else { return "" }
        return t[t.index(after: eq)...].trimmingCharacters(in: .whitespaces)
    }

    @discardableResult
    private func write(_ text: String) -> Bool {
        // A link (a config kept with your dotfiles): the file it names. A new
        // file written in place of the link would cut it.
        let target = url.resolvingSymlinksInPath()
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let written = (try? text.write(to: target, atomically: true, encoding: .utf8)) != nil
        reload()
        return written
    }

    // MARK: Watching

    /// Watch the files read and the theme files `themes` names, and the
    /// folders they're in: a file written in place (VS Code, nano, `>>`)
    /// tells its own watcher, one replaced by a new file (most editors, a
    /// save that deletes first) its folder's — the new file is watched
    /// after the reload that causes. Every event, from any of them, reloads
    /// once, a moment after the last.
    private func watchFiles(themes: ThemeSpec) {
        var files = Set(lastFiles.keys)
        for name in [themes.light, themes.dark] where Theme.builtIn(name) == nil {
            if let url = ThemeLibrary.shared.url(for: name) { files.insert(url.path) }
            // Not there now: its folder tells when it is.
            else if name.hasPrefix("/") || name.hasPrefix("~") {
                files.insert((name as NSString).expandingTildeInPath)
            }
        }
        var folders = Set([url.deletingLastPathComponent().path, Self.directory.appendingPathComponent("themes").path])
        for path in files { folders.insert((path as NSString).deletingLastPathComponent) }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var newFile = false
        for path in folders.union(files) {
            var info = stat()
            guard stat(path, &info) == 0 else {
                // Gone (for now): its folder's watcher covers it.
                if let old = watchers.removeValue(forKey: path) { old.source.cancel() }
                continue
            }
            let identity = FileIdentity(device: info.st_dev, inode: info.st_ino)
            if let watcher = watchers[path] {
                if watcher.identity == identity { continue }
                watcher.source.cancel()
            }
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                                                                   eventMask: [.write, .extend, .attrib, .delete, .rename], queue: .main)
            source.setEventHandler { [weak self] in self?.reloadSoon() }
            source.setCancelHandler { close(fd) }
            source.resume()
            watchers[path] = (source, identity)
            if files.contains(path) { newFile = true }
        }
        // A file just made may have been read before it was written: once
        // more, now that its writes reach its watcher.
        if newFile { reloadSoon() }
        for (path, watcher) in watchers where !folders.contains(path) && !files.contains(path) {
            watcher.source.cancel()
            watchers[path] = nil
        }
    }

    /// The theme the files ask for, the last `theme =` line read — also
    /// one refused because its file isn't there (an editor saving it anew):
    /// watched all the same, so it's taken once it's back.
    private static func requestedTheme(in files: [URL], _ contents: [String: String]) -> ThemeSpec? {
        var spec: ThemeSpec?
        for file in files {
            for line in (contents[file.path] ?? "").split(whereSeparator: \.isNewline).map(String.init)
            where key(of: line) == "theme" {
                var v = value(of: line)
                if v.count >= 2, v.hasPrefix("\""), v.hasSuffix("\"") { v = String(v.dropFirst().dropLast()) }
                spec = v.isEmpty ? nil : ThemeSpec(v) ?? spec
            }
        }
        return spec
    }

    private struct FileIdentity: Equatable {
        var device: dev_t
        var inode: ino_t
    }

    /// One reload a moment after the last of a burst of events.
    private func reloadSoon() {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reload() }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }
}
