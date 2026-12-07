import Foundation
import CoreGraphics

// The line style's motion, ported from packages/core/src/line-motion.js: damped springs after
// SF Symbols' presets. Each icon names one or more effects (bounce, beat, wiggle, shake,
// rotate, flip, orbit, draw, variable, keys, from, turn, leaf, scan), each aimed at some of its
// layers by name. A hover plays the motion once; looping effects repeat while hovered and stop
// at the end of the cycle the pointer leaves in.

private let TAU = Double.pi * 2
private func clamp(_ v: Double, _ a: Double = 0, _ b: Double = 1) -> Double { min(b, max(a, v)) }

/// A kick that peaks at 1 and dies away with one small swing back.
func impulse(_ t: Double, _ hz: Double = 1.8, _ z: Double = 0.42) -> Double {
    if t <= 0 { return 0 }
    let w = TAU * hz, wd = w * (1 - z * z).squareRoot(), tp = atan(wd / (z * w)) / wd
    let peak = exp(-z * w * tp) * sin(wd * tp)
    return exp(-z * w * t) * sin(wd * t) / peak
}
/// From 1 to 0 with a little overshoot.
func settle(_ t: Double, _ hz: Double = 2.2, _ z: Double = 0.55) -> Double {
    if t <= 0 { return 1 }
    let w = TAU * hz, wd = w * (1 - z * z).squareRoot()
    return exp(-z * w * t) * (cos(wd * t) + (z * w) / wd * sin(wd * t))
}
private func easeOut(_ u: Double) -> Double { 1 - pow(1 - clamp(u), 3) }
private func lineInOut(_ u: Double) -> Double { let u = clamp(u); return u < 0.5 ? 4 * u * u * u : 1 - pow(-2 * u + 2, 3) / 2 }

/// A pose: the values an effect sets; nil means untouched.
struct LinePose: Equatable {
    var x, y, r, s, sx, sy, a, w, gx, gy, clip, clipY: Double?
    var o: CGPoint?

    static let restValues: [String: Double] = ["x": 0, "y": 0, "r": 0, "s": 1, "sx": 1, "sy": 1, "gx": 1, "gy": 1, "a": 1, "w": 1]

    subscript(_ k: String) -> Double? {
        get {
            switch k {
            case "x": return x; case "y": return y; case "r": return r; case "s": return s
            case "sx": return sx; case "sy": return sy; case "a": return a; case "w": return w
            case "gx": return gx; case "gy": return gy; default: return nil
            }
        }
        set {
            switch k {
            case "x": x = newValue; case "y": y = newValue; case "r": r = newValue; case "s": s = newValue
            case "sx": sx = newValue; case "sy": sy = newValue; case "a": a = newValue; case "w": w = newValue
            case "gx": gx = newValue; case "gy": gy = newValue; default: break
            }
        }
    }

    /// Two effects on one layer: moves and turns add, scales and opacity multiply, the least
    /// drawn and the tightest clip win, the later centre wins.
    func merged(_ b: LinePose) -> LinePose {
        let a = self
        func mul(_ p: Double?, _ q: Double?) -> Double? { p == nil ? q : q == nil ? p : p! * q! }
        func least(_ p: Double?, _ q: Double?) -> Double? { p == nil ? q : q == nil ? p : min(p!, q!) }
        return LinePose(x: (a.x ?? 0) + (b.x ?? 0), y: (a.y ?? 0) + (b.y ?? 0), r: (a.r ?? 0) + (b.r ?? 0),
                        s: (a.s ?? 1) * (b.s ?? 1), sx: (a.sx ?? 1) * (b.sx ?? 1), sy: (a.sy ?? 1) * (b.sy ?? 1),
                        a: mul(a.a, b.a), w: least(a.w, b.w), gx: mul(a.gx, b.gx), gy: mul(a.gy, b.gy),
                        clip: least(a.clip, b.clip), clipY: least(a.clipY, b.clipY), o: b.o ?? a.o)
    }

