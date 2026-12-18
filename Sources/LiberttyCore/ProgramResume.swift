import CPty
#if canImport(Darwin)
import Darwin
import Security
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

/// OSC 7577, the Program Resume Protocol (revision 0.5): a program running in
/// a terminal tells it how to start again after a restart, signed with a
/// token only programs started in that terminal know.
///
/// What Libertty does with it is deliberately small:
///
/// - **Off by default** (`program-resume = off`): no token is given to
///   programs and no report is looked at.
/// - With it on, every report that passes its checks is recorded — including
///   from programs nobody trusts — so a record can be shown. **A record is
///   data, never a command to run**, until a trust rule says otherwise
///   (`program-resume-trust`), and even then only if the command is how the
///   process really was started (the report can't add flags to it).
/// - A record is kept when liberttyd ends with its programs (a reboot, a
///   crash); closing a pane on purpose ends the session and its records.
///
/// The report:
///
///     ESC ] 7577 ; pid=PID : time=SECONDS : argv=B64,B64… [: cwd=B64] : mac=HEX ST
///
/// pairs joined by `:`, `mac` last; `argv` is one standard-base64 string per
/// argument, joined by `,`; `clear=1` takes the record away instead of
/// `argv`; `need=key,…` names keys the terminal must know. The MAC is
/// SHA-256, lower-case hex, of the bytes before the last `:mac=`, a `:`, and
/// the pane's token.
public enum ProgramResume {
    /// The OSC number; libghostty-vt hands its body to us as `7577;BODY`.
    public static let osc = 7577

    // MARK: Limits (the protocol's floors; we take its minimums)

    /// The whole sequence, `ESC ] 7577 ;` and the terminator included, that
    /// a terminal must accept. A longer one can't be verified, so it's
    /// ignored (the old record stands).
    public static let maxSequenceBytes = 2048
    /// Arguments in `argv` that must be accepted.
    public static let maxArguments = 64
    /// How far a report's `time` may be from now, either way.
    public static let timeWindow: Double = 60
    /// Records a session keeps; the oldest goes when one more comes.
    public static let maxRecords = 8
    /// `ESC ] 7577 ;` and the terminator around the body.
    static let framing = 9
    /// How long records are kept after the last report they hold. A pane
    /// comes back within minutes of a restart; anything older is forgotten.
    public static let maxAge: Double = 7 * 24 * 3600
    /// Sessions whose records are kept at once.
    public static let maxStoredSessions = 256

    // MARK: The report

    /// A report that passed the MAC and time checks and parsed strictly.
    public struct Report: Equatable, Sendable {
        public var pid: pid_t
        public var time: Double
        /// `nil` for `clear=1`.
        public var argv: [String]?
        public var cwd: String?
        public var isClear: Bool { argv == nil }
    }

    /// What a sequence is for us.
    public enum Outcome: Equatable, Sendable {
        /// Not a 7577 report (another OSC, or `7577;?`): nothing to do.
        case notOurs
        /// No effect whatsoever — not even on existing records: a report cut
        /// short, one with a bad MAC or a stale time, one too long to verify.
        case ignored(String)
        /// MAC and time passed, but the report breaks the protocol: every
        /// record of the pid it names is removed (so a changed command
        /// leaves no stale one). No pid: nothing to remove.
        case rejected(pid: pid_t?, String)
        case accepted(Report)
    }

