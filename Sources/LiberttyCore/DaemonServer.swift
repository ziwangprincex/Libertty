import CGhosttyVt
import CPty
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#elseif canImport(Glibc)
import Glibc
#endif
#if os(Linux)
import Dispatch
import FoundationEssentials  // not Foundation: on Linux that brings 45 MB of ICU
#else
import Foundation
#endif

/// liberttyd: holds every session's pty and a headless libghostty-vt terminal
/// fed with the same output, so windows can close and come back (the app
/// quits, crashes, or updates) while programs keep running.
///
/// Attaching sends a snapshot of the terminal (screen, scrollback, modes,
/// even an unfinished escape sequence), then the live output. The window
/// keeps its own replica for rendering and answers the program's queries;
/// liberttyd answers them itself only while no window is attached.
///
/// A newer liberttyd takes over from an older one without ending anything: the
/// old one hands each pty master (SCM_RIGHTS) and snapshot over and exits.
public final class DaemonServer {
    public static func main(_ arguments: [String]) -> Never {
        signal(SIGPIPE, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        // A few descriptors for each session and one for each window (its
        // guardian holds one per session): macOS starts a process with 256,
        // which some 60 sessions use up, and a liberttyd that can't take
        // one more connection can't serve.
        libertty_raise_fd_limit()
        let executable = currentExecutablePath() ?? arguments[0]
        if arguments.contains("--version") {
            print("liberttyd protocol \(Wire.version) build \(buildID(ofExecutable: executable))")
            exit(0)
        }
        // Run by Libertty through ssh on another machine: make sure a liberttyd
        // serves this user (`--ensure`), or carry one connection to it over
        // stdin and stdout (`--bridge`).
        if arguments.contains("--ensure") || arguments.contains("--bridge") {
            let env = ProcessInfo.processInfo.environment
            let home = env["LIBERTTY_HOME"] ?? userHomeDirectory().appendingPath(".libertty")
            let log = env["LIBERTTY_DAEMON_LOG"] ?? home.appendingPath("liberttyd.log")
            // (Said here, where Libertty shows what ssh said, as well as in the log.)
            if let problem = Wire.prepareDirectory(for: Wire.socketPath) {
                writeError("liberttyd: \(problem)\n")
                exit(1)
            }
            guard DaemonClient.ensureRunning(executable: executable, logPath: log, responsible: false) else {
                writeError("liberttyd: couldn't start (see \(log))\n")
                exit(1)
            }
            if arguments.contains("--ensure") {
                print("socket=\(Wire.socketPath)")
                exit(0)
            }
            let fd = libertty_sock_connect(Wire.socketPath)
            guard fd >= 0 else { exit(1) }
            exit(libertty_bridge(STDIN_FILENO, STDOUT_FILENO, fd) == 0 ? 0 : 1)
        }
        // Started by liberttyd to keep its sessions' ptys open should it go (DaemonGuardian).
        if arguments.contains("--guardian") { DaemonGuardian.main(locked: arguments.contains("--locked")) }
        let path = Wire.socketPath
        if let problem = Wire.prepareDirectory(for: path) {
            log(problem)
            exit(1)
        }
        let server = DaemonServer(path: path)
        // One liberttyd per socket: whoever holds the lock owns the path. It's
        // never free while there are sessions: a newer liberttyd taking them
        // over gets it with them, and a guardian holds it with liberttyd.
        let lockFD = open(path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if arguments.contains("--takeover") {
            // The old liberttyd hands its lock over before its sessions; one
            // from before it did lets go of it as it exits.
            server.takeOver()
            var tries = 0
            while server.lockDescriptor < 0 {
                if flock(lockFD, LOCK_EX | LOCK_NB) == 0 {
                    server.holdLock(lockFD)
                    break
                }
                tries += 1
                if tries > 500 { log("takeover: the old liberttyd still holds the lock"); exit(1) }
                usleep(10_000)
            }
        } else if arguments.contains("--recover") {
            // Started by the guardian of a liberttyd that went away: the lock
            // first, then the sessions, from the guardian on stdin. The
            // guardian held the lock with that one and hands it on, held
            // (descriptor 3, `--locked`), so no liberttyd started meanwhile
            // can have it. Else (an older guardian) it may have to wait for it.
            if arguments.contains("--locked"), holdsLock(3, of: path) { server.holdLock(3) }
            var tries = 0
            while server.lockDescriptor < 0 {
                if flock(lockFD, LOCK_EX | LOCK_NB) == 0 {
                    server.holdLock(lockFD)
                    break
                }
                tries += 1
                if tries > 500 { log("recover: another liberttyd serves \(path)"); exit(1) }
                usleep(10_000)
            }
            server.recover()
        } else {
            // (A few tries, over a few milliseconds: an app looking whether
            // one is being replaced holds it, shared, for an instant.)
            var taken = false
            for _ in 0..<5 where !taken {
                taken = flock(lockFD, LOCK_EX | LOCK_NB) == 0
                if !taken { usleep(2_000) }
            }
            guard taken else {
                log("another liberttyd serves \(path)")
                exit(0)
            }
            server.holdLock(lockFD)
            server.forgetEarlierLayouts()
        }
        server.serve()
    }

    /// Whether `fd` is `path`'s lock, held through it: one passed on by an
    /// older liberttyd or by a guardian, whose hold we now share (a flock
    /// belongs to the open file, not to a process). Close-on-exec from then
    /// on: none of the programs it starts may hold it once it's gone.
    static func holdsLock(_ fd: Int32, of path: String) -> Bool {
        var passed = stat(), lock = stat()
        guard fstat(fd, &passed) == 0, stat(path + ".lock", &lock) == 0, passed.st_dev == lock.st_dev,
              passed.st_ino == lock.st_ino, flock(fd, LOCK_EX | LOCK_NB) == 0 else { return false }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return true
    }

    /// The descriptor it holds its socket's lock through (-1 until it does).
    private(set) var lockDescriptor: Int32 = -1

    /// It holds the lock through `fd`: handed on to a newer liberttyd that
    /// takes over, and shared with each guardian.
    private func holdLock(_ fd: Int32) {
        lockDescriptor = fd
        GuardianLink.shared.share(lock: fd)
    }

    /// Identifies this liberttyd's build: the executable's size and modification
    /// time. The app compares it with the liberttyd it ships to decide on a takeover.
    public static func buildID(ofExecutable path: String) -> String {
        var st = stat()
        guard stat(path, &st) == 0 else { return "unknown" }
        #if os(Linux)
        return "\(st.st_size)-\(st.st_mtim.tv_sec)"
        #else
        return "\(st.st_size)-\(st.st_mtimespec.tv_sec)"
        #endif
    }

    let path: String
    private let build: String
    private let lock = NSLock()
    private var sessions: [String: DaemonSession] = [:]
    private var connections = 0
    private var listener: Int32 = -1
    private var exitTimer: DispatchSourceTimer?
    private var handingOver = false
    /// The window layouts the app keeps here (`storeLayout`), opaque, one per
    /// Mac and kind: `local`, a Mac's own windows in its own liberttyd; else
    /// the windows a Mac shows this host's sessions in. A Mac gets its own
    /// back; one with none for this host gets the latest any Mac stored —
    /// never a Mac's own windows, which are its user's, on its screen.
    private var layouts: [String: Layout] = [:]
    private struct Layout: Codable {
        var client: String
        var local: Bool
        var data: Data
        var at: Double
        var revision: String?
        // Older snapshots have no UUID. Keep their token stable across recovery.
        var token: String { revision ?? "legacy-" + String(at.bitPattern, radix: 16) }
    }
    /// They're kept in a file beside the socket as well, for the liberttyd
    /// its guardian starts should this one go (`--recover`): the windows
    /// come back as they were, not only the sessions. Gone with the socket.
    private var layoutsPath: String { path + ".layouts" }
    private struct LayoutsFile: Codable {
        var version: Int
        var layouts: [Layout]
        var views: [String: ViewRecord]?
    }
    private struct ViewRecord: Codable {
        var view: WorkspaceView
        var revision: UUID
        var at: Double
    }
    // Both dictionaries are protected by layoutsFileLock. Registration,
    // persistence and fanout share that order, including the initial reply.
    private var views: [String: ViewRecord] = [:]
    private var watchers: [String: [ObjectIdentifier: DaemonEvents.Listener]] = [:]
    /// One write at a time, each of the layouts as they are by then.
    private let layoutsFileLock = NSLock()
    private let uiActions = UIActionRelay()
    private static func layoutKey(_ client: String, local: Bool) -> String { (local ? "local:" : "host:") + client }
    /// The newest so many, each at most so big (a layout is a few KB): all of
    /// them fit in the one frame a takeover carries them in.
    private static let maxLayouts = 32, maxLayoutBytes = 1 << 20

    /// What this liberttyd does beyond protocol 1's beginnings, in `welcome`:
    /// an app asks before it relies on any of it (an older liberttyd drops a
    /// request it doesn't know without a word).
    static let features = ["layout", "catchUp", "waitUntil", "events", "label", "inputMode", "sendKey", "report", "permissions",
                           "agentScreen", "foreground", "upload", "admin", "ports", "layouts", "layoutEdits", "workspaceViews", "workspaceTrees",
                           "uiActions", "closeIfUnattached", "scripts"]

    /// The login this liberttyd runs in, settled once: it can't change, and
    /// every `welcome` carries it.
    static let session = SecuritySession.current

    /// When this liberttyd started (a takeover's newer one starts the clock again).
    private let started = Date().timeIntervalSince1970
    /// Who is connected, by connection (under `lock`), for `clients`.
    private var clientRecords: [ObjectIdentifier: ConnectedClient] = [:]

    private init(path: String) {
        self.path = path
        build = Self.buildID(ofExecutable: currentExecutablePath() ?? CommandLine.arguments[0])
        GuardianLink.shared.sessions = { [weak self] in
            guard let self else { return [] }
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.sessions.values.sorted { $0.created < $1.created }
        }
    }

    static func log(_ message: String) {
        let stamp = utcTimestamp()
        writeError("\(stamp) liberttyd[\(getpid())] \(message)\n")
    }

    // MARK: Serving

    /// The socket file it made (device, inode): what it removes as it goes.
    private var bound: (dev_t, ino_t)?

    /// Its socket file, gone with it — only if the path is still its own: one
    /// removed under it (its folder cleaned, a test starting over) may hold
    /// another liberttyd's by now, which must stay reachable.
    private func removeOwnSocket() {
        var st = stat()
        guard let bound, stat(path, &st) == 0, st.st_dev == bound.0, st.st_ino == bound.1 else { return }
        unlink(path)
        // Its layouts' file too, for good: no write may bring it back (exit follows).
        layoutsFileLock.lock()
        unlink(layoutsPath)
    }

    /// The layouts' file, as the layouts are now.
    private func writeLayouts() {
        layoutsFileLock.lock()
        defer { layoutsFileLock.unlock() }
        lock.lock()
        let all = Array(layouts.values)
        lock.unlock()
        _ = persistLayouts(all)
    }

    /// Called under layoutsFileLock. A conditional edit is only acknowledged
    /// once the guardian's replacement daemon can recover its new revision.
    private func persistLayouts(_ all: [Layout]) -> Bool {
        if all.isEmpty && views.isEmpty { return unlink(layoutsPath) == 0 || errno == ENOENT }
        guard let data = try? JSONEncoder().encode(LayoutsFile(version: 1, layouts: all, views: views.isEmpty ? nil : views)) else { return false }
        return replacePrivateFile(layoutsPath, with: data, sync: false)
    }

    /// Compare and replace under the same lock. A legacy store has no
    /// precondition. An empty token expects the entry to be absent.
    private func storeLayout(_ data: Data, client: String, local: Bool, expected: String?) -> [String: Any] {
        let key = Self.layoutKey(client, local: local)
        layoutsFileLock.lock()
        defer { layoutsFileLock.unlock() }
        lock.lock()
        let refused = handingOver
        var next = layouts
        lock.unlock()
        if refused { return ["ok": false, "error": Wire.handingOver] }
        let current = next[key]
        let token = current?.token ?? ""
        if let expected, expected != token {
            return ["ok": false, "result": "conflict", "error": "layout changed", "revision": token]
        }
        if expected != nil && data == (current?.data ?? Data()) { return ["ok": true, "revision": token] }
        let revision = data.isEmpty ? "" : UUID().uuidString
        if data.isEmpty {
            next[key] = nil
        } else {
            next[key] = Layout(client: client, local: local, data: data, at: Date().timeIntervalSince1970, revision: revision)
            if next.count > Self.maxLayouts, let oldest = next.min(by: { $0.value.at < $1.value.at }) {
                next[oldest.key] = nil
            }
        }
        guard persistLayouts(Array(next.values)) else { return ["ok": false, "error": "could not save layout"] }
        lock.lock()
        layouts = next
        lock.unlock()
        return ["ok": true, "revision": revision]
    }

    private func stopWatching(_ key: String, _ connection: Connection) {
        layoutsFileLock.lock()
        defer { layoutsFileLock.unlock() }
        watchers[key]?[ObjectIdentifier(connection)] = nil
        if watchers[key]?.isEmpty == true { watchers[key] = nil }
    }

    private func updateWorkspaceView(_ request: WorkspaceViewRequest, from connection: Connection,
                                     watching: inout String?) -> String? {
        let key = request.workspace.uuidString
        let joining = watching == nil
        guard joining ? request.revision == nil : (watching == key && request.revision != nil) else { return "bad workspace subscription" }
        guard request.view.validStructure else { return "bad workspace structure" }
        layoutsFileLock.lock()
        defer { layoutsFileLock.unlock() }
        lock.lock()
        let replacing = handingOver
        let live = Set(sessions.keys)
        let current = views[key]
        let all = Array(layouts.values)
        lock.unlock()
        if replacing { return Wire.handingOver }
        let previous = current?.view.liveView(in: live)
        let proposed = request.view.liveView(in: live)
        var accepted = previous
        if joining {
            if previous == nil { accepted = proposed }
            else if previous?.tabs == nil, var seed = proposed, let tabs = seed.tabs,
                    let focus = previous?.session, let front = tabs.first(where: { $0.sessions.contains(focus) }) {
                seed.session = focus
                seed.zoomed = previous?.zoomed == true && front.leaves.count > 1
                accepted = seed
            }
        } else if request.revision == current?.revision, var proposed {
            // A focus-only client can't erase an existing tree.
            if proposed.tabs == nil { proposed.tabs = previous?.tabs }
            if proposed.validStructure { accepted = proposed }
        }
        guard let accepted else { return "no live workspace pane" }
        let change = accepted != current?.view
        if change {
            var next = views
            if next[key] == nil, next.count >= 256 {
                guard let oldest = next.filter({ watchers[$0.key] == nil }).min(by: { $0.value.at < $1.value.at }) else {
                    return "too many active workspaces"
                }
                next[oldest.key] = nil
            }
            next[key] = ViewRecord(view: accepted, revision: UUID(), at: Date().timeIntervalSince1970)
            let previous = views
            views = next
            guard persistLayouts(all) else { views = previous; return "could not save workspace focus" }
        }
        guard let record = views[key] else { return "no workspace view" }
        let source = ObjectIdentifier(connection)
        if joining {
            watching = key
            watchers[key, default: [:]][source] = DaemonEvents.Listener(connection: connection, kinds: nil)
        }
        // The sender also gets the authoritative value on a stale or no-op
        // write. Slow sockets use the same bounded queues as daemon events.
        var closing: Set<String>?
        if change, !joining, let requested = request.closing, let old = previous?.tabs, let new = accepted.tabs {
            let removed = Set(old.flatMap(\.sessions)).subtracting(new.flatMap(\.sessions))
            closing = requested.intersection(removed)
        }
        for (id, watcher) in watchers[key] ?? [:] where id == source || change {
            let update = WorkspaceViewUpdate(revision: record.revision, view: record.view, reply: id == source, closing: closing)
            if let data = try? JSONEncoder().encode(update), !watcher.send(data) { watcher.connection.close() }
        }
        return nil
    }

    /// A join is a projection, never a rewrite of the Mac's saved layout.
    private func joinedLayout(_ data: Data) -> Data {
        guard var state = try? JSONDecoder().decode(SavedState.self, from: data), state.version == 1 else { return data }
        let snapshot = layoutsFileLock.withLock { views }
        let live = lock.withLock { Set(sessions.keys) }
        for i in state.windows.indices {
            state.windows[i].restoreWorkspaces { id in
                guard let view = snapshot[id.uuidString]?.view, view.validStructure else { return nil }
                return view.liveView(in: live)
            }
        }
        return (try? JSONEncoder().encode(state)) ?? data
    }

    private func editLayout(_ request: [String: Any]) -> [String: Any] {
        guard let client = request["client"] as? String, !client.isEmpty, let local = request["local"] as? Bool,
              let action = request["action"] as? [String: String],
              request["ifRevision"] == nil || request["ifRevision"] is String else {
            return ["ok": false, "error": "bad layout edit"]
        }
        lock.lock()
        let current = layouts[Self.layoutKey(client, local: local)]
        let targetIsLive = action["id"].flatMap { sessions[$0] } != nil
        lock.unlock()
        if let expected = request["ifRevision"] as? String, expected != (current?.token ?? "") {
            return ["ok": false, "result": "conflict", "error": "layout changed", "revision": current?.token ?? ""]
        }
        do {
            var file: Data?
            if let text = request["localFile"] as? String {
                guard local, text.utf8.count <= Self.maxLayoutBytes * 2, let bytes = Data(base64Encoded: text),
                      bytes.count <= Self.maxLayoutBytes else { return ["ok": false, "error": "invalid local layout"] }
                file = bytes
            }
            guard let baseline = current?.data ?? (targetIsLive ? file : nil) else {
                return ["ok": false, "result": "no-pane", "error": "no saved layout for this Mac"]
            }
            let data = try SavedLayoutEdit.apply(action, to: baseline, localFile: current == nil ? nil : file)
            guard data.count <= Self.maxLayoutBytes else { return ["ok": false, "error": "layout too large"] }
            return storeLayout(data, client: client, local: local, expected: current?.token ?? "")
        } catch let error as SavedLayoutEdit.Failure {
            return ["ok": false, "result": error.result, "error": error.message]
        } catch {
            return ["ok": false, "error": "this daemon cannot edit this layout format"]
        }
    }

    /// A liberttyd started afresh: one before it on this socket ended with
    /// its sessions, and the windows they were in mean nothing now.
    func forgetEarlierLayouts() { unlink(layoutsPath) }

    /// The layouts the liberttyd before us kept, for `--recover`.
    private func readLayouts() {
        guard let data = readPrivateFile(layoutsPath, maxBytes: Self.maxLayouts * Self.maxLayoutBytes * 2),
              let file = try? JSONDecoder().decode(LayoutsFile.self, from: data), file.version == 1 else { return }
        lock.lock()
        views = file.views ?? [:]
        for entry in file.layouts where !entry.client.isEmpty && entry.data.count <= Self.maxLayoutBytes {
            let key = Self.layoutKey(entry.client, local: entry.local)
            if let have = layouts[key], have.at >= entry.at { continue }
            layouts[key] = entry
        }
        while layouts.count > Self.maxLayouts, let oldest = layouts.min(by: { $0.value.at < $1.value.at }) {
            layouts[oldest.key] = nil
        }
        lock.unlock()
    }

    private func serve() -> Never {
        DaemonScripts.shared.start()
        listener = libertty_sock_listen(path)
        guard listener >= 0 else {
            Self.log("can't listen on \(path): \(String(cString: strerror(errno)))")
            exit(1)
        }
        var st = stat()
        if stat(path, &st) == 0 { bound = (st.st_dev, st.st_ino) }
        Self.log("listening on \(path) (build \(build), \(sessions.count) sessions)")
        scheduleExitIfIdle()
        keepFilesFresh()
        endOnTerm()
        // Out of descriptors, and said so in the log (once each time).
        var starved = false
        while true {
            let fd = libertty_sock_accept(listener)
            if fd < 0 {
                let error = errno
                if error == EPERM || error == ECONNABORTED || error == EINTR { continue }
                lock.lock()
                let over = handingOver
                lock.unlock()
                if over { Thread.sleep(forTimeInterval: 3600) }  // the takeover thread exits the process
                // Out of descriptors or memory for now: the connection waits
                // in the backlog until a session ends or a window lets go of
                // one. Exiting would end every session.
                if error == EMFILE || error == ENFILE || error == ENOMEM || error == ENOBUFS {
                    if !starved { Self.log("accept failed: \(String(cString: strerror(error))); waiting for a descriptor") }
                    starved = true
                    Thread.sleep(forTimeInterval: 0.1)
                    continue
                }
                Self.log("accept failed: \(String(cString: strerror(error)))")
                exit(1)
            }
            starved = false
            let connection = Connection(fd: fd)
            let peer = libertty_sock_peer_pid(fd)
            var name = [CChar](repeating: 0, count: 256)
            if peer > 0 { libertty_proc_name(peer, &name, Int32(name.count)) }
            let record = ConnectedClient(pid: peer, process: String(cString: name), since: Date().timeIntervalSince1970)
            lock.lock()
            connections += 1
            clientRecords[ObjectIdentifier(connection)] = record
            exitTimer?.cancel()
            exitTimer = nil
            lock.unlock()
            let thread = Thread { [self] in
                handle(connection)
                lock.lock()
                connections -= 1
                clientRecords[ObjectIdentifier(connection)] = nil
                lock.unlock()
                scheduleExitIfIdle()
            }
            thread.name = "liberttyd.connection"
            thread.qualityOfService = .userInteractive
            thread.start()
        }
    }

    /// /tmp cleaners (systemd-tmpfiles) delete files untouched for days:
    /// touch the socket and its lock now and then.
    private func keepFilesFresh() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 3600, repeating: 3600)
        timer.setEventHandler { [path] in
            for file in [path, path + ".lock"] { utimes(file, nil) }
        }
        timer.resume()
        freshness = timer
    }

