import AppKit
import CoreText

/// The terminal font family at one pixel scale, and the cell grid it implies.
/// All metrics are in device pixels so glyphs land on whole pixels.
final class FontSet {
    struct Style: OptionSet, Hashable {
        let rawValue: UInt8
        static let bold = Style(rawValue: 1)
        static let italic = Style(rawValue: 2)
    }

    let pointSize: CGFloat
    let scale: CGFloat
    let cellWidth: Int
    let cellHeight: Int
    /// Baseline, measured down from the top of the cell.
    let baseline: Int
    let underlinePosition: Int
    let underlineThickness: Int
    let strikethroughPosition: Int

    private let fonts: [UInt8: CTFont]
    /// `font-thicken`: how much heavier to draw (0 none, 1 the most); the
    /// rasterizer strokes glyphs by it.
    let thicken: CGFloat
    /// The styles drawn as faux bold (`font-synthetic-style`): the font has
    /// no bold face for them, so the rasterizer strokes the regular one.
    let emboldened: Set<UInt8>
    /// The styles drawn as faux italic: the regular (or bold) face slanted.
    let slanted: Set<UInt8>
    /// How far a faux italic leans: x moves this much per unit of height
    /// (about 14°, a little less than a typical italic's overhang).
    static let italicSkew: CGFloat = 0.25
    /// What it was made from: two font sets with the same draw the same
    /// glyphs, so their panes share an atlas (GlyphAtlas.shared).
    let key: String

    static let preferredFamilies = [FontRegistry.bundledFamily, "JetBrains Mono", "SF Mono", "Menlo"]

    /// One of a family's faces: its style name ("SemiBold Italic"), its
    /// PostScript name, how heavy, and whether it slants.
    struct Face: Equatable {
        var style: String
        var postScript: String
        var weight: Double
        var italic: Bool
    }

    /// `family`'s faces, upright ones first, each lightest first.
    static func faces(of family: String) -> [Face] {
        FontRegistry.registerBundledFonts()
        let wanted = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
        let found = CTFontDescriptorCreateMatchingFontDescriptors(wanted, Set([kCTFontFamilyNameAttribute as String]) as CFSet)
            as? [CTFontDescriptor] ?? []
        var faces: [Face] = []
        for d in found {
            guard let style = CTFontDescriptorCopyAttribute(d, kCTFontStyleNameAttribute) as? String,
                  let name = CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute) as? String,
                  !faces.contains(where: { $0.postScript == name }) else { continue }
            let traits = CTFontDescriptorCopyAttribute(d, kCTFontTraitsAttribute) as? [CFString: Any] ?? [:]
            let weight = (traits[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? 0
            let symbolic = (traits[kCTFontSymbolicTrait] as? NSNumber)?.uint32Value ?? 0
            faces.append(Face(style: style, postScript: name, weight: weight,
                              italic: symbolic & CTFontSymbolicTraits.traitItalic.rawValue != 0))
        }
        return faces.sorted { ($0.italic ? 1 : 0, $0.weight) < ($1.italic ? 1 : 0, $1.weight) }
    }

    /// `family` comes first when given; a family that isn't installed falls
    /// back to the bundled font. `cellHeightAdjust` is `adjust-cell-height`,
    /// `cellWidthAdjust` `adjust-cell-width`.
    init(family: String = "", fallbacks: [String] = [], styles: FontStyles = FontStyles(), pointSize: CGFloat, scale: CGFloat,
         cellHeightAdjust: MetricAdjust = .none, cellWidthAdjust: MetricAdjust = .none, thicken: CGFloat = 0) {
        FontRegistry.registerBundledFonts()
        self.pointSize = pointSize
        self.scale = scale
        self.thicken = max(0, min(1, thicken))
        key = [family, fallbacks.joined(separator: "\u{1}"), styles.regular, styles.bold, styles.italic, styles.boldItalic,
               styles.synthesis.configString,
               "\(pointSize)", "\(scale)", "\(cellHeightAdjust)", "\(cellWidthAdjust)", "\(self.thicken)"].joined(separator: "\u{0}")
        let pixelSize = pointSize * scale

        let families = family.isEmpty ? Self.preferredFamilies : [family] + Self.preferredFamilies
        var regular = families.lazy
            .compactMap { name -> CTFont? in
                // By family, not PostScript name: "JetBrains Mono" has no font of that name.
                let descriptor = CTFontDescriptorCreateWithAttributes(
                    [kCTFontFamilyNameAttribute: name] as CFDictionary)
                let font = CTFontCreateWithFontDescriptor(descriptor, pixelSize, nil)
                return (CTFontCopyFamilyName(font) as String).caseInsensitiveCompare(name) == .orderedSame ? font : nil
            }
            .first ?? CTFontCreateUIFontForLanguage(.userFixedPitch, pixelSize, nil)!

        // Characters the font lacks: the `font-family` fallbacks in their
        // order, then the bundled Nerd Font (prompt themes draw its icons and
        // Powerline arrows from the Private Use Area, which ordinary fonts
        // lack), then the system's own fallback.
        let primary = CTFontCopyFamilyName(regular) as String
        var cascade = fallbacks.filter { !$0.isEmpty && $0.caseInsensitiveCompare(primary) != .orderedSame }
        if primary != FontRegistry.bundledFamily, !cascade.contains(FontRegistry.bundledFamily) { cascade.append(FontRegistry.bundledFamily) }
        let list = cascade.map { CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: $0] as CFDictionary) }
        if !cascade.isEmpty {
            let descriptor = CTFontDescriptorCreateCopyWithAttributes(
                CTFontCopyFontDescriptor(regular), [kCTFontCascadeListAttribute: list] as CFDictionary)
            regular = CTFontCreateWithFontDescriptor(descriptor, pixelSize, nil)
        }

