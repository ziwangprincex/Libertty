import AppKit
import CryptoKit
import Network

/// One terminal pane a browser can show.
struct WebPane {
    var id: String
    var title: String
    /// Window and tab, for the list.
    var place: String
    var host: String?
    var session: TerminalSession
}

/// Libertty ▸ Web Access… (`web-access`): this Mac's panes in a browser — a
/// phone on the sofa checking a long build, or answering an agent that
/// waits for you. The page shows a pane's live screen as libghostty-vt
/// formats it (colors and all) and sends keys back through the same key
/// encoder as typing here.
///
/// Off by default. `local` listens on this Mac only (use it through an ssh
/// tunnel); `network` on the local network too, in plain HTTP; `tailscale`
/// (Rex's Serve over Tailscale) on this Mac only, served to your tailnet
/// over HTTPS by `tailscale serve`, at the Mac's tailnet name.
/// Every connection needs the secret in the link (256 random bits, kept
/// until New Link replaces it), so nobody without it can see or type
/// anything; a page from another site can't connect either.
@MainActor
final class WebAccess {
    static let shared = WebAccess()

    enum Mode: String { case off, local, network, tailscale }

    private var listener: NWListener?
    private var clients: [ObjectIdentifier: WebClient] = [:]
    private(set) var mode: Mode = .off
    private(set) var port: UInt16 = 0
    private(set) var listening = false
    private(set) var lastError: String?
    var allowsInput = true
    /// `tailscale`: this Mac's name in the tailnet once `tailscale serve` took
    /// the port (`mac.tail1234.ts.net`), and whether it did.
    private(set) var tailnetName: String?
    private(set) var tailscaleServing = false

    /// What the page can show; the app's windows unless a probe replaces it.
    var panes: () -> [WebPane] = {
        ((NSApp.delegate as? AppDelegate)?.windowControllers ?? []).flatMap(\.webPanes)
    }

    static let changed = Notification.Name("LiberttyWebAccessChanged")
    private static let tokenKey = "WebAccessToken"

    /// The devices paired with this Mac (their tokens' hashes), and the pairing codes waiting to be used.
    let devices: WebDeviceStore
    private(set) var pairingCodes: [PairingCode] = []
    private let givenToken: String?

    /// A server of its own, for tests: `token` is its master link's secret
    /// (nothing is read from or written to UserDefaults), `devices` where it
    /// keeps paired devices.
    init(devices: WebDeviceStore = .shared, token: String? = nil) {
        self.devices = devices
        self.givenToken = token
    }

    /// The secret the master link carries. Tests bring their own
    /// (`LIBERTTY_WEB_TOKEN`), which is never saved.
    private(set) lazy var token: String = givenToken
        ?? ProcessInfo.processInfo.environment["LIBERTTY_WEB_TOKEN"]
        ?? UserDefaults.standard.string(forKey: Self.tokenKey) ?? newToken()