    private var freshness: DispatchSourceTimer?

    /// `kill` asks liberttyd to go, as it always ended it: its sessions with
    /// it, not saved by the guardian (only a crash, a SIGKILL or the like is).
    private func endOnTerm() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        source.setEventHandler { [self] in
            GuardianLink.shared.standDown()
            // Asked to go: the sessions end with us on purpose, so what they
            // recorded has nothing to come back to.
            lock.lock()
            let all = Array(sessions.values)
            lock.unlock()
            all.forEach { $0.endingOnPurpose() }
            Self.log("SIGTERM; ending")
            removeOwnSocket()
            exit(0)
        }
        source.resume()
        terminated = source
    }

    private var terminated: DispatchSourceSignal?

    /// Nothing to keep and nobody connected: go away after a grace period
    /// (a window about to open shouldn't pay for a cold start).
    private func scheduleExitIfIdle() {
        lock.lock()
        defer { lock.unlock() }
        guard sessions.isEmpty, connections == 0, exitTimer == nil, !handingOver else { return }
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 10)
        timer.setEventHandler { [self] in
            lock.lock()
            let idle = sessions.isEmpty && connections == 0 && !handingOver
            lock.unlock()
            guard idle else { return }
            Self.log("idle, exiting")
            GuardianLink.shared.standDown()
            removeOwnSocket()
            exit(0)
        }
        exitTimer = timer
        timer.resume()
    }

    private func session(_ id: String) -> DaemonSession? {
        lock.lock()
        defer { lock.unlock() }
        return sessions[id]
    }

    /// The session is ours: listed, guarded, its end heard. Not during a
    /// takeover (false): the sessions to hand over are counted, and one
    /// started now would end with us. Its output flows once the caller
    /// `start`s it.
    @discardableResult
    private func register(_ session: DaemonSession) -> Bool {
        session.onEnd = { [weak self] ended in
            guard let self else { return }
            self.lock.lock()
            let ours = self.sessions[ended.id] === ended
            if ours { self.sessions[ended.id] = nil }
            self.lock.unlock()
            if ours { GuardianLink.shared.forget(ended.id) }
            self.scheduleExitIfIdle()
        }
        lock.lock()
        guard !handingOver else {
            lock.unlock()
            return false
        }
        sessions[session.id] = session
        lock.unlock()
        GuardianLink.shared.keep(session)
        DaemonEvents.shared.publish("session-started", session: session.id, ["command": session.command])
        return true
    }

    private func handle(_ connection: Connection) {
        connection.setSendTimeout(10)
        connection.setBufferSizes(1 << 21)
        var bound: DaemonSession?
        // `+wait` and `+events` askers that hang up stop being told.
        var waitedOn: [DaemonSession] = []
        var listener: DaemonEvents.Listener?
        var watching: String?
        defer {
            if let watching { stopWatching(watching, connection) }
            bound?.detach(connection)
            waitedOn.forEach { $0.dropWaiters(connection) }
            if let listener { DaemonEvents.shared.stop(listener) }
        }
        func fail(_ message: String) { connection.send(.result, json: ["ok": false, "error": message]) }
        /// What `clients` says of this connection.
        func note(_ change: (inout ConnectedClient) -> Void) {
            lock.withLock {
                let key = ObjectIdentifier(connection)
                guard var record = clientRecords[key] else { return }
                change(&record)
                clientRecords[key] = record
            }
        }

        while let frame = connection.receive() {
            switch frame.kind {
            case .hello:
                if let client = frame.json["client"] as? String, !client.isEmpty {
                    note { $0.client = SessionInfo.cleanLabel(client) }
                }
                var welcome: [String: Any] = ["version": Wire.version, "build": build, "pid": Int(getpid()),
                                              "features": Self.features]
                // Which login it belongs to: an app on the Mac's own screen
                // replaces one left behind by an ssh login.
                if let session = Self.session { welcome["session"] = session.asJSON }
                connection.send(.welcome, json: welcome)
            case .create:
                guard bound == nil, let request = frame.decode(CreateRequest.self) else { fail("bad create"); continue }
                guard session(request.id) == nil else { fail("session \(request.id) exists"); continue }
                // Mid-takeover a session started here would end with us: the
                // app asks the newer liberttyd, which has the socket in a moment.
                guard !lock.withLock({ handingOver }) else { fail(Wire.handingOver); continue }
                do {
                    let s = try DaemonSession(request: request)
                    guard register(s) else {
                        // (The takeover began meanwhile.) Its program ends now, not with us.
                        s.start()
                        s.terminate()
                        fail(Wire.handingOver)
                        continue
                    }
                    s.attach(connection, sendSnapshot: false, catchUp: request.catchUp ?? false)
                    s.start()
                    bound = s
                    note { $0.session = s.id }
                } catch {
                    fail("can't start \(request.executable): \(error)")
                }
            case .attach:
                guard bound == nil, let id = frame.json["id"] as? String else { fail("bad attach"); continue }
                guard let s = session(id) else { fail("no session \(id)"); continue }
                s.attach(connection, sendSnapshot: true, catchUp: frame.json["catchUp"] as? Bool ?? false)
                // Its window lists what the session listens on: look again,
                // in case a server came or went while nobody watched.
                s.lookForPorts()
                bound = s
                note { $0.session = s.id }
            case .input:
                bound?.write(frame.payload, from: connection)
            case .reply:
                bound?.reply(frame.payload, from: connection)
            case .clear:
                bound?.requestClear(atPrompt: frame.json["atPrompt"] as? Bool ?? true)
            case .resetModes:
                bound?.requestResetModes()
            case .resize:
                guard frame.payload.count == 8 else { continue }
                let v = frame.payload.withUnsafeBytes { raw in (0..<4).map { UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self)) } }
                bound?.resize(GridSize(cols: v[0], rows: v[1], widthPx: v[2], heightPx: v[3]), from: connection)
            case .kill:
                if let id = frame.json["id"] as? String {
                    guard let s = session(id) else { fail("no session \(id)"); continue }
                    if frame.json["ifUnattached"] as? Bool == true {
                        s.closeIfUnattached()
                    } else {
                        s.terminate()
                    }
                    connection.send(.result, json: ["ok": true])
                } else {
                    // A pane closing: the program ends unless another window shows it.
                    bound?.close(from: connection)
                }
            case .list:
                lock.lock()
                let all = sessions.values.sorted { $0.created < $1.created }
                lock.unlock()
                let infos = all.map { $0.info() }
                let data = (try? JSONEncoder().encode(["sessions": infos])) ?? Data()
                connection.send(.result, data)
            case .listPorts:
                // `+ports`: scanned now, so the answer is never a stale one
                // the watch happens to hold (the events are the watch's).
                let all: [DaemonSession]
                if let id = frame.json["id"] as? String {
                    guard let s = session(id) else { fail("no session \(id)"); continue }
                    all = [s]
                } else {
                    lock.lock()
                    all = sessions.values.sorted { $0.created < $1.created }
                    lock.unlock()
                }
                connection.send(.result, encoding: Ports(ok: true, sessions: all.map { $0.ports() }))
            case .capture:
                let json = frame.json
                guard let id = json["id"] as? String, let s = session(id) else { fail("no such session"); continue }
                // `format` is newer than capture: an older app asks for plain text by leaving it out.
                let format = (json["format"] as? String).flatMap(Snapshots.TextFormat.init) ?? .plain
                // Both default to what capture has always done; an older app asks neither.
                let unwrap = json["unwrap"] as? Bool ?? true
                let trim = json["trim"] as? Bool ?? true
                let sent = connection.send(.result, json: ["ok": true, "format": format.rawValue,
                                                           "text": s.capture(scrollback: json["scrollback"] as? Bool ?? false,
                                                                             format: format, unwrap: unwrap, trim: trim)])
                if !sent { fail("the capture is too big to send") }
            case .sendKey:
                let json = frame.json
                guard let id = json["id"] as? String, let s = session(id) else { fail("no such session"); continue }
                let names = json["keys"] as? [String] ?? []
                let keys = names.map(KeySpec.init)
                if let bad = zip(names, keys).first(where: { $0.1 == nil })?.0 { fail("unknown key \(bad)"); continue }
                if let silent = s.press(keys.compactMap { $0 }) {
                    fail("\(names[silent]) sends nothing to this program; no keys sent")
                    continue
                }
                connection.send(.result, json: ["ok": true])
            case .report:
                // What the app reads on an agent's screen (it has the rules): a
                // `status` event as an OSC 7501 report's, for `+events --for`.
                let json = frame.json
                guard let id = json["id"] as? String, session(id) != nil else { fail("no such session"); continue }
                let states: Set<String> = ["idle", "working", "blocked", "done", "error", "clear"]
                guard let state = json["state"] as? String, states.contains(state) else { fail("no such state"); continue }
                DaemonEvents.shared.publish("status", session: id, [
                    "state": state, "record": json["record"] as? String ?? "", "app": json["app"] as? String ?? "",
                    "message": "", "title": "", "source": "screen",
                ])
                connection.send(.result, json: ["ok": true])
            case .upload:
                // A file a window pastes or drops on a pane here (another machine's, usually).
                guard let (header, body) = frame.headerAndBody, let batch = header["batch"] as? String,
                      let path = header["path"] as? String else { fail("bad upload"); continue }
                do {
                    connection.send(.result, json: ["ok": true, "path": try Uploads.store(body, batch: batch, relativePath: path)])
                } catch {
                    fail("\(error)")
                }
            case .permissions:
                // What macOS lets it (and so its sessions' programs) get at.
                connection.send(.result, json: ["ok": true, "access": PrivacyAccess.report()])
            case .rename:
                let json = frame.json
                guard let id = json["id"] as? String, let s = session(id) else { fail("no such session"); continue }
                s.rename(json["label"] as? String ?? "")
                connection.send(.result, json: ["ok": true, "label": s.label])
            case .send:
                let json = frame.json
                guard let id = json["id"] as? String, let s = session(id) else { fail("no such session"); continue }
                s.write(Data((json["text"] as? String ?? "").utf8), from: nil)
                connection.send(.result, json: ["ok": true])
            case .wait:
                let json = frame.json
                guard let id = json["id"] as? String, let s = session(id) else { fail("no such session"); continue }
                let until: DaemonSession.Until
                switch json["until"] as? String ?? "exit" {
                case "exit": until = .exit
                case "prompt": until = .prompt
                case "idle":
                    // A day at most: the product must fit (a trap here ends every session).
                    let ms = min(86_400_000, max(1, json["idleMs"] as? Int ?? 1000))
                    until = .idle(nanoseconds: UInt64(ms) * 1_000_000)
                default: fail("until: exit, prompt or idle"); continue
                }
                s.addWaiter(connection, until: until)
                waitedOn.append(s)
                note { $0.waiting.append(s.id) }
            case .events:
                guard listener == nil else { fail("already listening"); continue }
                let kinds = (frame.json["kinds"] as? [String]).map(Set.init)
                // The answer first: every event after it is an `event` frame.
                connection.send(.result, json: ["ok": true])
                listener = DaemonEvents.shared.listen(connection, kinds: kinds)
                note { $0.listening = true }
            case .configure:
                if let lines = frame.json["scrollback"] as? Int { bound?.setScrollback(lines) }
            case .storeLayout:
                // The windows a Mac shows these sessions in (the app's own
                // format): a host's come back on any Mac that connects, a
                // Mac's own survive the app losing its copy. Empty: that Mac
                // has no windows here any more.
                guard let (header, body) = frame.headerAndBody, let client = header["client"] as? String,
                      !client.isEmpty, body.count <= Self.maxLayoutBytes else { fail("bad layout"); continue }
                let local = header["local"] as? Bool ?? false
                if header["ifRevision"] != nil && !(header["ifRevision"] is String) { fail("bad layout revision"); continue }
                let answer = storeLayout(body, client: client, local: local, expected: header["ifRevision"] as? String)
                connection.send(.result, json: answer)
            case .script:
                guard frame.payload.count <= 65536, let request = frame.decode([String: String].self) else {
                    fail("invalid script request or larger than 64 KiB")
                    continue
                }
                connection.send(.result, json: DaemonScripts.shared.request(request))
            case .uiListen:
                guard bound == nil, watching == nil, listener == nil else { fail("needs a dedicated connection"); return }
                uiActions.listen(connection)
                return
            case .uiAction:
                guard frame.payload.count <= 16 << 20, let info = frame.decode([String: String].self) else {
                    fail("invalid UI request")
                    continue
                }
                connection.send(.result, encoding: uiActions.forward(info))
            case .workspaceView:
                // Leave room for all 256 workspaces alongside 32 base64 layouts.
                guard frame.payload.count <= 64 << 10,
                      let request = frame.decode(WorkspaceViewRequest.self) else { fail("bad workspace view"); return }
                if let problem = updateWorkspaceView(request, from: connection, watching: &watching) { fail(problem); return }
            case .editLayout:
                connection.send(.result, json: editLayout(frame.json))
            case .loadLayout:
                // The asking Mac's own entry; for a host's windows, else the
                // latest any Mac stored.
                let json = frame.json
                let client = json["client"] as? String ?? ""
                let local = json["local"] as? Bool ?? false
                lock.lock()
                var pick = layouts[Self.layoutKey(client, local: local)]
                if pick == nil, !local { pick = layouts.values.filter { !$0.local }.max { $0.at < $1.at } }
                lock.unlock()
                var body = pick?.data ?? Data()
                if !local, json["workspaceTrees"] as? Bool == true, !body.isEmpty { body = joinedLayout(body) }
                _ = body.withUnsafeBytes { connection.send(.result, header: ["client": pick?.client ?? "", "revision": pick?.token ?? "", "workspaceViews": true], body: $0) }
            case .layouts:
                // Every Mac's, for `+layout` and `+tabs`: they're the app's
                // own JSON, handed on as it is (an older app's, or a newer
                // one's, alike).
                let only = frame.json["client"] as? String
                lock.lock()
                let kept = layouts.values.filter { only == nil || $0.client == only }.sorted { $0.at > $1.at }
                lock.unlock()
                let entries: [[String: Any]] = kept.map { entry in
                    var answer: [String: Any] = ["client": entry.client, "local": entry.local, "at": entry.at, "revision": entry.token]
                    if let state = try? JSONSerialization.jsonObject(with: entry.data) { answer["state"] = state }
                    return answer
                }
                connection.send(.result, json: ["ok": true, "layouts": entries])
            case .takeover:
                handOver(to: connection, passingLock: frame.json["lock"] as? Bool == true)
            case .restore:
                // The window's screen, for a session that lost ours in a crash.
                bound?.restore(frame.payload, from: connection)
            case .shutdown:
                lock.lock()
                let all = Array(sessions.values)
                // `+daemon stop --if-idle`: decided here, so no session can start between a look and the stop.
                if frame.json["ifIdle"] as? Bool == true, !all.isEmpty {
                    lock.unlock()
                    connection.send(.result, json: ["ok": false, "error": "\(all.count) sessions", "sessions": all.count])
                    continue
                }
                lock.unlock()
                // The guardian mustn't save them: ending them is the point.
                GuardianLink.shared.standDown()
                all.forEach { $0.terminate() }
                connection.send(.result, json: ["ok": true])
                Self.log("shutdown requested; ended \(all.count) sessions")
                removeOwnSocket()
                exit(0)
            case .info:
                lock.lock()
                let all = Array(sessions.values)
                let others = clientRecords.count - 1
                lock.unlock()
                var answer: [String: Any] = [
                    "ok": true, "version": Wire.version, "build": build, "pid": Int(getpid()), "started": started,
                    "socket": path, "sessions": all.count, "shown": all.filter { $0.info().clients > 0 }.count,
                    "clients": max(0, others), "features": Self.features,
                ]
                if let log = Self.logPath() { answer["log"] = log }
                if let session = Self.session { answer["session"] = session.asJSON }
                connection.send(.result, json: answer)
            case .clients:
                lock.lock()
                let others = clientRecords.filter { $0.key != ObjectIdentifier(connection) }.values
                    .sorted { $0.since < $1.since }
                lock.unlock()
                let data = (try? JSONEncoder().encode(Clients(ok: true, clients: Array(others)))) ?? Data()
                connection.send(.result, data)
            case .log:
                guard let path = Self.logPath() else { fail("liberttyd's output goes to no file"); continue }
                let json = frame.json
                guard let (text, end) = Self.readLog(path, from: json["from"] as? Int, lines: json["lines"] as? Int) else {
                    fail("can't read \(path)")
                    continue
                }
                connection.send(.result, json: ["ok": true, "path": path, "text": text, "end": end])
            case .restart:
                // A newer liberttyd would take over the same way: the sessions go
                // to the new process, their programs never notice.
                guard let pid = restartFromOwnFile() else { fail("couldn't start a new liberttyd"); continue }
                connection.send(.result, json: ["ok": true, "pid": Int(pid)])
            default:
                fail("unexpected \(frame.kind)")
            }
        }
    }

    // MARK: Takeover

    /// Take no more connections. A shutdown stops a listener on Linux but
    /// not on macOS, where it must close: /dev/null goes over it, so its
    /// number can't be another descriptor's while the accepting thread
    /// (woken either way) still uses it.
    private func stopListening() {
        sysShutdown(listener)
        let null = open("/dev/null", O_RDONLY | O_CLOEXEC)
        guard null >= 0 else { return sysClose(listener) }
        dup2(null, listener)
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        sysClose(null)
    }

    /// Old side: give every session to the newer liberttyd on `connection`, then exit.
    /// `passingLock`: it asked for our lock too.
    private func handOver(to connection: Connection, passingLock: Bool) {
        lock.lock()
        handingOver = true
        exitTimer?.cancel()
        let all = sessions.values.sorted { $0.created < $1.created }
        lock.unlock()
        // The newer one has a guardian of its own once it has them.
        GuardianLink.shared.standDown()
        // No new connections; the new liberttyd binds the path when we're done.
        stopListening()
        Self.log("handing \(all.count) sessions over")
        connection.setReceiveTimeout(10)
        // Our lock first: from now on the newer one holds it with us, and
        // alone once we exit. No liberttyd started in between can take it,
        // and serve without these sessions while the newer one ends with them.
        if passingLock, lockDescriptor >= 0 {
            guard connection.send(.lock), let ack = connection.receive(), ack.kind == .ack,
                  connection.sendDescriptor(lockDescriptor) else {
                Self.log("takeover broke off before the sessions")
                exit(1)
            }
        }
        var handed = 0
        for s in all {
            guard let (fd, header, snapshot) = s.release() else { continue }
            let sent = snapshot.withUnsafeBytes { connection.send(.handoff, header: header, body: $0) }
            guard sent, let ack = connection.receive(), ack.kind == .ack, connection.sendDescriptor(fd) else {
                Self.log("takeover broke off after \(handed) sessions")
                close(fd)
                exit(1)
            }
            close(fd)
            handed += 1
        }
        // The newer one keeps the layouts' file from now on: no write of ours after this.
        layoutsFileLock.lock()
        lock.lock()
        let kept: [[String: Any]] = layouts.values.map {
            ["client": $0.client, "local": $0.local, "data": $0.data.base64EncodedString(), "at": $0.at, "revision": $0.token]
        }
        lock.unlock()
        let viewData = try? JSONEncoder().encode(views)
        connection.send(.result, json: ["ok": true, "sessions": handed, "layouts": kept, "workspaceViews": viewData?.base64EncodedString() ?? ""])
        Self.log("handed over \(handed) sessions; exiting")
        // exit(), not return: nothing may end the programs on the way out.
        exit(0)
    }

    /// New side: take every session from the liberttyd currently on the socket.
    private func takeOver() {
        guard let old = Connection.connect(to: path) else { return }
        let (adopted, oldPID) = takeSessions(from: old, askingForLock: true)
        Self.log("took over \(adopted) sessions from liberttyd[\(oldPID)]")
        // The old one unlinks nothing; wait for it to be gone before binding.
        for _ in 0..<200 where oldPID > 0 && kill(pid_t(oldPID), 0) == 0 { usleep(10_000) }
    }

    /// `--recover`: take every session from the guardian that started us (on
    /// stdin), which held them when the liberttyd before us went away.
    private func recover() {
        let fd = fcntl(STDIN_FILENO, F_DUPFD_CLOEXEC, 0)
        // Nothing of ours may read the guardian's socket as stdin.
        let null = open("/dev/null", O_RDONLY | O_CLOEXEC)
        if null >= 0 {
            dup2(null, STDIN_FILENO)
            sysClose(null)
        }
        guard fd >= 0 else { return }
        // Its layouts first: the guardian has none to give (it keeps sessions only).
        readLayouts()
        let (adopted, guardian) = takeSessions(from: Connection(fd: fd), askingForLock: false)
        Self.log("recovered \(adopted) sessions from guardian liberttyd[\(guardian)]; their screens come back from the windows")
    }

    /// Ask whoever is on `old` for every session, as a takeover's new side:
    /// how many were taken, and the pid it said it was. `askingForLock`: its
    /// lock as well (an older liberttyd's that doesn't hand it over lets go
    /// of it as it exits).
    private func takeSessions(from old: Connection, askingForLock: Bool) -> (Int, Int) {
        old.setReceiveTimeout(15)
        old.send(.hello, json: ["version": Wire.version])
        guard let welcome = old.receive(), welcome.kind == .welcome else { return (0, 0) }
        let oldPID = welcome.json["pid"] as? Int ?? 0
        old.send(.takeover, json: askingForLock ? ["lock": true] : [:])
        var adopted = 0
        while let frame = old.receive() {
            if frame.kind == .lock {
                // Before its sessions, so the guardian they get shares it.
                guard !old.hasBufferedBytes, old.send(.ack), let fd = old.receiveDescriptor() else {
                    Self.log("takeover: lost the descriptor stream")
                    break
                }
                if lockDescriptor < 0, Self.holdsLock(fd, of: path) { holdLock(fd) } else { sysClose(fd) }
                continue
            }
            if frame.kind == .result {
                // The windows' layouts come along with the sessions.
                if let kept = frame.json["layouts"] as? [[String: Any]] {
                    lock.lock()
                    for entry in kept {
                        guard let client = entry["client"] as? String, !client.isEmpty, let text = entry["data"] as? String,
                              let data = Data(base64Encoded: text), data.count <= Self.maxLayoutBytes else { continue }
                        let local = entry["local"] as? Bool ?? false
                        layouts[Self.layoutKey(client, local: local)] =
                            Layout(client: client, local: local, data: data, at: entry["at"] as? Double ?? 0,
                                   revision: entry["revision"] as? String)
                    }
                    lock.unlock()
                    if let encoded = frame.json["workspaceViews"] as? String, let data = Data(base64Encoded: encoded),
                       let saved = try? JSONDecoder().decode([String: ViewRecord].self, from: data) { views = saved }
                    // Ours from now on (none: an earlier one's file mustn't stay).
                    writeLayouts()
                }
                break
            }
            guard frame.kind == .handoff else { continue }
            guard !old.hasBufferedBytes, old.send(.ack), let fd = old.receiveDescriptor() else {
                Self.log("takeover: lost the descriptor stream")
                break
            }
            // Its descriptor taken all the same: the old side waits for our
            // ack, and gives up on every session still to come without one.
            guard let (header, snapshot) = frame.headerAndBody else {
                Self.log("takeover: a session came without its header; ending it")
                close(fd)
                continue
            }
            do {
                let s = try DaemonSession(adopting: fd, header: header, snapshot: snapshot)
                register(s)
                s.start()
                adopted += 1
            } catch {
                Self.log("takeover: couldn't adopt a session: \(error)")
                close(fd)
            }
        }
        return (adopted, oldPID)
    }
}

