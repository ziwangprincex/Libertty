import Foundation

/// The package's icon data: JSON compressed with raw DEFLATE by tools/swift.mjs.
enum PackedResource {
    /// Where Libertty keeps the icon data: `Resources/kubai-icons` in the app bundle, or in the
    /// repository when running from `swift build` (and in the tests).
    /// Sources/KubaiIcons/Resources.swift -> repository root
    static let directory: URL? = [Bundle.main.resourceURL?.appendingPathComponent("kubai-icons"),
                                  URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                                      .deletingLastPathComponent().deletingLastPathComponent()
                                      .appendingPathComponent("Resources/kubai-icons")]
        .compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("line.json.deflate").path) }

    /// The packed file, as stored.
    static func data(_ name: String) -> Data? {
        guard let url = directory?.appendingPathComponent("\(name).json.deflate") else {
            assertionFailure("KubaiIcons: \(name).json.deflate is missing")
            return nil
        }
        return try? Data(contentsOf: url)
    }
}

/// Any JSON value, for the line effects' settings, which differ from effect to effect.
enum JSONValue: Decodable, Sendable, Equatable {
    case number(Double), string(String), bool(Bool), array([JSONValue]), object([String: JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    var number: Double? { if case .number(let n) = self { return n }; return nil }
    var string: String? { if case .string(let s) = self { return s }; return nil }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    var object: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    /// A number or a list of numbers, as a list (JS `[].concat(v)`).
    var numbers: [Double]? {
        if let n = number { return [n] }
        return array?.compactMap(\.number)
    }
    /// JS truthiness, for flags like `by`.
    var truthy: Bool {
        switch self {
        case .null: return false
        case .bool(let b): return b
        case .number(let n): return n != 0 && !n.isNaN
        case .string(let s): return !s.isEmpty
        case .array, .object: return true
        }
    }
}