    /// What `content` (`7577;BODY`, as libghostty-vt reports an unknown OSC)
    /// says, given the pane's token and the clock. `lastTime` is the time of
    /// the last report accepted for each pid.
    public static func parse(content: String, truncated: Bool = false, token: String, now: Double = Date().timeIntervalSince1970,
                             lastTime: [pid_t: Double] = [:]) -> Outcome {
        // Not ours: nothing said, nothing changed.
        guard content.hasPrefix("\(osc);") else { return .notOurs }
        guard !truncated else { return .ignored("cut short") }
        let body = String(content.dropFirst("\(osc);".count))
        // A query is reserved and must be ignored; so is a body too long to
        // hold whole (it can't be verified, so nothing is removed either).
        guard body != "?" else { return .notOurs }
        guard body.utf8.count + framing <= maxSequenceBytes else { return .ignored("too long") }
        let bytes = Array(body.utf8)
        // 1. The MAC, over the bytes exactly as sent, before anything else.
        guard let split = lastMacSplit(bytes) else { return .ignored("no mac") }
        let signed = Array(bytes[0..<split]) + Array(":".utf8) + Array(token.utf8)
        guard constantTimeEquals(hexDigest(signed), String(decoding: bytes[(split + 5)...], as: UTF8.self)) else {
            return .ignored("bad mac")
        }
        // 2. The time, found leniently: an unreadable one is ignored, a
        // missing one is for the strict parse to reject.
        // (Only the pairs before the MAC: nothing after it is part of the report.)
        let pairsText = bytes[0..<split]
        let pid = lenientNumber(pairsText, key: "pid").map { pid_t($0) }
        guard let time = lenientNumber(pairsText, key: "time") else {
            return pairExists(pairsText, key: "time") ? .ignored("time") : .rejected(pid: pid, "no time")
        }
        guard abs(now - time) <= timeWindow else { return .ignored("stale time") }
        if let pid, let last = lastTime[pid], time < last { return .ignored("older than the last report") }
        // 3. The pairs, strictly: `key=value`, lower-case letters in the
        // key, a value from the protocol's alphabet, no key twice.
        var pairs: [String: String] = [:]
        for pair in bytes[0..<split].split(separator: UInt8(ascii: ":"), omittingEmptySubsequences: false) {
            let parts = pair.split(separator: UInt8(ascii: "="), maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let key = String(bytes: parts[0], encoding: .utf8), isKey(key),
                  parts[1].allSatisfy(valueByte), pairs[key] == nil else {
                return .rejected(pid: pid, "malformed pair")
            }
            pairs[key] = String(decoding: parts[1], as: UTF8.self)
        }
        guard let pid, pairs["pid"] != nil else { return .rejected(pid: nil, "pid") }
        guard pairs["time"] != nil else { return .rejected(pid: pid, "no time") }
        // Unknown keys are ignored unless `need` lists them.
        let needs = (pairs["need"] ?? "").split(separator: ",").map(String.init)
        guard needs.allSatisfy(knownKeys.contains) else { return .rejected(pid: pid, "need") }
        // Exactly one of argv and clear.
        let hasClear = pairs["clear"] != nil
        guard hasClear != (pairs["argv"] != nil) else { return .rejected(pid: pid, "argv or clear") }
        if hasClear {
            guard pairs["clear"] == "1" else { return .rejected(pid: pid, "clear") }
            return .accepted(Report(pid: pid, time: time, argv: nil, cwd: nil))
        }
        guard let text = pairs["argv"], !text.isEmpty else { return .rejected(pid: pid, "argv") }
        let elements = Array(text.utf8).split(separator: UInt8(ascii: ","), omittingEmptySubsequences: false)
        guard elements.count <= maxArguments else { return .rejected(pid: pid, "too many arguments") }
        var argv: [String] = []
        for element in elements {
            guard let decoded = decodeBase64(element), isCleanText(decoded) else { return .rejected(pid: pid, "argument") }
            argv.append(decoded)
        }
        guard let program = argv.first, isProgramName(program) else { return .rejected(pid: pid, "program") }
        var cwd: String?
        if let text = pairs["cwd"] {
            guard let decoded = decodeBase64(Array(text.utf8)[...]), isCleanText(decoded), decoded.hasPrefix("/") else {
                return .rejected(pid: pid, "cwd")
            }
            cwd = decoded
        }
        return .accepted(Report(pid: pid, time: time, argv: argv, cwd: cwd))
    }

    /// The index of the last `:mac=` in `bytes` when the body ends with
    /// `:mac=` and exactly 64 lower-case hex digits; nil otherwise.
    /// (Internal: the recorder uses it to drop what can't be a report.)
    static func lastMacSplit(_ bytes: [UInt8]) -> Int? {
        guard bytes.count > 5 + 64 else { return nil }
        guard bytes.suffix(64).allSatisfy(lowerHex) else { return nil }
        let marker = Array(":mac=".utf8)
        let start = bytes.count - 64 - marker.count
        guard bytes[start..<(start + marker.count)].elementsEqual(marker) else { return nil }
        return start
    }

    private static let knownKeys: Set<String> = ["pid", "time", "argv", "cwd", "clear", "need", "mac"]

    private static func isKey(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.allSatisfy { $0 >= 0x61 && $0 <= 0x7A }
    }

    private static func lowerHex(_ b: UInt8) -> Bool { (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66) }

    private static func valueByte(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39)
            || b == 0x5F || b == 0x2E || b == 0x2C || b == 0x2B || b == 0x2F || b == 0x3D || b == 0x2D
    }

    /// Whether a pair starts at `at`: at the very beginning of the body, or
    /// right after a colon.
    private static func pairStarts(_ bytes: ArraySlice<UInt8>, _ at: Int) -> Bool {
        at == bytes.startIndex || bytes[at - 1] == UInt8(ascii: ":")
    }

    /// `key=VALUE` at a pair boundary, whatever the rest of the body is:
    /// nil when the pair is missing or its value isn't a number we can hold.
    private static func lenientNumber(_ bytes: ArraySlice<UInt8>, key: String) -> Double? {
        let prefix = Array((key + "=").utf8)
        var at = bytes.startIndex
        while at < bytes.endIndex {
            guard pairStarts(bytes, at), bytes[at...].starts(with: prefix) else { at += 1; continue }
            let value = at + prefix.count
            var end = value
            while end < bytes.endIndex, bytes[end] != UInt8(ascii: ":") { end += 1 }
            return positiveNumber(bytes[value..<end])
        }
        return nil
    }

    private static func pairExists(_ bytes: ArraySlice<UInt8>, key: String) -> Bool {
        let prefix = Array((key + "=").utf8)
        for at in bytes.indices where pairStarts(bytes, at) && bytes[at...].starts(with: prefix) { return true }
        return false
    }

    /// `[1-9][0-9]*`, no sign and no leading zero, and one we can hold.
    private static func positiveNumber(_ bytes: ArraySlice<UInt8>) -> Double? {
        guard let first = bytes.first, first >= 0x31 && first <= 0x39, bytes.count <= 18,
              bytes.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let value = Double(String(decoding: bytes, as: UTF8.self)),
              value >= 1, value <= Double(Int32.max) else { return nil }
        return value
    }

