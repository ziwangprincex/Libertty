import AppKit
import CoreImage

/// Libertty ▸ Web Access…: turn it on, and the link (with a QR code for a
/// phone) that opens this Mac's panes in a browser; pair a device with a
/// code of its own, and see which devices are paired.
@MainActor
final class WebAccessPanel: NSObject {
    static let shared = WebAccessPanel()

    private var panel: NSPanel?
    private let mode = NSPopUpButton()
    private let link = NSTextField(labelWithString: "")
    private let qr = NSImageView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let input = NSButton(checkboxWithTitle: "Allow typing from the browser", target: nil, action: nil)
    private var observer: NSObjectProtocol?

    // Pairing: a code for one device, good once and for two minutes.
    private let pairButton = NSButton(title: "Pair a Device…", target: nil, action: nil)
    private let pairBox = NSStackView()
    private let pairCode = NSTextField(labelWithString: "")
    private let pairLink = NSTextField(labelWithString: "")
    private let pairQR = NSImageView()
    private let pairTime = NSTextField(wrappingLabelWithString: "")
    private let pairNote = NSTextField(wrappingLabelWithString: "")
    private var pairTimer: Timer?

    // The devices paired, each with a Revoke of its own.
    private let devicesTitle = NSTextField(labelWithString: "")
    private let devicesBox = NSStackView()

