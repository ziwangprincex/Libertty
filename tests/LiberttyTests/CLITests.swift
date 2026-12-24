import Foundation
import Testing
@testable import LiberttyApp
@testable import LiberttyCore

/// The command line's shape (`+complete`), `remote-control`, and what
/// `+daemon` reads of liberttyd's log.
struct CLITests {
    /// Fixed candidates, so nothing here asks a liberttyd or reads the config.
    private let sources = CLISpec.Sources(
        sessions: { [.init(value: "1a2b3c4d", doc: "zsh  ~/src"), .init(value: "5e6f7a8b")] },
        actions: { [.init(value: "new_split:right"), .init(value: "new_tab")] },
        themes: { [.init(value: "Tokyo Night")] },
        configKeys: { [.init(value: "font-size"), .init(value: "window-theme")] },
        configValues: { $0 == "window-theme" ? [.init(value: "dark"), .init(value: "light")] : [] },
        conversations: { [.init(value: "c0ffee00")] },
        hosts: { [.init(value: "devbox")] },
        keys: { [.init(value: "enter"), .init(value: "ctrl+")] })

    private func values(_ words: String...) -> [String] { CLISpec.complete(words, sources: sources).candidates.map(\.value) }
    private func directives(_ words: String...) -> [CLISpec.Directive] { CLISpec.complete(words, sources: sources).directives }

    @Test func commandNames() {
        let all = values("+")
        #expect(all.contains("+daemon") && all.contains("+clients") && all.contains("+completions"))
        // Hidden: internal, or spelled another way.
        #expect(!all.contains("+complete") && !all.contains("+agent-hook") && !all.contains("+h"))
        #expect(values("+da") == ["+daemon"])
        // Every name once.
        let names = CLISpec.commands.flatMap { [$0.name] + $0.aliases }
        #expect(Set(names).count == names.count)
        #expect(CLISpec.command(named: "+h")?.name == "+help")
        #expect(CLISpec.command(named: "+nope") == nil)
    }

