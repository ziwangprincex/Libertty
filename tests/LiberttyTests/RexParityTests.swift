import Foundation
import Testing
@testable import LiberttyApp

/// Rex's settings and helpers Libertty took on: cursor thickness, corners
/// and glide; bold text in bright colors; closing the last tab; asking
/// before a program reads the clipboard; the ssh proxy; session links;
/// key hints and list navigation; open at login; paste and match style.
struct RexParityTests {
    // MARK: Config

    @Test func cursorThicknessRoundedAndSmoothRead() {
        var c = Config()
        #expect(c.cursorThickness == 1.5 && !c.cursorRounded && !c.cursorSmooth)
        #expect(c.set("cursor-thickness", "2") == nil && c.cursorThickness == 2)
        #expect(c.set("cursor-thickness", "2.5px") == nil && c.cursorThickness == 2.5)
        #expect(c.set("cursor-thickness", "0.5") == nil && c.cursorThickness == 0.5)
        #expect(c.set("cursor-thickness", "3") == nil && c.cursorThickness == 3)
        #expect(c.set("cursor-thickness", "0.4") != nil && c.cursorThickness == 3)
        #expect(c.set("cursor-thickness", "3.5") != nil)
        #expect(c.set("cursor-thickness", "thick") != nil)
        #expect(c.set("cursor-thickness", "") == nil && c.cursorThickness == 1.5)
        #expect(c.set("cursor-rounded", "true") == nil && c.cursorRounded)
        #expect(c.set("cursor-rounded", "maybe") != nil)
        #expect(c.set("cursor-smooth", "true") == nil && c.cursorSmooth)
        #expect(c.set("cursor-smooth", "") == nil && !c.cursorSmooth)
    }

    @Test func boldBrightClosingLastTabAndOpenAtLoginRead() {
        var c = Config()
        #expect(c.boldBright == .off && c.closingLastTab == .close && !c.openAtLogin)
        for value in ["off", "always", "light", "dark"] {
            #expect(c.set("bold-bright", value) == nil && c.boldBright.rawValue == value)
        }
        #expect(c.set("bold-bright", "sometimes") != nil)
        #expect(c.set("bold-bright", "") == nil && c.boldBright == .off)
        for value in ["keep", "keep-session"] {
            #expect(c.set("closing-last-tab", value) == nil && c.closingLastTab == .keep)
        }
        for value in ["close", "close-session"] {
            #expect(c.set("closing-last-tab", value) == nil && c.closingLastTab == .close)
        }
        #expect(c.set("closing-last-tab", "destroy") != nil)
        #expect(c.set("open-at-login", "true") == nil && c.openAtLogin)
        #expect(c.set("open-at-login", "sometimes") != nil)
        #expect(c.set("open-at-login", "") == nil && !c.openAtLogin)
    }

    @Test func clipboardReadAsks() {
        var c = Config()
        #expect(c.clipboardRead == .deny)
        #expect(c.set("clipboard-read", "ask") == nil && c.clipboardRead == .ask)
        #expect(c.set("clipboard-read", "allow") == nil && c.clipboardRead == .allow)
        #expect(c.set("clipboard-read", "deny") == nil && c.clipboardRead == .deny)
        #expect(c.set("clipboard-read", "true") != nil)
        #expect(c.set("clipboard-read", "") == nil && c.clipboardRead == .deny)
    }

    @Test func sshProxySettingIsValidated() {
        var c = Config()
        #expect(c.sshProxy.isEmpty)
        #expect(c.set("ssh-proxy", "socks5://127.0.0.1:1080") == nil)
        #expect(c.sshProxy == "socks5://127.0.0.1:1080")
        #expect(c.set("ssh-proxy", "http://me:secret@proxy.local:8080") == nil)
        #expect(c.set("ssh-proxy", "not a proxy") != nil)
        #expect(c.set("ssh-proxy", "ftp://host:21") != nil)
        #expect(c.set("ssh-proxy", "") == nil && c.sshProxy.isEmpty)
    }

    // MARK: SSH proxy

    @Test func proxyAddressesParse() throws {
        let socks = try #require(SSHProxy.parse("socks5://127.0.0.1:1080"))
        #expect(socks.kind == .socks5 && socks.host == "127.0.0.1" && socks.port == 1080)
        #expect(socks.user == nil && socks.password == nil && socks.authorization == nil)
        #expect(socks.redacted == "socks5://127.0.0.1:1080")

        let http = try #require(SSHProxy.parse("http://me%40work:pass%3Aword@proxy.example:3128"))
        #expect(http.kind == .http && http.host == "proxy.example" && http.port == 3128)
        #expect(http.user == "me@work" && http.password == "pass:word")
        #expect(http.authorization == "Basic " + Data("me@work:pass:word".utf8).base64EncodedString())
        #expect(http.redacted == "http://me@work@proxy.example:3128")
        #expect(SSHProxy.redact("http://me:secret@proxy.example:3128") == "http://me@proxy.example:3128")

        let v6 = try #require(SSHProxy.parse("socks5://[::1]:9050"))
        #expect(v6.host == "::1" && v6.redacted == "socks5://[::1]:9050")

        for bad in ["", "host:1080", "socks5://host", "socks5://host:0", "socks5://host:70000",
                    "https://host:443", "http://:8080", "socks5://host:port"] {
            #expect(SSHProxy.parse(bad) == nil, "\(bad)")
        }
        #expect(SSHProxy.parse("  socks5://host:1080  ")?.port == 1080)
    }