// MARK: - A session

final class DaemonSession {
    let id: String
    let created: Double
    let command: String
    private let pty: PTY
    /// Replaced only by a window's `restore` (under `lock`).
    private var terminal: GhosttyTerminal
    private let queue: DispatchQueue
    /// Guards the terminal and the attached clients. Output is queued for
    /// the windows and parsed under it, so an attach sees a snapshot and
    /// then exactly the output after it. Nothing is written to a socket
    /// under it: each window's outbox has its own thread (Outbox).
    private let lock = NSLock()
    private var clients: [Outbox] = []
    /// The window whose replies reach the program: the last to attach or type.
    private var primary: Connection?
    private var size: GridSize
    private var scrollback: Int
    private var pendingPtyResize: DispatchWorkItem?
    private var compressor: IdleCompressor?
    var onEnd: ((DaemonSession) -> Void)?

    // Where its shell is, from OSC 133 (under `lock`): at its prompt, and
    // whether a line was submitted since (that prompt is about to go, so
    // `+wait --until prompt` waits for the next one).
    private var atPrompt = false
    private var submitted = false
    /// A prompt came during this parse: its waiters are told after it.
    private var promptReached = false
    /// When the running command started (OSC 133 C), for how long it took.
    private var commandStarted: Double?
    /// When output last came (uptime ns), for `+wait --until idle=MS`.
    private var lastOutput = DispatchTime.now().uptimeNanoseconds
    /// What the parser reported, published once the lock is released.
    private var pendingEvents: [(kind: String, fields: [String: Any])] = []
    private var idleTimer: DispatchSourceTimer?
    /// The last OSC 9;4 progress as the agents' rules read it, after "9;" (under `lock`).
    private var progressCode = ""
    /// Who's in front, and what an agent there is doing (AgentWatch).
    private var agentWatch: AgentWatch?
    /// The ports its programs listen on (PortWatch), and what it last found
    /// (under `lock`), for a window attaching.
    private var portWatch: PortWatch?
    private var lastPorts: SessionPorts?
    /// Who it last said is in front (under `lock`), for a window attaching.
    private var foregroundProgram: AgentWatch.Program?
    /// Takes this session's OSC 7577 reports (Program Resume), under its own
    /// id and token; nil when the feature is off for this session (no token
    /// is handed out and no report is read). Set once before any output is
    /// parsed, and handed on with the session through a takeover.
    private var recorder: ProgramResume.Recorder?

