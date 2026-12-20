import Foundation

/// The line icons: the packed data file decoded into its 1438 icons the first time one is
/// asked for (or by `prepare()`, off the main thread).
///
/// This replaced an index of byte ranges into the inflated JSON. In 0.7.16 on macOS 27 every
/// lookup through that index came back nil — the data, and the same scan run again in the
/// process, were fine — so no Kubai icon was drawn. Decoding the whole file is the upstream
/// package's own approach: about half a second and 47 MB, once. A load that fails is not
/// kept, so the next question tries again.
enum LineCatalog {
    private static let condition = NSCondition()
    /// All the icons, by name: nil until loaded.
    private static var icons: [String: LineIcon]?
    private static var loading = false

    private static func load() -> [String: LineIcon]? {
        guard let packed = PackedResource.data("line"),
              let json = try? (packed as NSData).decompressed(using: .zlib) as Data else {
            assertionFailure("KubaiIcons: line.json.deflate is missing or unreadable")
            return nil
        }
        guard let list = try? JSONDecoder().decode([LineIcon].self, from: json) else {
            assertionFailure("KubaiIcons: line.json.deflate does not decode")
            return nil
        }
        return Dictionary(list.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// All the icons, loaded the first time they are asked for. Decoding happens outside
    /// the condition; another thread asking meanwhile waits for that one load rather than
    /// starting its own.
    private static func all() -> [String: LineIcon]? {
        condition.lock()
        while loading { condition.wait() }
        if let icons {
            condition.unlock()
            return icons
        }
        loading = true
        condition.unlock()
        let loaded = load()
        condition.lock()
        icons = loaded
        loading = false
        condition.broadcast()
        let result = icons
        condition.unlock()
        return result
    }

    /// The icon named `name`.
    static func icon(_ name: String) -> LineIcon? { all()?[name] }

    /// Reads and decodes the data file, so the first icon drawn does not wait for it.
    static func prepare() { _ = all() }

    /// How many icons the data file holds.
    static var count: Int { all()?.count ?? 0 }
}

extension KubaiIcons {
    /// Reads the icon data, so the first icon drawn doesn't wait for it. Safe to call from
    /// any thread, and to call more than once.
    public static func prepare() { LineCatalog.prepare() }
}
