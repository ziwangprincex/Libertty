import SwiftUI

/// A line Kubai icon, drawn natively at any stroke width, that plays its motion.
///
///     KubaiLineIcon(.bell)                                  // plays when the pointer arrives
///     KubaiLineIcon(.bell, isActive: ringing)               // plays when it turns true
///     KubaiLineIcon(.bell, trigger: unreadCount)            // plays once per change
///     KubaiLineIcon(.bell, strokeWidth: 1.5, variant: .lineDuo)
///     KubaiLineIcon(.bell, progress: 0.3)                   // a still, 30% into its motion
///
/// A motion plays once and returns to rest; looping ones (the Wi-Fi bars, a spinning globe)
/// repeat while the pointer stays or `isActive` is true, and stop at the end of a cycle.
/// The icon is 24 points square unless `size` says otherwise; `size: nil` fills its frame.
/// The light tone and fill of the line-duo and solid-tint variants mix `color` toward
/// `background` (white, or black in dark mode, unless given).
public struct KubaiLineIcon: View {
    private enum Mode: Equatable {
        case hover
        case controlled(Bool)
        case trigger(AnyHashable)
        case still(Double)
    }

    private let icon: LineIcon?
    private let mode: Mode
    private let size: CGFloat?
    private let strokeWidth: Double
    private let variant: KubaiLineVariant
    private let color: Color
    private let background: Color?
    private let badge: KubaiBadgeColor
    private let label: String?

    @ViewState private var playback = LinePlayback()
    @ViewState private var hovered = false
    @ViewState private var run = 0
    @ViewState private var animating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.self) private var env

    /// An icon that plays when the pointer arrives (Mac, iPad with a pointer), or, given
    /// `isActive`, each time it turns true.
    public init(_ name: KubaiLineName, isActive: Bool? = nil, size: CGFloat? = 24, strokeWidth: Double = 2,
                variant: KubaiLineVariant = .outline, color: Color = .primary, background: Color? = nil,
                badge: KubaiBadgeColor = .primary, label: String? = nil) {
        self.init(name, mode: isActive.map(Mode.controlled) ?? .hover, size: size, strokeWidth: strokeWidth, variant: variant,
                  color: color, background: background, badge: badge, label: label)
    }

    /// An icon that plays its motion once each time `trigger` changes.
    public init<T: Hashable>(_ name: KubaiLineName, trigger: T, size: CGFloat? = 24, strokeWidth: Double = 2,
                             variant: KubaiLineVariant = .outline, color: Color = .primary, background: Color? = nil,
                             badge: KubaiBadgeColor = .primary, label: String? = nil) {
        self.init(name, mode: .trigger(AnyHashable(trigger)), size: size, strokeWidth: strokeWidth, variant: variant,
                  color: color, background: background, badge: badge, label: label)
    }

    /// The icon held still `progress` of the way through its motion (0 at rest).
    public init(_ name: KubaiLineName, progress: Double, size: CGFloat? = 24, strokeWidth: Double = 2,
                variant: KubaiLineVariant = .outline, color: Color = .primary, background: Color? = nil,
                badge: KubaiBadgeColor = .primary, label: String? = nil) {
        self.init(name, mode: .still(progress), size: size, strokeWidth: strokeWidth, variant: variant,
                  color: color, background: background, badge: badge, label: label)
    }

    private init(_ name: KubaiLineName, mode: Mode, size: CGFloat?, strokeWidth: Double, variant: KubaiLineVariant,
                 color: Color, background: Color?, badge: KubaiBadgeColor, label: String?) {
        icon = LineCatalog.icon(name.rawValue)
        self.mode = mode; self.size = size
        // Any width above 0; anything else draws the regular one, as on the web.
        self.strokeWidth = strokeWidth.isFinite && strokeWidth > 0 ? round3(strokeWidth) : 2
        self.variant = variant; self.color = color; self.background = background; self.badge = badge; self.label = label
    }

    private static func now() -> Double { Date().timeIntervalSinceReferenceDate * 1000 }

    private var active: Bool {
        switch mode {
        case .hover: return hovered
        case .controlled(let on): return on
        case .trigger, .still: return false
        }
    }

    private var badgeColor: Color? {
        switch badge {
        case .primary: return nil
        case .semantic: return icon?.tone.flatMap(Color.init(hex:))
        case .custom(let c): return c
        }
    }

    public var body: some View {
        let scene = icon?.scene(stroke: strokeWidth, variant: variant)
        let motion = icon.flatMap { i in scene.map { LineMotion(i, scene: $0) } }
        let bg = background ?? (colorScheme == .dark ? .black : .white)
        let palette = LinePalette.derived(dark: color, background: bg, badge: badgeColor, in: env)
        TimelineView(.animation(paused: !animating)) { tl in
            Canvas { ctx, size in
                guard let scene, let motion else { return }
                let t: Double?
                if case .still(let q) = mode { t = q > 0 ? min(1, q) * motion.span : nil }
                else { t = playback.time(motion, at: tl.date.timeIntervalSinceReferenceDate * 1000) }
                LineRenderer.draw(scene, motion: motion, poses: motion.poses(at: t), palette: palette, in: ctx, size: size)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(width: size, height: size)
        .modifier(IconAccessibility(label: label))
        .modifier(PointerHover { h in if case .hover = mode { hovered = h } })
        .onChange(of: active) { _, on in
            guard let motion else { return }
            playback.hover(on, motion: motion, at: Self.now(), reduceMotion: reduceMotion)
            run += 1
        }
        .onChange(of: mode) { old, new in
            guard case .trigger = new, old != new, let motion else { return }
            playback.play(motion, at: Self.now(), reduceMotion: reduceMotion)
            run += 1
        }
        // Keeps the timeline running while the motion does.
        .task(id: run) {
            guard let motion, run > 0 else { return }
            animating = true
            while !Task.isCancelled && playback.isRunning(motion, at: Self.now()) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(34))
                animating = false
            }
        }
    }
}

extension KubaiLineName {
    /// The icon's category on icons.kubai.design.
    public var category: String { LineCatalog.icon(rawValue)?.category ?? "" }
    /// English search words.
    public var tags: [String] { LineCatalog.icon(rawValue)?.tags ?? [] }
}