    init(request: CreateRequest) throws {
        id = request.id
        created = Date().timeIntervalSince1970
        command = request.arguments.joined(separator: " ")
        size = GridSize(cols: request.cols, rows: request.rows, widthPx: request.widthPx, heightPx: request.heightPx)
        scrollback = request.scrollback
        queue = DispatchQueue(label: "liberttyd.session", qos: .userInteractive)
        var t: GhosttyTerminal?
        guard ghostty_terminal_new(nil, &t, max(1, size.cols), max(1, size.rows)) == GHOSTTY_SUCCESS, let t else {
            throw DaemonError.terminal
        }
        terminal = t
        var environment = request.environment
        if request.inheritEnvironment == true {
            var base = ProcessInfo.processInfo.environment
            // Ours, not the session's.
            for key in ["PWD", "OLDPWD", "SHLVL", "_", "LIBERTTY_DAEMON_RESPONSIBLE", "LIBERTTY_RECOVERIES"] { base[key] = nil }
            environment = base.merging(request.environment) { $1 }
        }
        // A token of our own, never one this process happens to carry (that
        // would be the same in every pane): only when this session's creator
        // asked for it, which it does only with `program-resume` on.
        environment[ProgramResume.tokenVariable] = nil
        let token = request.programResume == true ? ProgramResume.newToken() : nil
        if let token { environment[ProgramResume.tokenVariable] = token }
        let directory = FileManager.default.fileExists(atPath: request.workingDirectory) ? request.workingDirectory
            : (ProcessInfo.processInfo.environment["HOME"] ?? "/")
        do {
            pty = try PTY(executable: request.executable, arguments: request.arguments,
                          environment: environment, workingDirectory: directory,
                          size: size, queue: queue)
        } catch {
            ghostty_terminal_free(t)  // (no deinit for an init that failed)
            throw error
        }
        if let token {
            recorder = ProgramResume.Recorder(session: request.id, root: pty.pid, token: token,
                                              path: environment["PATH"])
        }
        configure()
        DaemonServer.log("session \(id) started: \(command) (pid \(pty.pid))")
    }

    init(adopting fd: Int32, header: [String: Any], snapshot: Data) throws {
        id = header["id"] as? String ?? UUID().uuidString
        created = header["created"] as? Double ?? Date().timeIntervalSince1970
        command = header["command"] as? String ?? ""
        name = SessionInfo.cleanLabel(header["label"] as? String ?? "")
        let pid = pid_t(header["pid"] as? Int ?? 0)
        scrollback = header["scrollback"] as? Int ?? 10_000_000
        size = GridSize(cols: UInt16(header["cols"] as? Int ?? 80), rows: UInt16(header["rows"] as? Int ?? 24),
                        widthPx: UInt16(header["widthPx"] as? Int ?? 0), heightPx: UInt16(header["heightPx"] as? Int ?? 0))
        queue = DispatchQueue(label: "liberttyd.session", qos: .userInteractive)
        // A snapshot from an incompatible build only costs the screen contents.
        let made: GhosttyTerminal
        if let restored = Snapshots.decode(snapshot, trackContinuation: true) {
            made = restored
        } else {
            var t: GhosttyTerminal?
            guard ghostty_terminal_new(nil, &t, max(1, size.cols), max(1, size.rows)) == GHOSTTY_SUCCESS, let t else {
                throw DaemonError.terminal
            }
            made = t
        }
        terminal = made
        // From a guardian, its liberttyd gone: no screen came along.
        awaitingRestore = header["recovered"] as? Bool ?? false
        // The program was started by a liberttyd that is gone: was it given a
        // token? Only then are its reports read, and its records kept.
        if let token = header["resumeToken"] as? String, ProgramResume.validToken(token) {
            recorder = ProgramResume.Recorder(session: id, root: pid, token: token, path: header["resumePath"] as? String)
        }
        do {
            pty = try PTY(adopting: fd, pid: pid, queue: queue)
        } catch {
            ghostty_terminal_free(made)  // (no deinit for an init that failed)
            throw error
        }
        configure()
    }

    deinit {
        ghostty_terminal_free(terminal)
    }

    private func configure() {
        configureTerminal()
        agentWatch = AgentWatch(
            foreground: { [weak self] in
                guard let self else { return nil }
                return ForegroundProgram.process(master: self.pty.master, shell: self.pty.pid)
            },
            sight: { [weak self] in self?.sight() ?? .init(screen: "", title: "", progress: "") },
            publish: { [weak self] state, app in
                guard let self else { return }
                DaemonEvents.shared.publish("status", session: self.id, [
                    "state": state, "record": AgentWatch.record, "app": app, "message": "", "title": "", "source": "screen",
                ])
            },
            programChanged: { [weak self] program in self?.programChanged(program) })
        // Without a shell to look under there is nothing to find (a session
        // adopted without a pid): `ports` then says it can't tell.
        if pty.pid > 0 {
            portWatch = PortWatch(id: id, shell: pty.pid,
                                  busy: { [weak self] in
                                      guard let self else { return false }
                                      let pgid = libertty_pty_foreground_pgid(self.pty.master)
                                      return pgid > 0 && pgid != self.pty.pid
                                  },
                                  tell: { [weak self] ports in self?.portsChanged(ports) })
        }
        pty.onOutput = { [weak self] bytes in self?.output(bytes) }
        pty.onExit = { [weak self] status in self?.exited(status) }
        pty.onInputModeChange = { [weak self] mode in self?.inputModeChanged(mode) }
        // (Before the reading starts: output wakes it.)
        compressor = IdleCompressor(queue: queue) { [weak self] body in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            body(self.terminal)
        }
    }

    /// Its program's output flows from now on, and so can its end: once the
    /// server has it, `onEnd` set (a program that ends at once would end
    /// unheard otherwise, and stay listed for good), and a window that
    /// made it attached (it misses none of it).
    func start() {
        lock.lock()
        let waiting = awaitingRestore
        lock.unlock()
        if waiting {
            // Not for long without a window to give its screen back.
            queue.asyncAfter(deadline: .now() + Self.restoreWait) { [weak self] in self?.restore(nil, from: nil) }
        } else {
            // On `queue`, in step with a takeover's `release` (then it mustn't read).
            queue.async { [self] in pty.startReading() }
        }
    }

