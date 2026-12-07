import CLua
import Foundation
import LiberttyCore

/// `libertty +do`: Lua 5.4 (Sources/CLua) in the app binary, driven by `LuaCLI`.
/// A script is untrusted text: it never gets to end the process by itself
/// (no `os.exit`, no `io.popen`, no `os.execute`), every call into Lua is
/// protected, its memory is capped, and what it hands back or a program
/// prints is capped too.

// MARK: - Errors

/// What a script is told went wrong, in its own words.
struct LuaError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

// MARK: - JSON

/// Lua values as JSON: what `libertty.json` works on, what `libertty.call`
/// answers with, and what a script returns.
///
/// A table is an array when its keys are exactly 1…n, else an object with its
/// integer keys spelled as decimal strings; an empty table is `{}`. `null` is
/// nil in an object (the key is left out) and `libertty.json.null` in an array.
enum LuaJSON {
    /// No text this long: a script's answer, a program's output, a file, an argument.
    static let maxBytes = 16 << 20
    /// Deeper nesting than this isn't walked: a script can nest without end, a Swift stack can't.
    static let maxDepth = 64
    /// The one light userdata that stands for `null` in an array (`libertty.json.null`).
    static let null = UnsafeMutableRawPointer(bitPattern: 1)!

    /// How much has been walked so far; what passes `maxBytes` is an error, not a result.
    final class Budget {
        private(set) var bytes = 0
        func charge(_ n: Int) throws {
            bytes += n
            guard bytes <= LuaJSON.maxBytes else { throw LuaError("more than \(LuaJSON.maxBytes >> 20) MB of data") }
        }
    }

    static func text(_ value: Any, pretty: Bool) throws -> String {
        try write(value, indent: pretty ? "" : nil, depth: 0, budget: Budget())
    }

    private static func write(_ value: Any, indent: String?, depth: Int, budget: Budget) throws -> String {
        guard depth <= maxDepth else { throw LuaError("nested too deeply for JSON") }
        let out: String
        switch value {
        case is NSNull: out = "null"
        case let n as NSNumber:
            // NSNumber before String etc.: a Swift Bool is an NSNumber, and so is every number.
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                out = n.boolValue ? "true" : "false"
            } else if String(cString: n.objCType) == "f" || String(cString: n.objCType) == "d" {
                let d = n.doubleValue
                guard d.isFinite else { throw LuaError("\(d) has no JSON form") }
                out = String(d)
            } else {
                out = String(n.int64Value)
            }
        case let s as String: out = try quote(s, budget)
        case let a as [Any]:
            if a.isEmpty { out = "[]" } else {
                let inner = indent.map { $0 + "  " }
                let items = try a.map { try write($0, indent: inner, depth: depth + 1, budget: budget) }
                out = items.isEmpty ? "[]" : (indent == nil ? "[" + items.joined(separator: ",") + "]"
                    : "[\n" + inner! + items.joined(separator: ",\n" + inner!) + "\n" + indent! + "]")
            }
        case let o as [String: Any]:
            if o.isEmpty { out = "{}" } else {
                let inner = indent.map { $0 + "  " }
                let items = try o.keys.sorted().map { key in
                    try quote(key, budget) + (indent == nil ? ":" : ": ")
                        + write(o[key]!, indent: inner, depth: depth + 1, budget: budget)
                }
                out = items.isEmpty ? "{}" : (indent == nil ? "{" + items.joined(separator: ",") + "}"
                    : "{\n" + inner! + items.joined(separator: ",\n" + inner!) + "\n" + indent! + "}")
            }
        default: throw LuaError("a \(type(of: value)) has no JSON form")
        }
        try budget.charge(out.utf8.count)
        return out
    }

    static func quote(_ s: String, _ budget: Budget? = nil) throws -> String {
        try budget?.charge(s.utf8.count + 2)
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{8}": out += "\\b"
            case "\u{c}": out += "\\f"
            case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    // MARK: Lua ↔ Swift

    /// The Lua string at `idx` ("" when it is none).
    static func string(_ L: OpaquePointer, _ idx: Int32) -> String {
        var length = 0
        guard let p = lua_tolstring(L, idx, &length) else { return "" }
        return String(decoding: UnsafeRawBufferPointer(start: p, count: length), as: UTF8.self)
    }

    static func pushString(_ L: OpaquePointer, _ s: String) {
        let bytes = Array(s.utf8)
        if bytes.isEmpty { lua_pushlstring(L, "", 0); return }
        bytes.withUnsafeBufferPointer { _ = lua_pushlstring(L, UnsafeRawPointer($0.baseAddress), $0.count) }
    }

    /// The value at `idx` as something `text` can write.
    static func value(_ L: OpaquePointer, _ idx: Int32, depth: Int = 0, budget: Budget) throws -> Any {
        guard depth <= maxDepth else { throw LuaError("nested too deeply for JSON") }
        switch lua_type(L, idx) {
        case LUA_TNIL, LUA_TNONE: return NSNull()
        case LUA_TBOOLEAN: return lua_toboolean(L, idx) != 0
        case LUA_TNUMBER:
            if lua_isinteger(L, idx) != 0 { return Int(lua_tointegerx(L, idx, nil)) }
            return lua_tonumberx(L, idx, nil)
        case LUA_TSTRING:
            var length = 0
            guard let p = lua_tolstring(L, idx, &length) else { return "" }
            try budget.charge(length + 2)
            return String(decoding: UnsafeRawBufferPointer(start: p, count: length), as: UTF8.self)
        case LUA_TTABLE:
            let table = lua_absindex(L, idx)
            guard lua_checkstack(L, 8) != 0 else { throw LuaError("out of Lua stack space") }
            var numbers: [Int: Any] = [:], strings: [String: Any] = [:]
            lua_pushnil(L)
            while lua_next(L, table) != 0 {
                // The key is at -2, the value at -1.
                switch lua_type(L, -2) {
                case LUA_TSTRING:
                    try budget.charge(4)
                    strings[string(L, -2)] = try value(L, -1, depth: depth + 1, budget: budget)
                case LUA_TNUMBER where lua_isinteger(L, -2) != 0:
                    try budget.charge(4)
                    numbers[Int(lua_tointegerx(L, -2, nil))] = try value(L, -1, depth: depth + 1, budget: budget)
                default:
                    lua_settop(L, -3)
                    throw LuaError("a table's keys must be strings or integers to be JSON")
                }
                lua_settop(L, -2)
            }
            if strings.isEmpty {
                let n = numbers.count
                if n == 0 { return [String: Any]() }
                if n == Int(lua_rawlen(L, table)), (1...n).allSatisfy({ numbers[$0] != nil }) {
                    return (1...n).map { numbers[$0]! }
                }
            }
            var out = strings
            for (key, v) in numbers { out[String(key)] = v }
            return out
        case LUA_TLIGHTUSERDATA where lua_touserdata(L, idx) == null: return NSNull()
        default: throw LuaError("a Lua \(kind(lua_type(L, idx))) has no JSON form")
        }
    }

    private static func kind(_ type: Int32) -> String {
        switch type {
        case LUA_TFUNCTION: return "function"
        case LUA_TUSERDATA: return "userdata"
        case LUA_TTHREAD: return "thread"
        default: return "value"
        }
    }

    /// Push `value` (what `JSONSerialization` reads, or what `value` made): nil for a null in an object.
    static func push(_ L: OpaquePointer, _ value: Any?, depth: Int = 0) throws {
        guard depth <= maxDepth else { throw LuaError("nested too deeply") }
        switch value {
        case nil: lua_pushnil(L)
        case is NSNull: lua_pushlightuserdata(L, null)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { lua_pushboolean(L, n.boolValue ? 1 : 0) }
            else if String(cString: n.objCType) == "f" || String(cString: n.objCType) == "d" { lua_pushnumber(L, n.doubleValue) }
            else if String(cString: n.objCType) == "Q", n.uint64Value > UInt64(Int64.max) { lua_pushnumber(L, n.doubleValue) }
            else { lua_pushinteger(L, lua_Integer(n.int64Value)) }
        case let s as String: pushString(L, s)
        case let a as [Any]:
            guard lua_checkstack(L, 4) != 0 else { throw LuaError("out of Lua stack space") }
            lua_createtable(L, Int32(a.count), 0)
            for (i, v) in a.enumerated() {
                try push(L, v, depth: depth + 1)
                lua_rawseti(L, -2, lua_Integer(i + 1))
            }
        case let o as [String: Any]:
            guard lua_checkstack(L, 4) != 0 else { throw LuaError("out of Lua stack space") }
            lua_createtable(L, 0, Int32(o.count))
            for (key, v) in o where !(v is NSNull) {
                try push(L, v, depth: depth + 1)
                lua_setfield(L, -2, key)
            }
        default: throw LuaError("a \(type(of: value!)) can't be passed to Lua")
        }
    }
}

