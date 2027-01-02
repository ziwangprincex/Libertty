import AppKit
import LiberttyCore

/// One connection for actions addressed to any window of this Mac, including
/// its SSH windows. Requests are evaluated by the same main-thread handlers as
/// menu/CLI actions. No background SSH connection grants access to this Mac.
final class WindowActions {
    private let handle: ([String: String]) -> Void
    private static let replies = DispatchQueue(label: "libertty.window-replies")
    private static var waiting: [String: Connection] = [:]  // main thread
    private static let oneWay: Set<String> = ["action", "open", "attach", "connect", "new-window", "browser", "prompt"]
    private static let requests: Set<String> = ["tab", "inspect-tab", "zoom", "focus", "split", "move-pane", "swap-pane",
                                                "resize-pane", "list-panes", "save-layout", "resume", "queue", "workbench", "forward", "pair", "devices"]
    private var listening = false
    private var connection: Connection?

    init(handle: @escaping ([String: String]) -> Void) { self.handle = handle }

    deinit { connection?.close() }

    func listen() {
        guard !listening else { return }
        listening = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer {
                DispatchQueue.main.async { [weak self] in
                    self?.connection = nil
                    self?.listening = false
                }
            }
            guard let client = Connection.connect() else { return }
            defer { client.close() }
            client.setSendTimeout(5)
            client.setReceiveTimeout(5)
            guard client.send(.hello, json: ["version": Wire.version, "client": "window actions"]),
                  let hello = client.receive(), hello.kind == .welcome,
                  (hello.json["features"] as? [String])?.contains("uiActions") == true,
                  client.send(.uiListen) else { return }
            client.setReceiveTimeout(0)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return client.close() }
                self.connection = client
            }
            while let frame = client.receive(), frame.kind == .uiAction,
                  let request = frame.decode([String: String].self), let token = request["uiToken"] {
                DispatchQueue.main.sync {
                    guard let self else { return client.close() }
                    self.receive(request, token: token, from: client)
                }
            }
        }
    }

    private func receive(_ info: [String: String], token: String, from client: Connection) {
        let kind = info["kind"] ?? "action"
        var request = info
        request["uiToken"] = nil
        Self.waiting[token] = client
        if Self.oneWay.contains(kind) {
            Self.answer(token, ["result": "delivered"])
            // Browser output, editor close and prompt progress have their
            // own protocols that live longer than the delivery request.
            if !RemoteControlPolicy.refuses(request, config: ConfigStore.shared.config) { handle(request) }
            else { RemoteControl.answer(request, ["result": "refused", "message": RemoteControlPolicy.message]) }
            return
        }
        guard Self.requests.contains(kind), !RemoteControlPolicy.refuses(request, config: ConfigStore.shared.config) else {
            return Self.answer(token, ["result": "refused", "message": RemoteControlPolicy.message])
        }
        request["reply"] = "ui:" + token
        if kind == "workbench" {
            return Self.answer(token, WorkbenchCLI.handle(request, in: PromptQueues.controllers))
        }
        if kind == "pair" || kind == "devices" {
            return Self.answer(token, MainActor.assumeIsolated { WebAccess.shared.answer(request) })
        }
        handle(request)
        if Self.waiting[token] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { Self.waiting[token] = nil }
        }
    }

    static func answer(_ token: String, _ answer: [String: String]) {
        guard let client = waiting.removeValue(forKey: token) else { return }
        replies.async {
            var reply = answer
            reply["reply"] = token
            if !client.send(.uiReply, encoding: reply) { client.close() }
        }
    }

    /// nil means the request was never submitted and a legacy receiver may
    /// answer instead. Once sent, even a lost reply must not cause a retry.
    static func request(_ info: [String: String], timeout: Double) -> [String: String]? {
        let kind = info["kind"] ?? "action"
        guard requests.contains(kind) || oneWay.contains(kind), let client = Connection.connect() else { return nil }
        defer { client.close() }
        client.setReceiveTimeout(timeout)
        client.setSendTimeout(timeout)
        guard client.send(.hello, json: ["version": Wire.version, "client": "UI request"]),
              let welcome = client.receive(), welcome.kind == .welcome,
              (welcome.json["features"] as? [String])?.contains("uiActions") == true else { return nil }
        guard client.send(.uiAction, encoding: info), let frame = client.receive(), frame.kind == .result,
              let answer = frame.decode([String: String].self) else { return ["result": "unreachable"] }
        return answer["result"] == "no-client" ? nil : answer
    }
}
