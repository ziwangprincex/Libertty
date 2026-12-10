import AppKit

/// `notification-style = window` or `both`: notifications as cards in the
/// window in front (Rex's floating notifications), at
/// `notification-position` — the newest nearest the edge, three at most.
/// A click goes to the pane, as a banner's does. A card stays while
/// Libertty is in the background, and goes a few seconds after you're back
/// (not while the pointer is on one); its × takes it at once.
final class NotificationCardStack: NSView {
    /// Go to this pane (the card's): Notifier's, as a banner's click does.
    var onOpen: ((String) -> Void)?
    var corner = Config.MinimizedCorner.topRight { didSet { if corner != oldValue { needsLayout = true } } }
    /// Where the cards keep to, in its own coordinates: the panes' column
    /// below its top row (the window's buttons, the tabs).
    var region: (() -> NSRect)?
    /// The cards, newest first.
    private(set) var cards: [NotificationCard] = []
    private var clock: Timer?

    static let width: CGFloat = 320
    static let margin: CGFloat = 12
    static let gap: CGFloat = 8
    static let most = 3
    /// How long a card stays once seen.
    static let lifetime: TimeInterval = 6

    override var isFlipped: Bool { true }

    // Only the cards take clicks: the panes under the rest of it get theirs.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    /// A card for this notification, at the front; the oldest goes past three.
    func show(title: String, body: String, pane: String) {
        let card = NotificationCard(title: title, body: body, pane: pane)
        card.onOpen = { [weak self, weak card] in
            guard let self, let card else { return }
            let pane = card.pane
            self.dismiss(card, animated: false)
            if !pane.isEmpty { self.onOpen?(pane) }
        }
        card.onClose = { [weak self, weak card] in
            guard let self, let card else { return }
            self.dismiss(card, animated: true)
        }
        cards.insert(card, at: 0)
        addSubview(card)
        while cards.count > Self.most { dismiss(cards[cards.count - 1], animated: false) }
        layoutCards(new: card)
        startClock()
        AccessibilityNews.announce([title, body].filter { !$0.isEmpty }.joined(separator: ", "), from: card)
    }

    /// The cards about this pane go: it's been looked at.
    func clear(pane: String) {
        for card in cards where card.pane == pane { dismiss(card, animated: true) }
    }

    func dismiss(_ card: NotificationCard, animated: Bool) {
        guard let i = cards.firstIndex(where: { $0 === card }) else { return }
        cards.remove(at: i)
        if animated, Motion.duration(0.2) > 0 {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = Motion.duration(0.2)
                card.animator().alphaValue = 0
            }, completionHandler: { card.removeFromSuperview() })
        } else {
            card.removeFromSuperview()
        }
        layoutCards(new: nil)
        if cards.isEmpty { clock?.invalidate(); clock = nil }
    }

    override func layout() {
        super.layout()
        layoutCards(new: nil, animated: false)
    }

    /// The cards stacked from the corner: the newest there, the rest away
    /// from it. `new` slides in from the edge.
    private func layoutCards(new: NotificationCard?, animated: Bool = true) {
        let area = region?() ?? bounds
        guard area.width > 0 else { return }
        let width = min(Self.width, max(160, area.width - 2 * Self.margin))
        let x: CGFloat = switch corner.side {
        case ..<0: area.minX + Self.margin
        case 0: area.midX - width / 2
        default: area.maxX - Self.margin - width
        }
        var y = corner.top ? area.minY + Self.margin : area.maxY - Self.margin
        for card in cards {
            let height = card.height(for: width)
            let frame = NSRect(x: x.rounded(), y: (corner.top ? y : y - height).rounded(), width: width, height: height)
            y += corner.top ? height + Self.gap : -(height + Self.gap)
            if card === new {
                // In from its edge, fading up.
                card.frame = frame.offsetBy(dx: 0, dy: corner.top ? -12 : 12)
                card.alphaValue = 0
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Motion.duration(0.22)
                    card.animator().frame = frame
                    card.animator().alphaValue = 1
                }
            } else if animated, card.frame != frame, Motion.duration(0.2) > 0 {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Motion.duration(0.2)
                    card.animator().frame = frame
                }
            } else {
                card.frame = frame
            }
        }
    }

    // MARK: Going by themselves

    private func startClock() {
        guard clock == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(now: Date()) }
        }
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    /// Seen once Libertty and this window are in front; due a lifetime
    /// after — the time held back while the pointer rests on one.
    func tick(now: Date) {
        let seen = NSApp.isActive && (window?.isKeyWindow ?? false)
        let hovering = cards.contains(where: \.hovering)
        for card in cards {
            if !seen || hovering {
                card.seenSince = seen ? now : nil
            } else if card.seenSince == nil {
                card.seenSince = now
            }
        }
        for card in cards where Self.due(seenSince: card.seenSince, now: now) { dismiss(card, animated: true) }
    }

    /// Whether a card seen since `seenSince` (nil: not yet) has stayed its time.
    static func due(seenSince: Date?, now: Date, lifetime: TimeInterval = lifetime) -> Bool {
        guard let seenSince else { return false }
        return now.timeIntervalSince(seenSince) >= lifetime
    }

    /// What the cards say, newest first (`--ui-probe`): title, then body.
    var titles: [String] { cards.map(\.title) }
    /// What each card says on its lines, newest first (`--ui-probe`).
    var texts: [String] { cards.flatMap { [$0.title, $0.body] } }
}

