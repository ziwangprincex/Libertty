import AppKit
import CGhosttyVt
import Foundation
import LiberttyCore
import Testing
@testable import LiberttyApp

/// The input modes a program turns on to read the mouse and the keyboard
/// its own way, on a terminal written to directly: a command's end puts
/// back what the shell had, so a program that was killed leaves none of
/// them on, and what the shell sets for itself stands.
@Suite @MainActor struct InputModeTests {
    private let promptMark = "\u{1b}]133;A;cl=line\u{07}$ "
    /// What a full-screen program turns on: mouse reporting (SGR), focus
    /// reporting, bracketed paste, and the kitty keyboard protocol.
    private let programModes = "\u{1b}[?1002h\u{1b}[?1006h\u{1b}[?1004h\u{1b}[?2004h\u{1b}[>1u"

    private func session() throws -> TerminalSession {
        try TerminalSession(size: GridSize(cols: 40, rows: 6, widthPx: 0, heightPx: 0), config: Config())
    }

    /// `kill -9 vim`: the shell marks the command's end, and the modes the
    /// program never turned off go off with it.
    @Test func aKilledProgramLeavesNoneOfThemOn() throws {
        let s = try session()
        s.show(promptMark + "vim\u{1b}]133;C\u{07}")
        s.show(programModes)
        #expect(s.inputModeSummary == ["mouse": "on", "focus": "on", "paste": "on", "kitty": "1", "cursor": "on"])
        // Killed: nothing of its own goes out, only the shell's own mark.
        s.show("\u{1b}]133;D;137\u{07}")
        #expect(s.inputModeSummary == ["mouse": "off", "focus": "off", "paste": "off", "kitty": "0", "cursor": "on"])
    }

    /// vim and htop draw on the alternate screen, and a killed one never
    /// leaves it: the screen is still theirs as the shell's prompt arrives,
    /// and the modes go back all the same.
    @Test func onTheAlternateScreenToo() throws {
        let s = try session()
        s.show(promptMark + "vim\u{1b}]133;C\u{07}")
        s.show("\u{1b}[?1049h" + programModes)
        #expect(s.isAlternateScreen)
        s.show("\u{1b}]133;D;137\u{07}")
        #expect(s.inputModeSummary == ["mouse": "off", "focus": "off", "paste": "off", "kitty": "0", "cursor": "on"])
    }

    /// What the shell had before the command is what comes back: fish turns
    /// on the kitty keyboard protocol and bracketed paste at its prompt, and
    /// a killed program must not cost it those.
    @Test func theShellsOwnModesComeBack() throws {
        let s = try session()
        // The shell's prompt, as fish 4's leaves the terminal.
        s.show(promptMark + "\u{1b}[?2004h\u{1b}[>5u")
        #expect(s.inputModeSummary["paste"] == "on")
        #expect(s.inputModeSummary["kitty"] == "5")
        s.show("htop\u{1b}]133;C\u{07}")
        s.show(programModes)
        #expect(s.inputModeSummary["kitty"] == "1")
        s.show("\u{1b}]133;D;137\u{07}")
        // Back to the shell's, not off.
        #expect(s.inputModeSummary == ["mouse": "off", "focus": "off", "paste": "on", "kitty": "5", "cursor": "on"])
    }

    /// The shell's end mark, its prompt and its own kitty flags in one read
    /// (fish 4 pushes its flags at every prompt): the flags it set after its
    /// mark stand, the leftovers' undoing doesn't land on top of them.
    @Test func whatTheShellSetsInTheSameReadStands() throws {
        let s = try session()
        s.show(promptMark + "\u{1b}[>5u" + "htop\u{1b}]133;C\u{07}")
        s.show("\u{1b}[>1u")
        s.show("\u{1b}]133;D;137\u{07}" + promptMark + "\u{1b}[>7u")
        #expect(s.inputModeSummary["kitty"] == "7")
    }

