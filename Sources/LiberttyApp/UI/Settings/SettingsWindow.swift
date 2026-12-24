import AppKit
import SwiftUI

/// Libertty ▸ Settings… (⌘,, `open_settings`): Rex's Settings window. A list
/// of pages with a search field on the left, back and forward and the page's
/// name above, the page's settings in a grouped form; every change goes to
/// the config file as one line (see `SettingsModel`). The file stays the
/// truth: Libertty ▸ Open Config File opens it.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private init() {
        // Keep the three most used groups together when the display has room.
        let available = (NSScreen.main?.visibleFrame.height ?? 750) - 30
        let size = NSSize(width: 810, height: min(720, max(420, available)))
        let window = SettingsNSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: true)
        window.title = "Settings"
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenNone)
        window.contentMinSize = NSSize(width: 740, height: 420)
        super.init(window: window)
        window.delegate = self
        let host = NSHostingView(rootView: SettingsView(model: .shared))
        // The page's toolbar (back, forward, its name) is the window's.
        host.sceneBridgingOptions = [.toolbars]
        window.contentView = host
        window.setContentSize(size)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The window while it's open (the UI probe's shots).
    var openWindow: NSWindow? { window?.isVisible == true ? window : nil }

    /// Show it, on `page` when given.
    func show(_ page: SettingsPage? = nil) {
        let model = SettingsModel.shared
        if let page { model.go(.page(page)) }
        if model.location.page == .liberttyd || window?.isVisible != true { model.refreshDaemon() }
        guard let window else { return }
        // A probe's: off every screen, as its windows are.
        if Probe.running {
            window.alphaValue = 0
            window.orderFrontRegardless()
            window.setFrameOrigin(NSPoint(x: -20000, y: -25000))
            window.makeKey()
            window.alphaValue = 1
            return
        }
        Probe.activateApp()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        SettingsModel.shared.stopRecording()
    }
}