    /// A command the CLI runs but CLISpec doesn't know is refused as unknown:
    /// every `case "+…"` of its dispatch must be in the table.
    @Test func everyDispatchedCommandIsInTheTable() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/LiberttyApp/App/CLI.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let dispatch = try #require(text.range(of: "switch command {").map { text[$0.upperBound...] })
        let body = dispatch[..<(dispatch.range(of: "default:")?.lowerBound ?? dispatch.endIndex)]
        let cases = try Regex(#""(\+[a-z-]+)""#)
        let names = body.matches(of: cases).compactMap { $0.output[1].substring.map(String.init) }
        #expect(names.count > 40)
        for name in names { #expect(CLISpec.command(named: name) != nil, "\(name) isn't in CLISpec.commands") }
    }

    @Test func flagsAndTheirValues() {
        // Flags not given yet; --host for the commands that take one.
        let capture = values("+capture", "1a2b3c4d", "--scrollback", "-")
        #expect(capture.contains("--ansi") && capture.contains("--host") && !capture.contains("--scrollback"))
        #expect(values("+focus", "-").contains("--host"))
        #expect(values("+wait", "1a2b3c4d", "--until", "") == ["exit", "idle=", "prompt"])
        #expect(directives("+wait", "1a2b3c4d", "--until", "") == [.nospace])
        #expect(values("+connect", "") == ["devbox"])
        #expect(values("+capture", "") == ["1a2b3c4d", "5e6f7a8b"])
        // Another machine's sessions aren't looked up at each Tab.
        #expect(values("+capture", "--host", "devbox", "").isEmpty)
        #expect(directives("+open", "") == [.files])
        #expect(directives("+split", "--cwd", "") == [.dirs])
        // Comma lists: what's not there yet, after what is.
        #expect(values("+events", "--for", "working,").contains("working,done"))
        #expect(!values("+events", "--for", "working,").contains("working,working"))
        #expect(values("+send-key", "1a2b3c4d", "") == ["enter", "ctrl+"])
        #expect(values("+resume", "") == ["c0ffee00"])
        #expect(values("+completions", "") == ["zsh", "bash", "fish"])
    }

    @Test func tabZoomAndAPICandidates() {
        #expect(values("+tab", "") == ["close", "focus", "inspect", "list", "ls", "move", "new", "rename", "select"])
        #expect(values("+tab", "select", "") == values("+capture", ""))
        #expect(values("+zoom", "--o").sorted() == ["--off", "--on"])
        #expect(values("+api", "") == ["call", "describe", "list"])
        #expect(values("+api", "describe", "") == AutomationAPI.methods.map(\.name).sorted())
        let completion = CLISpec.complete(["+api", "call", "cap"], sources: sources)
        #expect(CLISpec.lines(completion, shell: "bash", current: "cap") == ["capture"])
    }

    @Test func groupedCommandsCompleteTheirOwnFlagsAndArguments() {
        #expect(values("+completion", "") == values("+completions", ""))
        #expect(values("+fwd", "").contains("list"))
        #expect(values("+skill", "") == ["remove", "setup", "show", "status"])
        #expect(values("+window", "") == values("+tab", ""))
        #expect(values("+session", "wait", "--until", "") == values("+wait", "--until", ""))
        #expect(values("+block", "new", "--split", "") == ["above", "below", "left", "right"])
        #expect(values("+block", "new", "--block", "") == values("+capture", ""))
        #expect(values("+block", "types", "--") == ["--json"])
        #expect(values("+config", "get", "") == values("+get", ""))
    }

    @Test func aCommandToRun() {
        // -e COMMAND: its name, then (its arguments) files.
        #expect(directives("+new-window", "-e", "") == [.commands])
        #expect(directives("+new-window", "-e", "vim", "") == [.files])
        #expect(directives("+split", "1a2b3c4d", "-e", "make", "test", "") == [.files])
    }

    @Test func settings() {
        #expect(values("+set", "") == ["font-size=", "window-theme="])
        #expect(directives("+set", "") == [.nospace])
        #expect(values("+set", "window-theme=") == ["window-theme=dark", "window-theme=light"])
        #expect(values("+set", "font-size=14", "") == ["font-size=", "window-theme="])
        #expect(values("+get", "") == ["font-size", "window-theme"])
        #expect(values("+action", "") == ["new_split:right", "new_tab"])
    }

    @Test func linesForEachShell() {
        let completion = CLISpec.Completion(candidates: [.init(value: "+daemon", doc: "liberttyd\tand more"), .init(value: "+diff")],
                                            directives: [.nospace])
        #expect(CLISpec.lines(completion, shell: "zsh", current: "+da") == ["+daemon\tliberttyd and more", "+diff", ":nospace"])
        // bash matches nothing itself: only what fits, without descriptions.
        #expect(CLISpec.lines(completion, shell: "bash", current: "+da") == ["+daemon", ":nospace"])
    }

    @Test func actionSpellings() {
        #expect(CLISpec.spellings(of: "new_split:right|down") == ["new_split:right", "new_split:down"])
        #expect(CLISpec.spellings(of: "goto_tab:N") == ["goto_tab:"])
        #expect(CLISpec.spellings(of: "new_tab") == ["new_tab"])
    }

    @Test func liveSourcesNameRealThings() {
        let live = CLISpec.liveSources
        #expect(live.configKeys().contains { $0.value == "remote-control" })
        #expect(live.configValues("window-padding-color").map(\.value).contains("extend"))
        #expect(live.configValues("remote-control").map(\.value) == ["true", "false"])
        #expect(live.actions().contains { $0.value == "new_split:right" })
        // What +action refuses to send isn't offered.
        #expect(!live.actions().contains { $0.value.hasPrefix("text:") || $0.value == "quit" })
        #expect(live.keys().contains { $0.value == "page_up" })
    }

    // MARK: remote-control

    private func config(_ remoteControl: Bool) -> Config {
        var c = Config()
        _ = c.set("remote-control", remoteControl ? "true" : "false")
        return c
    }

    @Test func remoteControlRefusesDriving() {
        let off = config(false), on = config(true)
        #expect(Config().remoteControl)
        #expect(RemoteControlPolicy.refusal("+split", [], config: on) == nil)
        for command in ["+tab", "+zoom", "+split", "+send", "+send-key", "+action", "+focus", "+new-window", "+kill-session", "+prompt", "+resume", "+do"] {
            #expect(RemoteControlPolicy.refusal(command, ["x"], config: off) != nil, "\(command)")
        }
        // Reading, and showing something, still work.
        for command in ["+capture", "+list-sessions", "+wait", "+events", "+history", "+open", "+diff", "+list-panes", "+clients"] {
            #expect(RemoteControlPolicy.refusal(command, ["x"], config: off) == nil, "\(command)")
        }
        #expect(RemoteControlPolicy.refusal("+daemon", ["status"], config: off) == nil)
        #expect(RemoteControlPolicy.refusal("+daemon", ["logs", "-f"], config: off) == nil)
        #expect(RemoteControlPolicy.refusal("+daemon", ["stop", "--force"], config: off) != nil)
        #expect(RemoteControlPolicy.refusal("+daemon", ["restart"], config: off) != nil)
        // Whether there's an update: reading; installing it: not.
        #expect(RemoteControlPolicy.refusal("+update", ["--check"], config: off) == nil)
        #expect(RemoteControlPolicy.refusal("+update", [], config: off) != nil)
        #expect(RemoteControlPolicy.refusal("+update", [], config: on) == nil)
    }

    @Test func remoteControlRefusesPairingAndForgetsDevices() {
        let off = config(false), on = config(true)
        // Giving a device access to the terminals is driving.
        #expect(RemoteControlPolicy.refusal("+pair", [], config: off) != nil)
        #expect(RemoteControlPolicy.refusal("+pair", ["--name", "Phone"], config: off) != nil)
        #expect(RemoteControlPolicy.refusal("+pair", ["--json"], config: on) == nil)
        // So is taking it away, or naming one; which devices there are is reading.
        #expect(RemoteControlPolicy.refusal("+devices", [], config: off) == nil)
        #expect(RemoteControlPolicy.refusal("+devices", ["--json"], config: off) == nil)
        #expect(RemoteControlPolicy.refusal("+devices", ["list"], config: off) == nil)
        #expect(RemoteControlPolicy.refusal("+devices", ["list", "--json"], config: off) == nil)
        #expect(RemoteControlPolicy.refusal("+devices", ["revoke", "1a2b3c4d"], config: off) != nil)
        #expect(RemoteControlPolicy.refusal("+devices", ["rename", "1a2b3c4d", "Phone"], config: off) != nil)
        #expect(RemoteControlPolicy.refusal("+devices", ["revoke", "1a2b3c4d"], config: on) == nil)
        // The app refuses its requests the same way.
        #expect(RemoteControlPolicy.refuses(["kind": "pair"], config: off))
        #expect(RemoteControlPolicy.refuses(["kind": "devices", "op": "revoke"], config: off))
        #expect(RemoteControlPolicy.refuses(["kind": "devices", "op": "rename"], config: off))
        #expect(!RemoteControlPolicy.refuses(["kind": "devices", "op": "list"], config: off))
        #expect(!RemoteControlPolicy.refuses(["kind": "devices"], config: off))
        #expect(!RemoteControlPolicy.refuses(["kind": "pair"], config: on))
    }

    @Test func remoteControlLetsAnAgentNameItsOwnSession() {
        let off = config(false), env = ["LIBERTTY_SESSION": "1a2b3c4d"]
        #expect(RemoteControlPolicy.refusal("+rename-session", ["fix login"], config: off, environment: env) == nil)
        #expect(RemoteControlPolicy.refusal("+rename-session", ["1a2b3c4d", "fix login"], config: off, environment: env) == nil)
        #expect(RemoteControlPolicy.refusal("+rename-session", ["5e6f7a8b", "theirs"], config: off, environment: env) != nil)
        // Outside a Libertty pane there's no own session.
        #expect(RemoteControlPolicy.refusal("+rename-session", ["mine"], config: off, environment: [:]) != nil)
    }

    @Test func theAppRefusesToo() throws {
        let off = config(false)
        #expect(RemoteControlPolicy.refuses(["kind": "split"], config: off))
        #expect(RemoteControlPolicy.refuses(["action": "new_tab"], config: off))
        #expect(!RemoteControlPolicy.refuses(["kind": "open"], config: off))
        #expect(!RemoteControlPolicy.refuses(["kind": "list-panes"], config: off))
        #expect(!RemoteControlPolicy.refuses(["kind": "split"], config: config(true)))
        #expect(!RemoteControlPolicy.refuses(["kind": "browser"], config: off))
        #expect(!RemoteControlPolicy.refuses(["kind": "queue", "op": "list"], config: off))
        // A kind it doesn't know is refused, not let through to the action it carries.
        #expect(RemoteControlPolicy.refuses(["kind": "x", "action": "new_window"], config: off))
        #expect(RemoteControlPolicy.refuses(["kind": "", "action": "new_window"], config: off))
        // As `open -a Libertty --args --new-window command=…` asks for it at launch.
        let launch = try #require(CLI.newWindowRequest(launchArguments: ["Libertty", "--new-window", "command=make"]))
        #expect(RemoteControlPolicy.refuses(launch, config: off))
        #expect(!RemoteControlPolicy.refuses(launch, config: config(true)))
        var c = Config()
        #expect(c.set("remote-control", "maybe") != nil)
    }

    /// Writing the config file changes what every window does and what a new
    /// pane runs: driving. Seeing what an import would add is reading.
    @Test func remoteControlRefusesWritingTheConfig() {
        let off = config(false)
        for command in ["+set", "+unset", "+import-ghostty"] {
            #expect(RemoteControlPolicy.refusal(command, ["font-size=14"], config: off) != nil, "\(command)")
        }
        #expect(RemoteControlPolicy.refusal("+import-ghostty", ["--dry-run"], config: off) == nil)
        #expect(RemoteControlPolicy.refusal("+set", ["font-size=14"], config: config(true)) == nil)
    }

    /// browser-automation, remote-control and config-file are yours to
    /// change: no setting action sent from outside changes them, nor binds
    /// a key that would — whatever remote-control says.
    @Test func aProgramDoesntChangeWhatGuardsIt() {
        for text in ["set_setting:browser-automation=true", "toggle_setting:browser-automation",
                     "toggle_setting:remote-control", "reset_setting:remote-control", "set_setting:remote-control=true",
                     "cycle_setting:remote-control:true,false",
                     "set_setting:keybind=enter=set_setting:browser-automation=true",
                     "set_setting:keybind=cmd+b=set_setting:keybind=enter=toggle_setting:remote-control"] {
            guard let action = Action(text) else { Issue.record("\(text) didn't parse"); continue }
            #expect(SettingActions.changesGuarded(action), "\(text)")
            #expect(!ActionDispatcher.allowedRemotely(action), "\(text)")
        }
        for text in ["set_setting:font-size=16", "toggle_setting:copy-on-select", "set_setting:keybind=cmd+b=new_tab"] {
            guard let action = Action(text) else { Issue.record("\(text) didn't parse"); continue }
            #expect(!SettingActions.changesGuarded(action), "\(text)")
            #expect(ActionDispatcher.allowedRemotely(action), "\(text)")
        }
        #expect(SettingActions.bindsGuarded("global:ctrl+b=toggle_setting:browser-automation"))
        #expect(!SettingActions.bindsGuarded("cmd+b=toggle_setting:copy-on-select"))
    }

    /// `+import-ghostty --from FILE --yes` doesn't bring them in either.
    @Test func anImportLeavesThemOut() {
        let entries = [("remote-control", "true", "true"), ("browser-automation", "true", "true"),
                       ("keybind", "cmd+b=toggle_setting:browser-automation", "cmd+b=toggle_setting:browser-automation"),
                       ("font-size", "15", "15")].map { (key: $0.0, value: $0.1, raw: $0.2) }
        let plan = GhosttyImport.plan(entries, libertty: (keys: [], lines: []))
        #expect(plan.lines == ["font-size = 15"])
        #expect(plan.refused.contains { $0.hasPrefix("keybind = cmd+b=toggle_setting:browser-automation") })
    }

    // MARK: liberttyd's log

    @Test func readingTheLog() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("libertty-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("one\ntwo\nthree\nfour\n".utf8).write(to: url)
        #expect(DaemonServer.readLog(url.path, from: nil, lines: 2)?.0 == "three\nfour\n")
        #expect(DaemonServer.readLog(url.path, from: nil, lines: 9)?.0 == "one\ntwo\nthree\nfour\n")
        #expect(DaemonServer.readLog(url.path, from: nil, lines: 0)?.0 == "")
        let all = try #require(DaemonServer.readLog(url.path, from: nil, lines: nil))
        #expect(all.0 == "one\ntwo\nthree\nfour\n" && all.1 == 19)
        // Following it: what came since; one that shrank, from its start.
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("five\n".utf8))
        try handle.close()
        #expect(DaemonServer.readLog(url.path, from: 19, lines: nil)?.0 == "five\n")
        #expect(DaemonServer.readLog(url.path, from: 24, lines: nil)?.0 == "")
        try Data("new\n".utf8).write(to: url)
        #expect(DaemonServer.readLog(url.path, from: 24, lines: nil)?.0 == "new\n")
        #expect(DaemonServer.readLog(url.path + ".none", from: nil, lines: 5) == nil)
    }