    /// Standard base64, padding optional but correct when given.
    static func decodeBase64(_ bytes: ArraySlice<UInt8>) -> String? {
        var out: [UInt8] = [], buffer = 0, bits = 0, padding = 0, digits = 0
        for b in bytes {
            let v: Int
            switch b {
            case 0x41...0x5A: v = Int(b) - 0x41
            case 0x61...0x7A: v = Int(b) - 0x61 + 26
            case 0x30...0x39: v = Int(b) - 0x30 + 52
            case 0x2B: v = 62
            case 0x2F: v = 63
            case 0x3D: padding += 1; continue
            default: return nil
            }
            guard padding == 0 else { return nil }  // a digit after padding
            digits += 1
            buffer = (buffer << 6) | v
            bits += 6
            if bits >= 8 {
                bits -= 8
                out.append(UInt8(truncatingIfNeeded: buffer >> bits))
            }
        }
        // The unused bits of the last group must be zero. The data is a
        // whole number of 4-character groups, or ends in 2 or 3 characters
        // (one or two bytes): padding is optional, but when given it must
        // be what that tail needs.
        guard bits < 6, (buffer & ((1 << bits) - 1)) == 0 else { return nil }
        switch padding {
        case 0: guard digits % 4 != 1 else { return nil }
        case 1: guard digits % 4 == 3 else { return nil }
        case 2: guard digits % 4 == 2 else { return nil }
        default: return nil
        }
        return String(bytes: out, encoding: .utf8)
    }

    /// Valid UTF-8 (the `String` above) with no control character:
    /// U+0000–U+001F, U+007F, U+0080–U+009F.
    public static func isCleanText(_ text: String) -> Bool {
        !text.unicodeScalars.contains { $0.value < 0x20 || ($0.value >= 0x7F && $0.value <= 0x9F) }
    }

    /// `argv[0]`: a bare command name (no path, no drive letter, not an
    /// option) or an absolute path. A relative path is never allowed.
    public static func isProgramName(_ program: String) -> Bool {
        guard !program.isEmpty, !program.hasPrefix("-") else { return false }
        if program.hasPrefix("/") { return true }
        return !program.contains("/") && !program.contains("\\") && !program.contains(":") && program != "." && program != ".."
    }

