import Foundation

/// The line icons: the packed data file is split into its icons once, and each icon is decoded
/// the first time it is drawn.
///
/// The file holds all 1438 icons, and a decoded icon is its paths and lengths: decoding them
/// all at once, as the package does, takes about half a second and keeps about 47 MB for an
/// app that draws a couple of hundred of them. Here the inflated JSON stays as bytes (5 MB)
/// and only the icons drawn are decoded.
enum LineCatalog {
    private struct Index {
        /// The whole file, inflated.
        let json: Data
        /// Where each icon's object starts and ends in `json`.
        let ranges: [String: Range<Int>]
    }

    private static let index: Index? = {
        guard let packed = PackedResource.data("line"),
              let json = try? (packed as NSData).decompressed(using: .zlib) as Data else {
            assertionFailure("KubaiIcons: line.json.deflate is missing or unreadable")
            return nil
        }
        var ranges: [String: Range<Int>] = [:]
        json.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var depth = 0, start = 0, inString = false, escaped = false
            for i in 0..<bytes.count {
                let b = bytes[i]
                if inString {
                    if escaped { escaped = false } else if b == 0x5C { escaped = true } else if b == 0x22 { inString = false }
                    continue
                }
                switch b {
                case 0x22: inString = true
                case 0x5B, 0x7B:
                    if depth == 1 { start = i }
                    depth += 1
                case 0x5D, 0x7D:
                    depth -= 1
                    if depth == 1, let name = name(ofObjectAt: start, in: bytes) { ranges[name] = start..<(i + 1) }
                default: break
                }
            }
        }
        return Index(json: json, ranges: ranges)
    }()

    /// The icon's name, the first thing its object says (`{"name":"…"`), read as bytes.
    private static func name(ofObjectAt start: Int, in bytes: UnsafeBufferPointer<UInt8>) -> String? {
        let opening: [UInt8] = [0x7B, 0x22, 0x6E, 0x61, 0x6D, 0x65, 0x22, 0x3A, 0x22]  // {"name":"
        guard start + opening.count < bytes.count, bytes[start..<(start + opening.count)].elementsEqual(opening) else { return nil }
        var end = start + opening.count
        while end < bytes.count, bytes[end] != 0x22 { end += 1 }
        guard end < bytes.count else { return nil }
        return String(decoding: UnsafeBufferPointer(rebasing: bytes[(start + opening.count)..<end]), as: UTF8.self)
    }

    private static let lock = NSLock()
    private static var decoded: [String: LineIcon] = [:]

    /// The icon named `name`, decoded if this is its first use.
    static func icon(_ name: String) -> LineIcon? {
        lock.lock()
        if let icon = decoded[name] {
            lock.unlock()
            return icon
        }
        lock.unlock()
        guard let index, let range = index.ranges[name] else { return nil }
        // Decoded without the lock: two threads asking for the same icon decode it twice, once.
        guard let icon = try? JSONDecoder().decode(LineIcon.self, from: index.json.subdata(in: range)) else {
            assertionFailure("KubaiIcons: \(name) does not decode")
            return nil
        }
        lock.lock()
        decoded[name] = icon
        lock.unlock()
        return icon
    }

    /// Reads and splits the data file, so the first icon drawn does not wait for it.
    static func prepare() { _ = index }

    /// How many icons the data file holds.
    static var count: Int { index?.ranges.count ?? 0 }
}

extension KubaiIcons {
    /// Reads and indexes the icon data, so the first icon drawn doesn't wait for it. Safe to
    /// call from any thread, and to call more than once.
    public static func prepare() { LineCatalog.prepare() }
}
