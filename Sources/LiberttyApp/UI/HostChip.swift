import AppKit
import LiberttyCore

/// The toolbar's host chip (Rex): the machine this window's sessions run
/// on, and under it the chip, memory, macOS and liberttyd. On a remote
/// window it names the host instead (GoRex's take).
final class HostChip {
    private let button: NSButton
    private let popover = NSPopover()
    private var host: RemoteHost?
    private var linkUp = true
    /// The session server's answer for this machine, once known.
    private var server: String?
    /// One question at a time: a host that's down can hold a dial open for
    /// a long while, and every click would otherwise park one more thread.
    private var asking = false
    private weak var shown: InfoViewController?

    var view: NSView { button }

    init() {
        let chip = HostChipButton(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        button = chip
        chip.bezelStyle = .texturedRounded
        chip.imagePosition = .imageLeading
        chip.font = Typeface.ui(11, .medium)
        chip.target = self
        chip.action = #selector(showInfo(_:))
        chip.toolTip = "This Mac"
        popover.behavior = .transient
        refresh(host: nil, linkUp: true)
        chip.menuBuilder = { [weak self] in self?.connectionMenu() ?? NSMenu() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Which machine the window runs on: this Mac (nil) or a host.
    func refresh(host: RemoteHost?, linkUp: Bool) {
        if host?.destination != self.host?.destination { server = nil }  // another machine's
        self.host = host
        self.linkUp = linkUp
        if let host {
            button.title = host.destination
            button.image = LineIcons.image("server.rack")
            button.toolTip = "Sessions on \(host.destination)"
        } else {
            button.title = HostChip.computerName
            button.image = LineIcons.image("cpu")
            button.toolTip = "This Mac"
        }
        button.sizeToFit()
        // Said as what it is, with the link's state (its icon's look says neither).
        button.setAccessibleLabel((host.map { L10n.t("Host") + " " + $0.destination } ?? L10n.t("This Mac") + ", " + button.title)
                                  + (linkUp ? "" : ", " + L10n.t("Not connected")))
        // An open popover follows the link coming back (or going).
        shown?.show(linkUp: linkUp)
    }

    @objc private func showInfo(_ sender: Any?) { showAbout() }

    /// About This Connection: the chip's popover, the machine's facts and
    /// its session server.
    private func showAbout() {
        let info = InfoViewController(host: host, linkUp: linkUp, server: server)
        info.onShowOtherHosts = { [weak self] in
            self?.popover.performClose(nil)
            MainActor.assumeIsolated { ConnectPanel.shared.show() }
        }
        shown = info
        popover.contentViewController = info
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        askServer()
    }

    /// The chip's right-click menu: Rex's About This Connection, and for a
    /// host's window Show Other Remote Hosts.
    private func connectionMenu() -> NSMenu {
        let menu = NSMenu()
        let about = menu.addItem(withTitle: L10n.t("About This Connection"), action: #selector(showInfo(_:)), keyEquivalent: "")
        about.target = self
        if host != nil {
            let other = menu.addItem(withTitle: L10n.t("Show Other Remote Hosts"), action: #selector(showOtherHosts(_:)), keyEquivalent: "")
            other.target = self
        }
        return menu
    }

    @objc private func showOtherHosts(_ sender: Any?) { MainActor.assumeIsolated { ConnectPanel.shared.show() } }

    /// Who serves the sessions: liberttyd's protocol and build, on the
    /// machine the window runs on. Asked off the main thread.
    private func askServer() {
        guard !asking else { return }
        asking = true
        let destination = host?.destination
        let address = host?.address ?? .local
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let hello = DaemonClient.hello(timeout: 4, address: address)
            let text = hello.map { "liberttyd · protocol \($0.version) · build \($0.build.isEmpty ? "?" : $0.build)" }
                ?? (destination == nil ? "liberttyd isn't running" : "unreachable")
            DispatchQueue.main.async {
                guard let self else { return }
                self.asking = false
                // The window may have moved to another machine meanwhile.
                guard self.host?.destination == destination else { return }
                self.server = text
                self.shown?.show(server: text)
            }
        }
    }

    // MARK: What this Mac is

    private static func sysctl(_ name: String) -> String {
        var size = 0
        sysctlbyname(name, nil, &size, nil, 0)
        guard size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "" }
        return String(cString: buffer)
    }

    /// This Mac's name as the chip says it, asked of the system at most
    /// once a minute: the chip is refreshed with every title change.
    static var computerName: String {
        let now = Date()
        if let (name, at) = computerNameCache, now.timeIntervalSince(at) < 60 { return name }
        let name = currentComputerName()
        computerNameCache = (name, now)
        return name
    }
    nonisolated(unsafe) private static var computerNameCache: (String, Date)?

    /// The name the user gave this Mac ("…'s MacBook Pro"), without the owner.
    private static func currentComputerName() -> String {
        guard let name = Host.current().localizedName, !name.isEmpty else { return "This Mac" }
        // "Prince 的 MacBook Pro" → "MacBook Pro".
        for separator in ["的", "'s ", "’s "] {
            if let range = name.range(of: separator), range.upperBound < name.endIndex {
                return String(name[range.upperBound...])
            }
        }
        return name
    }

    static var model: String { sysctl("hw.model") }
    static var chip: String { sysctl("machdep.cpu.brand_string") }
    static var memory: String {
        var size = 0
        sysctlbyname("hw.memsize", nil, &size, nil, 0)
        var bytes = UInt64(0)
        guard size == MemoryLayout<UInt64>.size, sysctlbyname("hw.memsize", &bytes, &size, nil, 0) == 0 else { return "" }
        return bytes >= (1 << 30) ? "\(bytes >> 30) GB" : "\(bytes >> 20) MB"
    }
    static var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion)\(v.patchVersion > 0 ? ".\(v.patchVersion)" : "")"
    }

    /// The chip, memory and OS of this Mac, as rows for the popover.
    static var thisMacRows: [(String, String)] {[
        ("Model", model),
        ("Chip", chip),
        ("Memory", memory),
        ("System", systemVersion),
    ]}
}

/// The chip's right-click menu (NSView asks it when the chip is right-clicked).
private final class HostChipButton: NSButton {
    var menuBuilder: (() -> NSMenu)?

