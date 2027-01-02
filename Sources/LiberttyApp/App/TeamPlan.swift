import Foundation
import LiberttyCore

/// A worker's success is its process exit, never a quiet terminal. A review
/// runs in the worker's actual checkout after it exits, including uncommitted edits.
struct TeamPlan: Decodable {
    struct Job: Decodable {
        let id: String
        let command: [String]
        var needs: [String]?
        var reviewOf: String?
        var worktree: Bool?
        var dependencies: Set<String> { Set((needs ?? []) + [reviewOf].compactMap { $0 }) }
    }
    let tasks: [Job]
    var parallelism: Int?

    func validate() throws {
        guard (1...64).contains(tasks.count), (1...16).contains(parallelism ?? 4) else {
            throw AutomationAPI.Usage("expected 1–64 tasks and parallelism between 1 and 16")
        }
        var ids = Set<String>()
        for job in tasks {
            guard job.id.range(of: #"^[a-z][a-z0-9_-]{0,47}$"#, options: .regularExpression) != nil,
                  ids.insert(job.id).inserted, let program = job.command.first, !program.isEmpty, !program.hasPrefix("-"),
                  !job.command.contains(where: { $0.utf8.contains(0) }), job.reviewOf == nil || job.worktree != true else {
                throw AutomationAPI.Usage("expected distinct lowercase task IDs, argv commands and no new worktree on reviews: \(job.id)")
            }
        }
        var completed = Set<String>()
        while completed != ids {
            let ready = tasks.filter { !completed.contains($0.id) && $0.dependencies.isSubset(of: completed) }
            guard !ready.isEmpty else {
                throw AutomationAPI.Usage("unknown dependency or cycle in \(ids.subtracting(completed).sorted().joined(separator: ", "))")
            }
            completed.formUnion(ready.map(\.id))
        }
    }

    static func load(_ url: URL) throws -> Self {
        let data = try Data(contentsOf: url)
        guard data.count <= 1_048_576 else { throw AutomationAPI.Usage("team plan exceeds 1 MB") }
        let plan = try JSONDecoder().decode(Self.self, from: data)
        try plan.validate()
        return plan
    }

    static var reports: URL { Blocks.dataDirectory.appendingPathComponent("teams") }

    static func run(_ args: [String]) throws -> Int32 {
        guard args.count == 2, ["check", "run"].contains(args[0]) else {
            throw AutomationAPI.Usage("usage: libertty +team run|check PLAN.json")
        }
        let url = URL(fileURLWithPath: args[1]).standardizedFileURL
        let plan = try load(url)
        if args[0] == "check" {
            print("Valid team · \(plan.tasks.count) tasks")
            return 0
        }
        guard let exe = Persistence.daemonExecutable,
              DaemonClient.ensureRunning(executable: exe, logPath: Persistence.logPath) else {
            throw AutomationAPI.Failure("can't start liberttyd", CLI.ExitCode.unreachable)
        }
        return try TeamRun(plan: plan, root: url.deletingLastPathComponent().path).run()
    }
}

private final class TeamRun {
    struct Result: Codable {
        let id: String
        var state: String
        var reviewOf: String?
        var parent: String?
        var needs: [String]?
        var session: String?
        var directory: String?
        var exitCode: Int32?
        var report: String?
    }

    private let plan: TeamPlan
    private let root: String
    private let folder: URL
    private let parent = ResourceCLI.currentSession
    private let callbacks = DispatchQueue(label: "libertty.team.workers")
    private let wake = DispatchSemaphore(value: 0)
    // Only the callbacks queue touches completions. All other scheduling and
    // report writes stay on the CLI thread, including instant process exits.
    private var completed: [(String, Int32, String)] = []
    private var running: [String: RemotePTY] = [:]
    private var results: [String: Result] = [:]
    private var cancelled = false

    init(plan: TeamPlan, root: String) {
        self.plan = plan
        self.root = root
        folder = TeamPlan.reports.appendingPathComponent(UUID().uuidString)
        for job in plan.tasks {
            results[job.id] = Result(id: job.id, state: "pending", reviewOf: job.reviewOf,
                                     parent: parent, needs: job.dependencies.sorted())
        }
    }

    private func save() throws {
        let data = try JSONEncoder().encode(plan.tasks.compactMap { results[$0.id] })
        try data.write(to: folder.appendingPathComponent("results.json"), options: .atomic)
    }

