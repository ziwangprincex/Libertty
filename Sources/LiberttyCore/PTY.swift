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

public struct GridSize: Equatable, Sendable {
    public var cols: UInt16
    public var rows: UInt16
    public var widthPx: UInt16
    public var heightPx: UInt16

    public init(cols: UInt16, rows: UInt16, widthPx: UInt16, heightPx: UInt16) {
        self.cols = cols
        self.rows = rows
        self.widthPx = widthPx
        self.heightPx = heightPx
    }
}

/// Where a terminal's bytes come from and go to: a pty of our own (`PTY`), or
/// a session liberttyd keeps (`RemotePTY`). Callbacks arrive on the queue given
/// at creation.
public protocol TerminalBackend: AnyObject {
    var pid: pid_t { get }
    /// Called with output, in order, possibly many reads coalesced.
    var onOutput: ((UnsafeBufferPointer<UInt8>) -> Void)? { get set }
    /// Called once, after the last output, with the program's wait status.
    var onExit: ((Int32) -> Void)? { get set }
    /// What the user typed or pasted.
    func write(_ data: Data)
    /// The terminal's answers to the program's queries (device attributes,
    /// cursor reports): with several windows on one session only one answers.
    func writeReply(_ data: Data)
    func resize(_ size: GridSize)
    /// Whether something other than the shell owns the terminal right now.
    var hasForegroundProgram: Bool { get }
    /// End the program (closing its pane).
    func terminate()
    /// The window is going away but the program may live on: let go of it.
    func detach()
    /// ⌘K. True when the backend does it (liberttyd: it clears its copy and
    /// sends every window the same clear at the same point of the output);
    /// false when the window must clear its own terminal.
    func clear(atPrompt: Bool) -> Bool
    /// `reset_input_modes`: the program left the mouse, focus or paste modes
    /// (or kitty's keyboard flags) on. True when the backend keeps a copy of
    /// the terminal of its own (liberttyd) and has cleared them there too.
    func resetInputModes() -> Bool
}

extension TerminalBackend {
    public func clear(atPrompt: Bool) -> Bool { false }
    public func resetInputModes() -> Bool { false }
}

/// How the terminal hands typing to its program (Rex's `modes`).
public struct InputMode: Equatable, Sendable {
    /// Typed characters appear on the screen.
    public var echo: Bool
    /// Input reaches the program a line at a time.
    public var canonical: Bool

    public init(echo: Bool, canonical: Bool) {
        self.echo = echo
        self.canonical = canonical
    }

    /// What reading a password looks like (sudo, ssh, `read -s`): a line, unseen.
    /// Shells at their prompt and full-screen programs read keys one by one.
    public var readsSecret: Bool { canonical && !echo }
}

/// A child process on a pseudo-terminal.
///
/// Output flows reader thread → `ByteQueue` → `queue`, so reading the pty and
/// parsing what it produced run in parallel (Tern's design).
/// `onOutput` and `onExit` are called on `queue` once `startReading()` is
/// called; writes are serialized on a private queue so a large paste never
/// blocks the caller.
public final class PTY: TerminalBackend {
    public let pid: pid_t
    public var master: Int32 { fd.raw }

    public var onOutput: ((UnsafeBufferPointer<UInt8>) -> Void)?
    public var onExit: ((Int32) -> Void)?
    /// The input mode changed (on `queue`): looked at a moment after output
    /// or typing, which is when a program changes it.
    public var onInputModeChange: ((InputMode) -> Void)?

    /// The terminal's input mode now (nil once it's gone).
    public var inputMode: InputMode? {
        var t = termios()
        guard tcgetattr(fd.raw, &t) == 0 else { return nil }
        return InputMode(echo: t.c_lflag & tcflag_t(ECHO) != 0, canonical: t.c_lflag & tcflag_t(ICANON) != 0)
    }
    private let modeLock = NSLock()
    private var lastMode: InputMode?
    private var modeCheckPending = false
    /// Counts activity; what it was when the pending check was scheduled.
    private var activity = 0, activityAtSchedule = 0

