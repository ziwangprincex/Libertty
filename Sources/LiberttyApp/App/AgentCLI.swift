import Foundation
import LiberttyCore

/// Coding agents in Libertty (after Rex). `+status` reports what a program
/// is doing to the terminal it runs in (OSC 7501); `+agent-hook` is what
/// Claude Code's hooks (and Codex's `notify`) run, so its tab says whether
/// it's working, waiting for you or done; `+agent-setup` installs those and
/// a skill that tells it about Libertty's command line.
enum AgentCLI {
    private static func fail(_ message: String) {
        fflush(stdout)  // after what was printed before it
        FileHandle.standardError.write(Data("libertty: \(message)\n".utf8))
    }

    // MARK: +status

    /// `+status STATE [--app NAME] [--title TEXT] [--message TEXT] [--kind KIND]
    /// [--progress N] [--id ID]`, or `+status clear [--id ID]`: an OSC 7501
    /// report, written to this process's terminal.
    static func status(_ args: [String]) -> Int32 {
        let usage = "usage: libertty +status idle|working|blocked|done|error|clear [--app NAME] [--title TEXT] "
            + "[--message TEXT] [--kind permission|question|auth] [--progress 0-100] [--id ID]"
        guard let first = args.first, !first.hasPrefix("-") else { fail(usage); return 2 }
        var report = Report(state: first)
        var i = 1
        while i < args.count {
            guard i + 1 < args.count else { fail(usage); return 2 }
            let value = args[i + 1]
            switch args[i] {
            case "--app": report.app = value
            case "--title": report.title = value
            case "--message": report.message = value
            case "--kind": report.kind = value
            case "--progress": report.progress = value
            case "--id": report.id = value
            default: fail(usage); return 2
            }
            i += 2
        }
        switch report.sequence() {
        case .failure(let why): fail(why.message); return 2
        case .success(let sequence): return write(sequence) ? 0 : 1
        }
    }

    struct Problem: Error { var message: String }

    /// One OSC 7501 report, checked against the specification's rules so the
    /// terminal doesn't throw it away (vendor/ghostty/src/terminal/osc/parsers/program_status.zig).
    struct Report {
        var state: String
        var app = ""
        var title = ""
        var message = ""
        var kind = ""
        var progress = ""
        var id = ""

        private static let nameBytes = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.+-")

        private static func isName(_ s: String, max: Int) -> Bool {
            !s.isEmpty && s.utf8.count <= max && s.allSatisfy(nameBytes.contains)
        }

        /// Text for people: one line without control characters, cut to
        /// `limit` bytes of UTF-8 (on a character boundary).
        private static func text(_ s: String, limit: Int) -> String {
            let visible = String(String.UnicodeScalarView(s.unicodeScalars.map { $0 == "\n" || $0 == "\t" ? " " : $0 }
                .filter { !$0.properties.generalCategory.isControlOrFormat }))
            var line = "", bytes = 0
            for character in visible {
                bytes += character.utf8.count
                if bytes > limit { break }
                line.append(character)
            }
            return line
        }

        func sequence() -> Result<String, Problem> {
            let names = ["idle", "working", "blocked", "done", "error", "clear"]
            let state = ProgramStatusStore.State(name: self.state)?.name ?? self.state.lowercased()
            guard names.contains(state) else { return .failure(Problem(message: "unknown state \(self.state) (\(names.joined(separator: ", ")))")) }
            var pairs = ["state=\(state)"]
            if !id.isEmpty {
                let parts = id.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                guard id.utf8.count <= 128, parts.count <= 8, parts.allSatisfy({ Self.isName($0, max: 32) }) else {
                    return .failure(Problem(message: "an id is up to 8 names joined by /, each of letters, digits and _.+-"))
                }
                pairs.append("id=\(id)")
            }
            guard state != "clear" else { return .success(Self.osc(pairs)) }
            if !app.isEmpty {
                guard Self.isName(app, max: 32) else { return .failure(Problem(message: "--app is up to 32 letters, digits and _.+-")) }
                pairs.append("app=\(app)")
            }
            if !kind.isEmpty {
                guard ["permission", "question", "auth"].contains(kind) else { return .failure(Problem(message: "--kind is permission, question or auth")) }
                pairs.append("kind=\(kind)")
            }
            if !progress.isEmpty {
                guard let n = Int(progress), (0...100).contains(n) else { return .failure(Problem(message: "--progress is 0 to 100")) }
                pairs.append("progress=\(n)")
            }
            let title = Self.text(title, limit: 192), message = Self.text(message, limit: 2048)
            if !title.isEmpty { pairs.append("title=" + Data(title.utf8).base64EncodedString()) }
            if !message.isEmpty { pairs.append("msg=" + Data(message.utf8).base64EncodedString()) }
            return .success(Self.osc(pairs))
        }

        private static func osc(_ pairs: [String]) -> String { "\u{1b}]7501;" + pairs.joined(separator: ":") + "\u{1b}\\" }
    }

    /// To the terminal this runs in: /dev/tty, so a program whose output is
    /// captured (an agent's hook) still reaches it. Claude Code starts its
    /// hooks in a session of their own, with no terminal (measured: 2.1.353,
    /// `TTY ??`): then the terminal of the nearest parent that has one —
    /// the agent's own.
    private static func write(_ sequence: String) -> Bool {
        var fd = open("/dev/tty", O_WRONLY | O_NOCTTY | O_CLOEXEC)
        if fd < 0, let path = ancestorTerminal() {
            fd = open(path, O_WRONLY | O_NOCTTY | O_CLOEXEC)
            if fd >= 0, isatty(fd) == 0 { close(fd); fd = -1 }
        }
        guard fd >= 0 else { fail("no terminal to report to"); return false }
        defer { close(fd) }
        let bytes = Array(sequence.utf8)
        return bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == bytes.count
    }

