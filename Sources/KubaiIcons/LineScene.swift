import SwiftUI

/// The four ways a line icon is drawn.
public enum KubaiLineVariant: String, CaseIterable, Sendable {
    /// Lines in one colour.
    case outline
    /// Inner and key parts in a light tone, under the dark lines.
    case lineDuo = "line-duo"
    /// Closed shapes filled, details knocked out.
    case fill
    /// Dark lines over areas filled in a light tone.
    case solidTint = "solid-tint"
}

/// The paint of a drawing operation.
enum LineInk: Equatable {
    case dark, light, area, black, white
    /// A badge: the badge colour when one is set, else the ink it would have had.
    indirect case badge(LineInk)
}

/// One shape as lineMarkup() writes it: a path (with its own transform) in a group named by
/// `key`, which the motion moves.
struct LineOp {
    enum Style {
        case fill(evenOdd: Bool)
        /// A stroke; `normalized` is pathLength="1", so a dash of w draws w of the path.
        case stroke(width: CGFloat, butt: Bool, miter: Bool, normalized: Bool)
        /// Filled and outlined with the same paint (gaps round solid shapes).
        case fillStroke(width: CGFloat, normalized: Bool)
    }
    let key: String
    let ghost: Bool
    let path: Path
    /// Path length in the path's own units, for dashes.
    let length: CGFloat
    let tf: CGAffineTransform?
    let style: Style
    let ink: LineInk
    /// The path data this was drawn from, when it is the layer's own.
    var source: SVGPath? = nil
}

/// A shape and the masks it is drawn through; each mask starts white over the icon's box and
/// then draws its operations (black hides, white shows again).
struct LineItem {
    let op: LineOp
    let masks: [[LineOp]]
}

struct LineScene {
    let items: [LineItem]
    let fill: Bool

    /// The centre of the first shape named `key` outside the masks, as the web runtime finds it
    /// with getBBox() for effects that turn a part about itself.
    /// A part drawn only inside masks (a mark the fill variant draws as a hole) falls back, as
    /// on the web, to the middle of its path data's points.
    func centre(of key: String) -> CGPoint? {
        if let op = items.first(where: { $0.op.key == key })?.op {
            let b = op.tf.map { op.path.applying($0) }?.boundingRect ?? op.path.boundingRect
            if b.width > 0 || b.height > 0 { return CGPoint(x: b.midX, y: b.midY) }
        }
        return items.lazy.flatMap { $0.masks.joined() }.first { $0.key == key }?.source?.pointsCentre
    }
}

/// +(+v).toFixed(3), as the web writes stroke widths.
@inline(__always) func round3(_ v: Double) -> Double { (v * 1000).rounded(.toNearestOrAwayFromZero) / 1000 }