// MARK: - Events

/// Where `libertty.on` and `libertty.wait` get their events (liberttyd's `events` stream).
protocol LuaEventSource: AnyObject {
    /// Open the stream; nil once it's open, or why it can't be.
    func open() -> String?
    /// The next event, or nil when none comes within `seconds` (which is never 0) or the stream is gone.
    func next(within seconds: Double) -> [String: Any]?
    /// Whether the stream has ended (liberttyd went away).
    var isGone: Bool { get }
}

/// liberttyd's `events` stream: every kind, filtered here.
final class DaemonEventSource: LuaEventSource {
    private let address: DaemonAddress
    private var connection: Connection?
    private(set) var isGone = false

    init(address: DaemonAddress) { self.address = address }

    var unreachable: String {
        address.isRemote ? "can't reach liberttyd on \(address.host)" : "liberttyd isn't running"
    }

    func open() -> String? {
        if connection != nil { return nil }
        if isGone { return "liberttyd went away" }
        guard let c = address.connect() else { return unreachable }
        c.setReceiveTimeout(5)
        c.send(.hello, json: ["version": Wire.version, "client": "cli +do"])
        guard let welcome = c.receive(), welcome.kind == .welcome else { return "liberttyd didn't answer" }
        guard (welcome.json["features"] as? [String] ?? []).contains("events") else {
            return "this liberttyd has no events; restart Libertty to update it"
        }
        c.send(.events, json: [:])
        guard let answer = c.receive(), answer.json["ok"] as? Bool == true else { return "liberttyd didn't start the events" }
        connection = c
        return nil
    }

    func next(within seconds: Double) -> [String: Any]? {
        guard let c = connection else { isGone = true; return nil }
        // One frame per call: a receive that went on until it timed out would take the frames
        // after the first and drop them. Nothing within the time is a timeout, not a hang-up.
        let end = Date().addingTimeInterval(seconds)
        while true {
            // One read can bring several frames; the connection keeps the others for the next
            // call, and `poll` can't see those (they are no longer in the socket). Take them first.
            if !c.hasBufferedBytes {
                var pfd = pollfd(fd: c.fd, events: Int16(POLLIN), revents: 0)
                let left = end.timeIntervalSinceNow
                if left <= 0 { return nil }
                let ms = Int32(max(1, min(left, 3600) * 1000))
                let ready = poll(&pfd, 1, ms)
                if ready == 0 { return nil }
                if ready < 0 {
                    if errno == EINTR { continue }
                    connection = nil
                    isGone = true
                    return nil
                }
            }
            c.setReceiveTimeout(5)
            guard let frame = c.receive() else {
                // Ready, yet no frame: the peer went away (or stopped mid-frame).
                connection = nil
                isGone = true
                return nil
            }
            if frame.kind == .event, let event = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any] {
                return event
            }
        }
    }
}

// MARK: - Output

/// What a script prints and what `libertty` prints about it. By `write(2)`, not
/// `FileHandle`: a script may close stdout (`io.close(io.stdout)`), which makes
/// FileHandle's `write` throw — an uncaught trap that would end the process.
/// And on our own copies of the descriptors, taken before the script runs: once
/// it closes 1 or 2, the next pipe or socket opened here would be given that
/// number, and the script's `print` would write into it.
enum LuaOutput {
    nonisolated(unsafe) private static var out: Int32 = -1
    nonisolated(unsafe) private static var err: Int32 = -1

    /// Take the copies (once). Called before a script runs; until then, and if a
    /// copy can't be had, the standard descriptors are written to.
    static func prepare() {
        guard out < 0 else { return }
        let o = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, 10)
        let e = fcntl(STDERR_FILENO, F_DUPFD_CLOEXEC, 10)
        out = o >= 0 ? o : STDOUT_FILENO
        err = e >= 0 ? e : STDERR_FILENO
    }

    @discardableResult
    private static func write(_ text: String, to fd: Int32) -> Bool {
        var bytes = Array(text.utf8)
        var offset = 0
        while offset < bytes.count {
            let n = bytes.withUnsafeMutableBytes { Darwin.write(fd, $0.baseAddress! + offset, $0.count - offset) }
            if n > 0 { offset += n }
            else if n < 0 && errno == EINTR { continue }
            else { break }
        }
        return offset == bytes.count
    }

    @discardableResult
    static func write(_ text: String) -> Bool { write(text, to: out >= 0 ? out : STDOUT_FILENO) }

    static func error(_ message: String) {
        write("libertty: " + message + "\n", to: err >= 0 ? err : STDERR_FILENO)
    }
}

// MARK: - The runtime

/// One script: the `libertty` table, the timers and handlers it registers, and
/// the loop that runs them until nothing is left to run.
final class LuaRuntime {
    /// How a script ended.
    enum Outcome {
        /// It returned; what it returned as JSON, if anything.
        case finished(String?)
        /// It called `libertty.stop(code)`; what it returned as JSON, if anything.
        case stopped(Int32, String?)
        /// It failed, or returned what has no JSON form.
        case failed(String)
        /// liberttyd went away while it was listening.
        case gone
    }

    static let eventKinds = ["session-started", "session-ended", "command-started", "command-finished", "prompt", "title",
                             "directory", "label", "input-mode", "bell", "status", "ports", "program"]
    static let methods = ["list", "capture", "send", "sendKey", "kill", "rename", "listPorts", "info", "clients", "wait"]
    static let maxTimers = 1024
    /// The most a script's own data may take (the allocator refuses more: "not enough memory", not a crash).
    static let maxMemory = 256 << 20

    private struct Timer {
        let id: Int
        var due: Date
        /// How often it repeats (`every`), or nil for `after`.
        let interval: Double?
        let ref: Int32
    }