    /// The terminal device ("/dev/ttys005") of the nearest parent of this
    /// process that has one and is this user's; nil when none has.
    static func ancestorTerminal() -> String? {
        var at = getppid()
        var seen = Set<pid_t>()
        for _ in 0..<32 {
            guard at > 1, seen.insert(at).inserted else { return nil }
            let facts = ProgramResume.facts(of: at)
            guard facts.running, facts.uid == getuid() else { return nil }
            if facts.tty >= 0, let name = devname(dev_t(truncatingIfNeeded: facts.tty), S_IFCHR) {
                let device = String(cString: name)
                if device.hasPrefix("tty") { return "/dev/" + device }
            }
            at = facts.parent
        }
        return nil
    }

    // MARK: +agent-hook

    /// The app name agents' reports carry (OSC 7501 `app`).
    static let claudeApp = "claude-code"

    /// The record of a turn in progress (working, or waiting for you), apart
    /// from the agent's own (idle, done): a turn that ends without Stop — you
    /// pressed Esc, or said no to a tool — is cleared when the agent sits
    /// idle, without taking a `done` you haven't seen.
    private static let turn = "turn"

    /// `+agent-hook claude EVENT`, run by a Claude Code hook (`+agent-setup`)
    /// with the hook's JSON on stdin: what the agent does, as its pane's
    /// program status. Inside Libertty only; elsewhere it does nothing.
    static func hook(_ args: [String]) -> Int32 {
        if args.first == "codex" { return codexHook(Array(args.dropFirst())) }
        if let first = args.first, AgentExtensions.Agent(rawValue: first) != nil { return extensionHook(args) }
        guard args.count == 2, args[0] == "claude" else { fail("usage: libertty +agent-hook claude EVENT | codex notify JSON"); return 2 }
        guard ProcessInfo.processInfo.environment["TERM_PROGRAM"] == "Libertty" else { return 0 }
        func report(_ state: String, id: String = "", kind: String = "", message: String = "") -> String {
            var r = Report(state: state)
            r.app = claudeApp
            r.id = id
            r.kind = kind
            r.message = message
            guard case .success(let sequence) = r.sequence() else { return "" }
            return sequence
        }
        var reports: [String] = []
        // Which conversation it is, so it can be resumed (Conversations).
        let input = ["SessionStart", "UserPromptSubmit", "SessionEnd"].contains(args[1]) ? readInput() : [:]
        if !input.isEmpty { noteConversation(agent: "claude", event: args[1], input: input) }
        // How to start Claude Code again (OSC 7577, Program Resume): the hook
        // reports for it, as Rex's does — Claude Code doesn't report itself.
        if args[1] == "SessionStart" || args[1] == "SessionEnd" {
            reportProgramResume(agent: "claude", event: args[1], input: input)
        }
        // A prompt, before the agent goes to work on it: where its turn begins
        // (Last Turn). Here rather than in the app, which hears of the turn
        // only once this hook has reported it and could find its first edits
        // already made. Claude Code waits for the hook.
        if args[1] == "UserPromptSubmit" { beginTurn(input: input) }
        switch args[1] {
        case "SessionStart":
            // What it hears at its start (a SessionStart hook's output is context).
            print(context())
            reports = [report("clear"), report("idle")]
        case "UserPromptSubmit", "PostToolUse":
            // At work: after your prompt, and again after a tool ran (once you
            // allowed it, when it had to ask).
            reports = [report("working", id: turn)]
        case "Notification":
            // Only this one reads its input: a tool's whole output comes with PostToolUse.
            let input = readInput()
            let message = input["message"] as? String ?? ""
            let type = input["notification_type"] as? String ?? ""
            if type == "permission_prompt" || (type.isEmpty && message.localizedCaseInsensitiveContains("permission")) {
                reports = [report("blocked", id: turn, kind: "permission", message: message)]
            } else if type == "elicitation_dialog" {
                reports = [report("blocked", id: turn, kind: "question", message: message)]
            } else if type == "idle_prompt" || (type.isEmpty && message.localizedCaseInsensitiveContains("waiting for your input")) {
                reports = [report("clear", id: turn)]  // the turn is over, however it ended
            } else if type != "auth_success", !message.isEmpty {
                reports = [report("blocked", id: turn, message: message)]
            }
        case "Stop":
            reports = [report("clear", id: turn), report("done")]
        case "SessionEnd":
            reports = [report("clear")]
        default:
            break
        }
        let sequence = reports.joined()
        if !sequence.isEmpty { _ = write(sequence) }
        return 0
    }

    /// `+agent-hook codex notify JSON`: what Codex's `notify` runs, the
    /// event's JSON as its last argument (Codex sends `agent-turn-complete`
    /// when a turn ends). Codex says nothing as a turn starts, so its tab
    /// shows done and waiting, not working.
    private static func codexHook(_ args: [String]) -> Int32 {
        guard args.count >= 1, args[0] == "notify" else { fail("usage: libertty +agent-hook codex notify JSON"); return 2 }
        guard ProcessInfo.processInfo.environment["TERM_PROGRAM"] == "Libertty" else { return 0 }
        let json = args.count > 1 ? args[args.count - 1] : ""
        let event = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        let type = event["type"] as? String ?? ""
        func report(_ state: String, id: String = "", kind: String = "", message: String = "") -> String {
            var r = Report(state: state)
            r.app = "codex"
            r.id = id
            r.kind = kind
            r.message = message
            guard case .success(let sequence) = r.sequence() else { return "" }
            return sequence
        }
        var reports: [String] = []
        if type == "agent-turn-complete" {
            noteConversation(agent: "codex", event: "turn", input: event)
            // How to start this conversation again, for a pane that comes
            // back without Codex (OSC 7577): `codex resume <thread-id>`.
            reportProgramResume(agent: "codex", event: "turn", input: event)
        }
        if type == "agent-turn-complete" {
            reports = [report("clear", id: turn), report("done", message: event["last-assistant-message"] as? String ?? "")]
        } else if type.contains("approval") {
            let message = event["message"] as? String ?? (event["command"] as? [String])?.joined(separator: " ") ?? ""
            reports = [report("blocked", id: turn, kind: "permission", message: message)]
        }
        let sequence = reports.joined()
        if !sequence.isEmpty { _ = write(sequence) }
        return 0
    }