    /// translate(x + ox, y + oy) rotate(r) scale(s·sx, s·sy) translate(-ox, -oy)
    var transform: CGAffineTransform {
        let ox = o?.x ?? 12, oy = o?.y ?? 12
        let k = s ?? 1
        return CGAffineTransform(translationX: round3((x ?? 0) + ox), y: round3((y ?? 0) + oy))
            .rotated(by: round3(r ?? 0) * .pi / 180)
            .scaledBy(x: round3(k * (sx ?? 1)), y: round3(k * (sy ?? 1)))
            .translatedBy(x: -ox, y: -oy)
    }
}

/// An effect's settings, read as the web runtime reads its spec object.
struct LineSpec {
    let v: [String: JSONValue]
    subscript(_ k: String) -> JSONValue? { v[k] }
    func num(_ k: String) -> Double? { v[k]?.number }
    func num(_ k: String, _ d: Double) -> Double { v[k]?.number ?? d }
    func str(_ k: String) -> String? { v[k]?.string }
    func flag(_ k: String) -> Bool { v[k]?.truthy ?? false }
    var t: String { str("t") ?? "" }
}

/// One effect: how long it runs (or its period, for loops) and its pose at t ms.
struct LineEffect {
    let loop: Bool
    let len: (LineSpec, Int) -> Double
    let pose: (LineSpec, Double, Int, Int) -> LinePose