    /// The callbacks and settings our copy of the terminal needs (a new one too).
    private func configureTerminal() {
        let me = UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque())
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_USERDATA, me)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(daemonWritePty, to: UnsafeRawPointer.self))
        // What `+wait` and `+events` follow.
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT,
                                 unsafeBitCast(daemonSemanticPrompt, to: UnsafeRawPointer.self))
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_TITLE_CHANGED,
                                 unsafeBitCast(daemonTitleChanged, to: UnsafeRawPointer.self))
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_PWD_CHANGED,
                                 unsafeBitCast(daemonPwdChanged, to: UnsafeRawPointer.self))
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_BELL, unsafeBitCast(daemonBell, to: UnsafeRawPointer.self))
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_PROGRAM_STATUS,
                                 unsafeBitCast(daemonProgramStatus, to: UnsafeRawPointer.self))
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_PROGRESS_REPORT,
                                 unsafeBitCast(daemonProgressReport, to: UnsafeRawPointer.self))
        // CSI 14/16/18/19 t while no window is attached (mode 2048 reports on
        // resize then come from libghostty itself).
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SIZE,
                                 unsafeBitCast(daemonSizeReport, to: UnsafeRawPointer.self))
        TerminalDefaults.apply(to: terminal, scrollback: scrollback)
        KittyGraphics.enableForDaemon(on: terminal)
        // OSC 7577 arrives as an OSC libghostty-vt doesn't know. The cap is
        // the protocol's own (a longer sequence is ignored anyway), so
        // nothing is kept beyond what a report may be.
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_UNKNOWN_SEQUENCE,
                                 unsafeBitCast(daemonUnknownSequence, to: UnsafeRawPointer.self))
        var unknownMax = ProgramResume.maxSequenceBytes
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_UNKNOWN_MAX_BYTES, &unknownMax)
        // Snapshots must work mid-sequence: remember unfinished input.
        var continuation = 16 << 20
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES, &continuation)
    }

    // MARK: After a crash (DaemonGuardian)

    /// It came from a guardian, the liberttyd before us gone and its screen
    /// with it (under `lock`): the program's output waits in the pty until a
    /// window gives its copy back (`restore`), so the two go on from the same
    /// screen — `restoreWait` at most, or `attachWait` after a window
    /// attached (one that has no copy to give).
    private var awaitingRestore = false
    private static let restoreWait: TimeInterval = 5
    private static let attachWait: TimeInterval = 1.5

    /// A window's screen for ours (nil: none came; go on with an empty one).
    /// Every other window that can take one gets it too: they may have shown
    /// nothing (one opened since), or less.
    func restore(_ snapshot: Data?, from connection: Connection?) {
        lock.lock()
        guard awaitingRestore else { return lock.unlock() }
        awaitingRestore = false
        if let snapshot, let restored = Snapshots.decode(snapshot, trackContinuation: true) {
            ghostty_terminal_free(terminal)
            terminal = restored
            configureTerminal()
            let cw = UInt32(size.widthPx) / UInt32(max(1, size.cols))
            let ch = UInt32(size.heightPx) / UInt32(max(1, size.rows))
            _ = ghostty_terminal_resize(terminal, max(1, size.cols), max(1, size.rows), cw, ch)
            let screen = catchUpFrames()
            for c in clients where c.connection !== connection && c.takesSnapshots {
                for (kind, data) in screen { c.send(kind, data) }
            }
            DaemonServer.log("session \(id): a window gave back its screen")
        }
        lock.unlock()
        // On `queue`, in step with a takeover's `release` (then it mustn't read).
        queue.async { [self] in pty.startReading() }
    }

    /// What its guardian holds of it: the takeover header (no snapshot) and a
    /// copy of the pty master, close-on-exec (no shell may inherit it). Nil
    /// once it ended.
    func guardianCopy() -> ([String: Any], Int32)? {
        let fd = fcntl(pty.master, F_DUPFD_CLOEXEC, 0)
        guard fd >= 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard endStatus == nil else {
            sysClose(fd)
            return nil
        }
        return (handoffHeader(), fd)
    }

    /// What a new liberttyd needs besides the pty and a snapshot (under `lock`).
    private func handoffHeader() -> [String: Any] {
        var header: [String: Any] = [
            "id": id, "pid": Int(pty.pid), "created": created, "command": command, "scrollback": scrollback,
            "cols": Int(size.cols), "rows": Int(size.rows), "widthPx": Int(size.widthPx), "heightPx": Int(size.heightPx),
            "label": name,
        ]
        if awaitingRestore { header["recovered"] = true }
        if let recorder {
            header["resumeToken"] = recorder.token
            if let path = recorder.path { header["resumePath"] = path }
        }
        return header
    }

    // MARK: Output (queue)

    private func output(_ bytes: UnsafeBufferPointer<UInt8>) {
        lock.lock()
        // Windows first (they're waiting; a queue each, so none holds us
        // up), then our own copy.
        let raw = UnsafeRawBufferPointer(bytes)
        var lost = false
        for c in clients where !c.output(raw) { lost = true }
        // A window let go (too far behind to catch up): out of the list
        // now, so its replies stop counting and we answer for it if it was
        // the last one.
        if lost { forgetLost() }
        ghostty_terminal_vt_write(terminal, bytes.baseAddress, bytes.count)
        compressor?.wake()
        if pendingClear != nil { applyPendingClear() }
        if pendingResetModes { applyPendingResetModes() }
        lastOutput = DispatchTime.now().uptimeNanoseconds
        let reached = promptReached ? takeWaiters { $0.until == .prompt } : []
        promptReached = false
        let events = pendingEvents
        pendingEvents = []
        lock.unlock()
        // Unlocked: a waiter or a listener that doesn't read holds up only itself.
        for w in reached { w.connection.send(.result, json: ["ok": true, "reached": "prompt"]) }
        var ranACommand = false
        for e in events {
            DaemonEvents.shared.publish(e.kind, session: id, e.fields)
            if e.kind == "command-started" || e.kind == "command-finished" { ranACommand = true }
        }
        agentWatch?.poke()
        // Only a flag unless the watch had gone to sleep; a command's start
        // or end is when a server comes or goes, so it looks soon after one.
        portWatch?.noteOutput()
        if ranACommand { portWatch?.commandBoundary() }
    }

    // MARK: The program in front (AgentWatch)

    /// What an agent's rules read: the screen's rows as shown (no trailing
    /// empty ones), the title, the progress.
    private func sight() -> AgentWatch.Sight {
        lock.lock()
        defer { lock.unlock() }
        var rows = Snapshots.text(terminal, scrollback: false, format: .plain, unwrap: false)
            .split(separator: "\n", omittingEmptySubsequences: false)
        while rows.last?.isEmpty == true { rows.removeLast() }
        var t = GhosttyString()
        let title = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_TITLE, &t) == GHOSTTY_SUCCESS ? String(borrowed: t) : ""
        return .init(screen: rows.isEmpty ? "" : rows.joined(separator: "\n") + "\n", title: title, progress: progressCode)
    }

    /// The windows hear who's in front (a remote host's tabs show its
    /// agent so), and so does `+events`.
    private func programChanged(_ program: AgentWatch.Program?) {
        let json = program?.json ?? ["name": ""]
        let frame = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        lock.lock()
        foregroundProgram = program
        for c in clients { c.send(.foreground, frame) }
        lock.unlock()
        DaemonEvents.shared.publish("program", session: id, ["name": program?.name ?? "", "agent": program?.agent ?? ""])
    }

    fileprivate func progressReported(_ code: String) {
        progressChanged(code)
        progressCode = code
    }

    // MARK: The ports its programs listen on (PortWatch)

    /// What a scan found changed: the windows showing it hear (the
    /// inspector lists them), and so does `+events --filter ports`.
    private func portsChanged(_ ports: SessionPorts) {
        let frame = (try? JSONEncoder().encode(ports)) ?? Data()
        lock.lock()
        lastPorts = ports
        for c in clients { c.send(.ports, frame) }
        lock.unlock()
        DaemonEvents.shared.publish("ports", session: id, ["ports": ports.ports.map(\.json), "partial": ports.partial])
    }

    /// Scanned now, for `+ports`.
    func ports() -> SessionPorts { portWatch?.look() ?? SessionPorts(id: id, ports: [], partial: true) }

    /// A window attached: look again soon.
    func lookForPorts() { portWatch?.lookSoon() }

    // MARK: What the shell reports (vt_write, under `lock`)

    fileprivate func semanticPrompt(_ event: GhosttyTerminalSemanticPrompt) {
        switch event.kind {
        case GHOSTTY_SEMANTIC_PROMPT_PROMPT_START where event.prompt_kind == GHOSTTY_SEMANTIC_PROMPT_PROMPT_PRIMARY,
             GHOSTTY_SEMANTIC_PROMPT_INPUT_START:
            // (fish reports only the prompt's start; zsh and bash also when
            // input starts: either means the shell is waiting.)
            if !atPrompt { pendingEvents.append(("prompt", [:])) }
            if !atPrompt { agentWatch?.atPrompt() }
            atPrompt = true
            submitted = false
            promptReached = true
        case GHOSTTY_SEMANTIC_PROMPT_OUTPUT_START:
            atPrompt = false
            commandStarted = Date().timeIntervalSince1970
            pendingEvents.append(("command-started", ["command": String(borrowed: event.command)]))
        case GHOSTTY_SEMANTIC_PROMPT_COMMAND_END:
            // Shells report an end at every prompt, a command or not.
            guard let started = commandStarted else { break }
            commandStarted = nil
            pendingEvents.append(("command-finished", [
                "exit": event.has_exit_code ? Int(event.exit_code) as Any : jsonNull,
                "milliseconds": Int(((Date().timeIntervalSince1970 - started) * 1000).rounded()),
            ]))
        default:
            break
        }
    }

    fileprivate func titleChanged() {
        var s = GhosttyString()
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_TITLE, &s) == GHOSTTY_SUCCESS else { return }
        pendingEvents.append(("title", ["title": String(borrowed: s)]))
    }

    fileprivate func pwdChanged() {
        var s = GhosttyString()
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_PWD, &s) == GHOSTTY_SUCCESS else { return }
        let raw = String(borrowed: s)
        pendingEvents.append(("directory", ["directory": SessionInfo.directory(fromPwd: raw) ?? raw]))
    }

    fileprivate func rang() { pendingEvents.append(("bell", [:])) }

    /// A program's report of what it does (OSC 7501): `status` events, which
    /// `+events --for blocked,…` follows.
    fileprivate func programStatus(_ fields: [String: Any]) {
        pendingEvents.append(("status", fields))
        agentWatch?.programReported(record: fields["record"] as? String ?? "", app: fields["app"] as? String ?? "",
                                    state: fields["state"] as? String ?? "")
    }

    /// OSC 9;4 said something new (called from vt_write, the session's lock
    /// held): `code` is "4;STATE[;PERCENT]", "" once the program takes its
    /// progress away. Windows read it with the screen; `+events` hears it.
    fileprivate func progressChanged(_ code: String) {
        guard code != progressCode else { return }
        pendingEvents.append(("progress", ["code": code]))
    }

    /// Under `lock`: drop the windows whose outboxes hung up.
    private func forgetLost() {
        clients.removeAll { $0.isGone }
        if let p = primary, !clients.contains(where: { $0.connection === p }) { primary = clients.last?.connection }
    }

    /// What `libertty +wait` waits for: the program to end (told its exit
    /// status), the shell back at its prompt, or the output quiet so long.
    enum Until: Equatable {
        case exit
        case prompt
        case idle(nanoseconds: UInt64)
    }

    private struct Waiter {
        let connection: Connection
        let until: Until
        /// When it began (uptime ns): quiet only counts from then.
        let since: UInt64
    }
    private var waiters: [Waiter] = []
    /// Once the program has ended: its exit code (as `$?` shows it), and the
    /// raw status windows are told. A waiter or a window that comes between
    /// the end and the session leaving the list is told at once.
    private var endCode: Int32?
    private var endStatus: Int32?

    func addWaiter(_ connection: Connection, until: Until = .exit) {
        lock.lock()
        if let code = endCode {
            lock.unlock()
            connection.send(.result, json: ["ok": true, "status": Int(code)])
            return
        }
        // Already there: at a prompt nothing was submitted to since.
        if until == .prompt, atPrompt, !submitted {
            lock.unlock()
            connection.send(.result, json: ["ok": true, "reached": "prompt"])
            return
        }
        waiters.append(Waiter(connection: connection, until: until, since: DispatchTime.now().uptimeNanoseconds))
        if case .idle = until { startIdleTimer() }
        lock.unlock()
    }

    /// Its asker gave up (`--timeout`, or it was interrupted).
    func dropWaiters(_ connection: Connection) {
        lock.withLock { waiters.removeAll { $0.connection === connection } }
    }

    /// Under `lock`: the waiters that `done` says are done, out of the list.
    private func takeWaiters(where done: (Waiter) -> Bool) -> [Waiter] {
        let taken = waiters.filter(done)
        if !taken.isEmpty { waiters.removeAll(where: done) }
        return taken
    }

    /// Under `lock`. Checked often while anyone waits for quiet output;
    /// stopped when nobody does.
    private func startIdleTimer() {
        guard idleTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(20), leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.checkIdle() }
        idleTimer = timer
        timer.resume()
    }

    private func checkIdle() {
        lock.lock()
        let now = DispatchTime.now().uptimeNanoseconds
        let quiet = takeWaiters { w in
            guard case .idle(let wanted) = w.until else { return false }
            return now - max(lastOutput, w.since) >= wanted
        }
        if !waiters.contains(where: { if case .idle = $0.until { true } else { false } }) {
            idleTimer?.cancel()
            idleTimer = nil
        }
        lock.unlock()
        for w in quiet { w.connection.send(.result, json: ["ok": true, "reached": "idle"]) }
    }

    // MARK: Program resume (OSC 7577)

    /// Called from vt_write with `lock` held: the recorder decides nothing
    /// here (it reads the process table and its file on its own queue).
    fileprivate func unknownSequence(_ content: String, truncated: Bool) {
        recorder?.received(content, truncated: truncated)
    }

    /// The program is being ended on purpose (a pane closed, liberttyd told
    /// to stop): its records go with it. Ending any other way — the program
    /// exits by itself — leaves them for a pane that might come back to a
    /// session with no program.
    fileprivate func endingOnPurpose() { recorder?.end() }

    private func exited(_ status: Int32) {
        compressor?.stop()
        agentWatch?.end()
        portWatch?.stop()
        // The shell's exit code, as `$?` would show it (128 + signal if killed).
        let code = PTY.exitCode(fromWaitStatus: status)
        lock.lock()
        endCode = code
        endStatus = status
        // A window that fell behind first gets where the session ended up.
        let behind = clients.filter(\.isBehind)
        if !behind.isEmpty {
            let frames = catchUpFrames()
            behind.forEach { $0.caughtUp(frames) }
        }
        let exitedFrame = (try? JSONSerialization.data(withJSONObject: ["status": Int(status)])) ?? Data()
        for c in clients {
            c.send(.exited, exitedFrame)
            c.finish()
        }
        let waiting = waiters
        waiters = []
        idleTimer?.cancel()
        idleTimer = nil
        clients = []
        primary = nil
        lock.unlock()
        // Unlocked: a waiter that doesn't read holds up only itself. One
        // waiting for a prompt or for quiet learns the program ended instead.
        for w in waiting {
            var reply: [String: Any] = ["ok": true, "status": Int(code)]
            if w.until != .exit { reply["ended"] = true }
            w.connection.send(.result, json: reply)
        }
        DaemonEvents.shared.publish("session-ended", session: id, ["status": Int(code)])
        recorder?.end()
        DaemonServer.log("session \(id) ended (status \(status))")
        onEnd?(self)
    }

    /// Called from vt_write with `lock` held.
    fileprivate func terminalWantsToReply(_ data: UnsafePointer<UInt8>, _ len: Int) {
        // An attached window answers for itself; we stand in when there's
        // none — or when the one whose answers count is skipping output
        // (Outbox): it never sees the question, and a program waiting for
        // the answer would hang.
        if let p = primary, let window = clients.first(where: { $0.connection === p }), !window.isBehind { return }
        if primary == nil, !clients.isEmpty { return }
        pty.writeReply(Data(bytes: data, count: len))
    }

    /// A size report (CSI 14/16/18/19 t, mode 2048), answered through
    /// `terminalWantsToReply` so an attached window's copy answers instead.
    fileprivate func sizeReport(_ out: UnsafeMutablePointer<GhosttySizeReportSize>) -> Bool {
        TerminalDefaults.sizeReport(terminal, out)
    }

    // MARK: Clients (connection threads)

    /// `catchUp`: the window can take a snapshot mid-stream if it falls too
    /// far behind (Outbox).
    func attach(_ connection: Connection, sendSnapshot: Bool, catchUp: Bool) {
        lock.lock()
        defer { lock.unlock() }
        let outbox = Outbox(connection, catchUp: catchUp, session: self)
        var header: [String: Any] = ["id": id, "pid": Int(pty.pid), "cols": Int(size.cols), "rows": Int(size.rows)]
        if !name.isEmpty { header["label"] = name }
        if let mode = inputMode {
            header["echo"] = mode.echo
            header["canonical"] = mode.canonical
        }
        if let program = foregroundProgram { header["program"] = program.json }
        // It watches agents' screens itself: the window needn't tell it what it reads (`report`).
        header["agentScreen"] = true
        // And tells every window the program's size as it changes (`ptySize`).
        header["sizes"] = true
        if let recorder {
            // A window showing this session records what it sees as well,
            // with the token and PATH the session's programs were started
            // with. (A window on another machine gets the header too and
            // lets the token go.)
            header["resumeToken"] = recorder.token
            if let path = recorder.path { header["resumePath"] = path }
        }
        if awaitingRestore {
            // Our screen went in a crash: a window that kept its copy gives it
            // back; one that has none doesn't keep the program waiting long.
            header["recovered"] = true
            outbox.send(.attached, Connection.headed(header, body: UnsafeRawBufferPointer(start: nil, count: 0)))
            queue.asyncAfter(deadline: .now() + Self.attachWait) { [weak self] in self?.restore(nil, from: nil) }
        } else if sendSnapshot, let snapshot = Snapshots.encode(terminal, fitting: Snapshots.maxBytes) {
            header["snapshot"] = true
            outbox.send(.attached, snapshot.withUnsafeBytes { Connection.headed(header, body: $0) })
        } else {
            outbox.send(.attached, Connection.headed(header, body: UnsafeRawBufferPointer(start: nil, count: 0)))
        }
        if let status = endStatus {
            // It ended a moment ago (the session is about to leave the
            // list): the window sees where it ended, then that it did.
            let exited = (try? JSONSerialization.data(withJSONObject: ["status": Int(status)])) ?? Data()
            outbox.send(.exited, exited)
            outbox.finish()
            outbox.start()
            return
        }
        // What its programs listen on, as the last scan found it: the
        // window's inspector has it before the next scan comes.
        if let ports = lastPorts, !ports.ports.isEmpty, let frame = try? JSONEncoder().encode(ports) {
            outbox.send(.ports, frame)
        }
        clients.append(outbox)
        primary = connection
        outbox.start()
    }

    /// A window that fell behind has written all it had: the session as it
    /// is now, in place of the output it skipped (its outbox's thread).
    func catchUp(_ outbox: Outbox) {
        lock.lock()
        defer { lock.unlock() }
        guard clients.contains(where: { $0 === outbox }) else { return }
        let frames = catchUpFrames()
        outbox.caughtUp(frames)
        catchUps += 1
        DaemonServer.log("session \(id): a window fell \(Outbox.budget >> 20) MB behind; caught it up "
            + "(\(frames.first?.1.count ?? 0) bytes, \(catchUps) so far)")
    }

    /// How many times a window was caught up, for the log.
    private var catchUps = 0

    /// Our state for a window catching up: a snapshot, its kitty images
    /// included (as many as fit in the frame; under `lock`).
    private func catchUpFrames() -> [(Wire.Kind, Data)] {
        guard let snapshot = Snapshots.encode(terminal, fitting: Snapshots.maxBytes) else { return [] }
        return [(.snapshot, snapshot)]
    }

    func detach(_ connection: Connection) {
        lock.lock()
        defer { lock.unlock() }
        letGo(connection)
    }

    /// Under `lock`: the window on `connection` is no longer one of ours.
    private func letGo(_ connection: Connection) {
        if let i = clients.firstIndex(where: { $0.connection === connection }) { clients.remove(at: i).hangUp() }
        // Repaired either way: the window may have left the list already.
        if primary === connection { primary = clients.last?.connection }
        sizerLeft(connection)
    }

    /// A window's outbox stopped: it hung up, or was let go (its thread).
    func forget(_ outbox: Outbox) {
        lock.lock()
        defer { lock.unlock() }
        clients.removeAll { $0 === outbox }
        if primary === outbox.connection { primary = clients.last?.connection }
        sizerLeft(outbox.connection)
    }

    func write(_ data: Data, from connection: Connection?) {
        // A line submitted at the prompt: that prompt is about to go.
        let submits = data.contains(0x0D) || data.contains(0x0A)
        if connection != nil || submits {
            lock.lock()
            // Input still buffered from a window already let go must not
            // make it the one whose replies count.
            if let connection, clients.contains(where: { $0.connection === connection }) { primary = connection }
            if submits { submitted = true }
            lock.unlock()
        }
        pty.write(data)
    }

    /// ⌘K, asked for by a window. Computed from our copy (the authority:
    /// windows may lag behind the output) and applied between two complete
    /// escape sequences, then sent to every window as output, so all copies
    /// clear at the same point. Ghostty's semantics: at a prompt, screen and
    /// scrollback, then a form feed for the shell to redraw; while a program
    /// runs, the scrollback and the lines above the cursor.
    func requestClear(atPrompt: Bool) {
        lock.lock()
        defer { lock.unlock() }
        pendingClear = atPrompt
        applyPendingClear()
    }

    /// A window's `reset_input_modes`: a program that crashed or was killed
    /// left the mouse, focus or paste modes on (or kitty's keyboard flags).
    /// Our copy of the terminal has them too — its answers to queries and
    /// its `+send-key` encoding go by them — so they go here as well. The
    /// screen and the scrollback stay.
    func requestResetModes() {
        lock.lock()
        defer { lock.unlock() }
        pendingResetModes = true
        applyPendingResetModes()
    }

    /// Set while a reset waits for the parser to be between sequences (under `lock`).
    private var pendingResetModes = false

    /// Under `lock`.
    private func applyPendingResetModes() {
        guard pendingResetModes else { return }
        var ground = true
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_VT_GROUND, &ground)
        guard ground else { return }  // after the next output
        pendingResetModes = false
        // As the program would have sent it: every window showing this
        // session parses the same bytes and clears its copy of the modes too.
        let bytes = TerminalDefaults.programInputModesResetSequence
        var lost = false
        bytes.withUnsafeBytes { raw in
            for c in clients where !c.output(raw) { lost = true }
        }
        if lost { forgetLost() }
        ghostty_terminal_vt_write(terminal, bytes, bytes.count)
    }

    /// Set when a clear waits for the parser to be between sequences (under `lock`).
    private var pendingClear: Bool?

    /// Under `lock`.
    private func applyPendingClear() {
        guard let atPrompt = pendingClear else { return }
        var ground = true
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_VT_GROUND, &ground)
        guard ground else { return }  // after the next output
        pendingClear = nil
        var screen = GHOSTTY_TERMINAL_SCREEN_PRIMARY
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen)
        guard screen == GHOSTTY_TERMINAL_SCREEN_PRIMARY else { return }  // full-screen programs keep theirs
        var x: UInt16 = 0, y: UInt16 = 0
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_X, &x)
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &y)
        var sequence = "\u{1b}[3J"
        if atPrompt {
            // Erased first, the scrollback after: at a prompt, an erase of the
            // whole screen moves it into the scrollback (libghostty's ^L
            // heuristic), which would then keep the last screenful.
            sequence = "\u{1b}[H\u{1b}[2J\u{1b}[3J"
        } else if y > 0 {
            // Erase from the top through the row above the cursor, then put it back.
            sequence += "\u{1b}[\(y);\(size.cols)H\u{1b}[1J\u{1b}[\(y + 1);\(x + 1)H"
        }
        let bytes = Array(sequence.utf8)
        var lost = false
        bytes.withUnsafeBytes { raw in
            for c in clients where !c.output(raw) { lost = true }
        }
        if lost { forgetLost() }
        ghostty_terminal_vt_write(terminal, bytes, bytes.count)
        if atPrompt { pty.write(Data([0x0C])) }
    }

    func reply(_ data: Data, from connection: Connection) {
        lock.lock()
        let isPrimary = primary === connection
        lock.unlock()
        if isPrimary { pty.writeReply(data) }
    }

    func resize(_ newSize: GridSize, from connection: Connection) {
        lock.lock()
        let key = ObjectIdentifier(connection)
        clientSizes.removeAll { $0.connection == key }
        clientSizes.append((key, newSize))
        lock.unlock()
        apply(newSize)
    }

    /// Each window's last size, the latest last (under `lock`): when the
    /// window that sized the program goes, the one sized before it takes
    /// over (tmux does the same), so a pane still showing it fits again.
    private var clientSizes: [(connection: ObjectIdentifier, size: GridSize)] = []

    /// A window went (under `lock`): if it was the one whose size the
    /// program has, the program takes the size of the latest still here.
    private func sizerLeft(_ connection: Connection) {
        let key = ObjectIdentifier(connection)
        let wasLatest = clientSizes.last?.connection == key
        clientSizes.removeAll { $0.connection == key }
        guard wasLatest, let next = clientSizes.last?.size, next != size else { return }
        queue.async { [weak self] in self?.apply(next) }
    }

    private func apply(_ newSize: GridSize) {
        lock.lock()
        size = newSize
        // Every window hears the size the program has now: one whose pane is
        // another says so ("Sized by another window") and can take it back.
        let sized = (try? JSONSerialization.data(withJSONObject: ["cols": Int(newSize.cols), "rows": Int(newSize.rows)])) ?? Data()
        for c in clients { c.send(.ptySize, sized) }
        let cw = UInt32(newSize.widthPx) / UInt32(max(1, newSize.cols))
        let ch = UInt32(newSize.heightPx) / UInt32(max(1, newSize.rows))
        _ = ghostty_terminal_resize(terminal, max(1, newSize.cols), max(1, newSize.rows), cw, ch)
        // Once the size settles, put every window back in step with us
        // (see resyncScreen).
        resync?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.resyncScreen() }
        resync = work
        queue.asyncAfter(deadline: .now() + Self.resyncDelay, execute: work)
        // The program's and the guardian's too, still under the lock: two
        // windows resizing at once mustn't leave the program at one size and
        // our copy at the other. (An ioctl and a message queued: neither waits.)
        pty.resize(newSize)
        GuardianLink.shared.update(id, ["cols": Int(newSize.cols), "rows": Int(newSize.rows),
                                        "widthPx": Int(newSize.widthPx), "heightPx": Int(newSize.heightPx)])
        lock.unlock()
    }

    /// How long after the last resize the screen is sent again (GoRex's
    /// value; long enough for a burst of resizes to coalesce).
    private static let resyncDelay: TimeInterval = 0.15

    /// Set under `lock`; fires on `queue` once a resize settles.
    private var resync: DispatchWorkItem?

    /// A window resized its own copy at its own moment, while the program's
    /// output — drawn for the old size — was on its way to it: what it
    /// painted can land in a screen of another size than we parsed it in,
    /// and the copies drift apart. Full-screen programs repaint only what
    /// they think changed, so the drift stays. Once a resize settles, send
    /// every window our screen, painted over theirs cleared. A shell
    /// reflows the same on both sides and needs nothing (GoRex's fix).
    private func resyncScreen() {
        lock.lock()
        defer { lock.unlock() }
        guard !clients.isEmpty else { return }
        var screen = GHOSTTY_TERMINAL_SCREEN_PRIMARY
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen)
        guard screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE else { return }
        // Painted as VT, which every window parses as output (a binary
        // snapshot here would be printed as text).
        var repaint = Data("\u{1b}[?1049h\u{1b}[H\u{1b}[2J".utf8)
        repaint.append(Snapshots.screenVT(terminal))
        var lost = false
        repaint.withUnsafeBytes { raw in
            for c in clients where !c.output(raw) { lost = true }
        }
        if lost { forgetLost() }
    }

    func setScrollback(_ limit: Int) {
        lock.lock()
        scrollback = limit
        TerminalDefaults.setScrollback(terminal, limit)
        lock.unlock()
    }

    /// End the program on purpose (a pane closed, liberttyd is stopping).
    func terminate() {
        endingOnPurpose()
        pty.terminate()
    }

    func closeIfUnattached() {
        lock.withLock {
            if clients.isEmpty { terminate() }
        }
    }

    /// A window closed its pane: end the program, or with other windows still
    /// showing it (mirrors), just let this one go. Decided and done in one
    /// go: two mirrors closing at once mustn't each see the other and both
    /// let go, leaving the program running with no window.
    func close(from connection: Connection) {
        lock.lock()
        let others = clients.contains { $0.connection !== connection }
        if others { letGo(connection) } else { terminate() }
        lock.unlock()
        if others { connection.close() }
    }

    // MARK: Inspection

    func info() -> SessionInfo {
        lock.lock()
        defer { lock.unlock() }
        var s = GhosttyString()
        let title = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_TITLE, &s) == GHOSTTY_SUCCESS ? String(borrowed: s) : ""
        var p = GhosttyString()
        let pwd = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_PWD, &p) == GHOSTTY_SUCCESS ? String(borrowed: p) : ""
        return SessionInfo(id: id, pid: pty.pid, title: title, workingDirectory: pwd,
                           cols: size.cols, rows: size.rows, clients: clients.count, created: created, command: command,
                           label: name.isEmpty ? nil : name)
    }

    // MARK: Keys (`libertty +send-key`)

    /// Press `keys`, each encoded for the terminal's modes at that moment (a
    /// program may change them in between: not here, they go at once). None
    /// go if one of them sends nothing to this program (`super+x` without the
    /// kitty keyboard protocol): its index, else nil.
    func press(_ keys: [KeySpec]) -> Int? {
        var encoder: GhosttyKeyEncoder?, event: GhosttyKeyEvent?
        guard ghostty_key_encoder_new(nil, &encoder) == GHOSTTY_SUCCESS, let encoder else { return 0 }
        defer { ghostty_key_encoder_free(encoder) }
        guard ghostty_key_event_new(nil, &event) == GHOSTTY_SUCCESS, let event else { return 0 }
        defer { ghostty_key_event_free(event) }
        lock.lock()
        let encoded = keys.map { $0.encode(for: terminal, with: encoder, event: event) }
        lock.unlock()
        if let silent = encoded.firstIndex(where: \.isEmpty) { return silent }
        write(Data(encoded.flatMap { $0 }), from: nil)
        return nil
    }

    // MARK: Its input mode

    /// As last seen (`PTY.onInputModeChange`); under `lock`.
    private var inputMode: InputMode?

    /// The windows hear (a program reading a password shows on its tab), and so does `+events`.
    private func inputModeChanged(_ mode: InputMode) {
        lock.lock()
        inputMode = mode
        let frame = (try? JSONSerialization.data(withJSONObject: ["echo": mode.echo, "canonical": mode.canonical])) ?? Data()
        for c in clients { c.send(.inputMode, frame) }
        lock.unlock()
        DaemonEvents.shared.publish("input-mode", session: id, ["echo": mode.echo, "canonical": mode.canonical])
    }

    // MARK: Its name

    /// What `+rename-session` named it ("" for nothing); under `lock`.
    private var name = ""

    var label: String {
        lock.lock()
        defer { lock.unlock() }
        return name
    }

    /// Name it: the windows showing it hear (they name its tab after it),
    /// and so does `+events`.
    func rename(_ label: String) {
        let clean = SessionInfo.cleanLabel(label)
        lock.lock()
        guard clean != name else { return lock.unlock() }
        name = clean
        let frame = (try? JSONSerialization.data(withJSONObject: ["label": clean])) ?? Data()
        for c in clients { c.send(.label, frame) }
        lock.unlock()
        GuardianLink.shared.update(id, ["label": clean])
        DaemonEvents.shared.publish("label", session: id, ["label": clean])
    }

    func capture(scrollback: Bool, format: Snapshots.TextFormat = .plain,
                 unwrap: Bool = true, trim: Bool = true) -> String {
        lock.lock()
        defer { lock.unlock() }
        return Snapshots.text(terminal, scrollback: scrollback, format: format, unwrap: unwrap, trim: trim)
    }

    // MARK: Takeover

    /// Stop, and give out what a new liberttyd needs to continue: the pty master,
    /// a header and a snapshot. Nil if the program already ended.
    func release() -> (Int32, [String: Any], Data)? {
        // The newer liberttyd watches it from here on; a scan under way is
        // done before the pty goes (it asks the pty what's in front).
        portWatch?.stop()
        guard let fd = pty.release() else { return nil }
        lock.lock()
        defer { lock.unlock() }
        clients.forEach { $0.hangUp() }  // they redial the new liberttyd
        clients = []
        primary = nil
        // One that fits in the handoff frame: a frame too big to send would
        // end the takeover, and every session with it.
        let snapshot = Snapshots.encode(terminal, fitting: Snapshots.maxBytes) ?? Data()
        // Still waiting for a window's screen: the new one waits instead.
        let header = handoffHeader()
        awaitingRestore = false
        return (fd, header, snapshot)
    }
}

