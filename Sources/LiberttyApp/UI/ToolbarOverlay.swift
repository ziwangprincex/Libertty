import AppKit

/// `toolbar = hover` or `hidden`: the window's top row — the traffic
/// lights, the window's buttons, the tabs while they're along the top —
/// leaves the layout (the panes and the sidebar take its room) and comes
/// back, when asked, as this band over them. It doesn't move the panes:
/// their programs aren't resized each time it shows.
final class ToolbarOverlay: NSView {
    private let backdrop = WindowBackdrop()
    /// A hairline along its foot, where it lies over the panes.
    private let line = NSView()
    private(set) var views: (leading: NSView?, middle: NSView?, trailing: NSView?) = (nil, nil, nil)
    /// The traffic lights' middle, from the top: the controls line up on it.
    var mid: CGFloat = 23 { didSet { needsLayout = true } }
    /// The pointer came in, or went out.
    var onPointer: ((_ inside: Bool) -> Void)?
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(backdrop)
        line.wantsLayer = true
        addSubview(line)
        shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 8
            s.shadowOffset = NSSize(width: 0, height: -2)
            s.shadowColor = NSColor.black.withAlphaComponent(0.18)
            return s
        }()
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(L10n.t("Toolbar"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // Its empty stretches move the window, as the top row's do.
    override var mouseDownCanMoveWindow: Bool { true }

    /// Its look: the window's canvas, solid — it lies over the panes, whose
    /// text mustn't show through it (glass blurs the desktop, not them).
    func apply(canvas: RGB, stroke: RGB) {
        backdrop.apply(canvas: canvas, opacity: 1, blurred: false, glass: false, tinted: true)
        line.layer?.backgroundColor = stroke.nsColor.cgColor
    }

    /// What it holds; nil leaves that place empty. (A view somewhere else
    /// comes here; one that leaves goes only if it's still here.)
    func set(leading: NSView?, middle: NSView?, trailing: NSView?) {
        let kept = [leading, middle, trailing]
        for old in [views.leading, views.middle, views.trailing] {
            if let old, !kept.contains(where: { $0 === old }), old.superview === self { old.removeFromSuperview() }
        }
        for new in kept {
            guard let new, new.superview !== self else { continue }
            new.removeFromSuperview()
            new.translatesAutoresizingMaskIntoConstraints = true
            addSubview(new)
        }
        views = (leading, middle, trailing)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        backdrop.frame = bounds
        line.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 1)
        let mid = bounds.height - self.mid
        var left = WindowChrome.trafficLightRoom
        if let v = views.leading {
            let size = v.fittingSize
            v.frame = NSRect(x: left, y: (mid - size.height / 2).rounded(), width: size.width, height: size.height)
            left = v.frame.maxX + 6
        }
        var right = bounds.width - 9
        if let v = views.trailing {
            let size = v.fittingSize
            v.frame = NSRect(x: right - size.width, y: (mid - size.height / 2).rounded(), width: size.width, height: size.height)
            right = v.frame.minX - 6
        }
        if let v = views.middle {
            let height = min(bounds.height, max(v.fittingSize.height, TabStrip.height))
            v.frame = NSRect(x: left, y: (mid - height / 2).rounded(), width: max(0, right - left), height: height)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onPointer?(true) }
    override func mouseExited(with event: NSEvent) { onPointer?(false) }
}

/// The strip along the window's top edge that shows the toolbar when the
/// pointer reaches it (`toolbar = hover`). It takes no clicks: what's
/// under it (a pane's top row) still gets them.
final class ToolbarEdge: NSView {
    var onEnter: (() -> Void)?
    private var tracking: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onEnter?() }

    /// How deep the strip is: the pointer this near the top shows the toolbar.
    static let depth: CGFloat = 6
}