    private func newToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        UserDefaults.standard.set(token, forKey: Self.tokenKey)
        return token
    }

    /// New Link: the old one stops working, and its open pages disconnect.
    func resetToken() {
        token = newToken()
        clients.values.forEach { $0.close() }
        clients = [:]
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func apply(_ config: Config) {
        // +pair and +devices reach the app however Web Access is set, and
        // only the app itself answers them: a test's own server must not.
        if self === WebAccess.shared { WebPairingRequests.start() }
        allowsInput = config.webAccessInput
        let wanted = Mode(rawValue: config.webAccess) ?? .off
        let wantedPort = UInt16(clamping: config.webAccessPort)
        guard wanted != mode || wantedPort != port || (wanted != .off && listener == nil) else { return }
        // This Mac only, served to the tailnet or not: the same listener.
        let loopback: Set<Mode> = [.local, .tailscale]
        if listener != nil, wantedPort == port, loopback.contains(mode), loopback.contains(wanted) {
            if mode == .tailscale, tailscaleServing { Self.tailscale(["serve", "--https=\(port)", "off"]) { _, _ in } }
            tailscaleServing = false
            tailnetName = nil
            lastError = nil
            mode = wanted
            if wanted == .tailscale { serveOverTailscale() }
            NotificationCenter.default.post(name: Self.changed, object: nil)
            return
        }
        stop()
        mode = wanted
        port = wantedPort
        if wanted != .off { start() }
    }

    private var bindRetries = 0

    private func start() {
        bindRetries = 0
        if mode == .tailscale { serveOverTailscale() }
        startListening()
    }

    private func startListening() {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let loopback = mode == .local || mode == .tailscale
        if loopback {
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        }
        do {
            let listener = loopback ? try NWListener(using: parameters)
                : try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated { self?.listenerChanged(state) }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            lastError = error.localizedDescription
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }

    func stop() {
        if tailscaleServing { Self.tailscale(["serve", "--https=\(port)", "off"]) { _, _ in } }
        tailscaleServing = false
        tailnetName = nil
        listener?.cancel()
        listener = nil
        listening = false
        pairingCodes = []
        clients.values.forEach { $0.close() }
        clients = [:]
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            listening = true
            lastError = nil
            bindRetries = 0
        case .failed(let error):
            listening = false
            lastError = error.localizedDescription
            listener?.cancel()
            listener = nil
            // The port still held by the listener just let go of: again, shortly.
            if case .posix(.EADDRINUSE) = error, bindRetries < 5, mode != .off {
                bindRetries += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.listener == nil, self.mode != .off else { return }
                        self.startListening()
                    }
                }
            }
        case .cancelled:
            listening = false
        default:
            break
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private func accept(_ connection: NWConnection) {
        let client = WebClient(connection: connection, server: self)
        clients[ObjectIdentifier(client)] = client
        client.start()
    }

    func forget(_ client: WebClient) { clients[ObjectIdentifier(client)] = nil }

    // MARK: Tailscale

    /// The Tailscale command line: `LIBERTTY_TAILSCALE` (tests), the app's,
    /// or one on the usual paths.
    static var tailscaleCLI: String? {
        if let given = ProcessInfo.processInfo.environment["LIBERTTY_TAILSCALE"], !given.isEmpty { return given }
        return ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale",
                "/usr/bin/tailscale"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Run it off the main thread; `done` hears its exit status and output.
    private static func tailscale(_ args: [String], done: @escaping @MainActor (Int32, String) -> Void) {
        guard let cli = tailscaleCLI else {
            return DispatchQueue.main.async { MainActor.assumeIsolated { done(-1, "") } }
        }
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: cli)
            p.arguments = args
            let out = Pipe()
            p.standardOutput = out
            p.standardError = out
            var status: Int32 = -1
            var text = ""
            if (try? p.run()) != nil {
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                status = p.terminationStatus
                text = String(decoding: data, as: UTF8.self)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(status, text) } }
        }
    }

    /// `tailscale serve` takes the port (HTTPS, to the tailnet only) and
    /// hands it on to the listener here; then the Mac's tailnet name.
    private func serveOverTailscale() {
        let port = self.port
        guard Self.tailscaleCLI != nil else {
            lastError = "Tailscale isn't installed (tailscale.com/download), or its command line isn't on this Mac."
            return
        }
        Self.tailscale(["serve", "--bg", "--https=\(port)", "http://127.0.0.1:\(port)"]) { [weak self] status, output in
            guard let self, self.mode == .tailscale, self.port == port else { return }
            guard status == 0 else {
                let said = output.trimmingCharacters(in: .whitespacesAndNewlines)
                self.lastError = "tailscale serve didn't take the port" + (said.isEmpty ? "." : ": " + said)
                return NotificationCenter.default.post(name: Self.changed, object: nil)
            }
            self.tailscaleServing = true
            Self.tailscale(["status", "--json"]) { [weak self] _, json in
                guard let self, self.mode == .tailscale else { return }
                let status = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
                let name = ((status?["Self"] as? [String: Any])?["DNSName"] as? String)?
                    .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                self.tailnetName = name.flatMap { $0.isEmpty ? nil : $0 }
                if self.tailnetName == nil { self.lastError = "Tailscale serves the port, but didn't say this Mac's name: is it signed in?" }
                NotificationCenter.default.post(name: Self.changed, object: nil)
            }
        }
    }

    /// Pages from these may open a WebSocket besides the server's own host:
    /// the tailnet address, which `tailscale serve` hands on as 127.0.0.1.
    var trustedOrigins: Set<String> {
        guard mode == .tailscale, let name = tailnetName else { return [] }
        return ["https://\(name):\(port)", port == 443 ? "https://\(name)" : ""].reduce(into: Set<String>()) { if !$1.isEmpty { $0.insert($1) } }
    }

    // MARK: Who may connect

    /// Who presented a token: the master link, or a paired device (by ID).
    enum Presented: Equatable {
        case master, device(String), none
    }

    /// The master link or any device that hasn't been revoked. Constant time:
    /// the master token and every device's hash are compared whatever is
    /// presented, so timing says nothing about the secret or about which
    /// device, if any, is close.
    func identify(_ presented: String) -> Presented {
        let isMaster = WebSecret.same(presented, token)
        let device = devices.device(forToken: presented)
        if isMaster { return .master }
        return device.map { .device($0.id) } ?? .none
    }

    func accepts(_ presented: String) -> Bool { identify(presented) != .none }

    private var failures: [Date] = []

    /// Wrong secrets, recently: past a few a minute, everyone waits.
    var throttled: Bool { recentFailures >= 10 }

    /// The wrong secrets of the last minute (the master link's and pairing's together).
    var recentFailures: Int {
        failures.removeAll { Date().timeIntervalSince($0) > 60 }
        return failures.count
    }

    func recordFailure() { failures.append(Date()) }

    // MARK: Pairing

    /// A one-time code that pairs a device: 8 characters, good for two minutes unless `ttl` says otherwise.
    struct PairingCode: Equatable {
        var code: String
        var name: String
        var expires: Date
        /// Wrong codes tried while it was waiting; at five it dies.
        var wrongTries = 0
    }

    nonisolated static let codeLifetime: TimeInterval = 120
    nonisolated static let codeWrongTries = 5
    /// Codes waiting at once; a new one beyond this replaces the oldest.
    nonisolated static let codeLimit = 16

    /// What a `POST /pair` came to.
    enum Pairing: Equatable {
        case paired(token: String, device: WebDevice)
        case wrong
        /// Too many wrong secrets lately.
        case throttled
        /// The devices file can't be read, so nothing can be paired.
        case unavailable
    }

    /// A new pairing code, or nil while Web Access is off (or the system's
    /// random numbers fail: a code must never be guessable).
    func newPairingCode(name: String = "", ttl: TimeInterval = codeLifetime) -> PairingCode? {
        guard mode != .off, ttl.isFinite, ttl > 0, let code = WebSecret.newCode() else { return nil }
        pairingCodes.removeAll { $0.expires <= Date() }
        let pairing = PairingCode(code: code, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                  expires: Date().addingTimeInterval(ttl))
        pairingCodes.append(pairing)
        if pairingCodes.count > Self.codeLimit { pairingCodes.removeFirst(pairingCodes.count - Self.codeLimit) }
        NotificationCenter.default.post(name: Self.changed, object: nil)
        return pairing
    }

    /// Exchange a code for a device token of its own. A code is good once,
    /// until it expires, and until five wrong codes are tried against it.
    func pair(submitted: String, name: String) -> Pairing {
        guard !throttled else { return .throttled }
        pairingCodes.removeAll { $0.expires <= Date() }
        let typed = WebSecret.normalizedCode(submitted)
        var matched: Int?
        // Every waiting code is compared, and the one that matched is
        // remembered: how long this takes says nothing about which is right.
        for (i, waiting) in pairingCodes.enumerated() {
            if WebSecret.same(typed, waiting.code) { matched = i }
        }
        guard let matched else {
            // A wrong code counts against every code waiting, and one that has
            // taken five wrong tries is done for.
            recordFailure()
            for i in pairingCodes.indices { pairingCodes[i].wrongTries += 1 }
            pairingCodes.removeAll { $0.wrongTries >= Self.codeWrongTries }
            return .wrong
        }
        let code = pairingCodes[matched]
        // A name given with the code (`+pair --name`, the panel) is the one
        // the device gets; the name it types on the page is for when there is none.
        guard devices.loadError == nil, let token = WebSecret.newToken(),
              let device = devices.add(name: code.name.isEmpty ? name : code.name, token: token) else { return .unavailable }
        pairingCodes.remove(at: matched)
        devices.touch(id: device.id)
        NotificationCenter.default.post(name: Self.changed, object: nil)
        return .paired(token: token, device: device)
    }

    /// Forget a device: its token stops working at once, and its open pages disconnect.
    @discardableResult
    func revokeDevice(id: String) -> Bool {
        guard devices.revoke(id: id) != nil else { return false }
        clients.values.filter { $0.deviceID == id }.forEach { $0.close() }
        NotificationCenter.default.post(name: Self.changed, object: nil)
        return true
    }

    /// What `libertty +pair` and `+devices` ask of the running app.
    func answer(_ info: [String: String]) -> [String: String] {
        switch info["kind"] {
        case "pair":
            guard mode != .off else { return ["result": "off"] }
            guard listening else { return ["result": "unreachable", "message": lastError ?? "it isn't listening on port \(port)"] }
            // A code lives at most a day, however long it was asked for.
            let asked = info["ttl"].flatMap(Double.init) ?? Self.codeLifetime
            let ttl = asked.isFinite ? min(max(asked, 1), 86_400) : Self.codeLifetime
            guard let code = newPairingCode(name: info["name"] ?? "", ttl: ttl) else { return ["result": "off"] }
            let urls = pairURLs(code.code)
            guard !urls.isEmpty else { return ["result": "unreachable", "message": "it doesn't have its Tailscale name yet"] }
            let json = (try? JSONSerialization.data(withJSONObject: urls)) ?? Data("[]".utf8)
            return ["result": "ok", "code": code.code, "url": urls.first ?? "", "urls": String(decoding: json, as: UTF8.self),
                    "name": WebDeviceStore.cleanName(code.name), "mode": mode.rawValue, "expires_in": String(Int(ceil(max(0, code.expires.timeIntervalSinceNow))))]
        case "devices":
            let op = info["op"] ?? "list"
            switch op {
            case "list": return ["result": "ok", "devices": devices.listJSON()]
            case "revoke", "rename":
                switch devices.lookup(info["id"] ?? "") {
                case .none: return ["result": "none"]
                case .several: return ["result": "several"]
                case .found(let device):
                    if op == "revoke" {
                        revokeDevice(id: device.id)
                        return ["result": "ok", "id": device.id, "name": device.name]
                    }
                    let cleaned = WebDeviceStore.cleanName(info["name"] ?? "")
                    devices.renameDevice(id: device.id, to: cleaned)
                    NotificationCenter.default.post(name: Self.changed, object: nil)
                    return ["result": "ok", "id": device.id, "name": cleaned]
                }
            default: return ["result": "unknown"]
            }
        default:
            return ["result": "unknown"]
        }
    }

    // MARK: Links

    /// Where to open it: this Mac's name and addresses (local network), or 127.0.0.1.
    var links: [String] { bases.map { $0 + "/#" + token } }

    /// Where to pair a device: the code after `#`, where no request line carries it.
    func pairURLs(_ code: String) -> [String] { bases.map { $0 + "/pair#" + code } }

    private var bases: [String] {
        guard mode != .off else { return [] }
        let host = ":\(port)"
        if mode == .local { return ["http://127.0.0.1" + host] }
        if mode == .tailscale { return tailnetName.map { ["https://" + $0 + host] } ?? [] }
        var hosts: [String] = []
        if let name = Host.current().localizedName?.replacingOccurrences(of: " ", with: "-"), !name.isEmpty {
            hosts.append(name + ".local")
        }
        hosts += Self.addresses()
        return hosts.map { "http://" + $0 + host }
    }

    private static func addresses() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                result.append(String(cString: host))
            }
        }
        return result
    }
}

