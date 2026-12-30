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

/// The wire format between Libertty (and `libertty +…` commands) and liberttyd.
///
/// One Unix-domain stream socket per connection; a message is one frame:
///
///     u32 length (little-endian, of what follows) | u8 type | payload
///
/// Control payloads are JSON objects; output, input and replies are raw
/// bytes. A connection that creates or attaches a session is bound to it:
/// from then on it carries that session's output and input. Closing the
/// connection detaches; the session lives on.
public enum Wire {
    /// Bumped whenever messages change meaning. A daemon with another
    /// version hands its sessions to a new one (see `takeover`).
    public static let version = 1

    public enum Kind: UInt8 {
        // Client → daemon
        case hello = 1        // {version, client?}: `client` says what asks ("cli +events"), for `clients`
        case create = 2       // CreateRequest
        case attach = 3       // {id, catchUp?}
        case input = 4        // bytes the user typed
        case reply = 5        // the terminal's answers to queries
        case resize = 6       // u16 cols, rows, widthPx, heightPx
        case kill = 7         // {id?}: end a session (the bound one without id)
        case list = 8         // → result {sessions: [SessionInfo]}
        case capture = 9      // {id, scrollback, format?: plain|ansi|html} → result {text, format}
        case send = 10        // {id, text}: type into a session
        case configure = 11   // {scrollback}
        case takeover = 12    // {lock?}: a newer liberttyd asks for every session (and the lock: see `lock`)
        case shutdown = 13    // {ifIdle?}: end every session and exit; with ifIdle only when there are
                              // none (else → result {ok: false, sessions})
        case ack = 14         // takeover lockstep: frame parsed, send the descriptor
        case wait = 15        // {id, until?: exit|prompt|idle, idleMs?} → result {ok, status | reached} once it
                              // ends, or its shell shows a prompt, or its output is quiet for idleMs
        case clear = 16       // {atPrompt}: ⌘K, done by liberttyd so every copy clears at one point
        case storeLayout = 17 // header {client, local?, ifRevision?} | layout bytes (empty: remove) → {ok, revision?}
        case loadLayout = 18  // {client, local?} → header {client, revision?} | this Mac's or the latest host layout
        case events = 19      // {kinds?: [String]} → result {ok}, then `event` frames until the connection closes
        case rename = 20      // {id, label}: name a session ("" for none) → result {ok, label}
        case sendKey = 21     // {id, keys: ["ctrl+c", "enter", …]}: press them, encoded as the program wants → result {ok}
        case report = 22      // {id, state, record?, app?}: a program's state the app read on the session's screen
                              // (an agent's spinner, its permission dialog) → result {ok}; a `status` event
        case permissions = 23 // → result {ok, access: {full-disk|screen|camera|microphone|local-network: granted|denied|not-asked|unknown}}
        // The `admin` feature (`libertty +daemon`, `+clients`):
        case info = 24        // → result {ok, version, build, pid, started, socket, log?, sessions, shown, clients}
        case clients = 25     // → result {ok, clients: [ConnectedClient]}: who else is connected
        case log = 26         // {from?, lines?} → result {ok, path, text, end}: its log from byte `from` on
                              // (at most 1 MB), or its last `lines` lines; `end` is where the text stops
        case restart = 27     // → result {ok, pid}: a liberttyd from its own file takes every session over
        case restore = 28     // a window's copy of its session (a snapshot), when the liberttyd it attached
                              // to lost the screen (`recovered` in `attached`): it goes on from there
        case listPorts = 29   // {id?} → result {ok, sessions: [SessionPorts]}: the TCP ports a session's
                              // programs listen on, scanned now (every session's without id)
        case resetModes = 30  // {}: a program left the mouse, focus or paste modes on (or kitty's flags):
                              // clear them; the screen and scrollback stay
        case layouts = 31     // {client?} → result {ok, layouts: [{client, local, at, state?}]}: the window layouts
                              // kept here (`storeLayout`), newest first; `state` the app's, as JSON (none: not JSON)
        case editLayout = 32  // {client, local, action, ifRevision?, localFile?: base64} → {ok, revision?, result?, error?}
        case workspaceView = 33 // WorkspaceViewRequest → ordered event frames with WorkspaceViewUpdate
        case uiListen = 34    // app subscription for pane actions
        case uiAction = 35    // CLI → daemon → app, with a single-use reply ID
        case uiReply = 36     // app → daemon, returned as result to the caller
        case script = 37      // list, reload or invoke a command registered by init.lua
        case upload = 40      // header {batch, path} | the file's bytes: kept where liberttyd runs → result {ok, path}

