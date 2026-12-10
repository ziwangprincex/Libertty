import AppKit

/// A setting the command palette changes in place (Rex's Change Terminal
/// Font…, Change Cursor Style…): its choices, each tried out in every window
/// as it's selected; Return writes it to the config, Esc goes back.
struct SettingPicker {
    struct Option {
        var label: String
        /// The config value; empty removes the line (the default).
        var value: String
        var detail: String = ""
        /// The label drawn in this family's face (the font picker's rows),
        /// made when its row is: not for every font each time the palette opens.
        var family: String?

        var font: NSFont? {
            guard let family else { return nil }
            if family == FontRegistry.bundledFamily {
                return NSFont(name: family, size: 13) ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
            }
            return NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: 13)
        }
    }

    var key: String
    var title: String
    var symbol: String
    var options: () -> [Option]

    /// The value the config files hold now (not one being tried out).
    var current: String { ConfigStore.shared.savedConfig.values(of: key).first ?? "" }

    /// Each choice is labeled by its value (the theme, the font): what's
    /// set now says itself, without listing every one.
    var labelIsValue: Bool { key == "theme" || key == "font-family" }

    /// What's set now, as its choice is labeled (for `labelIsValue` pickers).
    var currentLabel: String {
        let value = current.replacingOccurrences(of: "\"", with: "")
        if key == "font-family", value.isEmpty { return FontRegistry.bundledFamily }
        if key == "theme" { return ConfigStore.shared.savedConfig.theme.configString.replacingOccurrences(of: "\"", with: "") }
        return value
    }

    static let all: [SettingPicker] = [
        SettingPicker(key: "theme", title: "Theme", symbol: "paintpalette") {
            var names = Theme.all.map(\.name)
            let known = Set(names.map { $0.lowercased() })
            names += ThemeLibrary.shared.entries.map(\.name).filter { !known.contains($0.lowercased()) }
            return names.map { Option(label: $0, value: $0.contains(",") ? "\"\($0)\"" : $0, detail: Theme.builtIn($0) != nil ? "built in" : "") }
        },
        SettingPicker(key: "font-family", title: "Terminal Font", symbol: "textformat") {
            [Option(label: FontRegistry.bundledFamily, value: "", detail: "bundled", family: FontRegistry.bundledFamily)]
                + FontSet.monospacedFamilies().filter { $0 != FontRegistry.bundledFamily }.map { family in
                    Option(label: family, value: family, family: family)
                }
        },
        SettingPicker(key: "font-size", title: "Terminal Font Size", symbol: "textformat.size") {
            var sizes = [10, 11, 12, 13, 14, 15, 16, 17, 18, 20, 22, 24, 28].map(String.init)
            let current = ConfigStore.shared.savedConfig.values(of: "font-size").first ?? "13"
            if !sizes.contains(current) { sizes.append(current) }
            return sizes.sorted { (Double($0) ?? 0) < (Double($1) ?? 0) }
                .map { Option(label: "\($0) pt", value: $0, detail: $0 == "13" ? "default" : "") }
        },
        SettingPicker(key: "adjust-cell-height", title: "Line Height", symbol: "arrow.up.and.down.text.horizontal") {
            [Option(label: "The font's own", value: "", detail: "default")]
                + ["-10%", "-5%", "5%", "10%", "15%", "20%", "25%", "30%", "40%", "50%"].map {
                    Option(label: $0.hasPrefix("-") ? String(format: L10n.t("%@ shorter"), String($0.dropFirst())) : String(format: L10n.t("+%@ taller"), $0), value: $0)
                }
        },
        SettingPicker(key: "minimum-contrast", title: "Minimum Text Contrast", symbol: "circle.lefthalf.filled") {
            [Option(label: "Off", value: "", detail: "colors as programs ask"),
             Option(label: "1.1", value: "1.1", detail: "no invisible text"),
             Option(label: "3", value: "3", detail: "easy to read"),
             Option(label: "4.5", value: "4.5", detail: "WCAG AA"),
             Option(label: "7", value: "7", detail: "WCAG AAA")]
        },
        SettingPicker(key: "cursor-style", title: "Cursor Style", symbol: "character.cursor.ibeam") {
            [Option(label: "Block", value: "", detail: "default"), Option(label: "Bar", value: "bar"),
             Option(label: "Underline", value: "underline"), Option(label: "Hollow Block", value: "block_hollow")]
        },
        SettingPicker(key: "cursor-style-blink", title: "Cursor Blink", symbol: "light.max") {
            [Option(label: "As programs ask", value: "", detail: "blinks unless one turns it off"),
             Option(label: "Blink", value: "true"), Option(label: "Steady", value: "false")]
        },
        SettingPicker(key: "window-padding-color", title: "Padding Color", symbol: "square.dashed") {
            [Option(label: "Background", value: "", detail: "default"),
             Option(label: "Extend", value: "extend", detail: "edge cells' colors, Rex's Match program backgrounds"),
             Option(label: "Extend Always", value: "extend-always", detail: "every edge")]
        },
        SettingPicker(key: "background-opacity", title: "Background Opacity", symbol: "square.on.square.intersection.dashed") {
            ["", "0.95", "0.9", "0.85", "0.8", "0.7", "0.6"].map {
                Option(label: $0.isEmpty ? "Opaque" : "\(Int((Double($0) ?? 1) * 100))%", value: $0, detail: $0.isEmpty ? "default" : "")
            }
        },
        SettingPicker(key: "unfocused-split-opacity", title: "Unfocused Pane Fade", symbol: "rectangle.split.2x1") {
            [("1", "None"), ("0.85", "Slight"), ("0.75", "Medium"), ("", "Default"), ("0.5", "Strong")].map {
                Option(label: $0.1, value: $0.0, detail: $0.0.isEmpty ? "65%" : "\(Int((Double($0.0) ?? 1) * 100))%")
            }
        },
        SettingPicker(key: "macos-option-as-alt", title: "Option Key Behavior", symbol: "option") {
            [Option(label: "Types characters", value: "", detail: "⌥ makes accents and symbols (default)"),
             Option(label: "Alt", value: "true", detail: "both Option keys act as Alt (Meta)"),
             Option(label: "Left Option is Alt", value: "left"), Option(label: "Right Option is Alt", value: "right")]
        },
        SettingPicker(key: "tab-bar", title: "Tab Style", symbol: "sidebar.left") {
            [Option(label: "Left Side", value: "", detail: "tabs listed down a sidebar on the left (default)"),
             Option(label: "Right Side", value: "right", detail: "tabs listed down a sidebar on the right"),
             Option(label: "Above", value: "top", detail: "tabs along the top of the window"),
             Option(label: L10n.t("Below"), value: "bottom", detail: L10n.t("tabs in a strip under the panes"))]
        },
        SettingPicker(key: "pane-style", title: "Pane Style", symbol: "rectangle.grid.2x2") {
            [Option(label: "Comfortable", value: "", detail: "cards with room around them (default)"),
             Option(label: "Compact", value: "compact", detail: "edge to edge, a hairline between")]
        },
        SettingPicker(key: "interface-style", title: "Interface Style", symbol: "drop") {
            [Option(label: "Classic", value: "", detail: "a solid window (default)"),
             Option(label: "Glass", value: "glass", detail: "the desktop shows through the window and the terminals, blurred")]
        },
        SettingPicker(key: "window-theme", title: "Color Scheme", symbol: "circle.lefthalf.filled") {
            [Option(label: "Auto", value: "", detail: "follow macOS (default)"),
             Option(label: "Light", value: "light", detail: "always light, and the theme's light half"),
             Option(label: "Dark", value: "dark", detail: "always dark, and the theme's dark half")]
        },
        SettingPicker(key: "animation", title: "Animation Style", symbol: "wand.and.rays") {
            [Option(label: "Natural", value: "", detail: "the interface's motion as designed (default)"),
             Option(label: "Snappy", value: "snappy", detail: "shorter"),
             Option(label: "Off", value: "off", detail: "no motion")]
        },
        SettingPicker(key: "accent-color", title: "Accent Color", symbol: "paintbrush.pointed") {
            [Option(label: "System", value: "", detail: "System Settings' accent (default)"),
             Option(label: "Theme", value: "theme", detail: "the theme's cursor color, or its blue")]
                + [("Blue", "#0a84ff"), ("Purple", "#bf5af2"), ("Pink", "#ff375f"), ("Red", "#ff453a"), ("Orange", "#ff9f0a"),
                   ("Yellow", "#ffd60a"), ("Green", "#30d158"), ("Teal", "#40c8e0"), ("Graphite", "#8e8e93")]
                .map { Option(label: $0.0, value: $0.1, detail: $0.1) }
        },
        SettingPicker(key: "tab-icon-color", title: "Tab Icon Colors", symbol: "app.badge") {
            [Option(label: "Off", value: "", detail: "every program's glyph in gray (default)"),
             Option(label: "On", value: "true", detail: "each program's glyph in its color")]
        },
        SettingPicker(key: "split-autobalance", title: "Autobalance Splits", symbol: "equal.square") {
            [Option(label: "Off", value: "", detail: "a split halves its pane (default)"),
             Option(label: "On", value: "true", detail: "the panes even out after every split, close and move")]
        },
        SettingPicker(key: "pane-headers", title: "Pane Headers", symbol: "rectangle.topthird.inset.filled") {
            [Option(label: "Never", value: "", detail: "default"), Option(label: "In Splits", value: "split"),
             Option(label: "Always", value: "always")]
        },
        SettingPicker(key: "toolbar", title: "Toolbar", symbol: "rectangle.topthird.inset.filled") {
            [Option(label: "Always", value: "", detail: "the top row is always there (default)"),
             Option(label: "On Hover", value: "hover", detail: "hidden; the pointer at the window's top edge shows it"),
             Option(label: "Hidden", value: "hidden", detail: "the panes take its room")]
        },
        SettingPicker(key: "sidebar-font-size", title: "Sidebar Text Size", symbol: "textformat.size") {
            [Option(label: "11", value: "11"), Option(label: "12", value: "12"), Option(label: "13.5", value: "", detail: "default"),
             Option(label: "15", value: "15"), Option(label: "16", value: "16"), Option(label: "18", value: "18")]
        },
        SettingPicker(key: "notification-style", title: "Notification Style", symbol: "bell.badge.fill") {
            [Option(label: "macOS Banners", value: "", detail: "Notification Center's (default)"),
             Option(label: "Cards in the Window", value: "window", detail: "over the panes of the window in front"),
             Option(label: "Banners and Cards", value: "both")]
        },
        SettingPicker(key: "notification-position", title: "Notification Position", symbol: "bell.badge.fill") {
            [Option(label: "Top Right", value: "", detail: "default"), Option(label: "Top Center", value: "top-center"),
             Option(label: "Top Left", value: "top-left"), Option(label: "Bottom Right", value: "bottom-right"),
             Option(label: "Bottom Center", value: "bottom-center"), Option(label: "Bottom Left", value: "bottom-left")]
        },
    ]

    static func named(_ key: String) -> SettingPicker? { all.first { $0.key == key } }
}
