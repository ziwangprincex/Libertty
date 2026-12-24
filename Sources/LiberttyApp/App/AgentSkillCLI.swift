import Foundation

/// +skill shows what +agent-setup installs. Only setup and remove write,
/// using the existing confirmation, backups and conflict checks.
enum AgentSkillCLI {
    private struct Status: Encodable {
        let agent: String
        let path: String
        let installed: Bool
        let current: Bool
        let hooks: String

        init(_ agent: String, guide: URL, hooks: String) {
            self.agent = agent
            path = guide.path
            var directory: ObjCBool = false
            installed = FileManager.default.fileExists(atPath: path, isDirectory: &directory) && !directory.boolValue
            current = installed && (try? String(contentsOf: guide, encoding: .utf8)) == AgentCLI.skill()
            self.hooks = hooks
        }
    }

    static func run(_ args: [String]) throws -> Int32 {
        let rest = Array(args.dropFirst())
        switch args.first ?? "status" {
        case "show" where rest.isEmpty:
            print(AgentCLI.skill(), terminator: "")
        case "setup":
            return AgentCLI.setup(rest)
        case "remove":
            return AgentCLI.setup(["--remove"] + rest)
        case "status":
            let rows = try status(rest)
            if rest.contains("--json") { try ResourceCLI.printJSON(rows) }
            else {
                for row in rows {
                    let guide = row.current ? "current" : row.installed ? "changed" : "missing"
                    print("\(row.agent)  skill \(guide)  hooks \(row.hooks)  \(row.path)")
                }
            }
        default:
            throw AutomationAPI.Usage("usage: libertty +skill status|show|setup|remove")
        }
        return CLI.ExitCode.ok
    }

    private static func status(_ args: [String]) throws -> [Status] {
        let usage = AutomationAPI.Usage("usage: libertty +skill status [--json] [--agent claude|codex|pi|omp|opencode|all] [--claude-dir DIR] [--codex-dir DIR]")
        var options: [String: String] = [:]
        var words = args.makeIterator()
        while let key = words.next() {
            if key == "--json" { continue }
            guard ["--agent", "--claude-dir", "--codex-dir"].contains(key),
                  let value = words.next(), !value.isEmpty, !value.hasPrefix("--") else { throw usage }
            options[key] = value
        }
        let env = ProcessInfo.processInfo.environment
        func root(_ option: String, _ variable: String, _ fallback: String) -> URL {
            let path = options[option] ?? env[variable].flatMap { $0.isEmpty ? nil : $0 } ?? fallback
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        }
        let claude = root("--claude-dir", "CLAUDE_CONFIG_DIR", "~/.claude")
        let codex = root("--codex-dir", "CODEX_HOME", "~/.codex")
        let agents: [String]
        // Match +agent-setup, including a folder option selecting just that agent.
        switch options["--agent"] {
        case "all":
            agents = ["claude", "codex"] + AgentExtensions.Agent.allCases.filter { $0.isInstalled(env) }.map(\.rawValue)
        case let name?: agents = [name]
        case nil where !options.isEmpty:
            agents = ["claude", "codex"].filter { options["--\($0)-dir"] != nil }
        case nil:
            agents = ["claude"] + (FileManager.default.fileExists(atPath: codex.path) ? ["codex"] : [])
        }
        return try agents.map { name in
            if let other = AgentExtensions.Agent(rawValue: name) {
                let files = other.files(env)
                let present = files.filter { FileManager.default.fileExists(atPath: $0.url.path) }
                let matches = files.allSatisfy { (try? String(contentsOf: $0.url, encoding: .utf8)) == $0.text }
                return Status(name, guide: AgentExtensions.sharedSkillURL(),
                              hooks: present.isEmpty ? "missing" : matches ? "current" : "changed")
            }
            guard name == "claude" || name == "codex" else { throw usage }
            let root = name == "claude" ? claude : codex
            let guide = root.appendingPathComponent("skills/libertty/SKILL.md").resolvingSymlinksInPath()
            let hooks = name == "claude" ? claudeHooks(claude.appendingPathComponent("settings.json"))
                                         : codexHooks(codex.appendingPathComponent("config.toml"))
            return Status(name, guide: guide, hooks: hooks)
        }
    }

    /// Compare against setup's actual edits. A user's own hook, unrelated
    /// setting or comment mentioning Libertty isn't evidence of installation.
    private static func claudeHooks(_ url: URL) -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "missing" }
        guard let bytes = try? Data(contentsOf: url),
              let settings = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else { return "unreadable" }
        let current = NSDictionary(dictionary: settings)
        if current.isEqual(to: AgentCLI.settings(settings, installing: true)) { return "current" }
        return current.isEqual(to: AgentCLI.settings(settings, installing: false)) ? "missing" : "changed"
    }

    private static func codexHooks(_ url: URL) -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "missing" }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return "unreadable" }
        guard let installed = AgentCLI.codexConfig(text, installing: true) else { return "conflict" }
        if installed == text { return "current" }
        // Removing a notify also normalizes line endings and trailing blanks.
        let removed = AgentCLI.codexConfig(text, installing: false) ?? text
        func lines(_ s: String) -> [Substring] {
            s.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
        }
        return lines(removed) == lines(text) ? "missing" : "changed"
    }
}