    private let fd: FileDescriptor
    private let wakeWrite: Int32
    private let wakeRead: Int32
    private var wakeClosed = false
    private var reading = false
    private let writeQueue = DispatchQueue(label: "libertty.pty.write", qos: .userInteractive)
    private let queue: DispatchQueue
    private var exited = false
    /// Set by `release()`: the reader stops without reaping the child.
    private var released = false
    private var releaseDone: DispatchSemaphore?

    public convenience init(executable: String, arguments: [String], environment: [String: String],
                            workingDirectory: String?, size: GridSize, queue: DispatchQueue) throws {
        var argv = arguments.map { strdup($0) } + [nil]
        var envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var master: Int32 = -1
        let pid = libertty_pty_spawn(executable, &argv, &envp, workingDirectory,
                                  size.cols, size.rows, size.widthPx, size.heightPx, &master)
        guard pid > 0 else { throw SystemError(errno) }
        do {
            try self.init(adopting: master, pid: pid, queue: queue)
        } catch {
            // (Out of descriptors.) The child runs on a terminal nobody
            // reads: end it, and reap it, or it stays a zombie of ours.
            kill(pid, SIGHUP)
            reapWhenDone(pid)
            throw error
        }
    }

    /// Take over a pty master someone else opened (a previous liberttyd handing
    /// its sessions to a new one). `pid` may not be our child.
    public init(adopting master: Int32, pid: pid_t, queue: DispatchQueue) throws {
        self.pid = pid
        self.queue = queue
        // Closing the write end wakes the reader so it can stop. Made before
        // taking the master: failing here leaves it the caller's to close.
        var wake: [Int32] = [-1, -1]
        guard pipe(&wake) == 0 else { throw SystemError(errno) }
        for end in wake { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        wakeWrite = wake[1]
        wakeRead = wake[0]

        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
        fd = FileDescriptor(master)
    }

    /// Begin delivering output; set `onOutput` and `onExit` first. Not once
    /// released (on `queue`, then, to be sure of it).
    public func startReading() {
        guard !reading, !released else { return }
        reading = true
        let bytes = ByteQueue()
        let queue = self.queue
        let reader = PTYReader(fd: fd, wakeRead: wakeRead, queue: bytes) { [weak self] in
            queue.async { [weak self] in self?.drain(bytes) ?? bytes.discardAll() }
        }
        // Once now: a session taken over from another liberttyd may be at a password prompt already.
        noteActivity()
        let thread = Thread { reader.run() }
        thread.name = "libertty.pty.reader"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    deinit {
        if !released { terminate() }
        closeWake()
        if !reading { close(wakeRead) }
    }

    private func closeWake() {
        guard !wakeClosed else { return }
        wakeClosed = true
        close(wakeWrite)
    }

    // MARK: Output (queue)

    /// The longest `drain` keeps `queue` before letting what else waits on
    /// it have a turn.
    private static let drainTurnNanos: UInt64 = 10_000_000

    private func drain(_ bytes: ByteQueue) {
        let start = monotonicNanos()
        while true {
            switch bytes.take() {
            case .bytes(let chunk):
                chunk.withUnsafeBufferPointer { onOutput?($0) }
                noteActivity()
                // Under a flood there's always more: after a while, the rest
                // on a turn of its own, so what else waits on `queue` (a
                // release for a takeover, a resize, a timer) gets one between.
                if monotonicNanos() - start > Self.drainTurnNanos {
                    queue.async { [weak self] in self?.drain(bytes) ?? bytes.discardAll() }
                    return
                }
            case .closed:
                if released {
                    releaseDone?.signal()
                } else {
                    childClosed()
                }
                return
            case .idle:
                return
            }
        }
    }

    /// A wait status as `$?` shows it: the exit code, or 128 + the signal that ended it.
    public static func exitCode(fromWaitStatus status: Int32) -> Int32 {
        (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
    }

    private func childClosed() {
        guard !exited else { return }
        exited = true
        reap()
    }

    /// Its exit status, once it has one. The pty closing means nothing has
    /// it open any more, not that the program ended: one that closed its
    /// terminal can run on. Asked again in a while then, rather than waiting
    /// in waitpid on `queue`, which the session's timers and resizes need.
    private func reap(after delay: Int = 10) {
        // No pid to wait for (waitpid would take it for "any child").
        guard pid > 0 else { onExit?(0); return }
        var status: Int32 = 0
        var r: pid_t
        repeat { r = waitpid(pid, &status, WNOHANG) } while r < 0 && errno == EINTR
        if r == 0 {
            queue.asyncAfter(deadline: .now() + .milliseconds(delay)) { [self] in reap(after: min(delay * 2, 1000)) }
            return
        }
        // Not our child (adopted from another liberttyd): the status is unknown.
        if r < 0 { status = 0 }
        onExit?(status)
    }

    // MARK: Input mode

    /// Something happened: look at the input mode in a moment (once for a
    /// burst, and once more after it if it went on while that one waited:
    /// `printf "Password: "; stty -echo` turns echo off just after output).
    private func noteActivity() {
        guard onInputModeChange != nil else { return }
        let schedule = modeLock.withLock { () -> Bool in
            activity &+= 1
            guard !modeCheckPending else { return false }
            modeCheckPending = true
            activityAtSchedule = activity
            return true
        }
        if schedule { scheduleModeCheck() }
    }

    private func scheduleModeCheck() {
        queue.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in self?.checkInputMode() }
    }

    private func checkInputMode() {
        guard !exited, let mode = inputMode else { return modeLock.withLock { modeCheckPending = false } }
        let changed = modeLock.withLock { () -> Bool in
            defer { lastMode = mode }
            return lastMode != mode
        }
        if changed { onInputModeChange?(mode) }
        let again = modeLock.withLock { () -> Bool in
            guard activity != activityAtSchedule else {
                modeCheckPending = false
                return false
            }
            activityAtSchedule = activity
            return true
        }
        if again { scheduleModeCheck() }
    }

    // MARK: Input

    public func write(_ data: Data) {
        guard !data.isEmpty else { return }
        noteActivity()
        let fd = self.fd  // keeps the descriptor open until this write finishes
        writeQueue.async {
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let n = sysWrite(fd.raw, base + offset, raw.count - offset)
                    if n >= 0 {
                        offset += n
                    } else if errno == EAGAIN {
                        // The master is non-blocking: wait until the child reads.
                        var p = pollfd(fd: fd.raw, events: Int16(POLLOUT), revents: 0)
                        _ = poll(&p, 1, -1)
                    } else if errno != EINTR {
                        return
                    }
                }
            }
        }
    }