        // `font-style`: a face of the family by its style name, with the
        // same fallbacks; one the family doesn't have, its own.
        let faces = styles.isEmpty ? [] : Self.faces(of: primary)
        func named(_ style: String) -> CTFont? {
            guard !style.isEmpty, style != "false",
                  let face = faces.first(where: { $0.style.caseInsensitiveCompare(style) == .orderedSame }) else { return nil }
            var attributes: [CFString: Any] = [kCTFontNameAttribute: face.postScript]
            if !list.isEmpty { attributes[kCTFontCascadeListAttribute] = list }
            return CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(attributes as CFDictionary), pixelSize, nil)
        }
        if let face = named(styles.regular) { regular = face }
        // A kind's own face: the style named, else the family's face with
        // those traits; nil when the family has none (Monaco has no bold or
        // italic, PT Mono no italic).
        func own(_ style: String, _ traits: CTFontSymbolicTraits) -> CTFont? {
            named(style) ?? CTFontCreateCopyWithSymbolicTraits(regular, pixelSize, nil, traits, traits)
        }
        func slant(_ font: CTFont) -> CTFont {
            var skew = CGAffineTransform(a: 1, b: 0, c: Self.italicSkew, d: 1, tx: 0, ty: 0)
            return CTFontCreateCopyWithAttributes(font, pixelSize, &skew, nil)
        }
        // `font-synthetic-style`, as Ghostty completes a family's styles: a
        // missing italic is the regular face slanted, a missing bold the
        // regular stroked heavier, a missing bold italic the bold slanted or
        // else the italic stroked. Not synthesized (or `font-style-… = false`):
        // the regular face.
        let synthesis = styles.synthesis
        var emboldened: Set<UInt8> = [], slanted: Set<UInt8> = []
        let boldItalicStyle = Style([.bold, .italic]).rawValue
        let boldFace = styles.bold == "false" ? regular : own(styles.bold, .traitBold)
        let italicFace = styles.italic == "false" ? regular : own(styles.italic, .traitItalic)
        let bold: CTFont
        if let boldFace {
            bold = boldFace
        } else {
            bold = regular
            if synthesis.bold { emboldened.insert(Style.bold.rawValue) }
        }
        let italic: CTFont
        if let italicFace {
            italic = italicFace
        } else if synthesis.italic {
            italic = slant(regular)
            slanted.insert(Style.italic.rawValue)
        } else {
            italic = regular
        }
        let boldItalic: CTFont
        if styles.boldItalic == "false" {
            boldItalic = regular
        } else if let face = own(styles.boldItalic, [.traitBold, .traitItalic]) {
            boldItalic = face
        } else if !synthesis.boldItalic {
            boldItalic = regular
        } else if let boldFace, styles.bold != "false" {
            boldItalic = slant(boldFace)
            slanted.insert(boldItalicStyle)
        } else {
            boldItalic = italic
            if italicFace == nil, synthesis.italic { slanted.insert(boldItalicStyle) }
            emboldened.insert(boldItalicStyle)
        }
        self.emboldened = emboldened
        self.slanted = slanted
        fonts = [
            0: regular,
            Style.bold.rawValue: bold,
            Style.italic.rawValue: italic,
            boldItalicStyle: boldItalic,
        ]

        // Cell width: the advance of a typical glyph, which every glyph in a
        // monospace face shares.
        var glyph = CGGlyph(0)
        var m: UniChar = 0x4D  // "M"
        CTFontGetGlyphsForCharacters(regular, &m, &glyph, 1)
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(regular, .horizontal, &glyph, &advance, 1)

        let ascent = CTFontGetAscent(regular)
        let descent = CTFontGetDescent(regular)
        let leading = CTFontGetLeading(regular)
        // `adjust-cell-width` (Ghostty's; Kero's cell width): wider or
        // narrower columns, the glyphs at their left as they are, the text's
        // size and the rows' height unchanged. Whole pixels.
        cellWidth = max(1, cellWidthAdjust.applied(to: Int(advance.width.rounded(.up))))
        let natural = max(1, Int((ascent + descent + leading).rounded(.up)))
        cellHeight = max(1, cellHeightAdjust.applied(to: natural))
        // Split leading evenly above and below so text sits centered in the
        // cell; so does the height adjust-cell-height adds (or takes away).
        baseline = Int((ascent + leading / 2).rounded(.up)) + (cellHeight - natural) / 2

        underlineThickness = max(1, Int(CTFontGetUnderlineThickness(regular).rounded()))
        underlinePosition = min(cellHeight - underlineThickness,
                                baseline + max(1, Int((-CTFontGetUnderlinePosition(regular)).rounded())))
        strikethroughPosition = baseline - Int((CTFontGetXHeight(regular) / 2).rounded())
    }

    func font(_ style: Style) -> CTFont { fonts[style.rawValue]! }

    /// How wide a stroke the rasterizer draws round `style`'s glyphs, in
    /// pixels (0: filled only): `font-thicken`'s, plus a faux bold's. A faux
    /// bold's grows with the text's size, about what a font's own bold adds
    /// to its stems (Ghostty's heuristic, a little heavier on Retina).
    func stroke(_ style: Style) -> CGFloat {
        var width = thicken > 0 ? CTFontGetSize(font(style)) * GlyphAtlas.thickenPercent / 100 * thicken : 0
        if emboldened.contains(style.rawValue) { width += max(1, pointSize * scale / 18) }
        return width
    }

    /// Ligatures in monospace fonts (JetBrains Mono, Fira Code, Cascadia) are
    /// contextual alternates: each character keeps its cell but may get a
    /// different glyph, drawn into its neighbors. For a run of ASCII text,
    /// the glyph CoreText picks for each character where it differs from the
    /// plain one; nil when nothing changes. Cached: the same runs ("->",
    /// "!=", "===") come up again and again.
    func contextualGlyphs(_ text: [UInt16], style: Style) -> [CGGlyph?]? {
        let key = ShapeKey(text: text, style: style.rawValue)
        if let hit = shapeCache[key] { return hit }
        if shapeCache.count > 4096 { shapeCache.removeAll(keepingCapacity: true) }
        let result = shape(text, style: style)
        shapeCache[key] = result
        return result
    }

    private struct ShapeKey: Hashable { var text: [UInt16]; var style: UInt8 }
    private var shapeCache: [ShapeKey: [CGGlyph?]?] = [:]

    private func shape(_ text: [UInt16], style: Style) -> [CGGlyph?]? {
        let font = self.font(style)
        var nominal = [CGGlyph](repeating: 0, count: text.count)
        guard CTFontGetGlyphsForCharacters(font, text, &nominal, text.count) else { return nil }
        let string = String(utf16CodeUnits: text, count: text.count)
        let attributed = NSAttributedString(string: string, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        var shaped = nominal
        var changed = false
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            // Only the font's own substitutions; a fallback font means no ligature here.
            let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            guard CFEqual(runFont, font) else { return nil }
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetStringIndices(run, CFRange(location: 0, length: count), &indices)
            // A true ligature (fewer glyphs than characters) would need cells merged; skip it.
            guard count == CTRunGetStringRange(run).length else { return nil }
            for (glyph, index) in zip(glyphs, indices) where index < shaped.count && shaped[index] != glyph {
                shaped[index] = glyph
                changed = true
            }
        }
        guard changed else { return nil }
        return zip(shaped, nominal).map { $0 == $1 ? nil : $0 }
    }

    var familyName: String { CTFontCopyFamilyName(fonts[0]!) as String }

    /// Installed monospaced families, for the Settings picker.
    /// The monospaced families, as `findMonospacedFamilies` finds them: kept
    /// (finding them takes some 30 ms, and the palette asked on every ⌘⇧P)
    /// until fonts are installed or removed.
    static func monospacedFamilies() -> [String] {
        familiesLock.lock()
        defer { familiesLock.unlock() }
        if familiesObserver == nil {
            familiesObserver = NotificationCenter.default.addObserver(
                forName: NSNotification.Name(kCTFontManagerRegisteredFontsChangedNotification as String), object: nil, queue: nil
            ) { _ in
                familiesLock.lock()
                knownFamilies = nil
                familiesLock.unlock()
            }
        }
        if let knownFamilies { return knownFamilies }
        let found = findMonospacedFamilies()
        knownFamilies = found
        return found
    }

    private static let familiesLock = NSLock()
    nonisolated(unsafe) private static var knownFamilies: [String]?
    nonisolated(unsafe) private static var familiesObserver: NSObjectProtocol?

    private static func findMonospacedFamilies() -> [String] {
        FontRegistry.registerBundledFonts()
        let collection = CTFontCollectionCreateFromAvailableFonts(nil)
        let descriptors = CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor] ?? []
        var families = Set<String>()
        for d in descriptors {
            let traits = CTFontDescriptorCopyAttribute(d, kCTFontTraitsAttribute) as? [CFString: Any]
            let symbolic = (traits?[kCTFontSymbolicTrait] as? NSNumber)?.uint32Value ?? 0
            guard symbolic & CTFontSymbolicTraits.traitMonoSpace.rawValue != 0,
                  let family = CTFontDescriptorCopyAttribute(d, kCTFontFamilyNameAttribute) as? String,
                  !family.hasPrefix(".") else { continue }
            families.insert(family)
        }
        return families.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

