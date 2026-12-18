import Foundation
import Testing
@testable import LiberttyApp

/// Copy Debug Info: what a bug report needs, and nothing that names the
/// person it came from.
struct DebugInfoTests {
    /// The settings that differ, written as the config file writes them;
    /// the ones whose values are the user's own words say only that
    /// they're set.
    @Test func settingsSayWhatChanged() {
        var c = Config()
        #expect(DebugInfo.settingsLines(c).isEmpty)
        c.fontSize = 15
        c.workingDirectory = "/Users/someone/secret project"
        c.command = "op secret-tool"
        c.keybinds = ["cmd+b=new_tab", "cmd+j=new_window"]
        c.clipboardRead = .allow
        let lines = DebugInfo.settingsLines(c)
        #expect(lines.contains("font-size = 15"))
        #expect(lines.contains("clipboard-read = allow"))
        #expect(lines.contains("working-directory = (set)"))
        #expect(lines.contains("command = (set)"))
        #expect(lines.contains("keybind: 2 lines"))
        #expect(!lines.contains { $0.contains("secret") || $0.contains("someone") })
    }

    /// A value that may say where something is, or whose it is — an
    /// address, a home folder — is set, not shown.
    @Test func privateLookingValuesAreSet() {
        #expect(DebugInfo.looksPrivate("/usr/local/bin"))
        #expect(DebugInfo.looksPrivate("~/notes"))
        #expect(DebugInfo.looksPrivate("me@example.com"))
        #expect(DebugInfo.looksPrivate("C:\\Users\\me"))
        #expect(!DebugInfo.looksPrivate("3"))
        #expect(!DebugInfo.looksPrivate("catppuccin-mocha"))
    }

    /// One keybind is a line, not lines.
    @Test func oneKeybindLine() {
        var c = Config()
        c.keybinds = ["cmd+b=new_tab"]
        #expect(DebugInfo.settingsLines(c) == ["keybind: 1 line"])
    }

    @Test func factsReadAsAParagraph() {
        var f = DebugInfo.Facts(version: "0.7.12", debugBuild: false, system: "macOS 26.0", model: "Mac16,1",
                                chip: "Apple M4", memory: "24 GB", language: "en", windows: 2, hostWindows: 0,
                                tabs: 3, panes: 4, persistence: true, daemon: nil, daemonShipped: nil, settings: [])
        var text = DebugInfo.text(f)
        #expect(text.hasPrefix("Libertty 0.7.12\n"))
        #expect(text.contains("macOS 26.0 · Mac16,1 · Apple M4 · 24 GB"))
        #expect(text.contains("Interface: en · 2 windows, 3 tabs, 4 panes"))
        #expect(text.contains("liberttyd: not running"))
        #expect(text.contains("Settings changed from the defaults: none"))
        f.debugBuild = true
        f.windows = 1
        f.tabs = 1
        f.panes = 1
        f.hostWindows = 1
        f.daemon = ["build": "abc123", "version": 4, "started": f.now.timeIntervalSince1970 - 65,
                    "sessions": 2, "shown": 1, "clients": 1]
        f.daemonShipped = true
        f.settings = ["font-size = 15"]
        text = DebugInfo.text(f)
        #expect(text.hasPrefix("Libertty 0.7.12 (debug build)\n"))
        #expect(text.contains("Interface: en · 1 window (1 on a host), 1 tab, 1 pane"))
        #expect(text.contains("liberttyd: build abc123, protocol 4, up 1m · 2 sessions (1 shown), 1 client · the one this Libertty ships"))
        #expect(text.contains("Settings changed from the defaults:\n  font-size = 15\n"))
    }

    @Test func daemonsThatArentOursAreSaid() {
        var f = DebugInfo.Facts(version: "1", debugBuild: false, system: "", model: "", chip: "", memory: "",
                                language: "en", windows: 0, hostWindows: 0, tabs: 0, panes: 0, persistence: true,
                                daemon: ["build": "old", "version": 3], daemonShipped: false, settings: [])
        f.daemon?["old"] = true
        let text = DebugInfo.text(f)
        #expect(text.contains("not the one this Libertty ships · an older liberttyd"))
    }

    @Test func durationsReadPlainly() {
        #expect(DebugInfo.duration(0) == "0s")
        #expect(DebugInfo.duration(59) == "59s")
        #expect(DebugInfo.duration(60) == "1m")
        #expect(DebugInfo.duration(3599) == "59m")
        #expect(DebugInfo.duration(3600) == "1h 0m")
        #expect(DebugInfo.duration(7500) == "2h 5m")
        #expect(DebugInfo.duration(86400 * 3 + 4 * 3600) == "3d 4h")
        #expect(DebugInfo.duration(-5) == "0s")
    }
}