extension LineIcon {
    /// The scene lineMarkup() describes for stroke `s` and `variant`.
    func scene(stroke s: Double, variant: KubaiLineVariant) -> LineScene {
        let snap = snapshot(for: s)
        let fill = variant == .fill, duo = variant == .solidTint, two = variant == .lineDuo
        let L = fill ? snap.f : snap.o
        let gap = round3(0.5 * s + 0.75)

        func ink(_ l: LineLayer) -> LineInk {
            let c: LineInk = two && l.lit ? .light : .dark
            return l.key == "badge" ? .badge(c) : c
        }
        var byName: [String: Int] = [:]
        for (i, l) in L.enumerated() where !l.key.allSatisfy(\.isNumber) { byName[l.key] = i }
        var byKey: [String: Int] = [:]
        for (i, l) in L.enumerated() { byKey[l.key] = i }
        func depth(_ j: Int, _ i: Int) -> Int? {
            guard fill else { return nil }
            var d = 0, cur: Int? = j
            while let c = cur, let on = L[c].on, d < 8 {
                d += 1
                cur = byName[on]
                if cur == i { return d }
            }
            return nil
        }
        func solidForm(_ l: LineLayer) -> Bool { l.kind == .solid || (l.kind == .shell && fill) }
        func op(_ l: LineLayer, _ style: LineOp.Style, _ ink: LineInk, path: SVGPath? = nil, tf: CGAffineTransform?? = nil) -> LineOp {
            let p = path ?? l.shape
            return LineOp(key: l.key, ghost: l.ghost, path: p.path, length: p.length, tf: tf ?? l.tf, style: style, ink: ink, source: p)
        }
        func shape(_ l: LineLayer, _ c: LineInk, extra: Double = 0, filled: Bool? = nil) -> LineOp {
            let filled = filled ?? solidForm(l)
            let sc = l.sc ?? 1
            let sw = CGFloat(round3((s + extra) / sc))
            if !filled { return op(l, .stroke(width: sw, butt: l.butt && extra == 0, miter: false, normalized: true), c) }
            if l.kind == .solid && extra == 0 { return op(l, .fill(evenOdd: false), c) }
            let w = l.kind == .solid ? CGFloat(round3(extra / sc)) : sw
            return op(l, .fillStroke(width: w, normalized: true), c)
        }
        // The clear bands parts in front cut round them out of layer i.
        func bands(_ i: Int, _ c: LineInk) -> [LineOp] {
            let l = L[i]
            var out: [LineOp] = []
            for j in L.indices where j > i && L[j].part != l.part && depth(j, i) == nil {
                let m = L[j]
                if let cutD = m.cutD { out.append(op(m, .fill(evenOdd: false), c, path: cutD)) }
                else if let cut = m.cut { out.append(op(m, .stroke(width: CGFloat(round3(cut.width)), butt: false, miter: true, normalized: true), c, path: cut.shape, tf: .some(nil))) }
                else if m.gap || m.occ { out.append(shape(m, c, extra: 2 * gap, filled: m.occ ? true : solidForm(m))) }
            }
            return out
        }
        // line-duo: a light part loses the far half of each dark stroke it reaches under.
        func clipMask(_ cl: LineClip) -> [LineOp] {
            guard let mi = byKey[cl.key] else { return [] }
            let m = L[mi]
            if cl.kind == .strip, let area = cl.area {
                return [op(m, .fill(evenOdd: false), .black, path: area)] + bands(mi, .white)
            }
            let keep: Path
            switch cl.kind {
            case .in: keep = m.shape.path
            case .out:
                var p = Path(CGRect(x: -12, y: -12, width: 48, height: 48))
                p.addPath(m.shape.path)
                keep = p
            default: keep = cl.area?.path ?? Path()
            }
            let width = CGFloat(round3((2 * s + 0.5) / (m.sc ?? 1)))
            return [op(m, .stroke(width: width, butt: false, miter: false, normalized: false), .black),
                    LineOp(key: m.key, ghost: m.ghost, path: keep, length: 0, tf: m.tf, style: .fill(evenOdd: true), ink: .white)]
                + bands(mi, .white)
        }

        var under: [LineItem] = [], back: [LineItem] = [], out: [LineItem] = []
        for (i, l) in L.enumerated() {
            let c = ink(l)
            // Hosted in the fill variant with the same paint: the hole alone draws it.
            let skip = fill && l.on.flatMap { byName[$0] }.map { ink(L[$0]) == c } == true
            var cuts: [LineOp] = []
            for j in L.indices where j > i {
                if let d = depth(j, i) { cuts.append(shape(L[j], d % 2 == 1 ? .black : .white)) }
            }
            cuts += bands(i, .black)
            if skip { continue }
            if duo && l.tint {
                let holes = L.indices.filter { $0 > i && L[$0].on == l.key && L[$0].kind != .line }.map { shape(L[$0], .black, filled: true) }
                let tint = op(l, .fill(evenOdd: false), .area)
                under.append(LineItem(op: tint, masks: cuts.isEmpty && holes.isEmpty ? [] : [cuts + holes]))
            }
            var masks: [[LineOp]] = cuts.isEmpty ? [] : [cuts]
            if two && l.lit { for cl in l.clip { masks.append(clipMask(cl)) } }
            let piece = LineItem(op: shape(l, c), masks: masks)
            if two && l.lit { back.append(piece) } else { out.append(piece) }
        }
        if duo {
            for a in snap.x + snap.a {
                under.append(LineItem(op: LineOp(key: a.key, ghost: false, path: a.shape.path, length: a.shape.length, tf: a.tf, style: .fill(evenOdd: false), ink: .area), masks: []))
            }
        }
        return LineScene(items: under + back + out, fill: fill)
    }
}