        // liberttyd → its guardian (DaemonGuardian), after hello/welcome:
        case keep = 50        // {id, pid, created, command, scrollback, cols, rows, widthPx, heightPx, label}:
                              // hold this session's pty; `ack`, then the master by SCM_RIGHTS
        case update = 51      // {id, cols?, rows?, widthPx?, heightPx?, label?}: what changed since
        case forget = 52      // {id}: it ended
        case standDown = 53   // liberttyd exits on purpose (and its sessions with it, or to a newer one)

        // Daemon → client
        case welcome = 101    // {version, build, pid, features?}
        case attached = 102   // u32 header length | header JSON {id, pid, cols, rows, label?, echo?, canonical?,
                              // recovered?} | snapshot (none when recovered: see `restore`)
        case output = 103     // program output
        case exited = 104     // {status}
        case result = 105     // {ok, error?, …}
        case handoff = 106    // takeover: header | snapshot, then the pty master by SCM_RIGHTS
        case snapshot = 107   // the session as it is now, in place of output the window fell too far
                              // behind to be sent (only to a window that attached with catchUp)
        case event = 108      // what happened in a session (`events`): {event, id, time, …}
        case label = 109      // {label}: the session was named (to the windows showing it)
        case inputMode = 110  // {echo, canonical}: how the terminal hands typing to the program now
        case foreground = 111 // {name, arguments, agent}: the program in front of the session now ("" names: the shell)
        case ptySize = 112    // {cols, rows}: the size its program has now, as the last window to resize set it
        case ports = 113      // SessionPorts: what the session's programs listen on, as liberttyd's scan found
                              // it (only when it changed, and when a window attaches to a session with some)
        case lock = 114       // takeover, asked for with `takeover` {lock: true}: before the first `handoff`, the
                              // older liberttyd's lock — `ack`, then its descriptor by SCM_RIGHTS — held by both
                              // from then on, by the newer one alone once the older exits
    }

    public static let maxFrame = 256 << 20

    /// What a liberttyd handing its sessions to a newer one answers a request
    /// it can't take now (a session to start): ask the newer one in a moment.
    public static let handingOver = "handing over"

    /// liberttyd's socket: `$LIBERTTY_DAEMON_SOCKET`, else liberttyd.sock in a private
    /// directory under the per-user temporary directory.
    public static var socketPath: String {
        if let path = ProcessInfo.processInfo.environment["LIBERTTY_DAEMON_SOCKET"], !path.isEmpty { return path }
        return defaultSocketPath
    }

    public static var usesDefaultSocket: Bool { socketPath == defaultSocketPath }

    static var defaultSocketPath: String {
        #if os(Linux)
        // A private directory in /tmp, as tmux does. Not $XDG_RUNTIME_DIR:
        // systemd deletes it when the last login session ends, which is
        // when Libertty's ssh connections close, and the socket with it.
        return "/tmp/libertty-\(getuid())/liberttyd.sock"
        #else
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count)
        let tmp = n > 0 ? String(cString: buf) : NSTemporaryDirectory()
        return tmp.appendingPath("libertty/liberttyd.sock")
        #endif
    }

    /// Make the socket's directory, private to the user. Nil, or why it
    /// mustn't be used: the default one has to be ours alone — on Linux it's
    /// in /tmp, where another user could make it first, then listen there
    /// in liberttyd's place or link where liberttyd keeps its uploads to
    /// somewhere else. (A socket given in $LIBERTTY_DAEMON_SOCKET is the
    /// user's own choice.)
    @discardableResult
    public static func prepareDirectory(for path: String) -> String? {
        let dir = path.parentPath
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return path == defaultSocketPath ? privacyProblem(dir) : nil
    }

    /// Why `dir` isn't private to this user, as tmux checks its own in /tmp:
    /// it's a link or no directory, another user's, or others may write in
    /// it (and may have left anything there). One others may only look into
    /// is made private. Nil when it's fine.
    static func privacyProblem(_ dir: String) -> String? {
        var st = stat()
        guard lstat(dir, &st) == 0 else { return "can't use \(dir): \(SystemError(errno))" }
        guard Int(st.st_mode) & Int(S_IFMT) == Int(S_IFDIR) else { return "\(dir) isn't a directory of its own (remove it)" }
        guard st.st_uid == getuid() else { return "\(dir) belongs to another user (uid \(st.st_uid)); not using it" }
        guard Int(st.st_mode) & 0o022 == 0 else { return "other users may write in \(dir) (remove it)" }
        if Int(st.st_mode) & 0o077 != 0, chmod(dir, 0o700) != 0 { return "can't make \(dir) private: \(SystemError(errno))" }
        return nil
    }
}