    /// An id a resume option takes (`claude --resume ID`): letters, digits,
    /// `-` and `_`, not starting with `-` (an option typed as an id would be
    /// one to the program), and short.
    public static func isResumeID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && !id.hasPrefix("-") && id.unicodeScalars.allSatisfy {
            let v = $0.value
            return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) || v == 0x2D || v == 0x5F
        }
    }

    /// Compare two strings of the same length without leaving early.
    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var difference: UInt8 = 0
        for i in x.indices { difference |= x[i] ^ y[i] }
        return difference == 0
    }

    // MARK: Tokens

    /// The environment variable a program reads its pane's token from. Its
    /// presence is how a program knows the terminal takes reports.
    public static let tokenVariable = "OSC7577_TOKEN"

    /// A fresh token for a session: 32 random bytes, base64url (43
    /// characters of `[A-Za-z0-9_-]`). Never derived from a pid, a counter
    /// or the clock, and never shared between sessions.
    public static func newToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        #if canImport(Darwin)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        #else
        let fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC)
        if fd >= 0 {
            // `bytes.count` read outside the borrow: inside it, the array is
            // exclusively borrowed and reading it again is a violation the
            // Linux compiler rejects.
            let size = bytes.count
            var filled = 0
            while filled < size {
                let n = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress! + filled, size - filled) }
                if n <= 0 { break }
                filled += n
            }
            close(fd)
        }
        #endif
        return base64url(bytes)
    }

    static func base64url(_ bytes: [UInt8]) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)
        var out: [UInt8] = [], buffer = 0, bits = 0
        for b in bytes {
            buffer = (buffer << 8) | Int(b)
            bits += 8
            while bits >= 6 {
                bits -= 6
                out.append(alphabet[(buffer >> bits) & 0x3F])
            }
        }
        if bits > 0 { out.append(alphabet[(buffer << (6 - bits)) & 0x3F]) }
        return String(decoding: out, as: UTF8.self)
    }

    public static func validToken(_ token: String) -> Bool {
        (22...64).contains(token.count) && token.utf8.allSatisfy {
            ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D || $0 == 0x5F
        }
    }

    // MARK: SHA-256 (FIPS 180-4)

    /// SHA-256 of `bytes`, as lower-case hex.
    public static func hexDigest(_ bytes: [UInt8]) -> String {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        let k: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
        ]
        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        var message = bytes
        let bitLength = UInt64(bytes.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) { message.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift))) }
        var w = [UInt32](repeating: 0, count: 64)
        var digest: [UInt8] = []
        for chunk in stride(from: 0, to: message.count, by: 64) {
            for i in 0..<16 {
                let o = chunk + i * 4
                w[i] = UInt32(message[o]) << 24 | UInt32(message[o + 1]) << 16 | UInt32(message[o + 2]) << 8 | UInt32(message[o + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var (a, b, c, d, e, f, g, hh) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        }
        let table = Array("0123456789abcdef".utf8)
        for v in h {
            for shift in stride(from: 28, through: 0, by: -4) {
                let nibble = Int((v >> UInt32(shift)) & 0xF)
                digest.append(table[nibble])
            }
        }
        return String(decoding: digest, as: UTF8.self)
    }
}

/// The C library's `write`, named so that it isn't mistaken for a method.
/// (`Platform.swift` names the C library for every target, musl included.)
private let systemWrite = sysWrite

// MARK: - Records

extension ProgramResume {
    /// What a session keeps of one report. Data about a command, not a
    /// command to run: nothing here is executed unless the user trusts the
    /// program (`trust`) and the command is how its process really started
    /// (`launchVerified`).
    public struct Record: Codable, Equatable, Sendable {
        public var pid: pid_t
        /// When that process started (seconds since 1970; 0: unknown), to
        /// tell a reused pid from the process the report named.
        public var started: Int64
        /// The report's `time`.
        public var time: Double
        public var argv: [String]
        public var cwd: String?
        /// When liberttyd took the report.
        public var receivedAt: Double
        /// The process's real argument list was the command (read from the
        /// kernel when the report came). False: unreadable, or different.
        public var launchVerified: Bool
        /// The parents of that process, nearest first, as they were when the
        /// report came; nil: not kept.
        public var ancestors: [pid_t]?

        public init(pid: pid_t, started: Int64, time: Double, argv: [String], cwd: String?, receivedAt: Double,
                    launchVerified: Bool, ancestors: [pid_t]? = nil) {
            self.pid = pid
            self.started = started
            self.time = time
            self.argv = argv
            self.cwd = cwd
            self.receivedAt = receivedAt
            self.launchVerified = launchVerified
            self.ancestors = ancestors
        }

        /// `argv[0]`, the program's name.
        public var program: String { argv.first ?? "" }
    }

    /// A session's records, newest first, and the time of the last report
    /// accepted for each pid (a later one must not go back in time).
    public struct Ledger: Codable, Equatable, Sendable {
        public private(set) var records: [Record] = []
        private var last: [String: Double] = [:]

        public init() {}

        /// The time of the last report accepted for each pid.
        public var lastTimes: [pid_t: Double] {
            last.reduce(into: [:]) { $0[pid_t($1.key) ?? 0] = $1.value }
        }

        /// A new report for `record.pid` replaces the one it had; past
        /// `maxRecords`, the oldest goes.
        public mutating func record(_ record: Record) {
            records.removeAll { $0.pid == record.pid }
            records.insert(record, at: 0)
            if records.count > maxRecords { records.removeLast(records.count - maxRecords) }
            last[String(record.pid)] = record.time
        }

        /// The report said `clear=1`, or was rejected: nothing of that pid's.
        public mutating func remove(pid: pid_t) {
            records.removeAll { $0.pid == pid }
            last[String(pid)] = nil
        }

        public mutating func removeAll() {
            records = []
            last = [:]
        }

        /// Drop the records whose process is gone (or whose pid was reused
        /// by another process). `alive` is asked for each record's pid and
        /// the start time the record holds.
        public mutating func prune(alive: (pid_t, Int64) -> Bool) {
            records.removeAll { !alive($0.pid, $0.started) }
        }

        /// The record a restart would use: the newest whose process was not
        /// a descendant of another record's — what the user started comes
        /// before what that started in turn (a wrapper and the program it
        /// runs both reporting).
        public var chosen: Record? {
            let pids = Set(records.map(\.pid))
            return records.first { record in !(record.ancestors ?? []).contains { pids.contains($0) } } ?? records.first
        }

        /// Every record older than `maxAge` whose process is no longer the
        /// one it was made for (one still running is kept for as long as it
        /// runs).
        func stale(now: Double, alive: (pid_t, Int64) -> Bool) -> Bool {
            records.allSatisfy { now - $0.receivedAt > maxAge && !alive($0.pid, $0.started) }
        }
    }

    /// Records that outlive liberttyd, in a file of the user's own that
    /// nothing else may write to. The daemon records; the app reads what a
    /// pane left behind and takes it away once it has decided.
    public struct Store {
        public let directory: String
        public init(directory: String = ProgramResume.directory) { self.directory = directory }

        public var path: String { directory + "/program-resume.json" }

        public func ledger(for session: String) -> Ledger { load()[session] ?? Ledger() }

        /// Change one session's records (and write the file if they changed),
        /// under the store's lock: readers never see half a change, and the
        /// app and liberttyd can't lose each other's.
        @discardableResult
        public func update(_ session: String, _ change: (inout Ledger) -> Void) -> Bool {
            withLock {
                var all = read()
                var ledger = all[session] ?? Ledger()
                let before = ledger
                change(&ledger)
                guard ledger != before else { return false }
                all[session] = ledger.records.isEmpty ? nil : ledger
                prune(&all)
                return save(all)
            } ?? false
        }

        /// Take a session's records away: it ended, or was restored.
        public func remove(_ session: String) { update(session) { $0.removeAll() } }

        /// Every session's records, stale ones dropped.
        public func load() -> [String: Ledger] {
            withLock {
                var all = read()
                prune(&all)
                return all
            } ?? [:]
        }

        private func prune(_ all: inout [String: Ledger]) {
            let now = Date().timeIntervalSince1970
            all = all.filter { !$0.value.stale(now: now, alive: ownerAlive) }
            if all.count > maxStoredSessions {
                let newest = all.mapValues { $0.records.first?.receivedAt ?? 0 }
                for id in all.keys.sorted(by: { newest[$0]! < newest[$1]! }).prefix(all.count - maxStoredSessions) {
                    all[id] = nil
                }
            }
        }

        /// `body` under the store's lock, or nil when there is no private
        /// folder to lock (then nothing is read or written).
        private func withLock<T>(_ body: () -> T) -> T? {
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            // Only in a folder of this user's that nobody else may write to.
            var st = stat()
            guard lstat(directory, &st) == 0, Int(st.st_mode) & Int(S_IFMT) == Int(S_IFDIR), st.st_uid == getuid(),
                  Int(st.st_mode) & 0o022 == 0 else { return nil }
            let fd = open(path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return nil }
            flock(fd, LOCK_EX)
            defer {
                flock(fd, LOCK_UN)
                close(fd)
            }
            return body()
        }

        /// The file, when it's a regular file of this user's that nobody
        /// else may write to; else nothing (a planted file is never read).
        private func read() -> [String: Ledger] {
            struct File: Decodable { var version: Int; var sessions: [String: Ledger] }
            guard let data = readPrivateFile(path, maxBytes: 4 << 20), let file = try? JSONDecoder().decode(File.self, from: data),
                  file.version == 1 else { return [:] }
            return file.sessions.filter { !$0.value.records.isEmpty }
        }

        private func save(_ all: [String: Ledger]) -> Bool {
            struct File: Encodable { var version: Int; var sessions: [String: Ledger] }
            guard let data = try? JSONEncoder().encode(File(version: 1, sessions: all)) else { return false }
            return replacePrivateFile(path, with: data, sync: true)
        }
    }

    /// Where records are kept: `$LIBERTTY_DATA_DIR` (a test run's own
    /// folder), else the user's data folder for Libertty.
    public static var directory: String {
        if let override = directoryOverride { return override }
        if let dir = ProcessInfo.processInfo.environment["LIBERTTY_DATA_DIR"], !dir.isEmpty { return dir }
        #if os(Linux)
        let base = ProcessInfo.processInfo.environment["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? userHomeDirectory() + "/.local/share"
        return base + "/libertty"
        #else
        return userHomeDirectory() + "/Library/Application Support/Libertty"
        #endif
    }

    /// Set before any session starts to keep records somewhere else (a
    /// test's own folder); nil in the app and in liberttyd.
    nonisolated(unsafe) public static var directoryOverride: String?

    /// Whether the process a record was made for is still that process:
    /// running, and started when the record says (a pid reused by another
    /// process is not).
    public static func ownerAlive(pid: pid_t, started: Int64) -> Bool {
        // Not running (or a zombie waiting to be reaped) is gone, whatever
        // the start time says.
        guard pid > 1, libertty_proc_running(pid) == 1 else { return false }
        guard started != 0 else { return true }  // (always 0 on Linux: no start times there)
        var seconds: Int64 = 0, microseconds: Int64 = 0
        guard libertty_proc_started(pid, &seconds, &microseconds) == 1 else { return false }
        return seconds == started
    }

    // MARK: Trust

    public enum Trust: Equatable, Sendable {
        case trusted
        /// Why not, in the protocol's words where it has one.
        case untrusted(String)
    }

    /// Whether a record's command may be run without asking. `rules` are
    /// the programs the user named (`program-resume-trust`): each names one
    /// `argv[0]` exactly — a bare command name as typed, or an absolute
    /// path; a name never stands in for a path.
    public static func trust(_ record: Record, enabled: Bool, rules: Set<String>, directoryExists: (String) -> Bool = isDirectory) -> Trust {
        guard enabled else { return .untrusted("off") }
        guard rules.contains(record.program) else { return .untrusted("no_rule") }
        // The report's word isn't taken for how the program was started.
        guard record.launchVerified else { return .untrusted("launch_unverified") }
        if let cwd = record.cwd, !directoryExists(cwd) { return .untrusted("dir_not_found") }
        return .trusted
    }

    // MARK: The process a report names

    /// What the kernel says of a process, for checking a report against.
    public struct ProcessFacts: Equatable, Sendable {
        public var running: Bool
        public var parent: pid_t
        public var uid: uid_t
        /// Seconds since 1970, 0 when it can't be told.
        public var started: Int64
        /// Its whole argument list, argv[0] included; nil when it can't be read.
        public var argv: [String]?
        /// The executable it runs (for a script, the interpreter's); nil when
        /// it can't be read.
        public var executable: String?
        /// The device of its controlling terminal, or -1.
        public var tty: Int64
        /// Its `PATH` as it was started with; nil when it can't be read.
        /// Not to be relied on: on a Mac the kernel hands the environment
        /// over for some processes only (measured: Apple's own programs in
        /// `/bin` and `/usr/bin` never), and "it has none" can't be told
        /// from "it can't be read". A caller that knows the `PATH` its
        /// session started programs with passes that to `launchVerified`.
        public var path: String?
    }

    private static func cString(cap: Int = 1 << 14, fill: (UnsafeMutablePointer<CChar>, Int32) -> Int32) -> String? {
        let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: cap)
        defer { buffer.deallocate() }
        buffer[0] = 0
        guard fill(buffer, Int32(cap)) >= 0 else { return nil }
        return String(cString: buffer)
    }

    public static func facts(of pid: pid_t) -> ProcessFacts {
        var seconds: Int64 = 0, microseconds: Int64 = 0
        _ = libertty_proc_started(pid, &seconds, &microseconds)
        let capacity = 1 << 16
        let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        var used = 0
        let count = libertty_proc_argv_list(pid, buffer, Int32(capacity), &used)
        var argv: [String]?
        if count > 0 {
            var list: [String] = []
            var at = 0
            for _ in 0..<count {
                let end = at + strnlen(buffer + at, used - at)
                list.append(String(decoding: UnsafeBufferPointer(start: buffer + at, count: end - at).map { UInt8(bitPattern: $0) },
                                    as: UTF8.self))
                at = end + 1
            }
            argv = list
        }
        return ProcessFacts(running: libertty_proc_running(pid) == 1, parent: libertty_proc_parent(pid),
                            uid: libertty_proc_uid(pid), started: seconds, argv: argv,
                            executable: cString(fill: { libertty_proc_exe(pid, $0, $1); return 0 }),
                            tty: libertty_proc_tty(pid),
                            path: cString(fill: { libertty_proc_env(pid, "PATH", $0, $1) }))
    }

    public static func isDirectory(_ path: String) -> Bool {
        var st = stat()
        return stat(path, &st) == 0 && Int(st.st_mode) & Int(S_IFMT) == Int(S_IFDIR)
    }

    /// The parents of `pid`, nearest first, as far up as they can be read.
    public static func ancestors(of pid: pid_t, limit: Int = 64) -> [pid_t] {
        var list: [pid_t] = [], at = libertty_proc_parent(pid)
        while at > 1, list.count < limit, !list.contains(at) {
            list.append(at)
            at = libertty_proc_parent(at)
        }
        return list
    }

    /// Whether `pid` is `root` or one of its descendants (as far up as the
    /// parent chain goes; a loop stops it).
    public static func isDescendant(_ pid: pid_t, of root: pid_t) -> Bool {
        var at = pid, seen = Set<pid_t>()
        for _ in 0..<128 {
            if at == root { return true }
            guard at > 1, seen.insert(at).inserted else { return false }
            let parent = libertty_proc_parent(at)
            guard parent > 0, parent != at else { return false }
            at = parent
        }
        return false
    }

    private static func sameFile(_ a: String, _ b: String) -> Bool {
        var x = stat(), y = stat()
        return stat(a, &x) == 0 && stat(b, &y) == 0 && x.st_dev == y.st_dev && x.st_ino == y.st_ino
    }

    /// The first executable named `name` on `path` (an empty entry, the
    /// current directory, is not searched).
    private static func resolve(_ name: String, path: String) -> String? {
        for dir in path.split(separator: ":", omittingEmptySubsequences: true) {
            let candidate = dir + "/" + name
            if access(candidate, X_OK) == 0 { return candidate }
        }
        return nil
    }

    private static func firstLine(of path: String) -> String? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: 256)
        let n = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress, 256) }
        close(fd)
        guard n > 0 else { return nil }
        return String(decoding: bytes[0..<n].prefix { $0 != 0x0A }, as: UTF8.self)
    }

    /// Whether `command` is how the process `facts` describes was really
    /// started, and that process is the program the command starts:
    ///
    /// - its arguments are the command's, element for element — the report
    ///   can't add flags to what was run;
    /// - the executable it runs is the file `argv[0]` names: itself, for an
    ///   absolute path; what `PATH` finds, for a bare name. `argv[0]` as the
    ///   process received it is not trusted (anything may be passed there).
    ///
    /// A script counts when the kernel handed its path to the interpreter
    /// its `#!` line names, or to `env NAME` and `NAME` is what runs.
    /// (On a Mac `/bin/sh` is a small launcher that runs `/bin/bash` in its
    /// place, so the kernel reports bash as the image of a `sh` process and
    /// anything that names `sh` is left unverified — as is anything whose
    /// first line names more than one interpreter.)
    ///
    /// `path` is the `PATH` the session started its programs with. It is
    /// used only when the process's own `PATH` can't be read; without
    /// either, a bare name isn't verified.
    public static func launchVerified(command: [String], facts: ProcessFacts, path: String? = nil) -> Bool {
        guard let program = command.first, let real = facts.argv, let image = facts.executable, !image.isEmpty,
              let search = facts.path ?? path, !search.isEmpty else { return false }
        let args = Array(command.dropFirst())
        func isImage(_ name: String) -> Bool {
            if name.hasPrefix("/") { return sameFile(name, image) }
            return resolve(name, path: search).map { sameFile($0, image) } ?? false
        }
        // The program itself: [argv0] + arguments.
        if real.count == args.count + 1 { return Array(real.dropFirst()) == args && isImage(program) }
        // Started again from the conversation it was in: a resume prefix in
        // front of the arguments it really was started with, and nothing
        // else added — `--resume ID` (Claude Code), `resume ID` (Codex),
        // `--session ID` (Pi, OMP, OpenCode). A hook reporting for the
        // program says this.
        if args.count >= 2, ["--resume", "resume", "--session"].contains(args[0]), isResumeID(args[1]),
           real.count == args.count - 1, Array(real.dropFirst()) == Array(args.dropFirst(2)) {
            return isImage(program)
        }
        // A script: [argv0, script] + arguments.
        guard real.count == args.count + 2, Array(real.dropFirst(2)) == args else { return false }
        let script = real[1]
        let located = program.hasPrefix("/") ? program : resolve(program, path: search)
        guard let located, located == script || sameFile(located, script), let line = firstLine(of: script),
              line.hasPrefix("#!") else { return false }
        // One interpreter, or `env NAME` (which hands the script to NAME the
        // same way). What the kernel shows is [NAME, script] + arguments.
        let words = line.dropFirst(2).split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        switch words.count {
        case 1: return isImage(words[0])
        case 2: return words[0].hasPrefix("/") && words[0].hasSuffix("/env") && isImage(words[1])
        default: return false
        }
    }

    // MARK: The command handed to a shell

    /// A one-time file holding the arguments a restored pane's program is
    /// started with, and the directory it ran in. The pane's shell is asked
    /// to run `libertty +resume-run FILE`; that reads the file once and
    /// starts the program with these arguments as they are. No shell ever
    /// reads them as source text.
    public enum Command {
        public static let maxBytes = 1 << 16
        private static let magic = Array("LPR1".utf8)

        /// Write the file where only this user can read it; its path.
        public static func save(_ argv: [String], cwd: String? = nil, in directory: String = ProgramResume.directory) -> String? {
            guard let program = argv.first, isProgramName(program), argv.count <= maxArguments,
                  argv.allSatisfy(isCleanText), cwd.map({ $0.hasPrefix("/") && isCleanText($0) }) ?? true else { return nil }
            var bytes = magic + le(UInt32(argv.count))
            for argument in argv {
                bytes += le(UInt32(argument.utf8.count)) + Array(argument.utf8)
            }
            bytes += le(UInt32(cwd?.utf8.count ?? 0)) + Array((cwd ?? "").utf8)
            guard bytes.count <= maxBytes else { return nil }
            let dir = directory + "/resume"
            guard (try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])) != nil else { return nil }
            // One that was never run (its pane didn't come back) goes.
            let now = Date().timeIntervalSince1970
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] {
                var st = stat()
                #if os(Linux)
                let modified = st.st_mtim.tv_sec
                #else
                let modified = st.st_mtimespec.tv_sec
                #endif
                if lstat(dir + "/" + name, &st) == 0, now - Double(modified) > 3600 { unlink(dir + "/" + name) }
            }
            let path = dir + "/" + newToken()
            let fd = open(path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return nil }
            let ok = bytes.withUnsafeBytes { raw in
                var written = 0
                while written < raw.count {
                    let n = systemWrite(fd, raw.baseAddress! + written, raw.count - written)
                    if n <= 0 { return false }
                    written += n
                }
                return true
            }
            close(fd)
            guard ok else {
                unlink(path)
                return nil
            }
            return path
        }

        /// Read the file once and remove it. Nil when it isn't a plain file
        /// of this user's that nobody else may read, or isn't a command
        /// this protocol could have carried.
        public static func take(_ path: String) -> (argv: [String], cwd: String?)? {
            let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            var st = stat()
            guard fstat(fd, &st) == 0, Int(st.st_mode) & Int(S_IFMT) == Int(S_IFREG), st.st_uid == getuid(),
                  Int(st.st_mode) & 0o077 == 0, st.st_size >= magic.count + 8, st.st_size <= maxBytes else {
                close(fd)
                return nil
            }
            var bytes = [UInt8](repeating: 0, count: Int(st.st_size))
            var filled = 0
            let ok = bytes.withUnsafeMutableBytes { raw -> Bool in
                while filled < raw.count {
                    let n = read(fd, raw.baseAddress! + filled, raw.count - filled)
                    if n <= 0 { return false }
                    filled += n
                }
                return true
            }
            close(fd)
            unlink(path)  // once only: a second run finds nothing
            guard ok, filled == bytes.count else { return nil }
            // A field of `count` bytes at `at`, or nil when it doesn't fit.
            func field(_ at: inout Int, _ count: Int) -> ArraySlice<UInt8>? {
                guard count >= 0, at + count <= bytes.count else { return nil }
                defer { at += count }
                return bytes[at..<(at + count)]
            }
            func number(_ at: inout Int) -> Int? {
                guard let raw = field(&at, 4) else { return nil }
                return raw.enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
            }
            guard bytes.prefix(magic.count).elementsEqual(magic) else { return nil }
            var at = magic.count
            guard let argc = number(&at), (1...maxArguments).contains(argc) else { return nil }
            var argv: [String] = []
            for _ in 0..<argc {
                guard let length = number(&at), let raw = field(&at, length), let text = String(bytes: raw, encoding: .utf8),
                      isCleanText(text) else { return nil }
                argv.append(text)
            }
            guard let length = number(&at), let raw = field(&at, length), let directory = String(bytes: raw, encoding: .utf8),
                  isCleanText(directory), at == bytes.count, let program = argv.first, isProgramName(program) else { return nil }
            return (argv, directory.isEmpty ? nil : directory)
        }

        private static func le(_ value: UInt32) -> [UInt8] {
            (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * UInt32($0))) }
        }
    }

    // MARK: Recording

    /// Takes the reports of one session and keeps what they say in the
    /// store, under that session's id and no other. liberttyd has one for
    /// each session it starts, and so does the app for the session it
    /// shows; both go through here, so a session shown with no app open is
    /// recorded as it is with one.
    ///
    /// A report is only recorded for a process of this session: alive, this
    /// user's, on this session's terminal, and a descendant of the process
    /// the session started. What is recorded stays data — `trust` decides
    /// later whether it may be run.
    public final class Recorder: @unchecked Sendable {
        public let session: String
        /// The process the session started (its pty's child).
        public let root: pid_t
        /// The session's token, as its programs were given it.
        public let token: String
        /// The `PATH` the session started its programs with, when it is
        /// known: what a bare name in a report is looked up on when the
        /// process's own `PATH` can't be read.
        public let path: String?
        private let store: Store
        private let queue = DispatchQueue(label: "libertty.program-resume")
        /// Only on `queue`.
        private var ended = false
        private var sweepItem: DispatchWorkItem?
        private var sweepAt: Date?

        public init(session: String, root: pid_t, token: String, path: String? = nil,
                    directory: String = ProgramResume.directory) {
            self.session = session
            self.root = root
            self.token = token
            self.path = path
            store = Store(directory: directory)
            sweep(after: 30)
        }

        /// A sequence the terminal didn't know (called while output is
        /// parsed, any lock held): nothing is decided here. Anything that
        /// can't be a report is dropped before it costs a thing — a program
        /// may print such lines by the thousand.
        public func received(_ content: String, truncated: Bool) {
            guard content.hasPrefix("\(osc);"), !truncated else { return }
            let body = Array(content.utf8.dropFirst(5))
            guard body.count <= maxSequenceBytes, lastMacSplit(body) != nil else { return }
            queue.async { [self] in
                guard !ended else { return }
                if settle(content, truncated) { sweep(after: 2) }
            }
        }

        /// The session ended, on purpose or by its program exiting: its
        /// records go with it. (liberttyd ending with its programs — a
        /// reboot, a crash — runs nothing, and they stay for the pane that
        /// comes back without its program.)
        public func end() {
            queue.async { [self] in
                stop()
                store.remove(session)
            }
        }

        /// Take no further reports; what is recorded stays. (Only on
        /// `queue`: `end` calls it there.)
        private func stop() {
            ended = true
            sweepItem?.cancel()
            sweepItem = nil
        }

        /// Stop recording without touching what is recorded: the session
        /// is one this recorder has no business with any more (its window
        /// was told the program has no token, or the feature was turned
        /// off). A report that still arrives is not read.
        public func letGo() { queue.async { [self] in stop() } }

        /// Whether the report changed what is recorded.
        private func settle(_ content: String, _ truncated: Bool) -> Bool {
            let now = Date().timeIntervalSince1970
            return store.update(session) { ledger in
                switch ProgramResume.parse(content: content, truncated: truncated, token: token, now: now,
                                           lastTime: ledger.lastTimes) {
                case .notOurs, .ignored:
                    return  // no effect at all, not even on what is recorded
                case .rejected(let pid, _):
                    guard let pid, owns(pid) else { return }
                    ledger.remove(pid: pid)
                case .accepted(let report):
                    guard owns(report.pid) else { return }
                    guard let argv = report.argv else { return ledger.remove(pid: report.pid) }
                    let facts = ProgramResume.facts(of: report.pid)
                    ledger.record(Record(pid: report.pid, started: facts.started, time: report.time, argv: argv, cwd: report.cwd,
                                         receivedAt: now, launchVerified: ProgramResume.launchVerified(command: argv, facts: facts, path: path),
                                         ancestors: ProgramResume.ancestors(of: report.pid)))
                }
            }
        }

        /// Whether `pid` is a process of this session. (`pid` is the
        /// report's word; what it says is checked against the kernel.)
        private func owns(_ pid: pid_t) -> Bool {
            guard pid > 1, root > 1 else { return false }
            let facts = ProgramResume.facts(of: pid)
            guard facts.running, facts.uid == getuid(), facts.tty >= 0, facts.tty == ProgramResume.facts(of: root).tty,
                  ProgramResume.isDescendant(pid, of: root) else { return false }
            return true
        }

        /// A program that exits takes its record with it: look again in a
        /// moment (so one that ends just before another reports is still
        /// seen), then every so often for as long as the session lives.
        /// One look is ever pending; a sooner one replaces a later one.
        private func sweep(after delay: Double) {
            let due = Date().addingTimeInterval(delay)
            if let at = sweepAt, at <= due { return }
            sweepItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, !self.ended else { return }
                self.sweepItem = nil
                self.sweepAt = nil
                self.store.update(self.session) { $0.prune(alive: ProgramResume.ownerAlive) }
                self.sweep(after: 30)
            }
            sweepItem = item
            sweepAt = due
            queue.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }
}
