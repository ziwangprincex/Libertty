import Foundation
import LiberttyCore

/// Windows closed with something in them that can start again: a program's
/// resume record (OSC 7577) or an agent's conversation (resume-agents).
/// Kept when the window closes, so reopening Libertty — or asking for a
/// window with none open — brings it back with the conversation resumed,
/// as Rex's restored panes come back to what ran in them.
enum ClosedWindows {
    /// The last few; the oldest go.
    static let limit = 4

    struct Entry: Codable, Equatable {
        var saved: SavedWindow
        var closedAt: Double
    }

    /// While every session is being ended on purpose (Quit and End
    /// Sessions): nothing is kept to come back to.
    static var isSuspended = false

    static var url: URL { Blocks.dataDirectory.appendingPathComponent("closed-windows.json") }

    static func load(from url: URL = url) -> [Entry] {
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return list.sorted { $0.closedAt > $1.closedAt }
    }

    private static func save(_ list: [Entry], to url: URL = url) {
        guard !list.isEmpty else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? data.write(to: url, options: .atomic)) != nil {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    /// Whether anything in `saved` would start again (a pane with a resume
    /// record or a conversation).
    static func resumable(_ saved: SavedWindow) -> Bool {
        func has(_ pane: SavedPane) -> Bool {
            if let children = pane.children { return children.contains(where: has) }
            return pane.resume != nil || pane.resumeCommand != nil
        }
        return saved.tabs.contains { tab in
            (tab.panes.map(has) ?? false) || (tab.parked?.contains(where: { has($0.pane) }) ?? false)
        }
    }

    /// A window closed: kept when it has something to resume.
    static func add(_ saved: SavedWindow, now: Double = Date().timeIntervalSince1970, at url: URL = url) {
        guard !isSuspended, resumable(saved) else { return }
        var list = load(from: url)
        list.insert(Entry(saved: saved, closedAt: now), at: 0)
        if list.count > limit { list.removeLast(list.count - limit) }
        save(list, to: url)
    }

    /// The newest one, taken: it comes back once.
    static func take(at url: URL = url) -> SavedWindow? {
        var list = load(from: url)
        guard !list.isEmpty else { return nil }
        let entry = list.removeFirst()
        save(list, to: url)
        return entry.saved
    }

    /// Forget them (windows are open again, or every session was ended on purpose).
    static func clear(at url: URL = url) { save([], to: url) }
}