    static let all: [String: LineEffect] = [
        "bounce": LineEffect(loop: false, len: { p, n in 720 + (p.flag("by") ? Double(n - 1) * p.num("stagger", 90) : 0) }) { p, t, i, _ in
            let u = (t - (p.flag("by") ? Double(i) * p.num("stagger", 90) : 0)) / 1000, amp = p.num("amp", 1.6)
            let lift = impulse(u - 0.07, 1.9, 0.45), pre = u > 0 && u < 0.07 ? sin(Double.pi * u / 0.07) : 0
            let land = impulse(u - 0.07, 3.8, 0.5)
            return LinePose(y: p.str("dir") == "down" ? amp * lift : -amp * max(lift, -0.35),
                            sx: 1 + 0.04 * pre, sy: 1 - 0.07 * pre + 0.03 * max(land, -0.6))
        },
        "beat": LineEffect(loop: false, len: { _, _ in 760 }) { p, t, _, _ in
            func b(_ c: Double) -> Double { let u = (t - c) / 200; return u > 0 && u < 1 ? pow(sin(Double.pi * u), 2) : 0 }
            let tail = impulse((t - 420) / 1000, 3, 0.5), amp = p.num("amp", 0.12)
            return LinePose(s: 1 + amp * b(0) + amp * 0.7 * b(240) + 0.015 * max(0, tail))
        },
        "wiggle": LineEffect(loop: false, len: { p, _ in 1000 + p.num("delay", 0) }) { p, t, _, _ in
            let u = (t - p.num("delay", 0)) / 1000
            if u <= 0 { return LinePose() }
            let env = exp(-u * 3.6) * clamp(u / 0.05)
            return LinePose(r: p.num("deg", 10) * env * sin(TAU * p.num("hz", 3) * u))
        },
        "shake": LineEffect(loop: false, len: { p, _ in p.num("ms", 520) }) { p, t, _, _ in
            let u = t / p.num("ms", 520)
            return LinePose(x: p.num("x", 0.7) * sin(TAU * 7 * u) * sin(Double.pi * clamp(u)))
        },
        "rotate": LineEffect(loop: false, len: { p, _ in abs(p.num("deg", 360)) >= 180 ? 1050 : 820 }) { p, t, _, _ in
            let u = t / 1000, deg = p.num("deg", 360), big = abs(deg) >= 180, L: Double = big ? 1050 : 820
            var out = LinePose(r: deg * (1 - settle(u, big ? 1.25 : 1.9, big ? 0.62 : 0.5)))
            // dip: shrink a little while turning, for a part that reaches into a corner
            if let dip = p.num("dip"), dip != 0 { out.s = 1 - dip * clamp(t / 50) * clamp((L - t) / 260) }
            return out
        },
        "flip": LineEffect(loop: false, len: { p, _ in 820 * p.num("turns", 1) }) { p, t, _, _ in
            let turns = p.num("turns", 1)
            return LinePose(sx: cos(TAU * turns * lineInOut(t / (820 * turns))))
        },
        "orbit": LineEffect(loop: false, len: { p, _ in 700 * p.num("turns", 1) }) { p, t, _, _ in
            let turns = p.num("turns", 1), q = TAU * turns * lineInOut(t / (700 * turns)), R = p.num("R", 0.9)
            return LinePose(x: R * sin(q), y: R * (cos(q) - 1) * 0.9)
        },
        "draw": LineEffect(loop: false, len: { p, n in 380 + Double(n - 1) * p.num("stagger", 150) + 40 }) { p, t, i, _ in
            LinePose(w: easeOut((t - Double(i) * p.num("stagger", 150)) / 380))
        },
        "variable": LineEffect(loop: true, len: { p, n in 120 + Double(n) * p.num("step", 160) + 460 }) { p, t, i, n in
            let step = p.num("step", 160), P = 120 + Double(n) * step + 460, q = t.truncatingRemainder(dividingBy: P), DIM = 0.25
            func fade(_ v: Double) -> Double { clamp(v / 120) }
            if q < 120 { return LinePose(a: 1 - (1 - DIM) * fade(q)) }
            let on = q - 120 - Double(i) * step
            if p.str("mode") != "iterative" { return LinePose(a: on < 0 ? DIM : DIM + (1 - DIM) * fade(on)) }
            // iterative: each part lights and dims in turn; at the end of the cycle all come back
            let lit = on < 0 ? 0 : on < step * 1.5 ? fade(on) : 1 - fade(on - step * 1.5), end = P - 140
            return LinePose(a: DIM + (1 - DIM) * max(lit, q > end ? fade(q - end) : 0))
        },
        "from": LineEffect(loop: false, len: { p, n in 760 + p.num("delay", 0) + (p.flag("by") ? Double(n - 1) * p.num("stagger", 80) : 0) }) { p, t, i, _ in
            let u = (t - p.num("delay", 0) - (p.flag("by") ? Double(i) * p.num("stagger", 80) : 0)) / 1000
            let k = settle(max(u, 0), p.num("hz", 2.2), p.num("z", 0.55))
            var out = LinePose()
            for key in ["x", "y", "r", "s", "sx", "sy", "gx", "gy"] {
                if let v = p.num(key) { let rest = LinePose.restValues[key]!; out[key] = rest + (v - rest) * k }
            }
            if let a = p.num("a") { out.a = a + (1 - a) * easeOut(u / 0.18) }
            return out
        },
        "keys": LineEffect(loop: false, len: { p, _ in
            if let ms = p.num("ms"), ms != 0 { return ms + HOME * 1000 }
            let k = max(1, ["x", "y", "r", "s", "sx", "sy", "gx", "gy", "a"].map { p[$0]?.array?.count ?? 0 }.max() ?? 0)
            return 190 + Double(k - 1) * SEG + HOME * 1000 + (p.flag("by") ? 70 : 0)
        }) { p, t0, i, _ in
            let keys = ["x", "y", "r", "s", "sx", "sy", "gx", "gy", "a"].filter { p[$0] != nil && p[$0] != .null }
            let k = max(1, keys.map { p[$0]?.numbers?.count ?? 1 }.max() ?? 1)
            let t = t0 - (p.flag("by") ? Double(i) * p.num("stagger", 70) : 0)
            var out = LinePose()
            let go = p.num("ms").flatMap { $0 != 0 ? $0 : nil } ?? 190 + Double(k - 1) * SEG
            for key in keys {
                let v = p[key]?.numbers ?? [], rest = LinePose.restValues[key]!
                let home = key == "a" && p.flag("ghost") ? 0 : rest, pts = [home] + v, last = v.last ?? rest
                if t <= 0 { out[key] = home; continue }
                if t < go {
                    // out to the first key, then key to key; keys that keep moving the same way are
                    // one stretch, so the motion runs through them and slows only where it turns or holds
                    let seg = go / Double(v.count)
                    func way(_ q: Int) -> Double { let d = pts[q + 1] - pts[q]; return d > 0 ? 1 : d < 0 ? -1 : 0 }
                    var a = min(v.count - 1, Int((t / seg).rounded(.down))), b = a + 1
                    let d = way(a)
                    if d != 0 {
                        while a > 0 && way(a - 1) == d { a -= 1 }
                        while b < v.count && way(b) == d { b += 1 }
                    }
                    let u = (t - Double(a) * seg) / (Double(b - a) * seg)
                    out[key] = pts[a] + (pts[b] - pts[a]) * (a == 0 ? easeOut(u) : lineInOut(u))
                } else {
                    out[key] = key == "a" ? last + (home - last) * easeOut((t - go) / (HOME * 600)) : rest + (last - rest) * settle((t - go) / 1000)
                }
            }
            return out
        },
        // Meridians round a sphere seen from the front, turning by `step` each cycle.
        "turn": LineEffect(loop: true, len: { p, _ in p.num("ms", 1100) }) { p, t, i, _ in
            let L = p.num("ms", 1100), rad = Double.pi / 180
            let at = p["at"]?.numbers?[i] ?? 0, q = at + p.num("step", 0) * (t.truncatingRemainder(dividingBy: L) / L)
            let edge = p["edge"]?.numbers ?? [70, 90], off = abs(((q + 540).truncatingRemainder(dividingBy: 360)) - 180)
            return LinePose(a: 1 - clamp((off - edge[0]) / (edge[1] - edge[0])), gx: sin(q * rad) / sin(at * rad))
        },
        // Pages turning over the spine, one after another.
        "leaf": LineEffect(loop: false, len: { p, n in p.num("ms", 560) + Double(n - 1) * p.num("stagger", 200) }) { p, t, i, _ in
            let u = (t - Double(i) * p.num("stagger", 200)) / p.num("ms", 560)
            if u <= 0 || u >= 1 { return LinePose(a: 0) }
            var out = LinePose(a: 1)
            out[p.str("axis") == "y" ? "gy" : "gx"] = cos(Double.pi * lineInOut(u))
            return out
        },
        // A bar sweeps in front of a picture, wiping it away and drawing it again.
        "scan": LineEffect(loop: false, len: { p, _ in 2 * p.num("ms", 460) + p.num("hold", 200) + 120 }) { p, t, i, _ in
            let S = p.num("ms", 460), H = p.num("hold", 200), F = 90.0, Y = p.str("axis") == "y"
            let p0 = (Y ? p.num("y0") : p.num("x0")) ?? 3, p1 = (Y ? p.num("y1") : p.num("x1")) ?? 21
            let back = t >= S + H, u = back ? (t - S - H) / S : t / S
            let pos = t < S ? p1 + (p0 - p1) * lineInOut(u) : back ? p0 + (p1 - p0) * lineInOut(u) : p0
            if i > 0 { return Y ? LinePose(clipY: pos) : LinePose(clip: pos) }
            let a = back ? clamp((t - S - H) / F) * (1 - clamp((t - 2 * S - H) / 120)) : clamp(t / 60) * (1 - clamp((t - S + F) / F))
            return Y ? LinePose(y: pos - 12, a: a) : LinePose(x: pos - 12, a: a)
        },
    ]
}

