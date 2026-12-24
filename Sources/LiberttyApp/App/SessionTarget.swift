import Foundation
import LiberttyCore

/// A selector is resolved once, before the first operation on a session.
/// Only a full ID is ever sent to a mutating daemon method.
enum SessionTarget {
    static func resolve(_ target: String, address: DaemonAddress) throws -> String {
        try find(target, in: sessions(at: address)).id
    }

    static func sessions(at address: DaemonAddress) throws -> [SessionInfo] {
        guard let sessions = DaemonClient.sessions(address: address) else {
            throw AutomationAPI.Failure(address.isRemote ? "can't reach liberttyd on \(address.host)" : "liberttyd isn't running",
                                        CLI.ExitCode.unreachable)
        }
        return sessions
    }

    static func find(_ target: String, in sessions: [SessionInfo]) throws -> SessionInfo {
        let missing = AutomationAPI.Failure("no session matching \(target)", CLI.ExitCode.notFound)
        guard !target.isEmpty else { throw missing }
        if let exact = sessions.first(where: { $0.id == target }) { return exact }
        if target.hasPrefix("#") {
            guard let number = Int(target.dropFirst()), number > 0, number <= sessions.count else { throw missing }
            return sessions[number - 1]
        }
        let named = target.hasPrefix("@")
        let name = named ? String(target.dropFirst()) : target
        guard !name.isEmpty else { throw missing }
        // A stale full ID must never be interpreted as someone else's label.
        let hexadecimal = name.utf8.count <= 8 && name.allSatisfy(\.isHexDigit)
        if !named && hexadecimal && name.count == 8 { throw missing }
        let abbreviated = !named && hexadecimal && name.count >= 4
        let matches = sessions.filter { session in
            session.label == name || (abbreviated && (session.id.hasPrefix(name) || session.id.hasSuffix(name)))
        }
        guard matches.count == 1, let match = matches.first else {
            if matches.isEmpty { throw missing }
            throw AutomationAPI.Failure("ambiguous session \(target), use an ID: " + matches.map(\.id).joined(separator: ", "),
                                        CLI.ExitCode.notFound)
        }
        return match
    }
}
