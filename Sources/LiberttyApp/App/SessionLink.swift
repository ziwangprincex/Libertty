import Foundation

/// Rex's session links: `libertty://session/<id>`, where `<id>` is the
/// focused pane's session ID (`$LIBERTTY_SESSION`, `libertty +capture`/`+send`
/// take it too). Copy Session Link puts one on the clipboard; opening it
/// brings that session's pane forward here, or attaches the session in the
/// front local window when no window shows it.
enum SessionLink {
    static let scheme = "libertty"

    static func link(for id: String) -> String {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "session"
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        components.percentEncodedPath = "/" + (id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id)
        return components.string ?? "\(scheme)://session/\(id)"
    }

    /// The session ID in `url`, or nil when it names no session (another
    /// scheme, another kind of link, an empty ID).
    static func sessionID(from url: URL) -> String? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == "session" else { return nil }
        let id = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !id.isEmpty else { return nil }
        return id.removingPercentEncoding ?? id
    }
}