/// Ghostty's font metric modifiers (`adjust-cell-height`): a number adds that
/// many pixels to the font's own value, a percentage that share of it (`2`,
/// `-1`, `20%`, `-10%`); it never sets the value outright.
enum MetricAdjust: Equatable {
    case pixels(Int)
    case percent(Double)

    static let none = MetricAdjust.pixels(0)

    init?(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.hasSuffix("%") {
            guard let p = Double(t.dropLast().trimmingCharacters(in: .whitespaces)), p > -100, p <= 1000 else { return nil }
            self = .percent(p)
        } else {
            guard let n = Int(t), abs(n) <= 1000 else { return nil }
            self = .pixels(n)
        }
    }

    var configString: String {
        switch self {
        case .pixels(let n): return n == 0 ? "" : String(n)
        case .percent(let p): return (p == p.rounded() ? String(Int(p)) : String(p)) + "%"
        }
    }

    func applied(to value: Int) -> Int {
        switch self {
        case .pixels(let n): return value + n
        case .percent(let p): return Int((Double(value) * (1 + p / 100)).rounded())
        }
    }
}

/// Which of a font's faces each kind of text uses (`font-style`,
/// `font-style-bold`, `-italic`, `-bold-italic`): a style name, empty for
/// the font's own, or "false" (bold and italic) for the regular face. And
/// which kinds may be faux when the font has no face for them
/// (`font-synthetic-style`).
struct FontStyles: Equatable {
    var regular = ""
    var bold = ""
    var italic = ""
    var boldItalic = ""
    var synthesis = FontSynthesis()

