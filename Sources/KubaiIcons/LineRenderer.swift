import SwiftUI

/// The colours a line icon is painted in.
struct LinePalette {
    var dark: Color
    /// The light tone (line-duo): dark at 42% over the background.
    var light: Color
    /// The fill (solid-tint): dark at 20% over the background.
    var area: Color
    var badge: Color?

    static func derived(dark: Color, background: Color, badge: Color?, in env: EnvironmentValues) -> LinePalette {
        let c = dark.resolve(in: env), bg = background.resolve(in: env)
        func mix(_ k: Float) -> Color {
            Color(.sRGB, red: Double(c.red * k + bg.red * (1 - k)), green: Double(c.green * k + bg.green * (1 - k)),
                  blue: Double(c.blue * k + bg.blue * (1 - k)), opacity: Double(c.opacity))
        }
        return LinePalette(dark: dark, light: mix(0.42), area: mix(0.2), badge: badge)
    }

    func color(_ ink: LineInk) -> Color {
        switch ink {
        case .dark: return dark
        case .light: return light
        case .area: return area
        case .black: return .black
        case .white: return .white
        case .badge(let base): return badge ?? color(base)
        }
    }
}

/// Draws a line scene at a pose, the way the browser draws lineMarkup() with the motion's
/// attributes set on each named group.
enum LineRenderer {
    private static let box = Path(CGRect(x: -6, y: -6, width: 36, height: 36))

    static func draw(_ scene: LineScene, motion: LineMotion?, poses: [String: LinePose], palette: LinePalette, in ctx: GraphicsContext, size: CGSize) {
        var c = ctx
        let unit = min(size.width, size.height) / 24
        c.translateBy(x: (size.width - unit * 24) / 2, y: (size.height - unit * 24) / 2)
        c.scaleBy(x: unit, y: unit)
        let names = Set(motion?.names ?? [])
        let fill = scene.fill
        let all = names.contains("all") ? poses["all"] : nil
        if let all {
            c.concatenate(all.transform)
            if let a = all.a { c.opacity *= clamp01(a) }
            if let rect = clipRect(all) { c.clip(to: Path(rect)) }
        }
        c.drawLayer { root in
            for item in scene.items {
                root.drawLayer { layer in
                    paint(item.op, mask: false)(&layer)
                    for mask in item.masks {
                        var m = layer
                        m.blendMode = .destinationIn
                        m.drawLayer { mc in
                            mc.fill(box, with: .color(.white))
                            for op in mask { paint(op, mask: true)(&mc) }
                        }
                    }
                }
            }
        }

        /// One shape with its group's pose: transform, clip, opacity, how much of a stroke is
        /// drawn and, for the depth effects, its path rescaled.
        func paint(_ op: LineOp, mask: Bool) -> (inout GraphicsContext) -> Void {
            return { ctx in
                var g = ctx
                let animated = names.contains(op.key)
                let q = animated ? poses[op.key] : nil
                if let q { g.concatenate(q.transform) }
                if let q, let rect = clipRect(q) { g.clip(to: Path(rect)) }
                var opacity: Double = 1
                if let q, q.a != nil || op.ghost { opacity = clamp01(q.a ?? 0) } else if op.ghost { opacity = 0 }
                guard opacity > 0 else { return }
                // A dash comes from the group's own motion, or else from the whole drawing's.
                let w: Double? = fill ? nil : (q?.w ?? (mask ? nil : all?.w))
                // Depth effects reshape the path about the centre; the stroke keeps its width.
                var path = op.path, length = op.length
                let bentBy = q.flatMap { bend($0) } ?? (mask ? nil : all.flatMap { bend($0) })
                if let bentBy {
                    path = op.path.applying(bentBy)
                    length = pathLength(path)
                }
                if let tf = op.tf { g.concatenate(tf) }
                if mask { g.blendMode = op.ink == .black ? .destinationOut : .normal }
                let shading = GraphicsContext.Shading.color(mask ? .white : palette.color(op.ink))
                func dash(_ normalized: Bool) -> [CGFloat] {
                    guard let w else { return [] }
                    let on = CGFloat(clamp01(w))
                    return normalized ? [on * length, 2 * length] : [on, 2]
                }
                let hideStrokes = (w ?? 1) < 0.01
                let draw = { (d: inout GraphicsContext) in
                    switch op.style {
                    case .fill(let eo):
                        d.fill(path, with: shading, style: FillStyle(eoFill: eo))
                    case .stroke(let width, let butt, let miter, let normalized):
                        guard !hideStrokes else { return }
                        d.stroke(path, with: shading, style: StrokeStyle(lineWidth: width, lineCap: butt ? .butt : .round,
                                                                       lineJoin: miter ? .miter : .round, miterLimit: 4, dash: dash(normalized)))
                    case .fillStroke(let width, let normalized):
                        d.fill(path, with: shading)
                        guard !hideStrokes else { return }
                        d.stroke(path, with: shading, style: StrokeStyle(lineWidth: width, lineCap: .butt, lineJoin: .round, miterLimit: 4, dash: dash(normalized)))
                    }
                }
                if opacity < 1 {
                    // Group opacity: the shape's fill and stroke fade as one.
                    g.opacity *= opacity
                    g.drawLayer { inner in
                        var i = inner
                        if mask { i.blendMode = .normal }
                        draw(&i)
                    }
                } else {
                    draw(&g)
                }
            }
        }
    }

    private static func clamp01(_ v: Double) -> Double { min(1, max(0, v)) }

    /// The clip rectangle a pose's clip / clipY sets: everything left of / above it.
    private static func clipRect(_ q: LinePose) -> CGRect? {
        guard q.clip != nil || q.clipY != nil else { return nil }
        let w = q.clip.map { max(0, round3($0 + 6)) } ?? 36, h = q.clipY.map { max(0, round3($0 + 6)) } ?? 36
        return CGRect(x: -6, y: -6, width: w, height: h)
    }

    /// The scale about the pose's centre that gx / gy set, when they differ from 1.
    private static func bend(_ q: LinePose) -> CGAffineTransform? {
        let gx = q.gx ?? 1, gy = q.gy ?? 1
        guard abs(gx - 1) > 1e-6 || abs(gy - 1) > 1e-6 else { return nil }
        let ox = q.o?.x ?? 12, oy = q.o?.y ?? 12
        return CGAffineTransform(translationX: ox, y: oy).scaledBy(x: gx, y: gy).translatedBy(x: -ox, y: -oy)
    }

    /// The length of a path, for dashes on a reshaped one.
    private static func pathLength(_ p: Path) -> CGFloat {
        var len: CGFloat = 0, cur = CGPoint.zero, start = CGPoint.zero
        p.forEach { e in
            switch e {
            case .move(let to): cur = to; start = to
            case .line(let to): len += hypot(to.x - cur.x, to.y - cur.y); cur = to
            case .quadCurve(let to, let c):
                let c1 = CGPoint(x: cur.x + 2 / 3 * (c.x - cur.x), y: cur.y + 2 / 3 * (c.y - cur.y))
                let c2 = CGPoint(x: to.x + 2 / 3 * (c.x - to.x), y: to.y + 2 / 3 * (c.y - to.y))
                len += SVGPath.cubicLength(cur, c1, c2, to); cur = to
            case .curve(let to, let c1, let c2): len += SVGPath.cubicLength(cur, c1, c2, to); cur = to
            case .closeSubpath: len += hypot(start.x - cur.x, start.y - cur.y); cur = start
            }
        }
        return len
    }
}
