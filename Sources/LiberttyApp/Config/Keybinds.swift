import AppKit
import Carbon.HIToolbox

/// Key names shared by keybinds and global hotkeys, Ghostty-compatible
/// (`a`, `grave`/`backquote`, `equal`, `plus`, `arrow_left`/`left`, `f5`...).
/// Each key has a character, used to match presses on the current keyboard
/// layout and as the menu key equivalent, and a physical key code where one
/// exists, which Carbon's global hotkeys need.
struct KeyName {
    let names: [String]  // canonical first, then aliases
    let code: Int?
    let character: String
    /// Keys that don't type a character: matched by key code, not by layout.
    let isSpecial: Bool

    var name: String { names[0] }

    static let all: [KeyName] = {
        func ch(_ names: [String], _ code: Int?, _ c: String) -> KeyName {
            KeyName(names: names, code: code, character: c, isSpecial: false)
        }
        func sp(_ names: [String], _ code: Int, _ c: Int) -> KeyName {
            KeyName(names: names, code: code, character: String(Character(Unicode.Scalar(UInt32(c))!)), isSpecial: true)
        }
        let letters = [kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G,
                       kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N,
                       kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U,
                       kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z]
        let digits = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
                      kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        var k: [KeyName] = []
        for (i, code) in letters.enumerated() {
            let c = String(Character(Unicode.Scalar(UInt8(ascii: "a") + UInt8(i))))
            k.append(ch([c], code, c))
        }
        for (i, code) in digits.enumerated() { k.append(ch(["\(i)", "digit_\(i)"], code, "\(i)")) }
        k += [
            ch(["grave", "backquote", "grave_accent", "`"], kVK_ANSI_Grave, "`"),
            ch(["minus", "-"], kVK_ANSI_Minus, "-"), ch(["equal", "="], kVK_ANSI_Equal, "="),
            ch(["plus", "+"], nil, "+"),
            ch(["comma", ","], kVK_ANSI_Comma, ","), ch(["period", "."], kVK_ANSI_Period, "."),
            ch(["slash", "/"], kVK_ANSI_Slash, "/"), ch(["semicolon", ";"], kVK_ANSI_Semicolon, ";"),
            ch(["quote", "apostrophe", "'"], kVK_ANSI_Quote, "'"),
            ch(["bracket_left", "left_bracket", "["], kVK_ANSI_LeftBracket, "["),
            ch(["bracket_right", "right_bracket", "]"], kVK_ANSI_RightBracket, "]"),
            ch(["backslash", "\\"], kVK_ANSI_Backslash, "\\"),
            sp(["space"], kVK_Space, 0x20), sp(["tab"], kVK_Tab, 0x09),
            sp(["enter", "return"], kVK_Return, 0x0D), sp(["escape", "esc"], kVK_Escape, 0x1B),
            sp(["backspace"], kVK_Delete, 0x08), sp(["delete"], kVK_ForwardDelete, NSDeleteFunctionKey),
            sp(["arrow_left", "left"], kVK_LeftArrow, NSLeftArrowFunctionKey),
            sp(["arrow_right", "right"], kVK_RightArrow, NSRightArrowFunctionKey),
            sp(["arrow_up", "up"], kVK_UpArrow, NSUpArrowFunctionKey),
            sp(["arrow_down", "down"], kVK_DownArrow, NSDownArrowFunctionKey),
            sp(["home"], kVK_Home, NSHomeFunctionKey), sp(["end"], kVK_End, NSEndFunctionKey),
            sp(["page_up"], kVK_PageUp, NSPageUpFunctionKey), sp(["page_down"], kVK_PageDown, NSPageDownFunctionKey),
        ]
        let fkeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                     kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        for (i, code) in fkeys.enumerated() { k.append(sp(["f\(i + 1)"], code, NSF1FunctionKey + i)) }
        return k
    }()

    private static let byName: [String: KeyName] = {
        var d: [String: KeyName] = [:]
        for key in all { for n in key.names { d[n] = key } }
        return d
    }()
    private static let byCode: [Int: KeyName] = {
        var d: [Int: KeyName] = [:]
        for key in all { if let c = key.code, d[c] == nil { d[c] = key } }
        return d
    }()
    private static let byCharacter: [String: KeyName] = {
        var d: [String: KeyName] = [:]
        for key in all where !key.isSpecial { d[key.character] = key }
        return d
    }()

    static func named(_ name: String) -> KeyName? { byName[name.lowercased()] ?? byName[name] }
    static func code(_ code: Int) -> KeyName? { byCode[code] }
    static func character(_ c: String) -> KeyName? { byCharacter[c.lowercased()] }

    var isFunctionKey: Bool { name.count > 1 && name.hasPrefix("f") && Int(name.dropFirst()) != nil }

    /// Shown in menus and Settings.
    var symbol: String {
        let symbols = ["grave": "`", "space": "Space", "tab": "⇥", "enter": "↩", "escape": "⎋",
                       "backspace": "⌫", "delete": "⌦", "arrow_left": "←", "arrow_right": "→", "arrow_up": "↑",
                       "arrow_down": "↓", "home": "↖", "end": "↘", "page_up": "⇞", "page_down": "⇟"]
        return symbols[name] ?? (isSpecial ? name.uppercased() : character.uppercased())
    }
}

let modifierNames: [String: NSEvent.ModifierFlags] = [
    "ctrl": .control, "control": .control,
    "alt": .option, "opt": .option, "option": .option,
    "shift": .shift,
    "cmd": .command, "command": .command, "super": .command,
]

private let relevantModifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

func modifierSymbols(_ m: NSEvent.ModifierFlags) -> String {
    (m.contains(.control) ? "⌃" : "") + (m.contains(.option) ? "⌥" : "")
        + (m.contains(.shift) ? "⇧" : "") + (m.contains(.command) ? "⌘" : "")
}

func modifierConfigNames(_ m: NSEvent.ModifierFlags) -> [String] {
    var parts: [String] = []
    // The order people write them in: ctrl+alt+t, cmd+shift+d.
    if m.contains(.control) { parts.append("ctrl") }
    if m.contains(.option) { parts.append("alt") }
    if m.contains(.command) { parts.append("cmd") }
    if m.contains(.shift) { parts.append("shift") }
    return parts
}