/// Where a liberttyd is and how to reach it: the local socket, or one on
/// another machine through ssh (each connection is an ssh channel to
/// `liberttyd --bridge` there, see RemoteHost in the app).
public struct DaemonAddress: Sendable {
    /// The host's name as the user gave it; empty for this Mac.
    public let host: String
    private let dialer: @Sendable () -> Connection?

    public init(host: String, dial: @escaping @Sendable () -> Connection?) {
        self.host = host
        dialer = dial
    }

    /// This Mac's liberttyd (the socket is looked up at each dial).
    public static let local = DaemonAddress(host: "") { Connection.connect() }

    public var isRemote: Bool { !host.isEmpty }
    public func connect() -> Connection? { dialer() }
}

/// What a new session runs. The app computes all of it (environment, shell
/// integration), so liberttyd only spawns.
public struct CreateRequest: Codable, Sendable {
    public var id: String
    public var executable: String
    public var arguments: [String]
    public var environment: [String: String]
    public var workingDirectory: String
    public var cols: UInt16
    public var rows: UInt16
    public var widthPx: UInt16
    public var heightPx: UInt16
    public var scrollback: Int
    /// Start from liberttyd's own environment and add `environment` to it
    /// (another machine's liberttyd knows its PATH, HOME, …; the app doesn't).
    public var inheritEnvironment: Bool?
    /// The creating window takes a catch-up snapshot mid-stream (`snapshot`)
    /// if it falls too far behind; without it, it's hung up instead.
    public var catchUp: Bool?
    /// Give this session's program a token for OSC 7577 (Program Resume)
    /// and record what it reports. Absent or false: no token, no reports.
    /// A liberttyd from before this key ignores it.
    public var programResume: Bool?

    public init(id: String, executable: String, arguments: [String], environment: [String: String],
                workingDirectory: String, size: GridSize, scrollback: Int, inheritEnvironment: Bool = false) {
        self.id = id
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        cols = size.cols
        rows = size.rows
        widthPx = size.widthPx
        heightPx = size.heightPx
        self.scrollback = scrollback
        self.inheritEnvironment = inheritEnvironment ? true : nil
    }
}

/// One line of `libertty +list-sessions`.
public struct SessionInfo: Codable, Sendable {
    public var id: String
    public var pid: Int32
    public var title: String
    public var workingDirectory: String
    public var cols: UInt16
    public var rows: UInt16
    /// Windows showing it right now.
    public var clients: Int
    public var created: Double
    public var command: String
    /// Its name (`+rename-session`), if it has one.
    public var label: String?

