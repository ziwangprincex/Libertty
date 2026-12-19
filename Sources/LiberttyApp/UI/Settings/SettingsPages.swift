import AppKit
import LiberttyCore
import SwiftUI

/// SwiftUI's `State` as the property wrapper it is: from macOS 27's SDK `@State`
/// is a macro first, whose plugin only Xcode ships (not the Command Line Tools).
typealias ViewState<Value> = SwiftUI.State<Value>

// MARK: - A page from the registry

/// A page whose controls are all in the registry: its sections in order,
/// each control drawn by its kind (a custom one by its id).
struct SettingsForm: View {
    @ObservedObject var model: SettingsModel
    let page: SettingsPage

    struct Row: Identifiable {
        var items: [SettingsItem]
        var id: String { items[0].id }
    }

    /// The page's sections, in order; side-by-side tiles (Color scheme,
    /// Interface style) share a row.
    static func sections(of page: SettingsPage) -> [(title: String, rows: [Row])] {
        var sections: [(title: String, rows: [Row])] = []
        for item in SettingsRegistry.items(on: page) {
            if sections.last?.title != item.section { sections.append((item.section, [])) }
            if case .tiles = item.kind, let last = sections[sections.count - 1].rows.last?.items.last, case .tiles = last.kind {
                sections[sections.count - 1].rows[sections[sections.count - 1].rows.count - 1].items.append(item)
            } else {
                sections[sections.count - 1].rows.append(Row(items: [item]))
            }
        }
        return sections
    }

    var body: some View {
        // (Search's target scrolls itself into view: SearchHighlight.)
        Form {
            ForEach(Self.sections(of: page), id: \.title) { section in
                Section {
                    ForEach(section.rows) { row in
                        Group {
                            if row.items.count > 1 || row.items[0].isTiles {
                                TilesRow(model: model, items: row.items)
                            } else {
                                SettingsRow(model: model, item: row.items[0])
                            }
                        }
                        .modifier(SearchHighlight(on: row.items.contains { $0.id == model.target }))
                        .id(row.id)
                    }
                } header: {
                    if !section.title.isEmpty { Text(section.title) }
                } footer: {
                    SectionFooter(model: model, page: page, section: section.title)
                }
            }
        }
        .formStyle(.grouped)
    }
}

extension SettingsItem {
    var isTiles: Bool {
        if case .tiles = kind { return true }
        return false
    }
}

/// The control a search went to, lit for a moment.
struct SearchHighlight: ViewModifier {
    var on: Bool

    func body(content: Content) -> some View {
        content.background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.accentColor.opacity(on ? 0.18 : 0))
                .padding(.horizontal, -8)
                .padding(.vertical, -4)
                .animation(.easeOut(duration: 0.5), value: on))
            .background(ScrollIntoView(active: on))
    }
}

/// The row Search went to, scrolled to the middle of its page when it
/// becomes the target. AppKit's scrolling, from a view in the row:
/// `ScrollViewReader.scrollTo` left a grouped Form where it was (measured,
/// macOS 27: the page came up, its scroller still at the top).
struct ScrollIntoView: NSViewRepresentable {
    var active: Bool

    final class Anchor: NSView {
        var wasActive = false
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func update(_ active: Bool) {
            defer { wasActive = active }
            guard active, !wasActive else { return }
            // Once laid out: a page just made has no frames yet, and one
            // still settling may move it after the first try.
            for delay in [0.05, 0.35] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.center() }
            }
        }

        private func center() {
            guard window != nil, let clip = enclosingScrollView?.contentView, bounds.height > 0 else { return }
            let room = max(0, clip.bounds.height - bounds.height) / 2
            scrollToVisible(bounds.insetBy(dx: 0, dy: -room))
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.update(active)
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) { view.update(active) }
}

struct SectionFooter: View {
    @ObservedObject var model: SettingsModel
    let page: SettingsPage
    let section: String