    public func writeReply(_ data: Data) { write(data) }

    public func resize(_ size: GridSize) {
        _ = libertty_pty_resize(master, size.cols, size.rows, size.widthPx, size.heightPx)
    }

    public var hasForegroundProgram: Bool {
        let pgid = libertty_pty_foreground_pgid(master)
        return pgid > 0 && pgid != pid
    }

    public func terminate() {
        guard !exited, !released else { return }
        kill(pid, SIGHUP)
    }

    /// A pty of our own can't outlive us: closing the window ends it.
    public func detach() { terminate() }

    /// Stop reading, deliver everything already read, and hand out the master
    /// descriptor (a duplicate the caller owns). The child keeps running.
    /// Must not be called on `queue`.
    public func release() -> Int32? {
        let done = DispatchSemaphore(value: 0)
        let alive: Bool = queue.sync {
            guard !exited else { return false }
            released = true
            releaseDone = done
            return true
        }
        guard alive else { return nil }
        closeWake()
        if reading { done.wait() }
        // The child may have exited meanwhile: then the output above was its last.
        // Close-on-exec: a shell starting meanwhile mustn't inherit it.
        let copy = fcntl(fd.raw, F_DUPFD_CLOEXEC, 0)
        return copy >= 0 ? copy : nil
    }
}

/// Owns the pty master; it closes when the last owner (PTY, reader thread,
/// in-flight write) lets go, so a reused descriptor number is never touched.
private final class FileDescriptor {
    let raw: Int32
    init(_ raw: Int32) { self.raw = raw }
    deinit { close(raw) }
}

/// Bytes from a reader thread to the parser, with backpressure: the reader
/// waits while the parser is more than `limit` behind, so a program flooding
/// the terminal can't grow memory without bound.
final class ByteQueue {
    enum Taken {
        case bytes([UInt8])
        case closed
        case idle
    }

    static let limit = 1 << 20

    private let cond = NSCondition()
    private var pending: [UInt8] = []
    private var scheduled = false
    private var closed = false
    private var closeTaken = false

