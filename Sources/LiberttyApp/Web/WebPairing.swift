import AppKit
import CryptoKit

/// The secrets Web Access hands out — device tokens and pairing codes — and
/// a comparison of them that takes the same time whatever is presented.
enum WebSecret {
    /// Random bytes, or nil when the system's generator fails: a secret made
    /// of whatever was in memory would be one someone can guess.
    static func randomBytes(_ count: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        return status == errSecSuccess ? bytes : nil
    }

    /// 256 random bits as base64url: what a device presents in the WebSocket's query.
    static func newToken() -> String? {
        randomBytes(32).map {
            Data($0).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
    }

    /// A pairing code's alphabet: 31 characters that can't be mistaken for one another (no 0/O, 1/I/L).
    static let codeAlphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    static let codeLength = 8

    /// A pairing code: 8 characters, about 40 random bits. Each byte is taken
    /// only if it falls in a whole number of alphabet-sized steps (31 × 8 of
    /// 256), so every character is equally likely.
    static func newCode() -> String? {
        let even = codeAlphabet.count * (256 / codeAlphabet.count)
        var code = ""
        while code.count < codeLength {
            guard let bytes = randomBytes(16) else { return nil }
            for byte in bytes where byte < even && code.count < codeLength {
                code.append(codeAlphabet[Int(byte) % codeAlphabet.count])
            }
        }
        return code
    }

    /// A code as typed or as the link carried it, the way it's compared: upper case, without spaces and dashes.
    static func normalizedCode(_ text: String) -> String {
        String(text.uppercased().filter { !$0.isWhitespace && $0 != "-" })
    }

    /// Whether two secrets are the same, in constant time: neither a length that
    /// differs nor a prefix that matches shows in how long it takes.
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var differs = x.count ^ y.count
        for i in 0..<max(x.count, y.count) {
            differs |= (i < x.count ? Int(x[i]) : 0) ^ (i < y.count ? Int(y[i]) : 0)
        }
        return differs == 0
    }
}

/// One device paired with Web Access: its name, when it was paired and when
/// it last connected. Its token is never kept, only its SHA-256.
struct WebDevice: Codable, Equatable {
    var id: String
    var name: String
    /// The SHA-256 of its token, hex.
    var tokenHash: String
    /// Seconds since 1970.
    var created: Double
    var lastSeen: Double?

    enum CodingKeys: String, CodingKey {
        case id, name, created
        case tokenHash = "token_hash"
        case lastSeen = "last_seen"
    }
}

/// The paired devices, in `web-access-devices.json` of Libertty's data
/// folder, private to you (0600). Main thread only.
final class WebDeviceStore {
    static let shared = WebDeviceStore(file: Blocks.dataDirectory.appendingPathComponent("web-access-devices.json"))

    enum Lookup: Equatable {
        case found(WebDevice), none, several
    }

    private let file: URL
    private var devices: [WebDevice] = []
    /// Each device's token hash as bytes, beside `devices`.
    private var digests: [[UInt8]] = []
    /// The `lastSeen` last written for each device: a page that reconnects every
    /// few seconds shouldn't write the file every few seconds.
    private var written: [String: Double] = [:]
    /// The file is there but unreadable. Nothing is let in, and nothing is
    /// written over it: a device revoked in it must not come back through a
    /// file that failed to load.
    private(set) var loadError: String?

    init(file: URL) {
        self.file = file
        load()
    }

    var all: [WebDevice] { devices }

    private func load() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { return }
        // However it was made, it's yours alone from here on.
        if let mode = (try? fm.attributesOfItem(atPath: file.path))?[.posixPermissions] as? NSNumber, mode.intValue & 0o077 != 0 {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        guard let data = try? Data(contentsOf: file), let list = try? JSONDecoder().decode([WebDevice].self, from: data) else {
            loadError = "couldn't read \(file.lastPathComponent)"
            return
        }
        devices = list
        digests = list.map { Self.digest(hex: $0.tokenHash) }
        written = Dictionary(uniqueKeysWithValues: list.compactMap { d in d.lastSeen.map { (d.id, $0) } })
    }