    var body: some View {
        switch (page, section) {
        case (.integrations, L10n.t("Coding Agents")):
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("Teach Claude Code and Codex how to use Libertty: their tabs say when they work, wait for you or are done."))
                if !model.agentReport.isEmpty { Text(model.agentReport).textSelection(.enabled) }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        case (.terminal, L10n.t("Shell")):
            Text(L10n.t("The startup command is an executable and its arguments, run through /bin/sh -c; empty runs your login shell."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        default:
            EmptyView()
        }
    }
}

/// A control's title, with its help, and why it can't be (or wasn't) changed.
struct RowLabel: View {
    @ObservedObject var model: SettingsModel
    let item: SettingsItem
    var title: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title ?? item.title)
            if !item.help.isEmpty {
                Text(item.help)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let file = model.lockedFile(of: item) {
                Text(L10n.t("Set in config file %@").replacingOccurrences(of: "%@", with: file))
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }
            if let problem = model.problems[item.id] {
                Text(problem).font(.system(size: 11)).foregroundStyle(.red)
            }
            if let note = model.notes[item.id] {
                Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}

extension SettingsModel {
    /// The file that sets one of the item's keys, so it can't be changed here.
    func lockedFile(of item: SettingsItem) -> String? {
        if item.id.hasPrefix("shortcut:") { return isLocked(shortcut: item.id) ? "(an included file)" : nil }
        return item.keys.lazy.compactMap { self.locked[$0] }.first
    }
}

/// One control, drawn by its kind.
struct SettingsRow: View {
    @ObservedObject var model: SettingsModel
    let item: SettingsItem

    var body: some View {
        let locked = model.lockedFile(of: item) != nil
        Group {
            switch item.kind {
            case .toggle(let on, let off):
                // On for anything but `off` — and but nothing: a key with no value (as a theme says) isn't on.
                Toggle(isOn: Binding(get: { let now = model.current(item.key!); return now != off && !now.isEmpty },
                                     set: { model.write(item.key!, $0 ? on : off, item: item.id) })) {
                    RowLabel(model: model, item: item)
                }
                .toggleStyle(.switch)
            case .segmented(let options):
                PickerRow(model: model, item: item, options: options, segmented: true)
            case .popup(let options):
                PickerRow(model: model, item: item, options: options, segmented: false)
            case .tiles:
                TilesRow(model: model, items: [item])
            case .slider(let range, let step, let percent):
                SliderRow(model: model, item: item, range: range, step: step, percent: percent)
            case .stepper(let range, let step, let unit):
                StepperRow(model: model, item: item, range: range, step: step, unit: unit)
            case .text(let placeholder):
                TextRow(model: model, item: item, placeholder: placeholder)
            case .custom:
                CustomRow(model: model, item: item)
            }
        }
        .disabled(locked)
    }
}

struct PickerRow: View {
    @ObservedObject var model: SettingsModel
    let item: SettingsItem
    let options: [SettingsOption]
    let segmented: Bool

    var body: some View {
        let (list, selected) = choices()
        let picker = Picker(selection: Binding(get: { selected }, set: { model.write(item.key!, $0, item: item.id) })) {
            ForEach(list, id: \.value) { option in
                if let symbol = option.symbol {
                    Label { Text(option.label) } icon: { LineIcons.view(symbol) }.tag(option.value)
                } else {
                    Text(option.label).tag(option.value)
                }
            }
        } label: {
            RowLabel(model: model, item: item)
        }
        if segmented {
            picker.pickerStyle(.segmented).fixedSize()
        } else {
            picker.pickerStyle(.menu)
        }
    }

    /// The options, and the one in use: a value the file has that none of
    /// them is shows as itself.
    private func choices() -> ([SettingsOption], String) {
        let key = item.key!
        if let match = options.first(where: { model.isCurrent($0, of: key) }) { return (options, match.value) }
        let now = model.current(key)
        return (options + [SettingsOption(label: now.isEmpty ? "Default" : now, value: now)], now)
    }
}

struct SliderRow: View {
    @ObservedObject var model: SettingsModel
    let item: SettingsItem
    let range: ClosedRange<Double>
    let step: Double
    let percent: Bool
    @ViewState private var live: Double?

    var body: some View {
        let value = live ?? Double(model.current(item.key!)) ?? range.lowerBound
        LabeledContent {
            HStack(spacing: 10) {
                Slider(value: Binding(get: { value }, set: { v in
                    live = v
                    if !percent { commit(v) }
                }), in: range, step: step) { editing in
                    if !editing, let v = live { commit(v); live = nil }
                }
                .frame(width: 160)
                .accessibilityLabel(item.title)
                Text(percent ? "\(Int((value * 100).rounded()))%" : SettingsItem.number(value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 22, alignment: .trailing)
            }
        } label: {
            RowLabel(model: model, item: item)
        }
    }

    private func commit(_ v: Double) {
        let rounded = (v / step).rounded() * step
        let text = SettingsItem.number((rounded * 1000).rounded() / 1000)
        if text != model.current(item.key!) { model.write(item.key!, text, item: item.id) }
    }
}

struct StepperRow: View {
    @ObservedObject var model: SettingsModel
    let item: SettingsItem
    let range: ClosedRange<Double>
    let step: Double
    let unit: String

    var body: some View {
        let value = Binding<Double>(get: { Double(model.current(item.key!)) ?? range.lowerBound },
                                    set: { model.write(item.key!, SettingsItem.number(min(range.upperBound, max(range.lowerBound, $0))), item: item.id) })
        LabeledContent {
            HStack(spacing: 4) {
                TextField("", value: value, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 48)
                    .accessibilityLabel(item.title)
                Stepper("", value: value, in: range, step: step).labelsHidden()
                Text(unit).foregroundStyle(.secondary)
            }
        } label: {
            RowLabel(model: model, item: item)
        }
    }
}

/// A value typed in: written on Return or when the field is left.
struct TextRow: View {
    @ObservedObject var model: SettingsModel
    let item: SettingsItem
    let placeholder: String
    @ViewState private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent {
            TextField("", text: $draft, prompt: Text(placeholder))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .focused($focused)
                .onSubmit(commit)
                .accessibilityLabel(item.title)
        } label: {
            RowLabel(model: model, item: item)
        }
        .onAppear { draft = shown }
        .onChange(of: shown) { _, new in draft = new }
        .onChange(of: focused) { _, now in if !now { commit() } }
    }

    /// The file's value; the placeholder stands for the default.
    private var shown: String {
        let now = model.current(item.key!)
        return now == SettingsModel.defaultValue(item.key!) && now == placeholder ? "" : now
    }

    private func commit() {
        let text = draft.trimmingCharacters(in: .whitespaces)
        guard text != shown else { return }
        model.write(item.key!, text, item: item.id)
    }
}

// MARK: - Tiles

/// Pictures to pick from, side by side when there are two sets (Rex's
/// Appearance row).
struct TilesRow: View {
    @ObservedObject var model: SettingsModel
    let items: [SettingsItem]

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Divider().padding(.horizontal, 18) }
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 10) {
                        if case .tiles(let options) = item.kind {
                            ForEach(options, id: \.value) { option in
                                TileButton(model: model, item: item, option: option)
                            }
                        }
                    }
                    if let problem = model.problems[item.id] {
                        Text(problem).font(.system(size: 11)).foregroundStyle(.red)
                    }
                }
                .fixedSize()
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}

struct TileButton: View {
    @ObservedObject var model: SettingsModel
    let item: SettingsItem
    let option: SettingsOption

    var body: some View {
        let selected = model.isCurrent(option, of: item.key!)
        Button {
            model.write(item.key!, option.value, item: item.id)
        } label: {
            VStack(spacing: 6) {
                TileArt(key: item.key!, value: option.value)
                    .padding(3)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
                Text(option.label)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.label)
        .accessibilityValue(selected ? "Selected" : "Not selected")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .probeAnchor(option.label, value: selected ? "Selected" : "Not selected")
    }
}

/// A tile's picture: a window on a desktop, light, dark or both; solid or glass.
struct TileArt: View {
    let key: String
    let value: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(LinearGradient(colors: [Color(RGB(hex: 0x4b7be0)), Color(RGB(hex: 0x1c3c94))],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            // Soft bands across the desktop.
            DiagonalBand(offset: 0.15).fill(.white.opacity(0.08))
            DiagonalBand(offset: 0.55).fill(.black.opacity(0.10))
            switch (key, value) {
            case ("window-theme", "light"): MiniWindow(dark: false)
            case ("window-theme", "dark"): MiniWindow(dark: true)
            case ("window-theme", _):
                ZStack {
                    MiniWindow(dark: false)
                    MiniWindow(dark: true).mask(DiagonalHalf())
                }
            case ("interface-style", "glass"): MiniWindow(dark: scheme == .dark, glass: true)
            default: MiniWindow(dark: scheme == .dark)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .frame(width: 68, height: 54)
    }
}

struct MiniWindow: View {
    var dark: Bool
    var glass = false

    var body: some View {
        let frame = glass ? Color.white.opacity(0.2) : Color(white: dark ? 0.1 : 0.97)
        let pane = glass ? Color.white.opacity(0.3) : Color(white: dark ? 0.22 : 0.86)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2.5) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 4.5, height: 4.5) }
            }
            RoundedRectangle(cornerRadius: 2).fill(pane).frame(height: 9)
            HStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 2).fill(pane)
                RoundedRectangle(cornerRadius: 2).fill(pane)
            }
            .frame(height: 9)
        }
        .padding(5)
        .frame(width: 46, height: 38, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(frame))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(glass ? 0.55 : 0.18), lineWidth: 0.5))
    }
}

/// The lower right half of a rectangle, cut on a steep diagonal (Auto's dark side).
struct DiagonalHalf: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX + r.width * 0.62, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX + r.width * 0.38, y: r.maxY))
            p.closeSubpath()
        }
    }
}

struct DiagonalBand: Shape {
    var offset: CGFloat

    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX + r.width * offset, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX + r.width * (offset + 0.25), y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX + r.width * (offset + 0.65), y: r.minY))
            p.addLine(to: CGPoint(x: r.minX + r.width * (offset + 0.4), y: r.minY))
            p.closeSubpath()
        }
    }
}

// MARK: - Custom rows

struct CustomRow: View {
    @ObservedObject var model: SettingsModel
    let item: SettingsItem

