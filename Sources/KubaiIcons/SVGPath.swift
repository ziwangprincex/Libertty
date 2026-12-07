import Foundation
import SwiftUI

/// SVG path data parsed once into a SwiftUI Path, with its length (for drawing a stroke part
/// of the way, as pathLength="1" with a dash does on the web).
struct SVGPath: Sendable {
    let path: Path
    let length: CGFloat
    /// The path data as written, for the line motion's fallback centre.
    let d: String

    init(_ d: String) {
        self.d = d
        var parser = SVGPathParser(d)
        let segs = parser.parse()
        var p = Path(), len: CGFloat = 0, cur = CGPoint.zero, start = CGPoint.zero
        for s in segs {
            switch s {
            case .move(let q):
                p.move(to: q); cur = q; start = q
            case .line(let q):
                p.addLine(to: q); len += hypot(q.x - cur.x, q.y - cur.y); cur = q
            case .cubic(let c1, let c2, let q):
                p.addCurve(to: q, control1: c1, control2: c2); len += SVGPath.cubicLength(cur, c1, c2, q); cur = q
            case .close:
                p.closeSubpath(); len += hypot(start.x - cur.x, start.y - cur.y); cur = start
            }
        }
        path = p
        length = len
    }

    /// The middle of the points the path data names (end and control points; an arc's end
    /// point only), as line-motion.js's pathCenter() finds it.
    var pointsCentre: CGPoint? {
        let args: [Character: Int] = ["m": 2, "l": 2, "h": 1, "v": 1, "c": 6, "s": 4, "q": 4, "t": 2, "a": 7, "z": 0]
        let re = try! NSRegularExpression(pattern: "[a-z]|-?(?:\\d+\\.?\\d*|\\.\\d+)(?:e[-+]?\\d+)?", options: .caseInsensitive)
        let tok = re.matches(in: d, range: NSRange(d.startIndex..., in: d)).map { String(d[Range($0.range, in: d)!]) }
        var x0 = CGFloat.infinity, y0 = CGFloat.infinity, x1 = -CGFloat.infinity, y1 = -CGFloat.infinity
        func add(_ px: CGFloat, _ py: CGFloat) { x0 = min(x0, px); x1 = max(x1, px); y0 = min(y0, py); y1 = max(y1, py) }
        var cmd = "", i = 0, x: CGFloat = 0, y: CGFloat = 0, sx: CGFloat = 0, sy: CGFloat = 0
        while i < tok.count {
            if tok[i].first!.isLetter && tok[i].count == 1 && tok[i].lowercased() != "e" {
                cmd = tok[i]; i += 1
                if cmd.lowercased() == "z" { x = sx; y = sy; continue }
            }
            guard let c = cmd.lowercased().first, let n = args[c], n > 0 else { break }
            let rel = cmd != cmd.uppercased()
            let a = tok[i..<min(tok.count, i + n)].map { CGFloat(Double($0) ?? 0) }
            i += n
            guard a.count == n else { break }
            if c == "h" { x = rel ? x + a[0] : a[0]; add(x, y) }
            else if c == "v" { y = rel ? y + a[0] : a[0]; add(x, y) }
            else if c == "a" { x = rel ? x + a[5] : a[5]; y = rel ? y + a[6] : a[6]; add(x, y) }
            else {
                var j = 0
                while j < n {
                    let px = rel ? x + a[j] : a[j], py = rel ? y + a[j + 1] : a[j + 1]
                    add(px, py)
                    if j == n - 2 { x = px; y = py }
                    j += 2
                }
                if c == "m" { sx = x; sy = y; cmd = rel ? "l" : "L" }
            }
        }
        return x0 <= x1 ? CGPoint(x: round3(Double((x0 + x1) / 2)), y: round3(Double((y0 + y1) / 2))) : nil
    }
}

