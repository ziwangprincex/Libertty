import AppKit
import Carbon.HIToolbox
import Testing
@testable import LiberttyApp

/// Key modes (`keybind = resize/left=…`, `enter_mode:resize`, `exit_mode`,
/// `exit_all_modes`): how they're read, what a press comes to with modes on,
/// and the stack of modes that are on.
struct KeyModeTests {
    private func keys(_ text: String) -> [Trigger] { Trigger.sequence(text) ?? [] }

    /// Where a press leads in a mode's table. The mode has to exist: a
    /// missing one fails here, instead of as a `nil` that reads as "nothing".
    private func step(_ table: Keybinds, _ mode: String, after pressed: [Trigger], _ candidates: [Trigger]) throws -> Keybinds.Step {
        try #require(table.mode(mode)).table.step(after: pressed, candidates)
    }

    private func press(_ code: Int, _ base: String, _ flags: NSEvent.ModifierFlags = [], repeated: Bool = false) -> NSEvent {
        var characters = base
        if flags.contains(.control), let ascii = base.unicodeScalars.first?.value {
            characters = String(UnicodeScalar(UInt8(ascii & 0x1f)))
        }
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                context: nil, characters: characters, charactersIgnoringModifiers: base,
                                isARepeat: repeated, keyCode: UInt16(code))!
    }

    private let resize = [
        "cmd+r=enter_mode:resize",
        "resize/left=resize_split:left,10", "resize/right=resize_split:right,10",
        "resize/equal=equalize_splits", "resize/enter=exit_mode",
    ]

    // MARK: Reading them

    @Test func aModeIsItsOwnTable() throws {
        let table = Keybinds(entries: resize + ["resize/up=resize_split:up,10", "resize/g>g=scroll_to_top"])
        #expect(table.local.contains { $0.trigger == Trigger("left")! } == false)
        #expect(table.mode("resize")?.table.local.map(\.trigger.configString) == ["arrow_left", "arrow_right", "equal", "enter", "arrow_up"])
        #expect(table.mode("resize")?.table.sequences.map(\.triggers.configString) == ["g>g"])
        #expect(table.mode("resize")?.exclusive == false)
        // A mode exists as soon as a key is bound in it; nothing else does.
        #expect(table.mode("arrows") == nil)
        #expect(table.modes.map(\.name) == ["resize"])
        // The ordinary bindings are untouched: a key of the mode is still a key outside it.
        #expect(table.step(after: [], keys("left")) == .none)
        #expect(table.step(after: [], keys("cmd+r")) == .action(.enterMode("resize", once: false)))
        // A sequence in a mode starts there, and nowhere else.
        #expect(table.step(after: [], keys("g")) == .none)
        #expect(try step(table, "resize", after: [], keys("g")) == .more(Trigger("g")!))
        #expect(try step(table, "resize", after: keys("g"), keys("g")) == .action(.scrollToTop))
        // Outside a mode the defaults still bind the same keys.
        #expect(Keybinds(entries: []).step(after: [], keys("cmd+r")) == .action(.resetInputModes))
    }

    @Test func names() {
        #expect(Keybinds.isModeName("resize"))
        #expect(Keybinds.isModeName("pane-2_a"))
        #expect(!Keybinds.isModeName(""))
        #expect(!Keybinds.isModeName("Resize"))
        #expect(!Keybinds.isModeName("re size"))
        #expect(!Keybinds.isModeName("a/b"))
        // The slash key is still the slash key; `shift+/` is a key with a modifier.
        #expect(Keybinds.mode(of: "/") == nil)
        #expect(Keybinds.mode(of: "shift+/") == nil)
        #expect(Keybinds.mode(of: "cmd+shift+/") == nil)
        #expect(Keybinds.mode(of: "ctrl+shift+slash") == nil)
        #expect(Keybinds.mode(of: "resize/left") == "resize")
        #expect(Keybinds.mode(of: "resize/g>g") == "resize")
        #expect(Keybinds.mode(of: "ctrl+b>v") == nil)
    }

    @Test func validation() {
        #expect(Keybinds.validate("resize/left=resize_split:left,10") == nil)
        #expect(Keybinds.validate("resize/g>g=scroll_to_top") == nil)
        #expect(Keybinds.validate("resize/=equalize_splits") == nil)
        for spelled in ["m/=equalize_splits", "m/==equalize_splits"] {
            #expect(Keybinds.validate(spelled) == nil, "\(spelled)")
            #expect(Keybinds(entries: ["cmd+r=enter_mode:m", spelled]).mode("m")?.table.local.map(\.trigger.configString) == ["equal"], "\(spelled)")
        }
        // The "=" key is still a key: an ordinary line binds it as it always did.
        #expect(Keybinds.parse("==new_tab")?.0.map(\.configString) == ["equal"])
        #expect(Keybinds.parse("cmd+==new_tab")?.0.map(\.configString) == ["cmd+equal"])
        #expect(Keybinds.validate("resize/left=unbind") == nil)
        #expect(Keybinds.validate("mode:resize=exclusive") == nil)
        #expect(Keybinds.validate("mode:resize=unbind") == nil)
        #expect(Keybinds.validate("cmd+r=enter_mode:resize") == nil)
        #expect(Keybinds.validate("cmd+r=enter_mode:resize:once") == nil)
        #expect(Keybinds.validate("cmd+r=exit_mode") == nil)
        #expect(Keybinds.validate("cmd+r=exit_all_modes") == nil)
        // The old lines are read as they were.
        #expect(Keybinds.validate("cmd+d=new_split:right") == nil)
        #expect(Keybinds.validate("ctrl+b>v=new_split:right") == nil)
        #expect(Keybinds.validate("cmd+shift+/=new_tab") == nil)

        #expect(Keybinds.validate("resize/left=nope") != nil)
        #expect(Keybinds.validate("resize/left") != nil)
        #expect(Keybinds.validate("resize/=nope") != nil)
        #expect(Keybinds.validate("resize/nosuchkey=new_tab") != nil)
        #expect(Keybinds.validate("global:resize/left=new_tab") != nil)
        #expect(Keybinds.validate("mode:resize=maybe") != nil)
        #expect(Keybinds.validate("mode:Resize=exclusive") != nil)
        #expect(Keybinds.validate("mode:resize") != nil)
        #expect(Keybinds.validate("cmd+r=enter_mode") != nil)
        #expect(Keybinds.validate("cmd+r=enter_mode:Resize") != nil)
        #expect(Keybinds.validate("cmd+r=enter_mode:resize:twice") != nil)
        #expect(Keybinds.validate("cmd+r=exit_mode:all") != nil)
    }

    @Test func actions() throws {
        #expect(Action("enter_mode:resize") == .enterMode("resize", once: false))
        #expect(Action("enter_mode:resize:once") == .enterMode("resize", once: true))
        #expect(Action("exit_mode") == .exitMode)
        #expect(Action("exit_all_modes") == .exitAllModes)
        #expect(Action("enter_mode:Resize") == nil)
        #expect(Action("enter_mode") == nil)
        #expect(Action("exit_mode:x") == nil)
        for action in [Action.enterMode("resize", once: false), .enterMode("pane-2", once: true), .exitMode, .exitAllModes] {
            #expect(Action(action.configString) == action)
        }
        // The catalog names their forms.
        #expect(Action.catalog.contains { $0.0 == "enter_mode:NAME[:once]" })
        #expect(Action.catalog.contains { $0.0 == "exit_mode" })
        #expect(Action.catalog.contains { $0.0 == "exit_all_modes" })
        // A key mode changes what keys do until it's left: not for a script or `+action`.
        #expect(!ActionDispatcher.allowedRemotely(.enterMode("resize", once: false)))
        #expect(!ActionDispatcher.allowedRemotely(.enterMode("resize", once: true)))
        #expect(ActionDispatcher.allowedRemotely(.exitMode))
        #expect(ActionDispatcher.allowedRemotely(.exitAllModes))
    }

    /// `clear` drops the modes too, and `mode:NAME=unbind` one; an ordinary
    /// `unbind` never touches a mode, and a mode's never touches the ordinary one.
    @Test func clearing() throws {
        let table = Keybinds(entries: resize + ["resize/left=unbind", "cmd+r=unbind", "resize/up=resize_split:up,10"])
        #expect(table.mode("resize")?.table.local.map(\.trigger.configString) == ["arrow_right", "equal", "enter", "arrow_up"])
        #expect(table.mode("resize")?.table.blocked == [keys("left")])
        #expect(table.step(after: [], keys("cmd+r")) == .none)
        #expect(Keybinds(entries: ["cmd+r=unbind"]).mode("resize") == nil)

        let gone = Keybinds(entries: resize + ["mode:resize=unbind"])
        #expect(gone.mode("resize") == nil)
        #expect(gone.modes.isEmpty)
        #expect(gone.step(after: [], keys("cmd+r")) == .action(.enterMode("resize", once: false)))

        let cleared = Keybinds(entries: resize + ["mode:resize=exclusive", "clear", "cmd+j=new_window"])
        #expect(cleared.modes.isEmpty)
        #expect(cleared.local.map(\.trigger.configString) == ["cmd+j"])
    }

    /// In a mode the newer binding wins and the older one never runs: a key
    /// either acts at once or starts a sequence. Unbinding removes exactly
    /// the one named.
    @Test func aModeFollowsRexRules() throws {
        var table = Keybinds(entries: ["m/a=new_tab", "m/a>b=new_window", "m/a>c=close_tab"])
        #expect(try step(table, "m", after: [], keys("a")) == .more(Trigger("a")!))
        #expect(try step(table, "m", after: keys("a"), keys("b")) == .action(.newWindow))
        #expect(try step(table, "m", after: keys("a"), keys("c")) == .action(.closeTab))

        table = Keybinds(entries: ["m/a>b=new_window", "m/a>c=close_tab", "m/a=new_tab"])
        #expect(try step(table, "m", after: [], keys("a")) == .action(.newTab))
        #expect(table.mode("m")?.table.sequences.isEmpty == true)

        table = Keybinds(entries: ["m/a>b=new_window", "m/a>c=close_tab", "m/a>b=unbind"])
        #expect(try step(table, "m", after: keys("a"), keys("b")) == .none)
        #expect(try step(table, "m", after: keys("a"), keys("c")) == .action(.closeTab))
        #expect(table.mode("m")?.table.blocked == [keys("a>b")])

        // The key alone is its own binding: unbinding it removes that one and
        // blocks the key — the sequences that start with it stay, and are followed.
        table = Keybinds(entries: ["m/a>b=new_window", "m/a>c=close_tab", "m/a=unbind"])
        #expect(table.mode("m")?.table.local.isEmpty == true)
        #expect(table.mode("m")?.table.blocked == [keys("a")])
        #expect(try step(table, "m", after: [], keys("a")) == .more(Trigger("a")!))
        #expect(try step(table, "m", after: keys("a"), keys("b")) == .action(.newWindow))
        #expect(try step(table, "m", after: keys("a"), keys("c")) == .action(.closeTab))
        #expect(try step(table, "m", after: keys("a"), keys("x")) == .none)

        // Bound again: no longer blocked.
        table = Keybinds(entries: ["m/a=unbind", "m/a=new_tab"])
        #expect(table.mode("m")?.table.blocked.isEmpty == true)
        #expect(try step(table, "m", after: [], keys("a")) == .action(.newTab))
    }

    /// A mode without keys is no mode: the config says so, and so does `+list-keybinds`.
    @Test func aModeThatIsntThere() {
        let table = Keybinds(entries: ["cmd+r=enter_mode:resize"])
        #expect(table.undefinedModes == ["resize"])
        #expect(Keybinds(entries: resize).undefinedModes.isEmpty)
        let config = Config.parse("keybind = cmd+r=enter_mode:resize\nkeybind = cmd+j=enter_mode:arrows:once").0
        #expect(config.keybindTable.undefinedModes == ["resize", "arrows"])
        let warnings = Config.undefinedModeWarnings(config.keybindTable)
        #expect(warnings.count == 2)
        #expect(warnings[0].contains("enter_mode:resize"))
        #expect(warnings[1].contains("enter_mode:arrows"))
        let defined = Config.parse("keybind = cmd+r=enter_mode:resize\nkeybind = resize/left=resize_split:left").0
        #expect(Config.undefinedModeWarnings(defined.keybindTable).isEmpty)

        let listed = Keybinds(entries: resize + ["mode:resize=exclusive", "resize/up=unbind", "resize/g>g=scroll_to_top"]).modeBindings
        #expect(listed.map(\.keys) == ["mode:resize", "resize/arrow_left", "resize/arrow_right", "resize/equal", "resize/enter",
                                      "resize/g>g", "resize/arrow_up"])
        #expect(listed.map(\.action) == ["exclusive", "resize_split:left,10", "resize_split:right,10", "equalize_splits",
                                        "exit_mode", "scroll_to_top", "unbind"])
    }

    /// A guarded setting bound in a mode is guarded all the same (`+set`, a script).
    @Test func aGuardedSettingInAMode() throws {
        #expect(SettingActions.bindsGuarded("resize/left=toggle_setting:remote-control"))
        #expect(!SettingActions.bindsGuarded("resize/left=resize_split:left,10"))
        let action = try #require(Action("set_setting:keybind=resize/left=toggle_setting:browser-automation"))
        #expect(SettingActions.changesGuarded(action))
    }

    // MARK: What a press comes to

    /// The innermost mode is checked first, then outward, then the ordinary bindings.
    @Test func lookupGoesFromTheInsideOut() {
        let table = Keybinds(entries: resize + [
            "cmd+a=enter_mode:arrows", "arrows/left=goto_split:left", "arrows/right=goto_split:right",
            "arrows/cmd+r=exit_all_modes",
        ])
        let resizeFrame = KeyModes.Frame(name: "resize", once: false)
        let arrowsFrame = KeyModes.Frame(name: "arrows", once: false)

        // No mode: the ordinary bindings.
        #expect(table.lookup(after: [], keys("left"), stack: []) == .base(.none))
        #expect(table.lookup(after: [], keys("cmd+r"), stack: []) == .base(.action(.enterMode("resize", once: false))))
        // One mode: its own keys; anything else as it does outside.
        #expect(table.lookup(after: [], keys("left"), stack: [resizeFrame]) == .mode(0, .action(.resizeSplit(.left, 10))))
        #expect(table.lookup(after: [], keys("right"), stack: [resizeFrame]) == .mode(0, .action(.resizeSplit(.right, 10))))
        #expect(table.lookup(after: [], keys("cmd+r"), stack: [resizeFrame]) == .base(.action(.enterMode("resize", once: false))))
        #expect(table.lookup(after: [], keys("x"), stack: [resizeFrame]) == .base(.none))
        #expect(table.lookup(after: [], keys("cmd+t"), stack: [resizeFrame]) == .base(.action(.newTab)))
        // The most recently entered mode first: arrows/left wins over resize/left.
        #expect(table.lookup(after: [], keys("left"), stack: [resizeFrame, arrowsFrame]) == .mode(1, .action(.gotoSplit(.direction(.left)))))
        #expect(table.lookup(after: [], keys("right"), stack: [resizeFrame, arrowsFrame]) == .mode(1, .action(.gotoSplit(.direction(.right)))))
        #expect(table.lookup(after: [], keys("equal"), stack: [resizeFrame, arrowsFrame]) == .mode(0, .action(.equalizeSplits)))
        #expect(table.lookup(after: [], keys("cmd+r"), stack: [resizeFrame, arrowsFrame]) == .mode(1, .action(.exitAllModes)))
        #expect(table.lookup(after: [], keys("cmd+t"), stack: [resizeFrame, arrowsFrame]) == .base(.action(.newTab)))
        // A sequence is looked up as one, in the mode that starts it.
        let seq = Keybinds(entries: ["m/g>g=scroll_to_top"])
        let frame = KeyModes.Frame(name: "m", once: false)
        #expect(seq.lookup(after: [], keys("g"), stack: [frame]) == .mode(0, .more(Trigger("g")!)))
        #expect(seq.lookup(after: keys("g"), keys("g"), stack: [frame], heldIn: 0) == .mode(0, .action(.scrollToTop)))
        #expect(seq.lookup(after: keys("g"), keys("x"), stack: [frame], heldIn: 0) == .mode(0, .none))
        #expect(seq.lookup(after: [], keys("g"), stack: []) == .base(.none))
        // …and only there: a second key isn't looked up in the other modes, or in the ordinary bindings.
        let both = Keybinds(entries: ["m/g>g=scroll_to_top", "n/g>x=new_tab", "ctrl+b>v=new_split:right"])
        let frames = [KeyModes.Frame(name: "m", once: false), KeyModes.Frame(name: "n", once: false)]
        #expect(both.lookup(after: keys("g"), keys("x"), stack: frames, heldIn: 0) == .mode(0, .none))
        #expect(both.lookup(after: keys("g"), keys("x"), stack: frames, heldIn: 1) == .mode(1, .action(.newTab)))
        #expect(both.lookup(after: keys("ctrl+b"), keys("v"), stack: frames, heldIn: nil) == .base(.action(.newSplit(.right))))
        #expect(both.lookup(after: keys("ctrl+b"), keys("v"), stack: frames, heldIn: 0) == .mode(0, .none))
        // Escape partway through a sequence cancels it and leaves the innermost mode.
        #expect(both.lookup(after: keys("g"), keys("escape"), stack: frames, heldIn: 0) == .leave)
        #expect(both.lookup(after: keys("ctrl+b"), keys("escape"), stack: frames, heldIn: nil) == .leave)
        // An exclusive mode ignores a key that doesn't finish the sequence.
        let strict = Keybinds(entries: ["m/g>g=scroll_to_top", "mode:m=exclusive"])
        #expect(strict.lookup(after: keys("g"), keys("x"), stack: [KeyModes.Frame(name: "m", once: false)], heldIn: 0) == .swallowed)
        // A sequence's first key blocked in an outer mode isn't a sequence there: that mode blocks it.
        let blocked = Keybinds(entries: ["m/g>g=scroll_to_top", "n/g=unbind"])
        #expect(blocked.lookup(after: [], keys("g"), stack: [KeyModes.Frame(name: "m", once: false),
                                                              KeyModes.Frame(name: "n", once: false)]) == .swallowed)
        // A mode whose table is gone (the config changed) is passed through.
        #expect(table.lookup(after: [], keys("left"), stack: [KeyModes.Frame(name: "gone", once: false)]) == .base(.none))
    }

    /// Escape leaves the innermost mode, unless that mode binds it.
    @Test func escapeLeavesTheInnermostMode() {
        let table = Keybinds(entries: resize + ["cmd+a=enter_mode:arrows", "arrows/left=goto_split:left"])
        let frame = KeyModes.Frame(name: "resize", once: false)
        #expect(table.lookup(after: [], keys("escape"), stack: [frame]) == .leave)
        #expect(table.lookup(after: [], keys("escape"), stack: []) == .base(.action(.endSearch)))
        // A mode that binds Escape: it acts instead, like any other key.
        let bound = Keybinds(entries: ["cmd+a=enter_mode:m", "m/escape=exit_all_modes"])
        #expect(bound.lookup(after: [], keys("escape"), stack: [KeyModes.Frame(name: "m", once: false)])
            == .mode(0, .action(.exitAllModes)))
        // Only Escape itself: with a modifier it's a key like any other.
        #expect(table.lookup(after: [], keys("shift+escape"), stack: [frame]) == .base(.none))
        #expect(table.lookup(after: [], keys("ctrl+escape"), stack: [frame]) == .base(.none))
        // Inner mode first: Escape leaves the inner one even if an outer mode binds Escape.
        let outer = Keybinds(entries: ["cmd+a=enter_mode:outer", "cmd+b=enter_mode:inner", "outer/escape=clear_screen"])
        #expect(outer.lookup(after: [], keys("escape"),
                            stack: [KeyModes.Frame(name: "outer", once: false), KeyModes.Frame(name: "inner", once: false)]) == .leave)
        #expect(outer.lookup(after: [], keys("escape"), stack: [KeyModes.Frame(name: "outer", once: false)])
            == .mode(0, .action(.clearScreen)))
    }

    /// An exclusive mode ignores every key it doesn't bind: nothing outside
    /// the mode runs either. A blocked key does nothing in its mode.
    @Test func anExclusiveModeSwallowsWhatItDoesntBind() {
        let table = Keybinds(entries: resize + ["cmd+a=enter_mode:arrows", "arrows/left=goto_split:left",
                                                "arrows/up=goto_split:up", "mode:resize=exclusive"])
        let resizeFrame = KeyModes.Frame(name: "resize", once: false)
        let arrowsFrame = KeyModes.Frame(name: "arrows", once: false)

        #expect(table.mode("resize")?.exclusive == true)
        #expect(table.mode("arrows")?.exclusive == false)
        #expect(table.lookup(after: [], keys("left"), stack: [resizeFrame]) == .mode(0, .action(.resizeSplit(.left, 10))))
        // Not bound in resize, bound outside: swallowed.
        #expect(table.lookup(after: [], keys("cmd+t"), stack: [resizeFrame]) == .swallowed)
        #expect(table.lookup(after: [], keys("cmd+r"), stack: [resizeFrame]) == .swallowed)
        #expect(table.lookup(after: [], keys("x"), stack: [resizeFrame]) == .swallowed)
        #expect(table.lookup(after: [], keys("shift+escape"), stack: [resizeFrame]) == .swallowed)
        #expect(table.lookup(after: [], keys("escape"), stack: [resizeFrame]) == .leave)
        // An outer mode's key is swallowed too while the exclusive one is innermost…
        #expect(table.lookup(after: [], keys("up"), stack: [arrowsFrame, resizeFrame]) == .swallowed)
        #expect(table.lookup(after: [], keys("enter"), stack: [arrowsFrame, resizeFrame]) == .mode(1, .action(.exitMode)))
        #expect(table.lookup(after: [], keys("left"), stack: [arrowsFrame, resizeFrame]) == .mode(1, .action(.resizeSplit(.left, 10))))
        // …and when the exclusive mode is the outer one, an inner mode's keys still work.
        #expect(table.lookup(after: [], keys("left"), stack: [resizeFrame, arrowsFrame]) == .mode(1, .action(.gotoSplit(.direction(.left)))))
        #expect(table.lookup(after: [], keys("cmd+t"), stack: [resizeFrame, arrowsFrame]) == .swallowed)
        // Not exclusive any more: back to what the key does outside.
        let plain = Keybinds(entries: resize)
        #expect(plain.lookup(after: [], keys("cmd+t"), stack: [resizeFrame]) == .base(.action(.newTab)))

        // Blocked: nothing, even though it's bound outside (and in an outer mode).
        let blocked = Keybinds(entries: resize + ["cmd+a=enter_mode:arrows", "arrows/left=goto_split:left", "resize/left=unbind"])
        #expect(blocked.lookup(after: [], keys("left"), stack: [resizeFrame]) == .swallowed)
        #expect(blocked.lookup(after: [], keys("left"), stack: [arrowsFrame, resizeFrame]) == .swallowed)
        #expect(blocked.lookup(after: [], keys("left"), stack: [resizeFrame, arrowsFrame]) == .mode(1, .action(.gotoSplit(.direction(.left)))))
        #expect(blocked.lookup(after: [], keys("left"), stack: [arrowsFrame]) == .mode(0, .action(.gotoSplit(.direction(.left)))))
        // Escape blocked in the mode: it doesn't leave it either.
        let noEscape = Keybinds(entries: resize + ["resize/escape=unbind"])
        #expect(noEscape.lookup(after: [], keys("escape"), stack: [resizeFrame]) == .swallowed)
        // `modeTakes`: what a mode has its own use for (autocomplete's keys give way to it).
        #expect(table.modeTakes(keys("left"), stack: [resizeFrame]))
        #expect(table.modeTakes(keys("cmd+t"), stack: [resizeFrame]))
        #expect(table.modeTakes(keys("escape"), stack: [resizeFrame]))
        #expect(!table.modeTakes(keys("cmd+t"), stack: [arrowsFrame]))
        #expect(!table.modeTakes(keys("cmd+t"), stack: []))
        #expect(blocked.modeTakes(keys("left"), stack: [resizeFrame]))
    }

    /// The list of what can follow a sequence shows the mode that decides the next key.
    @Test func whatCanFollowInAMode() {
        let table = Keybinds(entries: ["ctrl+b>v=new_split:right", "m/g>g=scroll_to_top", "m/g>c=new_tab"])
        #expect(table.continuations(after: keys("g"), stack: [KeyModes.Frame(name: "m", once: false)]).map(\.key.displayString) == ["C", "G"])
        #expect(table.continuations(after: keys("ctrl+b"), stack: [KeyModes.Frame(name: "m", once: false)]).map(\.key.displayString) == ["V"])
        #expect(table.continuations(after: keys("g"), stack: []).isEmpty)
    }

    // MARK: A press, with the modes on

    @Test @MainActor func aPressInAMode() {
        let table = Keybinds(entries: resize + ["mode:resize=exclusive"])
        let pane = NSObject(), other = NSObject()
        let pending = PendingKeys()
        var sent: [NSEvent] = []
        func key(_ event: NSEvent, modes: [KeyModes.Frame] = [], in owner: AnyObject? = nil) -> PendingKeys.Outcome {
            pending.press(event, in: owner ?? pane, keybinds: table, modes: modes) { sent.append($0) }
        }
        let frame = KeyModes.Frame(name: "resize", once: false)
        let left = press(kVK_LeftArrow, "\u{f702}")
        let x = press(kVK_ANSI_X, "x")
        let cmdT = press(kVK_ANSI_T, "t", .command)
        let enter = press(kVK_Return, "\r")

        // No mode: as it always was.
        #expect(key(left) == .unbound)
        #expect(key(cmdT) == .action(.newTab))

        // The mode's key is the mode's, whatever it does.
        #expect(key(left, modes: [frame]) == .modeAction(.resizeSplit(.left, 10), depth: 0))
        // A key the exclusive mode has no use for does nothing — and a key held down after it repeats into nothing.
        #expect(key(cmdT, modes: [frame]) == .swallowed)
        #expect(key(cmdT, modes: [frame], in: other) == .swallowed)
        #expect(sent.isEmpty)
        #expect(key(press(kVK_ANSI_T, "t", .command, repeated: true), modes: [frame]) == .held)
        #expect(key(cmdT, modes: [frame]) == .swallowed)
        #expect(sent.isEmpty)
        #expect(key(enter, modes: [frame]) == .modeAction(.exitMode, depth: 0))
        // Escape leaves the mode; a key held down after it doesn't leave the next one.
        #expect(key(press(kVK_Escape, "\u{1b}"), modes: [frame]) == .leaveMode)
        #expect(key(press(kVK_Escape, "\u{1b}", repeated: true), modes: [frame]) == .held)
        #expect(sent.isEmpty)
        // Without the mode the same keys reach the program.
        #expect(key(x) == .unbound)
        #expect(key(x, modes: [KeyModes.Frame(name: "arrows", once: false)]) == .unbound)

        // A sequence in a mode: its first key is held back; one that leads nowhere is the mode's to swallow.
        let seq = Keybinds(entries: ["m/g>g=scroll_to_top", "mode:m=exclusive"])
        func keyIn(_ event: NSEvent, _ pressed: [Trigger] = []) -> PendingKeys.Outcome {
            pending.press(event, in: pane, keybinds: seq, modes: [KeyModes.Frame(name: "m", once: false)]) { sent.append($0) }
        }
        let g = press(kVK_ANSI_G, "g")
        #expect(keyIn(g) == .held)
        #expect(pending.pressed.configString == "g")
        #expect(keyIn(g) == .modeAction(.scrollToTop, depth: 0))
        #expect(pending.pressed.isEmpty)
        #expect(keyIn(g) == .held)
        #expect(keyIn(x) == .swallowed)
        #expect(pending.pressed.isEmpty)
        #expect(sent.isEmpty)
        // Escape partway through a sequence drops it and leaves the mode.
        #expect(keyIn(g) == .held)
        #expect(keyIn(press(kVK_Escape, "\u{1b}")) == .leaveMode)
        #expect(pending.pressed.isEmpty)
    }

    // MARK: The stack

    @Test @MainActor func theStackOfModes() {
        let table = Keybinds(entries: resize + ["cmd+a=enter_mode:arrows", "arrows/left=goto_split:left"])
        let modes = KeyModes()
        #expect(modes.isActive == false)
        #expect(modes.label == nil)
        #expect(modes.exit() == false)
        #expect(modes.exitAll() == false)

        // A mode that isn't there isn't entered.
        #expect(modes.enter("nope", once: false, in: table) == false)
        #expect(modes.frames.isEmpty)

        #expect(modes.enter("resize", once: false, in: table))
        #expect(modes.enter("arrows", once: true, in: table))
        #expect(modes.frames == [KeyModes.Frame(name: "resize", once: false), KeyModes.Frame(name: "arrows", once: true)])
        #expect(modes.label == "resize › arrows")

        // A key of the outer mode doesn't end the inner one; a key of the inner one, entered once, ends that one.
        modes.didPerform(depth: 0)
        #expect(modes.frames.count == 2)
        modes.didPerform(depth: 1)
        #expect(modes.frames == [KeyModes.Frame(name: "resize", once: false)])
        modes.didPerform(depth: 0)
        #expect(modes.frames.count == 1)
        modes.didPerform(depth: 3)
        #expect(modes.frames.count == 1)

        // exit leaves the innermost; exit_all leaves every one.
        #expect(modes.enter("arrows", once: false, in: table))
        #expect(modes.exit())
        #expect(modes.frames.map(\.name) == ["resize"])
        #expect(modes.enter("arrows", once: false, in: table))
        #expect(modes.exitAll())
        #expect(modes.frames.isEmpty)

        // The keybinds change: a mode that's gone takes its frame with it.
        #expect(modes.enter("resize", once: false, in: table))
        #expect(modes.enter("arrows", once: false, in: table))
        modes.prune(against: Keybinds(entries: ["resize/left=resize_split:left,10", "cmd+a=enter_mode:arrows"]))
        #expect(modes.frames.map(\.name) == ["resize"])
        modes.prune(against: Keybinds(entries: []))
        #expect(modes.frames.isEmpty)
    }

    /// Every pane hears when a mode is entered or left.
    @Test @MainActor func panesAreTold() {
        let modes = KeyModes()
        let table = Keybinds(entries: resize)
        var heard = 0
        let token = NotificationCenter.default.addObserver(forName: KeyModes.changed, object: modes, queue: nil) { _ in heard += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        modes.enter("resize", once: false, in: table)
        modes.didPerform(depth: 0)
        modes.exit()
        modes.exit()
        #expect(heard == 2)
    }
}