/// One browser connection: a page request, or a WebSocket that watches a pane.
@MainActor
final class WebClient {
    private let connection: NWConnection
    private weak var server: WebAccess?
    private var buffer = Data()
    private var upgraded = false
    /// An answer has gone out: nothing more is read as a request.
    private var responded = false
    private var fragments = Data()
    /// The paired device this connection came in as, if it did.
    private(set) var deviceID: String?

    private var watched: String?
    private var sentStyle = ""
    private var sentScreen: TerminalSession.WebScreen?
    private var sentPanes = ""
    private var lastMark: UInt64 = .max
    private var timer: Timer?
    private var ticks = 0

    init(connection: NWConnection, server: WebAccess) {
        self.connection = connection
        self.server = server
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.finish()
                default: break
                }
            }
        }
        connection.start(queue: .main)
        receive()
    }

    func close() {
        if upgraded { sendFrame(opcode: 0x8, Data()) }
        connection.cancel()
        finish()
    }

    private func finish() {
        timer?.invalidate()
        timer = nil
        server?.forget(self)
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let data { self.buffer.append(data) }
                if self.upgraded { self.parseFrames() } else { self.parseRequest() }
                if complete || error != nil { return self.close() }
                self.receive()
            }
        }
    }

    // MARK: HTTP

    private func parseRequest() {
        guard !responded else { return }
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            if buffer.count > 16_384 { respond(431, "Request Header Fields Too Large") }
            return
        }
        let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ").map(String.init) ?? []
        guard parts.count >= 2, parts[0] == "GET" || parts[0] == "POST" else { return respond(405, "Method Not Allowed") }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        // A form's body may come in a packet of its own: the request is taken
        // only once all of it is here.
        if parts[0] == "POST" {
            guard let length = headers["content-length"].flatMap(Int.init), length >= 0 else { return respond(411, "Length Required") }
            guard length <= Self.pairBodyLimit else { return respond(413, "Content Too Large") }
            guard buffer.endIndex >= end.upperBound + length else { return }
        }
        buffer.removeSubrange(..<end.upperBound)
        let target = URLComponents(string: parts[1])
        switch (parts[0], target?.path) {
        case ("GET", "/"), ("GET", "/index.html"):
            guard let nonce = Self.nonce() else { return respond(500, "Internal Server Error") }
            respond(200, "OK", type: "text/html; charset=utf-8", body: Data(WebPage.html(nonce: nonce).utf8),
                    extra: "Content-Security-Policy: default-src 'none'; script-src 'nonce-\(nonce)'; style-src 'unsafe-inline'; connect-src ws: wss:; img-src 'self' data:\r\n")
        case ("GET", "/pair"):
            guard let nonce = Self.nonce() else { return respond(500, "Internal Server Error") }
            respond(200, "OK", type: "text/html; charset=utf-8", body: Data(WebPage.pairHTML(nonce: nonce).utf8),
                    extra: "Content-Security-Policy: default-src 'none'; script-src 'nonce-\(nonce)'; style-src 'unsafe-inline'; connect-src 'self'; img-src 'self' data:; form-action 'none'\r\n")
        case ("GET", "/favicon.ico"):
            if let icon = AppResources.url("favicon.ico").flatMap({ try? Data(contentsOf: $0) }) {
                respond(200, "OK", type: "image/x-icon", body: icon)
            } else {
                respond(404, "Not Found")
            }
        case ("GET", "/ws"):
            upgrade(headers: headers, token: target?.queryItems?.first { $0.name == "t" }?.value ?? "")
        case ("POST", "/pair"):
            pair(headers: headers)
        default:
            respond(404, "Not Found")
        }
    }

    /// A fresh nonce each time: only the page's own script may run.
    private static func nonce() -> String? {
        WebSecret.randomBytes(16).map { Data($0).base64EncodedString() }
    }

    /// The most a pairing form may be: a code and a name.
    static let pairBodyLimit = 1024

    /// `POST /pair`: a pairing code for a device token of its own. The code
    /// is in the form's body (it came to the page as the link's fragment,
    /// which no request carries).
    private func pair(headers: [String: String]) {
        guard let server else { return respond(400, "Bad Request") }
        // A form on another site may not guess at codes from here. Its tries
        // count like any other wrong code (a browser sends such a form
        // without asking first).
        guard !foreign(headers, server: server) else {
            server.recordFailure()
            return respond(403, "Forbidden")
        }
        guard headers["content-type"]?.lowercased().hasPrefix("application/x-www-form-urlencoded") == true else {
            return respond(415, "Unsupported Media Type")
        }
        let length = headers["content-length"].flatMap(Int.init) ?? 0
        guard buffer.count >= length else { return }  // the rest is still coming
        let body = String(decoding: buffer.prefix(length), as: UTF8.self)
        buffer.removeFirst(length)
        let form = Self.form(body)
        let answer = server.pair(submitted: form["code"] ?? "", name: form["name"] ?? "")
        let json: [String: Any]
        let status: (Int, String)
        switch answer {
        case .paired(let token, _):
            json = ["ok": true, "token": token]
            status = (200, "OK")
        case .wrong:
            json = ["ok": false, "error": "That code isn't right, or it has expired. Ask Libertty for a new one."]
            status = (403, "Forbidden")
        case .throttled:
            json = ["ok": false, "error": "Too many wrong codes. Wait a minute, then ask Libertty for a new code."]
            status = (429, "Too Many Requests")
        case .unavailable:
            json = ["ok": false, "error": "Libertty can't save paired devices right now."]
            status = (503, "Service Unavailable")
        }
        // The token goes to the device that asked, and nowhere else.
        respond(status.0, status.1, type: "application/json", body: Data((try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)))
    }

    /// An `application/x-www-form-urlencoded` body: the first value of each name.
    static func form(_ body: String) -> [String: String] {
        func decode(_ text: Substring) -> String {
            (text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(text))
        }
        var out: [String: String] = [:]
        for pair in body.split(separator: "&") {
            let halves = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = decode(halves[0])
            if out[name] == nil { out[name] = halves.count > 1 ? decode(halves[1]) : "" }
        }
        return out
    }

    /// Whether the request came from a page of another site.
    private func foreign(_ headers: [String: String], server: WebAccess) -> Bool {
        guard let origin = headers["origin"], let host = headers["host"] else { return false }
        return URL(string: origin)?.hostAndPort != host && !server.trustedOrigins.contains(origin.lowercased())
    }

    private func respond(_ status: Int, _ reason: String, type: String = "text/plain", body: Data? = nil, extra: String = "") {
        guard !responded else { return }
        responded = true
        let body = body ?? Data((reason + "\n").utf8)
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n" + extra
        head += "Cache-Control: no-store\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\n"
        head += "X-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { [weak self] _ in
            MainActor.assumeIsolated { self?.connection.cancel() }
        })
    }

    private func upgrade(headers: [String: String], token: String) {
        guard let server, headers["upgrade"]?.lowercased() == "websocket", let key = headers["sec-websocket-key"] else {
            return respond(400, "Bad Request")
        }
        // Only the page Libertty served (same host and port) may open it.
        // Or (Tailscale) the tailnet address it was served at.
        if foreign(headers, server: server) { return respond(403, "Forbidden") }
        guard !server.throttled else { return respond(429, "Too Many Requests") }
        // A revoked or unknown device token is refused as a wrong master link is.
        switch server.identify(token) {
        case .none:
            server.recordFailure()
            return respond(403, "Forbidden")
        case .master:
            break
        case .device(let id):
            deviceID = id
            server.devices.touch(id: id)
        }
        let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
        let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .idempotent)
        upgraded = true
        let theme = ConfigStore.shared.config.resolvedTheme
        send(["t": "hello", "input": server.allowsInput, "fg": theme.foreground.hexString, "bg": theme.background.hexString,
              "cursor": theme.cursor.hexString])
        sendPanes()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        parseFrames()
    }

    // MARK: WebSocket

    /// What a frame's header says (whether it ends a message, its opcode, its
    /// payload's length, where its mask starts), or that it's refused.
    enum FrameHeader: Equatable {
        case frame(fin: Bool, opcode: UInt8, length: Int, offset: Int)
        case refused
    }

    /// The largest frame, and message, a browser typing sends here.
    static let frameLimit = 1 << 20

    /// The header at the front of `bytes`: nil until all of it has come;
    /// refused for a frame this server never takes — unmasked (browsers
    /// always mask), or longer than `frameLimit`. A 64-bit length is checked
    /// as such: with its top bit set (RFC 6455 says it's 0) it would come out
    /// negative as an Int, and slicing the buffer with it traps.
    static func frameHeader(_ bytes: [UInt8]) -> FrameHeader? {
        guard bytes.count >= 2 else { return nil }
        let fin = bytes[0] & 0x80 != 0, opcode = bytes[0] & 0x0F
        let masked = bytes[1] & 0x80 != 0
        var length = UInt64(bytes[1] & 0x7F), offset = 2
        if length == 126 {
            guard bytes.count >= 4 else { return nil }
            length = UInt64(bytes[2]) << 8 | UInt64(bytes[3])
            offset = 4
        } else if length == 127 {
            guard bytes.count >= 10 else { return nil }
            length = bytes[2..<10].reduce(0) { $0 << 8 | UInt64($1) }
            offset = 10
        }
        guard masked, length <= UInt64(frameLimit) else { return .refused }
        return .frame(fin: fin, opcode: opcode, length: Int(length), offset: offset)
    }

    private func parseFrames() {
        while buffer.count >= 2 {
            guard let header = Self.frameHeader([UInt8](buffer.prefix(14))) else { return }
            guard case let .frame(fin, opcode, length, offset) = header else { return close() }
            guard buffer.count >= offset + 4 + length else { return }
            let start = buffer.startIndex
            let mask = [UInt8](buffer[(start + offset)..<(start + offset + 4)])
            var payload = [UInt8](buffer[(start + offset + 4)..<(start + offset + 4 + length)])
            for i in payload.indices { payload[i] ^= mask[i % 4] }
            buffer.removeSubrange(start..<(start + offset + 4 + length))
            switch opcode {
            case 0x0, 0x1:
                // A message in pieces is held whole until its last: no bigger than one frame may be.
                guard fragments.count + payload.count <= Self.frameLimit else { return close() }
                fragments.append(contentsOf: payload)
                if fin {
                    handle(fragments)
                    fragments = Data()
                }
            case 0x8: return close()
            case 0x9: sendFrame(opcode: 0xA, Data(payload))
            default: break
            }
        }
    }

    private func sendFrame(opcode: UInt8, _ payload: Data) {
        var frame = Data([0x80 | opcode])
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else if payload.count < 1 << 16 {
            frame.append(126)
            frame.append(UInt8(payload.count >> 8))
            frame.append(UInt8(payload.count & 0xFF))
        } else {
            frame.append(127)
            for shift in stride(from: 56, through: 0, by: -8) { frame.append(UInt8((payload.count >> shift) & 0xFF)) }
        }
        frame.append(payload)
        connection.send(content: frame, completion: .idempotent)
    }

    private func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        sendFrame(opcode: 0x1, data)
    }

    // MARK: Messages

    private func handle(_ data: Data) {
        guard let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let kind = message["t"] as? String else { return }
        switch kind {
        case "watch":
            watched = message["id"] as? String
            sentScreen = nil
            lastMark = .max
            tick()
        case "key":
            guard server?.allowsInput == true, let pane = watchedPane, !pane.session.hasExited else { return }
            pane.session.sendWebKey(code: message["code"] as? String ?? "", key: message["key"] as? String ?? "",
                                    ctrl: message["ctrl"] as? Bool ?? false, alt: message["alt"] as? Bool ?? false,
                                    shift: message["shift"] as? Bool ?? false, meta: message["meta"] as? Bool ?? false)
        case "text":
            guard server?.allowsInput == true, let pane = watchedPane, !pane.session.hasExited,
                  let text = message["text"] as? String, !text.isEmpty else { return }
            // Typing goes as typed; anything with a line break is a paste
            // (bracketed for programs that ask, and nothing that could run
            // commands unasked).
            if !text.contains(where: { $0.isNewline }) {
                pane.session.sendText(text)
            } else if pane.session.paste(text, allowUnsafe: false) == .needsConfirmation {
                send(["t": "notice", "text": "Libertty didn't send that: it could run commands. Paste it on the Mac."])
            }
        case "history":
            guard let pane = watchedPane else { return }
            send(["t": "history", "id": pane.id, "text": pane.session.scrollbackText()])
        default:
            break
        }
    }

    private var watchedPane: WebPane? {
        guard let watched, let server else { return nil }
        return server.panes().first { $0.id == watched }
    }

    private func tick() {
        ticks += 1
        if ticks % 40 == 0 { sendPanes() }
        guard let watched else { return }
        guard let pane = watchedPane else {
            send(["t": "gone", "id": watched])
            self.watched = nil
            return
        }
        // Only when there was output (or once a second, for a resize).
        let mark = pane.session.outputMark.count
        guard mark != lastMark || ticks % 20 == 0 else { return }
        lastMark = mark
        guard let screen = pane.session.webScreen(), screen != sentScreen else { return }
        sentScreen = screen
        var html = screen.html
        if let end = html.range(of: "</style>") {
            let style = String(html[..<end.upperBound])
            html = String(html[end.upperBound...])
            if style != sentStyle {
                sentStyle = style
                send(["t": "style", "css": style.replacingOccurrences(of: "<style>", with: "").replacingOccurrences(of: "</style>", with: "")])
            }
        }
        send(["t": "screen", "id": pane.id, "html": html, "cols": screen.cols, "rows": screen.rows,
              "cursor": screen.cursor ?? NSNull(), "title": pane.title, "exited": pane.session.hasExited])
    }

    private func sendPanes() {
        guard let server else { return }
        let list = server.panes().map { ["id": $0.id, "title": $0.title, "place": $0.place, "host": $0.host ?? ""] }
        guard let data = try? JSONSerialization.data(withJSONObject: list), let text = String(data: data, encoding: .utf8),
              text != sentPanes else { return }
        sentPanes = text
        send(["t": "panes", "panes": list])
    }
}

private extension URL {
    /// "host:port" as a Host header says it.
    var hostAndPort: String? { host.map { h in port.map { "\(h):\($0)" } ?? h } }
}
