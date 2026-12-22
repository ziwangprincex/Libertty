import AppKit

/// Rex themes supply sRGB interface colors. For other themes the surfaces
/// follow the terminal background and foreground in OKLCH lightness.
struct Surfaces: Equatable {
    /// The window: frame, sidebar, the gaps around the panes.
    var canvas: RGB
    /// A raised row or card: the selected tab, a popover.
    var raised: RGB
    /// Hairlines: between compact panes, around cards.
    var stroke: RGB
    var strokeStrong: RGB
    var content: RGB
    var contentSecondary: RGB
    var contentTertiary: RGB
    var isDark: Bool
    private var hoverAlpha: CGFloat
    private var controlAlpha: CGFloat
    private var selectedAlpha: CGFloat

    init?(css: [String: String], dark: Bool) {
        func rgb(_ key: String) -> RGB? {
            guard let fields = css["--super-" + key]?.split(separator: " "), fields.count == 3,
                  let r = UInt8(fields[0]), let g = UInt8(fields[1]), let b = UInt8(fields[2]) else { return nil }
            return RGB(r, g, b)
        }
        func opacity(_ key: String) -> CGFloat? {
            guard let text = css["--super-" + key], let slash = text.lastIndex(of: "/"), text.last == ")",
                  let value = Double(text[text.index(after: slash)..<text.index(before: text.endIndex)]
                    .trimmingCharacters(in: .whitespaces)), (0...1).contains(value) else { return nil }
            return value
        }
        guard let canvas = rgb("bg"), let raised = rgb("raised"), let stroke = rgb("border"),
              let strong = rgb("border-strong"), let content = rgb("text"), let secondary = rgb("text-secondary"),
              let tertiary = rgb("text-tertiary"), let hover = opacity("hover"), let control = opacity("control"),
              let selected = opacity("selected") else { return nil }
        self.canvas = canvas
        self.raised = raised
        self.stroke = stroke
        strokeStrong = strong
        self.content = content
        contentSecondary = secondary
        contentTertiary = tertiary
        isDark = dark
        (hoverAlpha, controlAlpha, selectedAlpha) = (hover, control, selected)
    }

    init(_ theme: Theme) {
        if let supplied = theme.rexSurfaces { self = supplied; return }
        let t = OKLCH(theme.background), f = OKLCH(theme.foreground)
        let dark = theme.isDark
        isDark = dark
        (hoverAlpha, controlAlpha, selectedAlpha) = (dark ? 0.042 : 0.046, 0.02, dark ? 0.075 : 0.089)
        func from(_ dl: Double, chroma: Double) -> RGB { OKLCH(l: t.l + dl, c: t.c * chroma, h: t.h).rgb }
        func text(_ dl: Double, chroma: Double) -> RGB { OKLCH(l: t.l + dl, c: f.c * chroma, h: f.h).rgb }
        if dark {
            canvas = from(-0.0175, chroma: 1.04)
            raised = from(0.052, chroma: 0.96)
            stroke = from(0.1185, chroma: 1.23)
            strokeStrong = from(0.1945, chroma: 1.34)
            contentSecondary = text(0.4265, chroma: 0.80)
            contentTertiary = text(0.3275, chroma: 0.75)
        } else {
            canvas = from(-0.036, chroma: 1.16)
            raised = from(0.0043, chroma: 0.79)
            stroke = from(-0.0513, chroma: 1.39)
            strokeStrong = from(-0.1193, chroma: 1.53)
            contentSecondary = text(-0.4503, chroma: 0.80)
            contentTertiary = text(-0.3523, chroma: 0.72)
        }
        content = theme.foreground
    }

    /// The foreground over the canvas at Rex's strengths: a row under the
    /// pointer, a control's fill, a selected row.
    var hover: NSColor { content.nsColor.withAlphaComponent(hoverAlpha) }
    var control: NSColor { content.nsColor.withAlphaComponent(controlAlpha) }
    var selected: NSColor { content.nsColor.withAlphaComponent(selectedAlpha) }
}

extension Surfaces {
    /// The window in front's (every window shows the same theme).
    @MainActor static var current = Surfaces(Theme.all[0])
}

extension Theme {
    var surfaces: Surfaces { Surfaces(self) }
}