    var body: some View {
        switch item.id {
        case "daemon":
            DaemonCard(model: model)
        case "permissions":
            PermissionsCard(model: model)
        case "web-access-link":
            LabeledContent {
                Button(L10n.t("Show Link…")) { WebAccessPanel.shared.show(nil) }
            } label: {
                RowLabel(model: model, item: item)
            }
        case "font-preview":
            FontPreview(config: model.config)
        case "cursor-preview":
            CursorPreview(config: model.config)
        case "font-family":
            FontRow(model: model, item: item)
        case "font-style", "font-style-bold", "font-style-italic", "font-style-bold-italic":
            FontStyleRow(model: model, item: item)
        case "ligatures":
            Toggle(isOn: Binding(get: { model.config.ligatures }, set: { model.setLigatures($0) })) {
                RowLabel(model: model, item: item)
            }
            .toggleStyle(.switch)
        case "agent-setup":
            AgentRow(model: model, item: item)
        case "autocomplete-history-clear":
            LabeledContent {
                Button(L10n.t("Clear History…")) { CommandHistoryClear.ask() }
            } label: {
                RowLabel(model: model, item: item)
            }
        case "open-at-login":
            LoginItemRow(model: model, item: item)
        case "config-file":
            ConfigFileRows(model: model, item: item)
        case "theme-import":
            ThemeImportRow(model: model, item: item)
        case "global-hotkey", "global-new-window-hotkey", "quick-terminal-hotkey":
            LabeledContent {
                ShortcutRecorder(model: model, id: item.id, title: item.title)
            } label: {
                RowLabel(model: model, item: item)
            }
        default:
            if item.id.hasPrefix("shortcut:") {
                LabeledContent {
                    ShortcutRecorder(model: model, id: item.id, title: item.title)
                } label: {
                    RowLabel(model: model, item: item)
                }
            } else if item.id.hasPrefix("program-state:"),
                      let state = ProgramStatusStore.State(name: String(item.id.dropFirst("program-state:".count))) {
                ProgramStateRow(model: model, state: state)
            } else if item.id.hasPrefix("bell:") {
                let feature = String(item.id.dropFirst(5))
                Toggle(isOn: Binding(get: { model.bell(feature) }, set: { model.setBell(feature, $0) })) {
                    RowLabel(model: model, item: item)
                }
                .toggleStyle(.switch)
            } else {
                EmptyView()
            }
        }
    }
}

/// Rex's Open at Login: a switch that registers Libertty with macOS's Login
/// Items, and, when macOS waits for the user to allow it, the way there.
struct LoginItemRow: View {
    @ObservedObject var model: SettingsModel
    let item: SettingsItem
    @ViewState private var problem: String?
    @ViewState private var status = LoginItem.status

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { model.config.openAtLogin }, set: set)) {
                RowLabel(model: model, item: item)
            }
            .toggleStyle(.switch)
            .disabled(!LoginItem.available)
            if !LoginItem.available {
                Text(L10n.t("Not available in development builds."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            } else if let problem {
                Text(problem).font(.system(size: 11)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.config.openAtLogin && status == .requiresApproval {
                HStack(spacing: 8) {
                    Text(L10n.t("Allow Libertty in Login Items to finish."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Button(L10n.t("Open Login Items")) { LoginItem.openLoginItems() }
                        .controlSize(.small)
                }
            }
        }
        .onAppear { status = LoginItem.status }
    }

    private func set(_ on: Bool) {
        guard model.write("open-at-login", on ? "true" : "false", item: item.id) else { return }
        problem = LoginItem.set(on)
        status = LoginItem.status
    }
}

/// Rex's Server card: liberttyd, whether it runs, and its sessions.
struct DaemonCard: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text("liberttyd").font(.system(size: 13, weight: .semibold))
                Text(status).font(.system(size: 12)).foregroundStyle(.secondary)
                Text(L10n.t("Keeps your shells and programs running while Libertty is closed, updated or restarted."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(L10n.t("Show Log")) { NSWorkspace.shared.open(URL(fileURLWithPath: Persistence.logPath)) }
        }
        .padding(.vertical, 4)
        .onAppear { model.refreshDaemon() }
    }

    private var status: String {
        switch model.daemon {
        case .unknown: "…"
        case .notPersisting: "Not in use: shells end when Libertty quits (Advanced ▸ Sessions)"
        case .running(let n): "Running · \(n) session\(n == 1 ? "" : "s")"
        case .stopped: "Not running"
        }
    }
}

/// Rex's System Permissions: what macOS lets the programs in your terminals
/// get at. They run under liberttyd, so it's liberttyd that macOS asks
/// about: each permission with its status, a button to its list in System
/// Settings, and liberttyd's icon to drag into that list.
struct PermissionsCard: View {
    @ObservedObject var model: SettingsModel

    struct Kind: Identifiable {
        var id: String
        var title: String
        var detail: String
        var symbol: String
        /// Its list in System Settings ▸ Privacy & Security.
        var anchor: String
    }

    static let kinds: [Kind] = [
        Kind(id: "full-disk", title: "Full Disk Access",
             detail: "Lets programs in your terminals open files in protected folders and other apps' data.",
             symbol: "externaldrive.fill", anchor: "Privacy_AllFiles"),
        Kind(id: "screen", title: "Screen & System Audio Recording",
             detail: "Lets programs and agents in your terminals capture the screen, windows and system audio.",
             symbol: "rectangle.dashed.badge.record", anchor: "Privacy_ScreenCapture"),
        Kind(id: "camera", title: "Camera", detail: "Lets programs and agents in your terminals use the camera.",
             symbol: "camera.fill", anchor: "Privacy_Camera"),
        Kind(id: "microphone", title: "Microphone", detail: "Lets programs and agents in your terminals record from the microphone.",
             symbol: "mic.fill", anchor: "Privacy_Microphone"),
        Kind(id: "local-network", title: "Local Network",
             detail: "Lets programs and agents in your terminals reach devices on your local network.",
             symbol: "network", anchor: "Privacy_LocalNetwork"),
    ]

    /// What answers to macOS for the programs: liberttyd, or Libertty itself.
    private var holder: String { Persistence.enabled ? "liberttyd" : "Libertty" }
    private var holderPath: String? { Persistence.enabled ? Persistence.daemonExecutable : Bundle.main.bundlePath }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 36, height: 36)
                    .onDrag { holderPath.flatMap { NSItemProvider(contentsOf: URL(fileURLWithPath: $0)) } ?? NSItemProvider() }
                    .help(L10n.t("Drag into the list in System Settings to grant access."))
                    .accessibilityLabel("\(holder) icon")
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("Programs in your terminals ask macOS as \(holder), so these are \(holder)'s permissions."))
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L10n.t("Drag this icon into a list in System Settings to grant access. Some take effect once \(holder) restarts."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if model.permissions == .tooOld {
                Text(L10n.t("This liberttyd is too old to report its permissions. You can still grant them; their status shows once it updates."))
                    .font(.system(size: 11)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Self.kinds) { kind in
                HStack(spacing: 10) {
                    LineIcons.view(kind.symbol, color: .secondary)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L10n.t(kind.title)).font(.system(size: 12, weight: .medium))
                        Text(L10n.t(kind.detail)).font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    let status = status(of: kind.id)
                    Text(L10n.t(status.label))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(status.color)
                        .accessibilityLabel(L10n.t(kind.title))
                        .accessibilityValue(L10n.t(status.label))
                        .probeAnchor(kind.title, value: status.label)
                    Button(L10n.t("Open")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(kind.anchor)") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                    .accessibilityLabel(L10n.t("Open %@ in System Settings").replacingOccurrences(of: "%@", with: L10n.t(kind.title)))
                }
            }
        }
        .padding(.vertical, 4)
        .onAppear { model.refreshPermissions() }
        // Back from System Settings to this: what changed there. (Its window
        // closed, the view lives on: then nothing.)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            let front = NSApp.keyWindow?.windowController
            if front is SettingsWindowController || front is WelcomeWindowController { model.refreshPermissions() }
        }
    }

    private func status(of kind: String) -> (label: String, color: Color) {
        guard case .report(let access) = model.permissions else { return ("", .secondary) }
        switch access[kind].flatMap(PrivacyAccess.Status.init(rawValue:)) {
        case .granted?: return ("Granted", .green)
        case .denied?: return ("Not granted", .secondary)
        case .notAsked?: return ("Not asked yet", .secondary)
        case .unknown?, nil: return (kind == "local-network" ? "macOS doesn't say" : "Unknown", .secondary)
        }
    }
}

