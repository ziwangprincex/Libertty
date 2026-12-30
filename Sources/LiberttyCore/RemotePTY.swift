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

/// A session that lives in liberttyd, seen through one connection: the same
/// interface as a local `PTY`. If liberttyd goes away without the session ending
/// (a newer liberttyd took over, or the network to its host dropped), it
/// redials and re-attaches, handing the fresh snapshot to `onReattach` so the
/// window's replica can catch up.
public final class RemotePTY: TerminalBackend {
    public let id: String
    public let address: DaemonAddress
    public private(set) var pid: pid_t
    public var onOutput: ((UnsafeBufferPointer<UInt8>) -> Void)?
    public var onExit: ((Int32) -> Void)?
    /// After a redial: the session's state as liberttyd has it now (on `queue`).
    public var onReattach: ((Data) -> Void)?
    /// After a redial to a liberttyd that recovered the session from a crash
    /// of the one before (DaemonGuardian), its screen lost: this window's
    /// copy, a snapshot, to give it back (on `queue`). The window keeps its own.
    public var onRecovered: (() -> Data?)?
    /// Mid-stream: the session's state, sent in place of output this window
    /// fell too far behind to be sent (on `queue`, in order with output).
    public var onCatchUp: ((Data) -> Void)?
    /// On another machine: the link went down (false) or is back (true), on `queue`.
    public var onLinkChange: ((Bool) -> Void)?
    /// The session was named (`+rename-session`), here or meanwhile, on `queue`.
    public var onLabel: ((String) -> Void)?
    /// Its terminal's input mode changed (liberttyd looks), on `queue`.
    public var onInputModeChange: ((InputMode) -> Void)?
    /// What liberttyd said it was when this attached (later changes come through `onInputModeChange`).
    public private(set) var initialInputMode: InputMode?
    /// The program in front changed (liberttyd looks; nil: the shell), on `queue`.
    public var onForeground: ((SessionProgram?) -> Void)?
    /// The program in front as liberttyd last said.
    public var foreground: SessionProgram? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return currentForeground
    }
    /// What this session's programs need to report (OSC 7577), as liberttyd
    /// said when this attached: the token they were given and the `PATH`
    /// they were started with. Nil unless liberttyd has `program-resume`
    /// on for the session — and nil for another machine's liberttyd, whose
    /// token is not this Mac's to hold.
    public var programResume: (token: String, path: String?)? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return currentProgramResume
    }
    private var currentProgramResume: (token: String, path: String?)?
    private var currentForeground: SessionProgram?
    /// liberttyd watches coding agents' screens itself (AgentWatch): what a
    /// window reads on them needn't be told it.
    public var watchesAgents: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return agentsWatched
    }
    private var agentsWatched = false
    /// What the session's programs listen on changed (liberttyd scans), on `queue`.
    public var onPorts: (([SessionPort]) -> Void)?
    /// Those ports as liberttyd last said; nil until it says anything (one
    /// that doesn't look for them never does).
    public var listeningPorts: [SessionPort]? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return currentPorts
    }
    private var currentPorts: [SessionPort]?
    /// The size the session's program has, as liberttyd last said (the last
    /// window to resize set it), on `queue`.
    public var onPtySize: ((UInt16, UInt16) -> Void)?
    public var ptySize: (cols: UInt16, rows: UInt16)? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return currentPtySize
    }
    private var currentPtySize: (cols: UInt16, rows: UInt16)?
    /// Its name as liberttyd last said ("" for none).
    public var label: String {
        stateLock.lock()
        defer { stateLock.unlock() }
        return currentLabel
    }
    private var currentLabel = ""

    private var connection: Connection?
    private let queue: DispatchQueue
    private let writeQueue = DispatchQueue(label: "libertty.remote.write", qos: .userInteractive)
    private let stateLock = NSLock()
    private var detached = false
    /// We asked for the end (closing the pane): a hang-up is final.
    private var ended = false
    private var exitStatus: Int32?
    private var reading = false
    /// Until the first attach succeeds: if liberttyd no longer has the session
    /// (the host rebooted), start this instead.
    private var fallback: (@Sendable () -> CreateRequest?)?

    private init(id: String, pid: pid_t, connection: Connection?, address: DaemonAddress, queue: DispatchQueue) {
        self.id = id
        self.pid = pid
        self.connection = connection
        self.address = address
        self.queue = queue
    }

    deinit { detach() }

    /// Start a new session in liberttyd.
    ///
    /// A liberttyd handing its sessions over to a newer one starts none (it
    /// would end with it), and for a moment nothing answers: the newer one —
    /// or, after a crash, the one its guardian starts — has the socket then,
    /// and there's no reason to start another. Asked again until it does: here
    /// for up to `seconds`; past that, `thenInBackground`, the session is
    /// returned unmade and made from the background once one answers (its
    /// output comes when it does), else the last refusal is thrown.
    public static func create(_ request: CreateRequest, address: DaemonAddress = .local, queue: DispatchQueue,
                              waiting seconds: Double = 10, thenInBackground: Bool = false) throws -> RemotePTY {
        let deadline = Date().addingTimeInterval(seconds)
        var replacing = false
        while true {
            do {
                guard let c = address.connect() else { throw DaemonClientError.unavailable }
                if !address.isRemote { DaemonClient.answered() }
                let (pid, header) = try create(c, request)
                let pty = RemotePTY(id: request.id, pid: pid, connection: c, address: address, queue: queue)
                pty.took(header)
                return pty
            } catch DaemonClientError.refused(let why) where why == Wire.handingOver {
                replacing = true
                if Date() >= deadline {
                    if thenInBackground { break }
                    throw DaemonClientError.refused(why)
                }
            } catch DaemonClientError.unavailable where replacing || (!address.isRemote && DaemonClient.awaitsReplacement()) {
                // (Nobody listens yet, but a liberttyd holds the lock: one
                // handing over or recovering, not none at all.)
                replacing = true
                if Date() >= deadline {
                    if thenInBackground { break }
                    throw DaemonClientError.unavailable
                }
            }
            usleep(50_000)
        }
        let pty = RemotePTY(id: request.id, pid: 0, connection: nil, address: address, queue: queue)
        pty.fallback = { request }
        return pty
    }

    private static func create(_ c: Connection, _ request: CreateRequest) throws -> (pid_t, [String: Any]) {
        c.setBufferSizes(1 << 21)
        c.setReceiveTimeout(15)
        var request = request
        request.catchUp = true  // see readLoop's `.snapshot`
        c.send(.create, encoding: request)
        guard let reply = c.receive() else { throw DaemonClientError.noReply }
        guard reply.kind == .attached, let (header, _) = reply.headerAndBody else {
            throw DaemonClientError.refused(reply.json["error"] as? String ?? "unexpected reply")
        }
        c.setReceiveTimeout(0)
        // (Its numbers clamped, here and wherever liberttyd's are read: a
        // host's could say anything, and a trapping conversion ends the app.)
        return (pid_t(clamping: header["pid"] as? Int ?? 0), header)
    }

    /// Attach to a running session. Returns its snapshot too (empty if liberttyd
    /// couldn't encode one).
    public static func attach(id: String, address: DaemonAddress = .local, queue: DispatchQueue) throws -> (RemotePTY, Data) {
        guard let c = address.connect() else { throw DaemonClientError.unavailable }
        c.setBufferSizes(1 << 21)
        let (pid, snapshot, label, mode, header) = try attach(c, id: id)
        let pty = RemotePTY(id: id, pid: pid, connection: c, address: address, queue: queue)
        pty.currentLabel = label
        pty.initialInputMode = mode
        pty.took(header)
        return (pty, snapshot)
    }

    /// A session on a machine that may not be reachable yet (a window
    /// restored at launch): it connects in the background, and its state
    /// arrives through `onReattach`.
    /// `fallback` is asked for once connected (it may need what the host told us).
    public static func reattaching(id: String, address: DaemonAddress, fallback: (@Sendable () -> CreateRequest?)?,
                                   queue: DispatchQueue) -> RemotePTY {
        let pty = RemotePTY(id: id, pid: 0, connection: nil, address: address, queue: queue)
        pty.fallback = fallback
        return pty
    }

    /// `{echo, canonical}`, in a frame or an attach header.
    private static func inputMode(_ json: [String: Any]?) -> InputMode? {
        guard let echo = json?["echo"] as? Bool, let canonical = json?["canonical"] as? Bool else { return nil }
        return InputMode(echo: echo, canonical: canonical)
    }

    private static func attach(_ c: Connection, id: String) throws -> (pid_t, Data, String, InputMode?, [String: Any]) {
        c.setReceiveTimeout(20)
        c.send(.attach, json: ["id": id, "catchUp": true])
        guard let reply = c.receive() else { throw DaemonClientError.unavailable }
        guard reply.kind == .attached, let (header, body) = reply.headerAndBody else {
            throw DaemonClientError.refused(reply.json["error"] as? String ?? "unexpected reply")
        }
        c.setReceiveTimeout(0)
        return (pid_t(clamping: header["pid"] as? Int ?? 0), body, header["label"] as? String ?? "", inputMode(header), header)
    }

    /// Begin delivering output; set the handlers first.
    public func startReading() {
        guard !reading else { return }
        reading = true
        let bytes = ByteQueue()
        let thread = Thread { [weak self] in self?.readLoop(bytes) }
        thread.name = "libertty.remote.reader"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func readLoop(_ bytes: ByteQueue) {
        func wake() {
            queue.async { [weak self] in self?.drain(bytes) ?? bytes.discardAll() }
        }
        while true {
            if let c = currentConnection {
                let alive = c.receiveFrames { kind, payload in
                    switch kind {
                    case .output:
                        if bytes.push(payload.bindMemory(to: UInt8.self)) { wake() }
                    case .snapshot:
                        // We fell behind, and liberttyd skipped us ahead. In
                        // order: `queue` applies what was pushed before it
                        // first, and nothing after is pushed until it's done.
                        let snapshot = Data(payload)
                        queue.sync { onCatchUp?(snapshot) }
                    case .label:
                        let json = (try? JSONSerialization.jsonObject(with: Data(payload))) as? [String: Any]
                        setLabel(json?["label"] as? String ?? "")
                    case .inputMode:
                        let json = (try? JSONSerialization.jsonObject(with: Data(payload))) as? [String: Any]
                        if let mode = Self.inputMode(json) { queue.async { [weak self] in self?.onInputModeChange?(mode) } }
                    case .foreground:
                        let json = (try? JSONSerialization.jsonObject(with: Data(payload))) as? [String: Any]
                        setForeground(SessionProgram(json: json))
                    case .ports:
                        if let ports = try? JSONDecoder().decode(SessionPorts.self, from: Data(payload)) {
                            setPorts(ports.ports)
                        }
                    case .ptySize:
                        let json = (try? JSONSerialization.jsonObject(with: Data(payload))) as? [String: Any]
                        if let cols = json?["cols"] as? Int, let rows = json?["rows"] as? Int { setPtySize(UInt16(clamping: cols), UInt16(clamping: rows)) }
                    case .exited:
                        let status = (try? JSONSerialization.jsonObject(with: Data(payload))) as? [String: Any]
                        stateLock.lock()
                        exitStatus = Int32(truncatingIfNeeded: status?["status"] as? Int ?? 0)
                        stateLock.unlock()
                    default:
                        break
                    }
                }
                if alive { continue }
            }
            // Hung up (or not connected yet). Ended, or let go of: done.
            // Otherwise liberttyd was replaced, or its host is out of reach.
            stateLock.lock()
            let finished = detached || ended || exitStatus != nil
            stateLock.unlock()
            if finished || !redial(bytes, wake: wake) { break }
        }
        if bytes.close() { wake() }
    }

    /// What an attach (or create) said beyond its pid: the program in front,
    /// and whether liberttyd watches agents' screens.
    private func took(_ header: [String: Any], tell: Bool = false) {
        let token = header["resumeToken"] as? String
        stateLock.lock()
        agentsWatched = header["agentScreen"] as? Bool ?? false
        currentProgramResume = !address.isRemote && token.map(ProgramResume.validToken) == true
            ? (token!, header["resumePath"] as? String) : nil
        stateLock.unlock()
        // Back from a dropped link or a new liberttyd: what was heard before
        // may have closed meanwhile. The attach says the ports again when
        // there are any; until it does, there are none to show.
        if tell, listeningPorts?.isEmpty == false { setPorts([]) }
        // (Only a liberttyd that tells sizes later says it now: one before
        // them would leave a window thinking its size was another's.)
        if header["sizes"] as? Bool == true, let cols = header["cols"] as? Int, let rows = header["rows"] as? Int {
            if tell { setPtySize(UInt16(clamping: cols), UInt16(clamping: rows)) } else {
                stateLock.lock()
                currentPtySize = (UInt16(clamping: cols), UInt16(clamping: rows))
                stateLock.unlock()
            }
        }
        let program = SessionProgram(json: header["program"] as? [String: Any])
        if tell { setForeground(program) } else {
            stateLock.lock()
            currentForeground = program
            stateLock.unlock()
        }
    }

    private func setPtySize(_ cols: UInt16, _ rows: UInt16) {
        stateLock.lock()
        let changed = currentPtySize.map { $0 != (cols, rows) } ?? true
        currentPtySize = (cols, rows)
        stateLock.unlock()
        if changed { queue.async { [weak self] in self?.onPtySize?(cols, rows) } }
    }

    /// The program in front from liberttyd: kept, and told on `queue` when it's news.
    private func setForeground(_ program: SessionProgram?) {
        stateLock.lock()
        let changed = program != currentForeground
        currentForeground = program
        stateLock.unlock()
        if changed { queue.async { [weak self] in self?.onForeground?(program) } }
    }

    /// What liberttyd's scan found: kept, and told on `queue` when it's news.
    private func setPorts(_ ports: [SessionPort]) {
        stateLock.lock()
        let changed = ports != currentPorts
        currentPorts = ports
        stateLock.unlock()
        if changed { queue.async { [weak self] in self?.onPorts?(ports) } }
    }

    /// A name from liberttyd: kept, and told on `queue` when it's news.
    private func setLabel(_ label: String) {
        stateLock.lock()
        let changed = label != currentLabel
        currentLabel = label
        stateLock.unlock()
        if changed { queue.async { [weak self] in self?.onLabel?(label) } }
    }

    private var currentConnection: Connection? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return connection
    }

    /// Reconnect and re-attach: to this Mac's liberttyd for up to ~10 s (a
    /// takeover is quick); to a host's for as long as the window wants it.
    /// Either way the window hears the link went down — a liberttyd that
    /// died is news too, not just a host out of reach — and, if it comes
    /// back, that it did.
    private func redial(_ bytes: ByteQueue, wake: () -> Void) -> Bool {
        let remote = address.isRemote
        let wasConnected = currentConnection != nil
        if wasConnected { queue.async { [weak self] in self?.onLinkChange?(false) } }
        var attempt = 0
        while remote || attempt < 100 {
            if attempt > 0 || wasConnected {
                // A host: back off to a few seconds between tries.
                usleep(remote ? useconds_t(min(3_000_000, 250_000 * (1 << min(attempt, 4)))) : 100_000)
            }
            attempt += 1
            stateLock.lock()
            let gone = detached || ended
            let pendingFallback = fallback
            stateLock.unlock()
            if gone { return false }
            guard let c = address.connect() else { continue }
            if !remote { DaemonClient.answered() }
            c.setBufferSizes(1 << 21)
            let snapshot: Data
            let recovered: Bool
            do {
                let (pid, data, label, mode, header) = try Self.attach(c, id: id)
                self.pid = pid
                snapshot = data
                recovered = header["recovered"] as? Bool ?? false
                setLabel(label)
                if let mode { queue.async { [weak self] in self?.onInputModeChange?(mode) } }
                took(header, tell: true)
            } catch DaemonClientError.refused {
                // The session is gone (restoring), or not made yet (`create`
                // went on in the background): start it now.
                guard let request = pendingFallback?() else { return false }
                guard let fresh = address.connect() else { continue }
                let pid: pid_t, header: [String: Any]
                do {
                    (pid, header) = try Self.create(fresh, request)
                } catch DaemonClientError.refused(let why) where why != Wire.handingOver {
                    return false
                } catch {
                    continue  // mid-takeover, or the link broke halfway: try again
                }
                self.pid = pid
                took(header, tell: true)
                stateLock.lock()
                connection = fresh
                fallback = nil
                stateLock.unlock()
                if settled(fresh) { return false }
                queue.async { [weak self] in self?.onLinkChange?(true) }
                return true
            } catch {
                continue  // the link broke halfway: try again
            }
            stateLock.lock()
            connection = c
            fallback = nil
            stateLock.unlock()
            if settled(c) { return false }
            if recovered {
                // Its screen went with the liberttyd that crashed: ours is
                // still right (it waited for us), so we keep it and give it back
                // (as much of it as one frame takes).
                if let mine = queue.sync(execute: { onRecovered?() }).flatMap({ Snapshots.fitting($0) }) {
                    _ = c.send(.restore, mine)
                }
            } else {
                // Before reading on: output from the old connection still queued
                // applies first, and nothing from the new one can land in a
                // drain that runs before the snapshot (and be thrown away by it).
                queue.sync { onReattach?(snapshot) }
            }
            queue.async { [weak self] in self?.onLinkChange?(true) }
            return true
        }
        return false
    }

    private func drain(_ bytes: ByteQueue) {
        while true {
            switch bytes.take() {
            case .bytes(let chunk):
                chunk.withUnsafeBufferPointer { onOutput?($0) }
            case .closed:
                stateLock.lock()
                let status = exitStatus
                let wasDetached = detached
                stateLock.unlock()
                if !wasDetached { onExit?(status ?? 0) }
                return
            case .idle:
                return
            }
        }
    }

    // MARK: TerminalBackend

    public func write(_ data: Data) { send(.input, data) }

    public func writeReply(_ data: Data) { send(.reply, data) }

    public func clear(atPrompt: Bool) -> Bool {
        let payload = (try? JSONSerialization.data(withJSONObject: ["atPrompt": atPrompt])) ?? Data()
        send(.clear, payload)
        return true
    }

    /// `reset_input_modes`: liberttyd's copy of the terminal has the modes
    /// too (its answers to queries and its `+send-key` encoding go by them).
    public func resetInputModes() -> Bool {
        send(.resetModes, Data("{}".utf8))
        return true
    }

    /// Dropped while not connected: typing into a link that's down must not
    /// replay later.
    private func send(_ kind: Wire.Kind, _ data: Data) {
        guard !data.isEmpty else { return }
        writeQueue.async { [weak self] in
            guard let self else { return }
            self.currentConnection?.send(kind, data)
        }
    }

    public func resize(_ size: GridSize) {
        var payload = Data(capacity: 8)
        for v in [size.cols, size.rows, size.widthPx, size.heightPx] {
            withUnsafeBytes(of: v.littleEndian) { payload.append(contentsOf: $0) }
        }
        let c = currentConnection
        writeQueue.async { c?.send(.resize, payload) }
    }

    /// Another machine's process table can't be asked from here (nor a
    /// session's not made yet: no pid).
    public var hasForegroundProgram: Bool {
        guard !address.isRemote, pid > 0 else { return false }
        let pgid = libertty_proc_tty_pgid(pid)
        return pgid > 0 && pgid != pid
    }

    public func terminate() {
        stateLock.lock()
        ended = true
        stateLock.unlock()
        let c = currentConnection
        let id = id, address = address
        if address.isRemote {
            // Older daemons ignore unknown kill options. Require support
            // before asking a different connection to close a detached pane.
            writeQueue.async {
                if c?.send(.kill, json: [:]) != true {
                    _ = DaemonClient.request(.kill, json: ["id": id, "ifUnattached": true],
                                             needing: "closeIfUnattached", address: address)
                }
            }
            return
        }
        // Synchronous: the app may be quitting right after.
        writeQueue.sync { _ = c?.send(.kill, json: [:]) }
    }

    public func detach() {
        detach(closingPane: false)
    }

    /// A peer approved a close. Only release this attachment, never kill
    /// by ID if this connection has gone down or another mirror is active.
    public func detach(closingPane: Bool) {
        stateLock.lock()
        guard !detached else { return stateLock.unlock() }
        detached = true
        let c = connection
        stateLock.unlock()
        // After queued input and resizes have gone out.
        writeQueue.async {
            if closingPane { _ = c?.send(.kill, json: [:]) }
            c?.close()
        }
    }

    /// Ended or let go of while the link was being made: a hang-up had no
    /// connection to close. Done now over `c`; true if so.
    private func settled(_ c: Connection) -> Bool {
        stateLock.lock()
        let (wasEnded, wasDetached) = (ended, detached)
        stateLock.unlock()
        guard wasEnded || wasDetached else { return false }
        writeQueue.async {
            if wasEnded { _ = c.send(.kill, json: [:]) }
            c.close()
        }
        return true
    }
}