    /// What the allocator is told; a plain C struct so the Lua allocator can hold it.
    struct Heap {
        var used = 0
        var limit = LuaRuntime.maxMemory
    }

    private enum Step { case stopped, idle, timeout, gone, event([String: Any]) }

    private let L: OpaquePointer!
    private let heap: UnsafeMutablePointer<Heap>
    private let address: DaemonAddress
    private let events: LuaEventSource
    private let pretty: Bool
    private var handlers: [String: [Int32]] = [:]
    private var timers: [Timer] = []
    private var nextTimer = 0
    private var stopCode: Int32?
    private var printed = 0

    /// `--for`: when the script is given up on, wherever it is (checked in the hook, and between steps).
    private nonisolated(unsafe) static var deadline: Date?
    /// The program `libertty.exec` is running, while it is (`giveUp` ends it).
    private nonisolated(unsafe) static var child: pid_t = 0

    init(address: DaemonAddress, arguments: [String: Any] = [:], session: String? = nil,
         pretty: Bool = false, deadline: Date? = nil, events: LuaEventSource? = nil,
         memoryLimit: Int = LuaRuntime.maxMemory) {
        self.address = address
        self.events = events ?? DaemonEventSource(address: address)
        self.pretty = pretty
        Self.deadline = deadline
        heap = UnsafeMutablePointer<Heap>.allocate(capacity: 1)
        heap.initialize(to: Heap(used: 0, limit: memoryLimit))
        let alloc: lua_Alloc = { ud, block, osize, nsize in
            let heap = ud!.assumingMemoryBound(to: Heap.self)
            if nsize == 0 {
                free(block)
                heap.pointee.used -= osize
                return nil
            }
            let used = heap.pointee.used + nsize - osize
            guard used <= heap.pointee.limit, let grown = realloc(block, nsize) else { return nil }
            heap.pointee.used = used
            return grown
        }
        L = lua_newstate(alloc, UnsafeMutableRawPointer(heap))
        guard L != nil else { return }
        LuaOutput.prepare()
        lua_atpanic(L) { _ in
            // An error outside every protected call: Lua would abort() if this returned.
            LuaOutput.error("the script failed outside any call")
            exit(CLI.ExitCode.failure)
        }
        install(arguments: arguments, session: session)
        if deadline != nil { lua_sethook(L, Self.deadlineHook, LUA_MASKCOUNT, 10_000) }
    }

    deinit {
        if L != nil { lua_close(L) }
        heap.deallocate()
        Self.deadline = nil
    }

    // MARK: Running

    /// Load and run `code` (a chunk named `name`: "@file", "=stdin", "=(command line)"), then
    /// run its timers and event handlers until none is left, it stops itself, or liberttyd goes away.
    func run(code: String, name: String) -> Outcome {
        guard L != nil else { return .failed("out of memory") }
        let bytes = Array(code.utf8)
        let loaded = name.withCString { n in
            bytes.withUnsafeBufferPointer { luaL_loadbufferx(L, UnsafeRawPointer($0.baseAddress), $0.count, n, "t") }
        }
        guard loaded == LUA_OK else { return .failed(message()) }
        let status = lua_pcallk(L, 0, 1, 0, 0, nil)
        guard status == LUA_OK || stopCode != nil else { return .failed(message()) }
        var json: String?
        if status == LUA_OK, lua_type(L, -1) != LUA_TNIL {
            do { json = try LuaJSON.text(LuaJSON.value(L, -1, budget: .init()), pretty: pretty) }
            catch { lua_settop(L, 0); return .failed("\(error)") }
        }
        lua_settop(L, 0)
        // `libertty.stop` in a timer or handler (or in a `wait` that a stop cut short) ends the
        // script with its status; what it returned still comes out.
        if let stopCode { return .stopped(stopCode, json) }
        while !timers.isEmpty || !handlers.isEmpty {
            switch step(match: nil, until: nil) {
            case .stopped: return .stopped(stopCode ?? 0, json)
            case .gone: return .gone
            case .idle, .timeout, .event: continue
            }
        }
        return .finished(json)
    }

    /// What waits for the next thing to happen: a timer that's due, then an event
    /// (the first `match` accepts, if given; the others go to the handlers).
    private func step(match: (([String: Any]) -> Bool)?, until: Date?) -> Step {
        while true {
            if stopCode != nil { return .stopped }
            checkDeadline()
            guard fireTimers() else { return .stopped }
            var wake = until
            if let next = timers.map(\.due).min(), wake == nil || next < wake! { wake = next }
            if let deadline = Self.deadline, wake == nil || deadline < wake! { wake = deadline }
            let now = Date()
            if let wake, wake <= now {
                if let until, until <= now { return .timeout }
                continue  // a timer is due (or --for ran out: the check at the top)
            }
            if match != nil || !handlers.isEmpty {
                if events.isGone { return .gone }
                // (An hour at most, so a hung-up stream is noticed even with nothing to wake for.)
                let within = wake.map { max(0.001, $0.timeIntervalSince(now)) } ?? 3600
                if let event = events.next(within: within) {
                    // The handlers see every event, the one `wait` asked for included; then `wait` gets it.
                    if dispatch(event) { return .stopped }
                    if let match, match(event) { return .event(event) }
                    continue
                }
                if events.isGone { return .gone }
                continue
            }
            guard let wake else { return .idle }
            Thread.sleep(until: wake)
        }
    }

    /// Run the timers that are due; false when one of them stopped the script.
    private func fireTimers() -> Bool {
        while let i = timers.firstIndex(where: { $0.due <= Date() }) {
            checkDeadline()
            let timer = timers.remove(at: i)
            if let interval = timer.interval {
                // Keep the cadence: a callback slower than the interval skips what it missed.
                var due = timer.due.addingTimeInterval(interval)
                let now = Date()
                if due <= now { due = timer.due.addingTimeInterval(interval * ceil(now.timeIntervalSince(timer.due) / interval)) }
                timers.append(Timer(id: timer.id, due: due, interval: interval, ref: timer.ref))
            }
            lua_rawgeti(L, Self.registry, lua_Integer(timer.ref))
            let status = lua_pcallk(L, 0, 0, 0, 0, nil)
            // A one-shot timer is released only now that it has run: released first, the
            // callback would be called as nil. (It isn't in `timers` meanwhile, so
            // `libertty.cancel` can't release it under us.)
            if timer.interval == nil { luaL_unref(L, Self.registry, timer.ref) }
            if status != LUA_OK { LuaOutput.error("timer \(timer.id): " + message()) }
            if stopCode != nil { return false }
        }
        return true
    }

    /// Hand `event` to the handlers registered for its kind; true when one of them stopped the script.
    private func dispatch(_ event: [String: Any]) -> Bool {
        guard let kind = event["event"] as? String, let refs = handlers[kind], !refs.isEmpty else { return false }
        let base = lua_gettop(L)
        for ref in refs {
            lua_rawgeti(L, Self.registry, lua_Integer(ref))
            // The event as its table; nil if it can't be one, so that the handler is still called.
            // It must be the one thing above the function: `lua_pcallk` takes what is `nargs + 1`
            // from the top as the function, so a nil pushed before the table would be called instead.
            do { try LuaJSON.push(L, event) } catch { lua_pushnil(L) }
            if lua_pcallk(L, 1, 0, 0, 0, nil) != LUA_OK { LuaOutput.error("handler for \(kind): " + message()) }
            lua_settop(L, base)
            if stopCode != nil { return true }
        }
        return false
    }

