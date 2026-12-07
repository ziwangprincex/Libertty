import Foundation
import Testing
@testable import LiberttyApp
@testable import LiberttyCore

/// Pairing a device with Web Access, against the real server on a real
/// socket: a one-time code for a device token of its own, what the token
/// opens, and what takes it away again.
///
/// One at a time: each test listens on a port of its own, and a shared
/// `WebAccess` must not answer while another test's does.
///
/// The tests are `async` and wait by suspending: the server's callbacks
/// are delivered on the main queue, which a synchronous test body spinning
/// the run loop never lets run (every `DispatchQueue.main.async` block is
/// left waiting, whatever mode the loop is run in).
@MainActor @Suite(.serialized)
struct WebPairingTests {
    /// A server of its own on a free port, with one pane (no program in it)
    /// and its own file for paired devices.
    private struct Server {
        let web: WebAccess
        let base: URL
        let session: TerminalSession
        let folder: URL
    }

    /// A value a callback on another queue hands back.
    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T?
        init(_ value: T? = nil) { self.value = value }
        func set(_ new: T) { lock.withLock { value = new } }
        var get: T? { lock.withLock { value } }
    }

    /// Suspend (letting the main queue run) until `done`.
    private func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return done()
    }

    private func start(input: Bool = true) async throws -> Server {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("libertty-pairing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let web = WebAccess(devices: WebDeviceStore(file: folder.appendingPathComponent("web-access-devices.json")),
                            token: "master-" + UUID().uuidString)
        let session = try TerminalSession(size: GridSize(cols: 20, rows: 4, widthPx: 0, heightPx: 0), config: Config())
        web.panes = { [WebPane(id: "p1", title: "test", place: "test window", host: nil, session: session)] }
        var config = Config()
        config.webAccess = "local"
        config.webAccessPort = try #require(PortForward.freePort(preferring: 0))
        config.webAccessInput = input
        web.apply(config)
        #expect(await wait(5) { web.listening }, "not listening: \(web.lastError ?? "no error") (mode \(web.mode.rawValue), port \(web.port))")
        return Server(web: web, base: URL(string: "http://127.0.0.1:\(web.port)")!, session: session, folder: folder)
    }

    private func stop(_ server: Server) {
        server.web.stop()
        try? FileManager.default.removeItem(at: server.folder)
    }

    // MARK: Talking to it

    private struct Reply {
        var status: Int
        var headers: [String: String]
        var body: String
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:] }
    }

    private func request(_ server: Server, _ method: String, _ path: String, form: [String: String]? = nil,
                         headers: [String: String] = [:]) async -> Reply {
        var request = URLRequest(url: server.base.appendingPathComponent(path))
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let form {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            request.httpBody = Data(form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
                .joined(separator: "&").utf8)
        }
        let box = Box<Reply>()
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let http = response as? HTTPURLResponse
            let fields = http?.allHeaderFields.reduce(into: [String: String]()) {
                $0[($1.key as? String ?? "").lowercased()] = $1.value as? String ?? ""
            } ?? [:]
            box.set(Reply(status: http?.statusCode ?? 0, headers: fields, body: String(decoding: data ?? Data(), as: UTF8.self)))
        }.resume()
        _ = await wait(5) { box.get != nil }
        return box.get ?? Reply(status: 0, headers: [:], body: "")
    }

    private func submit(_ server: Server, _ code: String, name: String = "Phone", headers: [String: String] = [:]) async -> Reply {
        await request(server, "POST", "/pair", form: ["code": code, "name": name], headers: headers)
    }

    /// What a browser's WebSocket hears, and whether the socket has closed.
    private final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var messages: [[String: Any]] = []
        private var isClosed = false
        func add(_ message: [String: Any]) { lock.withLock { messages.append(message) } }
        func close() { lock.withLock { isClosed = true } }
        var all: [[String: Any]] { lock.withLock { messages } }
        var closed: Bool { lock.withLock { isClosed } }
        func has(_ kind: String) -> Bool { all.contains { $0["t"] as? String == kind } }
    }

    /// The WebSocket address a browser would open, with its token in the query string.
    private func socket(_ server: Server, _ token: String, origin: String? = nil) -> URLRequest {
        var components = URLComponents(url: server.base, resolvingAgainstBaseURL: false)!
        components.scheme = "ws"
        components.path = "/ws"
        components.queryItems = [URLQueryItem(name: "t", value: token)]
        var request = URLRequest(url: components.url!)
        if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
        return request
    }

    private func open(_ server: Server, _ token: String) -> (URLSessionWebSocketTask, Inbox) {
        let task = URLSession.shared.webSocketTask(with: socket(server, token))
        let inbox = Inbox()
        // On URLSession's queue, not the main actor: it only fills the inbox.
        @Sendable func next() {
            task.receive { result in
                switch result {
                case .success(.string(let text)):
                    if let message = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] { inbox.add(message) }
                    next()
                case .success: next()
                case .failure: inbox.close()
                }
            }
        }
        task.resume()
        next()
        return (task, inbox)
    }

    private func send(_ task: URLSessionWebSocketTask, _ message: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: message)
        task.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    /// A code from the running app's side, as `+pair` asks for it.
    private func issue(_ server: Server, name: String = "", ttl: Double? = nil) -> (code: String, url: String) {
        var info = ["kind": "pair", "name": name]
        if let ttl { info["ttl"] = String(ttl) }
        let answer = server.web.answer(info)
        #expect(answer["result"] == "ok")
        return (answer["code"] ?? "", answer["url"] ?? "")
    }

    private func issuedToken(of reply: Reply) -> String? {
        guard reply.status == 200, reply.json["ok"] as? Bool == true else { return nil }
        return reply.json["token"] as? String
    }

    // MARK: A code for a token

    @Test func aCodeIsIssuedAndExchangedForADeviceToken() async throws {
        let server = try await start()
        defer { stop(server) }

        let (code, url) = issue(server, name: "Ada's phone")
        // Eight characters, none that can be mistaken for another; the URL
        // carries the code in its fragment, never in a request line.
        #expect(code.count == 8 && code.allSatisfy { WebSecret.codeAlphabet.contains($0) })
        #expect(url == "http://127.0.0.1:\(server.web.port)/pair#\(code)")
        #expect(server.web.newPairingCode()?.code != code)

        // A wrong code is refused, and counted.
        let wrong = await submit(server, "ZZZZZZZZ")
        #expect(wrong.status == 403 && wrong.json["ok"] as? Bool == false)
        #expect(server.web.recentFailures == 1)

        // The right one is exchanged for a token of the device's own.
        let right = await submit(server, code, name: "Typed on the page")
        let token = try #require(issuedToken(of: right))
        #expect(token != server.web.token && token.count == 43)
        // The device got the name the code was issued with; the page's own
        // name is for when there is none.
        let devices = server.web.devices.all
        #expect(devices.count == 1 && devices[0].name == "Ada's phone")
        #expect(server.web.recentFailures == 1)

        // Only the token's hash is kept, in a file nobody else can read.
        let file = server.folder.appendingPathComponent("web-access-devices.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains(token) && text.contains(devices[0].tokenHash))
        let mode = try #require(FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)
        #expect(mode.intValue & 0o077 == 0)

        // The page a paired device lands on takes the token as its link's fragment.
        let page = await request(server, "GET", "/pair")
        #expect(page.status == 200 && page.headers["content-security-policy"]?.contains("script-src 'nonce-") == true)
        #expect(page.body.contains("location.replace(\"/#\"") && !page.body.contains(code))

        // And the token opens a WebSocket like the master link does.
        let (task, inbox) = open(server, token)
        defer { task.cancel() }
        #expect(await wait(5) { inbox.has("hello") })
        #expect(await wait(5) { inbox.all.contains { ($0["panes"] as? [[String: Any]])?.first?["id"] as? String == "p1" } })
    }

    @Test func aCodeIsGoodOnce() async throws {
        let server = try await start()
        defer { stop(server) }
        let (code, _) = issue(server)
        #expect(issuedToken(of: await submit(server, code)) != nil)
        let again = await submit(server, code)
        #expect(again.status == 403 && issuedToken(of: again) == nil)
        #expect(server.web.devices.all.count == 1)
    }

    @Test func anExpiredCodeIsRefused() async throws {
        let server = try await start()
        defer { stop(server) }
        // A code that lives a third of a second (`+pair` asks for at least one).
        let code = try #require(server.web.newPairingCode(ttl: 0.3)?.code)
        // Expired codes are dropped when one is issued or tried: the try below finds it gone.
        try? await Task.sleep(for: .milliseconds(400))
        let late = await submit(server, code)
        #expect(late.status == 403 && issuedToken(of: late) == nil)
        #expect(server.web.pairingCodes.isEmpty)
        #expect(server.web.devices.all.isEmpty)

        // `+pair --ttl` is kept between one second and a day, whatever it says.
        #expect(server.web.answer(["kind": "pair", "ttl": "0.3"])["expires_in"] == "1")
        #expect(server.web.answer(["kind": "pair", "ttl": "1e300"])["expires_in"] == "86400")
        #expect(server.web.answer(["kind": "pair", "ttl": "soon"])["expires_in"] == "120")
    }

    @Test func fiveWrongTriesKillACode() async throws {
        let server = try await start()
        defer { stop(server) }
        let (code, _) = issue(server)
        for _ in 0..<5 { #expect(await submit(server, "WWWWWWWW").status == 403) }
        #expect(server.web.pairingCodes.isEmpty)
        // Fewer than the limiter's ten a minute, so it wasn't the limiter that refused it.
        #expect(server.web.recentFailures == 5 && !server.web.throttled)
        // Even the right code, now; and that counts as a wrong secret too.
        #expect(issuedToken(of: await submit(server, code)) == nil)
        #expect(server.web.devices.all.isEmpty)
        #expect(server.web.recentFailures == 6 && !server.web.throttled)
    }

    @Test func aTypedCodeIsTakenAsTyped() async throws {
        let server = try await start()
        defer { stop(server) }
        let (code, _) = issue(server)
        let spaced = code.lowercased().map { String($0) }.joined(separator: " ")
        #expect(issuedToken(of: await submit(server, spaced, name: "Tablet")) != nil)
        #expect(server.web.devices.all.first?.name == "Tablet")
    }

    @Test func pastTenWrongSecretsEveryoneWaits() async throws {
        let server = try await start()
        defer { stop(server) }
        let (code, _) = issue(server)
        let (master, masterInbox) = open(server, server.web.token)
        defer { master.cancel() }
        #expect(await wait(5) { masterInbox.has("hello") })
        for i in 0..<10 { #expect(await submit(server, "X\(i)XXXXXX").status == 403) }
        #expect(server.web.throttled)
        // The right code and the master link are refused alike until the minute passes.
        #expect(await submit(server, code).status == 429)
        let (turnedAway, inbox) = open(server, server.web.token)
        defer { turnedAway.cancel() }
        #expect(await wait(5) { inbox.closed } && inbox.all.isEmpty)
        // A wrong secret while everyone waits isn't counted again.
        #expect(server.web.recentFailures == 10)
    }

    @Test func anotherSiteCantPairOrConnect() async throws {
        let server = try await start()
        defer { stop(server) }
        let (code, _) = issue(server)
        let guess = await submit(server, code, headers: ["Origin": "https://evil.example"])
        #expect(guess.status == 403 && issuedToken(of: guess) == nil)
        #expect(server.web.recentFailures == 1)
        #expect(server.web.pairingCodes.count == 1)

        let task = URLSession.shared.webSocketTask(with: socket(server, server.web.token, origin: "https://evil.example"))
        let inbox = Inbox()
        task.receive { _ in inbox.close() }
        task.resume()
        defer { task.cancel() }
        #expect(await wait(5) { inbox.closed } && inbox.all.isEmpty)
    }

    // MARK: The token

    @Test func theTokenStopsWorkingAtOnceWhenTheDeviceIsRevoked() async throws {
        let server = try await start()
        defer { stop(server) }
        let (code, _) = issue(server, name: "Phone")
        let token = try #require(issuedToken(of: await submit(server, code)))
        let device = try #require(server.web.devices.all.first)
        let (task, inbox) = open(server, token)
        defer { task.cancel() }
        #expect(await wait(5) { inbox.has("hello") })

        // As `+devices revoke` asks it.
        let answer = server.web.answer(["kind": "devices", "op": "revoke", "id": device.id])
        #expect(answer["result"] == "ok" && answer["name"] == "Phone")
        // The open socket is closed…
        #expect(await wait(5) { inbox.closed })
        // …and the token is refused like a wrong master link, and counted like one.
        let (again, refused) = open(server, token)
        defer { again.cancel() }
        #expect(await wait(5) { refused.closed } && refused.all.isEmpty)
        #expect(server.web.recentFailures == 1)
        #expect(server.web.devices.all.isEmpty)

        // The master link is untouched.
        let (master, masterInbox) = open(server, server.web.token)
        defer { master.cancel() }
        #expect(await wait(5) { masterInbox.has("hello") })
        // And the device's token is gone from the file, not just from memory.
        let text = try String(contentsOf: server.folder.appendingPathComponent("web-access-devices.json"), encoding: .utf8)
        #expect(!text.contains(device.tokenHash))
    }

    @Test func theMasterLinkStillWorksAndPairsNothing() async throws {
        let server = try await start()
        defer { stop(server) }
        let (task, inbox) = open(server, server.web.token)
        defer { task.cancel() }
        #expect(await wait(5) { inbox.has("hello") })
        #expect(inbox.all.contains { ($0["panes"] as? [[String: Any]])?.first?["id"] as? String == "p1" })
        // The master token is not a pairing code.
        #expect(issuedToken(of: await submit(server, server.web.token)) == nil)
        #expect(server.web.devices.all.isEmpty)
        // Nor is one device's token another device's.
        let (code, _) = issue(server)
        let token = try #require(issuedToken(of: await submit(server, code)))
        #expect(!server.web.accepts(token + "x") && server.web.identify(token) == .device(server.web.devices.all[0].id))
        #expect(server.web.identify(server.web.token) == .master)
    }

    @Test func readOnlyHoldsForADeviceToken() async throws {
        for input in [false, true] {
            let server = try await start(input: input)
            defer { stop(server) }
            let (code, _) = issue(server)
            let token = try #require(issuedToken(of: await submit(server, code)))
            let (task, inbox) = open(server, token)
            defer { task.cancel() }
            #expect(await wait(5) { inbox.has("hello") })
            #expect(inbox.all.first { $0["t"] as? String == "hello" }?["input"] as? Bool == input)
            send(task, ["t": "watch", "id": "p1"])
            send(task, ["t": "text", "text": "typed from the browser"])
            send(task, ["t": "key", "code": "KeyA", "key": "a"])
            // The page can still see the pane…
            #expect(await wait(5) { inbox.has("screen") })
            // …and it answers the next thing asked, by which time the typing was dealt with.
            send(task, ["t": "history"])
            #expect(await wait(5) { inbox.has("history") })
            #expect((server.session.inputMark > 0) == input, "input=\(input) typed=\(server.session.inputMark)")
        }
    }

    // MARK: Devices

    @Test func devicesAreListedRenamedAndRevoked() async throws {
        let server = try await start()
        defer { stop(server) }
        let listed = server.web.answer(["kind": "devices", "op": "list"])
        #expect(listed["result"] == "ok" && listed["devices"] == "[]")
        for name in ["Phone", "Tablet"] {
            let (code, _) = issue(server, name: name)
            #expect(issuedToken(of: await submit(server, code)) != nil)
        }
        let ids = server.web.devices.all.map(\.id)
        #expect(ids.count == 2)
        let json = Data((server.web.answer(["kind": "devices"])["devices"] ?? "").utf8)
        let list = try #require((try? JSONSerialization.jsonObject(with: json)) as? [[String: Any]])
        #expect(list.count == 2 && list.allSatisfy { $0["last_seen"] is String && $0["created"] is String })
        #expect(!String(decoding: json, as: UTF8.self).contains("token"))

        // An ID's first few characters name it when only one has them.
        let renamed = server.web.answer(["kind": "devices", "op": "rename", "id": String(ids[1].prefix(6)), "name": "  Ada's\tiPad\n"])
        #expect(renamed["result"] == "ok" && renamed["name"] == "Ada's iPad")
        #expect(server.web.devices.all[1].name == "Ada's iPad")
        #expect(server.web.answer(["kind": "devices", "op": "rename", "id": "0000", "name": "x"])["result"] == "none")
        // A name with nothing to it becomes a plain one.
        #expect(server.web.answer(["kind": "devices", "op": "rename", "id": ids[1], "name": " \n"])["name"] == "Device")
        // …and it can be named again.
        #expect(server.web.answer(["kind": "devices", "op": "rename", "id": ids[1], "name": "Ada's iPad"])["result"] == "ok")
        // Two characters are too few to name one device.
        #expect(server.web.answer(["kind": "devices", "op": "revoke", "id": String(ids[0].prefix(2))])["result"] == "several")
        #expect(server.web.answer(["kind": "devices", "op": "revoke", "id": ids[0]])["result"] == "ok")
        #expect(server.web.devices.all.map(\.id) == [ids[1]])

        // What was written is what a new store reads.
        let reopened = WebDeviceStore(file: server.folder.appendingPathComponent("web-access-devices.json"))
        #expect(reopened.all.map(\.name) == ["Ada's iPad"] && reopened.loadError == nil)
    }

    /// An ID names a device when it's the whole of it, or when only one
    /// device's ID begins with it and that's at least four characters.
    @Test func anIDNamesOneDeviceOrSeveral() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("libertty-pairing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("web-access-devices.json")
        let devices = [WebDevice(id: "abcd1234", name: "Phone", tokenHash: String(repeating: "0", count: 64), created: 1, lastSeen: nil),
                       WebDevice(id: "abcd5678", name: "Tablet", tokenHash: String(repeating: "1", count: 64), created: 2, lastSeen: 3)]
        try JSONEncoder().encode(devices).write(to: file)
        let store = WebDeviceStore(file: file)
        #expect(store.loadError == nil && store.all.count == 2)
        #expect(store.lookup("abcd1234") == .found(devices[0]))
        #expect(store.lookup("ABCD1234") == .found(devices[0]))
        #expect(store.lookup("abcd5") == .found(devices[1]))
        #expect(store.lookup("abcd") == .several)
        #expect(store.lookup("ab") == .several)
        #expect(store.lookup("") == .none)
        #expect(store.lookup("0000") == .none)
        // A device's token is its hash: the token itself is never what's kept, and so never what's looked up.
        #expect(store.device(forToken: String(repeating: "0", count: 64)) == nil)
    }

    @Test func aStoreThatCantReadItsFileLetsNoOneInAndOverwritesNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("libertty-pairing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("web-access-devices.json")
        try Data("not json".utf8).write(to: file)
        let store = WebDeviceStore(file: file)
        #expect(store.loadError != nil)
        let token = try #require(WebSecret.newToken())
        #expect(store.add(name: "Phone", token: token) == nil)
        #expect(store.device(forToken: token) == nil)
        #expect(try String(contentsOf: file, encoding: .utf8) == "not json")
        // Repaired: the devices are read, and the file is private from then on.
        try Data("[]".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let repaired = WebDeviceStore(file: file)
        #expect(repaired.loadError == nil && repaired.all.isEmpty)
        #expect(repaired.add(name: "Phone", token: token)?.name == "Phone")
        let mode = try #require(FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)
        #expect(mode.intValue & 0o077 == 0)
    }

    @Test func pairingIsOnlyPossibleWhileWebAccessIsOn() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("libertty-pairing-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let web = WebAccess(devices: WebDeviceStore(file: folder.appendingPathComponent("devices.json")), token: "master")
        #expect(web.newPairingCode() == nil)
        #expect(web.answer(["kind": "pair"])["result"] == "off")
        web.apply(Config())
        #expect(web.newPairingCode() == nil && web.pairURLs("ABCD2345").isEmpty)
    }

    // MARK: The secrets themselves

    @Test func secretsAreComparedWhateverTheirLength() {
        #expect(WebSecret.same("abc", "abc") && !WebSecret.same("abc", "abd") && !WebSecret.same("abc", "ab"))
        #expect(!WebSecret.same("", "a") && WebSecret.same("", ""))
        #expect(!WebSecret.same("é", "e"))
        #expect(WebSecret.normalizedCode(" ab-cd 12\n") == "ABCD12")
        #expect(WebSecret.normalizedCode("o0il") == "O0IL")  // 0/O and 1/I/L are never in a code, so they're never taken for one
    }

    @Test func codesAndTokensAreRandomAndWellFormed() throws {
        let codes = try (0..<200).map { _ in try #require(WebSecret.newCode()) }
        #expect(codes.allSatisfy { $0.count == 8 && $0.allSatisfy { WebSecret.codeAlphabet.contains($0) } })
        #expect(Set(codes).count == codes.count)
        // Every character of the alphabet turns up.
        #expect(Set(codes.joined()).count == WebSecret.codeAlphabet.count)
        let tokens = try (0..<50).map { _ in try #require(WebSecret.newToken()) }
        #expect(Set(tokens).count == tokens.count && tokens.allSatisfy { $0.count == 43 && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } })
    }

    @Test func aPairingFormIsRead() {
        #expect(WebClient.form("code=ABCD2345&name=Ada%27s+phone") == ["code": "ABCD2345", "name": "Ada's phone"])
        #expect(WebClient.form("code=ABCD&code=EFGH") == ["code": "ABCD"])  // the first one
        #expect(WebClient.form("name") == ["name": ""])
        #expect(WebClient.form("code=%zz") == ["code": "%zz"])  // malformed escapes are left as they are
        #expect(WebClient.form("") == [:])
    }

    // MARK: The command line

    /// What `+pair` and `+devices` refuse before they ask the running app
    /// anything (so this asks nothing of the Libertty on this Mac). The
    /// answers themselves are `WebAccess.answer`, checked above.
    @Test func theCommandsRefuseWhatTheyDontTake() {
        #expect(CLI.pair(["--bogus"]) == 2)
        #expect(CLI.pair(["--name"]) == 2)
        #expect(CLI.pair(["--json=yes"]) == 2)
        for ttl in ["soon", "0", "-5", "inf", "nan"] { #expect(CLI.pair(["--ttl", ttl]) == 2, "\(ttl)") }
        #expect(CLI.devices(["list", "--json", "x"]) == 2)
        #expect(CLI.devices(["--json", "--all"]) == 2)
        #expect(CLI.devices(["revoke"]) == 2)
        #expect(CLI.devices(["revoke", "1a2b3c4d", "x"]) == 2)
        #expect(CLI.devices(["rename", "1a2b3c4d"]) == 2)
        #expect(CLI.devices(["rename", "1a2b3c4d", ""]) == 2)
        #expect(CLI.devices(["frobnicate"]) == 2)
        // Reading is reading, even with remote-control off (CLITests has the rest).
        var off = Config()
        _ = off.set("remote-control", "false")
        #expect(RemoteControlPolicy.refusal("+devices", ["list", "--json"], config: off) == nil)
        #expect(RemoteControlPolicy.refusal("+devices", ["revoke", "1a2b3c4d"], config: off) == RemoteControlPolicy.message)
    }
}