    /// What a hook says of the agent's conversation, in the data folder's
    /// conversations.json: Claude Code's `session_id` as it starts, its
    /// first prompt, its end; Codex's `thread-id` as a turn ends.
    static func noteConversation(agent: String, event: String, input: [String: Any],
                                 environment: [String: String] = ProcessInfo.processInfo.environment,
                                 at url: URL = Conversations.url) {
        guard let session = environment["LIBERTTY_SESSION"], !session.isEmpty else { return }
        let id = (input["session_id"] ?? input["thread-id"] ?? input["thread_id"] ?? input["session-id"]) as? String ?? ""
        guard Conversations.isValidID(id) else { return }
        let directory = input["cwd"] as? String ?? environment["PWD"] ?? ""
        switch event {
        case "SessionEnd":
            Conversations.end(agent: agent, id: id, at: url)
        default:
            let prompt = input["prompt"] as? String ?? (input["input-messages"] as? [String])?.first ?? ""
            Conversations.record(agent: agent, id: id, session: session, directory: directory, title: prompt, at: url)
        }
    }

    /// Claude Code's turn begins (UserPromptSubmit): the repository its
    /// session works in, as it is now, in turns.json for the Git block's
    /// Last Turn and `+diff --turn`.
    static func beginTurn(input: [String: Any], environment: [String: String] = ProcessInfo.processInfo.environment,
                          at url: URL = Turns.url) {
        let directory = input["cwd"] as? String ?? environment["PWD"] ?? ""
        guard !directory.isEmpty else { return }
        // The pane's own PATH finds git: no login shell started to read it.
        LoginShell.adopt(environment["PATH"])
        Turns.take(directory: directory, agent: "claude", session: environment["LIBERTTY_SESSION"] ?? "", at: url)
    }

    // MARK: Program Resume (OSC 7577)

    /// The agents don't speak OSC 7577 themselves: their hooks do it for
    /// them, as Rex's hook does. At the start (Claude Code's SessionStart,
    /// a turn's end for Codex, Pi's and OMP's and OpenCode's SessionStart)
    /// the hook writes how to start the agent again — `claude --resume <id>`,
    /// `codex resume <id>`, `pi|omp|opencode --session <id>`, with the flags
    /// it was really started with — signed with the token in
    /// `OSC7577_TOKEN`; the terminal keeps the record, and a pane that comes
    /// back without its program (a reboot, liberttyd lost) runs it. At
    /// Claude Code's SessionEnd it clears the record.
    static func reportProgramResume(agent: String, event: String, input: [String: Any],
                                    environment: [String: String] = ProcessInfo.processInfo.environment,
                                    now: Double = Date().timeIntervalSince1970) {
        guard let token = environment[ProgramResume.tokenVariable], ProgramResume.validToken(token) else { return }
        guard let owner = agentAncestor(agent) else { return }
        guard let sequence = programResumeSequence(agent: agent, event: event, input: input, pid: owner.pid,
                                                   realArgv: owner.argv, token: token, now: now, environment: environment) else { return }
        _ = write(sequence)
    }

    /// The OSC 7577 sequence a hook reports for the agent's process `pid`
    /// (started with `realArgv`), or nil when there is nothing it can say:
    /// no session id, a bad id, or an argument a report can't carry.
    static func programResumeSequence(agent: String, event: String, input: [String: Any], pid: pid_t, realArgv: [String],
                                      token: String, now: Double = Date().timeIntervalSince1970,
                                      environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        guard ProgramResume.validToken(token) else { return nil }
        var pairs = ["pid=\(pid)", "time=\(String(Int(now)))"]
        if event == "SessionEnd" {
            pairs.append("clear=1")
        } else {
            let id = (input["session_id"] ?? input["thread-id"] ?? input["thread_id"] ?? input["session-id"]) as? String ?? ""
            guard let prefix = resumePrefix(agent: agent, id: id) else { return nil }
            let argv = prefix + resumeFlags(agent: agent, realArgv)
            guard argv.allSatisfy(ProgramResume.isCleanText) else { return nil }
            pairs.append("argv=" + argv.map { Data($0.utf8).base64EncodedString() }.joined(separator: ","))
            let cwd = input["cwd"] as? String ?? environment["PWD"] ?? ""
            if cwd.hasPrefix("/"), ProgramResume.isCleanText(cwd) {
                pairs.append("cwd=" + Data(cwd.utf8).base64EncodedString())
            }
        }
        let body = pairs.joined(separator: ":")
        let mac = ProgramResume.hexDigest(Array((body + ":" + token).utf8))
        return "\u{1b}]7577;\(body):mac=\(mac)\u{1b}\\"
    }

    /// How an agent picks its conversation up again, as argv: `claude
    /// --resume <id>`, `codex resume <id>`, `pi|omp|opencode --session <id>`.
    /// Nil for an agent that has none, or an id an option could be.
    static func resumePrefix(agent: String, id: String) -> [String]? {
        guard ProgramResume.isResumeID(id) else { return nil }
        switch agent {
        case "claude": return ["claude", "--resume", id]
        case "codex": return ["codex", "resume", id]
        case "pi", "omp", "opencode": return [agent, "--session", id]
        default: return nil
        }
    }

    /// The agent's process this hook runs under: the nearest ancestor that
    /// is the agent (`claude`, `codex`, `omp`, `pi`, `opencode`).
    private static func agentAncestor(_ agent: String) -> (pid: pid_t, argv: [String])? {
        var at = getppid()
        var seen = Set<pid_t>()
        for _ in 0..<32 {
            guard at > 1, seen.insert(at).inserted else { return nil }
            let facts = ProgramResume.facts(of: at)
            guard facts.running else { return nil }
            let byArgv = facts.argv?.first.map { ($0 as NSString).lastPathComponent == agent } ?? false
            let byExe = facts.executable.map { ($0 as NSString).lastPathComponent == agent } ?? false
            if byArgv || byExe { return (at, facts.argv ?? []) }
            at = facts.parent
        }
        return nil
    }