/// ⌘W closes it: File ▸ Close is a terminal's (it closes a pane), so the menu leaves it be here.
final class SettingsNSWindow: NSWindow {
    // The sidebar's native search field can consume Return without sending
    // SwiftUI's search submission. Leave Return to the input method while
    // composing, and to the normal responder chain in every other field.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           let editor = firstResponder as? NSTextView, editor.delegate is NSSearchField,
           !editor.hasMarkedText(), !SettingsModel.shared.query.isEmpty {
            SettingsModel.shared.jumpToFirstResult()
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch event.charactersIgnoringModifiers {
            case "w": performClose(nil)
            case "[": SettingsModel.shared.goBack()
            case "]": SettingsModel.shared.goForward()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - The window's content

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        // In the theme's colors, as Rex's Settings are: the page on its canvas,
        // the list on its background.
        let theme = model.config.resolvedTheme(dark: model.darkIsActive)
        let surfaces = theme.surfaces
        NavigationSplitView {
            SettingsSidebar(model: model)
                .scrollContentBackground(.hidden)
                .background(Color(theme.background))
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(215)
        } detail: {
            SettingsDetail(model: model)
                .clipped()
                .scrollContentBackground(.hidden)
                .background(Color(surfaces.canvas))
                .toolbarBackground(Color(surfaces.canvas), for: .windowToolbar)
                .toolbarBackground(.visible, for: .windowToolbar)
                .toolbar {
                    ToolbarItemGroup(placement: .navigation) {
                        Button(L10n.t("Back"), systemImage: "chevron.left", action: model.goBack)
                            .disabled(!model.canGoBack)
                            .help(L10n.t("Go to the previous Settings page"))
                            .accessibilityLabel(L10n.t("Back"))
                        Button(L10n.t("Forward"), systemImage: "chevron.right", action: model.goForward)
                            .disabled(!model.canGoForward)
                            .help(L10n.t("Go to the next Settings page"))
                            .accessibilityLabel(L10n.t("Forward"))
                    }
                    if #available(macOS 26, *) {
                        ToolbarItem(placement: .navigation) { heading }
                            .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .navigation) { heading }
                    }
                }
        }
        .searchable(text: $model.query, placement: .sidebar, prompt: Text(L10n.t("Search Settings")))
        .onSubmit(of: .search) { model.jumpToFirstResult() }
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .tint(model.config.accent(with: theme).map { Color($0) })
        .frame(minWidth: 740, minHeight: 420)
    }

    /// A direct way back to the parent, even when Search skipped it.
    private var heading: some View {
        HStack(spacing: 7) {
            if let parent = model.location.parent {
                Button(parent.title) { model.go(.page(parent)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            Text(model.title)
                .font(.system(size: 15, weight: .semibold))
                .accessibilityLabel(L10n.t("Settings page"))
                .accessibilityValue(model.title)
        }
        .lineLimit(1)
        .fixedSize()
    }
}

/// The pages, in groups with a gap between; while searching, what matches.
struct SettingsSidebar: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        List(selection: selection) {
            if model.query.isEmpty {
                ForEach(SettingsPage.sidebarGroups, id: \.self) { group in
                    Section {
                        ForEach(group) { page in
                            SidebarPageRow(page: page, daemon: model.daemon).tag("page:" + page.id)
                                .probeAnchor(page.title, value: model.location.sidebarPage == page ? "Selected" : "")
                        }
                    }
                }
            } else {
                let results = model.results
                if results.isEmpty {
                    Text(L10n.t("No Results")).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
                ForEach(results) { item in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).lineLimit(1)
                        Text(item.section.isEmpty ? item.page.path : "\(item.page.path) › \(item.section)")
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .padding(.vertical, 2)
                    .tag("item:" + item.id)
                }
            }
        }
        .listStyle(.sidebar)
    }

    private var selection: Binding<String?> {
        Binding {
            if model.query.isEmpty { return "page:" + model.location.sidebarPage.id }
            return model.target.map { "item:" + $0 }
        } set: { tag in
            guard let tag else { return }
            if tag.hasPrefix("page:"), let page = SettingsPage(rawValue: String(tag.dropFirst(5))) {
                model.go(.page(page))
            } else if tag.hasPrefix("item:"), let item = SettingsRegistry.item(String(tag.dropFirst(5))) {
                model.jump(to: item)
            }
        }
    }
}

struct SidebarPageRow: View {
    let page: SettingsPage
    let daemon: SettingsModel.DaemonStatus

    var body: some View {
        if page == .liberttyd {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(page.title).font(.system(size: 13, weight: .medium))
                    Text(daemonSummary).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3)
            .accessibilityElement(children: .combine)
        } else {
            HStack(spacing: 9) {
                SettingsIcon(page: page)
                Text(page.title).font(.system(size: 13))
            }
            .frame(height: 24)
        }
    }

    private var daemonSummary: String {
        switch daemon {
        case .unknown: " "
        case .notPersisting: L10n.t("Off")
        case .running: L10n.t("Running")
        case .stopped: L10n.t("Not running")
        }
    }
}

/// A page's icon: the line icon for its symbol (`LineIcons`).
struct SettingsIcon: View {
    let page: SettingsPage
    var size: CGFloat = 22

    var body: some View {
        LineIcons.view(page.symbol, size: size)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The page in front.
struct SettingsDetail: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Group {
            switch model.location {
            case .page(.themes): ThemesPage(model: model)
            case .page(.shortcuts): ShortcutsPage(model: model)
            case .page(.remoteHosts): RemoteHostsPage(model: model)
            case .programState(let state): ProgramStatePage(model: model, state: state)
            case .page(let page): SettingsForm(model: model, page: page)
            }
        }
        // Each page from its top, as a page of its own.
        .id(model.location)
    }
}

extension Color {
    init(_ rgb: RGB) { self.init(nsColor: rgb.nsColor) }
}