    /// A session's name as it may be kept and shown: one line of at most 256
    /// bytes, whole characters, without control or invisible formatting
    /// characters (it comes from programs, and shows in tab titles) — the
    /// joiner inside an emoji excepted. The standard library only: liberttyd
    /// on Linux has no Foundation strings.
    public static func cleanLabel(_ text: String) -> String {
        let visible = String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: false
            case .format: scalar.value == 0x200D
            default: true
            }
        }))
        var label = "", bytes = 0
        for character in visible.drop(while: \.isWhitespace) {
            bytes += character.utf8.count
            if bytes > 256 { break }
            label.append(character)
        }
        while label.last?.isWhitespace == true { label.removeLast() }
        return label
    }

    /// The local directory in an OSC 7 `file://host/path` report (or a bare path).
    public static func directory(fromPwd raw: String) -> String? {
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("file://") { return fileURL(raw)?.path }
        return raw.hasPrefix("/") ? raw : nil
    }

    /// An OSC 7 `file://host/path`, taken apart by hand. Shells send the path
    /// as it is, with only `%` and spaces encoded: `URL(string:)` reads a `#`
    /// or `?` in a folder's name as the URL's fragment or query, and with any
    /// non-ASCII in it ("我的 文档") encodes the whole string again, `%20` too.
    public static func fileURL(_ raw: String) -> (host: String, path: String)? {
        guard raw.hasPrefix("file://") else { return nil }
        let rest = raw.dropFirst("file://".count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let encoded = String(rest[slash...])
        return (String(rest[..<slash]), percentDecoded(encoded) ?? encoded)
    }

    /// `%XX` back to bytes, read as UTF-8; nil for a stray `%` or bytes that
    /// aren't UTF-8. (By hand: FoundationEssentials, liberttyd's on Linux,
    /// has no `removingPercentEncoding`.)
    public static func percentDecoded(_ s: String) -> String? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(s.utf8.count)
        var it = s.utf8.makeIterator()
        func hex(_ c: UInt8) -> UInt8? {
            switch c {
            case 0x30...0x39: c - 0x30
            case 0x41...0x46: c - 0x41 + 10
            case 0x61...0x66: c - 0x61 + 10
            default: nil
            }
        }
        while let c = it.next() {
            guard c == 0x25 else { bytes.append(c); continue }
            guard let a = it.next().flatMap(hex), let b = it.next().flatMap(hex) else { return nil }
            bytes.append(a << 4 | b)
        }
        // Bytes that aren't UTF-8 come out as U+FFFD: then not the same bytes.
        let text = String(decoding: bytes, as: UTF8.self)
        return text.utf8.elementsEqual(bytes) ? text : nil
    }
}

/// One line of `libertty +clients`: a connection to liberttyd other than
/// the asker's — a window showing a session, `+events` or `+wait`, or a Mac
/// reaching a host's liberttyd through `liberttyd --bridge`.
public struct ConnectedClient: Codable, Sendable {
    /// The process at the other end (on a host: the ssh bridge's); 0 when
    /// the system didn't say.
    public var pid: Int32
    /// That process's name.
    public var process: String
    /// What it said it is, in `hello` (`cli +events`); nil if it didn't.
    public var client: String?
    /// When it connected (seconds since 1970).
    public var since: Double
    /// The session it shows (a window's connection carries one session).
    public var session: String?
    /// It follows `+events`.
    public var listening: Bool
    /// Sessions it waits on (`+wait`).
    public var waiting: [String]

    public init(pid: Int32, process: String, client: String? = nil, since: Double, session: String? = nil,
                listening: Bool = false, waiting: [String] = []) {
        self.pid = pid
        self.process = process
        self.client = client
        self.since = since
        self.session = session
        self.listening = listening
        self.waiting = waiting
    }
}

/// A framed, bidirectional connection. Sends may come from any thread (they
/// are serialized); receiving belongs to one thread at a time.
public final class Connection {
    public let fd: Int32
    private let sendLock = NSLock()
    private var closed = false
    private let closeLock = NSLock()

    public init(fd: Int32) { self.fd = fd }

    deinit {
        sysClose(fd)
        storage.deallocate()
    }

    /// Connect to liberttyd (nil if nothing listens there).
    public static func connect(to path: String = Wire.socketPath) -> Connection? {
        let fd = libertty_sock_connect(path)
        return fd >= 0 ? Connection(fd: fd) : nil
    }

    /// Hang up: a blocked receive returns, sends fail. The descriptor itself
    /// closes with the object, so a reader still using it never sees a reused number.
    public func close() {
        closeLock.lock()
        defer { closeLock.unlock() }
        guard !closed else { return }
        closed = true
        sysShutdown(fd)
    }