    /// The arguments the agent was started with, less the ones that choose a
    /// conversation: the report puts its own resume prefix in front of what
    /// is left.
    private static func resumeFlags(agent: String, _ real: [String]) -> [String] {
        var flags: [String] = []
        var i = 1
        // Codex resumes with a subcommand: drop the one it may have been
        // started with (`codex resume old …`).
        if agent == "codex", i < real.count, real[i] == "resume" {
            i += 1
            if i < real.count, !real[i].hasPrefix("-") { i += 1 }
        }
        let valued: Set<String>
        switch agent {
        case "claude": valued = ["--resume", "-r"]
        case "pi", "omp": valued = ["--session", "--resume", "-r", "--restore"]
        case "opencode": valued = ["--session"]
        default: valued = []
        }
        // -c is Codex's --config: not one to drop there.
        let bare: Set<String> = agent == "codex" ? ["--last"] : ["--continue", "-c", "--fork-session", "--fork"]
        while i < real.count {
            let arg = real[i]
            let head = arg.split(separator: "=", maxSplits: 1).first.map(String.init) ?? arg
            if valued.contains(head), arg.hasPrefix("-") {
                i += 1
                if !arg.contains("="), i < real.count, !real[i].hasPrefix("-") { i += 1 }  // its value, if one is there
                continue
            }
            if bare.contains(arg) { i += 1; continue }
            flags.append(arg)
            i += 1
        }
        return flags
    }

    /// `+agent-hook pi|omp|opencode SessionStart`, run by Libertty's
    /// extension or plugin with `{session_id, cwd}` on stdin: the
    /// conversation recorded (and its resume reported), and what the agent
    /// hears printed.
    private static func extensionHook(_ args: [String]) -> Int32 {
        guard args.count == 2, args[1] == "SessionStart" else { fail("usage: libertty +agent-hook pi|omp|opencode SessionStart"); return 2 }
        guard ProcessInfo.processInfo.environment["TERM_PROGRAM"] == "Libertty" else { return 0 }
        let input = readInput()
        noteConversation(agent: args[0], event: "SessionStart", input: input)
        reportProgramResume(agent: args[0], event: "SessionStart", input: input)
        print(context())
        return 0
    }

