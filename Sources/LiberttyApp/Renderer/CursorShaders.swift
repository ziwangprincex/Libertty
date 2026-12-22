import QuartzCore
import simd

extension TerminalRenderer {
    enum TrailStyle: String, CaseIterable {
        case warp, sweep, comet, blaze
        case blazeTapered = "blaze-tapered"
        case blazeNoTrail = "blaze-no-trail"
        case rainbow, gradient, frozen
        case fade, smear, ripple

        var title: String {
            switch self {
            case .blazeTapered: "Blaze (Tapered)"
            case .blazeNoTrail: "Blaze (No Trail)"
            case .fade: "Fade out"
            default: rawValue.capitalized
            }
        }

        var duration: CFTimeInterval {
            switch self {
            case .warp, .sweep: 0.2
            case .comet: 0.32
            case .blaze, .blazeTapered, .blazeNoTrail, .frozen: 0.3
            case .rainbow: 0.5
            case .gradient: 0.25
            case .fade: 0.16
            case .smear: 0.15
            case .ripple: 0.4
            }
        }

        func animates(distance: Float, shape: SIMD4<Float>, jump: Bool) -> Bool {
            switch self {
            case .warp, .sweep: distance > 1.5 * shape.w
            case .comet: distance >= 1.5 * shape.z
            case .fade, .smear, .ripple: jump
            default: distance > 0
            }
        }

        /// Positions are drawable pixels. The overlay follows the glyphs and images,
        /// with a cutout for the cursor itself (also when it is gliding).
        func appendShader(into effects: inout [EffectInstance], from: SIMD4<Float>, to: SIMD4<Float>,
                          mask: SIMD4<Float>, progress p: Float, time: CFTimeInterval, color: RGB, displayP3: Bool) {
            let oldSize = SIMD2(from.z, from.w), size = SIMD2(to.z, to.w)
            let old = SIMD2(from.x, from.y) + oldSize / 2, head = SIMD2(to.x, to.y) + size / 2
            let delta = head - old
            let sign = simd_sign(delta)
            let alongX = SIMD2<Float>(delta.x >= 0 ? 1 : -1, 0)
            let alongY = SIMD2<Float>(0, delta.y > 0 ? 1 : -1)
            let remaining = (1 - p) * (1 - p) * (1 - p)
            let axis = SIMD4(old.x, old.y, head.x, head.y)
            // All time terms in the color shaders repeat after 4π seconds.
            let params = SIMD4(size.x / 2, size.y / 2, p, Float(time.truncatingRemainder(dividingBy: 4 * .pi)))
            func quad(_ points: [SIMD2<Float>], _ kind: EffectInstance.Kind = .ribbon) -> EffectInstance {
                var effect = EffectInstance(quad: points, a: axis, b: params, color: color.packed(), kind: kind)
                effect.cursorMask = mask
                effect.displayP3 = displayP3 ? 1 : 0
                return effect
            }
            func at(_ corner: SIMD2<Float>, remaining: Float) -> SIMD2<Float> {
                let offset = corner * size * 0.5
                let sizeChange = corner * (size - oldSize) * 0.5
                let travel = delta + sizeChange
                return head + offset - travel * remaining
            }
            switch self {
            case .warp:
                // The leading vertical edge arrives together. The sides and back catch up later.
                let corners = [SIMD2<Float>(-1, -1), SIMD2(1, -1), SIMD2(-1, 1), SIMD2(1, 1)]
                effects.append(quad(corners.map { corner in
                    let horizontal = corner.x * sign.x
                    let lead = horizontal > 0 ? horizontal : horizontal + corner.y * sign.y
                    let duration: Float = lead > 0 ? 0.2 : lead < 0 ? 1 : 0.6
                    let t = min(p / duration, 1)
                    return at(corner * SIMD2(0.9, 1), remaining: 1 - sqrt(t * (2 - t)))
                }))
            case .sweep:
                // A solid ribbon starts halfway back and retracts into the landing cell.
                let straight = delta.x == 0 || delta.y == 0
                let direction = straight ? sign : .zero
                let edge = straight ? SIMD2(-sign.y, sign.x) : alongX - alongY
                effects.append(quad([at(edge - direction, remaining: remaining / 2), at(edge + direction, remaining: 0),
                                     at(-edge - direction, remaining: remaining / 2), at(-edge + direction, remaining: 0)]))
            case .rainbow, .gradient:
                // Three trailing corners of a hexagon. The two side corners catch up twice as fast.
                let back = -alongX - alongY, side = alongX - alongY
                let fast = max(0, 1 - 2 * p)
                let a = at(back, remaining: remaining), b = at(side, remaining: fast * fast * fast)
                let c = at(-side, remaining: fast * fast * fast), d = at(-back, remaining: 0)
                let kind: EffectInstance.Kind = self == .rainbow ? .rainbow : .gradient
                effects.append(quad([a, b, c, d], kind))
            case .comet, .blaze, .blazeTapered, .blazeNoTrail, .frozen:
                let tail: SIMD2<Float>
                let margin: Float
                let kind: EffectInstance.Kind
                switch self {
                case .comet:
                    tail = head - delta * remaining
                    margin = max(1, size.y * 0.42) * 6
                    kind = .comet
                case .blazeNoTrail:
                    tail = head
                    margin = max(size.x, size.y)
                    kind = .blazeNoTrail
                default:
                    tail = old
                    margin = max(size.x, size.y)
                    kind = self == .frozen ? .frozen : self == .blazeTapered ? .blazeTapered : .blaze
                }
                let lo = simd_min(tail, head) - size / 2 - margin
                let hi = simd_max(tail, head) + size / 2 + margin
                effects.append(quad([lo, SIMD2(hi.x, lo.y), SIMD2(lo.x, hi.y), hi], kind))
            case .fade, .smear, .ripple: break // Drawn with the original Libertty geometry.
            }
        }
    }
}