    func run() throws -> Int32 {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try save()
        fputs("Team reports: \(folder.path)\n", stderr)
        let signals = [SIGINT, SIGTERM, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: callbacks)
            source.setEventHandler { [weak self] in
                self?.cancelled = true
                self?.wake.signal()
            }
            source.resume()
            return source
        }
        defer {
            signals.forEach { $0.cancel() }
            for worker in running.values { worker.terminate() }
        }
        while true {
            if callbacks.sync(execute: { cancelled }) {
                for (id, item) in results where ["running", "pending"].contains(item.state) { results[id]?.state = "cancelled" }
                try save()
                return 130
            }
            let pending = plan.tasks.filter { results[$0.id]?.state == "pending" }
            if pending.isEmpty && running.isEmpty { break }
            for job in pending where running.count < (plan.parallelism ?? 4) {
                let states = job.dependencies.compactMap { results[$0]?.state }
                if states.contains("failed") || states.contains("skipped") {
                    results[job.id]?.state = "skipped"
                } else if states.allSatisfy({ $0 == "done" }) {
                    do { try launch(job) }
                    catch {
                        results[job.id]?.state = "failed"
                        results[job.id]?.report = error.localizedDescription
                    }
                }
            }
            try save()
            if running.isEmpty { continue }
            wake.wait()
            let next = callbacks.sync { completed.isEmpty ? nil : completed.removeFirst() }
            guard let (id, status, text) = next else { continue }
            running[id] = nil
            results[id]?.state = status == 0 ? "done" : "failed"
            results[id]?.exitCode = status
            results[id]?.report = text
            try Data(text.utf8).write(to: folder.appendingPathComponent(id + ".txt"), options: .atomic)
            try save()
            fputs("\(id) exited \(status)\n", stderr)
        }
        try ResourceCLI.printJSON(plan.tasks.compactMap { results[$0.id] })
        return results.values.allSatisfy { $0.state == "done" } ? 0 : 1
    }

    private func launch(_ job: TeamPlan.Job) throws {
        var cwd = root
        if let review = job.reviewOf, let directory = results[review]?.directory { cwd = directory }
        let config = CLI.store.config
        if job.worktree == true {
            guard let repo = GitCLI.root(of: root) else { throw Worktrees.Failure(message: "worktree requires a Git repository") }
            let branch = "team/\(folder.lastPathComponent.prefix(12))/\(job.id)"
            cwd = try Worktrees.create(root: repo, branch: branch, base: "HEAD", setting: config.worktreeDir).get()
        }
        let id = Persistence.newSessionID()
        let spec = TerminalSession.launchSpec(command: "exec " + job.command.map(RemoteHost.quote).joined(separator: " "))
        var env = spec.environment
        env[ProgramResume.tokenVariable] = nil
        env["LIBERTTY_SESSION"] = id
        env["LIBERTTY_TEAM_DIR"] = folder.path
        env["LIBERTTY_TEAM_TASK"] = job.id
        env["LIBERTTY_TEAM_PARENT"] = parent
        env["LIBERTTY_TEAM_REVIEW"] = job.reviewOf
        env["LIBERTTY_TEAM_NEEDS"] = job.dependencies.sorted().joined(separator: " ")
        let size = GridSize(cols: UInt16(config.windowColumns), rows: UInt16(config.windowRows), widthPx: 0, heightPx: 0)
        results[job.id]?.directory = cwd
        let request = CreateRequest(id: id, executable: spec.executable, arguments: spec.arguments, environment: env,
                                    workingDirectory: cwd, size: size, scrollback: config.scrollbackLimit)
        let worker = try RemotePTY.create(request, queue: callbacks)
        running[job.id] = worker
        results[job.id]?.session = id
        results[job.id]?.state = "running"
        var output = Data()
        worker.onOutput = { bytes in
            output.append(contentsOf: bytes)
            if output.count > 65536 { output = Data(output.suffix(65536)) }
        }
        worker.onExit = { [weak self] status in
            let report = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            self?.completed.append((job.id, PTY.exitCode(fromWaitStatus: status), report))
            self?.wake.signal()
        }
        worker.startReading()
        _ = DaemonClient.request(.rename, json: ["id": id, "label": job.id], needing: "label", address: .local)
        fputs("\(job.id) · \(id) · \(cwd)\n", stderr)
    }
}