    /// The hook's JSON, at most a megabyte of it.
    private static func readInput() -> [String: Any] {
        guard isatty(STDIN_FILENO) == 0,
              let data = try? FileHandle.standardInput.read(upToCount: 1 << 20) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// What an agent starting in a pane is told.
    static func context() -> String {
        let session = ProcessInfo.processInfo.environment["LIBERTTY_SESSION"].flatMap { $0.isEmpty ? nil : $0 }
        var lines = [
            "You are running in Libertty, a macOS terminal"
                + (session.map { ", in the pane of session \($0) ($LIBERTTY_SESSION)" } ?? "") + ".",
            "The user may be looking at another pane, tab or window, not at this one.",
            "Libertty's command line (`libertty +help`) can list other terminal sessions, read their screens,"
                + " type into them, wait for them and start new ones, and show files, diffs and pages beside the terminal;"
                + " the libertty skill has the details.",
        ]
        if session != nil, ConfigStore.shared.config.agentSessionNames {
            lines.append("Once the task is clear, name this session after it with "
                + "`libertty +rename-session NAME`: two or three lowercase words joined by hyphens, like fix-login-redirect."
                + " Rename it only if the task changes.")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: +agent-setup

    /// The Claude Code events Libertty's hook follows.
    static let hookedEvents = ["SessionStart", "UserPromptSubmit", "PostToolUse", "Notification", "Stop", "SessionEnd"]

    /// What a hook runs: nothing outside Libertty, nothing that can fail the agent.
    static func hookCommand(_ event: String) -> String {
        "[ \"$TERM_PROGRAM\" = Libertty ] && command -v libertty >/dev/null && libertty +agent-hook claude \(event) || true"
    }

    private static func isOurs(_ entry: Any) -> Bool {
        guard let hooks = (entry as? [String: Any])?["hooks"] as? [[String: Any]] else { return false }
        return hooks.contains { ($0["command"] as? String)?.contains("libertty +agent-hook") == true }
    }

    /// `settings` with Libertty's hooks (again, replacing any earlier ones),
    /// or without them; everything else as it was.
    static func settings(_ settings: [String: Any], installing: Bool) -> [String: Any] {
        var result = settings
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        var touched = false
        for (event, value) in hooks {
            guard let entries = value as? [Any], entries.contains(where: isOurs) else { continue }
            let kept = entries.filter { !isOurs($0) }
            hooks[event] = kept.isEmpty ? nil : kept
            touched = true
        }
        if installing {
            for event in hookedEvents {
                let entry: [String: Any] = ["hooks": [["type": "command", "command": hookCommand(event), "timeout": 10]]]
                hooks[event] = (hooks[event] as? [Any] ?? []) + [entry]
            }
        }
        // Left as found when nothing of ours was there (even an empty "hooks").
        if installing || touched { result["hooks"] = hooks.isEmpty ? nil : hooks }
        return result
    }

    /// `+agent-setup [--agent claude|codex|all] [--claude-dir DIR] [--codex-dir DIR]
    /// [--remove] [--dry-run] [--yes]`: Libertty's hooks in Claude Code's
    /// settings.json and Codex's config.toml (`notify`), and the skill for
    /// each, after saying what changes (and asking, unless --yes). Without
    /// --agent: Claude Code, and Codex when it's set up here (~/.codex).
    static func setup(_ args: [String]) -> Int32 {
        let usage = "usage: libertty +agent-setup [--agent claude|codex|pi|omp|opencode|all] [--claude-dir DIR] [--codex-dir DIR] [--remove] [--dry-run] [--yes]"
        var dir: String?, codexDir: String?, agent: String?
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--claude-dir", "--codex-dir", "--agent":
                guard i + 1 < args.count, !args[i + 1].isEmpty else { fail(usage); return 2 }
                if args[i] == "--claude-dir" { dir = args[i + 1] } else if args[i] == "--codex-dir" { codexDir = args[i + 1] } else { agent = args[i + 1] }
                i += 1
            case "--remove", "--dry-run", "--yes": break
            default: fail(usage); return 2
            }
            i += 1
        }
        let env = ProcessInfo.processInfo.environment
        let codexRoot = URL(fileURLWithPath: ((codexDir ?? env["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "~/.codex") as NSString).expandingTildeInPath).standardizedFileURL
        let agents: [String]
        switch agent {
        case "claude": agents = ["claude"]
        case "codex": agents = ["codex"]
        case "pi", "omp", "opencode": agents = [agent!]
        case "all": agents = ["claude", "codex"] + AgentExtensions.Agent.allCases.filter { $0.isInstalled(env) }.map(\.rawValue)
        case nil:
            // A folder given for one of them: that one alone.
            if dir != nil || codexDir != nil { agents = (dir != nil ? ["claude"] : []) + (codexDir != nil ? ["codex"] : []) }
            else { agents = ["claude"] + (FileManager.default.fileExists(atPath: codexRoot.path) ? ["codex"] : []) }
        default: fail(usage); return 2
        }
        var status: Int32 = 0
        if agents.contains("claude") { status = max(status, setupClaude(args, dir: dir)) }
        if agents.contains("codex") {
            if agents.count > 1 { print("") }
            status = max(status, setupCodex(args, root: codexRoot, given: codexDir != nil || env["CODEX_HOME"] != nil))
        }
        for other in AgentExtensions.Agent.allCases where agents.contains(other.rawValue) {
            if agents.count > 1 { print("") }
            status = max(status, AgentExtensions.setup(other, removing: args.contains("--remove"), dryRun: args.contains("--dry-run"),
                                                       yes: args.contains("--yes"), skill: skill(), env: env))
        }
        return status
    }

    private static func setupClaude(_ args: [String], dir: String?) -> Int32 {
        let removing = args.contains("--remove"), dryRun = args.contains("--dry-run")
        let env = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: ((dir ?? env["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "~/.claude") as NSString).expandingTildeInPath).standardizedFileURL
        // Through symbolic links (dotfiles managers keep the files elsewhere):
        // what's written replaces the file, never the link.
        let settingsURL = root.appendingPathComponent("settings.json").resolvingSymlinksInPath()
        let skillURL = root.appendingPathComponent("skills/libertty/SKILL.md").resolvingSymlinksInPath()
        let skillDir = skillURL.deletingLastPathComponent()
        let fm = FileManager.default

        // What's there now; a file Libertty can't read as JSON stays untouched.
        var current: [String: Any] = [:]
        let exists = fm.fileExists(atPath: settingsURL.path)
        if exists {
            guard let data = fm.contents(atPath: settingsURL.path),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                fail("\(settingsURL.path) isn't a JSON object; fix it (or move it away) and try again")
                return 1
            }
            current = json
        }
        let updated = settings(current, installing: !removing)
        let settingsChange = !NSDictionary(dictionary: updated).isEqual(to: current)
        let skillText = skill()
        let installedSkill = try? String(contentsOf: skillURL, encoding: .utf8)
        let skillChange = removing ? installedSkill != nil : installedSkill != skillText
        // A skill someone changed is kept aside, not lost.
        let skillEdited = installedSkill != nil && installedSkill != skillText

        let shown = { (url: URL) in (url.path as NSString).abbreviatingWithTildeInPath }
        print("Claude Code's settings: \(shown(root))" + (dir == nil && env["CLAUDE_CONFIG_DIR"] == nil
            ? " (another with --claude-dir, or CLAUDE_CONFIG_DIR)" : ""))
        guard settingsChange || skillChange else {
            print(removing ? "Libertty's hooks and skill aren't there; nothing to do." : "Already set up; nothing to do.")
            return 0
        }
        // Names no earlier backup has (two runs in one second get two).
        let stamp = Int(Date().timeIntervalSince1970)
        func backupName(_ url: URL) -> URL {
            (0...).lazy.map { n in
                url.deletingLastPathComponent()
                    .appendingPathComponent("\(url.lastPathComponent).libertty-backup-\(stamp)" + (n == 0 ? "" : "-\(n)"))
            }.first { !fm.fileExists(atPath: $0.path) }!
        }
        let backup = backupName(settingsURL), skillBackup = backupName(skillURL)
        if settingsChange {
            if removing {
                print("  \(shown(settingsURL)): remove Libertty's hooks")
            } else {
                print("  \(shown(settingsURL)): \(exists ? "add" : "create it with") hooks for \(hookedEvents.joined(separator: ", "))")
                print("      each runs: \(hookCommand("EVENT"))")
                print("      (in Libertty: the tab says when Claude works, waits for you, or is done; it hears where it runs)")
            }
            if exists { print("      the file as it was goes to \(backup.lastPathComponent) (it's rewritten with its keys sorted)") }
        }
        if skillChange {
            print(removing ? "  \(shown(skillURL)): remove the skill"
                  : "  \(shown(skillURL)): the libertty skill (how to use Libertty's command line)")
            if skillEdited { print("      it was changed: it goes to \(skillBackup.lastPathComponent)") }
        }
        if dryRun { print("(--dry-run: nothing written)"); return 0 }
        if !args.contains("--yes") {
            guard isatty(STDIN_FILENO) != 0 else { fail("not asked on a terminal: run again with --yes to go ahead"); return 1 }
            print("Go ahead? [y/N] ", terminator: "")
            fflush(stdout)
            guard let answer = readLine(), ["y", "yes"].contains(answer.lowercased()) else { print("Nothing changed."); return 1 }
        }
        do {
            if settingsChange {
                try fm.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                // It may hold secrets: the new file keeps the old one's permissions.
                let mode = (try? fm.attributesOfItem(atPath: settingsURL.path))?[.posixPermissions] as? NSNumber
                if exists { try fm.copyItem(at: settingsURL, to: backup) }
                try Data((JSON.text(updated) + "\n").utf8).write(to: settingsURL, options: .atomic)
                if let mode { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: settingsURL.path) }
            }
            if skillChange {
                if skillEdited {
                    try fm.moveItem(at: skillURL, to: skillBackup)
                } else if removing {
                    try fm.removeItem(at: skillURL)
                }
                if removing {
                    // Its folder too, if nothing else is in it.
                    if (try? fm.contentsOfDirectory(atPath: skillDir.path))?.isEmpty == true { try? fm.removeItem(at: skillDir) }
                } else {
                    try fm.createDirectory(at: skillDir, withIntermediateDirectories: true)
                    try skillText.write(to: skillURL, atomically: true, encoding: .utf8)
                }
            }
        } catch {
            fail(error.localizedDescription)
            return 1
        }
        print(removing ? "Removed." : "Done. Claude Code sessions started in Libertty from now on use it.")
        return 0
    }

    // MARK: Codex

    /// What Codex's `notify` runs (it adds the event's JSON as the last
    /// argument): nothing outside Libertty, nothing that can fail Codex.
    static let codexNotify = "notify = [\"sh\", \"-c\", '[ \"$TERM_PROGRAM\" = Libertty ] && command -v libertty >/dev/null && "
        + "libertty +agent-hook codex notify \"$1\" || true', \"libertty-hook\"]"

    /// `config.toml`'s text with Libertty's `notify` (replacing an earlier
    /// one of Libertty's), or without it. Nil when Codex runs a `notify` of
    /// someone else's: there's one, and Libertty's would replace it.
    static func codexConfig(_ text: String, installing: Bool) -> String? {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        if lines.last == "" { lines.removeLast() }
        // Top-level keys come before the first table: `notify` is one.
        let tables = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") } ?? lines.count
        var found: Range<Int>?
        var i = 0
        while i < tables {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("notify") && t.dropFirst("notify".count).trimmingCharacters(in: .whitespaces).hasPrefix("=") {
                // An array over several lines: to its closing bracket.
                var end = i
                while end < tables - 1, !lines[end].contains("]") { end += 1 }
                found = i..<(end + 1)
                break
            }
            i += 1
        }
        if let found {
            guard lines[found].joined().contains("libertty +agent-hook") else { return installing ? nil : text }
            // This very line already: as it is.
            if installing, found.count == 1, lines[found.lowerBound] == codexNotify { return text }
            lines.removeSubrange(found)
            var at = found.lowerBound
            // Its comment too, and the blank line set before them.
            if at > 0, lines[at - 1].hasPrefix("# Libertty") { lines.remove(at: at - 1); at -= 1 }
            if at > 0, at < lines.count, lines[at - 1].trimmingCharacters(in: .whitespaces).isEmpty,
               lines[at].trimmingCharacters(in: .whitespaces).isEmpty { lines.remove(at: at) }
            if at > 0, at == lines.count, lines[at - 1].trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        }
        if installing {
            let at = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") } ?? lines.count
            var block = ["# Libertty: the tab says when Codex is done or waits for you (libertty +agent-setup).", codexNotify]
            if at < lines.count { block.append("") }
            if at > 0, !lines[at - 1].trimmingCharacters(in: .whitespaces).isEmpty { block.insert("", at: 0) }
            lines.insert(contentsOf: block, at: at)
        }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    private static func setupCodex(_ args: [String], root: URL, given: Bool) -> Int32 {
        let removing = args.contains("--remove"), dryRun = args.contains("--dry-run")
        let fm = FileManager.default
        let configURL = root.appendingPathComponent("config.toml").resolvingSymlinksInPath()
        let skillURL = root.appendingPathComponent("skills/libertty/SKILL.md").resolvingSymlinksInPath()
        let skillDir = skillURL.deletingLastPathComponent()
        let shown = { (url: URL) in (url.path as NSString).abbreviatingWithTildeInPath }
        print("Codex's settings: \(shown(root))" + (given ? "" : " (another with --codex-dir, or CODEX_HOME)"))
        let exists = fm.fileExists(atPath: configURL.path)
        let current: String
        if exists {
            guard let text = try? String(contentsOf: configURL, encoding: .utf8) else {
                fail("\(configURL.path) isn't text Libertty can read; nothing changed")
                return 1
            }
            current = text
        } else {
            current = ""
        }
        guard let updated = codexConfig(current, installing: !removing) else {
            print("  \(shown(configURL)) already runs a notify program of its own, and Codex runs only one:")
            print("  have it also run `libertty +agent-hook codex notify \"$JSON\"` with the same argument for Libertty's tab states.")
            return 1
        }
        let configChange = updated != current && !(removing && !exists)
        let skillText = skill()
        let installedSkill = try? String(contentsOf: skillURL, encoding: .utf8)
        let skillChange = removing ? installedSkill != nil : installedSkill != skillText
        let skillEdited = installedSkill != nil && installedSkill != skillText
        guard configChange || skillChange else {
            print(removing ? "Libertty's notify and skill aren't there; nothing to do." : "Already set up; nothing to do.")
            return 0
        }
        let stamp = Int(Date().timeIntervalSince1970)
        func backupName(_ url: URL) -> URL {
            (0...).lazy.map { n in
                url.deletingLastPathComponent()
                    .appendingPathComponent("\(url.lastPathComponent).libertty-backup-\(stamp)" + (n == 0 ? "" : "-\(n)"))
            }.first { !fm.fileExists(atPath: $0.path) }!
        }
        let backup = backupName(configURL), skillBackup = backupName(skillURL)
        if configChange {
            print(removing ? "  \(shown(configURL)): remove Libertty's notify"
                  : "  \(shown(configURL)): \(exists ? "add" : "create it with") notify, which runs: libertty +agent-hook codex notify JSON")
            if !removing { print("      (in Libertty: the tab says when Codex is done or waits for your approval)") }
            if exists { print("      the file as it was goes to \(backup.lastPathComponent)") }
        }
        if skillChange {
            print(removing ? "  \(shown(skillURL)): remove the skill" : "  \(shown(skillURL)): the libertty skill (how to use Libertty's command line)")
            if skillEdited { print("      it was changed: it goes to \(skillBackup.lastPathComponent)") }
        }
        if dryRun { print("(--dry-run: nothing written)"); return 0 }
        if !args.contains("--yes") {
            guard isatty(STDIN_FILENO) != 0 else { fail("not asked on a terminal: run again with --yes to go ahead"); return 1 }
            print("Go ahead? [y/N] ", terminator: "")
            fflush(stdout)
            guard let answer = readLine(), ["y", "yes"].contains(answer.lowercased()) else { print("Nothing changed."); return 1 }
        }
        do {
            if configChange {
                try fm.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let mode = (try? fm.attributesOfItem(atPath: configURL.path))?[.posixPermissions] as? NSNumber
                if exists { try fm.copyItem(at: configURL, to: backup) }
                try Data(updated.utf8).write(to: configURL, options: .atomic)
                if let mode { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: configURL.path) }
            }
            if skillChange {
                if skillEdited { try fm.moveItem(at: skillURL, to: skillBackup) } else if removing { try fm.removeItem(at: skillURL) }
                if removing {
                    if (try? fm.contentsOfDirectory(atPath: skillDir.path))?.isEmpty == true { try? fm.removeItem(at: skillDir) }
                } else {
                    try fm.createDirectory(at: skillDir, withIntermediateDirectories: true)
                    try skillText.write(to: skillURL, atomically: true, encoding: .utf8)
                }
            }
        } catch {
            fail(error.localizedDescription)
            return 1
        }
        print(removing ? "Removed." : "Done. Codex sessions started in Libertty from now on use it.")
        return 0
    }

    /// The skill: what Libertty's command line does for an agent.
    /// Where Claude Code's and Codex's skills go (`+agent-setup`).
    static func installedSkillURLs(_ env: [String: String] = ProcessInfo.processInfo.environment) -> (claude: URL, codex: URL) {
        func given(_ key: String) -> String? { env[key].flatMap { $0.isEmpty ? nil : $0 } }
        let claude = URL(fileURLWithPath: ((given("CLAUDE_CONFIG_DIR") ?? "~/.claude") as NSString).expandingTildeInPath)
        let codex = URL(fileURLWithPath: ((given("CODEX_HOME") ?? "~/.codex") as NSString).expandingTildeInPath)
        return (claude.appendingPathComponent("skills/libertty/SKILL.md").resolvingSymlinksInPath(),
                codex.appendingPathComponent("skills/libertty/SKILL.md").resolvingSymlinksInPath())
    }

    /// At launch (Kero keeps its skill current as it starts): what
    /// `+agent-setup` installed brought up to this version, off the main thread.
    static func refreshInstalled() {
        DispatchQueue.global(qos: .utility).async {
            let urls = installedSkillURLs()
            AgentExtensions.refresh(skill: skill(), claudeSkill: urls.claude, codexSkill: urls.codex)
        }
    }

    static func skill() -> String {
        """
        ---
        name: libertty
        description: Use Libertty, the macOS terminal this session runs in ($TERM_PROGRAM is Libertty) — other terminal sessions (list them, read their screens, type into them, wait for a command or a prompt, start new ones), files, diffs and web pages shown to the user beside the terminal, and this session's name. Use when a task involves another terminal, a long-running command, a server or watcher in its own session, or showing the user something.
        ---
        <!-- \(AgentExtensions.marker), which keeps it current as Libertty updates. Edit a copy, not this file. -->

        # Libertty

        You're in a pane of Libertty. `$LIBERTTY_SESSION` is this pane's session ID; sessions live in
        `liberttyd` and keep running when windows close. The user may be looking at another pane.

        ## Projects and agent teams

        - `libertty +block types` lists installed blocks. `+block open inbox [--split]` opens live requests.
          A custom block folder needs index.html and manifest.json with id, title and permissions
          (specific +api method names). Use block.call(method, args) in JS, state.save and state.load
          for JSON. Install with `+block install DIRECTORY`.
        - `libertty +workspace save FILE.json` exports the active local layout. Check or open it with
          `+workspace check|open FILE.json`. Paths are relative to the file. Opening runs declared commands.
        - `libertty +team check|run PLAN.json` validates or executes a trusted plan in its folder. Example:
          {"tasks":[{"id":"fix","command":["codex","exec","Fix the test"],"worktree":true},
          {"id":"audit","reviewOf":"fix","command":["codex","review","--uncommitted"]}]}
          Commands must exit. Use needs (an array of IDs) for dependencies. A review uses the worker's
          folder. Read JSON results on stdout, including exitCode, directory, session and report.

        ## Other sessions

        - `libertty +list-sessions [--json]` — every session: ID, program, size, folder, name.
        - `libertty +target resolve TARGET` prints one full ID. Use `@label`, `'#N'` in creation order, or
          4 to 7 hex digits from either end. Confirm the ID before changing a session. Ambiguity exits 3.
        - `libertty +run --no-focus --wait -- PROGRAM ARG...` runs literal arguments in a session and exits
          with the program's status. Add `--split ID` before `--` to run in a new pane alongside ID.
        - `libertty +tabs [--json]`, `libertty +layout [--json]` — the windows' tabs, and (+layout) how each
          tab's panes are split, with each pane's session: which tab a session is in, what's beside it.
        - `libertty +tab new [ID] [--title NAME] [--no-focus]` opens a shell in the next tab and prints its
          session ID. `+tab rename [ID] NAME` and `+tab select [ID]` act on the tab containing the session.
          `+window` is an alias. Inspect with `+tab inspect ID --json` and reorder with `+tab move ID --to N`
          inside its workspace (first position 1). `+tab close ID` can require confirmation in Libertty.
        - `libertty +zoom [ID] --on` zooms one pane of a split. Use `--off` to restore the split.
          Both +tab and +zoom need the running app. Without ID they target this session.
        - `libertty +split [--down] [--ratio PERCENT] [--no-focus] [--label NAME] [--env NAME=VALUE]... -e COMMAND`
          — a pane beside this one running COMMAND (a dev server, a watcher, tests), with PERCENT of the
          space; prints its session ID. `--no-focus` leaves the keyboard here. `--env` sets a variable for
          it (a bare NAME copies this shell's). Without -e it's a shell.
        - `libertty +new-session [--cwd DIR] [--worktree BRANCH [--base REF]] [--label NAME] [--env NAME=VALUE]... -e COMMAND`
          — start COMMAND in a session of its own, in no window; prints its ID. It shows as a tab the next
          time Libertty opens windows. `--worktree`: in a git worktree of its own on a new branch, so two
          agents don't trip over each other's changes; `+kill-session ID --remove-worktree` ends it and
          removes the worktree.
        - `libertty +move-pane ID --new-tab | --tab N | --new-window` — move a pane elsewhere.
        - `libertty +capture ID [--scrollback]` — print its screen (with --scrollback, its history too).
          `--no-unwrap` keeps a wrapped row as its own line, `--no-trim` its trailing spaces.
        - `libertty +send ID TEXT` — type TEXT into it; `\\n` is Return.
        - `libertty +send-key ID KEY...` — press keys in it: `ctrl+c` (stop a server you started), `enter`,
          `escape`, `up`, `shift+tab`… encoded as its program wants them.
        - `libertty +wait ID --until prompt|exit|idle=MS [--timeout S]` — block until its shell shows a prompt
          again, its program ends (the exit status is returned), or its output has been quiet for MS ms;
          exit status 124 when the time runs out.
        - `libertty +prompt ID TEXT` — ask another agent something: types TEXT, presses Return, waits until
          its screen has been quiet a while, and prints its last lines.
        - `libertty +events [ID] [--filter KIND,...] [--for STATE,...] [--once]` — what happens in sessions,
          one JSON object a line, until interrupted: session-started, session-ended, command-started,
          command-finished, prompt, title, directory, label, input-mode (echo, canonical), bell, and status
          (what programs report: `--for waiting,error` only those). `--once`: the first, then exit.
        - `libertty +kill-session ID` — end its program. Only end sessions you started.
        - `libertty +api list` lists Lua's methods and which can write. Use `+api describe METHOD` for
          input and output schemas, then `+api call METHOD [JSON|@FILE|-]` for one call with a JSON result.
        - `libertty +do SCRIPT.lua [KEY=VALUE...] [--json] [--for 10m]` — run a Lua 5.4 script for several
          steps at once (`-e CODE` or `-` for stdin instead of a file). `KEY=VALUE` are `libertty.args`; in the
          script `libertty.call("list"|"capture"|"send"|"sendKey"|"kill"|"wait"…, {…})`, `libertty.on(event, fn)`,
          `libertty.wait(event, filter, timeout)`, `libertty.exec{argv}` and `libertty.after`/`every` drive the
          sessions. What it returns prints as JSON; an error exits 1, `--for` running out exits 124.

        ## Showing the user something

        - `libertty +open [--split] FILE[:LINE]` — a file in a tab, or with --split beside this terminal.
        - `libertty +diff [--turn | --branch] [GIT DIFF ARGS]` — this repository's changes, rendered beside the
          terminal; `--turn`: only what changed since your turn began; `--branch`: since the default branch.
        - `libertty +browser open --split --no-focus URL` — a page beside this terminal (e.g. the dev server);
          prints its ID. `--no-focus` leaves the user where they are.
        - `libertty +focus ID` — bring the pane showing a session to the front. Don't move the user around
          unless they asked.
        - `libertty +pick [--title T] [--multiple] ITEM...` (items on stdin too) or `libertty +input [--title T]`
          — ask the user to choose or type something, in a prompt over this window; prints the answer. Exit
          status 1: they cancelled; 124: `--timeout S` ran out. Ask in your own conversation when you can.

        ## Trying a web page (needs `browser-automation = true` in the user's config)

        `+browser` commands act on the page beside this terminal (or `--pane ID`: a browser's ID from
        `+browser list`, or a session's for the page beside it), even when it isn't in front.
        - `libertty +browser snapshot [--interactive]` — the page as roles and names; what can be acted on
          has a ref (`[ref=e12]`). Refs last until the page navigates: take a new snapshot after.
        - `libertty +browser click --ref e12`, `type --ref e5 TEXT [--enter]`, `select --ref e7 VALUE`,
          `check`/`uncheck --ref e3`, `press KEY` (Enter, Tab, Escape…), `hover`, `scroll down` — a CSS
          selector works in place of `--ref REF`. What a dialog covers says so instead of being clicked.
        - `libertty +browser wait SELECTOR | --text TEXT | --url PATTERN | --load [--gone] [--timeout S]` —
          until it holds (exit status 124 when the time runs out); `text [SELECTOR]`, `url`, `title`,
          `eval JS` (in the page), `screenshot FILE.png` (look at it), `reload`, `back`.
        - `libertty +browser cookies save FILE` / `load FILE` — keep a signed-in session for the next run.
        If it says browser-automation is off, ask the user; don't change their config yourself.

        ## This session

        - `libertty +rename-session NAME` — name this session (its tab shows the name); two or three
          lowercase words joined by hyphens. `libertty +rename-session ""` takes the name away.
        - `libertty +status working|blocked|done|error|clear [--message TEXT]` — say what you're doing on
          this pane's tab. Libertty's hooks already report Claude Code's states (Codex's when a turn ends or
          waits for approval); use it for a long piece of work of your own, e.g. a script that runs a while.

        `libertty +history` lists agents' past conversations in Libertty's panes; `libertty +resume ID` picks one
        up again. `libertty +help` lists every command.
        """
    }
}

/// JSON text for what JSONSerialization read, pretty and with sorted keys,
/// numbers as short as they round-trip (JSONSerialization writes 0.1 as
/// 0.10000000000000001) and slashes left alone.
enum JSON {
    static func text(_ value: Any, indent: String = "") -> String {
        let inner = indent + "  "
        switch value {
        case let dictionary as [String: Any]:
            if dictionary.isEmpty { return "{}" }
            let members = dictionary.keys.sorted().map { key in
                inner + string(key) + ": " + text(dictionary[key]!, indent: inner)
            }
            return "{\n" + members.joined(separator: ",\n") + "\n" + indent + "}"
        case let array as [Any]:
            if array.isEmpty { return "[]" }
            return "[\n" + array.map { inner + text($0, indent: inner) }.joined(separator: ",\n") + "\n" + indent + "]"
        case let string as String:
            return Self.string(string)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            switch String(cString: number.objCType) {
            case "f", "d":
                let d = number.doubleValue
                return d.isFinite ? "\(d)" : "null"
            case "Q": return "\(number.uint64Value)"
            default: return "\(number.int64Value)"
            }
        default:
            return "null"
        }
    }

    static func string(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20 || scalar.value == 0x7F:
                out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}

private extension Unicode.GeneralCategory {
    var isControlOrFormat: Bool {
        switch self {
        case .control, .format, .lineSeparator, .paragraphSeparator: true
        default: false
        }
    }
}