    @objc func show(_ sender: Any?) {
        let panel = self.panel ?? makePanel()
        refresh()
        if !panel.isVisible { panel.center() }
        Probe.activateApp()
        panel.makeKeyAndOrderFront(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 720),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "Web Access"
        panel.isReleasedWhenClosed = false

        mode.addItems(withTitles: ["Off", "This Mac only", "This Mac and the local network", "My tailnet (Tailscale, HTTPS)"])
        mode.target = self
        mode.action = #selector(modeChanged(_:))
        mode.setAccessibleLabel(L10n.t("Web Access"))
        qr.setAccessibleLabel(L10n.t("QR code of the link"))
        link.isSelectable = true
        link.lineBreakMode = .byTruncatingMiddle
        link.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        qr.imageScaling = .scaleProportionallyUpOrDown
        qr.wantsLayer = true
        qr.layer?.magnificationFilter = .nearest
        status.font = Typeface.ui(11)
        status.textColor = .secondaryLabelColor
        input.target = self
        input.action = #selector(inputChanged(_:))
        let copy = NSButton(title: "Copy Link", target: self, action: #selector(copyLink(_:)))
        let reset = NSButton(title: "New Link", target: self, action: #selector(newLink(_:)))
        reset.toolTip = "Make a new secret: the old link stops working and open pages disconnect"
        let open = NSButton(title: "Open", target: self, action: #selector(openLink(_:)))

        pairButton.target = self
        pairButton.action = #selector(pairDevice(_:))
        pairButton.toolTip = "A one-time code that gives one device access of its own, so the link above needn't be shared"
        pairCode.font = .monospacedSystemFont(ofSize: 26, weight: .semibold)
        pairCode.isSelectable = true
        pairLink.isSelectable = true
        pairLink.lineBreakMode = .byTruncatingMiddle
        pairLink.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        pairQR.imageScaling = .scaleProportionallyUpOrDown
        pairQR.wantsLayer = true
        pairQR.layer?.magnificationFilter = .nearest
        pairQR.setAccessibleLabel(L10n.t("QR code of the pairing link"))
        pairTime.font = Typeface.ui(12)
        pairNote.font = Typeface.ui(11)
        pairNote.textColor = .secondaryLabelColor
        pairBox.orientation = .vertical
        pairBox.alignment = .leading
        pairBox.spacing = 8
        pairBox.isHidden = true
        pairBox.addArrangedSubview(pairCode)
        pairBox.addArrangedSubview(pairLink)
        pairBox.addArrangedSubview(pairQR)
        pairBox.addArrangedSubview(pairTime)
        pairBox.addArrangedSubview(pairNote)

        devicesTitle.font = Typeface.ui(12, .semibold)
        devicesBox.orientation = .vertical
        devicesBox.alignment = .leading
        devicesBox.spacing = 6

        let buttons = NSStackView(views: [copy, open, NSView(), reset])
        let stack = NSStackView(views: [mode, link, qr, buttons, input, status, pairButton, pairBox, devicesTitle, devicesBox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        // With a pairing code and its QR code shown the list is taller than
        // the panel: it scrolls, from the top.
        let content = FlippedView()
        content.addSubview(stack)
        let scroll = NSScrollView()
        scroll.documentView = content
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = scroll
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            content.topAnchor.constraint(equalTo: clip.topAnchor),
            content.heightAnchor.constraint(greaterThanOrEqualTo: clip.heightAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            link.widthAnchor.constraint(equalToConstant: 400),
            buttons.widthAnchor.constraint(equalTo: link.widthAnchor),
            status.widthAnchor.constraint(equalTo: link.widthAnchor),
            pairLink.widthAnchor.constraint(equalTo: link.widthAnchor),
            pairTime.widthAnchor.constraint(equalTo: link.widthAnchor),
            pairNote.widthAnchor.constraint(equalTo: link.widthAnchor),
            devicesBox.widthAnchor.constraint(equalTo: link.widthAnchor),
            qr.widthAnchor.constraint(equalToConstant: 180), qr.heightAnchor.constraint(equalToConstant: 180),
            pairQR.widthAnchor.constraint(equalToConstant: 160), pairQR.heightAnchor.constraint(equalToConstant: 160),
        ])
        observer = NotificationCenter.default.addObserver(forName: WebAccess.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        self.panel = panel
        return panel
    }

    private func refresh() {
        let web = WebAccess.shared
        mode.selectItem(at: [.off: 0, .local: 1, .network: 2, .tailscale: 3][web.mode] ?? 0)
        input.state = web.allowsInput ? .on : .off
        let links = web.links
        link.stringValue = links.first ?? (web.mode == .tailscale && web.lastError == nil ? "Asking Tailscale…" : "Turn it on to get a link.")
        qr.image = links.first.flatMap(Self.qrCode)
        qr.isHidden = links.isEmpty
        var notes: [String] = []
        if let error = web.lastError { notes.append(web.mode == .tailscale ? error : "Can't listen on port \(web.port): \(error)") }
        switch web.mode {
        case .off: notes.append("Shows the panes of Libertty's windows in a browser, live, and lets you type into them.")
        case .local: notes.append("Only this Mac can connect: from elsewhere, use ssh -L \(web.port):127.0.0.1:\(web.port), or My tailnet.")
        case .tailscale:
            notes.append("Devices signed in to your tailnet can open it, over HTTPS (tailscale serve); they still need the link's secret. Nothing listens on the local network.")
        case .network:
            notes.append("Anyone on this network who has the link can see and type into your panes. It's plain HTTP: use it on networks you trust.")
            if links.count > 1 { notes.append("Also: " + links.dropFirst().map { $0.components(separatedBy: "/#").first ?? $0 }.joined(separator: ", ")) }
        }
        if let error = web.devices.loadError {
            notes.append("Paired devices: \(error). New devices can't be paired until it's fixed; nothing has been changed.")
        }
        status.stringValue = notes.joined(separator: "\n")

        pairButton.isEnabled = web.mode != .off && web.listening
        showPairingCode()
        showDevices()
    }

    // MARK: Pairing

    @objc private func pairDevice(_ sender: Any?) {
        guard WebAccess.shared.newPairingCode() != nil else { return }
        pairTimer?.invalidate()
        // A code lasts two minutes: say how long is left each second.
        pairTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.showPairingCode() }
        }
        refresh()
    }

    private func showPairingCode() {
        let web = WebAccess.shared
        guard let pairing = web.pairingCodes.last else {
            pairBox.isHidden = true
            pairTimer?.invalidate()
            pairTimer = nil
            return
        }
        let left = pairing.expires.timeIntervalSinceNow
        guard left > 0 else {
            pairBox.isHidden = true
            pairTimer?.invalidate()
            pairTimer = nil
            return
        }
        pairCode.stringValue = pairing.code
        let url = web.pairURLs(pairing.code).first ?? ""
        pairLink.stringValue = url
        pairQR.image = url.isEmpty ? nil : Self.qrCode(url)
        pairTime.stringValue = "Good once, for \(Int(ceil(left))) more second\(Int(ceil(left)) == 1 ? "" : "s"). Scan the code on the device, or open the link there."
        switch web.mode {
        case .network:
            pairNote.stringValue = "This code travels in plain HTTP on the local network: anyone on that network who sees it can pair a device. My tailnet (Tailscale) is the private one — over HTTPS, to your own devices only."
        case .local:
            pairNote.stringValue = "Only this Mac can reach it (plain HTTP on 127.0.0.1). To pair a phone, use My tailnet (Tailscale), the private one — or This Mac and the local network, where the code travels in plain HTTP."
        case .tailscale:
            pairNote.stringValue = "Served to your tailnet over HTTPS: only your own devices can see the code."
        case .off:
            pairNote.stringValue = ""
        }
        pairBox.isHidden = false
    }

    // MARK: Devices

    private func showDevices() {
        let devices = WebAccess.shared.devices.all
        devicesTitle.stringValue = devices.isEmpty ? "Paired devices: none" : "Paired devices"
        for view in devicesBox.arrangedSubviews {
            devicesBox.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let relative = RelativeDateTimeFormatter()
        for device in devices {
            let name = NSTextField(labelWithString: device.name)
            name.lineBreakMode = .byTruncatingTail
            name.font = Typeface.ui(12, .medium)
            let seen = NSTextField(labelWithString: device.lastSeen.map { "last seen " + relative.localizedString(for: Date(timeIntervalSince1970: $0), relativeTo: Date()) }
                                   ?? "never connected")
            seen.font = Typeface.ui(11)
            seen.textColor = .secondaryLabelColor
            seen.lineBreakMode = .byTruncatingTail
            let revoke = NSButton(title: "Revoke", target: self, action: #selector(revokeDevice(_:)))
            revoke.identifier = NSUserInterfaceItemIdentifier(device.id)
            revoke.toolTip = "Take this device's access away at once: its open pages disconnect"
            let row = NSStackView(views: [name, seen, NSView(), revoke])
            row.orientation = .horizontal
            row.spacing = 8
            row.widthAnchor.constraint(equalTo: devicesBox.widthAnchor).isActive = true
            name.widthAnchor.constraint(equalToConstant: 140).isActive = true
            seen.widthAnchor.constraint(equalToConstant: 150).isActive = true
            devicesBox.addArrangedSubview(row)
        }
    }

    @objc private func revokeDevice(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        WebAccess.shared.revokeDevice(id: id)
    }

    // MARK: The link

    @objc private func modeChanged(_ sender: Any?) {
        ConfigStore.shared.set("web-access", ["off", "local", "network", "tailscale"][max(0, mode.indexOfSelectedItem)])
    }

    @objc private func inputChanged(_ sender: Any?) {
        ConfigStore.shared.set("web-access-input", input.state == .on ? "true" : "false")
    }

    @objc private func copyLink(_ sender: Any?) {
        guard let first = WebAccess.shared.links.first else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(first, forType: .string)
    }

    @objc private func openLink(_ sender: Any?) {
        guard let first = WebAccess.shared.links.first, let url = URL(string: first) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func newLink(_ sender: Any?) {
        WebAccess.shared.resetToken()
        refresh()
    }

    private static func qrCode(_ text: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: image)
        let result = NSImage(size: rep.size)
        result.addRepresentation(rep)
        return result
    }

    /// A view whose origin is its top-left corner: what a scroll view needs
    /// to show a list from the top.
    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}