enum DaemonError: Error { case terminal }

private func daemonSession(_ userdata: UnsafeMutableRawPointer?) -> DaemonSession? {
    userdata.map { Unmanaged<DaemonSession>.fromOpaque($0).takeUnretainedValue() }
}

private let daemonSemanticPrompt: GhosttyTerminalSemanticPromptFn = { _, userdata, event in
    guard let event = event?.pointee else { return }
    daemonSession(userdata)?.semanticPrompt(event)
}
private let daemonTitleChanged: GhosttyTerminalTitleChangedFn = { _, userdata in daemonSession(userdata)?.titleChanged() }
private let daemonPwdChanged: GhosttyTerminalPwdChangedFn = { _, userdata in daemonSession(userdata)?.pwdChanged() }
private let daemonBell: GhosttyTerminalBellFn = { _, userdata in daemonSession(userdata)?.rang() }

private let daemonProgramStatus: GhosttyTerminalProgramStatusFn = { _, userdata, report in
    guard let report = report?.pointee, let s = daemonSession(userdata) else { return }
    let state = switch report.state {
    case GHOSTTY_PROGRAM_STATUS_STATE_CLEAR: "clear"
    case GHOSTTY_PROGRAM_STATUS_STATE_WORKING: "working"
    case GHOSTTY_PROGRAM_STATUS_STATE_DONE: "done"
    case GHOSTTY_PROGRAM_STATUS_STATE_BLOCKED: "blocked"
    case GHOSTTY_PROGRAM_STATUS_STATE_ERROR: "error"
    default: "idle"
    }
    let kind = switch report.kind {
    case GHOSTTY_PROGRAM_STATUS_KIND_PERMISSION: "permission"
    case GHOSTTY_PROGRAM_STATUS_KIND_QUESTION: "question"
    case GHOSTTY_PROGRAM_STATUS_KIND_AUTH: "auth"
    default: ""
    }
    // Strings are only valid during this call: copied now.
    var fields: [String: Any] = ["state": state, "record": String(borrowed: report.id), "app": String(borrowed: report.app),
                                 "message": String(borrowed: report.message), "title": String(borrowed: report.title)]
    if !kind.isEmpty { fields["kind"] = kind }
    if report.progress >= 0 { fields["progress"] = Int(report.progress) }
    s.programStatus(fields)
}