struct FontRow: View {
    @ObservedObject var model: SettingsModel
    let item: SettingsItem
    @ViewState private var choosing = false

    var body: some View {
        let family = model.config.fontFamily.isEmpty ? FontRegistry.bundledFamily : model.config.fontFamily
        LabeledContent {
            HStack(spacing: 10) {
                Text(family)
                    .font(Font(SettingsFonts.font(family, 13)))
                    .lineLimit(1)
                Button(L10n.t("Choose…")) { choosing = true }
                    .popover(isPresented: $choosing, arrowEdge: .bottom) {
                        FontChooser(model: model) { choosing = false }
                    }
            }
        } label: {
            RowLabel(model: model, item: item)
        }
    }
}

/// Which of the font's faces a kind of text uses (`font-style`, `-bold`,
/// `-italic`, `-bold-italic`): Automatic (the font's own), one of its
/// faces, or for bold and italic, the regular face.
struct FontStyleRow: View {
    @ObservedObject var model: SettingsModel
    let item: SettingsItem
    nonisolated(unsafe) private static var cache: [String: [FontSet.Face]] = [:]

    static func faces(of family: String) -> [FontSet.Face] {
        if let faces = cache[family] { return faces }
        let faces = FontSet.faces(of: family)
        cache[family] = faces
        return faces
    }

    var body: some View {
        let key = item.id
        let family = model.config.fontFamily.isEmpty ? FontRegistry.bundledFamily : model.config.fontFamily
        let all = Self.faces(of: family)
        // Slanted faces for the italic kinds, upright ones for the rest (all
        // of them where the font has none of that kind).
        let slanted = key.hasSuffix("italic")
        let fitting = all.filter { $0.italic == slanted }
        let faces = fitting.isEmpty ? all : fitting
        let current = model.config.values(of: key).first ?? ""
        var options: [(label: String, value: String)] = [(L10n.t("Automatic"), "")]
        options += faces.map { ($0.style, $0.style) }
        if key != "font-style" { options.append((L10n.t("As regular"), "false")) }
        // A style the file names that this font hasn't: as itself.
        if !options.contains(where: { $0.value.caseInsensitiveCompare(current) == .orderedSame }) { options.append((current, current)) }
        let selected = options.first { $0.value.caseInsensitiveCompare(current) == .orderedSame }?.value ?? current
        return Picker(selection: Binding(get: { selected }, set: { model.write(key, $0, item: key) })) {
            ForEach(options, id: \.value) { option in Text(option.label).tag(option.value) }
        } label: {
            RowLabel(model: model, item: item)
        }
        .pickerStyle(.menu)
        .accessibilityLabel(item.title)
        .probeAnchor(item.title, value: options.first { $0.value == selected }?.label ?? selected)
    }
}

/// The monospaced families, each in its own face, to search and pick.
struct FontChooser: View {
    @ObservedObject var model: SettingsModel
    var done: () -> Void
    @ViewState private var filter = ""
    private static var families: [String]?

    var body: some View {
        let all = Self.families ?? {
            let list = [FontRegistry.bundledFamily] + FontSet.monospacedFamilies().filter { $0 != FontRegistry.bundledFamily }
            Self.families = list
            return list
        }()
        let shown = filter.isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(filter) }
        let current = model.config.fontFamily.isEmpty ? FontRegistry.bundledFamily : model.config.fontFamily
        VStack(spacing: 0) {
            TextField("Search Fonts", text: $filter)
                .textFieldStyle(.roundedBorder)
                .padding(10)
            List(shown, id: \.self) { family in
                Button {
                    model.write("font-family", family == FontRegistry.bundledFamily ? "" : family, item: "font-family")
                    done()
                } label: {
                    HStack {
                        Text(family).font(Font(SettingsFonts.font(family, 13)))
                        if family == FontRegistry.bundledFamily { Text("bundled").foregroundStyle(.secondary) }
                        Spacer()
                        if family == current {
                            LineIcons.view("checkmark", color: Color.accentColor, label: L10n.t("In use"))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 320, height: 380)
    }
}

enum SettingsFonts {
    static func font(_ family: String, _ size: CGFloat, bold: Bool = false, italic: Bool = false) -> NSFont {
        FontRegistry.registerBundledFonts()
        var font = NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        if bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return font
    }
}

/// The typography as a pane draws it (TerminalPreview): the terminal's own
/// renderer, so every setting under it shows here as it will in a pane.
struct FontPreview: View {
    let config: Config
    @ViewState private var width: CGFloat = 0
    @Environment(\.displayScale) private var scale

    var body: some View {
        let t = config.resolvedTheme
        let image = width > 0 ? TerminalPreview.shared.image(config: config, width: width, scale: scale) : nil
        ZStack(alignment: .topLeading) {
            if let image {
                Image(decorative: image, scale: scale).interpolation(.none)
            } else {
                Color.clear.frame(height: 72)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GeometryReader { geometry in
            Color.clear
                .onAppear { width = geometry.size.width.rounded(.down) }
                .onChange(of: geometry.size.width) { _, new in width = new.rounded(.down) }
        })
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(t.background)))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.t("Typography preview: regular, bold, and italic terminal text."))
    }
}

/// Rex's cursor preview (Terminal ▸ Cursor): the cursor as these settings
/// draw it — its shape, thickness and corners — after a line of text, in
/// the theme's colors.
struct CursorPreview: View {
    let config: Config

    var body: some View {
        let theme = config.resolvedTheme
        let thickness = max(1, CGFloat(config.cursorThickness))
        HStack(spacing: 2) {
            Text("~/libertty $ ls").font(Font(SettingsFonts.font(config.fontFamily, 13)))
                .foregroundStyle(Color(theme.foreground.nsColor))
            cursorView(Color(theme.cursor.nsColor), thickness: thickness)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(theme.background.nsColor)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.t("Cursor preview"))
    }

    @ViewBuilder private func cursorView(_ color: Color, thickness: CGFloat) -> some View {
        let cell = CGSize(width: 8, height: 17)
        let radius: CGFloat = config.cursorRounded ? min(cell.width, cell.height) * 0.22 : 0
        switch config.cursorStyle {
        case .block:
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(color).frame(width: cell.width, height: cell.height)
        case .bar:
            RoundedRectangle(cornerRadius: config.cursorRounded ? thickness / 2 : 0, style: .continuous)
                .fill(color).frame(width: min(thickness, cell.width), height: cell.height)
        case .underline:
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                RoundedRectangle(cornerRadius: config.cursorRounded ? thickness / 2 : 0, style: .continuous)
                    .fill(color).frame(width: cell.width, height: min(thickness, cell.height))
            }
            .frame(width: cell.width, height: cell.height)
        case .block_hollow:
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(color, lineWidth: min(thickness, min(cell.width, cell.height) / 2))
                .frame(width: cell.width, height: cell.height)
        }
    }
}

struct AgentRow: View {
    @ObservedObject var model: SettingsModel
    let item: SettingsItem

    var body: some View {
        Toggle(isOn: Binding(get: { model.agents == .installed },
                             set: { model.setAgents($0, in: SettingsWindowController.shared.window) })) {
            HStack(spacing: 8) {
                RowLabel(model: model, item: item)
                if model.agents == .busy || model.agents == .unknown { ProgressView().controlSize(.small) }
            }
        }
        .toggleStyle(.switch)
        .disabled(model.agents == .busy || model.agents == .unknown)
        .onAppear { if model.agents == .unknown { model.refreshAgents() } }
    }
}

