import AppKit
import LiberttyCore

/// Copy Debug Info (`copy_debug_info`, Rex's): what a bug report needs, as
/// text to paste into one — Libertty's version, the Mac and macOS, the
/// windows, liberttyd's state, and the settings that differ from the
/// defaults. Such a report is usually posted where anyone can read it, so
/// nothing in it names a person or a place: not this Mac's name, not a
/// host's, no path, no command, no text a keybind types — those settings
/// say only that they're set.
enum DebugInfo {
    /// Settings whose values are the user's own text — a command, a folder,
    /// a URL, a program allowed to resume: said to be set, not shown.
    /// (`keybind` is counted: its lines may type text, a password even.)
    static let privateKeys: Set<String> = [
        "command", "working-directory", "browser-search", "jupyter", "worktree-dir", "ssh-agent-socket",
        "config-file", "program-resume-trust",
    ]

    /// A value that may say where something is on this Mac, or whose it is:
    /// a path, a home folder, an address.
    static func looksPrivate(_ value: String) -> Bool {
        value.contains("/") || value.contains("\\") || value.hasPrefix("~") || value.contains("@")
    }

    /// The settings that differ from the defaults, a line each, as the
    /// config file writes them — the private ones as `(set)`, keybinds as a count.
    static func settingsLines(_ config: Config, defaults: Config = Config()) -> [String] {
        var lines: [String] = []
        for (key, _) in Config.documentation where key != "config-file" {
            let values = config.values(of: key)
            guard values != defaults.values(of: key) else { continue }
            if key == "keybind" {
                lines.append("keybind: \(values.count) line\(values.count == 1 ? "" : "s")")
            } else if privateKeys.contains(key) {
                lines.append("\(key) = (set)")
            } else {
                for value in values { lines.append("\(key) = " + (looksPrivate(value) ? "(set)" : value)) }
            }
        }
        return lines
    }

    /// What's said, gathered (`copy`) or made up (the unit tests).
    struct Facts {
        var version: String
        var debugBuild: Bool
        var system: String
        var model: String
        var chip: String
        var memory: String
        var language: String
        var windows: Int
        var hostWindows: Int
        var tabs: Int
        var panes: Int
        var persistence: Bool
        /// liberttyd's `info` (or what an older one's welcome said); nil: nothing answered.
        var daemon: [String: Any]?
        /// Whether the liberttyd answering is the build this Libertty ships (nil: can't tell).
        var daemonShipped: Bool?
        var settings: [String]
        var now = Date()
    }

    static func text(_ f: Facts) -> String {
        var lines = ["Libertty \(f.version)" + (f.debugBuild ? " (debug build)" : "")]
        lines.append([f.system, f.model, f.chip, f.memory].filter { !$0.isEmpty }.joined(separator: " · "))
        let windows = "\(f.windows) window\(f.windows == 1 ? "" : "s")" + (f.hostWindows > 0 ? " (\(f.hostWindows) on a host)" : "")
        lines.append("Interface: \(f.language) · \(windows), \(f.tabs) tab\(f.tabs == 1 ? "" : "s"), \(f.panes) pane\(f.panes == 1 ? "" : "s")")
        if let d = f.daemon {
            var parts = ["build \(d["build"] as? String ?? "?")", "protocol \(d["version"] as? Int ?? 0)"]
            if let started = d["started"] as? Double { parts.append("up " + duration(f.now.timeIntervalSince1970 - started)) }
            var line = "liberttyd: " + parts.joined(separator: ", ")
            let sessions = d["sessions"] as? Int ?? 0, shown = d["shown"] as? Int ?? 0
            line += " · \(sessions) session\(sessions == 1 ? "" : "s") (\(shown) shown)"
            if let clients = d["clients"] as? Int { line += ", \(clients) client\(clients == 1 ? "" : "s")" }
            switch f.daemonShipped {
            case true?: line += " · the one this Libertty ships"
            case false?: line += " · not the one this Libertty ships"
            case nil: break
            }
            if d["old"] as? Bool == true { line += " · an older liberttyd" }
            lines.append(line)
        } else {
            lines.append("liberttyd: not running" + (f.persistence ? "" : " (session-persistence is off, or it couldn't start)"))
        }
        lines.append("Settings changed from the defaults:" + (f.settings.isEmpty ? " none" : ""))
        lines += f.settings.map { "  " + $0 }
        return lines.joined(separator: "\n") + "\n"
    }

    /// "2h 5m", "3d 4h", "40s".
    static func duration(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h \(s % 3600 / 60)m" }
        return "\(s / 86400)d \(s % 86400 / 3600)h"
    }

    /// Gather it (liberttyd asked off the main thread) and put it on the clipboard.
    static func copy() {
        // The terminal windows AppKit has, held back or not (a probe's has
        // no app delegate to list it).
        let controllers = NSApp.windows.compactMap { $0.windowController as? TerminalWindowController }
            .filter { $0 !== QuickTerminal.shared.windowController }
        var facts = Facts(
            version: (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev",
            debugBuild: _isDebugAssertConfiguration(),
            system: "macOS " + ProcessInfo.processInfo.operatingSystemVersionString
                .replacingOccurrences(of: "Version ", with: "").replacingOccurrences(of: "Build ", with: ""),
            model: HostChip.model, chip: HostChip.chip, memory: HostChip.memory,
            language: L10n.language,
            windows: controllers.count, hostWindows: controllers.filter { $0.host != nil }.count,
            tabs: controllers.reduce(0) { $0 + $1.everyTab.count }, panes: controllers.reduce(0) { $0 + $1.allPanes.count },
            persistence: Persistence.enabled, daemon: nil, daemonShipped: nil,
            settings: settingsLines(ConfigStore.shared.config))
        let shipped = Persistence.daemonExecutable.map { DaemonServer.buildID(ofExecutable: $0) }
        DispatchQueue.global(qos: .userInitiated).async {
            switch DaemonClient.request(.info, needing: "admin", timeout: 3, address: .local) {
            case .answered(let frame): facts.daemon = frame.json
            case .unsupported:
                if let w = DaemonClient.hello(timeout: 3) {
                    facts.daemon = ["version": w.version, "build": w.build, "old": true]
                }
            case .unanswered: break
            }
            if let build = facts.daemon?["build"] as? String, let shipped { facts.daemonShipped = build == shipped }
            let text = text(facts)
            DispatchQueue.main.async {
                let board = TerminalView.clipboard
                board.clearContents()
                board.setString(text, forType: .string)
            }
        }
    }
}