    private static func digest(hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).compactMap { i in
            let start = hex.index(hex.startIndex, offsetBy: i)
            return UInt8(hex[start...hex.index(start, offsetBy: 1)], radix: 16)
        }
    }

    private static func hex(_ digest: SHA256Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Written whole, private from the start (0600).
    private func save() {
        guard loadError == nil else { return }
        let fm = FileManager.default
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(devices) else { return }
        let dir = file.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temp = dir.appendingPathComponent(".web-access-devices-\(UUID().uuidString)")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(temp.path, file.path) != 0 { try? fm.removeItem(at: temp) }
        written = Dictionary(uniqueKeysWithValues: devices.compactMap { d in d.lastSeen.map { (d.id, $0) } })
    }

    /// The device that presented `token`, if any. Every device's hash is
    /// compared in constant time, so timing says nothing about which, if
    /// any, is close.
    func device(forToken token: String) -> WebDevice? {
        guard loadError == nil else { return nil }
        let presented = Array(SHA256.hash(data: Data(token.utf8)))
        var found: Int?
        for (i, digest) in digests.enumerated() {
            var differs = presented.count ^ digest.count
            for j in 0..<max(presented.count, digest.count) {
                differs |= (j < presented.count ? Int(presented[j]) : 0) ^ (j < digest.count ? Int(digest[j]) : 0)
            }
            if differs == 0 { found = i }
        }
        return found.map { devices[$0] }
    }

    /// Pair `token` to a new device called `name`.
    @discardableResult
    func add(name: String, token: String) -> WebDevice? {
        guard loadError == nil else { return nil }
        var id = Self.newID()
        while devices.contains(where: { $0.id == id }) { id = Self.newID() }
        let hash = Self.hex(SHA256.hash(data: Data(token.utf8)))
        let device = WebDevice(id: id, name: Self.cleanName(name), tokenHash: hash, created: Date().timeIntervalSince1970, lastSeen: nil)
        devices.append(device)
        digests.append(Self.digest(hex: hash))
        save()
        return device
    }

    private static func newID() -> String {
        var bytes = [UInt8](repeating: 0, count: 4)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// A device's name as it's kept and shown: one line of single spaces,
    /// 40 characters at most. Whatever was typed (a tab, a line break) that
    /// isn't part of a name becomes a space rather than vanishing, so two
    /// words don't run together.
    static func cleanName(_ raw: String) -> String {
        let spaced = String(raw.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7F ? " " : String($0) }.joined())
        let text = spaced.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let kept = String(text.prefix(40)).trimmingCharacters(in: .whitespaces)
        return kept.isEmpty ? "Device" : kept
    }

    /// A device by its ID, or by the first few characters of it when only one has them.
    func lookup(_ id: String) -> Lookup {
        let wanted = id.lowercased()
        guard !wanted.isEmpty else { return .none }
        if let exact = devices.first(where: { $0.id == wanted }) { return .found(exact) }
        let fits = devices.filter { $0.id.hasPrefix(wanted) }
        guard wanted.count >= 4 else { return fits.isEmpty ? .none : .several }
        return fits.count == 1 ? .found(fits[0]) : (fits.isEmpty ? .none : .several)
    }

    /// The device `id`, removed and forgotten.
    @discardableResult
    func revoke(id: String) -> WebDevice? {
        guard let i = devices.firstIndex(where: { $0.id == id }) else { return nil }
        let device = devices.remove(at: i)
        digests.remove(at: i)
        written[device.id] = nil
        save()
        return device
    }

    @discardableResult
    func renameDevice(id: String, to name: String) -> Bool {
        guard let i = devices.firstIndex(where: { $0.id == id }) else { return false }
        devices[i].name = Self.cleanName(name)
        save()
        return true
    }

    /// The device connected just now.
    func touch(id: String) {
        guard let i = devices.firstIndex(where: { $0.id == id }) else { return }
        let now = Date().timeIntervalSince1970
        devices[i].lastSeen = now
        if now - (written[id] ?? 0) >= 30 { save() }
    }

    /// The paired devices as JSON (`+devices list`): id, name, created and last_seen (ISO 8601, or null).
    func listJSON() -> String {
        let iso = ISO8601DateFormatter()
        let list: [[String: Any]] = devices.map {
            ["id": $0.id, "name": $0.name, "created": iso.string(from: Date(timeIntervalSince1970: $0.created)),
             "last_seen": $0.lastSeen.map { iso.string(from: Date(timeIntervalSince1970: $0)) } ?? NSNull()]
        }
        let json = (try? JSONSerialization.data(withJSONObject: list, options: [.sortedKeys])) ?? Data("[]".utf8)
        return String(decoding: json, as: UTF8.self)
    }
}