    override func menu(for event: NSEvent) -> NSMenu? { menuBuilder?() ?? super.menu(for: event) }
}

/// The chip's popover: the machine's facts, and its session server.
private final class InfoViewController: NSViewController {
    var onShowOtherHosts: (() -> Void)?
    private let host: RemoteHost?
    private var linkUp: Bool
    private var server: String?
    private weak var linkLabel: NSTextField?
    private weak var serverLabel: NSTextField?

    init(host: RemoteHost?, linkUp: Bool, server: String?) {
        self.host = host
        self.linkUp = linkUp
        self.server = server
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)

        let title = NSTextField(labelWithString: host?.destination ?? Host.current().localizedName ?? "This Mac")
        title.font = Typeface.ui(13, .semibold)
        stack.addArrangedSubview(title)

        if host != nil {
            let link = NSTextField(labelWithString: "")
            link.font = Typeface.ui(11)
            stack.addArrangedSubview(link)
            linkLabel = link
        } else {
            for (label, value) in HostChip.thisMacRows where !value.isEmpty {
                stack.addArrangedSubview(Self.row(label, value))
            }
        }
        let server = Self.row("Session server", self.server ?? "…")
        stack.addArrangedSubview(server)
        serverLabel = server

        if host != nil {
            let other = NSButton(title: L10n.t("Show Other Remote Hosts"), target: self, action: #selector(showOtherHosts(_:)))
            other.bezelStyle = .rounded
            stack.addArrangedSubview(other)
        }

        view = stack
        show(linkUp: linkUp)
    }

    @objc private func showOtherHosts(_ sender: Any?) { onShowOtherHosts?() }

    func show(linkUp: Bool) {
        self.linkUp = linkUp
        guard let host, let linkLabel else { return }
        linkLabel.stringValue = linkUp ? "Connected · sessions in \(host.destination)'s liberttyd" : "Reconnecting…"
        linkLabel.textColor = linkUp ? .secondaryLabelColor : .systemOrange
    }

    func show(server: String) {
        self.server = server
        serverLabel?.attributedStringValue = Self.row("Session server", server).attributedStringValue
    }

    private static func row(_ label: String, _ value: String) -> NSTextField {
        let text = NSTextField(labelWithString: "")
        text.font = Typeface.ui(11)
        text.textColor = .secondaryLabelColor
        let bold = NSMutableAttributedString(string: label + "  ",
                                             attributes: [.font: Typeface.ui(11, .medium)])
        bold.append(NSAttributedString(string: value, attributes: [:]))
        text.attributedStringValue = bold
        return text
    }
}