    /// A prompt that marks no command end (a shell without D): the next
    /// prompt puts them back instead.
    @Test func aPromptWithoutACommandEndPutsThemBack() throws {
        let s = try session()
        s.show(promptMark + "vim\u{1b}]133;C\u{07}" + programModes)
        #expect(s.inputModeSummary["mouse"] == "on")
        s.show("\r\n" + promptMark)
        #expect(s.inputModeSummary == ["mouse": "off", "focus": "off", "paste": "off", "kitty": "0", "cursor": "on"])
    }

    /// A program that turns them off itself is left alone: the modes it set
    /// and unset are the shell's again by the time the command ends.
    @Test func aProgramThatTidiesUpChangesNothing() throws {
        let s = try session()
        s.show(promptMark + "vim\u{1b}]133;C\u{07}" + programModes)
        // As vim does on exit.
        s.show("\u{1b}[?1002l\u{1b}[?1006l\u{1b}[?1004l\u{1b}[?2004l\u{1b}[<u")
        let tidied = s.inputModeSummary
        s.show("\u{1b}]133;D;0\u{07}")
        #expect(s.inputModeSummary == tidied)
        #expect(s.inputModeSummary["mouse"] == "off")
    }

    /// Two command marks with no end between them: a shell running inside
    /// the program (tmux) marks its own prompts, and those come through. The
    /// first mark is the one put back, so what the program turned on is
    /// never mistaken for what the shell had. (A program still in front of
    /// the terminal also keeps its modes; that needs a real pty to see.)
    @Test func theFirstCommandMarkIsTheOneRestored() throws {
        let s = try session()
        s.show(promptMark + "tmux\u{1b}]133;C\u{07}")
        s.show(programModes)
        s.show(promptMark + "ls\u{1b}]133;C\u{07}")
        s.show("\u{1b}]133;D;0\u{07}")
        #expect(s.inputModeSummary == ["mouse": "off", "focus": "off", "paste": "off", "kitty": "0", "cursor": "on"])
    }

    /// Without the shell's marks there is nothing to go back to, and
    /// nothing is touched: a program's own modes stand while it runs.
    @Test func withoutShellIntegrationNothingIsTouched() throws {
        let s = try session()
        s.show(programModes)
        #expect(s.inputModeSummary["mouse"] == "on")
        #expect(s.inputModeSummary["kitty"] == "1")
    }

    /// `reset_input_modes`: what a program crashed with on goes off, the
    /// cursor it hid comes back, and the screen and scrollback stay as they
    /// were (that's what clear_screen is for).
    @Test func resetTurnsOffWhatAProgramLeftOn() throws {
        let s = try session()
        s.show(promptMark + "vim\u{1b}]133;C\u{07}")
        s.show(programModes + "\u{1b}[?25l" + "A7\r\n")
        #expect(s.inputModeSummary == ["mouse": "on", "focus": "on", "paste": "on", "kitty": "1", "cursor": "off"])
        #expect(s.scrollbackText().contains("A7"))
        s.resetInputModes()
        #expect(s.inputModeSummary == ["mouse": "off", "focus": "off", "paste": "off", "kitty": "0", "cursor": "on"])
        // Nothing written to the program and nothing cleared on the screen.
        #expect(s.scrollbackText().contains("A7"))
    }

    /// A reset asked for in the middle of an escape sequence waits for the
    /// sequence's end before the kitty flags go (a parse can't write into
    /// its own terminal), and every mode is off meanwhile.
    @Test func resetMidSequenceWaitsForTheEnd() throws {
        let s = try session()
        s.show(programModes)
        s.show("\u{1b}[?10")  // a read that ended inside a sequence
        s.resetInputModes()
        #expect(s.inputModeSummary["mouse"] == "off")
        #expect(s.inputModeSummary["kitty"] == "1")
        s.show("04h")  // what the sequence was going to say still lands
        #expect(s.inputModeSummary["focus"] == "on")
        #expect(s.inputModeSummary["kitty"] == "0")
    }