    /// Give up after `seconds` blocked in one send (a hung peer), or never with 0.
    public func setSendTimeout(_ seconds: Double) {
        var tv = Self.timeout(seconds)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    public func setReceiveTimeout(_ seconds: Double) {
        var tv = Self.timeout(seconds)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    /// `seconds` as a socket timeout. What isn't a time to wait at all
    /// (`--timeout inf`, a huge number, a negative one) waits forever, as 0
    /// does: Int() would trap on it.
    private static func timeout(_ seconds: Double) -> timeval {
        guard seconds.isFinite, seconds > 0, seconds < 1e9 else { return timeval(tv_sec: 0, tv_usec: 0) }
        let whole = Int(seconds)
        return timeval(tv_sec: whole, tv_usec: suseconds_t((seconds - Double(whole)) * 1e6))
    }

    public func setBufferSizes(_ bytes: Int32) {
        var size = bytes
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
    }

    // MARK: Sending

    /// False, and nothing sent, for a frame bigger than Wire.maxFrame: the
    /// other side would take it for garbage and hang up. False too when the
    /// write fails (a send timeout, the peer gone): then this side hangs up,
    /// since part of the frame may have gone, and a frame after it would be
    /// read from the middle of this one.
    @discardableResult
    public func send(_ kind: Wire.Kind, _ payload: UnsafeRawBufferPointer) -> Bool {
        guard payload.count < Wire.maxFrame else { return false }
        var header = [UInt8](repeating: 0, count: 5)
        let length = UInt32(payload.count + 1)
        withUnsafeBytes(of: length.littleEndian) { for i in 0..<4 { header[i] = $0[i] } }
        header[4] = kind.rawValue
        sendLock.lock()
        defer { sendLock.unlock() }
        let sent: Bool
        if payload.count <= 1 << 14 {
            // One write for small messages (keystrokes, control).
            header.append(contentsOf: payload)
            sent = header.withUnsafeBytes { writeAll($0) }
        } else {
            sent = header.withUnsafeBytes { writeAll($0) } && writeAll(payload)
        }
        if !sent { close() }
        return sent
    }

    @discardableResult
    public func send(_ kind: Wire.Kind, _ data: Data = Data()) -> Bool {
        data.withUnsafeBytes { send(kind, $0) }
    }

    @discardableResult
    public func send(_ kind: Wire.Kind, json: [String: Any]) -> Bool {
        send(kind, (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8))
    }

    @discardableResult
    public func send<T: Encodable>(_ kind: Wire.Kind, encoding value: T) -> Bool {
        send(kind, (try? JSONEncoder().encode(value)) ?? Data("{}".utf8))
    }

    /// A header JSON and a binary body in one frame (attached, handoff).
    @discardableResult
    public func send(_ kind: Wire.Kind, header: [String: Any], body: UnsafeRawBufferPointer) -> Bool {
        send(kind, Self.headed(header, body: body))
    }

    /// The payload of a header-and-body frame: u32 header length, the
    /// header's JSON, the body.
    public static func headed(_ header: [String: Any], body: UnsafeRawBufferPointer) -> Data {
        let json = (try? JSONSerialization.data(withJSONObject: header)) ?? Data("{}".utf8)
        var frame = Data(capacity: 4 + json.count + body.count)
        withUnsafeBytes(of: UInt32(json.count).littleEndian) { frame.append(contentsOf: $0) }
        frame.append(json)
        frame.append(contentsOf: body)
        return frame
    }

    /// Pass a descriptor (SCM_RIGHTS), serialized with the frames.
    public func sendDescriptor(_ descriptor: Int32) -> Bool {
        sendLock.lock()
        defer { sendLock.unlock() }
        return libertty_sock_send_fd(fd, descriptor) == 0
    }

    private func writeAll(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard var p = bytes.baseAddress else { return true }
        var left = bytes.count
        while left > 0 {
            let n = sysWrite(fd, p, left)
            if n > 0 {
                p += n
                left -= n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }

    // MARK: Receiving

    public struct Frame {
        public let kind: Wire.Kind
        public let payload: Data

        public var json: [String: Any] {
            (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] ?? [:]
        }

        public func decode<T: Decodable>(_ type: T.Type) -> T? { try? JSONDecoder().decode(type, from: payload) }

        /// Split an attached/handoff payload into its header and body.
        public var headerAndBody: ([String: Any], Data)? {
            guard payload.count >= 4 else { return nil }
            let n = Int(payload.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) })
            guard 4 + n <= payload.count else { return nil }
            let base = payload.startIndex
            let header = (try? JSONSerialization.jsonObject(with: payload[(base + 4)..<(base + 4 + n)])) as? [String: Any] ?? [:]
            return (header, Data(payload[(base + 4 + n)...]))
        }
    }

    // Received bytes not yet consumed are storage[head..<tail].
    private static let initialCapacity = 1 << 19
    /// Grown past this, the buffer goes back to its first size once empty.
    private static let keptCapacity = 8 << 20
    private var storage = UnsafeMutableRawPointer.allocate(byteCount: Connection.initialCapacity, alignment: 16)
    private var capacity = Connection.initialCapacity
    private var head = 0
    private var tail = 0

    /// Block until a whole frame arrives; nil when the peer is gone (or on a
    /// timeout set with `setReceiveTimeout`).
    public func receive() -> Frame? {
        while true {
            if let (kind, payload) = nextBuffered() {
                return Frame(kind: kind, payload: Data(payload))
            }
            if !fill() { return nil }
        }
    }

    /// Block until at least one frame is in, then hand over every complete
    /// frame buffered, without copying (the pointer is valid during the call).
    /// Returns false once the peer is gone.
    public func receiveFrames(_ body: (Wire.Kind, UnsafeRawBufferPointer) -> Void) -> Bool {
        var any = false
        while true {
            while let (kind, payload) = nextBuffered() {
                body(kind, payload)
                any = true
            }
            if any { return true }
            if !fill() { return false }
        }
    }

    /// Read whatever is available (blocking once). False at end of stream.
    private func fill() -> Bool {
        if head == tail {
            head = 0
            tail = 0
            // Emptied after a big frame (a snapshot, up to hundreds of MB):
            // give that back rather than keep it for the connection's life.
            if capacity > Self.keptCapacity {
                storage.deallocate()
                storage = UnsafeMutableRawPointer.allocate(byteCount: Self.initialCapacity, alignment: 16)
                capacity = Self.initialCapacity
            }
        }
        // Room for the frame in progress (and a decent read).
        var needed = 1 << 16
        if tail - head >= 4 {
            let length = Int(UInt32(littleEndian: storage.loadUnaligned(fromByteOffset: head, as: UInt32.self)))
            needed = max(needed, 4 + min(length, Wire.maxFrame) - (tail - head))
        }
        if capacity - tail < needed {
            if head > 0 {
                memmove(storage, storage + head, tail - head)
                tail -= head
                head = 0
            }
            if capacity - tail < needed {
                let grown = max(capacity * 2, tail + needed)
                let bigger = UnsafeMutableRawPointer.allocate(byteCount: grown, alignment: 16)
                bigger.copyMemory(from: storage, byteCount: tail)
                storage.deallocate()
                storage = bigger
                capacity = grown
            }
        }
        var n = 0
        repeat { n = sysRead(fd, storage + tail, capacity - tail) } while n < 0 && errno == EINTR
        guard n > 0 else { return false }
        tail += n
        return true
    }

    private func nextBuffered() -> (Wire.Kind, UnsafeRawBufferPointer)? {
        while tail - head >= 5 {
            let length = Int(UInt32(littleEndian: storage.loadUnaligned(fromByteOffset: head, as: UInt32.self)))
            guard length >= 1, length <= Wire.maxFrame else {
                // Garbage: hang up; the caller sees the end of the stream next.
                head = tail
                sysShutdown(fd)
                return nil
            }
            guard tail - head >= 4 + length else { return nil }
            let kindByte = storage.load(fromByteOffset: head + 4, as: UInt8.self)
            let payload = UnsafeRawBufferPointer(start: storage + head + 5, count: length - 1)
            head += 4 + length
            if let kind = Wire.Kind(rawValue: kindByte) { return (kind, payload) }
        }
        return nil
    }

    /// Whether received bytes are still waiting to be parsed (a passed
    /// descriptor can only be taken when none are).
    public var hasBufferedBytes: Bool { tail > head }

    /// Receive a passed descriptor. Only valid when no frame bytes are
    /// buffered beyond the point the peer sent it.
    public func receiveDescriptor() -> Int32? {
        let fd = libertty_sock_recv_fd(self.fd)
        return fd >= 0 ? fd : nil
    }
}