public enum DaemonClientError: Error, CustomStringConvertible {
    /// Nothing listens on its socket.
    case unavailable
    /// It took the request and didn't answer in time.
    case noReply
    case refused(String)

    public var description: String {
        switch self {
        case .unavailable: "liberttyd isn't reachable"
        case .noReply: "liberttyd didn't answer"
        case .refused(let why): why
        }
    }
}

/// Finding, starting and asking liberttyd.
public enum DaemonClient {
    public struct Welcome {
        public var version: Int
        public var build: String
        public var pid: pid_t
        /// What it can do beyond the protocol's beginnings (`layout`,
        /// `catchUp`); empty for a liberttyd from before features were named.
        public var features: [String]
        /// The login it runs in; nil when it didn't say (a liberttyd from
        /// before it did, or one on Linux, where there are no such logins).
        public var session: SecuritySession?
    }

    /// Who answers on the socket, if anyone.
    public static func hello(timeout: Double = 2, address: DaemonAddress = .local) -> Welcome? {
        guard let c = address.connect() else { return nil }
        c.setReceiveTimeout(timeout)
        c.send(.hello, json: ["version": Wire.version])
        guard let reply = c.receive(), reply.kind == .welcome else { return nil }
        let json = reply.json
        return Welcome(version: json["version"] as? Int ?? 0, build: json["build"] as? String ?? "",
                       pid: pid_t(clamping: json["pid"] as? Int ?? 0), features: json["features"] as? [String] ?? [],
                       session: SecuritySession(json: json["session"]))
    }