extension SVGPath {
    static func cubicLength(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) -> CGFloat {
    let n = 24
    var len: CGFloat = 0, prev = p0
    for i in 1...n {
        let t = CGFloat(i) / CGFloat(n), u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        let q = CGPoint(x: a * p0.x + b * p1.x + c * p2.x + d * p3.x, y: a * p0.y + b * p1.y + c * p2.y + d * p3.y)
        len += hypot(q.x - prev.x, q.y - prev.y)
        prev = q
    }
    return len
}
}

enum PathSeg {
    case move(CGPoint)
    case line(CGPoint)
    case cubic(CGPoint, CGPoint, CGPoint)
    case close
}

/// Parses the whole SVG path grammar: M L H V C S Q T A Z, absolute and relative, with
/// implicit repeats. Quadratics and arcs become cubics.
struct SVGPathParser {
    private let b: [UInt8]
    private var i = 0

    init(_ d: String) { b = Array(d.utf8) }

    private static func isSep(_ c: UInt8) -> Bool { c == 32 || c == 44 || c == 9 || c == 10 || c == 13 }
    private static func isCmd(_ c: UInt8) -> Bool {
        let l = c | 0x20 // lowercase
        return l >= 97 && l <= 122 && l != 101 // a-z but not e
    }

    private mutating func skip() { while i < b.count && Self.isSep(b[i]) { i += 1 } }

    private mutating func command() -> UInt8? {
        skip()
        if i < b.count && Self.isCmd(b[i]) { defer { i += 1 }; return b[i] }
        return nil
    }

    private mutating func number() -> CGFloat? {
        skip()
        let s = i
        if i < b.count && (b[i] == 43 || b[i] == 45) { i += 1 }
        var digits = false
        while i < b.count && b[i] >= 48 && b[i] <= 57 { i += 1; digits = true }
        if i < b.count && b[i] == 46 {
            i += 1
            while i < b.count && b[i] >= 48 && b[i] <= 57 { i += 1; digits = true }
        }
        guard digits else { i = s; return nil }
        if i < b.count && (b[i] == 101 || b[i] == 69) {
            var j = i + 1
            if j < b.count && (b[j] == 43 || b[j] == 45) { j += 1 }
            if j < b.count && b[j] >= 48 && b[j] <= 57 {
                i = j
                while i < b.count && b[i] >= 48 && b[i] <= 57 { i += 1 }
            }
        }
        return CGFloat(Double(String(decoding: b[s..<i], as: UTF8.self)) ?? 0)
    }

    private mutating func flag() -> Bool? {
        skip()
        guard i < b.count, b[i] == 48 || b[i] == 49 else { return nil }
        defer { i += 1 }
        return b[i] == 49
    }

    private mutating func point(_ rel: Bool, _ cur: CGPoint) -> CGPoint? {
        guard let x = number(), let y = number() else { return nil }
        return rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
    }

    mutating func parse() -> [PathSeg] {
        var out: [PathSeg] = []
        var cur = CGPoint.zero, start = CGPoint.zero
        var lastCubic: CGPoint? = nil, lastQuad: CGPoint? = nil
        var cmd: UInt8 = 0
        while true {
            if let c = command() { cmd = c } else {
                skip()
                // No new command: repeat the last one, unless it takes no arguments.
                if i >= b.count || cmd == 0 || cmd == 90 || cmd == 122 { break }
            }
            let rel = cmd >= 97, op = cmd | 0x20
            var nextCubic: CGPoint? = nil, nextQuad: CGPoint? = nil
            switch op {
            case 109: // m
                guard let p = point(rel, cur) else { return out }
                out.append(.move(p)); cur = p; start = p
                cmd = rel ? 108 : 76 // further pairs are lines
            case 108: // l
                guard let p = point(rel, cur) else { return out }
                out.append(.line(p)); cur = p
            case 104: // h
                guard let x = number() else { return out }
                let p = CGPoint(x: rel ? cur.x + x : x, y: cur.y); out.append(.line(p)); cur = p
            case 118: // v
                guard let y = number() else { return out }
                let p = CGPoint(x: cur.x, y: rel ? cur.y + y : y); out.append(.line(p)); cur = p
            case 99: // c
                guard let c1 = point(rel, cur), let c2 = point(rel, cur), let p = point(rel, cur) else { return out }
                out.append(.cubic(c1, c2, p)); cur = p; nextCubic = c2
            case 115: // s
                guard let c2 = point(rel, cur), let p = point(rel, cur) else { return out }
                let c1 = lastCubic.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                out.append(.cubic(c1, c2, p)); cur = p; nextCubic = c2
            case 113: // q
                guard let q = point(rel, cur), let p = point(rel, cur) else { return out }
                out.append(quad(cur, q, p)); cur = p; nextQuad = q
            case 116: // t
                guard let p = point(rel, cur) else { return out }
                let q = lastQuad.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                out.append(quad(cur, q, p)); cur = p; nextQuad = q
            case 97: // a
                guard let rx = number(), let ry = number(), let rot = number(),
                      let large = flag(), let sweep = flag(), let p = point(rel, cur) else { return out }
                out.append(contentsOf: arc(cur, rx, ry, rot, large, sweep, p)); cur = p
            case 122: // z
                out.append(.close); cur = start
            default:
                return out
            }
            lastCubic = nextCubic; lastQuad = nextQuad
        }
        return out
    }