/// `libertty +pair` and `+devices` reach the running app as requests of their
/// own (`RemoteControl`), beside `+action` and the pane commands. The app
/// itself doesn't know these kinds, so Web Access listens for them.
@MainActor
enum WebPairingRequests {
    private static var observing = false

    /// Start answering them; called when the app starts Web Access.
    static func start() {
        guard !observing else { return }
        observing = true
        DistributedNotificationCenter.default().addObserver(forName: RemoteControl.notification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated { answer(note) }
        }
    }

    private static func answer(_ note: Notification) {
        guard let info = note.userInfo as? [String: String], RemoteControl.isForUs(info),
              info["kind"] == "pair" || info["kind"] == "devices" else { return }
        guard !RemoteControlPolicy.refuses(info, config: ConfigStore.shared.config) else {
            return RemoteControl.answer(info, ["result": "refused", "message": RemoteControlPolicy.message])
        }
        RemoteControl.answer(info, WebAccess.shared.answer(info))
    }
}

// MARK: The command line

extension CLI {
    private static let pairUsage = "usage: libertty +pair [--name NAME] [--ttl SECONDS] [--json]"
    private static let devicesUsage = "usage: libertty +devices [list] [--json] | libertty +devices revoke ID | libertty +devices rename ID NAME"

    /// The running Libertty's answer to a Web Access request, or nil when it didn't come.
    private static func webAccessAnswer(_ info: [String: String], what: String) -> [String: String]? {
        guard liberttyRunning else { fail("Libertty isn't running"); return nil }
        guard let answer = RemoteControl.request(info, timeout: 5) else {
            fail("Libertty didn't answer (an older version doesn't know \(what))")
            return nil
        }
        if answer["result"] == "refused" {
            // The config this command read allows it: the refusal is from an
            // app that doesn't know the request, which answers every kind it
            // doesn't know that way.
            if store.config.remoteControl, answer["message"] == RemoteControlPolicy.message {
                fail("the running Libertty doesn't know \(what): it's an older version (restart it)")
            } else {
                fail(answer["message"] ?? RemoteControlPolicy.message)
            }
        }
        return answer
    }