    /// Whether nothing answers on this Mac's `socket` because liberttyd is being
    /// replaced (a takeover) or recovered after a crash, rather than not
    /// running at all: its lock is held all the while, as it's held only
    /// while there's one (see DaemonServer.main). Looked at by taking it,
    /// shared, and letting go at once.
    public static func isBeingReplaced(socket path: String = Wire.socketPath) -> Bool {
        let fd = open(path + ".lock", O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { sysClose(fd) }
        guard flock(fd, LOCK_SH | LOCK_NB) == 0 else { return errno == EWOULDBLOCK }
        flock(fd, LOCK_UN)
        return false
    }

    /// How long a replacement takes at most, from when nothing first
    /// answered while the lock was held: as long as a pane waits for this
    /// Mac's liberttyd to answer again (RemotePTY's `redial`).
    public static let replacementLimit: Double = 10

    /// Whether a new session should wait for the liberttyd being replaced
    /// (`isBeingReplaced`): not once that has gone on past
    /// `replacementLimit` with nothing answering. Then it isn't one — a
    /// guardian that wouldn't go holds the lock, or the socket's file was
    /// deleted while liberttyd runs — and a new session goes on as when
    /// none runs (starting one, or a shell of its own) instead of waiting.
    public static func awaitsReplacement(socket path: String = Wire.socketPath,
                                         now: Double = Date().timeIntervalSince1970) -> Bool {
        guard isBeingReplaced(socket: path) else {
            Silence.shared.end(path)
            return false
        }
        return now - Silence.shared.began(path, now) < replacementLimit
    }

    /// Something answered on `socket`: a replacement seen there is over.
    public static func answered(socket path: String = Wire.socketPath) {
        Silence.shared.end(path)
    }

    /// Since when nothing has answered on each socket while its lock was held.
    private final class Silence: @unchecked Sendable {
        static let shared = Silence()
        private let lock = NSLock()
        private var since: [String: Double] = [:]

        /// When it began: `now`, if it wasn't seen before.
        func began(_ path: String, _ now: Double) -> Double {
            lock.withLock {
                if let began = since[path] { return began }
                since[path] = now
                return now
            }
        }

        func end(_ path: String) { lock.withLock { since[path] = nil } }
    }

    /// One request, one result (list, capture, send, kill by id, shutdown).
    public static func request(_ kind: Wire.Kind, json: [String: Any] = [:], timeout: Double = 5,
                               address: DaemonAddress = .local) -> Connection.Frame? {
        guard let c = address.connect() else { return nil }
        c.setReceiveTimeout(timeout)
        c.send(kind, json: json)
        return c.receive()
    }

    /// The same with raw bytes as the request (storeLayout).
    public static func request(_ kind: Wire.Kind, payload: Data, timeout: Double = 5,
                               address: DaemonAddress = .local) -> Connection.Frame? {
        guard let c = address.connect() else { return nil }
        c.setReceiveTimeout(timeout)
        c.setSendTimeout(timeout)
        c.send(kind, payload)
        return c.receive()
    }

    /// How a request to a liberttyd that must do `feature` went.
    public enum Reply {
        case answered(Connection.Frame)
        /// It doesn't do that (an older liberttyd drops requests it doesn't
        /// know without a word, so it's asked first).
        case unsupported
        /// No connection, or no answer in time.
        case unanswered
    }

    /// One request, `json` or raw `payload`, to a liberttyd that does
    /// `feature` — asked on the same connection, so a host costs one link.
    public static func request(_ kind: Wire.Kind, json: [String: Any] = [:], payload: Data? = nil, needing feature: String,
                               timeout: Double = 5, address: DaemonAddress = .local) -> Reply {
        guard let c = address.connect() else { return .unanswered }
        c.setReceiveTimeout(timeout)
        c.setSendTimeout(timeout)
        c.send(.hello, json: ["version": Wire.version])
        guard let welcome = c.receive(), welcome.kind == .welcome else { return .unanswered }
        guard (welcome.json["features"] as? [String] ?? []).contains(feature) else { return .unsupported }
        if let payload { c.send(kind, payload) } else { c.send(kind, json: json) }
        return c.receive().map(Reply.answered) ?? .unanswered
    }

    public static func sessions(address: DaemonAddress = .local) -> [SessionInfo]? {
        guard let frame = request(.list, address: address), frame.kind == .result else { return nil }
        struct List: Decodable { var sessions: [SessionInfo] }
        return frame.decode(List.self)?.sessions
    }

    /// Make sure the liberttyd at `executable` (the one this app ships) serves
    /// the socket: start it, or have it take over from another build.
    /// Returns whether a compatible liberttyd answers.
    @discardableResult
    /// `responsible`: liberttyd answers for itself and its programs when macOS
    /// asks about privacy access (see `libertty_spawn_detached`). On a host
    /// Libertty reaches over ssh it keeps sshd's instead, so the host's
    /// "Full Disk Access for remote users" still covers its sessions.
    public static func ensureRunning(executable: String, logPath: String?, responsible: Bool = true) -> Bool {
        if case .running = start(executable: executable, logPath: logPath, responsible: responsible) { return true }
        return false
    }

    /// How starting liberttyd went: it answers, it's still coming up (the
    /// pid of the one started), or it couldn't be started.
    public enum Start { case running, starting(pid_t), failed }

    /// Start (or replace an older build of) liberttyd, waiting up to `seconds`
    /// for it to answer.
    public static func start(executable: String, logPath: String?, responsible: Bool = true,
                             seconds: Double = 10) -> Start {
        let mine = DaemonServer.buildID(ofExecutable: executable)
        if let w = hello() {
            if keeps(w, build: mine) { return .running }
            // An ssh login into this Mac leaves the liberttyd of the login at
            // the Mac alone: taking it over would move every local pane out of
            // the user's own login (see SecuritySession).
            guard mayReplace(w) else {
                log("liberttyd[\(w.pid)] serves the login at this Mac; leaving it as it is")
                return .running
            }
            if w.build == mine, w.version == Wire.version {
                log("liberttyd[\(w.pid)] answers from \(w.session?.description ?? "another login"); "
                    + "taking its sessions over from the login at this Mac")
            } else {
                log("liberttyd[\(w.pid)] is build \(w.build) (protocol \(w.version)); replacing it with \(mine)")
            }
            guard let pid = spawn(executable, ["--takeover"], logPath: logPath, responsible: responsible) else {
                return w.version == Wire.version ? .running : .failed
            }
            switch waitFor({ keeps($0, build: mine) }, seconds: seconds, child: pid) {
            case true?: return .running
            // Still coming up (its first run): it takes over when it does.
            case nil where w.version != Wire.version: return .starting(pid)
            default: return hello()?.version == Wire.version ? .running : .failed
            }
        }
        guard let pid = spawn(executable, [], logPath: logPath, responsible: responsible) else { return .failed }
        // The first run of a freshly installed liberttyd can take long: the
        // system checks a new binary before it runs (seen: over half a minute).
        switch waitFor({ $0.version == Wire.version }, seconds: seconds, child: pid) {
        case true?: return .running
        case false?: return .failed
        case nil: return .starting(pid)
        }
    }

    /// The login this process is in, settled once: it can't change, and the
    /// takeover decision asks for it on every look.
    static let ourSession = SecuritySession.current

    /// Whether the liberttyd that answers is the one to keep: the protocol
    /// and build this app ships, from a login whose panes belong to the user.
    static func keeps(_ welcome: Welcome, build mine: String) -> Bool {
        welcome.version == Wire.version && welcome.build == mine && isInOurLogin(welcome)
    }

    /// Whether its login is one this process can live with. Only a process in
    /// the login at the Mac minds: a liberttyd left behind by an ssh login
    /// would start local panes outside the user's own login, without the
    /// login keychain. A liberttyd that says nothing about its login (one
    /// from before it did, or Linux) is left alone.
    static func isInOurLogin(_ welcome: Welcome) -> Bool {
        guard let mine = ourSession, mine.hasGraphicAccess, let theirs = welcome.session else { return true }
        return theirs.hasGraphicAccess
    }

    /// Whether this process may take the liberttyd that answers over at all.
    /// An ssh login into the Mac may not replace the one serving the login at
    /// the Mac while it speaks the same protocol — a build difference is not
    /// worth moving every local pane out of the user's login for.
    /// One that doesn't say where it runs (a build from before it could)
    /// may be the Mac's own too: an ssh login leaves it alone as well.
    static func mayReplace(_ welcome: Welcome) -> Bool {
        guard let mine = ourSession, !mine.hasGraphicAccess, welcome.version == Wire.version else { return true }
        // Only one that says it runs outside the Mac's login too may go.
        if let theirs = welcome.session, !theirs.hasGraphicAccess { return true }
        return false
    }

    /// Wait for a liberttyd started earlier (`.starting`) as long as it's
    /// alive, up to `seconds`: whether it answered.
    public static func awaitStart(of pid: pid_t, seconds: Double) -> Bool {
        waitFor({ $0.version == Wire.version }, seconds: seconds, child: pid) == true
    }

    /// Have the liberttyd at `executable` take every session over from the
    /// one serving the socket, whatever its build (`+daemon restart`, for a
    /// liberttyd too old to restart itself). The new one's pid once it answers.
    public static func replace(executable: String, logPath: String?) -> pid_t? {
        guard hello() != nil, let pid = spawn(executable, ["--takeover"], logPath: logPath, responsible: true) else { return nil }
        return waitFor({ $0.pid == pid }, seconds: 15, child: pid) == true ? pid : nil
    }

    /// True once it answers as wanted, false if it exited first, nil when the
    /// time ran out with it still alive (still starting).
    private static func waitFor(_ condition: (Welcome) -> Bool, seconds: Double, child: pid_t) -> Bool? {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let w = hello(timeout: 0.5), condition(w) { return true }
            // It exited (another liberttyd may have won the lock): one last look.
            if kill(child, 0) != 0 { return hello(timeout: 0.5).map(condition) ?? false }
            usleep(20_000)
        }
        if kill(child, 0) == 0 { return nil }
        return hello(timeout: 0.5).map(condition) ?? false
    }

    private static func spawn(_ executable: String, _ arguments: [String], logPath: String?, responsible: Bool) -> pid_t? {
        if let logPath {
            try? FileManager.default.createDirectory(atPath: logPath.parentPath,
                                                     withIntermediateDirectories: true)
        }
        var argv = (["liberttyd"] + arguments).map { strdup($0) } + [nil]
        var env = ProcessInfo.processInfo.environment
        env["LIBERTTY_DAEMON_SOCKET"] = Wire.socketPath
        // So that a `+daemon restart` starts its successor the same way.
        env["LIBERTTY_DAEMON_RESPONSIBLE"] = responsible ? "1" : "0"
        var envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        let pid = libertty_spawn_detached(executable, &argv, &envp, logPath, responsible ? 1 : 0)
        guard pid > 0 else {
            log("couldn't start \(executable): \(String(cString: strerror(errno)))")
            return nil
        }
        // Reap it when it exits while we're still running (it's our child).
        reapWhenDone(pid)
        return pid
    }

    private static func log(_ message: String) {
        writeError("libertty: \(message)\n")
    }
}
