import SwiftUI
extension Color {
    /// A colour from "#RRGGBB".
    init?(hex: String) {
        let s = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}
public enum KubaiBadgeColor: Sendable, Equatable {
    /// The icon's colour.
    case primary
    /// The badge's own meaning: green for plus and check, red for minus and x, violet for sparkle.
    case semantic
    case custom(Color)
}
struct PointerHover: ViewModifier {
    let action: (Bool) -> Void
    func body(content: Content) -> some View {
        #if os(iOS) || os(macOS) || os(visionOS)
        content.onHover(perform: action)
        #else
        content
        #endif
    }
}
struct IconAccessibility: ViewModifier {
    let label: String?
    func body(content: Content) -> some View {
        if let label {
            content.accessibilityElement().accessibilityLabel(Text(label)).accessibilityAddTraits(.isImage)
        } else {
            content.accessibilityHidden(true)
        }
    }
}