private let SEG = 150.0  // ms per keyframe step
private let HOME = 0.42  // s for the spring home

/// An icon's motion, set up for one scene: its effects, their targets and centres.
struct LineMotion {
    struct Part { let spec: LineSpec; let groups: [[String]]; let effect: LineEffect; let len: Double; let o: CGPoint? }
    let parts: [Part]
    let names: [String]
    let loops: Bool
    /// How long the motion runs; for looping effects, the cycle.
    let span: Double
    let fill: Bool

    init(_ icon: LineIcon, scene: LineScene) {
        fill = scene.fill
        parts = icon.fx.compactMap { given in
            var v = given
            // spec.fill: settings that differ in the fill variant
            if scene.fill, let f = given["fill"]?.object { v.merge(f) { _, b in b } }
            let spec = LineSpec(v: v)
            guard let effect = LineEffect.all[spec.t] else { return nil }
            let gs = Self.groups(spec)
            var o: CGPoint? = spec["o"]?.numbers.flatMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
            if spec.flag("oBadge") { o = scene.centre(of: gs[0][0]).map { CGPoint(x: round3($0.x), y: round3($0.y)) } ?? CGPoint(x: 12, y: 12) }
            return Part(spec: spec, groups: gs, effect: effect, len: effect.len(spec, gs.count), o: o)
        }
        var seen = Set<String>(), list: [String] = []
        for p in parts { for g in p.groups { for n in g where seen.insert(n).inserted { list.append(n) } } }
        names = list
        loops = parts.contains { $0.effect.loop }
        span = parts.map(\.len).max() ?? 0
    }