    @Test func clientsRoundTrip() throws {
        let c = ConnectedClient(pid: 42, process: "Libertty", client: "cli +events", since: 1, session: "1a2b3c4d",
                                listening: true, waiting: ["5e6f7a8b"])
        let back = try JSONDecoder().decode(ConnectedClient.self, from: JSONEncoder().encode(c))
        #expect(back.pid == 42 && back.client == "cli +events" && back.session == "1a2b3c4d" && back.listening && back.waiting == ["5e6f7a8b"])
        #expect(CLI.isMissing("no such session") && CLI.isMissing("no session 1a2b3c4d") && !CLI.isMissing("unknown key x"))
    }

    /// Numbers and paths typed at the command line: whatever is typed, no
    /// trap (`--config-file=`, `--timeout inf`), only a usage error.
    @Test func typedArgumentsDontTrap() {
        #expect(CLI.configFileArgument(["--config-file=~/c"]) == "~/c")
        #expect(CLI.configFileArgument(["--config-file", "/tmp/c"]) == "/tmp/c")
        #expect(CLI.configFileArgument(["--config-file=a=b"]) == "a=b")
        #expect(CLI.configFileArgument(["--config-file="]) == "")
        #expect(CLI.configFileArgument(["--config-file"]) == "")
        #expect(CLI.configFileArgument([]) == nil)
        #expect(CLI.waitSeconds("2.5") == 2.5)
        for bad in ["inf", "-inf", "nan", "0", "-1", "soon", nil] { #expect(CLI.waitSeconds(bad) == nil) }
        // Past what a socket's timeout holds: the most it holds.
        #expect(CLI.waitSeconds("1e300") == Double(Int32.max))
    }

    /// `--host` is the command's when it takes one, before `-e`/`--`; after
    /// them it's the command line's own (`vite --host 0.0.0.0`), and another
    /// command's text keeps it as one of its words.
    @Test func hostIsTakenOnlyWhereItsLibertty() {
        #expect(CLI.hostOption(["--host", "devbox", "--right"], of: "+split") == .given("devbox", rest: ["--right"]))
        #expect(CLI.hostOption(["--right", "--host", "devbox", "-e", "ls"], of: "+split")
            == .given("devbox", rest: ["--right", "-e", "ls"]))
        #expect(CLI.hostOption(["-e", "vite", "--host", "0.0.0.0"], of: "+split") == .none)
        #expect(CLI.hostOption(["-e", "npm", "run", "dev", "--", "--host"], of: "+split") == .none)
        #expect(CLI.hostOption(["-e", "vite", "--host", "0.0.0.0"], of: "+new-session") == .none)
        #expect(CLI.hostOption(["--", "--host", "x"], of: "+capture") == .none)
        #expect(CLI.hostOption(["--host"], of: "+list-sessions") == .missing)
        #expect(CLI.hostOption(["--host", "--json"], of: "+list-sessions") == .missing)
        #expect(CLI.hostOption(["working", "--message", "--host", "flag"], of: "+status") == .none)
        #expect(CLI.hostOption(["--host", "devbox", "1a2b", "fix"], of: "+rename-session") == .given("devbox", rest: ["1a2b", "fix"]))
        // +attach hears it, to say a host's sessions are shown another way.
        #expect(CLI.hostOption(["--host", "devbox", "1a2b"], of: "+attach") == .given("devbox", rest: ["1a2b"]))
    }

    /// `+new-window`/`+new-tab` with Libertty not running: a launch that
    /// asks for that window, its folder and command as they'd be posted —
    /// not `-e`, which makes a one-command run that keeps nothing.
    @Test func aNewWindowAskedAtLaunch() {
        let info = ["kind": "new-window", "tab": "1", "cwd": "/tmp/a=b c", "command": "vite --host 0.0.0.0 -e x"]
        let launch = CLI.newWindowLaunchArguments(info)
        #expect(!launch.contains("-e"))
        #expect(CLI.newWindowRequest(launchArguments: ["/Applications/Libertty.app/Contents/MacOS/Libertty"] + launch) == info)
        // No command: a shell, there.
        let shell = CLI.newWindowLaunchArguments(["kind": "new-window", "tab": "0", "cwd": "/tmp"])
        #expect(CLI.newWindowRequest(launchArguments: shell) == ["kind": "new-window", "tab": "0", "cwd": "/tmp"])
        #expect(CLI.newWindowRequest(launchArguments: ["Libertty", "--open-document", "/tmp/x", "", "0"]) == nil)
    }
}
