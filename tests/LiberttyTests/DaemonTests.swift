import Foundation
import Testing
import CPty
@testable import LiberttyCore

/// liberttyd's own machinery: the ptys it spawns programs on, its sessions,
/// the files it keeps beside its socket.
struct DaemonTests {
    /// Everything a program on a new pty prints, until it exits.
    private func run(_ arguments: [String]) throws -> String {
        let queue = DispatchQueue(label: "test.pty")
        let pty = try PTY(executable: arguments[0], arguments: arguments, environment: ["PATH": "/bin:/usr/bin"],
                          workingDirectory: "/", size: GridSize(cols: 200, rows: 24, widthPx: 0, heightPx: 0), queue: queue)
        let ended = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var output = Data()
        pty.onOutput = { output.append($0.baseAddress!, count: $0.count) }
        pty.onExit = { _ in ended.signal() }
        pty.startReading()
        #expect(ended.wait(timeout: .now() + 10) == .success)
        return queue.sync { String(decoding: output, as: UTF8.self) }
    }

    /// A program on a pty gets the terminal and nothing else of ours: not a
    /// descriptor opened without close-on-exec, nor another pane's pty
    /// caught between its openpty and its close-on-exec (which would keep
    /// that pane from seeing its own shell exit).
    @Test func aPtyProgramInheritsOnlyItsTerminal() throws {
        var ends: [Int32] = [-1, -1]
        #expect(pipe(&ends) == 0)
        let stray: Int32 = 200
        #expect(dup2(ends[1], stray) == stray)
        defer {
            close(stray)
            ends.forEach { close($0) }
        }
        let listed = try run(["/bin/ls", "/dev/fd"])
        let open = Set(listed.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) })
        #expect(open.isSuperset(of: [0, 1, 2]))
        #expect(!open.contains(stray))
    }

    /// liberttyd's own directory (in /tmp on Linux) must be its user's
    /// alone: one another user made first, or a link, isn't used.
    @Test func itsDirectoryIsPrivate() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("libertty-dir-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: base) }
        let dir = base + "/mine"
        #expect(mkdir(base, 0o700) == 0 && mkdir(dir, 0o700) == 0)
        #expect(Wire.privacyProblem(dir) == nil)
        // Others may look in: made private.
        chmod(dir, 0o755)
        #expect(Wire.privacyProblem(dir) == nil)
        #expect(try FileManager.default.attributesOfItem(atPath: dir)[.posixPermissions] as? Int == 0o700)
        // Others may write in it (and may have left a socket or a link there): not used.
        chmod(dir, 0o777)
        #expect(Wire.privacyProblem(dir)?.contains("other users may write") == true)
        chmod(dir, 0o700)
        let link = base + "/link"
        #expect(symlink(dir, link) == 0)
        #expect(Wire.privacyProblem(link)?.contains("isn't a directory") == true)
        #expect(Wire.privacyProblem(base + "/none") != nil)
        // Another user's: the root directory, say.
        #expect(Wire.privacyProblem("/")?.contains("another user") == true)
        // A socket chosen with $LIBERTTY_DAEMON_SOCKET: its folder as it is.
        #expect(Wire.prepareDirectory(for: "/tmp/libertty-test.sock") == nil)
    }

    /// A session as liberttyd makes one, running `arguments`.
    private func session(_ arguments: [String]) throws -> DaemonSession {
        let request = CreateRequest(id: UUID().uuidString, executable: arguments[0], arguments: arguments,
                                    environment: ["PATH": "/bin:/usr/bin"], workingDirectory: "/",
                                    size: GridSize(cols: 80, rows: 24, widthPx: 0, heightPx: 0), scrollback: 1000)
        return try DaemonSession(request: request)
    }

    /// A window's connection and its other end (no SIGPIPE, as liberttyd's own).
    private func pair() -> (Connection, Connection) {
        var fds: [Int32] = [0, 0]
        precondition(libertty_socketpair(&fds) == 0)
        return (Connection(fd: fds[0]), Connection(fd: fds[1]))
    }

    /// A program that ends at once is still heard ending: nothing of it is
    /// read before liberttyd has the session (`onEnd` set), or it would stay
    /// listed for good, and liberttyd never go idle.
    /// A program flooding its terminal (`yes`) can still be handed to a
    /// newer liberttyd: its output never runs dry, and the release is heard
    /// all the same, between batches. (Unheard, the takeover gave up and the
    /// sessions not yet handed over ended.)
    @Test func aFloodingProgramIsReleased() throws {
        let queue = DispatchQueue(label: "test.pty")
        let pty = try PTY(executable: "/usr/bin/yes", arguments: ["yes"], environment: ["PATH": "/bin:/usr/bin"],
                          workingDirectory: "/", size: GridSize(cols: 80, rows: 24, widthPx: 0, heightPx: 0), queue: queue)
        defer { kill(pty.pid, SIGKILL) }
        // A parser slower than the program: there's always more to read.
        pty.onOutput = { _ in usleep(2_000) }
        pty.startReading()
        Thread.sleep(forTimeInterval: 0.3)
        let released = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var master: Int32?
        Thread {
            master = pty.release()
            released.signal()
        }.start()
        #expect(released.wait(timeout: .now() + 10) == .success)
        #expect(master != nil)
        if let master { close(master) }
    }

    @Test func aProgramThatEndsAtOnceIsHeard() throws {
        let s = try session(["/usr/bin/true"])
        // Gone by now; liberttyd only hears it once the session is started.
        Thread.sleep(forTimeInterval: 0.3)
        let ended = DispatchSemaphore(value: 0)
        s.onEnd = { _ in ended.signal() }
        s.start()
        #expect(ended.wait(timeout: .now() + 5) == .success)
    }

    /// Two windows showing one session close their panes at once: one lets
    /// go, the other ends it. Never both letting go, the program running on
    /// with no window.
    @Test func mirrorsClosingTogetherEndIt() throws {
        let rounds = 20
        let ended = DispatchSemaphore(value: 0)
        var held: [(session: DaemonSession, windows: [Connection], peers: [Connection])] = []
        for _ in 0..<rounds {
            let s = try session(["/bin/sleep", "30"])
            s.onEnd = { _ in ended.signal() }
            let (a, peerA) = pair(), (b, peerB) = pair()
            s.attach(a, sendSnapshot: false, catchUp: true)
            s.attach(b, sendSnapshot: false, catchUp: true)
            s.start()
            held.append((s, [a, b], [peerA, peerB]))
        }
        for (s, windows, _) in held {
            DispatchQueue.concurrentPerform(iterations: 2) { s.close(from: windows[$0]) }
        }
        for _ in 0..<rounds { #expect(ended.wait(timeout: .now() + 5) == .success) }
    }

    /// Windows resizing at once: the program's pty ends at the size
    /// liberttyd says it has, never at one it replaced meanwhile.
    @Test func resizesAtOnceAgree() throws {
        let s = try session(["/bin/sleep", "30"])
        let ended = DispatchSemaphore(value: 0)
        s.onEnd = { _ in ended.signal() }
        let pairs = (0..<6).map { _ in pair() }
        let windows = pairs.map(\.0)
        defer {
            // Ended before the windows hang up: nothing writes to one gone.
            s.terminate()
            _ = ended.wait(timeout: .now() + 5)
            pairs.forEach { $0.0.close(); $0.1.close() }
        }
        windows.forEach { s.attach($0, sendSnapshot: false, catchUp: true) }
        s.start()
        guard let (_, master) = s.guardianCopy() else { Issue.record("no pty"); return }
        defer { close(master) }
        for round in 0..<2000 {
            DispatchQueue.concurrentPerform(iterations: windows.count) { i in
                let cols = UInt16(40 + i * 30 + round % 20)
                s.resize(GridSize(cols: cols, rows: UInt16(20 + i), widthPx: 0, heightPx: 0), from: windows[i])
            }
            var ws = winsize()
            #expect(ioctl(master, TIOCGWINSZ, &ws) == 0)
            let info = s.info()
            #expect(ws.ws_col == info.cols && ws.ws_row == info.rows, "round \(round)")
            if ws.ws_col != info.cols { break }
        }
    }

    /// A program asking its terminal for its size (CSI 18 t, as neovim and
    /// `resize` do) hears it with no window attached: liberttyd answers from
    /// its own copy, which a window's copy answers instead when there is one.
    @Test func aSessionWithoutAWindowAnswersSizeQueries() throws {
        // The reply's bytes as they came, in hex: the grid below's is
        // ESC [ 8 ; 2 4 ; 8 0 t.
        let ask = "stty -echo -icanon min 1; printf '\\033[18t'; "
            + "dd bs=1 count=10 2>/dev/null | od -An -v -tx1 | tr -d ' \\n'"
        let s = try session(["/bin/sh", "-c", ask])
        let ended = DispatchSemaphore(value: 0)
        s.onEnd = { _ in ended.signal() }
        s.start()
        #expect(ended.wait(timeout: .now() + 10) == .success)
        #expect(s.capture(scrollback: false).contains("1b5b383b32343b383074"))
    }

    // MARK: Asking a liberttyd that's being replaced

    /// A liberttyd standing in, on `path`: each connection's requests
    /// answered by `answer` (nil: no answer), until `stop`.
    private final class FakeDaemon: @unchecked Sendable {
        let listener: Int32
        private let lock = NSLock()
        private var stopped = false

        init(_ path: String, answer: @escaping @Sendable (Connection, Connection.Frame) -> Void) {
            listener = libertty_sock_listen(path)
            let listener = listener
            guard listener >= 0 else { return }
            Thread { [self] in
                while !lock.withLock({ stopped }) {
                    var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                    guard poll(&ready, 1, 20) > 0 else { continue }
                    let fd = libertty_sock_accept(listener)
                    guard fd >= 0 else { continue }
                    Thread {
                        let c = Connection(fd: fd)
                        while let frame = c.receive() { answer(c, frame) }
                    }.start()
                }
                close(listener)
            }.start()
        }

        func stop() { lock.withLock { stopped = true } }
    }

    /// The lock says whether a liberttyd that doesn't answer is being
    /// replaced (it's held throughout a takeover or a recovery) or isn't
    /// there at all.
    @Test func aLiberttydBeingReplacedHoldsItsLock() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("libertty-lock-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let socket = dir + "/d.sock"
        #expect(!DaemonClient.isBeingReplaced(socket: socket))
        let held = open(socket + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        defer { close(held) }
        #expect(!DaemonClient.isBeingReplaced(socket: socket))
        #expect(flock(held, LOCK_EX | LOCK_NB) == 0)
        #expect(DaemonClient.isBeingReplaced(socket: socket))
        // And the look let go of it: a liberttyd can still take it.
        flock(held, LOCK_UN)
        #expect(!DaemonClient.isBeingReplaced(socket: socket))
        #expect(flock(held, LOCK_EX | LOCK_NB) == 0)
    }

    /// A new session waits for a liberttyd being replaced only as long as a
    /// replacement takes: a lock held past that with nothing answering (a
    /// guardian that wouldn't go, the socket's file deleted while liberttyd
    /// runs) is no replacement, and a new tab goes on as when none runs.
    @Test func aReplacementIsWaitedForAWhileOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("libertty-wait-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let socket = dir + "/d.sock"
        let held = open(socket + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        defer { close(held) }
        #expect(!DaemonClient.awaitsReplacement(socket: socket, now: 1000))
        #expect(flock(held, LOCK_EX | LOCK_NB) == 0)
        #expect(DaemonClient.awaitsReplacement(socket: socket, now: 1000))
        #expect(DaemonClient.awaitsReplacement(socket: socket, now: 1000 + DaemonClient.replacementLimit - 1))
        #expect(!DaemonClient.awaitsReplacement(socket: socket, now: 1000 + DaemonClient.replacementLimit + 1))
        // Once something answers there, the next silence is a replacement again.
        DaemonClient.answered(socket: socket)
        #expect(DaemonClient.awaitsReplacement(socket: socket, now: 2000))
        // And once the lock is let go, it's over too.
        flock(held, LOCK_UN)
        #expect(!DaemonClient.awaitsReplacement(socket: socket, now: 3000))
        #expect(flock(held, LOCK_EX | LOCK_NB) == 0)
        #expect(DaemonClient.awaitsReplacement(socket: socket, now: 3000 + DaemonClient.replacementLimit + 1))
    }

    /// A session asked for while liberttyd hands its sessions over isn't
    /// waited for long (a new tab mustn't hold the window up): it comes back
    /// unmade, and is made once the newer liberttyd answers.
    @Test func aSessionAskedForMidTakeoverIsMadeByTheNewerOne() throws {
        // (Short: a socket's path has room for 104 bytes.)
        let dir = "/tmp/libertty-mid-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let socket = dir + "/d.sock"
        // The older one: has no such session, and starts none.
        let older = FakeDaemon(socket) { c, frame in
            switch frame.kind {
            case .attach: c.send(.result, json: ["ok": false, "error": "no session"])
            case .create: c.send(.result, json: ["ok": false, "error": Wire.handingOver])
            default: break
            }
        }
        // Listening from the start: what's asked never goes to this Mac's own liberttyd's lock.
        try #require(older.listener >= 0)
        let address = DaemonAddress(host: "") { Connection.connect(to: socket) }
        let request = CreateRequest(id: "abcd1234", executable: "/bin/sh", arguments: ["sh"], environment: [:],
                                    workingDirectory: "/", size: GridSize(cols: 80, rows: 24, widthPx: 0, heightPx: 0),
                                    scrollback: 100)
        let began = Date()
        let pty = try RemotePTY.create(request, address: address, queue: DispatchQueue(label: "test.mid"),
                                       waiting: 0.2, thenInBackground: true)
        #expect(Date().timeIntervalSince(began) < 1.5)
        #expect(pty.pid == 0)
        defer { pty.detach() }
        pty.startReading()
        Thread.sleep(forTimeInterval: 0.4)
        #expect(pty.pid == 0)
        // The newer one has the socket.
        older.stop()
        unlink(socket)
        let newer = FakeDaemon(socket) { c, frame in
            switch frame.kind {
            case .attach: c.send(.result, json: ["ok": false, "error": "no session"])
            case .create: c.send(.attached, header: ["id": "abcd1234", "pid": 4242], body: UnsafeRawBufferPointer(start: nil, count: 0))
            default: break
            }
        }
        defer { newer.stop() }
        try #require(newer.listener >= 0)
        let deadline = Date().addingTimeInterval(5)
        while pty.pid != 4242, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        #expect(pty.pid == 4242)
    }
}