    /// Targets of one effect as groups of layer names; "all" is the whole drawing.
    private static func groups(_ spec: LineSpec) -> [[String]] {
        guard let on = spec["on"], on.string != "all", let list = on.array else { return [["all"]] }
        let gs = list.map { g -> [String] in g.array?.compactMap { $0.string ?? $0.number.map { String(Int($0)) } } ?? [g.string ?? g.number.map { String(Int($0)) } ?? ""] }
        return spec.flag("by") || ["draw", "variable", "turn", "leaf", "scan"].contains(spec.t) ? gs : [gs.flatMap { $0 }]
    }

    /// The pose of every target name `t` ms into the motion (empty poses at rest).
    func poses(at t: Double?) -> [String: LinePose] {
        var pose: [String: LinePose] = [:]
        for p in parts {
            for (i, grp) in p.groups.enumerated() {
                var q = t.map { p.effect.pose(p.spec, $0, i, p.groups.count) } ?? LinePose()
                if let w = q.w, fill { q = LinePose(s: 0.7 + 0.3 * w, a: w) }
                q.o = p.o
                for n in grp { pose[n] = (pose[n] ?? LinePose()).merged(q) }
            }
        }
        for n in names where pose[n] == nil { pose[n] = LinePose() }
        return pose
    }
}

/// When a line icon's motion plays: a pure function of time, so a view can draw any frame.
struct LinePlayback: Equatable {
    /// When the motion last started (ms), if it has.
    private(set) var start: Double?
    private(set) var hovered = false
    /// When the pointer left, for a looping motion to stop at the end of that cycle.
    private var left: Double?

    /// The time into the motion at `now`, or nil when it is at rest.
    func time(_ m: LineMotion, at now: Double) -> Double? {
        guard let start, !m.parts.isEmpty else { return nil }
        let t = now - start
        if m.loops {
            if !hovered, let left, now >= stop(m, left: left - start) + start { return nil }
            return max(0, t)
        }
        return t >= m.span ? nil : max(0, t)
    }

    /// A loop stops at the first frame within 16ms of a cycle's end once the pointer has left.
    private func stop(_ m: LineMotion, left t: Double) -> Double {
        let P = m.span
        guard P > 0 else { return t }
        let edge = (max(t, 1) / P).rounded(.up) * P - 16
        return t >= edge ? t : edge
    }

    func isRunning(_ m: LineMotion, at now: Double) -> Bool { time(m, at: now) != nil }

    /// The pointer arrives (plays the motion, unless a loop is already running) or leaves.
    mutating func hover(_ on: Bool, motion m: LineMotion, at now: Double, reduceMotion: Bool) {
        hovered = on
        if on {
            left = nil
            if reduceMotion || m.parts.isEmpty { return }
            if isRunning(m, at: now) && m.loops { return }
            start = now
        } else {
            left = now
        }
    }

    /// Plays the motion once from the start.
    mutating func play(_ m: LineMotion, at now: Double, reduceMotion: Bool) {
        if reduceMotion || m.parts.isEmpty { return }
        if isRunning(m, at: now) && m.loops { return }
        start = now
        if !hovered { left = now }
    }
}