    @Test func proxyFailuresSayWhatWentWrong() {
        let a = "socks5://host:1080"
        #expect(SSHProxy.Failure.notAnAddress(a).errorDescription == "\(a) isn't a proxy address. Write it as socks5://host:port or http://host:port.")
        #expect(SSHProxy.Failure.needsCredentials(a).errorDescription == "\(a) needs a user name and password.")
        #expect(SSHProxy.Failure.refusedCredentials(a).errorDescription == "\(a) didn't accept the user name and password.")
        #expect(SSHProxy.Failure.notSOCKS5(a).errorDescription == "\(a) didn't answer as a SOCKS5 proxy.")
        #expect(SSHProxy.Failure.notHTTP(a).errorDescription == "\(a) didn't answer as an HTTP proxy.")
    }

    @Test func proxyCommandRunsThisBinaryThroughTheAddress() throws {
        let proxy = try #require(SSHProxy.parse("http://me:secret@proxy.example:8080"))
        let command = proxy.proxyCommand(executable: "/Applications/Libertty.app/Contents/MacOS/Libertty")
        #expect(command.hasPrefix("'/Applications/Libertty.app/Contents/MacOS/Libertty' +proxy-connect --proxy '"))
        #expect(command.hasSuffix("' %h %p"))
        #expect(command.contains("http://me:secret@proxy.example:8080"))
        // The helper is a hidden command of the CLI.
        #expect(CLISpec.command(named: "+proxy-connect")?.hidden == true)
    }

    // MARK: Session links

    @Test func sessionLinksRoundTrip() throws {
        let link = SessionLink.link(for: "abc-123")
        #expect(link == "libertty://session/abc-123")
        let url = try #require(URL(string: link))
        #expect(SessionLink.sessionID(from: url) == "abc-123")
        // IDs with characters a URL path would split or encode.
        let odd = "a/b c?d"
        let encoded = try #require(URL(string: SessionLink.link(for: odd)))
        #expect(SessionLink.sessionID(from: encoded) == odd)
        #expect(SessionLink.sessionID(from: try #require(URL(string: "libertty://session/"))) == nil)
        #expect(SessionLink.sessionID(from: try #require(URL(string: "libertty://settings/server"))) == nil)
        #expect(SessionLink.sessionID(from: try #require(URL(string: "https://session/abc"))) == nil)
    }

    // MARK: Actions & key hints

    @Test func rexActionsParseAndRoundTrip() {
        for (name, action) in [("copy_session_link", Action.copySessionLink), ("show_key_hints", .showKeyHints),
                               ("list_next", .listNext), ("list_previous", .listPrevious),
                               ("paste_matching_style", .pasteMatchingStyle)] {
            #expect(Action(name) == action)
            #expect(action.configString == name)
        }
        #expect(Action.catalog.contains { $0.0 == "show_key_hints" })
        #expect(Action.catalog.contains { $0.0 == "copy_session_link" })
        #expect(Action.catalog.contains { $0.0 == "list_next" })
    }

    @Test func keyHintsListWhatCanFollow() throws {
        var c = Config()
        for line in ["keybind = ctrl+b>c=new_tab", "keybind = ctrl+b>v=new_split:right",
                     "keybind = resize/left=resize_split:left,10", "keybind = resize/x>y=equalize_splits"] {
            #expect(c.set("keybind", String(line.dropFirst("keybind = ".count))) == nil)
        }
        let table = c.keybindTable
        let prefix = try #require(Trigger.sequence("ctrl+b"))
        let next = table.keyHints(after: prefix, stack: [])
        #expect(Set(next.compactMap(\.key)) == Set([Trigger("c"), Trigger("v")].compactMap { $0 }))
        #expect(next.contains { $0.key == Trigger("c") && $0.action == .newTab })
        #expect(next.contains { $0.key == Trigger("v") && $0.action == .newSplit(.right) })

        // In a mode: its own keys; with nothing pressed in the mode, every
        // key it binds and the first keys of its sequences.
        let mode = [KeyModes.Frame(name: "resize", once: false)]
        let modeNext = table.keyHints(after: [], stack: mode)
        #expect(modeNext.contains { $0.key == Trigger("left") && $0.action == .resizeSplit(.left, 10) })
        #expect(modeNext.contains { $0.key == Trigger("x") && $0.action == nil })
        #expect(!modeNext.contains { $0.key == Trigger("c") })
        // Outside a mode with nothing pressed: sequences' first keys, no single-key bindings.
        let top = table.keyHints(after: [], stack: [])
        #expect(top.filter { $0.action != nil }.isEmpty)
        #expect(top.contains { $0.key == prefix[0] && $0.action == nil })
    }

    @Test func listNavigationMovesTheOpenPane() throws {
        // No list open: nothing to move, the key is still taken.
        #expect(CommandPalette.moveSelection(1) == false)
    }

    // MARK: Clipboard consent

    @Test func clipboardConsentRemembersPrograms() {
        ClipboardConsent.forgetAll()
        #expect(!ClipboardConsent.isAllowed("cat"))
        ClipboardConsent.allow("Cat")
        #expect(ClipboardConsent.isAllowed("cat"))
        #expect(ClipboardConsent.isAllowed(" CAT "))
        #expect(!ClipboardConsent.isAllowed("less"))
        #expect(ClipboardConsent.key("  ") == "a program")
        // Always Allow applies to all hosts: the key is the program alone.
        #expect(ClipboardConsent.isAllowed("cat"))
        ClipboardConsent.forgetAll()
        #expect(!ClipboardConsent.isAllowed("cat"))
    }
}