    /// Reader thread. Returns whether the consumer must be woken; repeated
    /// pushes before it runs wake it once.
    func push(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        cond.lock()
        defer { cond.unlock() }
        while pending.count >= Self.limit { cond.wait() }
        pending.append(contentsOf: bytes)
        defer { scheduled = true }
        return !scheduled
    }

    /// Reader thread, after the last push. Returns whether to wake the consumer.
    func close() -> Bool {
        cond.lock()
        defer { cond.unlock() }
        closed = true
        defer { scheduled = true }
        return !scheduled
    }

    /// Consumer: everything queued so far, then `.closed` once, then `.idle`
    /// (after which the next push wakes the consumer again).
    func take() -> Taken {
        cond.lock()
        defer { cond.unlock() }
        if !pending.isEmpty {
            let chunk = pending
            pending = []
            pending.reserveCapacity(chunk.count)
            cond.broadcast()
            return .bytes(chunk)
        }
        if closed && !closeTaken {
            closeTaken = true
            return .closed
        }
        scheduled = false
        return .idle
    }

    /// The consumer is gone: keep the reader from blocking on backpressure.
    func discardAll() {
        while case .bytes = take() {}
    }
}

/// The reader thread's loop (Tern's):
/// - macOS hands out ~1 KiB per read(); sleeping in a blocking read for each
///   one caps throughput near 190 MB/s. Spinning on EAGAIN a few dozen times
///   before poll() keeps up with the writer (~390 MB/s measured).
/// - Under 1 KiB pending (typing, prompts) goes to the parser immediately, so
///   echo has no added latency. Bulk output is coalesced up to 64 KiB or 3 ms
///   so per-batch costs (lock, wake-up, render request) are amortized.
private final class PTYReader {
    private static let capacity = 1 << 16
    private static let flushBelow = 1 << 10
    private static let spins = 64
    private static let maxBatchNanos: UInt64 = 3_000_000

    private let fd: FileDescriptor
    private let wakeRead: Int32
    private let queue: ByteQueue
    private let wake: () -> Void

    init(fd: FileDescriptor, wakeRead: Int32, queue: ByteQueue, wake: @escaping () -> Void) {
        self.fd = fd
        self.wakeRead = wakeRead
        self.queue = queue
        self.wake = wake
    }

    func run() {
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.capacity)
        defer {
            buffer.deallocate()
            close(wakeRead)
            if queue.close() { wake() }
        }
        let fd = self.fd.raw
        var fds = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
                   pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0)]

        func deliver(_ count: Int) {
            guard count > 0 else { return }
            if queue.push(UnsafeBufferPointer(start: buffer, count: count)) { wake() }
        }

        // Output that never lets up never leaves the batch loop for the poll
        // at the top, which hears a release: so between full batches, ask.
        var wakeFd = pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0)
        func released() -> Bool {
            wakeFd.revents = 0
            return poll(&wakeFd, 1, 0) > 0
        }

        while true {
            fds[0].revents = 0
            fds[1].revents = 0
            if poll(&fds, 2, -1) < 0 {
                if errno == EINTR { continue }
                return
            }
            if fds[1].revents != 0 { return }  // the PTY was released
            if fds[0].revents & Int16(POLLNVAL) != 0 { return }

            var count = 0, misses = 0
            var batchStart: UInt64 = 0
            batch: while true {
                let n = read(fd, buffer + count, Self.capacity - count)
                if n > 0 {
                    if count == 0 { batchStart = monotonicNanos() }
                    count += n
                    misses = 0
                    if count == Self.capacity {
                        deliver(count)
                        count = 0
                        if released() { return }
                    }
                    continue
                }
                if n == 0 || (errno != EAGAIN && errno != EINTR) {
                    // EOF, or EIO once every slave descriptor is closed.
                    deliver(count)
                    return
                }
                if errno == EINTR { continue }

                // EAGAIN: nothing right now.
                if count < Self.flushBelow { break batch }
                misses += 1
                if misses <= Self.spins { continue }
                if monotonicNanos() - batchStart < Self.maxBatchNanos {
                    var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    if poll(&p, 1, 1) > 0 {
                        misses = 0
                        continue
                    }
                }
                break batch
            }
            deliver(count)
        }
    }
}