/// A key press that triggers a keybind: `cmd+shift+d`, `ctrl+grave`, `f5`.
struct Trigger: Hashable {
    let key: String  // canonical KeyName.name
    let modifiers: UInt  // NSEvent.ModifierFlags raw value, relevant bits only

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }
    var keyName: KeyName { KeyName.named(key)! }

    init(key: KeyName, modifiers: NSEvent.ModifierFlags) {
        self.key = key.name
        self.modifiers = modifiers.intersection(relevantModifiers).rawValue
    }

    init?(_ text: String) {
        // "cmd+plus" and "cmd++": a trailing "+" is the key itself.
        var spec = text.trimmingCharacters(in: .whitespaces)
        var parts: [String]
        if spec.hasSuffix("++") || spec == "+" {
            spec.removeLast()
            parts = spec.split(separator: "+").map(String.init) + ["+"]
        } else {
            parts = spec.split(separator: "+").map(String.init)
        }
        parts = parts.map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last, let key = KeyName.named(last) else { return nil }
        var mods: NSEvent.ModifierFlags = []
        for name in parts.dropLast() {
            guard let flag = modifierNames[name.lowercased()] else { return nil }
            mods.insert(flag)
        }
        self.init(key: key, modifiers: mods)
    }

    /// The trigger a key press spells, read on the current keyboard layout
    /// (so `cmd+d` is the key that types "d", on Dvorak too).
    init?(event: NSEvent) {
        guard let key = Self.keyName(of: event) else { return nil }
        self.init(key: key, modifiers: event.modifierFlags)
    }

    private static func keyName(of event: NSEvent) -> KeyName? {
        keyName(code: Int(event.keyCode), typedAlone: event.characters(byApplyingModifiers: []))
    }

    /// The key of key code `code`, which types `typedAlone` without
    /// modifiers on the current layout: by that character, so `cmd+d` is
    /// the key that types "d" on Dvorak too. A character no key name has
    /// (Russian "и", Greek "β", AZERTY's "&"): the US key in its place, as
    /// Ghostty matches it, so ctrl+b and cmd+1 work on every layout.
    static func keyName(code: Int, typedAlone: String?) -> KeyName? {
        if let named = KeyName.code(code), named.isSpecial { return named }
        if let c = typedAlone, c.count == 1, let key = KeyName.character(c) { return key }
        return KeyName.code(code)
    }

    /// Every trigger a press could match, most specific first: `cmd+shift+=`
    /// is also `cmd++` on layouts where Shift+= types "+".
    static func candidates(for event: NSEvent) -> [Trigger] {
        guard let key = keyName(of: event) else { return [] }
        var list = [Trigger(key: key, modifiers: event.modifierFlags)]
        if !key.isSpecial, event.modifierFlags.contains(.shift),
           let shifted = event.characters(byApplyingModifiers: [.shift]), shifted.count == 1,
           let shiftedKey = KeyName.character(shifted), shiftedKey.name != key.name {
            list.append(Trigger(key: shiftedKey, modifiers: event.modifierFlags.subtracting(.shift)))
        }
        return list
    }

    var configString: String { (modifierConfigNames(flags) + [key]).joined(separator: "+") }
    var displayString: String { modifierSymbols(flags) + keyName.symbol }

    /// For NSMenuItem: the key equivalent string and its modifier mask.
    var menuEquivalent: (String, NSEvent.ModifierFlags) { (keyName.character, flags) }

    /// The physical-key form Carbon's global hotkeys need, if the key has one.
    var shortcut: Shortcut? {
        guard let code = keyName.code else { return nil }
        return Shortcut(keyCode: UInt32(code), modifiers: flags)
    }

    /// `ctrl+b>v`: keys pressed one after another, Ghostty's `>` (tmux's
    /// prefix key). A single trigger is a sequence of one.
    static func sequence(_ text: String) -> [Trigger]? {
        let keys = text.split(separator: ">", omittingEmptySubsequences: false).map { Trigger(String($0)) }
        guard !keys.isEmpty, !keys.contains(nil) else { return nil }
        return keys.compactMap { $0 }
    }
}

extension Array where Element == Trigger {
    /// As the config file has them: `ctrl+b>v`.
    var configString: String { map(\.configString).joined(separator: ">") }
    /// As the command palette and Settings show them: "⌃B V".
    var displayString: String { map(\.displayString).joined(separator: " ") }
}

// MARK: - Actions

/// What a keybind does. Names and arguments are Ghostty's keybind actions,
/// so bindings copy between the two.
enum Action: Equatable {
    enum Direction: String, CaseIterable { case left, right, up, down }
    enum SplitTarget: Equatable { case direction(Direction), previous, next }
    /// Where Fork Conversation puts the fork.
    enum ForkPlace: String, CaseIterable { case split, tab, window }

    case newWindow, newTab, newSplit(Direction), newSplitAuto
    case closeSurface, closeTab, closeWindow, closeAllWindows
    case previousTab, nextTab, gotoTab(Int), lastTab
    case gotoSplit(SplitTarget), resizeSplit(Direction, Int), swapSplit(Direction), equalizeSplits, toggleSplitZoom
    case increaseFontSize(Double), decreaseFontSize(Double), resetFontSize
    case copyToClipboard, pasteFromClipboard, selectAll, clearScreen, resetInputModes
    /// Files (or photos and videos from Photos) picked in a panel, typed into the pane as a drop types them.
    case insertFile, insertPhoto
    case scrollToTop, scrollToBottom, scrollPageUp, scrollPageDown, scrollPageLines(Int), jumpToPrompt(Int)
    case text(String), csi(String), esc(String)
    case promptSurfaceTitle, promptTabTitle, toggleReadonly
    case startSearch, endSearch, searchSelection, navigateSearch(next: Bool)
    case toggleSidebar, toggleInspector, toggleMarkdownSource, toggleEditor
    case toggleFullscreen, toggleVisibility, toggleWindowFloatOnTop, resetWindowSize, toggleSecureInput
    case toggleCommandPalette, toggleQuickTerminal, toggleTabOverview, connectToHost, togglePictureInPicture
    /// Focus history: back to where focus was (`focus_back`, further each
    /// press), forward again along that walk (`focus_forward`), or back and
    /// forth with it (`focus_recent`).
    case focusBack(FocusHistory.Level), focusForward(FocusHistory.Level), focusRecent(FocusHistory.Level)
    case gotoPane, gotoAttention, resumeConversation, newTabInWorktree, toggleAppearance, gotoDirectory, showTabs(TabActivity), restartSurface, parkSurface, unparkSurface, floatSurface
    case newFloatingPane, toggleFloatingPanes
    case moveSurfaceToNewTab, moveSurfaceToNewWindow, moveSurfaceToTab(Int), moveTabToNewWindow
    case newWorkspace, renameWorkspace, closeWorkspace, nextWorkspace, previousWorkspace, gotoWorkspace(Int)
    case openGit, openBrowser, focusAddress, openTasks, newCanvas, openProfiler, openBoard, openPlugins, openScreen
    case toggleBroadcastInput, toggleTabMute, toggleTabUnread, copyCommandOutput, writeScrollbackFile(String), writeSelectionFile(String)
    case toggleCopyMode, toggleHintMode, quickLook
    case showCompletions, clearAutocompleteHistory
    case undo, redo
    case toggleComposer, togglePromptQueue, forkConversation(ForkPlace)
    case openSettings, openConfig, reloadConfig, openThemeEditor, quit
    /// A setting changed and kept (`SettingActions`): a switch flipped, a
    /// choice cycled, a number stepped (nil: by its Settings control's own
    /// step), a value set, or the setting back to its default.
    case toggleSetting(String), cycleSetting(String, [String]), resetSetting(String), setSetting(String, String)
    case increaseSetting(String, Double?), decreaseSetting(String, Double?)
    case ignore, unbind

