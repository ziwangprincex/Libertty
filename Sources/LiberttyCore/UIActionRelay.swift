#if os(Linux)
import Dispatch
import FoundationEssentials
#else
import Foundation
#endif

/// One subscription per application, independent of its PTY attachments.
/// A request may move to another instance only after an explicit no-pane.
final class UIActionRelay {
    private final class Pending {
        let client: Connection
        let done = DispatchSemaphore(value: 0)
        var reply: [String: String]?
        init(client: Connection) { self.client = client }
    }

    private let lock = NSLock()
    private var clients: [Connection] = []
    private var pending: [UUID: Pending] = [:]

    func listen(_ client: Connection) {
        lock.withLock { clients.append(client) }
        defer {
            lock.withLock {
                clients.removeAll { $0 === client }
                for call in pending.values where call.client === client { call.done.signal() }
            }
        }
        while let frame = client.receive(), frame.kind == .uiReply,
              let reply = frame.decode([String: String].self), let token = reply["reply"].flatMap(UUID.init(uuidString:)) {
            lock.withLock {
                guard let call = pending[token], call.client === client, call.reply == nil else { return }
                call.reply = reply
                call.done.signal()
            }
        }
    }

    func forward(_ action: [String: String]) -> [String: String] {
        let apps = lock.withLock { clients }
        guard !apps.isEmpty else { return ["result": "no-client"] }
        let deadline = DispatchTime.now() + (action["kind"] == "forward" ? 20 : 10)
        var missing = ["result": "no-pane"]
        for app in apps.reversed() {
            let id = UUID()
            let call = Pending(client: app)
            let registered = lock.withLock {
                guard clients.contains(where: { $0 === app }), pending.count < 128 else { return false }
                pending[id] = call
                return true
            }
            guard registered else { return ["result": "busy"] }
            var request = action
            // A long-lived prompt can have its own reply token for later events.
            request["uiToken"] = id.uuidString
            if app.send(.uiAction, encoding: request) { _ = call.done.wait(timeout: deadline) }
            guard var answer = lock.withLock({ pending.removeValue(forKey: id)?.reply }) else {
                return ["result": "unreachable", "message": "the window disconnected or timed out"]
            }
            answer["reply"] = nil
            if answer["result"] != "no-pane" { return answer }
            missing = answer
        }
        return missing
    }
}