/// OSC 9;4, as the agents' rules read it: "4;STATE[;PERCENT]" ("" once removed).
private let daemonProgressReport: GhosttyTerminalProgressReportFn = { _, userdata, report in
    guard let report = report?.pointee, let s = daemonSession(userdata) else { return }
    let state: Int? = switch report.state {
    case GHOSTTY_TERMINAL_PROGRESS_STATE_SET: 1
    case GHOSTTY_TERMINAL_PROGRESS_STATE_ERROR: 2
    case GHOSTTY_TERMINAL_PROGRESS_STATE_INDETERMINATE: 3
    case GHOSTTY_TERMINAL_PROGRESS_STATE_PAUSE: 4
    default: nil
    }
    guard let state else { return s.progressReported("") }
    let percent = state == 1 ? max(0, Int(report.progress)) : (report.progress >= 0 && state != 3 ? Int(report.progress) : nil)
    s.progressReported(percent.map { "4;\(state);\(min(100, $0))" } ?? "4;\(state)")
}

/// An OSC libghostty-vt doesn't implement (called from vt_write, the
/// session's lock held): OSC 7577, or nothing.
private let daemonUnknownSequence: GhosttyTerminalUnknownSequenceFn = { _, userdata, sequence in
    guard let sequence = sequence?.pointee, sequence.tag == GHOSTTY_TERMINAL_UNKNOWN_SEQUENCE_OSC,
          let s = daemonSession(userdata) else { return }
    // (Borrowed for this call only: copied.)
    s.unknownSequence(String(borrowed: sequence.value.osc.content), truncated: sequence.value.osc.truncated)
}

private let daemonWritePty: GhosttyTerminalWritePtyFn = { _, userdata, data, len in
    guard let userdata, let data, len > 0 else { return }
    Unmanaged<DaemonSession>.fromOpaque(userdata).takeUnretainedValue().terminalWantsToReply(data, len)
}

/// CSI 14/16/18/19 t and mode 2048: the session answers them itself only when
/// no window does (see `terminalWantsToReply`), with the geometry its program
/// has — the last window to resize left it.
private let daemonSizeReport: GhosttyTerminalSizeFn = { _, userdata, out in
    guard let out, let s = daemonSession(userdata) else { return false }
    return s.sizeReport(out)
}

// MARK: - Shared terminal helpers

/// Options that change how output parses, so the app's replica and liberttyd's
/// copy must agree on them.
public enum TerminalDefaults {
    public static func apply(to terminal: GhosttyTerminal, scrollback: Int) {
        // Mode 2027 on by default (as Ghostty does): width comes from whole
        // grapheme clusters, so 👍🏽, 👨‍👩‍👧 and 🇨🇳 occupy one wide cell each
        // instead of one cell per codepoint.
        var graphemes = GhosttyTerminalModeConfig(mode: ghostty_mode_new(2027, false), value: true)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, &graphemes)
        setScrollback(terminal, scrollback)
    }

    /// `scrollback-limit`, as Ghostty means it: bytes. A byte cap prunes
    /// whole pages cheaply; libghostty's line cap scans and halves scrolling
    /// throughput (52 vs 105 MB/s measured), so small values (written as
    /// lines, Libertty's old meaning) become roughly as many bytes.
    /// libghostty-vt's own default is 10 000 bytes: about one page.
    public static func setScrollback(_ terminal: GhosttyTerminal, _ limit: Int) {
        var bytes = limit < 100_000 ? limit * 1_000 : limit
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &bytes)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, nil)
    }

    /// What a size report says of `terminal` (CSI 14/16/18/19 t, mode 2048):
    /// the grid as it is, and a cell's pixels from the total the terminal was
    /// last resized with (libghostty keeps cols × cell). Zero pixels until a
    /// resize brings them; the grid alone still answers 18 t and 19 t.
    public static func sizeReport(_ terminal: GhosttyTerminal, _ out: UnsafeMutablePointer<GhosttySizeReportSize>) -> Bool {
        var cols: UInt16 = 0, rows: UInt16 = 0
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_COLS, &cols) == GHOSTTY_SUCCESS,
              ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ROWS, &rows) == GHOSTTY_SUCCESS,
              cols > 0, rows > 0 else { return false }
        var width: UInt32 = 0, height: UInt32 = 0
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_WIDTH_PX, &width)
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_HEIGHT_PX, &height)
        out.pointee.columns = cols
        out.pointee.rows = rows
        out.pointee.cell_width = width / UInt32(cols)
        out.pointee.cell_height = height / UInt32(rows)
        return true
    }

    /// The modes a program turns on to read the mouse and the keyboard its
    /// own way: the four mouse reporting modes, focus reporting and
    /// bracketed paste. A program that ends properly turns them off; one
    /// that is killed or crashes leaves them on, and `reset_input_modes`
    /// turns them off (`clearProgramInputModes`).
    public static let programInputModes: [UInt16] = [9, 1000, 1002, 1003, 1004, 2004]

    /// The sequence that sets the kitty keyboard flags to `flags`: all of
    /// them, to these (CSI = flags ; 1 u).
    public static func kittyKeyboardSequence(_ flags: UInt8) -> [UInt8] { Array("\u{1b}[=\(flags);1u".utf8) }

    /// The bytes a program would send to turn the modes off, show the
    /// cursor and clear the kitty keyboard flags: liberttyd forwards them to
    /// every window showing the session, so each terminal parses the reset
    /// rather than being told about it.
    public static var programInputModesResetSequence: [UInt8] {
        var sequence = ""
        for number in programInputModes { sequence += "\u{1b}[?\(number)l" }
        sequence += "\u{1b}[?25h" + "\u{1b}[=0;1u"
        return Array(sequence.utf8)
    }

    /// `reset_input_modes`: turn off what a program that crashed or was
    /// killed left on — the mouse reporting modes, focus reporting and
    /// bracketed paste — and show the cursor a program hid (DECTCEM). The
    /// screen and the scrollback stay as they are (Clear Screen clears
    /// those). Returns 0 when the kitty keyboard flags are still set: they
    /// go only by their own sequence, which the caller writes once the
    /// parser is between sequences (nil: nothing to clear).
    public static func clearProgramInputModes(_ terminal: GhosttyTerminal) -> UInt8? {
        // Through the mode setter: nothing goes to the program, and the
        // parser needn't be between sequences for a mode.
        for number in programInputModes {
            var config = GhosttyTerminalModeConfig(mode: ghostty_mode_new(number, false), value: false)
            _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_MODE, &config)
        }
        var cursor = GhosttyTerminalModeConfig(mode: ghostty_mode_new(25, false), value: true)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_MODE, &cursor)
        var flags: UInt8 = 0
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_KITTY_KEYBOARD_FLAGS, &flags)
        return flags == 0 ? nil : 0
    }
}