    /// The error at the top of the stack, with where it came from; takes it off the stack.
    private func message() -> String {
        var length = 0
        let text: String
        if let p = lua_tolstring(L, -1, &length) {
            text = String(decoding: UnsafeRawBufferPointer(start: p, count: length), as: UTF8.self)
        } else {
            text = "an error that isn't a string"
        }
        lua_settop(L, -2)
        return text + traceback()
    }

    private func traceback() -> String {
        var out = "", level: Int32 = 1
        var ar = lua_Debug()
        while level < 12, lua_getstack(L, level, &ar) != 0 {
            lua_getinfo(L, "Slnt", &ar)
            let source = ar.source.map { String(cString: $0) } ?? "?"
            let where_ = (source.hasPrefix("=") || source.hasPrefix("@")) ? String(source.dropFirst()) : source
            let name = ar.name.map { String(cString: $0) } ?? (ar.what.map { String(cString: $0) } ?? "?")
            out += "\n\t\(where_):\(ar.currentline): in \(name)"
            level += 1
        }
        return out.isEmpty ? "" : "\nstack traceback:" + out
    }

    // MARK: Time

    /// `--for` ran out: nothing a script does can put it off.
    private static func giveUp() {
        if child > 0 {
            // As a timeout does: ask, then insist. (The program itself, not what it started.)
            kill(child, SIGTERM)
            var status: Int32 = 0
            for _ in 0..<20 where waitpid(child, &status, WNOHANG) == 0 { usleep(10_000) }
            if waitpid(child, &status, WNOHANG) == 0 { kill(child, SIGKILL) }
        }
        LuaOutput.error("out of time (--for)")
        exit(CLI.ExitCode.timeout)
    }

    private static let deadlineHook: lua_Hook = { _, _ in
        if let deadline = LuaRuntime.deadline, Date() >= deadline { LuaRuntime.giveUp() }
    }

    private func checkDeadline() {
        if let deadline = Self.deadline, Date() >= deadline { Self.giveUp() }
    }

    private func sleep(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while true {
            checkDeadline()
            let left = end.timeIntervalSinceNow
            if left <= 0 { return }
            Thread.sleep(forTimeInterval: min(left, 0.1))
        }
    }

    // MARK: liberttyd

    /// `libertty.call`: the method's answer, or nil and why not.
    private func call(_ method: String, _ args: [String: Any]) throws -> ([String: Any]?, String?) {
        guard Self.methods.contains(method) else {
            throw LuaError("unknown method \(method): \(Self.methods.joined(separator: ", "))")
        }
        func id() throws -> String {
            guard let id = args["id"] as? String, !id.isEmpty else { throw LuaError("\(method): id is a session's ID") }
            return id
        }
        func text(_ key: String) throws -> String {
            guard let s = args[key] as? String else { throw LuaError("\(method): \(key) is a string") }
            return s
        }
        var request: [String: Any] = [:]
        let kind: Wire.Kind
        // What the request needs of liberttyd (an older one doesn't know it).
        let feature: String?
        switch method {
        case "list": (kind, feature) = (.list, nil)
        case "capture":
            let format = args["format"] as? String ?? "plain"
            guard ["plain", "ansi", "html"].contains(format) else { throw LuaError("capture: format is plain, ansi or html") }
            (kind, feature) = (.capture, nil)
            request = ["id": try id(), "scrollback": args["scrollback"] as? Bool ?? false, "format": format]
        case "send":
            (kind, feature) = (.send, nil)
            request = ["id": try id(), "text": try text("text")]
        case "sendKey":
            guard let keys = args["keys"] as? [Any], !keys.isEmpty, keys.allSatisfy({ $0 is String }) else {
                throw LuaError("sendKey: keys is a list of key names")
            }
            (kind, feature) = (.sendKey, "sendKey")
            request = ["id": try id(), "keys": keys]
        case "kill":
            (kind, feature) = (.kill, nil)
            request = ["id": try id()]
        case "rename":
            (kind, feature) = (.rename, "label")
            request = ["id": try id(), "label": try text("label")]
        case "listPorts":
            (kind, feature) = (.listPorts, "ports")
            if let one = args["id"] {
                guard let s = one as? String, !s.isEmpty else { throw LuaError("listPorts: id is a session's ID") }
                request["id"] = s
            }
        case "info": (kind, feature) = (.info, "admin")
        case "clients": (kind, feature) = (.clients, "admin")
        case "wait": return try waitForSession(args)
        default: throw LuaError("unknown method \(method)")
        }
        let reply: DaemonClient.Reply
        if let feature {
            reply = DaemonClient.request(kind, json: request, needing: feature, address: address)
        } else {
            reply = DaemonClient.request(kind, json: request, address: address).map { .answered($0) } ?? .unanswered
        }
        switch reply {
        case .unanswered:
            if let source = events as? DaemonEventSource { return (nil, source.unreachable) }
            return (nil, "liberttyd isn't running or didn't answer")
        case .unsupported: return (nil, "this liberttyd can't \(method); restart Libertty to update it")
        case .answered(let frame): return Self.answer(frame)
        }
    }

    /// `wait` keeps its connection open for as long as the wait lasts, and gives up with `--for`.
    private func waitForSession(_ args: [String: Any]) throws -> ([String: Any]?, String?) {
        guard let id = args["id"] as? String, !id.isEmpty else { throw LuaError("wait: id is a session's ID") }
        let until = args["until"] as? String ?? "exit"
        guard ["exit", "prompt", "idle"].contains(until) else { throw LuaError("wait: until is exit, prompt or idle") }
        var request: [String: Any] = ["id": id, "until": until]
        if let ms = args["idleMs"] {
            guard let n = (ms as? Int) ?? (ms as? Double).flatMap({ $0.isFinite && $0 < 1e15 ? Int($0) : nil }), n > 0 else {
                throw LuaError("wait: idleMs is a number of milliseconds")
            }
            request["idleMs"] = n
        }
        guard let c = address.connect() else { return (nil, "liberttyd isn't running") }
        c.setReceiveTimeout(5)
        c.send(.hello, json: ["version": Wire.version, "client": "cli +do"])
        guard let welcome = c.receive(), welcome.kind == .welcome else { return (nil, "liberttyd didn't answer") }
        guard (welcome.json["features"] as? [String] ?? []).contains("waitUntil") else {
            return (nil, "this liberttyd only waits for the end; restart Libertty to update it")
        }
        c.send(.wait, json: request)
        if let deadline = Self.deadline { c.setReceiveTimeout(max(0.001, deadline.timeIntervalSinceNow)) } else { c.setReceiveTimeout(0) }
        guard let frame = c.receive() else {
            checkDeadline()
            return (nil, "liberttyd went away")
        }
        return Self.answer(frame)
    }

    private static func answer(_ frame: Connection.Frame) -> ([String: Any]?, String?) {
        guard frame.kind == .result else { return (nil, "liberttyd didn't answer") }
        guard frame.payload.count <= LuaJSON.maxBytes else { return (nil, "the answer is over \(LuaJSON.maxBytes >> 20) MB") }
        let json = frame.json
        if json["ok"] as? Bool == false { return (nil, json["error"] as? String ?? "failed") }
        return (json, nil)
    }