/// One notification: its title and body, a bell; a click goes to its pane,
/// the × (shown while the pointer is on it) takes it away.
final class NotificationCard: NSView {
    let title: String
    let body: String
    let pane: String
    var onOpen: (() -> Void)?
    var onClose: (() -> Void)?
    /// Since when it's been in sight (nil: not yet), and whether the pointer's on it.
    var seenSince: Date?
    private(set) var hovering = false

    private let material = NSVisualEffectView()
    private let icon = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private let bodyField = NSTextField(wrappingLabelWithString: "")
    private let close = NSButton()
    private var tracking: NSTrackingArea?

    init(title: String, body: String, pane: String) {
        self.title = title
        self.body = body
        self.pane = pane
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Radius.floating
        layer?.cornerCurve = .continuous
        shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 14
            s.shadowOffset = NSSize(width: 0, height: -3)
            s.shadowColor = NSColor.black.withAlphaComponent(0.22)
            return s
        }()
        material.material = .popover
        material.blendingMode = .withinWindow
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = Radius.floating
        material.layer?.cornerCurve = .continuous
        material.layer?.masksToBounds = true
        material.layer?.borderWidth = 0.5
        addSubview(material)
        icon.image = LineIcons.image("bell.badge.fill", pointSize: 14)
        icon.contentTintColor = Accent.color
        icon.hideFromAccessibility()
        titleField.stringValue = title
        titleField.font = Typeface.ui(13, .semibold)
        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 1
        bodyField.stringValue = body
        bodyField.font = Typeface.secondary
        bodyField.textColor = .secondaryLabelColor
        bodyField.maximumNumberOfLines = 3
        bodyField.lineBreakMode = .byTruncatingTail
        bodyField.isHidden = body.isEmpty
        close.image = LineIcons.image("xmark", pointSize: 10, weight: .medium, description: L10n.t("Dismiss"))
        close.isBordered = false
        close.contentTintColor = .secondaryLabelColor
        close.toolTip = L10n.t("Dismiss")
        close.setAccessibleLabel(L10n.t("Dismiss"))
        close.target = self
        close.action = #selector(closeCard(_:))
        close.alphaValue = 0
        for v in [icon, titleField, bodyField, close] { addSubview(v) }
        updateBorder()
        // Read as one button: what it says, and that a press goes to its pane.
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel([title, body].filter { !$0.isEmpty }.joined(separator: ", "))
        setAccessibilityHelp(L10n.t("Go to its pane"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private static let inset: CGFloat = 12
    private static let iconRoom: CGFloat = 26

    /// Its height at `width`: the title's line, the body's up to three.
    func height(for width: CGFloat) -> CGFloat {
        let textWidth = width - Self.inset * 2 - Self.iconRoom - 14
        let titleHeight = ceil(titleField.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 100)).height ?? 17)
        var height = Self.inset + titleHeight + Self.inset
        if !bodyField.isHidden {
            let body = bodyField.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 200)).height ?? 16
            height += 2 + ceil(min(body, 3 * 17))
        }
        return max(48, height)
    }

    override func layout() {
        super.layout()
        material.frame = bounds
        let textX = Self.inset + Self.iconRoom
        let textWidth = bounds.width - textX - Self.inset - 14
        icon.frame = NSRect(x: Self.inset, y: Self.inset, width: 18, height: 18)
        let titleHeight = ceil(titleField.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 100)).height ?? 17)
        titleField.frame = NSRect(x: textX, y: Self.inset, width: textWidth, height: titleHeight)
        bodyField.frame = NSRect(x: textX, y: titleField.frame.maxY + 2, width: textWidth,
                                 height: max(0, bounds.height - titleField.frame.maxY - 2 - Self.inset + 2))
        close.frame = NSRect(x: bounds.width - 8 - 18, y: 8, width: 18, height: 18)
    }

    private func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            material.layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    // The card is the button: a click anywhere but its × goes to the pane.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === close ? close : self
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onOpen?()
    }

    override func accessibilityPerformPress() -> Bool {
        onOpen?()
        return true
    }

    @objc private func closeCard(_ sender: Any?) { onClose?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        close.animator().alphaValue = 1
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        close.animator().alphaValue = 0
    }
}