struct ConfigFileRows: View {
    @ObservedObject var model: SettingsModel
    let item: SettingsItem

    var body: some View {
        LabeledContent {
            HStack {
                Button(L10n.t("Open Config File")) { AppDelegate.openConfigFile() }
                Button(L10n.t("Reload")) { ConfigStore.shared.reloadByRequest() }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                Text((ConfigStore.shared.url.path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        if !model.warnings.isEmpty {
            LabeledContent {
                Button(L10n.t("Show")) { ConfigurationErrorsController.shared.update(model.warnings) }
            } label: {
                Text(model.warnings.count == 1 ? L10n.t("1 problem in the config")
                     : L10n.t("%@ problems in the config").replacingOccurrences(of: "%@", with: "\(model.warnings.count)"))
                    .foregroundStyle(.orange)
            }
        }
    }
}

struct ThemeImportRow: View {
    @ObservedObject var model: SettingsModel
    let item: SettingsItem

    var body: some View {
        LabeledContent {
            Button(L10n.t("Import…")) {
                let panel = NSOpenPanel()
                panel.message = "Ghostty theme files, or iTerm2 color presets (.itermcolors)"
                panel.allowsMultipleSelection = true
                guard let window = SettingsWindowController.shared.window else { return }
                panel.beginSheetModal(for: window) { response in
                    guard response == .OK else { return }
                    MainActor.assumeIsolated { model.importThemes(panel.urls) }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                Text(L10n.t("Themes are copied to %@ and listed with your own.").replacingOccurrences(
                    of: "%@", with: (ConfigStore.directory.appendingPathComponent("themes").path as NSString).abbreviatingWithTildeInPath))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.themeStatus.isEmpty {
                    Text(model.themeStatus).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Shortcuts

/// A shortcut, and the button that records another (Rex's 160×24).
struct ShortcutRecorder: View {
    @ObservedObject var model: SettingsModel
    let id: String
    let title: String

    var body: some View {
        let recording = model.recording == id
        let shortcut = model.trigger(for: id)
        Button {
            if recording { model.stopRecording() } else { model.startRecording(id) }
        } label: {
            Text(recording ? L10n.t("Type Shortcut…") : shortcut.map(Self.spaced) ?? L10n.t("Record Shortcut"))
                .font(.system(size: 13, weight: shortcut == nil || recording ? .regular : .medium))
                .foregroundStyle(shortcut == nil && !recording ? .secondary : .primary)
                .frame(width: 160, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(shortcut == nil && !recording ? 0.04 : 0.1)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(recording ? Color.accentColor : .clear, lineWidth: 1.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(shortcut == nil ? "Click to record a shortcut." : "Click to record a different shortcut. Delete removes it.")
        .accessibilityLabel(shortcut == nil ? "Record a shortcut for \(title)" : "Change the shortcut for \(title)")
        .accessibilityValue(shortcut ?? "")
        .contextMenu {
            Button(L10n.t("Remove Shortcut")) { model.clearShortcut(id) }.disabled(shortcut == nil)
        }
    }

    /// `⌃⌘F` as Rex shows it: a hair of space after each modifier.
    static func spaced(_ text: String) -> String {
        var out = ""
        for ch in text {
            out.append(ch)
            if "⌃⌥⇧⌘".contains(ch) { out.append("\u{2009}") }
        }
        return out
    }
}

struct ShortcutsPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                LineIcons.view("magnifyingglass", color: .secondary).accessibilityHidden(true)
                TextField(L10n.t("Filter Shortcuts…"), text: $model.shortcutFilter)
                    .textFieldStyle(.plain)
                    .accessibilityLabel(L10n.t("Filter Shortcuts"))
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
            .padding(.horizontal, 20)
            .padding(.top, 10)
            Form {
                Section {
                } header: {
                    Text(L10n.t("A shortcut recorded here is written to the config file as a keybind line. Search for a key, such as cmd+k, to see what it does. Delete removes a shortcut; Esc stops recording."))
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 8)
                }
                ForEach(sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.items) { item in
                            SettingsRow(model: model, item: item)
                                .modifier(SearchHighlight(on: model.target == item.id))
                                .id(item.id)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    /// The page's sections, with only what the filter finds: by name, or by
    /// key (`cmd+k`, `⌘K`).
    private var sections: [(title: String, items: [SettingsItem])] {
        let query = model.shortcutFilter.trimmingCharacters(in: .whitespaces).lowercased()
        let asKey = Trigger(query)?.displayString
        var out: [(title: String, items: [SettingsItem])] = []
        for item in SettingsRegistry.items(on: .shortcuts) {
            if !query.isEmpty {
                let shown = model.trigger(for: item.id)
                let matches = item.title.lowercased().contains(query) || item.section.lowercased().contains(query)
                    || shown.map { $0.lowercased() == query || $0 == asKey } == true
                if !matches { continue }
            }
            if out.last?.title != item.section { out.append((item.section, [])) }
            out[out.count - 1].items.append(item)
        }
        return out
    }
}

// MARK: - Themes

struct ThemesPage: View {
    @ObservedObject var model: SettingsModel

    /// The page's sections under the theme cards: found by their controls,
    /// not their titles, which are in the interface's language.
    static var sectionsBelowCards: [(title: String, rows: [SettingsForm.Row])] {
        SettingsForm.sections(of: .themes).filter { !$0.rows.contains { ["themes-light", "themes-dark"].contains($0.id) } }
    }

    var body: some View {
        Form {
            ThemeModeSection(model: model, dark: false)
            ThemeModeSection(model: model, dark: true)
            ForEach(Self.sectionsBelowCards, id: \.title) { section in
                Section(section.title) {
                    ForEach(section.rows.flatMap(\.items)) { item in
                        SettingsRow(model: model, item: item)
                            .modifier(SearchHighlight(on: model.target == item.id))
                            .id(item.id)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.loadThemes() }
    }
}

/// Light Mode or Dark Mode: the themes for that appearance, by where they
/// come from; choosing one writes only that half of `theme`.
struct ThemeModeSection: View {
    @ObservedObject var model: SettingsModel
    let dark: Bool

    var body: some View {
        let selected = dark ? model.config.theme.dark : model.config.theme.light
        let id = dark ? "themes-dark" : "themes-light"
        Section {
            ForEach(model.themeGroups) { group in
                let choices = group.choices.filter { $0.theme.isDark == dark || $0.name.caseInsensitiveCompare(selected) == .orderedSame }
                if !choices.isEmpty {
                    ThemeGroupView(model: model, title: group.title, choices: choices, selected: selected, dark: dark)
                }
            }
            if model.themeGroups.isEmpty { ProgressView().frame(maxWidth: .infinity) }
            if let problem = model.problems[id] {
                Text(problem).font(.system(size: 11)).foregroundStyle(.red)
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                Text(dark ? "Dark Mode" : "Light Mode")
                    + Text(model.darkIsActive == dark ? " — Active" : "").foregroundColor(.secondary).fontWeight(.regular)
                Spacer()
                Button { ThemeEditor.shared.show(nil) } label: {
                    Label { Text(L10n.t("New")) } icon: { LineIcons.view("plus.circle") }
                }
                .buttonStyle(.borderless)
                .fontWeight(.regular)
                .accessibilityLabel(dark ? "New Dark Theme" : "New Light Theme")
            }
        }
        .id(id)
        .modifier(SearchHighlight(on: model.target == id))
    }
}

struct ThemeGroupView: View {
    @ObservedObject var model: SettingsModel
    let title: String
    let choices: [SettingsModel.ThemeChoice]
    let selected: String
    let dark: Bool
    @ViewState private var expanded = false
    @ViewState private var filter = ""

    /// Past this many, a collection is folded away and searched.
    static let foldAt = 24
    static let shownAtMost = 48

    var body: some View {
        if choices.count > Self.foldAt {
            let found = filter.isEmpty ? choices : choices.filter { $0.name.localizedCaseInsensitiveContains(filter) }
            // The theme in use first, so it's there to see.
            let ordered = found.filter { isSelected($0) } + found.filter { !isSelected($0) }
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Search \(choices.count) themes", text: $filter)
                        .textFieldStyle(.roundedBorder)
                    ThemeGrid(model: model, choices: Array(ordered.prefix(Self.shownAtMost)), selected: selected, dark: dark)
                    if found.count > Self.shownAtMost {
                        Text(L10n.t("%@ more: search to find them").replacingOccurrences(of: "%@", with: "\(found.count - Self.shownAtMost)"))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    } else if found.isEmpty {
                        Text(L10n.t("No theme is called that.")).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 6)
            } label: {
                HStack(spacing: 4) {
                    Text(title)
                    Text("· \(choices.count) themes").foregroundStyle(.secondary)
                    if let inUse = choices.first(where: isSelected) {
                        Text("· \(inUse.name) in use").foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                ThemeGrid(model: model, choices: choices, selected: selected, dark: dark)
            }
            .padding(.vertical, 2)
        }
    }

    private func isSelected(_ choice: SettingsModel.ThemeChoice) -> Bool {
        choice.name.caseInsensitiveCompare(selected) == .orderedSame
    }
}

struct ThemeGrid: View {
    @ObservedObject var model: SettingsModel
    let choices: [SettingsModel.ThemeChoice]
    let selected: String
    let dark: Bool

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 112, maximum: 112), spacing: 12, alignment: .top)],
                  alignment: .leading, spacing: 12) {
            ForEach(choices) { choice in
                ThemeCard(choice: choice, selected: choice.name.caseInsensitiveCompare(selected) == .orderedSame) {
                    model.chooseTheme(choice.name, dark: dark)
                }
            }
        }
    }
}

/// A theme as a little terminal in its colors (Rex's theme card): text, a
/// prompt's folder, the cursor, and its eight colors.
struct ThemeCard: View {
    let choice: SettingsModel.ThemeChoice
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ThemeSwatch(theme: choice.theme)
                    .frame(width: 106, height: 61)
                    .padding(3)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
                Text(choice.name)
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: 112, height: 88)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(choice.name)
        .accessibilityLabel("\(choice.name) theme")
        .accessibilityValue(selected ? "Selected" : "Not selected")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .probeAnchor("\(choice.name) theme", value: selected ? "Selected" : "Not selected")
    }
}

struct ThemeSwatch: View {
    let theme: Theme

    var body: some View {
        let t = theme
        let fg = Color(t.foreground)
        let blue = Color(t.ansi[4])
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(t.background))
            RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(fg.opacity(0.16), lineWidth: 1)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Text("Aa").font(.system(size: 17)).foregroundStyle(fg)
                    Spacer(minLength: 0)
                    Text("~/")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(blue)
                        .padding(.horizontal, 3)
                        .frame(height: 19)
                        .background(RoundedRectangle(cornerRadius: 3).fill(blue.opacity(0.2)))
                    RoundedRectangle(cornerRadius: 2).fill(Color(t.cursor)).frame(width: 7, height: 17)
                }
                HStack(spacing: -3) {
                    ForEach(0..<8, id: \.self) { i in
                        Circle()
                            .fill(Color(t.ansi[i]))
                            .frame(width: 12, height: 12)
                            .overlay(Circle().stroke(Color(t.background), lineWidth: 1))
                    }
                }
            }
            .padding(.horizontal, 9)
        }
    }
}

// MARK: - Notifications

struct ProgramStateIcon: View {
    let state: ProgramStatusStore.State
    var size: CGFloat = 26

    var body: some View {
        let (symbol, color): (String, RGB) = switch state {
        case .working: ("ellipsis", RGB(hex: 0x3b82f6))
        case .blocked: ("nosign", RGB(hex: 0xff9f0a))
        case .error: ("exclamationmark.triangle", RGB(hex: 0xff453a))
        case .done: ("checkmark", RGB(hex: 0x30d158))
        case .idle: ("moon.zzz", RGB(hex: 0x8e8e93))
        }
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(color).opacity(0.85), Color(color)], startPoint: .top, endPoint: .bottom))
            LineIcons.view(symbol, size: size * 0.6, color: .white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A program state on the Notifications page: what it does, and its page.
struct ProgramStateRow: View {
    @ObservedObject var model: SettingsModel
    let state: ProgramStatusStore.State

    var body: some View {
        let summary = model.summary(of: state)
        Button {
            model.go(.programState(state))
        } label: {
            HStack(spacing: 10) {
                ProgramStateIcon(state: state)
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.title)
                    Text(summary).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                LineIcons.view("chevron.right", size: 13, color: Color.secondary.opacity(0.5)).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(state.title), \(summary)")
        .help(L10n.t("Opens %@ settings").replacingOccurrences(of: "%@", with: state.title))
    }
}

/// One program state's own page: each way it may get your attention.
struct ProgramStatePage: View {
    @ObservedObject var model: SettingsModel
    let state: ProgramStatusStore.State

    var body: some View {
        let id = "program-state:\(state.name)"
        Form {
            Section {
                toggle("Show activity in tabs", "program-status-indicator", help: "The tab's mark, and the window's subtitle.")
                toggle("Show system notifications", "program-status-notify",
                       help: "While you're elsewhere (with Terminal notifications on); the pane's edge lights up too.")
                toggle("Badge Dock icon", "program-status-dock-badge", help: "Counted in the badge on Libertty's Dock icon.")
                Toggle(isOn: Binding(get: { model.sound(for: state) != nil }, set: { model.setSound(state, $0 ? "" : nil) })) {
                    Text(L10n.t("Play a sound"))
                    Text(L10n.t("As it begins, while you're elsewhere.")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .toggleStyle(.switch)
                if let sound = model.sound(for: state) {
                    Picker(L10n.t("Sound"), selection: Binding(get: { sound }, set: { model.setSound(state, $0) })) {
                        Text(L10n.t("The alert sound")).tag("")
                        ForEach(SettingsModel.sounds, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
                if let problem = model.problems[id] {
                    Text(problem).font(.system(size: 11)).foregroundStyle(.red)
                }
            } header: {
                HStack(spacing: 10) {
                    ProgramStateIcon(state: state, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.title)
                        Text(description).font(.system(size: 12, weight: .regular)).foregroundStyle(.secondary)
                    }
                }
                .padding(.bottom, 4)
            }
        }
        .formStyle(.grouped)
    }

    private var description: String {
        switch state {
        case .working: L10n.t("A program or agent is busy.")
        case .blocked: L10n.t("It waits for you: an approval, a question, a sign-in.")
        case .error: L10n.t("It failed.")
        case .done: L10n.t("It finished.")
        case .idle: L10n.t("It's idle.")
        }
    }

    private func toggle(_ title: String, _ key: String, help: String) -> some View {
        Toggle(isOn: Binding(get: { model.states(key).contains(state) }, set: { model.setState(state, in: key, $0) })) {
            Text(L10n.t(title))
            Text(L10n.t(help)).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .toggleStyle(.switch)
        .disabled(model.locked[key] != nil)
    }
}

// MARK: - Remote Hosts

struct RemoteHostsPage: View {
    @ObservedObject var model: SettingsModel
    @ViewState private var hosts: [String] = []
    /// Bumped as hosts connect and fail, so their rows say so.
    @ViewState private var tick = 0
    @ViewState private var adding = ""
    /// The ports the hosts carry right now (PortForwarder).
    @ViewState private var forwards: [PortForward] = []
    /// Those closed a moment ago, each with its Undo (ForwardClosing).
    @ViewState private var closedForwards: [PortForward] = []
    /// What the forwards list shows (Rex's Filter forwards).
    @ViewState private var forwardFilter = ""

    var body: some View {
        Form {
            Section {
                if hosts.isEmpty {
                    VStack(spacing: 8) {
                        LineIcons.view("globe", size: 51, color: .secondary)
                            .accessibilityHidden(true)
                        Text(L10n.t("No Remote Hosts")).font(.system(size: 15, weight: .semibold))
                        Text(L10n.t("Connect to a host over ssh: its sessions run there, and keep running when the connection drops."))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: 320)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
                } else {
                    ForEach(hosts, id: \.self) { host in
                        HostRow(destination: host, tick: tick)
                    }
                    .onMove { offsets, to in
                        SavedHosts.move(fromOffsets: offsets, toOffset: to)
                        hosts = SavedHosts.all
                    }
                }
                HStack {
                    TextField(text: $adding, prompt: Text(L10n.t("devbox, user@server, or a Host from ~/.ssh/config"))) {
                        Text(L10n.t("Add a Host"))
                    }
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                    Button(L10n.t("Add"), action: add).disabled(!SavedHosts.isValid(adding.trimmingCharacters(in: .whitespaces)))
                }
            } header: {
                if !hosts.isEmpty { Text(L10n.t("Your Hosts")) }
            } footer: {
                HStack {
                    if !hosts.isEmpty {
                        Text(L10n.t("Drag to reorder. Connect opens a window whose sessions run there."))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Spacer()
                    Button(L10n.t("Connect to Host…")) { ConnectPanel.shared.show() }
                }
            }
            if !forwards.isEmpty || !closedForwards.isEmpty {
                Section {
                    if !forwards.isEmpty {
                        TextField(text: $forwardFilter, prompt: Text(L10n.t("Filter forwards"))) {
                            Text(L10n.t("Filter forwards"))
                        }
                        .textFieldStyle(.roundedBorder)
                    }
                    ForEach(matchingForwards, id: \.id) { forward in
                        ForwardRow(forward: forward)
                    }
                    ForEach(matchingClosedForwards, id: \.id) { forward in
                        ClosedForwardRow(forward: forward)
                    }
                    if !forwards.isEmpty, matchingForwards.isEmpty, matchingClosedForwards.isEmpty {
                        Text(L10n.t("No matching port forwards"))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 8)
                    }
                } header: {
                    HStack {
                        Text(L10n.t("Forwarded Ports"))
                        Spacer()
                        if !forwards.isEmpty {
                            Button(L10n.t("Close All Port Forwards")) {
                                ForwardClosing.closeAll(forwards, window: SettingsWindowController.shared.window)
                            }
                            .controlSize(.small)
                        }
                    }
                } footer: {
                    Text(L10n.t("A localhost link in a host's pane carries its port over by itself and opens here. Forward Port in the command palette adds one by hand; a host's forwards close with its last window."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Section(L10n.t("Keys")) {
                ForEach(SettingsRegistry.items(on: .remoteHosts).filter { Self.agentItems.contains($0.id) }) { item in
                    SSHAgentRow(model: model, item: item)
                        .modifier(SearchHighlight(on: model.target == item.id))
                }
            }
            Section(L10n.t("Proxy")) {
                ForEach(SettingsRegistry.items(on: .remoteHosts).filter { Self.proxyItems.contains($0.id) }) { item in
                    SettingsRow(model: model, item: item)
                        .modifier(SearchHighlight(on: model.target == item.id))
                }
            }
            Section(L10n.t("ssh in a Pane")) {
                ForEach(SettingsRegistry.items(on: .remoteHosts)
                    .filter { $0.key != nil && !Self.agentItems.contains($0.id) && !Self.proxyItems.contains($0.id) }) { item in
                    SettingsRow(model: model, item: item)
                        .modifier(SearchHighlight(on: model.target == item.id))
                }
                let known = TerminfoCLI.known()
                LabeledContent(L10n.t("Hosts with Libertty's terminfo")) {
                    HStack {
                        Text(known.isEmpty ? L10n.t("None yet") : known.joined(separator: ", "))
                            .foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                        if !known.isEmpty {
                            Button(L10n.t("Forget")) {
                                _ = TerminfoCLI.run(["forget", "--all"])
                                tick += 1
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            hosts = SavedHosts.all
            forwards = PortForwarder.shared.all
            closedForwards = ForwardClosing.undoable
        }
        .onReceive(NotificationCenter.default.publisher(for: SavedHosts.changed)) { _ in hosts = SavedHosts.all }
        .onReceive(NotificationCenter.default.publisher(for: RemoteHost.statusChanged)) { _ in tick += 1 }
        .onReceive(NotificationCenter.default.publisher(for: PortForwarder.changed)) { _ in
            forwards = PortForwarder.shared.all
            closedForwards = ForwardClosing.undoable
        }
    }

    private var forwardQuery: String { forwardFilter.trimmingCharacters(in: .whitespaces).lowercased() }

    private func matches(_ forward: PortForward) -> Bool {
        let q = forwardQuery
        guard !q.isEmpty else { return true }
        return forward.title.lowercased().contains(q) || forward.localizedSummary.lowercased().contains(q)
            || forward.destination.lowercased().contains(q)
    }
    private var matchingForwards: [PortForward] { forwards.filter(matches) }
    private var matchingClosedForwards: [PortForward] { closedForwards.filter(matches) }

    /// Drawn by SSHAgentRow rather than the generic row, under Keys.
    static let agentItems: Set<String> = ["ssh-agent", "ssh-agent-socket"]
    /// Libertty's own ssh connections' proxy, under Proxy.
    static let proxyItems: Set<String> = ["ssh-proxy"]

    private func add() {
        let host = adding.trimmingCharacters(in: .whitespaces)
        guard SavedHosts.add(host) else { return }
        adding = ""
        hosts = SavedHosts.all
    }
}

/// The agent ssh asks for keys, and what it answers. The picker offers only
/// the agents really on this Mac (their socket is there) plus Custom…, since
/// picking one that isn't installed only makes a login fail; whatever the
/// config holds is always offered, so a choice never disappears silently.
/// The socket field shows up for Custom… alone.
private struct SSHAgentRow: View {
    @ObservedObject var model: SettingsModel
    let item: SettingsItem
    @ViewState private var standing: SSHAgentStanding?
    @ViewState private var looked = ""
    @ViewState private var checking = false

    var body: some View {
        if item.id == "ssh-agent" {
            VStack(alignment: .leading, spacing: 4) {
                picker
                status
            }
            .onAppear(perform: look)
            // Asked again when the choice itself changes, not on every edit
            // elsewhere in Settings.
            .onChange(of: setting) { look() }
        } else if model.current("ssh-agent") == "custom" {
            SettingsRow(model: model, item: item)
        }
    }

    private var picker: some View {
        let raw = model.current("ssh-agent")
        // The config's own word for it may be another name for an agent the
        // picker lists (onepassword, gnupg, default), or a socket's path.
        let known = SSHAgent(token: raw).map(\.token)
        let chosen = raw.lowercased() == "custom" ? "custom"
            : item.options.contains(where: { $0.value == known }) ? known ?? raw : raw
        var offered = item.options.filter { option in
            option.value == chosen || option.value == "system" || option.value == "custom"
                || SSHAgent(token: option.value)?.isAvailable == true
        }
        // A path written in the config: offered as itself, so it shows and
        // stays until something else is picked.
        if !offered.contains(where: { $0.value == chosen }) {
            offered.append(SettingsOption(label: chosen, value: chosen))
        }
        return Picker(selection: Binding(get: { chosen }, set: { model.write("ssh-agent", $0, item: item.id) })) {
            ForEach(offered, id: \.value) { option in Text(option.label).tag(option.value) }
        } label: {
            RowLabel(model: model, item: item)
        }
        .pickerStyle(.menu)
    }

    /// Whether the agent answers, and how many keys it holds. Asking runs
    /// ssh-add, so it happens off the main thread.
    @ViewBuilder private var status: some View {
        Text(checking && standing == nil ? L10n.t("Checking…") : Self.words(standing))
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(Self.words(standing))
    }

    static func words(_ standing: SSHAgentStanding?) -> String {
        guard let standing else { return "" }
        switch standing.answer {
        case .keys(let n):
            return n == 1 ? SSHRecovery.fill(L10n.t("%@ holds one key."), standing.name)
                : SSHRecovery.fill(L10n.t("%@ holds %@ keys."), standing.name, String(n))
        case .noKeys:
            return SSHRecovery.fill(L10n.t("%@ holds no key. ssh still offers the key files in your ssh configuration."),
                                    standing.name)
        case .notRunning:
            return SSHRecovery.fill(L10n.t("%@ isn't answering. Open the app that keeps your keys, then check again."),
                                    standing.name)
        case .notASocket:
            return L10n.t("That path isn't an agent's socket.")
        case .noAgent:
            return L10n.t("Your ssh configuration asks for no agent.")
        }
    }

    /// The choice as the config holds it: what a look is about.
    private var setting: String {
        model.current("ssh-agent") + "\u{0}" + model.current("ssh-agent-socket")
    }

    /// Ask the agent the setting names. A change while one is asked is
    /// asked again once that answer comes, and the older answer isn't shown.
    private func look() {
        guard !checking, setting != looked else { return }
        let asked = setting
        looked = asked
        checking = true
        let agent = SSHAgent.chosen(setting: model.current("ssh-agent"), socket: model.current("ssh-agent-socket"))
        DispatchQueue.global(qos: .userInitiated).async {
            // No host to resolve here: this is the agent the setting names,
            // which is what the picker is about. A host whose ~/.ssh/config
            // names another one is said so when its login fails.
            let answer = SSHAgent.standing(setting: agent, configured: nil,
                                           defaultSocket: ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"],
                                           ask: SSHAgent.ask)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    checking = false
                    guard setting == asked else { return look() }
                    standing = answer
                }
            }
        }
    }
}

/// One forwarded port: which way it goes, between what, and Close to take
/// it back from the host's ssh connection (Undo brings it back a moment).
private struct ForwardRow: View {
    let forward: PortForward

    var body: some View {
        LabeledContent {
            Button(L10n.t("Close")) {
                // ssh is asked off the main thread; the list follows the
                // notification the forwarder posts when it's gone.
                ForwardClosing.close(forward, window: SettingsWindowController.shared.window)
            }
        } label: {
            ForwardLabel(forward: forward, status: forward.localizedSummary, closed: false)
        }
    }
}

/// A forward closed a moment ago, while Undo can still ask for it again.
private struct ClosedForwardRow: View {
    let forward: PortForward

    var body: some View {
        LabeledContent {
            Button(L10n.t("Undo")) { ForwardClosing.undo(forward.id) }
        } label: {
            ForwardLabel(forward: forward, status: L10n.t("Closed") + " · " + forward.localizedSummary, closed: true)
        }
    }
}

private struct ForwardLabel: View {
    let forward: PortForward
    let status: String
    let closed: Bool

    var body: some View {
        HStack(spacing: 8) {
            LineIcons.view(forward.direction == .open ? "arrow.left.arrow.right" : "arrow.up.arrow.down", color: .secondary)
                .frame(width: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(forward.title).foregroundStyle(closed ? .secondary : .primary)
                Text(status).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One host: how it is (connecting, connected, what went wrong), and what
/// can be done (connect, check, retry, remove).
private struct HostRow: View {
    let destination: String
    let tick: Int

    var body: some View {
        let host = RemoteHost.named(destination)
        let (symbol, status) = Self.status(host)
        LabeledContent {
            HStack(spacing: 6) {
                if host.needsUser {
                    Button(L10n.t("Fix…")) { fix(host) }
                }
                Button(L10n.t("Connect")) { ConnectPanel.shared.show(destination: destination) }
                Menu {
                    Button(L10n.t("Check Connection")) { check(host) }
                    Divider()
                    Button(L10n.t("Remove")) { SavedHosts.remove(destination) }
                } label: {
                    LineIcons.view("ellipsis")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel(L10n.t("More for %@").replacingOccurrences(of: "%@", with: destination))
            }
        } label: {
            HStack(spacing: 8) {
                LineIcons.view(symbol, color: .secondary).frame(width: 16).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(destination)
                    Text(status).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .accessibilityElement(children: .combine)
        }
        .id("\(destination)-\(tick)")
    }

    static func status(_ host: RemoteHost) -> (symbol: String, text: String) {
        if host.isConnecting { return ("arrow.triangle.2.circlepath", L10n.t("Connecting…")) }
        if let error = host.lastError {
            let why = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            let first = why.split(separator: "\n").last.map(String.init) ?? why
            return (host.needsUser ? "exclamationmark.triangle" : "wifi.slash", first)
        }
        if let info = host.info { return ("checkmark.circle", L10n.t("Connected") + " · " + info.os + " " + info.arch) }
        return ("circle", L10n.t("Not connected"))
    }

    private func check(_ host: RemoteHost) {
        host.retry()
        DispatchQueue.global(qos: .userInitiated).async { _ = try? host.prepare() }
    }

    private func fix(_ host: RemoteHost) {
        let errors = host.lastSSHErrors
        SSHRecovery.diagnose(errors, destination: destination) { problem in
            guard let problem else { return check(host) }
            SSHRecovery.offer(problem, destination: destination, errors: errors, in: NSApp.keyWindow) { check(host) }
        }
    }
}

// MARK: - For the UI probe

/// Where a control drawn by SwiftUI alone is, named as VoiceOver names it,
/// with its value (a probe can't reach SwiftUI's own accessibility in its
/// process): `settings:press:LABEL` clicks it there, `expect-settings`
/// reads its value. An empty view the control's size that no click hits;
/// only in builds with the probes.
struct ProbeAnchor: NSViewRepresentable {
    let label: String
    let value: String

    final class AnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView {
        let view = AnchorView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        view.identifier = NSUserInterfaceItemIdentifier("probe-anchor")
        view.setAccessibilityLabel(label)
        view.setAccessibilityValue(value)
    }
}

extension View {
    @ViewBuilder func probeAnchor(_ label: String, value: String = "") -> some View {
        #if LIBERTTY_PROBES
        background(ProbeAnchor(label: label, value: value))
        #else
        self
        #endif
    }
}