public enum Snapshots {
    public static func encode(_ terminal: GhosttyTerminal) -> Data? {
        var ptr: UnsafeMutablePointer<UInt8>?
        var len = 0
        guard ghostty_snapshot_encode_alloc(terminal, nil, &ptr, &len) == GHOSTTY_SUCCESS, let ptr else { return nil }
        defer { ghostty_free(nil, ptr, len) }
        return Data(bytes: ptr, count: len)
    }

    /// The most a snapshot may be: one frame, with room for a header beside it.
    public static let maxBytes = Wire.maxFrame - (1 << 20)

    /// `terminal`'s snapshot, made to fit in a frame (`fitting`).
    public static func encode(_ terminal: GhosttyTerminal, fitting limit: Int) -> Data? {
        encode(terminal).flatMap { fitting($0, limit: limit) }
    }

    /// A snapshot of at most `limit` bytes: as it is when it fits, else
    /// with only as many of its newest kitty images as fit beside the rest
    /// (their pixels go raw, up to 320 MB a screen: a frame too big to send
    /// would leave a window unable to attach at all). The screen and its
    /// scrollback come first; nil when even they don't fit.
    public static func fitting(_ snapshot: Data, limit: Int = maxBytes) -> Data? {
        guard snapshot.count > limit else { return snapshot }
        guard let bare = reencoded(snapshot, imageLimit: 0), bare.count <= limit else { return nil }
        // What's left, shared by the two screens (each keeps its own images).
        let room = UInt64(limit - bare.count) / 2
        guard room > 0, let some = reencoded(snapshot, imageLimit: room), some.count <= limit else { return bare }
        return some
    }

    /// The snapshot again, from a terminal restored keeping `imageLimit`
    /// bytes of images a screen (the newest; 0: none).
    private static func reencoded(_ snapshot: Data, imageLimit: UInt64) -> Data? {
        guard let terminal = decode(snapshot, trackContinuation: true, imageLimit: imageLimit) else { return nil }
        defer { ghostty_terminal_free(terminal) }
        return encode(terminal)
    }

    /// A terminal restored from `data`, or nil if it doesn't decode.
    public static func decode(_ data: Data, trackContinuation: Bool,
                              imageLimit: UInt64 = KittyGraphics.storageLimit) -> GhosttyTerminal? {
        data.withUnsafeBytes { raw -> GhosttyTerminal? in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            var decoder: GhosttySnapshotDecoder?
            guard ghostty_snapshot_decoder_new_buf(nil, &decoder, base, raw.count) == GHOSTTY_SUCCESS, let decoder else { return nil }
            defer { ghostty_snapshot_decoder_free(decoder) }
            if trackContinuation {
                var retain = true
                _ = ghostty_snapshot_decoder_set(decoder, GHOSTTY_SNAPSHOT_DECODER_OPT_RETAIN_CONTINUATION, &retain)
            }
            var compress = true
            _ = ghostty_snapshot_decoder_set(decoder, GHOSTTY_SNAPSHOT_DECODER_OPT_COMPRESS_HISTORY, &compress)
            // Its images: libghostty's default keeps only 10 MB of them.
            var limit = imageLimit
            _ = ghostty_snapshot_decoder_set(decoder, GHOSTTY_SNAPSHOT_DECODER_OPT_KITTY_IMAGE_STORAGE_LIMIT, &limit)
            var terminal: GhosttyTerminal?
            guard ghostty_snapshot_decoder_decode(decoder, &terminal) == GHOSTTY_SUCCESS else { return nil }
            return terminal
        }
    }

    /// The active screen as VT sequences that paint it — styles, links and
    /// where the cursor is — onto a cleared screen. Bytes any terminal
    /// parses, unlike `encode`'s binary snapshot, which only `decode` reads.
    public static func screenVT(_ terminal: GhosttyTerminal) -> Data {
        format(terminal, emit: GHOSTTY_FORMATTER_FORMAT_VT, unwrap: false, trim: false,
               extras: GHOSTTY_FORMATTER_EXTRA_CURSOR | GHOSTTY_FORMATTER_EXTRA_STYLE
                   | GHOSTTY_FORMATTER_EXTRA_HYPERLINK | GHOSTTY_FORMATTER_EXTRA_CHARSETS) ?? Data()
    }

    /// The screen (and optionally the scrollback) as plain text, wrapped lines joined.
    public static func plainText(_ terminal: GhosttyTerminal, scrollback: Bool) -> String {
        text(terminal, scrollback: scrollback, format: .plain)
    }

    /// How `+capture` gives a screen: plain text; with its colors and styles
    /// as VT sequences (what a terminal shows when it's printed); or as HTML.
    public enum TextFormat: String, Sendable {
        case plain, ansi, html
    }

    /// The screen (and optionally the scrollback) as text in `format`; `unwrap`
    /// joins the lines a row's width wrapped, `trim` drops each line's trailing
    /// spaces (blank lines at the end go either way).
    public static func text(_ terminal: GhosttyTerminal, scrollback: Bool, format: TextFormat,
                            unwrap: Bool = true, trim: Bool = true) -> String {
        let emit = switch format {
        case .plain: GHOSTTY_FORMATTER_FORMAT_PLAIN
        case .ansi: GHOSTTY_FORMATTER_FORMAT_VT
        case .html: GHOSTTY_FORMATTER_FORMAT_HTML
        }
        var extras = GHOSTTY_FORMATTER_EXTRAS_NONE
        if format != .plain { extras |= GHOSTTY_FORMATTER_EXTRA_STYLE | GHOSTTY_FORMATTER_EXTRA_HYPERLINK }
        // A page's palette colors are CSS variables (var(--vt-palette-1)): the
        // page must define them, or they're no color at all.
        if format == .html { extras |= GHOSTTY_FORMATTER_EXTRA_PALETTE }
        var all = GhosttySelection()
        let selection = scrollback && ghostty_terminal_select_all(terminal, &all) == GHOSTTY_SUCCESS ? all : nil
        guard let data = Self.format(terminal, emit: emit, unwrap: unwrap, trim: trim, extras: extras, selection: selection)
        else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// What libghostty-vt's formatter makes of `terminal`, or of `selection`
    /// in it; `extras` nil keeps the formatter's own (palette, style and
    /// link: what `ghostty_terminal_selection_format_*` used before 1.0).
    /// Nil when there's nothing, or it failed.
    public static func format(_ terminal: GhosttyTerminal, emit: GhosttyFormatterFormat, unwrap: Bool, trim: Bool,
                              extras: GhosttyFormatterExtras? = nil, selection: GhosttySelection? = nil) -> Data? {
        var formatter: GhosttyFormatter?
        guard ghostty_formatter_terminal_new(nil, &formatter, terminal) == GHOSTTY_SUCCESS, let formatter else { return nil }
        defer { ghostty_formatter_free(formatter) }
        var emit = emit, unwrap = unwrap, trim = trim
        guard ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EMIT, &emit) == GHOSTTY_SUCCESS,
              ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrap) == GHOSTTY_SUCCESS,
              ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_TRIM, &trim) == GHOSTTY_SUCCESS
        else { return nil }
        if var extras, ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EXTRAS, &extras) != GHOSTTY_SUCCESS {
            return nil
        }
        if var selection, ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection) != GHOSTTY_SUCCESS {
            return nil
        }
        var ptr: UnsafeMutablePointer<UInt8>?
        var len = 0
        guard ghostty_formatter_format_alloc(formatter, nil, &ptr, &len) == GHOSTTY_SUCCESS else { return nil }
        defer { ghostty_free(nil, ptr, len) }
        guard let ptr, len > 0 else { return nil }
        return Data(bytes: ptr, count: len)
    }
}

extension String {
    /// Copy a borrowed libghostty-vt string.
    public init(borrowed s: GhosttyString) {
        guard let ptr = s.ptr, s.len > 0 else {
            self = ""
            return
        }
        self = String(decoding: UnsafeBufferPointer(start: ptr, count: s.len), as: UTF8.self)
    }
}

/// Scrollback compression, as libghostty-vt asks: once a terminal has been
/// quiet for a tick, compress a little per tick until the pass completes.
/// A long scrollback then costs a fraction of its memory (liberttyd keeps one
/// per session on top of the window's). Once a pass is done and nothing has
/// changed since, it stops ticking until output comes (`wake`); meanwhile
/// one timer for all the sleeping ones looks at each once a minute, for
/// what changes the history without output (a resize reflowing it, a window
/// attaching that read it back in). A quiet session costs no wake-ups of
/// its own.
public final class IdleCompressor: @unchecked Sendable {
    private let timer: DispatchSourceTimer
    private let withTerminal: ((GhosttyTerminal) -> Void) -> Void
    private var lastActivity: UInt64 = .max
    private var complete = false
    private let dormancy = NSLock()
    private var dormant = false
    private let tick: Double

    /// `withTerminal` runs its body with the terminal locked against other use.
    /// (The first tick after `first` seconds, then every `tick`.)
    public init(queue: DispatchQueue, first: Double = 5, tick: Double = 2,
                withTerminal: @escaping ((GhosttyTerminal) -> Void) -> Void) {
        self.withTerminal = withTerminal
        self.tick = tick
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + first, repeating: tick, leeway: .milliseconds(Int(tick * 500)))
        timer.setEventHandler { [unowned self] in self.check() }
        timer.resume()
    }

    /// A tick (on `queue`), or the sleepers' look (on its own thread): either
    /// way inside `withTerminal`, whose lock keeps what it reads and sets.
    private func check() {
        withTerminal { terminal in
            var activity: UInt64 = 0
            _ = ghostty_terminal_compression_activity(terminal, &activity)
            guard activity == self.lastActivity else {
                // Still changing: wait until it's quiet (ticking again, if asleep).
                self.lastActivity = activity
                self.complete = false
                return self.wake()
            }
            guard !self.complete else { return self.sleep() }
            for _ in 0..<32 {
                var result = GHOSTTY_TERMINAL_COMPRESSION_RESULT_COMPLETE
                guard ghostty_terminal_compress(terminal, GHOSTTY_TERMINAL_COMPRESSION_MODE_INCREMENTAL, &result) == GHOSTTY_SUCCESS,
                      result == GHOSTTY_TERMINAL_COMPRESSION_RESULT_PENDING else {
                    self.complete = true
                    break
                }
            }
        }
    }

    deinit {
        Sleepers.shared.remove(self)
        timer.cancel()
    }

    public func stop() {
        Sleepers.shared.remove(self)
        timer.cancel()
    }

    /// Output came: ticking again, if it had stopped. Call it with the
    /// terminal locked, after writing to it (as the tick is), so a tick
    /// going to sleep either saw that output or is woken by it.
    public func wake() {
        // (Under the terminal's lock, as `check` reads it: a pass to do
        // again, whatever the activity says — a replaced terminal's may
        // match the old one's.)
        complete = false
        dormancy.lock()
        defer { dormancy.unlock() }
        guard dormant else { return }
        dormant = false
        Sleepers.shared.remove(self)
        timer.schedule(deadline: .now() + tick, repeating: tick, leeway: .milliseconds(Int(tick * 500)))
    }

    /// Asleep: done compressing and nothing has changed since.
    public var isDormant: Bool { dormancy.withLock { dormant } }

    private func sleep() {
        dormancy.lock()
        defer { dormancy.unlock() }
        guard !dormant else { return }
        dormant = true
        timer.schedule(deadline: .distantFuture, repeating: .never)
        Sleepers.shared.add(self)
    }

    /// The sleepers' look, now (the minute's timer; tests): one after
    /// another on this thread, not on each one's queue (which would wake a
    /// thread for each).
    public static func lookAtSleepers() {
        for sleeper in Sleepers.shared.current() { sleeper.check() }
    }

    /// The sleeping ones, and the one timer that looks at them (only while there are any).
    private final class Sleepers: @unchecked Sendable {
        static let shared = Sleepers()
        private final class Weak { weak var value: IdleCompressor?; init(_ v: IdleCompressor) { value = v } }
        private let lock = NSLock()
        private var all: [ObjectIdentifier: Weak] = [:]
        private var timer: DispatchSourceTimer?

        func add(_ c: IdleCompressor) {
            lock.withLock {
                all[ObjectIdentifier(c)] = Weak(c)
                guard timer == nil else { return }
                let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                t.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(10))
                t.setEventHandler { IdleCompressor.lookAtSleepers() }
                t.resume()
                timer = t
            }
        }

        func remove(_ c: IdleCompressor) {
            lock.withLock {
                all[ObjectIdentifier(c)] = nil
                if all.isEmpty, let t = timer {
                    t.cancel()
                    timer = nil
                }
            }
        }

        func current() -> [IdleCompressor] { lock.withLock { all.values.compactMap(\.value) } }
    }
}