    private func quad(_ p0: CGPoint, _ q: CGPoint, _ p: CGPoint) -> PathSeg {
        .cubic(CGPoint(x: p0.x + 2 / 3 * (q.x - p0.x), y: p0.y + 2 / 3 * (q.y - p0.y)),
               CGPoint(x: p.x + 2 / 3 * (q.x - p.x), y: p.y + 2 / 3 * (q.y - p.y)), p)
    }

    /// An SVG arc as cubics (endpoint to centre parameterisation, SVG 1.1 F.6.5).
    private func arc(_ p0: CGPoint, _ rx0: CGFloat, _ ry0: CGFloat, _ rotDeg: CGFloat, _ large: Bool, _ sweep: Bool, _ p1: CGPoint) -> [PathSeg] {
        if p0 == p1 { return [] }
        var rx = abs(rx0), ry = abs(ry0)
        if rx == 0 || ry == 0 { return [.line(p1)] }
        let phi = rotDeg * .pi / 180, cp = cos(phi), sp = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cp * dx + sp * dy, y1 = -sp * dx + cp * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { let s = sqrt(lambda); rx *= s; ry *= s }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        let coef = (large != sweep ? 1 : -1) * sqrt(max(0, num / den))
        let cxp = coef * rx * y1 / ry, cyp = -coef * ry * x1 / rx
        let cx = cp * cxp - sp * cyp + (p0.x + p1.x) / 2
        let cy = sp * cxp + cp * cyp + (p0.y + p1.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat { atan2(ux * vy - uy * vx, ux * vx + uy * vy) }
        let t1 = angle(1, 0, (x1 - cxp) / rx, (y1 - cyp) / ry)
        var dt = angle((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry)
        if !sweep && dt > 0 { dt -= 2 * .pi } else if sweep && dt < 0 { dt += 2 * .pi }
        let n = max(1, Int(ceil(abs(dt) / (.pi / 2) - 1e-9)))
        let step = dt / CGFloat(n), k = 4 / 3 * tan(step / 4)
        func at(_ t: CGFloat) -> CGPoint { CGPoint(x: cx + rx * cos(t) * cp - ry * sin(t) * sp, y: cy + rx * cos(t) * sp + ry * sin(t) * cp) }
        func d(_ t: CGFloat) -> CGPoint { CGPoint(x: -rx * sin(t) * cp - ry * cos(t) * sp, y: -rx * sin(t) * sp + ry * cos(t) * cp) }
        var out: [PathSeg] = []
        for j in 0..<n {
            let a = t1 + step * CGFloat(j), e = a + step
            let pa = at(a), pe = j == n - 1 ? p1 : at(e), da = d(a), de = d(e)
            out.append(.cubic(CGPoint(x: pa.x + k * da.x, y: pa.y + k * da.y), CGPoint(x: pe.x - k * de.x, y: pe.y - k * de.y), pe))
        }
        return out
    }
}