    private static func matches(_ field: Any?, _ wanted: Any) -> Bool {
        if let s = wanted as? String { return field as? String == s }
        // NSNumber first: 1 would cast to Bool as well as to a number.
        guard let w = wanted as? NSNumber, let f = field as? NSNumber else { return false }
        if CFGetTypeID(w) == CFBooleanGetTypeID() {
            return CFGetTypeID(f) == CFBooleanGetTypeID() && f.boolValue == w.boolValue
        }
        return CFGetTypeID(f) != CFBooleanGetTypeID() && f.doubleValue == w.doubleValue
    }

    // MARK: exec

    struct ExecResult {
        var ok = false
        var code: Int32?
        var stdout = ""
        var stderr = ""
        var timedOut = false
        var error: String?
    }

    /// Run `argv` (no shell) with its output collected: `{ok, code, stdout, stderr}`, and
    /// `error` (and no `code`) when it couldn't be started or ran out of time.
    private func exec(_ argv: [String], cwd: String?, environment: [String: String], timeout: Double?) throws -> ExecResult {
        var result = ExecResult()
        guard let program = argv.first, !program.isEmpty else { result.error = "exec: no program to run"; return result }
        if let cwd {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isFolder), isFolder.boolValue else {
                result.error = "exec: \(cwd) isn't a folder"
                return result
            }
        }
        let words = argv + (cwd.map { [$0] } ?? []) + environment.keys
        guard !words.contains(where: { $0.utf8.contains(0) }) else { throw LuaError("exec: a NUL byte in an argument") }
        var outPipe: [Int32] = [-1, -1], errPipe: [Int32] = [-1, -1]
        var actions: posix_spawn_file_actions_t?
        var started = false
        defer {
            if started { posix_spawn_file_actions_destroy(&actions) }
            for fd in [outPipe[0], outPipe[1], errPipe[0], errPipe[1]] where fd >= 0 { close(fd) }
        }
        guard pipe(&outPipe) == 0, pipe(&errPipe) == 0,
              posix_spawn_file_actions_init(&actions) == 0 else {
            result.error = "exec: \(String(cString: strerror(errno)))"
            return result
        }
        started = true
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
        if let cwd {
            if #available(macOS 26, *) { posix_spawn_file_actions_addchdir(&actions, cwd) }
            else { posix_spawn_file_actions_addchdir_np(&actions, cwd) }
        }
        // The environment it starts from is this command's; `env` adds to it, or replaces a name.
        var child = ProcessInfo.processInfo.environment
        for (key, value) in environment {
            guard !key.isEmpty, !key.contains("=") else { throw LuaError("exec: an environment name can't be empty or hold =") }
            child[key] = value
        }
        let cArgv = Self.cStrings(argv), cEnv = Self.cStrings(child.map { "\($0.key)=\($0.value)" })
        defer { Self.freeStrings(cArgv, argv.count); Self.freeStrings(cEnv, child.count) }
        var pid: pid_t = 0
        let spawned = program.withCString { posix_spawnp(&pid, $0, &actions, nil, cArgv, cEnv) }
        close(outPipe[1]); outPipe[1] = -1
        close(errPipe[1]); errPipe[1] = -1
        guard spawned == 0 else {
            result.error = "exec: can't run \(program): \(String(cString: strerror(spawned)))"
            return result
        }
        Self.child = pid
        _ = fcntl(outPipe[0], F_SETFL, fcntl(outPipe[0], F_GETFL) | O_NONBLOCK)
        _ = fcntl(errPipe[0], F_SETFL, fcntl(errPipe[0], F_GETFL) | O_NONBLOCK)

