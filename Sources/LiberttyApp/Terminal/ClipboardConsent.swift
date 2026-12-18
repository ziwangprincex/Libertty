import AppKit

/// OSC 52 clipboard reads with `clipboard-read = ask` (Rex's "Allow clipboard
/// access?"): a program asks the clipboard, Libertty asks you once, and
/// Always Allow remembers the program until Libertty quits — on every host,
/// as Rex's prompt says.
///
/// The terminal's clipboard callback runs on the io queue with the session's
/// lock held and must answer before it returns, so the prompt is shown by a
/// helper process (`libertty +clipboard-ask`) that the io queue waits on:
/// the main thread never has to take the lock the io queue holds.
enum ClipboardConsent {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var allowed: Set<String> = []
    /// One prompt at a time.
    private static let promptLock = NSLock()

    /// The name Always Allow remembers a program by.
    static func key(_ program: String) -> String {
        let name = program.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return name.isEmpty ? "a program" : name
    }

    static func isAllowed(_ program: String) -> Bool {
        lock.withLock { allowed.contains(key(program)) }
    }

    static func allow(_ program: String) {
        lock.withLock { allowed.insert(key(program)) }
    }

    /// Forgets every Always Allow (tests).
    static func forgetAll() { lock.withLock { allowed.removeAll() } }

    /// Whether a program may read the clipboard, asking when it must: true
    /// for Allow and Always Allow (which is remembered), false for Don't Allow.
    static func ask(program: String, host: String?) -> Bool {
        if isAllowed(program) { return true }
        promptLock.lock()
        defer { promptLock.unlock() }
        if isAllowed(program) { return true }  // another pane's prompt allowed it meanwhile
        guard let exe = Bundle.main.executableURL else { return false }
        let p = Process()
        p.executableURL = exe
        p.arguments = ["+clipboard-ask", program, host ?? ""]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        switch p.terminationStatus {
        case 0: return true
        case 2: allow(program); return true
        default: return false
        }
    }
}

/// `libertty +clipboard-ask PROGRAM HOST`: the dialog ClipboardConsent shows.
/// Exit 0: allow once; 2: always allow (the program, on every host); 1: no.
enum ClipboardAsk {
    static func run(arguments: [String]) -> Never {
        let program = arguments.first ?? ""
        let host = arguments.count > 1 ? arguments[1] : ""
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)  // no second Dock icon
        app.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        if let icon = NSImage(named: "AppIcon") ?? Bundle.main.image(forResource: "AppIcon") { alert.icon = icon }
        alert.messageText = L10n.t("Allow clipboard access?")
        let who: String
        if program.isEmpty {
            who = L10n.t("A program wants to read the clipboard.")
        } else if host.isEmpty {
            who = String(format: L10n.t("%@ wants to read the clipboard."), program)
        } else {
            who = String(format: L10n.t("%1$@ on %2$@ wants to read the clipboard."), program, host)
        }
        alert.informativeText = who + "\n" + L10n.t("Always Allow applies to all hosts.")
        alert.addButton(withTitle: L10n.t("Allow"))
        alert.addButton(withTitle: L10n.t("Always Allow"))
        alert.addButton(withTitle: L10n.t("Don't Allow"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: exit(0)
        case .alertSecondButtonReturn: exit(2)
        default: exit(1)
        }
    }
}