    /// Each of the four mouse reporting modes is noticed, and X10 (mode 9)
    /// too: the summary says the mouse is reported whichever it is.
    @Test func everyMouseReportingMode() throws {
        for mode in [9, 1000, 1002, 1003] {
            let s = try session()
            s.show(promptMark + "p\u{1b}]133;C\u{07}" + "\u{1b}[?\(mode)h")
            #expect(s.inputModeSummary["mouse"] == "on", "mode \(mode)")
            s.show("\u{1b}]133;D;137\u{07}")
            #expect(s.inputModeSummary["mouse"] == "off", "mode \(mode)")
        }
    }

    /// A modifier key's own press and release, as a program reading every
    /// key (kitty's report events) hears them: with both Shift keys held,
    /// letting one go is that key's release, though Shift is still on.
    /// The ⌃ keys AppKit keeps from the first responder unless it claims
    /// them: ⌃Return (with Shift or Option too) and ⌃/ alone. Not a ⌘ key:
    /// a menu may have it.
    @Test func keysThePaneClaimsFromAppKit() throws {
        func key(_ chars: String, _ flags: NSEvent.ModifierFlags, code: UInt16? = nil) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1, windowNumber: 0,
                                          context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                          isARepeat: false, keyCode: code ?? (chars == "/" ? 44 : 36)))
        }
        #expect(TerminalView.isProgramsAlways(try key("\r", .control)))
        #expect(TerminalView.isProgramsAlways(try key("\r", [.control, .shift])))
        #expect(TerminalView.isProgramsAlways(try key("\r", [.control, .option])))
        #expect(!TerminalView.isProgramsAlways(try key("\r", [.control, .command])))
        #expect(!TerminalView.isProgramsAlways(try key("\r", [])))
        #expect(!TerminalView.isProgramsAlways(try key("\r", .shift)))
        // Keypad Enter (fn+Return on a laptop) is Return to a program.
        #expect(TerminalView.isProgramsAlways(try key("\u{3}", .control, code: 76)))
        #expect(!TerminalView.isProgramsAlways(try key("\u{3}", [], code: 76)))
        #expect(TerminalView.isProgramsAlways(try key("/", .control)))
        // ⇧ with the key that types "/" alone makes "?" (US): not ⌃/. With
        // the 7 key, which types "/" with ⇧ (German), it's that layout's ⌃/.
        let slash = try key("/", [.control, .shift]), sevenKey = try key("/", [.control, .shift], code: 26)
        #expect(!TerminalView.isProgramsAlways(slash, typedAlone: { _ in "/" }))
        #expect(TerminalView.isProgramsAlways(sevenKey, typedAlone: { _ in "7" }))
        #expect(!TerminalView.isProgramsAlways(try key("/", .command)))
    }

    @Test func eachSideOfAModifierOnItsOwn() {
        func action(_ key: GhosttyKey, _ flags: NSEvent.ModifierFlags, _ sides: Int32...) -> GhosttyKeyAction? {
            TerminalView.modifierAction(key, NSEvent.ModifierFlags(rawValue: flags.rawValue | UInt(sides.reduce(0, |))))
        }
        let (press, release) = (GHOSTTY_KEY_ACTION_PRESS, GHOSTTY_KEY_ACTION_RELEASE)
        #expect(action(GHOSTTY_KEY_SHIFT_LEFT, .shift, NX_DEVICELSHIFTKEYMASK) == press)
        #expect(action(GHOSTTY_KEY_SHIFT_RIGHT, .shift, NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK) == press)
        #expect(action(GHOSTTY_KEY_SHIFT_LEFT, .shift, NX_DEVICERSHIFTKEYMASK) == release)
        #expect(action(GHOSTTY_KEY_SHIFT_RIGHT, []) == release)
        #expect(action(GHOSTTY_KEY_CONTROL_RIGHT, .control, NX_DEVICELCTLKEYMASK) == release)
        #expect(action(GHOSTTY_KEY_ALT_LEFT, .option, NX_DEVICERALTKEYMASK) == release)
        #expect(action(GHOSTTY_KEY_META_RIGHT, .command, NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK) == press)
        // Flags without the side's bits (not from a keyboard): the modifier says.
        #expect(action(GHOSTTY_KEY_SHIFT_LEFT, .shift) == press)
        #expect(action(GHOSTTY_KEY_A, .shift) == nil)
    }
}