    /// `+pair [--name NAME] [--ttl SECONDS] [--json]`: a one-time code that pairs a device.
    static func pair(_ args: [String]) -> Int32 {
        var name = "", ttl: Double?
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            let flag = arg.split(separator: "=", maxSplits: 1).map(String.init)
            let inline = flag.count == 2 ? flag[1] : nil
            switch flag[0] {
            case "--json" where inline == nil: json = true
            case "--name":
                guard let value = inline ?? (i + 1 < args.count ? args[i + 1] : nil) else { fail(pairUsage); return ExitCode.usage }
                if inline == nil { i += 1 }
                name = value
            case "--ttl":
                guard let value = inline ?? (i + 1 < args.count ? args[i + 1] : nil) else { fail(pairUsage); return ExitCode.usage }
                if inline == nil { i += 1 }
                guard let seconds = Double(value), seconds.isFinite, seconds > 0 else {
                    fail("--ttl takes a number of seconds greater than 0")
                    return ExitCode.usage
                }
                ttl = seconds
            default:
                fail(pairUsage)
                return ExitCode.usage
            }
            i += 1
        }
        var request = ["kind": "pair", "name": name]
        if let ttl { request["ttl"] = String(ttl) }
        guard let answer = webAccessAnswer(request, what: "+pair"), answer["result"] != "refused" else { return ExitCode.failure }
        if answer["result"] == "unreachable" {
            fail("Web Access is on, but \(answer["message"] ?? "it isn't listening")")
            return ExitCode.failure
        }
        guard answer["result"] == "ok", let code = answer["code"], let url = answer["url"] else {
            fail("Web Access is off: turn it on in Libertty ▸ Web Access…")
            return ExitCode.failure
        }
        let mode = answer["mode"] ?? ""
        let seconds = Int(answer["expires_in"] ?? "") ?? Int(WebAccess.codeLifetime)
        if json {
            let urls = (try? JSONSerialization.jsonObject(with: Data((answer["urls"] ?? "[]").utf8))) as? [String] ?? []
            let out: [String: Any] = ["code": code, "url": url, "urls": urls, "name": answer["name"] ?? "", "mode": mode,
                                      "expires_in": seconds]
            print(String(decoding: (try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8),
                         as: UTF8.self))
            return ExitCode.ok
        }
        print("Pairing code:  \(code)   (good once, for \(seconds) seconds)")
        print("Open on the device:  \(url)")
        if let device = answer["name"], !device.isEmpty { print("Device name:  \(device)") }
        switch mode {
        case "network":
            print("This code travels in plain HTTP on the local network: anyone on that network who sees it can pair a device. Tailscale mode (My tailnet) is the private one: over HTTPS, to your own devices only.")
        case "local":
            print("Only this Mac can open that URL (Web Access is set to This Mac only). For another device, My tailnet (Tailscale) is the private one: over HTTPS, to your own devices only.")
        case "tailscale":
            print("Served to your tailnet over HTTPS: only your own devices can see the code.")
        default:
            break
        }
        return ExitCode.ok
    }

    /// `+devices [list] [--json] | revoke ID | rename ID NAME`.
    static func devices(_ args: [String]) -> Int32 {
        let words = args.filter { !$0.hasPrefix("-") }
        let op = words.first ?? "list"
        let flags = args.filter { $0.hasPrefix("-") }
        var request = ["kind": "devices", "op": op]
        switch op {
        case "list":
            guard words.count <= 1, flags.allSatisfy({ $0 == "--json" }) else { fail(devicesUsage); return ExitCode.usage }
        case "revoke":
            guard words.count == 2, flags.isEmpty else { fail(devicesUsage); return ExitCode.usage }
            request["id"] = words[1]
        case "rename":
            guard words.count == 3, flags.isEmpty, !words[2].isEmpty else { fail(devicesUsage); return ExitCode.usage }
            request["id"] = words[1]
            request["name"] = words[2]
        default:
            fail(devicesUsage)
            return ExitCode.usage
        }
        guard let answer = webAccessAnswer(request, what: "+devices"), answer["result"] != "refused" else { return ExitCode.failure }
        switch answer["result"] {
        case "ok":
            if op != "list" {
                print("\(op == "revoke" ? "Revoked" : "Renamed") \(answer["name"] ?? "") (\(answer["id"] ?? ""))")
                return ExitCode.ok
            }
            let data = Data((answer["devices"] ?? "[]").utf8)
            let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
            if flags.contains("--json") {
                let pretty = (try? JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .sortedKeys])) ?? data
                print(String(decoding: pretty, as: UTF8.self))
                return ExitCode.ok
            }
            guard !list.isEmpty else {
                print("no devices are paired with Web Access")
                return ExitCode.ok
            }
            let relative = RelativeDateTimeFormatter()
            let now = Date()
            for device in list {
                let seen = (device["last_seen"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
                    .map { relative.localizedString(for: $0, relativeTo: now) } ?? "never connected"
                print("\(device["id"] as? String ?? "")  \(device["name"] as? String ?? "")  \(seen)")
            }
            return ExitCode.ok
        case "none":
            fail("no paired device \(words.count > 1 ? words[1] : "")")
            return ExitCode.notFound
        case "several":
            fail("more than one paired device starts with \(words[1])")
            return ExitCode.notFound
        default:
            fail(devicesUsage)
            return ExitCode.usage
        }
    }
}