    /// No face named for any kind.
    var isEmpty: Bool { regular.isEmpty && bold.isEmpty && italic.isEmpty && boldItalic.isEmpty }
}

/// Ghostty's `font-synthetic-style`: whether bold, italic and bold italic
/// are drawn faux (stroked heavier, slanted) for a font without those faces.
/// All three by default. `true` or `false` sets all; otherwise a
/// comma-separated list changes the defaults: `bold`, `no-italic`,
/// `no-bold-italic`… (bold italic doesn't follow bold or italic: it's its own).
struct FontSynthesis: Equatable {
    var bold = true
    var italic = true
    var boldItalic = true

    init(bold: Bool = true, italic: Bool = true, boldItalic: Bool = true) {
        (self.bold, self.italic, self.boldItalic) = (bold, italic, boldItalic)
    }

    /// Nil for a value Ghostty wouldn't take.
    init?(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        if ["true", "yes", "on", "1"].contains(t) { self.init(); return }
        if ["false", "no", "off", "0"].contains(t) { self.init(bold: false, italic: false, boldItalic: false); return }
        self.init()
        for part in t.split(separator: ",") {
            var name = part.trimmingCharacters(in: .whitespaces)
            let on = !name.hasPrefix("no-")
            if !on { name.removeFirst(3) }
            switch name {
            case "bold": bold = on
            case "italic": italic = on
            case "bold-italic": boldItalic = on
            default: return nil
            }
        }
    }

    /// As the config file writes it: true, false, or what differs from the default.
    var configString: String {
        if bold, italic, boldItalic { return "true" }
        if !bold, !italic, !boldItalic { return "false" }
        return [bold ? nil : "no-bold", italic ? nil : "no-italic", boldItalic ? nil : "no-bold-italic"]
            .compactMap { $0 }.joined(separator: ",")
    }
}