    /// Actions without an argument, by Ghostty name.
    private static let simple: [(String, Action)] = [
        ("new_window", .newWindow), ("new_tab", .newTab),
        ("close_surface", .closeSurface), ("close_tab", .closeTab), ("close_window", .closeWindow),
        ("close_all_windows", .closeAllWindows),
        ("previous_tab", .previousTab), ("next_tab", .nextTab), ("last_tab", .lastTab),
        ("equalize_splits", .equalizeSplits), ("toggle_split_zoom", .toggleSplitZoom),
        ("reset_font_size", .resetFontSize),
        ("copy_to_clipboard", .copyToClipboard), ("paste_from_clipboard", .pasteFromClipboard),
        ("select_all", .selectAll), ("clear_screen", .clearScreen),
        ("reset_input_modes", .resetInputModes),
        ("insert_file", .insertFile), ("insert_photo", .insertPhoto),
        ("scroll_to_top", .scrollToTop), ("scroll_to_bottom", .scrollToBottom),
        ("scroll_page_up", .scrollPageUp), ("scroll_page_down", .scrollPageDown),
        ("prompt_surface_title", .promptSurfaceTitle), ("prompt_tab_title", .promptTabTitle),
        ("toggle_readonly", .toggleReadonly),
        ("start_search", .startSearch), ("end_search", .endSearch), ("search_selection", .searchSelection),
        ("toggle_sidebar", .toggleSidebar), ("toggle_inspector", .toggleInspector),
        ("toggle_markdown_source", .toggleMarkdownSource), ("toggle_editor", .toggleEditor),
        ("toggle_fullscreen", .toggleFullscreen), ("toggle_visibility", .toggleVisibility),
        ("toggle_window_float_on_top", .toggleWindowFloatOnTop), ("reset_window_size", .resetWindowSize),
        ("toggle_secure_input", .toggleSecureInput),
        ("toggle_command_palette", .toggleCommandPalette), ("toggle_quick_terminal", .toggleQuickTerminal),
        ("toggle_tab_overview", .toggleTabOverview), ("connect_to_host", .connectToHost),
        ("goto_pane", .gotoPane), ("goto_attention", .gotoAttention), ("resume_conversation", .resumeConversation), ("new_tab_in_worktree", .newTabInWorktree), ("toggle_appearance", .toggleAppearance), ("go_to_directory", .gotoDirectory), ("restart_surface", .restartSurface),
        ("park_surface", .parkSurface), ("unpark_surface", .unparkSurface), ("float_surface", .floatSurface),
        ("new_floating_pane", .newFloatingPane), ("toggle_floating_panes", .toggleFloatingPanes),
        ("move_surface_to_new_tab", .moveSurfaceToNewTab), ("move_surface_to_new_window", .moveSurfaceToNewWindow),
        ("move_tab_to_new_window", .moveTabToNewWindow),
        ("new_workspace", .newWorkspace), ("rename_workspace", .renameWorkspace), ("close_workspace", .closeWorkspace),
        ("next_workspace", .nextWorkspace), ("previous_workspace", .previousWorkspace),
        ("open_git", .openGit), ("open_browser", .openBrowser), ("focus_address", .focusAddress), ("open_tasks", .openTasks), ("new_canvas", .newCanvas), ("open_profiler", .openProfiler), ("open_board", .openBoard), ("open_plugins", .openPlugins), ("open_screen", .openScreen),
        ("toggle_picture_in_picture", .togglePictureInPicture),
        ("toggle_broadcast_input", .toggleBroadcastInput), ("toggle_tab_mute", .toggleTabMute), ("toggle_tab_unread", .toggleTabUnread), ("copy_command_output", .copyCommandOutput),
        ("toggle_copy_mode", .toggleCopyMode), ("toggle_hint_mode", .toggleHintMode),
        ("quick_look", .quickLook),
        ("show_completions", .showCompletions), ("clear_autocomplete_history", .clearAutocompleteHistory),
        ("undo", .undo), ("redo", .redo),
        ("toggle_composer", .toggleComposer), ("toggle_prompt_queue", .togglePromptQueue),
        ("open_settings", .openSettings), ("open_config", .openConfig), ("reload_config", .reloadConfig), ("open_theme_editor", .openThemeEditor), ("quit", .quit),
        ("ignore", .ignore), ("unbind", .unbind),
    ]