        var out = Data(), err = Data(), status: Int32 = 0
        var fds = [pollfd(fd: outPipe[0], events: Int16(POLLIN), revents: 0),
                   pollfd(fd: errPipe[0], events: Int16(POLLIN), revents: 0)]
        let start = Date()
        var exited = false, killedAt: Date?
        while fds.contains(where: { $0.fd >= 0 }) || !exited {
            checkDeadline()
            if !exited, waitpid(pid, &status, WNOHANG) == pid { exited = true; Self.child = 0 }
            let now = Date()
            if let timeout, killedAt == nil, now.timeIntervalSince(start) >= timeout {
                result.timedOut = true
                kill(pid, SIGTERM)
                killedAt = now.addingTimeInterval(1)
            }
            if let killedAt, !exited, now >= killedAt { kill(pid, SIGKILL) }
            // Until it ends: its output, or (with a timeout) the next check. Once it has
            // ended: what it left in the pipes, and no more than 50 ms for a program it
            // started that still holds them.
            var wait: Int32 = 50
            if !exited, fds.contains(where: { $0.fd >= 0 }) {
                // Never longer than 100 ms at a time, even with nothing to wait for: a
                // program that has ended is then noticed although something it started
                // still holds its pipes (a poll that waits for ever would not return).
                let limit = [killedAt, timeout.map { start.addingTimeInterval($0) }, Self.deadline].compactMap { $0 }.min()
                wait = limit.map { Int32(max(1, min(100, $0.timeIntervalSinceNow * 1000))) } ?? 100
            }
            let ready = poll(&fds, nfds_t(fds.count), wait)
            if ready == 0 {
                if exited { break }
                continue
            }
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            for i in fds.indices where fds[i].fd >= 0 && fds[i].revents != 0 {
                var buffer = [UInt8](repeating: 0, count: 1 << 16)
                let n = buffer.withUnsafeMutableBytes { read(fds[i].fd, $0.baseAddress, $0.count) }
                if n > 0 {
                    if i == 0 { out.append(contentsOf: buffer[0..<n]) } else { err.append(contentsOf: buffer[0..<n]) }
                    guard out.count + err.count <= LuaJSON.maxBytes else {
                        kill(pid, SIGKILL)
                        Self.child = 0
                        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                        throw LuaError("exec: more than \(LuaJSON.maxBytes >> 20) MB of output")
                    }
                } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                    close(fds[i].fd)
                    if i == 0 { outPipe[0] = -1 } else { errPipe[0] = -1 }
                    fds[i].fd = -1
                }
            }
        }
        while !exited, waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        Self.child = 0
        for i in fds.indices where fds[i].fd >= 0 { close(fds[i].fd) }
        // Closed: the `defer` mustn't close these numbers again (another thread may have them by now).
        outPipe[0] = -1
        errPipe[0] = -1
        result.stdout = String(decoding: out, as: UTF8.self)
        result.stderr = String(decoding: err, as: UTF8.self)
        if result.timedOut {
            result.error = "exec: timed out"
        } else {
            // Exited with a status, or killed by a signal (as a shell reports it).
            result.code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
            result.ok = result.code == 0
        }
        return result
    }

    private static func cStrings(_ strings: [String]) -> UnsafeMutablePointer<UnsafeMutablePointer<CChar>?> {
        let out = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: strings.count + 1)
        for (i, s) in strings.enumerated() { out[i] = strdup(s) }
        out[strings.count] = nil
        return out
    }

    private static func freeStrings(_ strings: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>, _ count: Int) {
        for i in 0..<count { free(strings[i]) }
        strings.deallocate()
    }

    // MARK: The Lua side

    /// Lua's registry pseudo-index: where `luaL_ref` keeps what a timer or handler is.
    private static let registry = libertty_lua_registry()

    /// The runtime a `libertty` function belongs to (its closure's upvalue).
    private static func of(_ L: OpaquePointer?) -> LuaRuntime {
        Unmanaged<LuaRuntime>.fromOpaque(lua_touserdata(L!, libertty_lua_upvalue(1))!).takeUnretainedValue()
    }

    /// Raise a Lua error with `message` at the caller's place.
    @discardableResult
    private static func raise(_ L: OpaquePointer, _ message: String) -> Int32 {
        var ar = lua_Debug()
        if lua_getstack(L, 1, &ar) != 0, lua_getinfo(L, "Sl", &ar) != 0, let source = ar.source.map({ String(cString: $0) }) {
            let where_ = (source.hasPrefix("=") || source.hasPrefix("@")) ? String(source.dropFirst()) : source
            LuaJSON.pushString(L, "\(where_):\(ar.currentline): \(message)")
        } else {
            LuaJSON.pushString(L, message)
        }
        return lua_error(L)
    }

    private static func optionalString(_ L: OpaquePointer, _ n: Int32) -> String? {
        lua_type(L, n) == LUA_TSTRING ? LuaJSON.string(L, n) : nil
    }

    private static func optionalNumber(_ L: OpaquePointer, _ n: Int32) -> Double? {
        lua_isnumber(L, n) != 0 ? lua_tonumberx(L, n, nil) : nil
    }

    private static func stringList(_ L: OpaquePointer, _ idx: Int32, _ what: String) throws -> [String] {
        let n = Int(lua_rawlen(L, idx))
        var out: [String] = []
        if n == 0 { return out }
        guard lua_checkstack(L, 4) != 0 else { throw LuaError("\(what): out of Lua stack space") }
        for i in 1...n {
            // Raw: what a list is is what it holds, whatever __index says.
            guard lua_rawgeti(L, idx, lua_Integer(i)) == LUA_TSTRING else {
                lua_settop(L, -2)
                throw LuaError("\(what): every argument is a string")
            }
            out.append(LuaJSON.string(L, -1))
            lua_settop(L, -2)
        }
        return out
    }

    private static func stringMap(_ L: OpaquePointer, _ idx: Int32, _ what: String) throws -> [String: String] {
        let table = lua_absindex(L, idx)
        var out: [String: String] = [:]
        lua_pushnil(L)
        while lua_next(L, table) != 0 {
            defer { lua_settop(L, -2) }
            guard lua_type(L, -2) == LUA_TSTRING, lua_type(L, -1) == LUA_TSTRING else {
                throw LuaError("\(what): names and values are strings")
            }
            out[LuaJSON.string(L, -2)] = LuaJSON.string(L, -1)
        }
        return out
    }

    private func define(_ name: String, in table: Int32, _ body: @escaping lua_CFunction) {
        lua_pushlightuserdata(L, UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()))
        lua_pushcclosure(L, body, 1)
        lua_setfield(L, table, name)
    }

    /// A C function in a table, without an upvalue.
    private static func define(_ L: OpaquePointer, _ name: String, in table: Int32, _ body: @escaping lua_CFunction) {
        lua_pushcclosure(L, body, 0)
        lua_setfield(L, table, name)
    }

    /// Argument `n` as a string, or `fallback` when it isn't there (or is nil).
    private static func optionalCString(_ L: OpaquePointer, _ n: Int32, _ fallback: UnsafePointer<CChar>?) -> UnsafePointer<CChar>? {
        luaL_optlstring(L, n, fallback, nil)
    }

    /// `load(chunk [, chunkname [, mode [, env]]])`, text only: a string, or a reader
    /// function returning strings (called in a protected call, as Lua's own does).
    /// What a chunk read from a reader function is called in its messages (as Lua's own load).
    private static let loadChunkName: UnsafePointer<CChar> = UnsafePointer(strdup("=(load)")!)

    private static let textLoad: lua_CFunction = { L in
        var length = 0
        let text = lua_tolstring(L, 1, &length)
        let name = optionalCString(L!, 2, text ?? LuaRuntime.loadChunkName)
        let status: Int32
        if let text {
            status = luaL_loadbufferx(L, text, length, name, "t")
        } else {
            guard lua_type(L, 1) == LUA_TFUNCTION else {
                return luaL_typeerror(L, 1, "string or function")
            }
            // What the reader returns, as a string each time (nil ends it), in one piece.
            var chunks: [UInt8] = []
            while true {
                let top = lua_gettop(L)
                lua_pushvalue(L, 1)
                guard lua_pcallk(L, 0, 1, 0, 0, nil) == LUA_OK else {
                    // As Lua's own load: nil and the reader's error.
                    lua_pushnil(L)
                    lua_rotate(L, -2, 1)
                    return 2
                }
                if lua_type(L, -1) == LUA_TNIL { lua_settop(L, top); break }
                if lua_type(L, -1) != LUA_TSTRING {
                    lua_settop(L, top)
                    return LuaRuntime.raise(L!, "reader function must return a string")
                }
                var size = 0
                if let p = lua_tolstring(L, -1, &size) { chunks.append(contentsOf: UnsafeRawBufferPointer(start: p, count: size)) }
                lua_settop(L, top)
                guard chunks.count <= LuaJSON.maxBytes else {
                    return LuaRuntime.raise(L!, "load: more than \(LuaJSON.maxBytes >> 20) MB")
                }
            }
            status = chunks.withUnsafeBufferPointer { luaL_loadbufferx(L, UnsafeRawPointer($0.baseAddress), $0.count, name, "t") }
        }
        return loaded(L!, status, lua_type(L, 4) != LUA_TNONE ? 4 : 0)
    }

    /// `loadfile([filename [, mode [, env]]])`, text only.
    private static let textLoadFile: lua_CFunction = { L in
        let status = luaL_loadfilex(L, optionalCString(L!, 1, nil), "t")
        return loaded(L!, status, lua_type(L, 3) != LUA_TNONE ? 3 : 0)
    }

    /// `dofile([filename])`, text only.
    private static let textDoFile: lua_CFunction = { L in
        lua_settop(L, 1)
        guard luaL_loadfilex(L, optionalCString(L!, 1, nil), "t") == LUA_OK else { return lua_error(L) }
        lua_callk(L, 0, LUA_MULTRET, 0, nil)
        return lua_gettop(L) - 1
    }

    /// What `load` gives back: the function (with `env` as its environment, if it has one),
    /// or nil and why not.
    private static func loaded(_ L: OpaquePointer, _ status: Int32, _ env: Int32) -> Int32 {
        if status != LUA_OK {
            lua_pushnil(L)
            lua_rotate(L, -2, 1)
            return 2
        }
        if env != 0 {
            lua_pushvalue(L, env)
            if lua_setupvalue(L, -2, 1) == nil { lua_settop(L, -2) }
        }
        return 1
    }

    private func install(arguments: [String: Any], session: String?) {
        luaL_openlibs(L)
        // The globals table stays at the bottom of the stack while this is set up
        // (LUA_RIDX_GLOBALS is a pseudo-index, which lua_getfield/lua_setfield don't take).
        lua_rawgeti(L, Self.registry, lua_Integer(LUA_RIDX_GLOBALS))
        let globals = lua_absindex(L, -1)
        // What the standard library has that would end the process or go through a shell.
        for (table, field) in [("io", "popen"), ("os", "execute"), ("os", "exit")] {
            lua_getfield(L, globals, table)
            lua_pushnil(L)
            lua_setfield(L, -2, field)
            lua_settop(L, -2)
        }
        // `debug` could reach into `libertty`'s own functions (an upvalue is this
        // runtime; a hook is what makes `--for` hold), so it isn't there at all.
        lua_pushnil(L)
        lua_setfield(L, globals, "debug")
        // `package.loadlib`, and every searcher that opens a file or a C library (a
        // file one loads what it finds as it is: bytecode made to be wrong crashes
        // the interpreter, as it does with loadfile). Lua code calling arbitrary C
        // functions is not a script's business either. `require` is left with
        // package.preload: a script naming what it loads.
        lua_getfield(L, globals, "package")
        lua_pushnil(L)
        lua_setfield(L, -2, "loadlib")
        lua_getfield(L, -1, "searchers")
        for i in 2...4 {
            lua_pushcclosure(L, { L in LuaRuntime.raise(L!, "require looks in package.preload only: a script can't load a file or a C library") }, 0)
            lua_rawseti(L, -2, lua_Integer(i))
        }
        lua_settop(L, -2)
        // Only text: Lua doesn't check bytecode, and bytecode made to be wrong can
        // crash the interpreter itself. These take the place of load, loadfile and dofile.
        Self.define(L, "load", in: globals, Self.textLoad)
        Self.define(L, "loadfile", in: globals, Self.textLoadFile)
        Self.define(L, "dofile", in: globals, Self.textDoFile)
        // print and io.write as they are, with a roof on how much a script may put out.
        define("print", in: globals) { L in LuaRuntime.of(L).write(L!, separator: "\t", newline: true) }
        lua_getfield(L, globals, "io")
        define("write", in: lua_absindex(L, -1)) { L in LuaRuntime.of(L).write(L!, separator: "", newline: false) }
        lua_settop(L, -2)

        lua_createtable(L, 0, 0)
        let libertty = lua_absindex(L, -1)
        // Both are this pane's session: outside a Libertty pane there's none.
        if let session {
            for field in ["session_id", "block_id"] {
                LuaJSON.pushString(L, session)
                lua_setfield(L, libertty, field)
            }
        }
        do { try LuaJSON.push(L, arguments) } catch { lua_createtable(L, 0, 0); LuaOutput.error("\(error)") }
        lua_setfield(L, libertty, "args")

        define("stop", in: libertty) { L in
            let runtime = LuaRuntime.of(L)
            var code: lua_Integer = 0
            if lua_type(L, 1) != LUA_TNONE && lua_type(L, 1) != LUA_TNIL {
                var isNumber: Int32 = 0
                code = lua_tointegerx(L, 1, &isNumber)
                guard lua_type(L, 1) == LUA_TNUMBER, isNumber != 0, code >= 0, code <= 255 else {
                    return LuaRuntime.raise(L!, "stop takes an exit status from 0 to 255")
                }
            }
            runtime.stopCode = Int32(code)
            return 0
        }
        define("sleep", in: libertty) { L in
            let runtime = LuaRuntime.of(L)
            guard let seconds = LuaRuntime.optionalNumber(L!, 1), seconds >= 0, seconds.isFinite else {
                return LuaRuntime.raise(L!, "sleep takes a number of seconds")
            }
            runtime.sleep(seconds)
            return 0
        }
        define("after", in: libertty) { L in
            guard let seconds = LuaRuntime.optionalNumber(L!, 1), seconds >= 0, seconds.isFinite else {
                return LuaRuntime.raise(L!, "after takes a number of seconds")
            }
            guard lua_type(L, 2) == LUA_TFUNCTION else { return LuaRuntime.raise(L!, "after takes a function") }
            return LuaRuntime.of(L).addTimer(L!, seconds, repeating: false)
        }
        define("every", in: libertty) { L in
            guard let seconds = LuaRuntime.optionalNumber(L!, 1), seconds > 0, seconds.isFinite else {
                return LuaRuntime.raise(L!, "every takes a number of seconds, above 0")
            }
            guard lua_type(L, 2) == LUA_TFUNCTION else { return LuaRuntime.raise(L!, "every takes a function") }
            return LuaRuntime.of(L).addTimer(L!, seconds, repeating: true)
        }
        define("cancel", in: libertty) { L in
            let runtime = LuaRuntime.of(L)
            var isNumber: Int32 = 0
            let id = lua_tointegerx(L, 1, &isNumber)
            let timer = isNumber != 0 ? runtime.timers.first { $0.id == id } : nil
            if let timer {
                runtime.timers.removeAll { $0.id == id }
                luaL_unref(L!, LuaRuntime.registry, timer.ref)
            }
            lua_pushboolean(L, timer != nil ? 1 : 0)
            return 1
        }
        define("on", in: libertty) { L in
            let runtime = LuaRuntime.of(L)
            guard let kind = LuaRuntime.optionalString(L!, 1) else { return LuaRuntime.raise(L!, "on takes the name of an event") }
            guard LuaRuntime.eventKinds.contains(kind) else {
                return LuaRuntime.raise(L!, "unknown event \(kind): \(LuaRuntime.eventKinds.joined(separator: ", "))")
            }
            guard lua_type(L, 2) == LUA_TFUNCTION else { return LuaRuntime.raise(L!, "on takes a function") }
            if let why = runtime.events.open() { return LuaRuntime.raise(L!, "on: \(why)") }
            lua_pushvalue(L, 2)
            runtime.handlers[kind, default: []].append(luaL_ref(L!, LuaRuntime.registry))
            return 0
        }
        define("wait", in: libertty) { L in
            let runtime = LuaRuntime.of(L)
            guard let kind = LuaRuntime.optionalString(L!, 1) else { return LuaRuntime.raise(L!, "wait takes the name of an event") }
            guard LuaRuntime.eventKinds.contains(kind) else {
                return LuaRuntime.raise(L!, "unknown event \(kind): \(LuaRuntime.eventKinds.joined(separator: ", "))")
            }
            var filter: [String: Any] = [:]
            if lua_type(L, 2) == LUA_TTABLE {
                do { filter = try LuaJSON.value(L!, 2, budget: .init()) as? [String: Any] ?? [:] }
                catch { return LuaRuntime.raise(L!, "\(error)") }
            } else if lua_type(L, 2) != LUA_TNIL && lua_type(L, 2) != LUA_TNONE {
                return LuaRuntime.raise(L!, "wait takes a table of fields the event must have")
            }
            // No timeout given, or 0: for as long as it takes (a timer, a handler
            // calling `libertty.stop`, `--for` or liberttyd going away still end it).
            var until: Date?
            if lua_type(L, 3) != LUA_TNONE && lua_type(L, 3) != LUA_TNIL {
                guard let seconds = LuaRuntime.optionalNumber(L!, 3), seconds >= 0, seconds.isFinite else {
                    return LuaRuntime.raise(L!, "wait takes a timeout in seconds")
                }
                if seconds > 0 { until = Date().addingTimeInterval(seconds) }
            }
            if let why = runtime.events.open() {
                lua_pushnil(L)
                LuaJSON.pushString(L!, why)
                return 2
            }
            // Timers and handlers run while it waits; the waited-for event is the one
            // `step` hands back, with the handlers' own work done first.
            switch runtime.step(match: { event in
                event["event"] as? String == kind && filter.allSatisfy { LuaRuntime.matches(event[$0.key], $0.value) }
            }, until: until) {
            case .event(let event):
                do { try LuaJSON.push(L!, event) } catch { lua_pushnil(L) }
                lua_pushnil(L)
                return 2
            case .timeout:
                lua_pushnil(L)
                LuaJSON.pushString(L!, "timed out")
                return 2
            case .gone:
                lua_pushnil(L)
                LuaJSON.pushString(L!, "liberttyd went away")
                return 2
            case .stopped:
                // A timer or handler stopped the script while it waited: leave by the same way
                // (`run` sees the stop code), not as a failure.
                LuaJSON.pushString(L!, "stopped")
                return lua_error(L!)
            case .idle:
                return LuaRuntime.raise(L!, "wait: nothing left to wait for")
            }
        }
        define("call", in: libertty) { L in
            let runtime = LuaRuntime.of(L)
            guard let method = LuaRuntime.optionalString(L!, 1) else { return LuaRuntime.raise(L!, "call takes the name of a method") }
            var args: [String: Any] = [:]
            if lua_type(L, 2) == LUA_TTABLE {
                do { args = try LuaJSON.value(L!, 2, budget: .init()) as? [String: Any] ?? [:] }
                catch { return LuaRuntime.raise(L!, "\(error)") }
            } else if lua_type(L, 2) != LUA_TNIL && lua_type(L, 2) != LUA_TNONE {
                return LuaRuntime.raise(L!, "call takes a table of arguments")
            }
            do {
                let (answer, why) = try runtime.call(method, args)
                if let answer { try LuaJSON.push(L!, answer) } else { lua_pushnil(L) }
                if let why { LuaJSON.pushString(L!, why) } else { lua_pushnil(L) }
                return 2
            } catch {
                return LuaRuntime.raise(L!, "\(error)")
            }
        }
        define("exec", in: libertty) { L in
            guard lua_type(L, 1) == LUA_TTABLE else {
                return LuaRuntime.raise(L!, "exec takes a list of arguments, no shell: libertty.exec({\"ls\", \"-l\"})")
            }
            do {
                let argv = try LuaRuntime.stringList(L!, 1, "exec")
                var cwd: String?, environment: [String: String] = [:], timeout: Double?
                if lua_type(L, 2) != LUA_TNONE && lua_type(L, 2) != LUA_TNIL && lua_type(L, 2) != LUA_TTABLE {
                    throw LuaError("exec takes a table of options (cwd, env, timeout)")
                }
                if lua_type(L, 2) == LUA_TTABLE {
                    let options = lua_absindex(L!, 2)
                    lua_pushnil(L)
                    while lua_next(L, options) != 0 {
                        defer { lua_settop(L, -2) }
                        guard lua_type(L, -2) == LUA_TSTRING else { throw LuaError("exec: an option's name is a string") }
                        switch LuaJSON.string(L!, -2) {
                        case "cwd":
                            guard lua_type(L, -1) == LUA_TSTRING else { throw LuaError("exec: cwd is a folder's path") }
                            cwd = LuaJSON.string(L!, -1)
                        case "env":
                            guard lua_type(L, -1) == LUA_TTABLE else { throw LuaError("exec: env is a table of names and values") }
                            environment = try LuaRuntime.stringMap(L!, -1, "exec: env")
                        case "timeout":
                            guard let seconds = LuaRuntime.optionalNumber(L!, -1), seconds > 0, seconds.isFinite else {
                                throw LuaError("exec: timeout is a number of seconds, above 0")
                            }
                            timeout = seconds
                        default: throw LuaError("exec: unknown option (cwd, env, timeout)")
                    }
                    }
                }
                let r = try LuaRuntime.of(L).exec(argv, cwd: cwd, environment: environment, timeout: timeout)
                lua_createtable(L, 0, 0)
                lua_pushboolean(L, r.ok ? 1 : 0)
                lua_setfield(L, -2, "ok")
                if let code = r.code {
                    lua_pushinteger(L, lua_Integer(code))
                    lua_setfield(L, -2, "code")
                }
                LuaJSON.pushString(L!, r.stdout)
                lua_setfield(L, -2, "stdout")
                LuaJSON.pushString(L!, r.stderr)
                lua_setfield(L, -2, "stderr")
                if r.timedOut {
                    lua_pushboolean(L, 1)
                    lua_setfield(L, -2, "timed_out")
                }
                if let error = r.error {
                    LuaJSON.pushString(L!, error)
                    lua_setfield(L, -2, "error")
                }
                return 1
            } catch {
                return LuaRuntime.raise(L!, "\(error)")
            }
        }

        lua_createtable(L, 0, 0)
        let json = lua_absindex(L, -1)
        define("encode", in: json) { L in
            do {
                LuaJSON.pushString(L!, try LuaJSON.text(LuaJSON.value(L!, 1, budget: .init()), pretty: false))
                return 1
            } catch {
                return LuaRuntime.raise(L!, "\(error)")
            }
        }
        define("decode", in: json) { L in
            guard let text = LuaRuntime.optionalString(L!, 1) else { return LuaRuntime.raise(L!, "decode takes a string") }
            guard text.utf8.count <= LuaJSON.maxBytes else { return LuaRuntime.raise(L!, "decode: more than \(LuaJSON.maxBytes >> 20) MB") }
            guard let data = text.data(using: .utf8),
                  let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
                return LuaRuntime.raise(L!, "decode: not JSON")
            }
            do { try LuaJSON.push(L!, value) } catch { return LuaRuntime.raise(L!, "\(error)") }
            return 1
        }
        lua_pushlightuserdata(L, LuaJSON.null)
        lua_setfield(L, json, "null")
        lua_setfield(L, libertty, "json")
        lua_setfield(L, globals, "libertty")
        lua_settop(L, 0)
    }

    /// print / io.write: the arguments as `tostring` makes them, by `separator`, and a newline if `newline`.
    private func write(_ L: OpaquePointer, separator: String, newline: Bool) -> Int32 {
        let count = lua_gettop(L)
        var text = ""
        for i in 1...max(count, 1) {
            if i > count { break }
            if i > 1 { text += separator }
            var length = 0
            if let p = luaL_tolstring(L, i, &length) {
                text += String(decoding: UnsafeRawBufferPointer(start: p, count: length), as: UTF8.self)
            }
            lua_settop(L, -2)
        }
        if newline { text += "\n" }
        printed += text.utf8.count
        guard printed <= LuaJSON.maxBytes else { return Self.raise(L, "more than \(LuaJSON.maxBytes >> 20) MB written to stdout") }
        LuaOutput.write(text)
        return 0
    }

    private func addTimer(_ L: OpaquePointer, _ seconds: Double, repeating: Bool) -> Int32 {
        guard timers.count < Self.maxTimers else { return Self.raise(L, "no more than \(Self.maxTimers) timers") }
        nextTimer += 1
        lua_pushvalue(L, 2)
        let ref = luaL_ref(L, Self.registry)
        timers.append(Timer(id: nextTimer, due: Date().addingTimeInterval(seconds), interval: repeating ? seconds : nil, ref: ref))
        lua_pushinteger(L, lua_Integer(nextTimer))
        return 1
    }
}