    init?(_ text: String) {
        let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
        let name = parts.first?.trimmingCharacters(in: .whitespaces) ?? ""
        let arg = parts.count > 1 ? parts[1] : nil
        if let (_, action) = Self.simple.first(where: { $0.0 == name }) {
            guard arg == nil || action == .copyToClipboard else { return nil }  // copy_to_clipboard:mixed
            self = action
            return
        }
        func direction() -> Direction? {
            guard let a = arg?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
            return a == "auto" ? .right : a == "top" ? .up : a == "bottom" ? .down : Direction(rawValue: a)
        }
        func number(_ fallback: Double) -> Double? { arg.map { Double($0.trimmingCharacters(in: .whitespaces)) } ?? fallback }
        func integer() -> Int? { arg.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } }
        switch name {
        case "new_split":
            // Ghostty's `auto`: along the pane's longer side (Rex's Split Pane Best Fit).
            if arg?.trimmingCharacters(in: .whitespaces).lowercased() == "auto" { self = .newSplitAuto; return }
            guard let d = arg == nil ? .right : direction() else { return nil }; self = .newSplit(d)
        case "goto_tab": guard let n = integer(), n > 0 else { return nil }; self = .gotoTab(n)
        case "goto_workspace": guard let n = integer(), n > 0 else { return nil }; self = .gotoWorkspace(n)
        case "show_tabs":
            guard let a = arg?.trimmingCharacters(in: .whitespaces).lowercased(), let activity = TabActivity(rawValue: a) else { return nil }
            self = .showTabs(activity)
        case "move_surface_to_tab": guard let n = integer(), n > 0 else { return nil }; self = .moveSurfaceToTab(n)
        case "focus_back", "focus_forward", "focus_recent":
            // Without an argument: from pane to pane.
            guard let level = FocusHistory.Level(rawValue: arg?.trimmingCharacters(in: .whitespaces).lowercased() ?? "pane")
            else { return nil }
            switch name {
            case "focus_back": self = .focusBack(level)
            case "focus_forward": self = .focusForward(level)
            default: self = .focusRecent(level)
            }
        case "fork_conversation":
            guard let place = arg == nil ? .split : ForkPlace(rawValue: arg!.trimmingCharacters(in: .whitespaces).lowercased())
            else { return nil }
            self = .forkConversation(place)
        case "write_scrollback_file", "write_selection_file":
            let then = arg?.trimmingCharacters(in: .whitespaces).lowercased() ?? "open"
            guard ["open", "copy", "paste", "save"].contains(then) else { return nil }
            self = name == "write_scrollback_file" ? .writeScrollbackFile(then) : .writeSelectionFile(then)
        case "navigate_search":
            switch arg?.lowercased() {
            case "next": self = .navigateSearch(next: true)
            case "previous": self = .navigateSearch(next: false)
            default: return nil
            }
        case "goto_split":
            switch arg?.lowercased() {
            case "previous": self = .gotoSplit(.previous)
            case "next": self = .gotoSplit(.next)
            default: guard let d = direction() else { return nil }; self = .gotoSplit(.direction(d))
            }
        case "resize_split":
            guard let a = arg else { return nil }
            let p = a.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard let d = p.first.flatMap(Direction.init(rawValue:)) else { return nil }
            let amount = p.count > 1 ? Int(p[1]) : 10
            guard let amount, amount > 0 else { return nil }
            self = .resizeSplit(d, amount)
        case "swap_split":
            // The pane goto_split goes to, and the two trade places.
            guard let a = arg?.trimmingCharacters(in: .whitespaces), let d = Direction(rawValue: a.lowercased())
            else { return nil }
            self = .swapSplit(d)
        case "increase_font_size": guard let n = number(1), n > 0 else { return nil }; self = .increaseFontSize(n)
        case "decrease_font_size": guard let n = number(1), n > 0 else { return nil }; self = .decreaseFontSize(n)
        case "scroll_page_lines": guard let n = integer(), n != 0 else { return nil }; self = .scrollPageLines(n)
        case "jump_to_prompt": guard let n = integer(), n != 0 else { return nil }; self = .jumpToPrompt(n)
        case _ where SettingActions.names.contains(name):
            guard let action = SettingActions.parse(name, arg).action else { return nil }
            self = action
        case "text": guard let a = arg, let s = Self.unescape(a) else { return nil }; self = .text(s)
        case "csi": guard let a = arg, !a.isEmpty else { return nil }; self = .csi(a)
        case "esc": guard let a = arg, !a.isEmpty else { return nil }; self = .esc(a)
        default: return nil
        }
    }

    var configString: String {
        if let (name, _) = Self.simple.first(where: { $0.1 == self }) { return name }
        switch self {
        case .newSplit(let d): return "new_split:\(d.rawValue)"
        case .newSplitAuto: return "new_split:auto"
        case .gotoTab(let n): return "goto_tab:\(n)"
        case .gotoWorkspace(let n): return "goto_workspace:\(n)"
        case .showTabs(let activity): return "show_tabs:\(activity.rawValue)"
        case .moveSurfaceToTab(let n): return "move_surface_to_tab:\(n)"
        case .focusBack(let level): return "focus_back:\(level.rawValue)"
        case .focusForward(let level): return "focus_forward:\(level.rawValue)"
        case .focusRecent(let level): return "focus_recent:\(level.rawValue)"
        case .forkConversation(.split): return "fork_conversation"
        case .forkConversation(let place): return "fork_conversation:\(place.rawValue)"
        case .writeScrollbackFile(let then): return "write_scrollback_file:\(then)"
        case .writeSelectionFile(let then): return "write_selection_file:\(then)"
        case .navigateSearch(let next): return "navigate_search:" + (next ? "next" : "previous")
        case .gotoSplit(.previous): return "goto_split:previous"
        case .gotoSplit(.next): return "goto_split:next"
        case .gotoSplit(.direction(let d)): return "goto_split:\(d.rawValue)"
        case .resizeSplit(let d, let n): return "resize_split:\(d.rawValue),\(n)"
        case .swapSplit(let d): return "swap_split:\(d.rawValue)"
        case .increaseFontSize(let n): return "increase_font_size:\(Self.format(n))"
        case .decreaseFontSize(let n): return "decrease_font_size:\(Self.format(n))"
        case .scrollPageLines(let n): return "scroll_page_lines:\(n)"
        case .jumpToPrompt(let n): return "jump_to_prompt:\(n)"
        case .toggleSetting(let key): return "toggle_setting:\(key)"
        case .cycleSetting(let key, let values):
            return "cycle_setting:\(key)" + (values.isEmpty ? "" : ":" + values.joined(separator: ","))
        case .increaseSetting(let key, let by): return "increase_setting:\(key)" + (by.map { ":\(Self.format($0))" } ?? "")
        case .decreaseSetting(let key, let by): return "decrease_setting:\(key)" + (by.map { ":\(Self.format($0))" } ?? "")
        case .resetSetting(let key): return "reset_setting:\(key)"
        case .setSetting(let key, let value): return "set_setting:\(key)=\(value)"
        case .text(let s): return "text:\(Self.escape(s))"
        case .csi(let s): return "csi:\(s)"
        case .esc(let s): return "esc:\(s)"
        default: return "?"
        }
    }

    /// Bytes that go straight to the program, rather than an app action.
    var sendsInput: Bool {
        switch self { case .text, .csi, .esc: true; default: false }
    }

    /// For `libertty +list-actions`.
    static let catalog: [(String, String)] = [
        ("new_window", "Open a new window"), ("new_tab", "Open a new tab"),
        ("new_split:right|down|left|up|auto", "Split the focused pane (auto: along its longer side)"),
        ("close_surface", "Close the focused pane (the tab, if it's the last)"), ("close_tab", "Close the tab"),
        ("close_window", "Close the window and all its tabs"), ("close_all_windows", "Close every window"),
        ("previous_tab", "Select the tab to the left"), ("next_tab", "Select the tab to the right"),
        ("goto_tab:N", "Select tab N"), ("last_tab", "Select the last tab"),
        ("goto_split:left|right|up|down|previous|next", "Focus another pane"),
        ("resize_split:DIRECTION,POINTS", "Move the divider of the focused pane, e.g. resize_split:right,20"),
        ("swap_split:left|right|up|down", "Trade places with the pane on that side (the one goto_split goes to); the keyboard stays with the pane you moved"),
        ("equalize_splits", "Make every split even"), ("toggle_split_zoom", "Let the focused pane fill the window, or undo"),
        ("increase_font_size:N", "Bigger text by N points"), ("decrease_font_size:N", "Smaller text by N points"),
        ("reset_font_size", "Back to the configured font size"),
        ("copy_to_clipboard", "Copy the selection"), ("paste_from_clipboard", "Paste"), ("select_all", "Select everything"),
        ("insert_file", "Pick files or folders and type their quoted paths into the focused pane, as dropping them would (on a host's pane they're uploaded there first)"),
        ("insert_photo", "Pick photos and videos from your Photos library: each is saved as a file, its path typed into the focused pane as insert_file does"),
        ("clear_screen", "Clear the screen and scrollback; the shell redraws its prompt"),
        ("reset_input_modes", "Turn off what a program that crashed or was killed left on (mouse reporting, focus reporting, bracketed paste, kitty's keyboard flags) and show the cursor again; the screen and scrollback stay as they are"),
        ("scroll_to_top", "Scroll to the start of the scrollback"), ("scroll_to_bottom", "Scroll back to the prompt"),
        ("scroll_page_up", "Scroll up a page"), ("scroll_page_down", "Scroll down a page"),
        ("scroll_page_lines:N", "Scroll N lines (negative is up)"),
        ("jump_to_prompt:N", "Scroll to the Nth previous (negative) or next prompt; needs shell integration"),
        ("text:STRING", "Send text, with escapes like \\n \\t \\x1b \\u{2318}"), ("csi:STRING", "Send ESC [ STRING"),
        ("esc:STRING", "Send ESC STRING"),
        ("prompt_surface_title", "Ask for a title for the focused pane"), ("prompt_tab_title", "Ask for a title for the tab"),
        ("toggle_readonly", "Stop (or resume) sending input to the focused pane"),
        ("start_search", "Find in scrollback"), ("end_search", "Close the find bar"),
        ("navigate_search:next|previous", "Go to the next (older) or previous match"),
        ("search_selection", "Find the selected text"),
        ("toggle_sidebar", "Show or hide the sidebar (tabs and files)"),
        ("toggle_inspector", "Show or hide the inspector (directory, git, processes, ports)"),
        ("toggle_markdown_source", "Show the open Markdown document's source, or render it again"),
        ("toggle_editor", "Edit the document in front (⌘S saves), or show it as a page again (saving first)"),
        ("toggle_fullscreen", "Enter or leave full screen"), ("toggle_visibility", "Show or hide Libertty (good as a global: key)"),
        ("toggle_window_float_on_top", "Keep the window above other apps' windows, or stop"),
        ("reset_window_size", "Back to window-columns × window-rows"),
        ("toggle_secure_input", "Secure Keyboard Entry: keep other apps from reading keystrokes"),
        ("toggle_command_palette", "Search every command, tab, session and theme by name"),
        ("goto_pane", "Go to any pane of any window, by its program, folder or tab"),
        ("focus_back:pane|tab", "Back to the pane (or tab) you were in before this one, in any window; pressed again, one further back each time, as a browser's Back button goes"),
        ("focus_forward:pane|tab", "Forward again to the pane (or tab) focus_back left, as a browser's Forward button goes; only until focus moves somewhere else"),
        ("focus_recent:pane|tab", "Back and forth between the pane (or tab) you're in and the one you were in before it"),
        ("toggle_appearance", "Switch between the light and the dark appearance (window-theme), whatever macOS uses"),
        ("new_tab_in_worktree", "A new tab on a new branch, in a git worktree of its own (worktree-dir, worktree-base); closing it asks whether the worktree goes too"),
        ("resume_conversation", "Pick up a coding agent's conversation that ran in a pane (Claude Code, Codex): the pane running it, or a new tab resuming it"),
        ("goto_attention", "Go to the next pane that needs you, in any window: waiting for you, then failed, then finished, then with something unseen"),
        ("go_to_directory", "A new tab in a folder: where panes are, where shells have been, or a path typed (/ or ~)"),
        ("show_tabs:working|waiting|attention|all", "List only the tabs whose programs work, wait for you, or finished or failed (again: all)"),
        ("restart_surface", "End the focused pane's program and start a fresh shell in its place"),
        ("park_surface", "Take the focused pane out of the split, its program still running"),
        ("unpark_surface", "Put the latest parked pane back beside the pane it stood by"),
        ("float_surface", "Show the focused pane live in a corner of the split (picture in picture in the window), or bring it back"),
        ("new_floating_pane", "A shell of its own floating over the split (Rex's floating pane): moved by its bar, resized by its edges, minimized with its program running"),
        ("toggle_floating_panes", "Minimize the tab's floating panes, or bring them back (a new one if it has none)"),
        ("move_surface_to_new_tab", "Take the focused pane out of its split into a tab of its own, its program running on"),
        ("move_surface_to_tab:N", "Move the focused pane into tab N's split, beside its focused pane"),
        ("move_surface_to_new_window", "Take the focused pane out of its split into a window of its own"),
        ("move_tab_to_new_window", "Take the tab in front out of this window into a window of its own"),
        ("new_workspace", "A new workspace in this window: a named set of tabs, with a shell of its own"),
        ("rename_workspace", "Rename the workspace in front"),
        ("close_workspace", "End the workspace in front with its tabs and programs"),
        ("next_workspace", "Show the next workspace of the window"), ("previous_workspace", "Show the previous workspace"),
        ("goto_workspace:N", "Show workspace N of the window"),
        ("open_git", "The Git client for the focused pane's repository: changes, history, branches, stashes"),
        ("open_browser", "A browser tab (its address bar to type in)"),
        ("open_tasks", "The task manager: every process, its CPU and memory, the ones in each terminal"),
        ("focus_address", "In a browser: the address bar"),
        ("open_screen", "Screen sharing: a display or a window of this Mac, shown in a block (needs Screen Recording permission)"),
        ("open_plugins", "Plugins: JavaScript in the config folder's plugins/, each turned on or off here, with its log"),
        ("open_board", "The board (kanban) of the focused pane's repository, kept as Markdown in its BOARD.md; *.board.md files open as boards too"),
        ("open_profiler", "The profiler: record a process in a terminal with sample, see it as a flame graph (speedscope)"),
        ("new_canvas", "A new drawing (Excalidraw), kept in Libertty's Canvases folder; .excalidraw files open in it too"),
        ("toggle_tab_overview", "Every tab of the window as a thumbnail; pick one"),
        ("connect_to_host", "A window whose sessions run on another machine over ssh, and survive the link dropping"),
        ("toggle_picture_in_picture", "Show the focused pane, live, in a small window that floats over every app, or close it"),
        ("toggle_broadcast_input", "Type into every pane of the tab at once, or stop"),
        ("toggle_tab_unread", "Mark the tab in front as unread: a dot beside its name says you meant to come back to it, until you do; or mark it as read"),
        ("toggle_tab_mute", "Mute the tab in front, or unmute it: it goes on showing what it does, but plays no sound, sends no notification, doesn't bounce the Dock icon and isn't counted on its badge"),
        ("toggle_composer", "Write a prompt for the focused pane in the composer: several lines, undo, rich text pasted as Markdown; ⌘Return sends it as one paste, ⌘⇧Return queues it"),
        ("toggle_prompt_queue", "The focused pane's prompt queue, in its composer: prompts that go one by one as the pane's agent (or shell) is ready for them"),
        ("fork_conversation:split|tab|window", "Carry the coding agent's conversation in the focused pane on in a new pane (or tab, or window) as a conversation of its own (Claude Code, Codex)"),
        ("undo", "Bring back the pane, tab or window closed last (within undo-timeout)"),
        ("redo", "Close it again"),
        ("copy_command_output", "Copy what the last command printed (needs shell integration)"),
        ("toggle_copy_mode", "Copy mode: move through the screen and scrollback by key (h j k l, w b e, 0 $, gg G, { } prompts, / ? n N find), select (v V ⌃V) and copy (y); Esc leaves"),
        ("toggle_hint_mode", "Label every link, path, commit hash and address on screen: type a label to open it (as ⌘-click does), in capitals to copy it"),
        ("quick_look", "Preview the files and web pages on screen with Quick Look, ← → between them (⇧⌘-click previews one); again closes"),
        ("show_completions", "At the shell's prompt: a list of ways to go on with the word you're typing (commands, subcommands, options, files, branches) and lines from your history; elsewhere the key goes to the program"),
        ("clear_autocomplete_history", "Forget the command lines remembered for autocomplete"),
        ("write_scrollback_file:open|copy|paste|save", "Put the scrollback in a text file and open it in a tab, copy or paste its path, or save it where you choose"),
        ("write_selection_file:open|copy|paste|save", "The same for the selection"),
        ("toggle_quick_terminal", "Drop a terminal down from the top of the screen, or put it away (good as a global: key)"),
        ("open_settings", "Open the Settings window: every setting, each change written to the config file"),
        ("open_config", "Open the config file in your text editor"), ("reload_config", "Reload the config file"),
        ("open_theme_editor", "Edit a theme's colors, every window showing each change, and save it as a theme of your own"),
        ("quit", "Quit Libertty"),
        ("toggle_setting:KEY", "Flip a setting that's on or off, and keep it, e.g. toggle_setting:copy-on-select"),
        ("cycle_setting:KEY[:A,B,C]", "The setting's next value, round again at the end: its own choices, or the ones you name"),
        ("increase_setting:KEY[:STEP]", "A number setting up, by the step Settings uses or yours, no further than it allows"),
        ("decrease_setting:KEY[:STEP]", "The same, down"),
        ("set_setting:KEY=VALUE", "Set a setting outright, e.g. set_setting:font-size=16"),
        ("reset_setting:KEY", "The setting back to its default (its line leaves the config file)"),
        ("ignore", "Swallow the key so nothing happens"), ("unbind", "Remove a binding, so the key reaches the program"),
    ]

    private static func format(_ n: Double) -> String {
        if n == n.rounded(), let whole = Int(exactly: n) { return String(whole) }
        return String(n)
    }

    /// Zig-style escapes, as Ghostty's `text:` uses: \n \r \t \\ \" \e \xHH \u{H...}.
    static func unescape(_ s: String) -> String? {
        var out = ""
        var it = s.makeIterator()
        while let c = it.next() {
            guard c == "\\" else { out.append(c); continue }
            guard let e = it.next() else { return nil }
            switch e {
            case "n": out.append("\n")
            case "r": out.append("\r")
            case "t": out.append("\t")
            case "e": out.append("\u{1b}")
            case "\\": out.append("\\")
            case "\"": out.append("\"")
            case "'": out.append("'")
            case "x":
                guard let a = it.next(), let b = it.next(), let v = UInt8(String([a, b]), radix: 16) else { return nil }
                out.unicodeScalars.append(Unicode.Scalar(v))
            case "u":
                guard it.next() == "{" else { return nil }
                var hex = ""
                while let h = it.next(), h != "}" { hex.append(h) }
                guard let v = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(v) else { return nil }
                out.unicodeScalars.append(scalar)
            default: return nil
            }
        }
        return out
    }

    static func escape(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            switch u {
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\\": out += "\\\\"
            default:
                if u.value < 0x20 || u.value == 0x7F { out += String(format: "\\x%02x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out
    }
}

// MARK: - The table

/// The effective keybinds: Libertty's defaults, then the user's `keybind`
/// lines in order. `keybind = clear` drops everything before it,
/// `TRIGGER=unbind` removes one, and a `global:` prefix makes a binding
/// work system-wide. `KEY>KEY=ACTION` binds keys pressed one after another
/// (`ctrl+b>v`), with Ghostty's rules: nothing times out, a sequence takes
/// its first key from a binding of that key alone, and binding the key
/// alone again drops the sequences that start with it.
struct Keybinds: Equatable {
    struct Binding: Equatable {
        var trigger: Trigger
        var action: Action
    }

    /// Two keys or more, pressed one after another.
    struct KeySequence: Equatable {
        var triggers: [Trigger]
        var action: Action
    }

    /// Where a key press leads: to an action, further into a sequence (by
    /// the trigger it matched), or nowhere.
    enum Step: Equatable { case action(Action), more(Trigger), none }

    private(set) var local: [Binding] = []
    private(set) var global: [Binding] = []
    private(set) var sequences: [KeySequence] = []
    private var index: [Trigger: Action] = [:]
    private var sequenceIndex: [[Trigger]: Action] = [:]
    /// What a sequence starts with, short of all of it: `ctrl+b` of `ctrl+b>v`.
    private var prefixes: Set<[Trigger]> = []

    /// Ghostty's macOS defaults (src/config/Config.zig), minus actions
    /// Libertty doesn't have yet (search, inspector, command palette, undo).
    static let defaults: [String] = {
        var d = [
            "cmd+comma=open_settings", "cmd+shift+comma=reload_config", "cmd+q=quit",
            "cmd+shift+p=toggle_command_palette", "cmd+shift+backslash=toggle_tab_overview",
            "cmd+shift+k=connect_to_host",
            "cmd+f=start_search", "escape=end_search", "cmd+e=search_selection",
            "cmd+g=navigate_search:next", "cmd+shift+g=navigate_search:previous",
            "cmd+ctrl+s=toggle_sidebar", "cmd+alt+i=toggle_inspector",
            "cmd+c=copy_to_clipboard", "cmd+v=paste_from_clipboard", "cmd+a=select_all", "cmd+k=clear_screen",
            "cmd+r=reset_input_modes",
            "cmd+equal=increase_font_size:1", "cmd+plus=increase_font_size:1",
            "cmd+minus=decrease_font_size:1", "cmd+0=reset_font_size",
            "cmd+n=new_window", "cmd+t=new_tab",
            "cmd+w=close_surface", "cmd+alt+w=close_tab", "cmd+shift+w=close_window",
            "cmd+alt+shift+w=close_all_windows",
            "cmd+shift+r=prompt_tab_title", "cmd+p=goto_pane", "cmd+j=goto_attention", "cmd+shift+o=resume_conversation", "cmd+alt+t=new_tab_in_worktree", "cmd+shift+l=toggle_appearance",
            "cmd+y=quick_look",
            "cmd+shift+e=toggle_composer", "cmd+shift+m=toggle_prompt_queue",
            "cmd+shift+bracket_left=previous_tab", "cmd+shift+bracket_right=next_tab",
            "ctrl+shift+tab=previous_tab", "ctrl+tab=next_tab", "cmd+9=last_tab",
            "cmd+d=new_split:right", "cmd+shift+d=new_split:down",
            "cmd+bracket_left=goto_split:previous", "cmd+bracket_right=goto_split:next",
            "cmd+alt+arrow_up=goto_split:up", "cmd+alt+arrow_down=goto_split:down",
            "cmd+alt+arrow_left=goto_split:left", "cmd+alt+arrow_right=goto_split:right",
            "cmd+ctrl+arrow_up=resize_split:up,10", "cmd+ctrl+arrow_down=resize_split:down,10",
            "cmd+ctrl+arrow_left=resize_split:left,10", "cmd+ctrl+arrow_right=resize_split:right,10",
            "cmd+ctrl+equal=equalize_splits", "cmd+shift+enter=toggle_split_zoom",
            "cmd+enter=toggle_fullscreen", "cmd+ctrl+f=toggle_fullscreen",
            "cmd+home=scroll_to_top", "cmd+end=scroll_to_bottom",
            "cmd+page_up=scroll_page_up", "cmd+page_down=scroll_page_down",
            "cmd+arrow_up=jump_to_prompt:-1", "cmd+arrow_down=jump_to_prompt:1",
            "cmd+shift+arrow_up=jump_to_prompt:-1", "cmd+shift+arrow_down=jump_to_prompt:1",
            "cmd+arrow_right=text:\\x05", "cmd+arrow_left=text:\\x01", "cmd+backspace=text:\\x15",
            "alt+arrow_left=esc:b", "alt+arrow_right=esc:f",
            "cmd+shift+c=toggle_copy_mode", "cmd+shift+h=toggle_hint_mode",
            "cmd+alt+f=toggle_floating_panes", "cmd+alt+shift+f=new_floating_pane",
            // (Not ⌃Space: macOS takes it for the input source, and ⌃⌥Space too.)
            "ctrl+shift+space=show_completions",
        ]
        for i in 1...8 { d.append("cmd+\(i)=goto_tab:\(i)") }
        return d
    }()

    /// Parse one `keybind` value. Returns a problem, or nil if it's valid.
    static func validate(_ entry: String) -> String? {
        let e = entry.trimmingCharacters(in: .whitespaces)
        if e == "clear" { return nil }
        guard let (triggerText, actionText, isGlobal) = split(e) else { return "expected TRIGGER=ACTION (e.g. cmd+d=new_split:right)" }
        guard let keys = Trigger.sequence(triggerText) else { return "unknown key or modifier in “\(triggerText)”" }
        if isGlobal, keys.count > 1 { return "a global: key can't be a sequence (“\(triggerText)”)" }
        guard Action(actionText) != nil else {
            // A setting action says what's wrong with it ("“font-size”
            // isn't a switch: it takes a value, or increase…").
            let parts = actionText.split(separator: ":", maxSplits: 1).map(String.init)
            if let name = parts.first, SettingActions.names.contains(name),
               let problem = SettingActions.parse(name, parts.count > 1 ? parts[1] : nil).problem { return problem }
            return "unknown action “\(actionText)” (see libertty +list-actions)"
        }
        return nil
    }

    /// One `keybind` value as (keys, action, global), or nil if malformed.
    /// The keys are one trigger, or a sequence's.
    static func parse(_ entry: String) -> ([Trigger], Action, Bool)? {
        guard let (t, a, g) = split(entry.trimmingCharacters(in: .whitespaces)),
              let keys = Trigger.sequence(t), let action = Action(a), !g || keys.count == 1 else { return nil }
        return (keys, action, g)
    }

    /// The keys an entry binds (`+import-ghostty` keeps the user's own).
    static func trigger(of entry: String) -> [Trigger]? {
        split(entry.trimmingCharacters(in: .whitespaces)).flatMap { Trigger.sequence($0.0) }
    }

    /// `[global:]TRIGGER=ACTION`, split at the first "=" after the trigger
    /// (a trigger may itself end in "=", as in `cmd+=`).
    private static func split(_ entry: String) -> (String, String, Bool)? {
        var e = entry
        var isGlobal = false
        if e.hasPrefix("global:") { isGlobal = true; e.removeFirst("global:".count) }
        var searchFrom = e.startIndex
        // Skip a "=" that is the trigger's own key: "cmd+=" or "=".
        if e.hasPrefix("=") { searchFrom = e.index(after: e.startIndex) }
        if let r = e.range(of: "+=", range: searchFrom..<e.endIndex), e[r.upperBound...].hasPrefix("=") {
            searchFrom = r.upperBound
        }
        guard let eq = e[searchFrom...].firstIndex(of: "=") else { return nil }
        let trigger = String(e[..<eq]).trimmingCharacters(in: .whitespaces)
        let action = String(e[e.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
        guard !trigger.isEmpty, !action.isEmpty else { return nil }
        return (trigger, action, isGlobal)
    }

    init(entries: [String], includeDefaults: Bool = true) {
        for entry in (includeDefaults ? Self.defaults : []) + entries {
            let e = entry.trimmingCharacters(in: .whitespaces)
            if e == "clear" {
                local.removeAll()
                global.removeAll()
                sequences.removeAll()
                continue
            }
            guard let (t, a, isGlobal) = Self.split(e), let keys = Trigger.sequence(t), let action = Action(a) else { continue }
            if isGlobal {
                // (The system takes a global key at once: it can't wait for a second.)
                guard keys.count == 1 else { continue }
                global.removeAll { $0.trigger == keys[0] }
                if action != .unbind { global.append(Binding(trigger: keys[0], action: action)) }
                continue
            }
            // These keys are this entry's now: what they did goes, and so does
            // every sequence that starts with them.
            local.removeAll { [$0.trigger] == keys }
            sequences.removeAll { $0.triggers.starts(with: keys) }
            guard action != .unbind else { continue }
            if keys.count == 1 {
                local.append(Binding(trigger: keys[0], action: action))
            } else {
                // A key on the way to it can't act by itself too.
                local.removeAll { $0.trigger == keys[0] }
                sequences.removeAll { keys.starts(with: $0.triggers) }
                sequences.append(KeySequence(triggers: keys, action: action))
            }
        }
        for b in local { index[b.trigger] = b.action }
        for s in sequences {
            sequenceIndex[s.triggers] = s.action
            for n in 1..<s.triggers.count { prefixes.insert(Array(s.triggers[..<n])) }
        }
    }

    /// What one press does by itself (a sequence's keys do nothing here).
    func action(for event: NSEvent) -> Action? {
        for t in Trigger.candidates(for: event) { if let a = index[t] { return a } }
        return nil
    }

    /// Where a press leads after `pressed`, the keys of a sequence so far
    /// (none: a first key). `candidates`: every trigger the press could be,
    /// most specific first (`Trigger.candidates`).
    func step(after pressed: [Trigger], _ candidates: [Trigger]) -> Step {
        for t in candidates {
            let keys = pressed + [t]
            if keys.count == 1, let a = index[t] { return .action(a) }
            if let a = sequenceIndex[keys] { return .action(a) }
            if prefixes.contains(keys) { return .more(t) }
        }
        return .none
    }

    /// The first trigger bound to `action`, for the menu's key equivalent
    /// (a menu shows one press: an action bound only to a sequence has none).
    func trigger(for action: Action) -> Trigger? {
        local.first { $0.action == action }?.trigger
    }

    /// What can follow `pressed`, the keys of a sequence so far: each next
    /// key, with the action it completes, nil where it leads further on.
    /// In the order the keys show (which-key hints).
    func continuations(after pressed: [Trigger]) -> [(key: Trigger, action: Action?)] {
        guard !pressed.isEmpty else { return [] }
        var next: [Trigger: Action?] = [:]
        for s in sequences where s.triggers.count > pressed.count && s.triggers.starts(with: pressed) {
            let key = s.triggers[pressed.count]
            if s.triggers.count == pressed.count + 1 {
                next.updateValue(s.action, forKey: key)
            } else if next.index(forKey: key) == nil {
                next.updateValue(nil, forKey: key)
            }
        }
        return next.map { (key: $0.key, action: $0.value) }.sorted { $0.key.displayString < $1.key.displayString }
    }

    /// The keys bound to `action` as shown beside its name: "⌘D", or a
    /// sequence's "⌃B V" when no single press is bound to it.
    func keys(for action: Action) -> String? {
        trigger(for: action)?.displayString ?? sequences.first { $0.action == action }?.triggers.displayString
    }
}

// MARK: - A sequence under way

/// The keys of a sequence pressed so far (`ctrl+b`, waiting for `v`), held
/// back from the program until they turn out to be bound or not. As in
/// Ghostty nothing times out: the next key completes the sequence, goes
/// further into it, or isn't part of one — then the program gets the keys
/// held back, as if nothing had been bound, and that key is a key like any
/// other.
/// What shows the keys of a sequence under way (the pane they were pressed in):
/// told the keys each time they change, none when the sequence is over.
protocol PendingKeysDisplay: AnyObject {
    func showPendingKeys(_ keys: [Trigger])
}

final class PendingKeys {
    static let shared = PendingKeys()

    enum Outcome: Equatable {
        /// One press bound to an action: the key is taken if the action is carried out.
        case action(Action)
        /// The last key of a sequence: taken whatever the action does.
        case completed(Action)
        /// On the way through a sequence (or a held key repeating): taken, nothing happens yet.
        case held
        case unbound
    }

    /// The keys pressed so far.
    private(set) var pressed: [Trigger] = []
    private var events: [NSEvent] = []
    /// Where they were pressed: a sequence doesn't carry on in another pane.
    private weak var owner: AnyObject?
    /// A key held down after it was taken repeats into nothing, rather than
    /// starting over or reaching the program.
    private var taken: UInt16?

    /// What `event`, a key pressed in `owner`, does. `flush` gets the keys
    /// held back when the sequence leads nowhere, in the order pressed.
    func press(_ event: NSEvent, in owner: AnyObject, keybinds: Keybinds, flush: (NSEvent) -> Void) -> Outcome {
        if event.isARepeat, event.keyCode == taken { return .held }
        taken = nil
        // Focus moved on mid-sequence: those keys were another pane's, and stay unsent.
        if self.owner !== owner { reset() }
        switch keybinds.step(after: pressed, Trigger.candidates(for: event)) {
        case .action(let action):
            let sequence = !pressed.isEmpty
            reset()
            guard sequence else { return .action(action) }
            taken = event.keyCode
            return .completed(action)
        case .more(let trigger):
            pressed.append(trigger)
            events.append(event)
            self.owner = owner
            taken = event.keyCode
            (owner as? PendingKeysDisplay)?.showPendingKeys(pressed)
            return .held
        case .none:
            guard !pressed.isEmpty else { return .unbound }
            let held = events
            reset()
            held.forEach(flush)
            return press(event, in: owner, keybinds: keybinds, flush: flush)
        }
    }

    /// Forget a sequence under way (the config changed, the pane went away).
    func reset() {
        let shown = pressed.isEmpty ? nil : owner as? PendingKeysDisplay
        pressed = []
        events = []
        owner = nil
        shown?.showPendingKeys([])
    }

    /// Forget the sequence under way if it's `owner`'s: the pane lost the
    /// keyboard, and its held-back keys stay unsent (as when another pane's
    /// key arrives first).
    func cancel(in owner: AnyObject) {
        if self.owner === owner { reset() }
    }
}
