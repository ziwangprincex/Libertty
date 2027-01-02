import AppKit
import LiberttyCore
import CGhosttyVt
import Metal
import QuartzCore
import QuickLookUI
import UniformTypeIdentifiers

/// The terminal surface: owns the Metal layer, paces frames to the display,
/// and turns AppKit input (keys, IME, scroll, paste) into terminal input.
final class TerminalView: NSView, NSTextInputClient, NSMenuItemValidation, PendingKeysDisplay {
    let session: TerminalSession
    /// Names this pane in notifications: its liberttyd session, else per view.
    /// Only an explicitly imported command travels with a shared project layout.
    var projectCommand: [String]?
    let inboxID = UUID().uuidString
    lazy var paneID: String = session.persistentID ?? UUID().uuidString
    private(set) var renderer: TerminalRenderer!
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    private var displayLink: CADisplayLink?
    private var idleFrames = 0
    private var forceRedraw = true
    /// When the view last changed size; presenting stays synchronous until it settles.
    private var lastResize: CFTimeInterval = 0

    var fontSize: CGFloat = 13 {
        didSet { if fontSize != oldValue { rebuildFonts() } }
    }

    // Settings (see `apply`)
    private var fontFamily = ""
    private var fontFallbacks: [String] = []
    private var fontStyles = FontStyles()
    private var fontThicken: CGFloat = 0
    private var cellHeightAdjust = MetricAdjust.none
    private var cellWidthAdjust = MetricAdjust.none
    private var configFontSize: CGFloat?
    private(set) var padding = Config().padding
    private var unfocusedOpacity: CGFloat = 0.65
    private var isDimmed = false
    private var copyOnSelect = false
    private var vsync = false
    /// View ▸ Terminal Read-only: nothing typed, pasted or clicked reaches the
    /// program; selecting, copying and scrolling still work.
    var isReadOnly = false {
        didSet { if isReadOnly != oldValue { setNeedsRender(force: true) } }
    }
    private var optionAsAlt = Config.OptionAsAlt.false
    /// What its programs draw over it (SurfaceProtocol) and its commands' lenses.
    private(set) lazy var surfaceOverlay = SurfaceOverlay(pane: self)

    // IME state
    private var markedText = NSMutableAttributedString()
    private var keyTextAccumulator: [String]?
    /// A ⌘ or ⌃ key no keybind had, offered as a key equivalent and left to
    /// the menus: `doCommand` hands it to `keyDown` if AppKit turns it into a
    /// command instead (`performKeyEquivalent`).
    private var unclaimedKey: NSEvent?
    private var unclaimedKeyCount = 0
    private var lastMarkedTextWasEmpty = true

    // Trackpad scrolling keeps the sub-row remainder so motion stays continuous.
    private var scrollRemainder: CGFloat = 0
    /// Smooth scrolling (`scroll-smooth`): how far into the next row the
    /// content is moved up, in points (0 ≤ it < a row).
    private(set) var smoothOffset: CGFloat = 0
    var smoothScrolling = true
    /// `ctrl-scroll-zoom`: ⌃ and the wheel change the text's size.
    var zoomsOnControlScroll = true
    private var zoomScroll = ScrollZoom()
    /// `trackpad-gestures` and `sidebar-swipe`, and where this gesture has got to.
    private var gestures = true
    private var sidebarSwipe = TrackpadGestures.SidebarSwipe.option
    private var pinchTotal: CGFloat = 0, pinchDone = false
    private var swipeDX: CGFloat = 0, swipeDY: CGFloat = 0, swipeDone = false
    /// When VoiceOver last heard about new output (TerminalAccessibility).
    var lastAccessibilityAnnouncement: CFTimeInterval = 0

    // Scrollbar, cursor blink, pointer hiding (see `apply`).
    private lazy var scroller: OverlayScroller = {
        let s = OverlayScroller()
        s.onScroll = { [weak self] row in
            self?.session.scroll(toRow: row)
            self?.revealScroller = true
            self?.setNeedsRender()
        }
        addSubview(s)
        s.layer?.zPosition = 2
        return s
    }()
    private var showsScrollbar = true
    /// The next frame shows the scrollbar (the user scrolled).
    private var revealScroller = false
    private var blinkTimer: Timer?
    private var hideMouseWhileTyping = false

    /// Other panes that get what's typed here (Broadcast Input), set by the window.
    var broadcastPeers: (() -> [TerminalView])?
    /// The agent's conversation this pane picks up again as it starts (resume-agents, Resume Conversation…).
    var resumedConversation: Conversation?

    init(session: TerminalSession, config: Config) throws {
        self.session = session
        super.init(frame: .zero)
        // The layer is AppKit's (layer-backed): AppKit sets its gravity from
        // this, at times of its own, over ours below — and its default stretches
        // the contents to the bounds, which squeezed a drawable larger than the
        // view (the sidebar's button, Shift+Tab). Top-left is what AppKit then
        // sets: the bottom-left below, for this flipped view. (The drawable is
        // the view's size too now, see updateGrid; a frame not yet redrawn
        // for a new size is still cropped, not stretched.)
        layerContentsPlacement = .topLeft
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize

        guard let device = MTLCreateSystemDefaultDevice() else { throw TerminalError.libghostty("no Metal device") }
        let layer = metalLayer
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        // Three drawables: frames are drawn on demand and take about a
        // millisecond, so the queue stays empty and input latency is
        // unaffected, while a resize (which presents inside the window's
        // transaction) never has to wait for the compositor to release one.
        layer.maximumDrawableCount = 3
        layer.isOpaque = true
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        // Pin the drawable to the top-left at 1:1 so a frame that hasn't
        // caught up with a resize is cropped or padded, never stretched.
        // (For this flipped, layer-backed view that is CA's bottom-left;
        // checked on screen with an oversized drawable.)
        layer.contentsGravity = .bottomLeft
        clipsToBounds = true
        renderer = try TerminalRenderer(device: device, fonts: FontSet(pointSize: fontSize, scale: 2))
        apply(config)
        registerForDraggedTypes([.fileURL, .string])
        surfaceOverlay.start()
    }

    // MARK: Drag and drop: files (sidebar, Finder) type their quoted paths

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isReadOnly ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard !isReadOnly else { return false }
        let pasteboard = sender.draggingPasteboard
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            insertFiles(urls)
        } else if let text = pasteboard.string(forType: .string) {
            // As a paste: text that may run commands asks first (it used to go nowhere).
            switch session.paste(text, allowUnsafe: false) {
            case .needsConfirmation: confirmUnsafePaste(text)
            case .pasted: session.hasUnsentTyping = true
            case .nothing: break
            }
        } else {
            return false
        }
        window?.makeFirstResponder(self)
        return true
    }

    /// Files dropped, or picked with Attach Files… or from Photos: their
    /// quoted paths typed, one word each and a space. On another machine
    /// they go there first, and their paths there are typed (RemoteUpload).
    func insertFiles(_ urls: [URL]) {
        guard !isReadOnly, !urls.isEmpty else { return }
        if session.host != nil { uploadAndType(urls: urls) } else {
            typeUnsent(urls.map { ShellQuote.quote($0.path) }.joined(separator: " ") + " ")
        }
    }

    /// Text typed at the program's input for you (files' paths): it waits
    /// there unsent, as what you type does (`hasUnsentTyping`).
    func typeUnsent(_ text: String) {
        guard !isReadOnly else { return }
        session.hasUnsentTyping = true
        sendInput(text)
    }

    /// Take on new settings. The font size follows the config only when the
    /// config's size changed, so ⌘+/⌘- zoom survives unrelated edits —
    /// unless `resetFontSize` (Reload Configuration).
    func apply(_ config: Config, resetFontSize: Bool = false) {
        session.apply(config)
        let theme = config.resolvedTheme
        renderer.take(config)
        // window-colorspace: the drawable's values are in this space; the
        // dimming over it takes the background in the same.
        if metalLayer.colorspace?.name != renderer.colorSpace.name { metalLayer.colorspace = renderer.colorSpace }
        metalLayer.isOpaque = config.paneOpacity >= 1
        padding = config.padding
        unfocusedOpacity = config.inactivePaneFade ? config.unfocusedSplitOpacity : 1
        dimLayer.backgroundColor = config.terminalColor(theme.background).cgColor
        if isDimmed { dimLayer.opacity = Float(1 - unfocusedOpacity) }
        copyOnSelect = config.copyOnSelect
        optionAsAlt = config.optionAsAlt
        vsync = config.windowVsync
        updateDisplaySync()
        showsScrollbar = config.scrollbar != "never"
        scroller.isHidden = !showsScrollbar
        scroller.updateColors(dark: theme.isDark)
        hideMouseWhileTyping = config.mouseHideWhileTyping
        smoothScrolling = config.scrollSmooth
        if !smoothScrolling { setSmoothOffset(0) }
        zoomsOnControlScroll = config.ctrlScrollZoom
        gestures = config.trackpadGestures
        sidebarSwipe = config.sidebarSwipe

        let size = CGFloat(config.fontSize)
        let thicken = config.fontThicken ? CGFloat(config.fontThickenStrength) / 255 : 0
        let familyChanged = config.fontFamily != fontFamily || config.adjustCellHeight != cellHeightAdjust
            || config.adjustCellWidth != cellWidthAdjust || config.fontFallbacks != fontFallbacks || thicken != fontThicken
            || config.fontStyles != fontStyles
        fontFamily = config.fontFamily
        fontFallbacks = config.fontFallbacks
        fontStyles = config.fontStyles
        fontThicken = thicken
        cellHeightAdjust = config.adjustCellHeight
        cellWidthAdjust = config.adjustCellWidth
        if configFontSize != size || resetFontSize {
            configFontSize = size
            if fontSize != size {
                fontSize = size  // rebuilds fonts
                return setNeedsRender(force: true)
            }
        }
        if familyChanged { rebuildFonts() } else { updateGrid() }
        setNeedsRender(force: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer { CAMetalLayer() }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    var cellSizePoints: CGSize {
        CGSize(width: CGFloat(renderer.fonts.cellWidth) / renderer.fonts.scale,
               height: CGFloat(renderer.fonts.cellHeight) / renderer.fonts.scale)
    }

    /// Content size that fits exactly `cols` × `rows` cells plus padding.
    func contentSize(cols: Int, rows: Int) -> NSSize {
        let p = padding
        return NSSize(width: CGFloat(cols) * cellSizePoints.width + p.left + p.right,
                      height: CGFloat(rows) * cellSizePoints.height + p.top + p.bottom)
    }

    // MARK: Window & display

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: KeyModes.changed, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(windowMoved(_:)), name: NSWindow.didMoveNotification, object: window)
            // Key modes are on for every pane at once: each shows the tag.
            NotificationCenter.default.addObserver(self, selector: #selector(keyModesChanged(_:)), name: KeyModes.changed, object: nil)
        }
        guard window != nil else {
            // Out of the window (closed, parked, another tab): it draws no
            // more, so nothing else would stop its cursor's blink — and it
            // has no keyboard, which nothing else would tell its program.
            session.reportFocusLost()
            blinkTimer?.invalidate()
            blinkTimer = nil
            renderer?.blinkOn = true
            // A selection being dragged past its edge (another tab came
            // forward mid-drag): its button's release won't come here, and
            // the scrolling would go on growing it unseen.
            stopAutoscroll()
            extendingSelection = false
            lastDrag = nil
            return
        }
        // Back after a restart: its queue and draft, kept meanwhile.
        PromptQueues.shared.restore(session)
        updateQueueTag()
        let link = displayLink(target: self, selector: #selector(step(_:)))
        // ProMotion: ask for the panel's full rate; the system clamps it.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
        rebuildFonts()
    }

    /// `window-vsync`: off in a window (measured: median typing latency 8.5 ms
    /// instead of 30 at 120 Hz, 17 instead of 44 at 60 Hz; WindowServer still
    /// composites the window, so it doesn't tear), always on in full screen,
    /// where a layer can go straight to the display and could tear.
    func updateDisplaySync() {
        let sync = vsync || window?.styleMask.contains(.fullScreen) == true
        if metalLayer.displaySyncEnabled != sync { metalLayer.displaySyncEnabled = sync }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rebuildFonts()
    }

    private func rebuildFonts() {
        let scale = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        renderer.setFonts(FontSet(family: fontFamily, fallbacks: fontFallbacks, styles: fontStyles, pointSize: fontSize, scale: scale,
                                  cellHeightAdjust: cellHeightAdjust, cellWidthAdjust: cellWidthAdjust, thicken: fontThicken))
        updateGrid()
    }

    /// The drawable at 1:1 from the top-left, cropped, never scaled to the
    /// bounds — whatever set the layer's gravity since (see init).
    private func pinContents() {
        if metalLayer.contentsGravity != .bottomLeft { metalLayer.contentsGravity = .bottomLeft }
    }

    /// The layer's gravity and how AppKit places it (`--ui-probe`).
    var contentsPlacementSummary: String {
        "placement \(layerContentsPlacement.rawValue) gravity \(metalLayer.contentsGravity.rawValue)"
    }

    /// The drawable is the view, pixel for pixel (`--ui-probe`): mapped onto
    /// the bounds, it shows as it is.
    var drawableFitsView: Bool {
        let scale = metalLayer.contentsScale
        return abs(metalLayer.drawableSize.width - bounds.width * scale) < 1 && abs(metalLayer.drawableSize.height - bounds.height * scale) < 1
    }

    /// Wake the display link; it pauses itself once frames stop changing.
    func setNeedsRender(force: Bool = false) {
        if force { forceRedraw = true }
        idleFrames = 0
        displayLink?.isPaused = false
        caretMayHaveMoved()
        // Typing latency: a change that arrives after this display interval's
        // frame was drawn goes out now, not at the next tick, which would be
        // up to a frame later. Continuous output (a frame drawn this
        // interval) stays paced by the display link.
        if !metalLayer.presentsWithTransaction, window != nil,
           CACurrentMediaTime() - lastFrame >= frameInterval * 0.9 {
            immediateFrame = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.immediateFrame else { return }
                self.immediateFrame = false
                self.drawFrame()
            }
        }
    }

    private var immediateFrame = false
    private var lastFrame: CFTimeInterval = 0
    /// Drawn on screen at least once (its scale and grid are real).
    private(set) var renderedOnce = false
    private var frameInterval: CFTimeInterval {
        1 / Double(max(60, window?.screen?.maximumFramesPerSecond ?? 60))
    }

    @objc private func step(_ link: CADisplayLink) {
        if metalLayer.presentsWithTransaction, !inLiveResize, CACurrentMediaTime() - lastResize > 0.1 {
            // The resize settled: go back to presenting from the GPU queue.
            metalLayer.presentsWithTransaction = false
        }
        immediateFrame = false
        if !drawFrame() {
            idleFrames += 1
            // A quarter second without changes: stop ticking until something happens.
            if idleFrames > 30 { link.isPaused = true }
        }
    }

    /// Draw if anything changed; returns whether a frame was presented.
    @discardableResult
    private func drawFrame() -> Bool {
        pinContents()
        // Something else took the viewport to the bottom (typing, new
        // output while following): the rows line up again.
        if smoothOffset != 0, session.scrollbar.atBottom { setSmoothOffset(0) }
        if isInMode { modesBeforeFrame() }
        // Autocomplete's suggestion for the line as it is now (none away
        // from a prompt, nor in copy or hint mode).
        renderer.ghost = isInMode ? nil : autocompleteGhost()
        let presented: Bool
        if let observer = onFramePresented {
            // Which output this frame shows, for `--latency-trace`.
            let mark = session.outputMark.count
            presented = renderer.render(session, into: metalLayer, focused: isFocused, force: forceRedraw) { time in
                DispatchQueue.main.async { observer(mark, time) }
            }
        } else {
            presented = renderer.render(session, into: metalLayer, focused: isFocused, force: forceRedraw)
        }
        forceRedraw = false
        // A cursor trail fades over the next frames: they're drawn too.
        if renderer.isAnimating { idleFrames = 0; displayLink?.isPaused = false }
        if presented {
            idleFrames = 0
            renderedOnce = true
            lastFrame = CACurrentMediaTime()
            if showsScrollbar { scroller.update(session.scrollbar, reveal: revealScroller) }
            revealScroller = false
            updateBlinkTimer()
            if hintsActive { hintsAfterFrame() }
            // What programs drew (and lenses) follow their rows.
            if surfaceOverlay.isShowing { surfaceOverlay.layout() }
            capsulesFollowCursorRow()
        }
        return presented
    }

    /// The row the cursor is on, across the pane (in its own coordinates):
    /// where typing happens, which the split's capsules keep clear of.
    var cursorRowRect: NSRect {
        let cell = cellSizePoints
        let row = CGFloat(session.cursorPosition.y)
        return NSRect(x: 0, y: padding.top + row * cell.height - smoothOffset, width: bounds.width, height: cell.height)
    }

    /// The row last told to the split's capsules, so a frame that moved the
    /// cursor to another row places them again (and others cost nothing).
    private var capsuleCursorRow = -1

    private func capsulesFollowCursorRow() {
        guard let split = SplitContainerView.enclosing(self), split.taskbar != nil else { return }
        let row = Int(session.cursorPosition.y)
        guard row != capsuleCursorRow else { return }
        capsuleCursorRow = row
        split.setNeedsTaskbarPlacement()
    }

    /// Blink only while the cursor wants to (its modes) and has focus, each
    /// half of it `cursor-blink-interval` long.
    private func updateBlinkTimer() {
        let wanted = renderer.cursorBlinks && isFocused
        if wanted, let timer = blinkTimer, timer.timeInterval != renderer.blinkInterval {
            // The interval changed: a timer at the new one.
            timer.invalidate()
            blinkTimer = nil
        }
        if wanted, blinkTimer == nil {
            let timer = Timer(timeInterval: renderer.blinkInterval, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.renderer.blinkOn.toggle()
                self.setNeedsRender(force: true)
            }
            RunLoop.main.add(timer, forMode: .common)
            blinkTimer = timer
        } else if !wanted, let timer = blinkTimer {
            timer.invalidate()
            blinkTimer = nil
            renderer.blinkOn = true
        }
    }

    /// Typing shows the cursor solid and restarts the blink.
    private func restartBlink() {
        guard blinkTimer != nil else { return }
        renderer.blinkOn = true
        blinkTimer?.fireDate = Date().addingTimeInterval(renderer.blinkInterval)
    }

    private var isFocused: Bool { window?.isKeyWindow == true && window?.firstResponder === self }

    override func becomeFirstResponder() -> Bool {
        session.setFocused(true)
        // (In a window in front only: one in the background gets it when it comes forward.)
        session.reportFocus(window?.isKeyWindow == true)
        setNeedsRender(force: true)
        onFocus?(self)
        // (Once the window's first responder is this one.)
        DispatchQueue.main.async { SecureInput.shared.refresh() }
        return true
    }

    /// Called when this pane becomes the focused one in its window.
    var onFocus: ((TerminalView) -> Void)?

    /// Called (on the main thread) when a frame reaches the screen, with the
    /// session's output count it shows and the host time it was presented.
    var onFramePresented: ((UInt64, CFTimeInterval) -> Void)?

    /// The pane's × (shown on hover while its tab is split) asks to close it.
    var onRequestClose: ((TerminalView) -> Void)?
    /// Its program ended and it stayed (a quick failure, wait-after-command):
    /// the next key closes it.
    var closesOnKey = false
    /// Taken out of its split but running on (Park Pane): in no window, and a
    /// Picture in Picture of it stays.
    var isParked = false
    /// Parked, but shown as a floating pane (FloatingTerminalView): its grid
    /// follows its frame, as a pane in the split's does.
    var isFloating = false
    /// The grid got a new size (a pane header says it).
    var onGridResize: ((TerminalView) -> Void)?

    /// What a split pane runs and where ("Vim — …/src/app"), shown on hover
    /// with the ×: an unfocused split is otherwise anonymous (GoRex names
    /// every pane in a header; a tag on hover keeps the card headerless).
    var nameTag: String = "" {
        didSet { if nameTag != oldValue { updateNameTag(show: showsCloseButton && hovering) } }
    }
    private lazy var nameTagLabel: NSTextField = {
        let label = PassThroughLabel(labelWithString: "")
        label.font = Typeface.ui(11, .medium)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.wantsLayer = true
        label.drawsBackground = true
        label.layer?.cornerRadius = 5
        label.isHidden = true
        addSubview(label)
        label.layer?.zPosition = 2  // above the dimming overlay, like the ×
        return label
    }()

    private func updateNameTag(show: Bool) {
        guard show, !nameTag.isEmpty else {
            if !nameTagLabel.isHidden { nameTagLabel.isHidden = true }
            return
        }
        nameTagLabel.stringValue = " \(nameTag) "
        let size = nameTagLabel.fittingSize
        nameTagLabel.frame = NSRect(x: 8, y: 9, width: min(size.width, max(0, bounds.width - 70)), height: size.height)
        updateGround(of: nameTagLabel, alpha: 0.85)
        nameTagLabel.isHidden = false
    }

    /// Whether hovering shows the close button: only when there are other panes.
    var showsCloseButton = false {
        didSet { updateCloseButton() }
    }
    private var hovering = false
    private lazy var closeButton: NSButton = {
        let b = NSButton(image: LineIcons.image("xmark", pointSize: 10, weight: .semibold, description: L10n.t("Close Pane"))!,
                         target: self, action: #selector(closeButtonClicked(_:)))
        b.isBordered = false
        b.bezelStyle = .circular
        LineIcons.animate(b)
        b.contentTintColor = .secondaryLabelColor
        b.toolTip = TerminalWindowController.tip("Close Pane", .closeSurface)
        b.wantsLayer = true
        b.layer?.cornerRadius = 11
        b.isHidden = true
        b.alphaValue = 0
        addSubview(b)
        b.layer?.zPosition = 2  // above the dimming overlay
        return b
    }()

    private func updateCloseButton() {
        let show = showsCloseButton && hovering
        let showGrip = show && onDragPane != nil
        if show {
            updateCloseButtonColor()
            closeButton.isHidden = false
        }
        if showGrip { grip.isHidden = false }
        closeButton.frame = NSRect(x: bounds.width - 30, y: 8, width: 22, height: 22)
        grip.frame = NSRect(x: bounds.width - 54, y: 8, width: 22, height: 22)
        activityDot.frame = NSRect(x: bounds.width - (showGrip ? 76 : show ? 52 : 21), y: show ? 13 : 10, width: 11, height: 11)
        updateNameTag(show: show)
        window?.invalidateCursorRects(for: self)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Motion.duration(Motion.hover)
            closeButton.animator().alphaValue = show ? 1 : 0
            grip.animator().alphaValue = showGrip ? 1 : 0
        }, completionHandler: { [weak self] in
            if !show, self?.hovering == false || self?.showsCloseButton == false {
                self?.closeButton.isHidden = true
                self?.grip.isHidden = true
            }
        })
    }

    @objc private func closeButtonClicked(_ sender: Any?) { onRequestClose?(self) }

    /// The grip beside the ×: dragged, the window moves the pane (beside
    /// another, in its place, or out to a window of its own).
    var onDragPane: ((TerminalView, NSEvent) -> Void)?
    /// Return pressed in it (the window: an agent that says nothing as its turn starts).
    var onSubmit: ((TerminalView) -> Void)?
    private lazy var grip: PaneGrip = {
        let g = PaneGrip()
        g.toolTip = "Drag to move the pane: beside another, onto one to trade places, or out of the window"
        g.onPress = { [weak self] event in
            guard let self else { return }
            self.onDragPane?(self, event)
        }
        g.isHidden = true
        g.alphaValue = 0
        addSubview(g)
        g.layer?.zPosition = 2
        return g
    }()

    /// The pane's activity dot: its program printed just now (GoRex's). It
    /// fades in and out once — it never pulses; the frames that would cost
    /// say less than the dot.
    private lazy var activityDot: NSView = {
        let v = NSView()
        v.wantsLayer = true
        let color = Accent.color
        let halo = CALayer(), core = CALayer()
        halo.backgroundColor = color.withAlphaComponent(0.22).cgColor
        core.backgroundColor = color.cgColor
        halo.cornerRadius = 5.5
        core.cornerRadius = 3
        halo.frame = CGRect(x: 0, y: 0, width: 11, height: 11)
        core.frame = CGRect(x: 2.5, y: 2.5, width: 6, height: 6)
        v.layer?.addSublayer(halo)
        v.layer?.addSublayer(core)
        v.isHidden = true
        addSubview(v)
        v.layer?.zPosition = 2  // above the dimming overlay, like the ×
        return v
    }()
    private var activityFade: DispatchWorkItem?

    /// Output just arrived: show the dot, and let it fade once the program
    /// has been quiet for a moment (GoRex's 1.5 s). Every render calls
    /// this, so it does nothing at all while the dot is already up: one
    /// animation and one timer per burst of output, not per chunk.
    func noteActivity() {
        let dot = activityDot
        if dot.isHidden {
            dot.alphaValue = 0
            dot.isHidden = false
        }
        if dot.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Motion.duration(Motion.hover)
                dot.animator().alphaValue = 1
            }
        }
        activityFade?.cancel()
        let fade = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = Motion.duration(Motion.hover)
                self.activityDot.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                // Output during the fade put the dot back up: alpha says so.
                guard let self, self.activityDot.alphaValue == 0 else { return }
                self.activityDot.isHidden = true
            })
        }
        activityFade = fade
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: fade)
    }

    /// Picture in picture: draw the pane's current frame into another
    /// layer too (the same instances; Core Animation scales it down).
    @discardableResult
    func renderMirror(into layer: CAMetalLayer) -> Bool {
        guard renderer != nil else { return false }
        if layer.drawableSize != metalLayer.drawableSize { layer.drawableSize = metalLayer.drawableSize }
        return renderer.render(session, into: layer, focused: isFocused, force: false)
    }

    func forgetMirror(_ layer: CAMetalLayer) { renderer?.forget(layer) }

    /// The pane's drawable, for a mirror's size and look.
    var drawableSize: CGSize { metalLayer.drawableSize }
    var metalDevice: MTLDevice? { renderer?.device }

    /// What the pane shows right now, as an image (tab overview).
    func thumbnail() -> CGImage? {
        // What a frame sets before it draws (an off-screen window draws none).
        if isInMode { modesBeforeFrame() }
        renderer.ghost = isInMode ? nil : autocompleteGhost()
        let scale = metalLayer.contentsScale
        // The next on-screen frame redraws everything (the snapshot consumed the dirty state).
        defer { setNeedsRender(force: true) }
        return renderer.snapshotImage(session, width: Int(bounds.width * scale), height: Int(bounds.height * scale))
    }

    // MARK: Halo (Tern: a ring closes in on a pane whose agent finished or needs you)

    /// Ring the pane's edge in `color`: it closes in from just outside, glows,
    /// and fades. With reduced motion it only fades.
    func flashHalo(_ color: NSColor) {
        guard let host = layer else { return }
        let ring = CALayer()
        ring.frame = host.bounds
        ring.cornerRadius = host.cornerRadius
        ring.borderWidth = 2
        ring.borderColor = color.cgColor
        ring.shadowColor = color.cgColor
        ring.shadowOpacity = 0.9
        ring.shadowRadius = 8
        ring.shadowOffset = .zero
        ring.zPosition = 3
        ring.opacity = 0
        host.addSublayer(ring)
        let duration = Motion.reduced ? 0.8 : 1.4
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.18, 0.55, 1]
        var animations: [CAAnimation] = [fade]
        if !Motion.reduced {
            let close = CABasicAnimation(keyPath: "transform.scale")
            close.fromValue = 1.06
            close.toValue = 1
            close.timingFunction = Motion.out
            close.duration = duration * 0.45
            animations.append(close)
        }
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        ring.add(group, forKey: "halo")
        CATransaction.commit()
    }

    // MARK: Trackpad gestures (trackpad-gestures)

    /// `LIBERTTY_GESTURE_TRACE=1`: each gesture's events and what came of
    /// them, on standard error (for a trackpad that doesn't do as expected).
    static let traceGestures = ProcessInfo.processInfo.environment["LIBERTTY_GESTURE_TRACE"] != nil
    static func trace(_ line: @autoclosure () -> String) {
        if traceGestures { FileHandle.standardError.write(Data("gesture: \(line())\n".utf8)) }
    }

    /// Spread two fingers to zoom this pane; pinch them to restore it.
    override func magnify(with event: NSEvent) {
        Self.trace("magnify phase \(event.phase.rawValue) by \(event.magnification) on \(gestures ? "" : "(gestures off) ")\(paneID.prefix(8))")
        guard gestures else { return super.magnify(with: event) }
        if event.phase.contains(.began) { pinchTotal = 0; pinchDone = false }
        pinchTotal += event.magnification
        if !pinchDone, pinched(pinchTotal) {
            pinchDone = true
            Self.trace("pinch \(pinchTotal): done")
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) { pinchTotal = 0; pinchDone = false }
    }

    /// A pinch of `total` so far: whether it did something (the UI probe calls it too).
    @discardableResult
    func pinched(_ total: CGFloat) -> Bool {
        guard let controller = window?.windowController as? TerminalWindowController else { return false }
        return controller.pinch(self, total: total)
    }

    /// A two-finger swipe sideways (`sidebar-swipe`): the sidebar comes or
    /// goes, once a gesture. True when the event was the swipe's, not a scroll.
    private func sidebarSwipeScroll(_ event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.option) {
            Self.trace("scroll with Option: precise \(event.hasPreciseScrollingDeltas) phase \(event.phase.rawValue) momentum \(event.momentumPhase.rawValue)")
        }
        guard gestures, sidebarSwipe != .off, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return false }
        if event.phase.contains(.began) { swipeDX = 0; swipeDY = 0; swipeDone = false }
        defer { if event.phase.contains(.ended) || event.phase.contains(.cancelled) { swipeDX = 0; swipeDY = 0; swipeDone = false } }
        guard sidebarSwipe == .swipe || event.modifierFlags.contains(.option) else { return false }
        swipeDX += TrackpadGestures.fingersDX(event)
        swipeDY += TrackpadGestures.fingersDY(event)
        // Mostly sideways so far: the history doesn't scroll under it.
        let sideways = abs(swipeDX) > abs(swipeDY)
        if !swipeDone, swiped(dx: swipeDX, dy: swipeDY) { swipeDone = true }
        Self.trace("swipe phase \(event.phase.rawValue) dx \(swipeDX) dy \(swipeDY)\(swipeDone ? ": done" : "")")
        return sideways || swipeDone
    }

    /// Fingers moved `dx`, `dy` in a swipe: whether the sidebar came or went.
    @discardableResult
    func swiped(dx: CGFloat, dy: CGFloat) -> Bool {
        guard let controller = window?.windowController as? TerminalWindowController else { return false }
        return controller.swipeSidebar(dx: dx, dy: dy)
    }

    /// A three-finger swipe (trackpad set to swipe between pages with three
    /// fingers) moves between tabs.
    override func swipe(with event: NSEvent) {
        guard event.deltaX != 0 else { return super.swipe(with: event) }
        ActionDispatcher.perform(event.deltaX > 0 ? .previousTab : .nextTab, in: self)
    }

    private final class LinkBox: NSObject {
        let link: TerminalLink
        init(_ link: TerminalLink) { self.link = link }
    }

    @objc private func openLinkItem(_ sender: NSMenuItem) {
        if let link = (sender.representedObject as? LinkBox)?.link { open(link) }
    }

    @objc private func copyLinkItem(_ sender: NSMenuItem) {
        guard let link = (sender.representedObject as? LinkBox)?.link else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.url, forType: .string)
    }

    @objc private func quickLookItem(_ sender: NSMenuItem) {
        if let link = (sender.representedObject as? LinkBox)?.link { quickLook([link], folders: true) }
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateCloseButton()
        focusUnderPointer()
    }

    /// `focus-follows-mouse`: the keyboard comes here from another terminal
    /// pane of the window in front (its tracking area only reports there) —
    /// not from a field (the find bar, a rename), a document or an editor,
    /// not mid-drag, not to a parked pane.
    private func focusUnderPointer() {
        guard ConfigStore.shared.config.focusFollowsMouse, !isParked || isFloating, let window,
              // Not while dragging. (A probe's pointer is its own, with no
              // buttons; the real mouse is the user's, doing something else.)
              window.attachedSheet == nil, Probe.running || NSEvent.pressedMouseButtons == 0,
              let current = window.firstResponder as? TerminalView, current !== self,
              // Not in the middle of composing (Pinyin…): that would be lost.
              !current.hasMarkedText() else { return }
        window.makeFirstResponder(self)
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateCloseButton()
        if hoveredLink != nil {
            hoveredLink = nil
            renderer.linkSpans = []
            showLinkPreview(nil)
            setNeedsRender(force: true)
        }
    }

    // MARK: Context menu

    /// Right-click (unless the program takes the mouse): the pane's actions,
    /// each with its current shortcut.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard !reportsMouse(event) else { return nil }
        window?.makeFirstResponder(self)
        let keybinds = ConfigStore.shared.keybinds
        let menu = NSMenu()
        func add(_ title: String, _ action: Action, symbol: String) {
            let item = menu.addItem(withTitle: title, action: #selector(contextAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = ActionBox(action)
            if let t = keybinds.trigger(for: action) { (item.keyEquivalent, item.keyEquivalentModifierMask) = t.menuEquivalent }
            if #available(macOS 26, *) { item.image = LineIcons.image(symbol, description: title) }
        }
        if let link = link(at: event) {
            let open = menu.addItem(withTitle: "Open Link", action: #selector(openLinkItem(_:)), keyEquivalent: "")
            open.target = self
            open.representedObject = LinkBox(link)
            let copy = menu.addItem(withTitle: "Copy Link", action: #selector(copyLinkItem(_:)), keyEquivalent: "")
            copy.target = self
            copy.representedObject = LinkBox(link)
            let look = menu.addItem(withTitle: L10n.t("Quick Look"), action: #selector(quickLookItem(_:)), keyEquivalent: "")
            look.target = self
            look.representedObject = LinkBox(link)
            if #available(macOS 26, *) {
                open.image = LineIcons.image("arrow.up.right.square")
                copy.image = LineIcons.image("link")
                look.image = LineIcons.image("eye")
            }
            menu.addItem(.separator())
        }
        add("Copy", .copyToClipboard, symbol: "doc.on.doc")
        add("Copy Output of Last Command", .copyCommandOutput, symbol: "text.append")
        add("Paste", .pasteFromClipboard, symbol: "doc.on.clipboard")
        add(L10n.t("Attach Files…"), .insertFile, symbol: "doc.badge.plus")
        add(L10n.t("Attach from Photos…"), .insertPhoto, symbol: "photo.badge.plus")
        add("Compose Prompt…", .toggleComposer, symbol: "square.and.pencil")
        if let controller = window?.windowController as? TerminalWindowController,
           controller.programs[ObjectIdentifier(session)]?.agent != nil {
            add("Prompt Queue…", .togglePromptQueue, symbol: "text.line.first.and.arrowtriangle.forward")
            add("Fork Conversation", .forkConversation(.split), symbol: "arrow.triangle.branch")
            if let why = controller.whyNotFork(self) { menu.items.last?.toolTip = why }
        }
        menu.addItem(.separator())
        add("Split Right", .newSplit(.right), symbol: "rectangle.righthalf.inset.filled")
        add("Split Down", .newSplit(.down), symbol: "rectangle.bottomhalf.inset.filled")
        if showsCloseButton { add("Zoom Split", .toggleSplitZoom, symbol: "arrow.up.left.and.arrow.down.right") }
        add(MainActor.assumeIsolated { PictureInPicture.isShowing(self) } ? "Close Picture in Picture" : "Picture in Picture",
            .togglePictureInPicture, symbol: "pip")
        if showsCloseButton {
            add("Float Pane", .floatSurface, symbol: "pip.enter")
            add("Park Pane", .parkSurface, symbol: "tray.and.arrow.down")
            add("Move to New Tab", .moveSurfaceToNewTab, symbol: "rectangle.portrait.and.arrow.right")
            add("Move to New Window", .moveSurfaceToNewWindow, symbol: "macwindow.badge.plus")
        }
        menu.addItem(.separator())
        add("Clear Screen", .clearScreen, symbol: "eraser")
        add("Find…", .startSearch, symbol: "magnifyingglass")
        menu.addItem(.separator())
        add(showsCloseButton ? "Close Pane" : "Close Tab", .closeSurface, symbol: "xmark")
        return menu
    }

    @objc private func contextAction(_ sender: NSMenuItem) {
        guard let action = (sender.representedObject as? ActionBox)?.action else { return }
        ActionDispatcher.perform(action, in: self)
    }


    /// Unfocused splits dim (Otty `unfocusedSplitOpacity`); a lone pane never does.
    /// Dimming fades the contents toward the theme background with an
    /// overlay, rather than lowering the pane's opacity: with a translucent
    /// window, lower opacity would let the desktop through and make the
    /// "dimmed" pane lighter.
    func setDimmed(_ dimmed: Bool) {
        isDimmed = dimmed
        let target: Float = dimmed ? Float(1 - unfocusedOpacity) : 0
        guard dimLayer.opacity != target else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = dimLayer.presentation()?.opacity ?? dimLayer.opacity
        animation.toValue = target
        animation.duration = Motion.duration(Motion.hover)
        animation.timingFunction = Motion.ease
        dimLayer.opacity = target
        dimLayer.add(animation, forKey: "opacity")
    }

    /// The focused pane of a split (Tern's mark): a line in the accent color
    /// along the card's top edge, the one sign of where the keyboard is
    /// besides the others being dimmed.
    var showsFocusLine = false {
        didSet {
            guard showsFocusLine != oldValue else { return }
            focusLine.isHidden = !showsFocusLine
            layoutOverlays()
        }
    }

    // A layer's color is resolved once: follow the accent and appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if showsFocusLine { focusLine.layer?.backgroundColor = Accent.color.cgColor }
        // (Asked only while it shows: asking makes the button.)
        if showsCloseButton && hovering { updateCloseButtonColor() }
        // The tags that show (the name tag takes its ground as it's shown).
        updateNameTag(show: showsCloseButton && hovering)
        if hoveredLink != nil { updateGround(of: linkPreview, alpha: 0.92) }
        if showsPendingKeys { updateGround(of: pendingKeysLabel, alpha: 0.92) }
        modesAppearanceChanged()
    }

    /// The × button's disc, in the appearance the pane has now.
    private func updateCloseButtonColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            closeButton.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.85).cgColor
            grip.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.85).cgColor
        }
    }

    /// A view, placed in the view's own (flipped) coordinates: a sublayer
    /// of the Metal layer would need its flip worked out.
    private lazy var focusLine: NSView = {
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = Accent.color.cgColor
        line.layer?.zPosition = 2
        line.isHidden = true
        addSubview(line)
        return line
    }()

    /// Sits over the Metal content, under the close button.
    private lazy var dimLayer: CALayer = {
        let l = CALayer()
        l.opacity = 0
        l.zPosition = 1
        l.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
        metalLayer.addSublayer(l)
        return l
    }()

    private func layoutOverlays() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dimLayer.frame = metalLayer.bounds
        CATransaction.commit()
        if showsFocusLine { focusLine.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 1) }
        if showsCloseButton { closeButton.frame = NSRect(x: bounds.width - 30, y: 8, width: 22, height: 22) }
        activityDot.frame = NSRect(x: bounds.width - (showsCloseButton && hovering ? 52 : 21), y: showsCloseButton && hovering ? 13 : 10,
                                   width: 11, height: 11)
        updateNameTag(show: showsCloseButton && hovering)
        // The scrollbar runs along the right edge, below the close button.
        let top: CGFloat = showsCloseButton ? 34 : 0
        scroller.frame = NSRect(x: bounds.width - 16, y: top, width: 16, height: max(0, bounds.height - top))
        if session.host != nil { layoutLinkBanner() }
        if showsPendingKeys { layoutPendingKeys() }
        layoutModeOverlays()
        if surfaceOverlay.isShowing { surfaceOverlay.layout() }
    }

    override func resignFirstResponder() -> Bool {
        session.reportFocus(false)
        setNeedsRender(force: true)
        PendingKeys.shared.cancel(in: self)
        // Hints are for the keys typed next: elsewhere now. (Copy mode stays.)
        if hintsActive { endHintMode() }
        DispatchQueue.main.async { SecureInput.shared.refresh() }
        closeCompletionList()
        return true
    }

    // MARK: Layout

    /// Every size change (window edge, divider drag, split animation) draws
    /// right away and presents inside the Core Animation transaction that
    /// moves the edge, so the grid never stretches or trails behind it.
    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        // (Its frame is drawn here, below, with no `setNeedsRender`.)
        if changed { caretMayHaveMoved() }
        // Frozen: sized for a moment only (see `freeze`).
        guard freezes == 0 else { return }
        layoutOverlays()
        let stale = updateGrid()
        // Same grid and drawable (the same size in pixels): the frame on
        // screen is still right, so skip the draw.
        guard changed, stale, window != nil, renderer != nil else { return }
        metalLayer.presentsWithTransaction = true
        lastResize = CACurrentMediaTime()
        resizeFrames += 1
        pinContents()
        renderer.render(session, into: metalLayer, focused: isFocused, force: true)
        // (Shown with the window's transaction: no presented time to tell.)
        onFramePresented?(session.outputMark.count, 0)
        // This was the display link's frame too: drawing it twice would hold
        // every drawable and stall the next step for up to a second.
        forceRedraw = false
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        setNeedsRender(force: true)
    }

    /// A column of the window (the sidebar, the inspector) comes or goes: the
    /// grid stays as it is meanwhile — the edge uncovers background or clips
    /// the last columns — and fits the view again when the last hold lets go.
    /// Reflowing at every frame of a slide redrew everything each frame and
    /// had the shell redraw its prompt mid-way: the content jumped.
    /// How many hold it (slides may overlap: a second toggle mid-way).
    private var gridHolds = 0
    private var holdsGrid: Bool { gridHolds > 0 }

    func holdGrid() { gridHolds += 1 }

    /// The last hold let go: the grid fits the view again.
    func releaseGrid() {
        gridHolds = max(0, gridHolds - 1)
        if gridHolds == 0 { updateGrid() }
    }
    /// How many grid changes the pane has made (`--ui-probe` counts a slide's).
    private(set) var regridCount = 0
    /// How many frames it drew inside a resize's transaction (`--ui-probe`).
    private(set) var resizeFrames = 0

    /// A column of the window comes or goes and the window takes its width
    /// at once (the sidebar's button): the view is laid out at a passing
    /// size and back to its own within one step. Frozen, it neither fits its
    /// grid and drawable nor draws meanwhile, and the frame on screen stays
    /// — its own size's. Drawn there, two frames at two drawable sizes in
    /// one transaction left the last shown scaled down (to about 90%) until
    /// the next frame, up to the cursor's next blink: the text seemed to
    /// shrink and grow back each time the sidebar came or went.
    private var freezes = 0

    func freeze() { freezes += 1 }

    /// The last freeze let go: fit the size it ends at (and draw, only if
    /// that isn't the size it had).
    func thaw() {
        freezes = max(0, freezes - 1)
        guard freezes == 0 else { return }
        layoutOverlays()
        updateGrid()
    }

    /// Fit the grid and drawable to the view. Returns whether either changed,
    /// i.e. whether what is on screen is now out of date.
    @discardableResult
    private func updateGrid() -> Bool {
        // A parked pane shrinking out of its split keeps the grid it had: the
        // program never learns it was put away.
        guard renderer != nil, !isParked || isFloating else { return false }
        let scale = metalLayer.contentsScale
        let fonts = renderer.fonts
        let p = padding
        let usableW = (bounds.width - p.left - p.right) * scale
        let usableH = (bounds.height - p.top - p.bottom) * scale
        // Before the first layout the view has no size yet; reporting a 1×1
        // grid would reach programs that start immediately (`stty size`).
        guard usableW >= CGFloat(fonts.cellWidth), usableH >= CGFloat(fonts.cellHeight) else { return false }
        // Exactly the view, in pixels (as Ghostty's). A larger drawable (it
        // grew in 256 px steps, to keep one size through a resize) is pinned
        // top-left by the layer's gravity — but not where the window server
        // maps the contents onto the bounds whatever the gravity says: a window
        // brought back (Stage Manager, the Dock) showed its last frame so,
        // squeezed to about 90% × 70%, until the next frame. At the view's
        // own size, mapped onto the bounds is as it is.
        let largest = CGFloat(metalLayer.device?.supportsFamily(.apple3) == true ? 16384 : 8192)
        let drawable = CGSize(width: min(largest, max(1, (bounds.width * scale).rounded())),
                              height: min(largest, max(1, (bounds.height * scale).rounded())))
        var changed = false
        if metalLayer.drawableSize != drawable {
            metalLayer.drawableSize = drawable
            changed = true
        }

        let cols = Int(usableW) / fonts.cellWidth
        let rows = Int(usableH) / fonts.cellHeight
        let origin = SIMD2(Float((p.left * scale).rounded()), Float((p.top * scale).rounded()))
        if renderer.origin != origin {
            renderer.origin = origin
            changed = true
        }

        let grid = holdsGrid ? session.size : GridSize(cols: UInt16(clamping: cols), rows: UInt16(clamping: rows),
                                                       widthPx: UInt16(clamping: cols * fonts.cellWidth),
                                                       heightPx: UInt16(clamping: rows * fonts.cellHeight))
        let regrid = grid != session.size
        if regrid { regridCount += 1 }
        if regrid { changed = true }
        session.resize(to: grid, cellWidthPx: UInt32(fonts.cellWidth), cellHeightPx: UInt32(fonts.cellHeight))
        if regrid { onGridResize?(self) }
        if changed {
            // A new grid (or font) starts at a row edge.
            setSmoothOffset(0)
            setNeedsRender(force: true)
        }
        return changed
    }

    // MARK: Keyboard

    /// Keybinds come first, so a bound key never reaches the program (unless
    /// it is bound to `unbind`, i.e. not bound). Command combinations arrive
    /// here; others are checked at the top of `keyDown`.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self, !hasMarkedText() else {
            return super.performKeyEquivalent(with: event)
        }
        // In copy or hint mode a key without ⌘ is the mode's (keyDown), not a keybind's first.
        if isInMode, !event.modifierFlags.contains(.command) { return false }
        switch pressKeybind(event) {
        // (Nor do a keybind's bytes reach the program then: ⌘← is ^A.)
        case .action(let action) where isInMode && action.sendsInput: return true
        case .completed(let action) where isInMode && action.sendsInput: return true
        case .action(let action): return ActionDispatcher.perform(action, in: self)
        case .completed(let action): ActionDispatcher.perform(action, in: self); return true
        // (In copy or hint mode the key modes wait: the key is taken, nothing changes.)
        case .modeAction(let action, let depth):
            guard !isInMode else { return true }
            modeKeyTaken(event)
            if ActionDispatcher.perform(action, in: self) { KeyModes.shared.didPerform(depth: depth) }
            return true
        case .held: return true
        // A key mode that ignores (or blocks) the key: no menu's either.
        case .swallowed:
            guard !isInMode else { return true }
            modeKeyTaken(event)
            return true
        case .leaveMode:
            guard !isInMode else { return true }
            modeKeyTaken(event)
            KeyModes.shared.exit()
            return true
        case .unbound:
            // Keys AppKit wouldn't give the pane, the program's all the same
            // (Ghostty passes them on so too).
            if Self.isProgramsAlways(event) {
                keyDown(with: event)
                return true
            }
            // Any other ⌘ or ⌃ key may be a menu's, which AppKit asks next. One
            // no menu has, AppKit may make a command of (⌘. Cancel) without
            // the key reaching `keyDown`: `doCommand` hands it back — this
            // press only, while it's being handled.
            if !event.modifierFlags.intersection([.command, .control]).isEmpty, event.timestamp != 0 {
                unclaimedKeyCount += 1
                let count = unclaimedKeyCount
                unclaimedKey = event
                DispatchQueue.main.async { [weak self] in
                    if self?.unclaimedKeyCount == count { self?.unclaimedKey = nil }
                }
            }
            return super.performKeyEquivalent(with: event)
        }
    }

    /// The ⌃ keys AppKit keeps from the first responder unless it takes them
    /// as key equivalents: ⌃Return (Claude Code's "send now"), which macOS
    /// takes for Show Contextual Menu, and keypad Enter alike (Return to a
    /// program); and ⌃/ (⌃_, Emacs's and readline's undo), which it beeps at
    /// and hands to the first view it finds — with the Shift a layout types
    /// "/" with (German ⇧7), not one that makes it "?". (`typedAlone`: what
    /// the key types without modifiers, on the current layout.)
    static func isProgramsAlways(_ event: NSEvent,
                                 typedAlone: (NSEvent) -> String? = { $0.characters(byApplyingModifiers: []) }) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch event.charactersIgnoringModifiers {
        case "\r": return mods.contains(.control) && !mods.contains(.command)
        case "\u{3}" where event.keyCode == 76: return mods.contains(.control) && !mods.contains(.command)
        case "/":
            return mods == .control || (mods == [.control, .shift] && typedAlone(event) != "/")
        default: return false
        }
    }

    /// What the keybinds make of a key press, a sequence's (`ctrl+b>v`) one
    /// key at a time: keys of a sequence that leads nowhere go to the
    /// program after all, in the order they were pressed.
    private func pressKeybind(_ event: NSEvent) -> PendingKeys.Outcome {
        PendingKeys.shared.press(event, in: self, keybinds: ConfigStore.shared.keybinds, modes: KeyModes.shared.frames) {
            keyDownUnbound(with: $0)
        }
    }

    /// A key a key mode took for its own: its release isn't the program's
    /// either (it never saw the press), as with copy mode's keys.
    private func modeKeyTaken(_ event: NSEvent) { modeKeys.insert(event.keyCode) }

    /// The keys of a sequence under way, "⌃B …"; none: it's over.
    func showPendingKeys(_ keys: [Trigger]) {
        pendingSequence = keys
        updateKeyHints()
        // (Told of none without having shown any: no tag is made for that.)
        guard showsPendingKeys || !keys.isEmpty else { return }
        showsPendingKeys = !keys.isEmpty
        pendingKeysLabel.isHidden = keys.isEmpty
        guard showsPendingKeys else { return }
        pendingKeysLabel.stringValue = " " + keys.displayString + " … "
        updateGround(of: pendingKeysLabel, alpha: 0.92)
        layoutPendingKeys()
        // Without the list of what can follow (which says this too, a moment
        // on), VoiceOver hears the tag: the keys wait for another.
        if !ConfigStore.shared.config.keySequenceHints {
            AccessibilityNews.announce(keys.displayString + " …", from: pendingKeysLabel)
        }
    }

    override func keyDown(with event: NSEvent) {
        // Given as a key after all: nothing for `doCommand` to hand back.
        unclaimedKey = nil
        if isInMode, !hasMarkedText() { return modeKeyDown(event) }
        // Autocomplete's keys first (only while its list is open or a
        // suggestion shows), unless a key sequence is under way — or a key
        // mode has its own use for the key.
        if !hasMarkedText(), PendingKeys.shared.pressed.isEmpty, handleAutocompleteKey(event) { return }
        if !hasMarkedText() {
            switch pressKeybind(event) {
            case .action(let action): if ActionDispatcher.perform(action, in: self) { return }
            case .completed(let action): ActionDispatcher.perform(action, in: self); return
            case .modeAction(let action, let depth):
                modeKeyTaken(event)
                if ActionDispatcher.perform(action, in: self) { KeyModes.shared.didPerform(depth: depth) }
                return
            case .held: return
            case .swallowed:
                modeKeyTaken(event)
                return
            case .leaveMode:
                modeKeyTaken(event)
                KeyModes.shared.exit()
                return
            case .unbound: break
            }
        }
        keyDownUnbound(with: event)
    }

    /// A key no keybind takes: the input method's, then the program's.
    private func keyDownUnbound(with event: NSEvent) {
        // Its program ended and it stayed: a key (pressed now, not one held
        // from before) closes it, and goes nowhere else.
        if closesOnKey {
            if !event.isARepeat, !event.modifierFlags.contains(.command) { onRequestClose?(self) }
            return
        }
        if hideMouseWhileTyping { NSCursor.setHiddenUntilMouseMoves(true) }
        restartBlink()
        noteUnsentTyping(event)
        // Return or keypad Enter (not composing): what's typed is sent — a prompt to an agent, say.
        if event.keyCode == 36 || event.keyCode == 76, !hasMarkedText(),
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            onSubmit?(self)
        }
        let hadMarkedText = hasMarkedText()
        keyTextAccumulator = []
        defer { keyTextAccumulator = nil }

        // Let the input method see the key first: it may compose (Pinyin,
        // Kana, dead keys) or commit text. With Option as Alt it sees the key
        // without Option, so ⌥F types "f" and is sent as Alt+F (ESC f).
        let translation = optionIsAlt(event.modifierFlags) ? Self.withoutOption(event) : event
        interpretKeyEvents([translation])

        let committed = keyTextAccumulator ?? []
        if hadMarkedText || hasMarkedText() {
            // The input method had the key. What it committed is the input —
            // also when the same key starts the next composition (Korean
            // commits each syllable so; Japanese, typing on after a conversion).
            // Nothing committed: it only edited or cancelled the composition.
            if !committed.isEmpty, !isReadOnly {
                session.hasUnsentTyping = true
                committed.forEach(session.sendText)
                broadcastPeers?().filter { !$0.isReadOnly }.forEach { peer in committed.forEach(peer.session.sendText) }
            }
            setNeedsRender()
            return
        }
        // Nothing inserted (Ctrl+letter goes to doCommand, not insertText):
        // the key's own character on this layout, so Ctrl+A on AZERTY is ^A,
        // not the US key's ^Q (Ghostty's `ghosttyCharacters`).
        let text = committed.isEmpty ? Self.keyText(translation) : committed.joined()
        send(event, action: event.isARepeat ? GHOSTTY_KEY_ACTION_REPEAT : GHOSTTY_KEY_ACTION_PRESS, text: text,
             translationFlags: translation.modifierFlags)
    }

    /// What a key leaves at the program's input (`hasUnsentTyping`, which
    /// holds the prompt queue). Before the input method has it: a Return
    /// that confirms a composition sends nothing (what it commits is typed).
    private func noteUnsentTyping(_ event: NSEvent) {
        if let unsent = Self.unsentTyping(after: event, composing: hasMarkedText(),
                                          answering: session.programStatus.headline?.state == .blocked) {
            session.hasUnsentTyping = unsent
        }
    }

    /// Whether text waits unsent at the program's input after `event`, nil
    /// when the key changes nothing of it: text, until a plain Return sends
    /// it or ⌃C or ⌃U clears the line. A Return confirming a composition
    /// (`composing`), or with a modifier (Shift+Return, a new line in an
    /// agent's box), sends nothing. Keys answering what the program asks
    /// (`answering`: a permission, a choice) make no draft.
    static func unsentTyping(after event: NSEvent, composing: Bool, answering: Bool) -> Bool? {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if event.keyCode == 36 || event.keyCode == 76 {
            guard !composing, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return nil }
            return false
        } else if mods == .control, ["c", "u"].contains(event.charactersIgnoringModifiers?.lowercased()) {
            return false
        } else if !mods.contains(.command), !mods.contains(.control), !answering,
                  let text = keyText(event), text.unicodeScalars.contains(where: { $0.value >= 0x20 && $0.value != 0x7F }) {
            return true
        }
        return nil
    }

    /// What a key types for the encoder: its characters, a control
    /// character's without Control (the encoder makes the control code),
    /// none for a function key (AppKit's private-use range).
    private static func keyText(_ event: NSEvent) -> String? {
        guard event.type == .keyDown || event.type == .keyUp, let characters = event.characters else { return nil }
        if characters.unicodeScalars.count == 1, let scalar = characters.unicodeScalars.first {
            if scalar.value < 0x20 { return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control)) }
            if (0xF700...0xF8FF).contains(scalar.value) { return nil }
        }
        return characters
    }

    override func keyUp(with event: NSEvent) {
        // A key the mode had: its release isn't the program's either, even once the mode is over.
        if modeKeys.remove(event.keyCode) != nil || isInMode { return }
        // Only produces output when the program enabled kitty release events.
        send(event, action: GHOSTTY_KEY_ACTION_RELEASE, text: nil)
    }

    override func flagsChanged(with event: NSEvent) {
        modifiersChangedForLinks(event)
        guard !isInMode, !isInExclusiveKeyMode, let key = ghosttyKeyForKeyCode[event.keyCode],
              let action = Self.modifierAction(key, event.modifierFlags), !hasMarkedText() else { return }
        send(event, action: action, text: nil)
    }

    /// Whether a modifier key's own event is its press or its release (nil:
    /// not a modifier key). The key's own side decides, by the
    /// device-dependent bits: with both Shift keys held, letting one go
    /// leaves Shift on, and that's the released key's release. Flags without
    /// those bits (made by a program, not a keyboard) go by the modifier.
    static func modifierAction(_ key: GhosttyKey, _ flags: NSEvent.ModifierFlags) -> GhosttyKeyAction? {
        let (flag, left, right): (NSEvent.ModifierFlags, Int32, Int32) = switch key {
        case GHOSTTY_KEY_SHIFT_LEFT, GHOSTTY_KEY_SHIFT_RIGHT: (.shift, NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK)
        case GHOSTTY_KEY_CONTROL_LEFT, GHOSTTY_KEY_CONTROL_RIGHT: (.control, NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK)
        case GHOSTTY_KEY_ALT_LEFT, GHOSTTY_KEY_ALT_RIGHT: (.option, NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK)
        case GHOSTTY_KEY_META_LEFT, GHOSTTY_KEY_META_RIGHT: (.command, NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK)
        default: ([], 0, 0)
        }
        guard !flag.isEmpty else { return nil }
        var pressed = flags.contains(flag)
        if pressed, flags.rawValue & UInt(left | right) != 0 {
            let isLeft = [GHOSTTY_KEY_SHIFT_LEFT, GHOSTTY_KEY_CONTROL_LEFT, GHOSTTY_KEY_ALT_LEFT, GHOSTTY_KEY_META_LEFT].contains(key)
            pressed = flags.rawValue & UInt(isLeft ? left : right) != 0
        }
        return pressed ? GHOSTTY_KEY_ACTION_PRESS : GHOSTTY_KEY_ACTION_RELEASE
    }

    /// `translationFlags`: the modifiers the key's text was made with
    /// (Option left out when it acts as Alt).
    private func send(_ event: NSEvent, action: GhosttyKeyAction, text: String?,
                      translationFlags: NSEvent.ModifierFlags? = nil) {
        guard !isReadOnly else { return }
        let key = ghosttyKeyForKeyCode[event.keyCode] ?? GHOSTTY_KEY_UNIDENTIFIED
        // (A modifier's own event has no characters: asking raises an exception.)
        let unshifted = event.type == .keyDown || event.type == .keyUp
            ? event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0 : 0
        // Control characters are the encoder's job (from key + mods); only pass printable text.
        let printable = text.flatMap { t in
            t.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }
                ? t : nil
        }
        let input = TerminalSession.Key(
            // Consumed: the modifiers that made the text (Option for German's
            // @, Shift for !). Control and Command never do.
            action: action, key: key, mods: Self.mods(event.modifierFlags),
            consumedMods: Self.mods((translationFlags ?? event.modifierFlags).subtracting([.control, .command])),
            text: printable, unshiftedCodepoint: unshifted, composing: false)
        let sent = session.send(input)
        // Broadcast Input: the same key, encoded for each pane's own modes.
        if let peers = broadcastPeers?() {
            for peer in peers where !peer.isReadOnly && peer.session.send(input) { peer.setNeedsRender() }
        }
        if sent {
            // Typing replaces the selection's relevance (Otty `selection_clear_on_typing`):
            // a selection there goes, at once. Otherwise the key itself draws
            // nothing: what it does (the echo, the cursor moving, the view
            // back at the bottom) comes as output and draws its own frame.
            // A redraw of every row here went out just before the echo's
            // frame and held that one back by a frame or two.
            if action != GHOSTTY_KEY_ACTION_RELEASE, session.clearSelection() {
                setNeedsRender(force: true)
            } else {
                setNeedsRender()
            }
        }
    }

    /// Whether this press's Option key acts as Alt (`macos-option-as-alt`).
    private func optionIsAlt(_ flags: NSEvent.ModifierFlags) -> Bool {
        guard flags.contains(.option) else { return false }
        // Device-dependent bits tell the two Option keys apart.
        let left = flags.rawValue & UInt(NX_DEVICELALTKEYMASK) != 0
        let right = flags.rawValue & UInt(NX_DEVICERALTKEYMASK) != 0
        switch optionAsAlt {
        case .false: return false
        case .true: return true
        case .left: return left
        case .right: return right
        }
    }

    private static func withoutOption(_ event: NSEvent) -> NSEvent {
        let flags = event.modifierFlags.subtracting(.option)
        return NSEvent.keyEvent(
            with: event.type, location: event.locationInWindow, modifierFlags: flags,
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
            characters: event.characters(byApplyingModifiers: flags) ?? "",
            charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
            isARepeat: event.isARepeat, keyCode: event.keyCode) ?? event
    }

    private static func mods(_ flags: NSEvent.ModifierFlags) -> GhosttyMods {
        var m: GhosttyMods = 0
        if flags.contains(.shift) { m |= GhosttyMods(GHOSTTY_MODS_SHIFT) }
        if flags.contains(.control) { m |= GhosttyMods(GHOSTTY_MODS_CTRL) }
        if flags.contains(.option) { m |= GhosttyMods(GHOSTTY_MODS_ALT) }
        if flags.contains(.command) { m |= GhosttyMods(GHOSTTY_MODS_SUPER) }
        if flags.contains(.capsLock) { m |= GhosttyMods(GHOSTTY_MODS_CAPS_LOCK) }
        // Which side: the right one (`macos-option-as-alt = right` needs it).
        let raw = flags.rawValue
        if raw & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { m |= GhosttyMods(GHOSTTY_MODS_SHIFT_SIDE) }
        if raw & UInt(NX_DEVICERCTLKEYMASK) != 0 { m |= GhosttyMods(GHOSTTY_MODS_CTRL_SIDE) }
        if raw & UInt(NX_DEVICERALTKEYMASK) != 0 { m |= GhosttyMods(GHOSTTY_MODS_ALT_SIDE) }
        if raw & UInt(NX_DEVICERCMDKEYMASK) != 0 { m |= GhosttyMods(GHOSTTY_MODS_SUPER_SIDE) }
        return m
    }

    /// Keys AppKit maps to commands (arrows, return, ...) are encoded by
    /// `keyDown`; swallow the selector so AppKit doesn't beep. Outside a key
    /// of ours, it's a ⌘ or ⌃ key no menu had, which AppKit made a command
    /// of without giving it to `keyDown`: the program's.
    override func doCommand(by selector: Selector) {
        guard keyTextAccumulator == nil, let event = unclaimedKey else { return }
        unclaimedKey = nil
        keyDown(with: event)
    }

    // MARK: Actions

    /// Its text size, cell, layer scale and gravity, drawable and bounds (`--ui-probe`).
    var metricsSummary: String {
        let f = renderer.fonts
        let regrids = Probe.running ? " regrids \(regridCount)" : ""
        return "font \(fontSize)pt \(f.familyName) cell \(f.cellWidth)x\(f.cellHeight)px scale \(f.scale) "
            + "layer \(metalLayer.contentsScale) gravity \(metalLayer.contentsGravity.rawValue) "
            + "drawable \(Int(metalLayer.drawableSize.width))x\(Int(metalLayer.drawableSize.height)) "
            + "bounds \(Int(bounds.width))x\(Int(bounds.height)) grid \(session.size.cols)x\(session.size.rows)" + regrids
    }

    /// The background its theme gives it, "#rrggbb" (`--ui-probe`).
    var backgroundHex: String {
        // Its values in the space it's in (sRGB, or Display P3 with window-colorspace).
        guard let cg = dimLayer.backgroundColor, cg.colorSpace?.model == .rgb,
              let c = cg.components, c.count >= 3 else { return "none" }
        return String(format: "#%02x%02x%02x", Int((c[0] * 255).rounded()), Int((c[1] * 255).rounded()), Int((c[2] * 255).rounded()))
    }

    /// The color space its drawable and dimming are in (`window-colorspace`), by name.
    var colorSpaceName: String {
        [metalLayer.colorspace?.name, dimLayer.backgroundColor?.colorSpace?.name]
            .map { ($0 as String?) ?? "none" }.joined(separator: " ")
    }

    /// For a view mirroring it (picture in picture, a floating pane): the same space.
    var drawableColorSpace: CGColorSpace? { metalLayer.colorspace }

    func adjustFontSize(by delta: Double) {
        fontSize = min(72, max(6, fontSize + CGFloat(delta)))
    }

    func resetFontSize() {
        fontSize = configFontSize ?? 13
    }

    func clearScreen() {
        session.clearScreen()
        setNeedsRender(force: true)
    }

    /// Turn off what a program that crashed or was killed left on: mouse
    /// reporting, focus reporting, bracketed paste, kitty's keyboard flags;
    /// and show the cursor it hid. The screen stays (that's Clear Screen).
    func resetInputModes() {
        session.resetInputModes()
        setNeedsRender(force: true)
    }

    func scroll(_ body: (TerminalSession) -> Void) {
        body(session)
        noteHandScroll()
        revealScroller = true
        setNeedsRender()
    }

    /// Bytes from a `text:`/`csi:`/`esc:` keybind, straight to the program.
    func sendInput(_ text: String) {
        guard !isReadOnly else { return }
        session.sendText(text)
        setNeedsRender()
    }

    // MARK: Edit menu

    /// Plain text, plus HTML with the colors for apps that paste rich text
    /// (Ghostty's copy_to_clipboard:mixed).
    @objc func copy(_ sender: Any?) {
        guard let text = session.selectedText(), !text.isEmpty else { return }
        let board = Self.clipboard
        board.clearContents()
        board.setString(text, forType: .string)
        if let html = session.selectedHTML() { board.setString(html, forType: .html) }
        shineCopied()
        // Copy mode: ⌘C copies as y does, and leaves.
        if copyMode != nil { endCopyMode(copied: text, written: true) }
    }

    /// `copy-shine`: a light sweeps what was just copied, as it was drawn.
    func shineCopied() {
        if renderer.shineSelection() { setNeedsRender(force: true) }
    }

    override func selectAll(_ sender: Any?) {
        session.selectAll()
        setNeedsRender(force: true)
    }

    // MARK: Mouse: reporting to programs, or selection

    private var pressedButtons = Set<Int>()

    /// How many mouse reports went to the program (the UI probe: a wheel
    /// with Control held is not one).
    private(set) var mouseReports = 0

    /// Programs that track the mouse get the events; Shift bypasses them so
    /// text can still be selected (Otty's default bypass modifier).
    private func reportsMouse(_ event: NSEvent) -> Bool {
        !isReadOnly && !isInMode && !event.modifierFlags.contains(.shift) && session.isMouseTracking
    }

    private func report(_ event: NSEvent, _ action: GhosttyMouseAction, button: GhosttyMouseButton?) {
        mouseReports += 1
        let p = convert(event.locationInWindow, from: nil)
        let scale = metalLayer.contentsScale
        let pad = padding
        let fonts = renderer.fonts
        var surface = GhosttyMouseEncoderSize()
        surface.screen_width = UInt32(bounds.width * scale)
        surface.screen_height = UInt32(bounds.height * scale)
        surface.cell_width = UInt32(fonts.cellWidth)
        surface.cell_height = UInt32(fonts.cellHeight)
        surface.padding_left = UInt32(pad.left * scale)
        surface.padding_top = UInt32(pad.top * scale)
        surface.padding_right = UInt32(pad.right * scale)
        surface.padding_bottom = UInt32(pad.bottom * scale)
        session.sendMouse(.init(action: action, button: button, mods: Self.mods(event.modifierFlags),
                                positionPx: CGPoint(x: p.x * scale, y: p.y * scale),
                                anyButtonPressed: !pressedButtons.isEmpty, surface: surface))
    }

    private static func button(_ event: NSEvent) -> GhosttyMouseButton {
        switch event.buttonNumber {
        case 0: GHOSTTY_MOUSE_BUTTON_LEFT
        case 1: GHOSTTY_MOUSE_BUTTON_RIGHT
        case 2: GHOSTTY_MOUSE_BUTTON_MIDDLE
        default: GHOSTTY_MOUSE_BUTTON_UNKNOWN
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pressCell = nil
        // ⌘-click opens a link, even in programs that track the mouse; ⇧⌘-click previews it.
        if event.modifierFlags.contains(.command), let link = link(at: event) {
            if event.modifierFlags.contains(.shift) { quickLook([link], folders: true) } else { open(link) }
            return
        }
        // A click ends hint mode; in copy mode it puts the cursor there (and,
        // selecting, the selection's end: no new selection starts).
        if hintsActive { endHintMode() }
        if let mode = copyMode, !event.modifierFlags.contains(.command) {
            moveCopyCursor(to: cell(at: event))
            if mode.selecting != .none { return }
        }
        if reportsMouse(event) {
            pressedButtons.insert(event.buttonNumber)
            report(event, GHOSTTY_MOUSE_ACTION_PRESS, button: Self.button(event))
            return
        }
        // Shift-click grows the selection to here (Shift also bypasses mouse reporting).
        if event.modifierFlags.contains(.shift), event.clickCount == 1, session.extendSelection(to: pointer(for: event)) {
            extendingSelection = true
            setNeedsRender(force: true)
            return
        }
        if event.clickCount == 1 { (pressCell, pressDragged) = (cell(at: event), false) }
        session.selectionGesture(.press, pointer(for: event))
        setNeedsRender(force: true)
    }

    override func mouseDragged(with event: NSEvent) {
        // What the press was decides the whole drag: Shift let go before the
        // button doesn't hand the rest of a selection to the program.
        if pressedButtons.contains(event.buttonNumber) {
            report(event, GHOSTTY_MOUSE_ACTION_MOTION, button: Self.button(event))
            return
        }
        // Copy mode selecting: the press only moved its cursor.
        if let mode = copyMode, mode.selecting != .none { return }
        if extendingSelection {
            _ = session.extendSelection(to: pointer(for: event))
            return setNeedsRender(force: true)
        }
        if let pressCell, cell(at: event) != pressCell { pressDragged = true }
        // ⌥-drag selects a rectangle (columns), as in Ghostty and Terminal.
        let direction = session.selectionGesture(.drag, pointer(for: event), rectangle: event.modifierFlags.contains(.option))
        autoscroll(direction, event)
        setNeedsRender(force: true)
    }

    override func mouseUp(with event: NSEvent) {
        stopAutoscroll()
        if pressedButtons.remove(event.buttonNumber) != nil {
            report(event, GHOSTTY_MOUSE_ACTION_RELEASE, button: Self.button(event))
            return
        }
        if let mode = copyMode, mode.selecting != .none { return }
        if extendingSelection {
            extendingSelection = false
            if copyOnSelect { copy(nil) }
            return
        }
        session.selectionGesture(.release, pointer(for: event))
        setNeedsRender(force: true)
        if copyOnSelect { copy(nil) }
        // A plain click in the command being typed: the shell's cursor goes there.
        if let pressCell, !pressDragged, event.clickCount == 1,
           event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty {
            clickToMove(pressCell)
        }
        pressCell = nil
    }

    // MARK: Selection autoscroll (dragging past the top or bottom)

    private var extendingSelection = false
    private var autoscrollTimer: Timer?
    private var autoscrollDirection = TerminalSession.Autoscroll.none
    private var lastDrag: NSEvent?

    /// A selection being dragged past an edge is scrolling (the UI probe).
    var isAutoscrolling: Bool { autoscrollTimer != nil }

    private func autoscroll(_ direction: TerminalSession.Autoscroll, _ event: NSEvent) {
        lastDrag = event
        autoscrollDirection = direction
        guard direction != .none else { return stopAutoscroll() }
        guard autoscrollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.autoscrollTick() }
        RunLoop.main.add(timer, forMode: .common)
        autoscrollTimer = timer
    }

    private func autoscrollTick() {
        guard let event = lastDrag, autoscrollDirection != .none else { return stopAutoscroll() }
        // Faster the further past the edge the pointer is.
        let p = convert(event.locationInWindow, from: nil)
        let past = autoscrollDirection == .up ? -p.y : p.y - bounds.height
        let rows = max(1, min(8, Int(past / max(1, cellSizePoints.height)) + 1))
        session.selectionAutoscroll(autoscrollDirection, rows: rows, pointer(for: event),
                                    rectangle: event.modifierFlags.contains(.option))
        setNeedsRender(force: true)
    }

    private func stopAutoscroll() {
        autoscrollTimer?.invalidate()
        autoscrollTimer = nil
        autoscrollDirection = .none
    }

    override func rightMouseDown(with event: NSEvent) {
        // Not reported to the program: AppKit shows `menu(for:)`.
        guard reportsMouse(event) else { return super.rightMouseDown(with: event) }
        pressedButtons.insert(event.buttonNumber)
        report(event, GHOSTTY_MOUSE_ACTION_PRESS, button: Self.button(event))
    }

    override func rightMouseUp(with event: NSEvent) {
        guard pressedButtons.remove(event.buttonNumber) != nil else { return super.rightMouseUp(with: event) }
        report(event, GHOSTTY_MOUSE_ACTION_RELEASE, button: Self.button(event))
    }

    override func otherMouseDown(with event: NSEvent) {
        guard reportsMouse(event) else { return }
        pressedButtons.insert(event.buttonNumber)
        report(event, GHOSTTY_MOUSE_ACTION_PRESS, button: Self.button(event))
    }

    override func otherMouseUp(with event: NSEvent) {
        guard pressedButtons.remove(event.buttonNumber) != nil else { return }
        report(event, GHOSTTY_MOUSE_ACTION_RELEASE, button: Self.button(event))
    }

    override func rightMouseDragged(with event: NSEvent) { mouseMotion(event) }
    override func otherMouseDragged(with event: NSEvent) { mouseMotion(event) }
    override func mouseMoved(with event: NSEvent) {
        mouseMotion(event)
        focusUnderPointer()  // back from a dialog or another app, the pointer already over it
    }

    /// Hover and non-left drags matter only to programs tracking the mouse;
    /// the encoder drops motion the program's mode didn't ask for.
    private func mouseMotion(_ event: NSEvent) {
        updateHoveredLink(event)
        guard reportsMouse(event) else { return }
        report(event, GHOSTTY_MOUSE_ACTION_MOTION, button: pressedButtons.isEmpty ? nil : Self.button(event))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow,
                                                               .inVisibleRect], owner: self, userInfo: nil))
    }

    // MARK: Links (⌘-hover underlines, ⌘-click opens)

    private var hoveredLink: TerminalLink?

    func cell(at event: NSEvent) -> (col: Int, row: Int) {
        let p = convert(event.locationInWindow, from: nil)
        let cell = cellSizePoints, pad = padding
        return (Int(floor((p.x - pad.left) / cell.width)), Int(floor((p.y - pad.top + smoothOffset) / cell.height)))
    }

    private func link(at event: NSEvent) -> TerminalLink? {
        let (col, row) = cell(at: event)
        return session.link(atCol: col, row: row)
    }

    /// Pressing or releasing ⌘ over a link shows or hides it without a move.
    private func modifiersChangedForLinks(_ event: NSEvent) {
        guard let window, window.isKeyWindow else { return }
        let location = window.mouseLocationOutsideOfEventStream
        guard bounds.contains(convert(location, from: nil)),
              let moved = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: event.modifierFlags,
                                             timestamp: event.timestamp, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        else { return }
        updateHoveredLink(moved)
    }

    private func updateHoveredLink(_ event: NSEvent) {
        // Hint mode underlines its targets: hovering leaves them be.
        guard !hintsActive else { return }
        let link = event.modifierFlags.contains(.command) ? link(at: event) : nil
        guard link != hoveredLink else { return }
        hoveredLink = link
        renderer.linkSpans = link?.spans ?? []
        if link != nil { NSCursor.pointingHand.set() } else { NSCursor.iBeam.set() }
        showLinkPreview(link)
        setNeedsRender(force: true)
    }

    // MARK: Link to a host

    /// "Reconnecting to host…" over a pane whose host is out of reach (shown
    /// after a moment, so a quick connect doesn't flash it).
    private lazy var linkBanner: NSView = {
        let pill = NSVisualEffectView()
        pill.material = .hudWindow
        pill.blendingMode = .withinWindow
        pill.state = .active
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 14
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        spinner.setAccessibilityElement(false)  // the words beside it say it
        let label = NSTextField(labelWithString: "")
        label.font = Typeface.ui(12, .medium)
        label.tag = 1
        // Why it can't connect, from ssh, and a way to try again.
        let detail = NSTextField(wrappingLabelWithString: "")
        detail.font = Typeface.ui(11)
        detail.textColor = .secondaryLabelColor
        detail.maximumNumberOfLines = 3
        detail.preferredMaxLayoutWidth = 360
        detail.tag = 2
        detail.isHidden = true
        let retry = NSButton(title: "Try Again", target: self, action: #selector(retryLink(_:)))
        retry.bezelStyle = .rounded
        retry.controlSize = .small
        retry.tag = 3
        retry.isHidden = true
        let texts = NSStackView(views: [label, detail])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        let stack = NSStackView(views: [spinner, texts, retry])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: pill.leadingAnchor), stack.trailingAnchor.constraint(equalTo: pill.trailingAnchor),
            stack.topAnchor.constraint(equalTo: pill.topAnchor), stack.bottomAnchor.constraint(equalTo: pill.bottomAnchor),
        ])
        pill.isHidden = true
        pill.alphaValue = 0
        addSubview(pill)
        pill.layer?.zPosition = 3
        return pill
    }()
    private var linkBannerWork: DispatchWorkItem?
    /// The banner says the link is down (shown, or fading in): not its
    /// view's isHidden, which a fade-out cut short by the link dropping
    /// again leaves false at alpha 0.
    private var linkBannerShown = false

    /// What the banner says, for VoiceOver: once for the window in front,
    /// however many of its panes show the same banner (a host's, liberttyd's).
    private func announceLink(_ text: String, from element: Any) {
        guard AccessibilityNews.isInFront(self) else { return }
        AccessibilityNews.announce(text, from: element, once: 2)
    }

    func updateLinkBanner() {
        linkBannerWork?.cancel()
        guard !session.linkUp else {
            guard linkBannerShown else { return }
            linkBannerShown = false
            // It was saying so: VoiceOver hears the link is back.
            announceLink(L10n.t("Connected"), from: self)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = Motion.duration(Motion.hover)
                linkBanner.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                if self?.session.linkUp != false { self?.linkBanner.isHidden = true }
            })
            return
        }
        // Shown only if the link stays down a moment: a newer liberttyd
        // taking over is over before anyone would read it.
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.session.linkUp else { return }
            if let host = self.session.host { self.fillLinkBanner(host) } else { self.fillLocalBanner() }
            self.layoutLinkBanner()
            let appeared = !self.linkBannerShown
            self.linkBannerShown = true
            self.linkBanner.isHidden = false
            if appeared, let said = (self.linkBanner.viewWithTag(1) as? NSTextField)?.stringValue {
                self.announceLink(said, from: self.linkBanner)
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Motion.duration(Motion.hover)
                self.linkBanner.animator().alphaValue = 1
            }
        }
        linkBannerWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// This Mac's liberttyd went away (it crashed, or was killed): the
    /// program may still be running in a new one or may be gone; the window
    /// keeps trying for a while (GoRex's "Lost the connection").
    private func fillLocalBanner() {
        (linkBanner.viewWithTag(1) as? NSTextField)?.stringValue = L10n.t("Lost the connection to the session server — reconnecting…")
        if let detail = linkBanner.viewWithTag(2) as? NSTextField {
            detail.stringValue = L10n.t("What you type isn't sent until it's back.")
            detail.isHidden = false
        }
        linkBanner.viewWithTag(3)?.isHidden = true
    }

    private var linkBannerTimer: Timer?

    /// What the banner says (refreshed while it shows: ssh's answer comes later).
    private func fillLinkBanner(_ host: RemoteHost) {
        let stuck = host.needsUser
        let label = linkBanner.viewWithTag(1) as? NSTextField
        let before = label?.stringValue
        label?.stringValue = String(format: L10n.t(stuck ? "Can't connect to %@"
            : session.hasConnectedOnce ? "Reconnecting to %@…" : "Connecting to %@…"), host.destination)
        // Connecting turned to can't (ssh answered): said, once.
        if linkBannerShown, let label, before != label.stringValue { announceLink(label.stringValue, from: linkBanner) }
        let why = (host.lastError as? LocalizedError)?.errorDescription ?? host.lastError.map { "\($0)" }
        if let detail = linkBanner.viewWithTag(2) as? NSTextField {
            detail.stringValue = why ?? ""
            detail.isHidden = why == nil
        }
        linkBanner.viewWithTag(3)?.isHidden = !stuck
        if linkBannerTimer == nil {
            linkBannerTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
                guard let self, let host = self.session.host, !self.session.linkUp else {
                    timer.invalidate()
                    self?.linkBannerTimer = nil
                    return
                }
                self.fillLinkBanner(host)
                self.layoutLinkBanner()
            }
        }
    }

    @objc private func retryLink(_ sender: Any?) {
        guard let host = session.host, !diagnosingRetry else { return }
        // Something to fix first (a changed host key, an agent without a key
        // for it): asked, then tried again. A host that was out of reach is
        // simply tried again. What ssh uses for the host takes a subprocess
        // to find out, so the answer comes back here; a second click
        // meanwhile waits for it.
        let errors = host.lastSSHErrors
        diagnosingRetry = true
        SSHRecovery.diagnose(errors, destination: host.destination) { [weak self] problem in
            self?.diagnosingRetry = false
            func again() {
                host.retry()
                guard let self, let host = self.session.host else { return }
                self.fillLinkBanner(host)
                self.layoutLinkBanner()
            }
            guard let problem, problem.needsUser else { return again() }
            SSHRecovery.offer(problem, destination: host.destination, errors: errors, in: self?.window, retry: again)
        }
    }

    /// Retry's diagnosis is under way.
    private var diagnosingRetry = false

    private func layoutLinkBanner() {
        guard !linkBanner.isHidden || linkBannerWork != nil else { return }
        let size = linkBanner.fittingSize
        linkBanner.frame = NSRect(x: (bounds.width - size.width) / 2, y: 12, width: size.width, height: size.height)
    }

    /// Where a link goes, at the pane's bottom left (as a browser shows it):
    /// a program's OSC 8 link may say one thing and point elsewhere.
    private lazy var linkPreview: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.font = Typeface.ui(11)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.wantsLayer = true
        label.drawsBackground = true
        label.layer?.cornerRadius = 5
        label.isHidden = true
        addSubview(label)
        label.layer?.zPosition = 2
        return label
    }()

    /// The keys of a sequence under way (`ctrl+b`, waiting for its next key),
    /// at the pane's bottom right: nothing times out, so a prefix pressed by
    /// mistake would otherwise look like a key that went nowhere.
    private lazy var pendingKeysLabel: NSTextField = {
        let label = PassThroughLabel(labelWithString: "")
        label.font = Typeface.ui(11, .medium)
        label.textColor = .labelColor
        label.wantsLayer = true
        label.drawsBackground = true
        label.layer?.cornerRadius = 5
        label.isHidden = true
        addSubview(label)
        label.layer?.zPosition = 2
        return label
    }()
    /// It's on screen (asked instead of the tag: asking makes it).
    private var showsPendingKeys = false

    // Copy mode, hint mode, which-key hints, a click at the prompt
    // (TerminalView+Modes.swift).
    var copyMode: CopyMode?
    /// Hint mode is on: these are labeled, and this much of a label typed.
    var hintsActive = false
    var hints: [HintTarget] = []
    var hintTyped = ""
    /// What the hints were found in: the viewport's place and the grid's
    /// size; when it moves on, they're found again.
    var hintPlace: [Int] = []
    lazy var hintOverlay: NSView = {
        let overlay = PassThroughView()
        overlay.wantsLayer = true
        overlay.layer?.zPosition = 2
        overlay.isHidden = true
        addSubview(overlay)
        return overlay
    }()
    /// The mode the pane is in ("Copy Mode", "Hints"), at its bottom right;
    /// made the first time there's one to show.
    var modeTagView: NSTextField?
    var modeTag: NSTextField {
        if let modeTagView { return modeTagView }
        let label = PassThroughLabel(labelWithString: "")
        label.font = Typeface.ui(11, .medium)
        label.textColor = .labelColor
        label.wantsLayer = true
        label.drawsBackground = true
        label.layer?.cornerRadius = 5
        label.isHidden = true
        addSubview(label)
        label.layer?.zPosition = 2
        modeTagView = label
        return label
    }
    var keyHints: KeyHintsView?
    var keyHintsTimer: Timer?
    /// The keys of the sequence under way, for which-key hints.
    var pendingSequence: [Trigger] = []
    /// A left click: the cell it went down on, and whether it was dragged off it.
    var pressCell: (col: Int, row: Int)?
    var pressDragged = false
    /// Keys pressed in copy or hint mode, not yet let go.
    var modeKeys = Set<UInt16>()
    /// When the hints were last found (streaming output finds them again at most so often).
    var hintsFoundAt: CFTimeInterval = 0
    /// A look for them again is due (output moved them on too soon after the last).
    var hintsRefreshDue = false
    /// Puts away a word flashed on the mode tag ("Copied").
    var modeTagFlash: Timer?
    var pendingKeysLabelHeight: CGFloat { pendingKeysLabel.frame.height }

    /// A tag's ground (the name tag's, the link preview's, the pending keys'),
    /// in the appearance the pane has now: a color with its alpha changed is
    /// resolved once (in the system's appearance, when made), while the
    /// tag's text follows the pane's — light on light, with a dark window
    /// theme on a light system. Taken as the tag is shown, and again when
    /// the appearance changes under it.
    func updateGround(of tag: NSTextField, alpha: CGFloat) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            tag.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(alpha)
        }
    }

    /// What the pending-keys tag shows now (the UI probe): nil when hidden.
    var pendingKeysShown: String? { showsPendingKeys ? pendingKeysLabel.stringValue : nil }

    /// How well it reads (the UI probe): nil when hidden.
    var pendingKeysContrast: Double? { showsPendingKeys ? contrast(of: pendingKeysLabel) : nil }

    /// Where the link under ⌘ goes, as its tag says, and how well that
    /// reads (the UI probe): nil when hidden.
    var linkPreviewShown: String? { hoveredLink == nil || linkPreview.isHidden ? nil : linkPreview.stringValue }
    var linkPreviewContrast: Double? { linkPreviewShown == nil ? nil : contrast(of: linkPreview) }

    /// What the name tag says and how well that reads (the UI probe): nil when hidden.
    var nameTagShown: String? { nameTagLabel.isHidden ? nil : nameTagLabel.stringValue }
    var nameTagContrast: Double? { nameTagShown == nil ? nil : contrast(of: nameTagLabel) }

    /// How well a tag's text reads on its ground: their WCAG contrast, as
    /// this pane's appearance resolves them, the text's own alpha over the
    /// ground (secondary text is a part-clear black or white).
    func contrast(of tag: NSTextField) -> Double? {
        var ratio: Double?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let text = tag.textColor?.usingColorSpace(.sRGB),
                  let ground = tag.backgroundColor?.usingColorSpace(.sRGB) else { return }
            func byte(_ v: CGFloat) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
            let alpha = text.alphaComponent
            func over(_ t: CGFloat, _ g: CGFloat) -> UInt8 { byte(t * alpha + g * (1 - alpha)) }
            let onGround = RGB(over(text.redComponent, ground.redComponent), over(text.greenComponent, ground.greenComponent),
                               over(text.blueComponent, ground.blueComponent))
            ratio = onGround.contrast(with: RGB(byte(ground.redComponent), byte(ground.greenComponent), byte(ground.blueComponent)))
        }
        return ratio
    }

    private func layoutPendingKeys() {
        let size = pendingKeysLabel.fittingSize
        let width = min(size.width, max(0, bounds.width - 12))
        pendingKeysLabel.frame = NSRect(x: bounds.width - width - 18, y: bounds.height - size.height - 6,
                                        width: width, height: size.height)
    }

    /// ⌘ over the cell at `col`, `row` (the UI probe): as a mouse moved there would.
    func commandHover(col: Int, row: Int) {
        guard let window else { return }
        let cell = cellSizePoints, pad = padding
        let point = convert(CGPoint(x: pad.left + (CGFloat(col) + 0.5) * cell.width,
                                    y: pad.top + (CGFloat(row) + 0.5) * cell.height - smoothOffset), to: nil)
        guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: .command, timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 0, pressure: 0) else { return }
        updateHoveredLink(event)
    }

    /// The UI probe: ⌘-click (⇧⌘ with `shift`) the cell at `col`, `row`.
    func commandClick(col: Int, row: Int, shift: Bool) {
        guard let window else { return }
        let cell = cellSizePoints, pad = padding
        let point = convert(CGPoint(x: pad.left + (CGFloat(col) + 0.5) * cell.width,
                                    y: pad.top + (CGFloat(row) + 0.5) * cell.height - smoothOffset), to: nil)
        guard let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                             modifierFlags: shift ? [.command, .shift] : .command, timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: 1) else { return }
        mouseDown(with: event)
    }

    /// What the image peek shows now (the UI probe).
    var peekedImage: String? { imagePeek.isHidden ? nil : imagePeek.showing.map { ($0.path as NSString).lastPathComponent } }

    /// The image a ⌘-hovered path names, beside it (Kero's peek).
    private lazy var imagePeek: ImagePeek = {
        let peek = ImagePeek()
        addSubview(peek)
        return peek
    }()

    /// Where a link's first span is, in this view.
    private func rect(of link: TerminalLink) -> CGRect {
        guard let span = link.spans.first else { return .zero }
        let cell = cellSizePoints, pad = padding
        return CGRect(x: pad.left + CGFloat(span.columns.lowerBound) * cell.width,
                      y: pad.top + CGFloat(span.row) * cell.height - smoothOffset,
                      width: CGFloat(span.columns.count) * cell.width, height: cell.height)
    }

    // MARK: Quick Look (⌘Y, ⇧⌘-click)

    private var quickLook: QuickLookPreview?
    /// What the last Quick Look listed: a probe shows no panel (it would come forward).
    private(set) var quickLookTitles: [String]?

    /// ⌘Y: every file and web page on screen in the Quick Look panel, or
    /// the panel closed again. False when the screen names nothing to preview.
    @discardableResult
    func toggleQuickLook() -> Bool {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible,
           (panel.currentController as AnyObject?) === self {
            panel.orderOut(nil)
            return true
        }
        return quickLook(session.visibleLinks(), folders: false)
    }

    /// The panel over `links` (`folders`: a folder too, as one asked for by a click).
    @discardableResult
    private func quickLook(_ links: [TerminalLink], folders: Bool) -> Bool {
        let preview = QuickLookPreview(links, remote: session.host != nil, folders: folders) { [weak self] link in
            guard let self, let window = self.window else { return .zero }
            return window.convertToScreen(self.convert(self.rect(of: link), to: nil))
        }
        guard !preview.items.isEmpty else {
            NSSound.beep()
            return false
        }
        // The link's underline and tag go, as when it opens.
        hoveredLink = nil
        renderer.linkSpans = []
        showLinkPreview(nil)
        setNeedsRender(force: true)
        if Probe.running {
            quickLookTitles = preview.titles
            return true
        }
        guard let panel = QLPreviewPanel.shared() else { return false }
        if panel.isVisible, (panel.currentController as AnyObject?) === self {
            quickLook?.finish()
            quickLook = preview
            panel.dataSource = preview
            panel.delegate = preview
            panel.reloadData()
            panel.currentPreviewItemIndex = preview.startIndex
        } else {
            quickLook = preview
            // Showing another pane's items already: the panel asks who's in front now.
            if panel.isVisible { panel.updateController() } else { panel.makeKeyAndOrderFront(nil) }
        }
        return true
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { quickLook != nil }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = quickLook
        panel.delegate = quickLook
        panel.reloadData()
        panel.currentPreviewItemIndex = quickLook?.startIndex ?? 0
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        quickLook?.finish()
        quickLook = nil
    }

    private func showLinkPreview(_ link: TerminalLink?) {
        if let link, session.host == nil, let file = ImagePeek.imageFile(link) {
            imagePeek.show(file, near: rect(of: link))
        } else if imagePeek.showing != nil {
            imagePeek.hide()
        }
        guard let link else { linkPreview.isHidden = true; return }
        linkPreview.stringValue = " " + link.url + " "
        let size = linkPreview.fittingSize
        linkPreview.frame = NSRect(x: 6, y: bounds.height - size.height - 6,
                                   width: min(size.width, bounds.width - 12), height: size.height)
        updateGround(of: linkPreview, alpha: 0.92)
        linkPreview.isHidden = false
    }

    /// Opening the file would run code rather than show a document: an app,
    /// an installer, a script Terminal runs, or any other executable file.
    static func wouldRun(_ url: URL) -> Bool {
        let path = url.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return false }
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
        let running: [UTType] = [.application, .applicationBundle, .executable, .unixExecutable, .shellScript]
        if let type, running.contains(where: { type.conforms(to: $0) }) { return true }
        if ["command", "tool", "terminal", "pkg", "mpkg", "workflow", "action", "prefpane", "jar", "scpt", "dmg"]
            .contains(url.pathExtension.lowercased()) { return true }
        return !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: path)
    }

    /// Web and mail links go to their apps; text files open in Libertty; a
    /// program's link with any other scheme asks first (or doesn't, or never
    /// opens: `app-links`), and one to a file that would run (an app, an
    /// installer, an executable) always asks.
    func open(_ link: TerminalLink) {
        hoveredLink = nil
        renderer.linkSpans = []
        showLinkPreview(nil)
        setNeedsRender(force: true)
        guard let url = URL(string: link.url) ?? URL(string: link.url.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? ""),
              let scheme = url.scheme?.lowercased() else { return NSSound.beep() }
        if scheme == "file" {
            // OSC 8 file links carry a hostname: only this machine's open.
            if let host = url.host, !host.isEmpty, host != "localhost",
               TerminalSession.path(fromPwd: "file://\(host)/") == nil { return NSSound.beep() }
            // ⌥⌘-click: beside the terminal instead of in a tab.
            if DocumentView.canShow(url), let onOpenDocument {
                return onOpenDocument(url, link.line, NSApp.currentEvent?.modifierFlags.contains(.option) == true)
            }
            if !Self.wouldRun(url) {
                Self.openOutside(url)
                return
            }
        }
        // In a pane running on a host, a link to that machine's own
        // localhost is a port there, not one here: carry it over the host's
        // ssh connection and open what answers on this Mac.
        if let host = session.host, PortForward.isLoopback(url) {
            return forward(url, on: host, beside: NSApp.currentEvent?.modifierFlags.contains(.option) == true)
        }
        if ["http", "https"].contains(scheme), NSApp.currentEvent?.modifierFlags.contains(.option) == true, let onOpenDocument {
            // ⌥⌘-click: the page beside the terminal (a dev server next to its log).
            return onOpenDocument(url, nil, true)
        }
        if ["http", "https", "mailto", "ftp"].contains(scheme) {
            Self.openOutside(url)
            return
        }
        // A link to another app (vscode:, slack:): as `app-links` says. A
        // file that would run asks whatever it says.
        if scheme != "file" {
            switch ConfigStore.shared.config.appLinks {
            case .allow: Self.openOutside(url); return
            case .deny: NSSound.beep(); return
            case .ask: break
            }
        }
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = scheme == "file" ? "Run this?" : "Open this link?"
        alert.informativeText = scheme == "file"
            ? "\(url.path)\n\nA program's output linked to it; opening it would run it." : link.url
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { Self.openOutside(url) }
        }
    }

    /// A link that leaves Libertty goes to its app — except in a probe,
    /// which notes it (`openedOutside`) rather than start a browser or
    /// another app on the machine running the tests.
    static func openOutside(_ url: URL) {
        if Probe.running { return openedOutside.append(url.absoluteString) }
        NSWorkspace.shared.open(url)
    }
    nonisolated(unsafe) static var openedOutside: [String] = []

    /// A dev server's link in a host's pane (`http://localhost:5173/`): ask
    /// that host's ssh connection to carry the port, then open the page at
    /// the address this Mac can reach — beside the terminal for ⌥⌘-click,
    /// as a local link would. The forward stays until the host's last
    /// window closes; Settings ▸ Remote Hosts lists it and closes it.
    private func forward(_ url: URL, on host: RemoteHost, beside: Bool) {
        let openDocument = onOpenDocument
        PortForwarder.open(url, on: host, window: window) { here in
            if beside, let openDocument { openDocument(here, nil, true) } else { NSWorkspace.shared.open(here) }
        }
    }

    /// Opens a text file from a link in a tab (or beside the pane), at a line if given (set by the window).
    var onOpenDocument: ((URL, Int?, Bool) -> Void)?

    private func pointer(for event: NSEvent) -> TerminalSession.Pointer {
        let p = convert(event.locationInWindow, from: nil)
        let cell = cellSizePoints
        let pad = padding
        let scale = metalLayer.contentsScale
        return .init(col: Int(floor((p.x - pad.left) / cell.width)),
                     row: Int(floor((p.y - pad.top + smoothOffset) / cell.height)),
                     positionPx: CGPoint(x: p.x * scale, y: (p.y + smoothOffset) * scale),
                     cellWidthPx: renderer.fonts.cellWidth,
                     paddingLeftPx: Int(pad.left * scale),
                     surfaceHeightPx: Int(bounds.height * scale))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
        // The close button is a control, not text: the normal arrow there.
        if showsCloseButton, !closeButton.isHidden { addCursorRect(closeButton.frame, cursor: .arrow) }
    }

    @objc func paste(_ sender: Any?) {
        guard !isReadOnly else { return }
        // A paste is for the program: out of copy or hint mode first.
        if copyMode != nil { endCopyMode() }
        if hintsActive { endHintMode() }
        // On another machine, files and a screenshot go there first (RemoteUpload).
        if session.host != nil, pasteRemotely(.general) { return }
        let text: String
        switch PasteContent.read(.general, allowsImage: session.host == nil) {
        case .text(let t): text = t
        case .paths(let paths):
            // Files' paths, or a pasted image's: one quoted word each, nothing to confirm.
            if session.paste(paths, allowUnsafe: true) == .pasted {
                session.hasUnsentTyping = true
                setNeedsRender()
            }
            return
        case .nothing: return
        }
        switch session.paste(text, allowUnsafe: false) {
        case .needsConfirmation:
            confirmUnsafePaste(text)
        case .pasted:
            session.hasUnsentTyping = true
            setNeedsRender()
        case .nothing:
            break
        }
    }

    /// Edit ▸ Paste and Match Style (⌥⇧⌘V): the clipboard as plain text only,
    /// whatever styling or files it carries; pasted as Paste pastes it.
    @objc func pasteMatchingStyle(_ sender: Any?) {
        guard !isReadOnly, let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        if copyMode != nil { endCopyMode() }
        if hintsActive { endHintMode() }
        switch session.paste(text, allowUnsafe: false) {
        case .needsConfirmation: confirmUnsafePaste(text)
        case .pasted:
            session.hasUnsentTyping = true
            setNeedsRender()
        case .nothing: break
        }
    }

    private func confirmUnsafePaste(_ text: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Paste text that may run commands?"
        let lines = text.split(whereSeparator: \.isNewline).count
        alert.informativeText = "The clipboard has \(lines) line\(lines == 1 ? "" : "s"). "
            + "Pasting it may run each line as a command."
        alert.addButton(withTitle: "Paste")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            if self.session.paste(text, allowUnsafe: true) == .pasted { self.session.hasUnsentTyping = true }
            self.setNeedsRender()
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(contextAction(_:)), let action = (item.representedObject as? ActionBox)?.action {
            switch action {
            case .copyToClipboard: return session.selectedText()?.isEmpty == false
            case .forkConversation:
                return (window?.windowController as? TerminalWindowController)?.whyNotFork(self) == nil
            case .pasteFromClipboard: return !isReadOnly && PasteContent.canPaste(.general)
            case .insertFile, .insertPhoto: return !isReadOnly
            default: return true
            }
        }
        if item.action == #selector(paste(_:)) {
            return PasteContent.canPaste(.general)
        }
        if item.action == #selector(pasteMatchingStyle(_:)) {
            return !isReadOnly && !(NSPasteboard.general.string(forType: .string) ?? "").isEmpty
        }
        if item.action == #selector(copy(_:)) {
            return session.selectedText() != nil
        }
        return true
    }

    // MARK: Scrolling

    override func scrollWheel(with event: NSEvent) {
        // ⌃ and the wheel: the text's size, never the program's (a
        // program tracking the mouse gets a modified wheel report otherwise;
        // see ctrl-scroll-zoom).
        if zoomsOnControlScroll, event.modifierFlags.contains(.control) {
            let steps = zoomScroll.steps(delta: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                                         momentum: !event.momentumPhase.isEmpty, rowHeight: cellSizePoints.height)
            if steps != 0 { adjustFontSize(by: steps) }
            return
        }
        if sidebarSwipeScroll(event) { return }
        let rowHeight = cellSizePoints.height
        if smoothScrolling, event.hasPreciseScrollingDeltas, !reportsMouse(event), !session.isAlternateScreen {
            return smoothScroll(by: event.scrollingDeltaY, rowHeight: rowHeight)
        }
        let rows: Int
        if event.hasPreciseScrollingDeltas {
            // Trackpad: follow the fingers directly, no added easing.
            scrollRemainder += event.scrollingDeltaY
            rows = Int((scrollRemainder / rowHeight).rounded(.towardZero))
            scrollRemainder -= CGFloat(rows) * rowHeight
        } else {
            rows = Int(event.scrollingDeltaY.rounded()) * 3
        }
        guard rows != 0 else { return }

        if reportsMouse(event) {
            // Wheel up/down are buttons 4/5, one press per row.
            let button = rows > 0 ? GHOSTTY_MOUSE_BUTTON_FOUR : GHOSTTY_MOUSE_BUTTON_FIVE
            for _ in 0..<abs(rows) { report(event, GHOSTTY_MOUSE_ACTION_PRESS, button: button) }
            return
        }
        if session.isAlternateScreen, !isReadOnly, !isInMode {
            // Full-screen programs without mouse tracking (less, man): the
            // wheel scrolls their content via arrow keys, as alternate scroll mode does.
            let key = rows > 0 ? GHOSTTY_KEY_ARROW_UP : GHOSTTY_KEY_ARROW_DOWN
            for _ in 0..<abs(rows) {
                session.send(.init(action: GHOSTTY_KEY_ACTION_PRESS, key: key, mods: 0, consumedMods: 0,
                                   text: nil, unshiftedCodepoint: 0, composing: false))
            }
            return
        }
        session.scroll(rows: -rows)
        noteHandScroll()
        revealScroller = true
        setNeedsRender()
    }

    /// The view was scrolled by hand (the wheel, the trackpad, a scrolling
    /// keybind): in copy mode, leaving it then leaves the view where it was
    /// put, rather than going back to where copy mode began.
    func noteHandScroll() { copyMode?.keepsViewOnLeaving = true }

    /// A trackpad moves the content by points: whole rows scroll the
    /// viewport, the rest moves the picture (the renderer shows the row
    /// below peeking in). The ends of the history stop it at a row edge.
    private func smoothScroll(by delta: CGFloat, rowHeight: CGFloat) {
        guard rowHeight > 0 else { return }
        var position = smoothOffset - delta
        let rows = Int(floor(position / rowHeight))
        position -= CGFloat(rows) * rowHeight
        if rows != 0 {
            let before = session.scrollbar.offset
            session.scroll(rows: rows)
            noteHandScroll()
            if Int64(session.scrollbar.offset) - Int64(before) != Int64(rows) { position = 0 }
            revealScroller = true
        }
        if session.scrollbar.atBottom { position = 0 }
        setSmoothOffset(position)
        setNeedsRender()
    }

    private func setSmoothOffset(_ points: CGFloat) {
        smoothOffset = points
        renderer?.pixelOffset = Float(points * metalLayer.contentsScale)
    }

    // MARK: NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        unmarkText()
        if keyTextAccumulator != nil {
            keyTextAccumulator?.append(text)
        } else {
            // Text not tied to a key event (e.g. emoji picker, dictation).
            if !isReadOnly {
                session.hasUnsentTyping = true
                session.sendText(text)
                broadcastPeers?().filter { !$0.isReadOnly }.forEach { $0.session.sendText(text) }
            }
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let s = string as? NSAttributedString {
            markedText = NSMutableAttributedString(attributedString: s)
        } else {
            markedText = NSMutableAttributedString(string: string as? String ?? "")
        }
        renderer.preedit = markedText.string
        setNeedsRender(force: true)
    }

    func unmarkText() {
        markedText.mutableString.setString("")
        if !renderer.preedit.isEmpty {
            renderer.preedit = ""
            setNeedsRender(force: true)
        }
    }

    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }

    func markedRange() -> NSRange {
        markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange(location: NSNotFound, length: 0)
    }

    func hasMarkedText() -> Bool { markedText.length > 0 }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    /// Where the IME candidate window goes: at the terminal cursor.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let rect = caretScreenRect
        announcedCaretRect = rect
        return rect
    }

    /// The cursor's cell on the screen: where the input method's candidates
    /// and the system's input-source indicator (Caps Lock, 中/A) go.
    var caretScreenRect: NSRect {
        guard let window else { return .zero }
        let cell = cellSizePoints
        let p = padding
        let pos = session.cursorPosition
        let local = NSRect(x: p.left + CGFloat(pos.x) * cell.width, y: p.top + CGFloat(pos.y) * cell.height - smoothOffset,
                           width: cell.width, height: cell.height)
        return window.convertToScreen(convert(local, to: nil))
    }

    /// What the system last heard of it, or was last told to ask for again (`--ui-probe`).
    private(set) var announcedCaretRect = NSRect.zero

    /// The system asks where the cursor is when a pane takes the keyboard and
    /// not again by itself: its input-source indicator (and an input method
    /// that keeps what it heard) stayed where the cursor was then — a new
    /// split's pane mid-way through sliding in, before its prompt. Told that
    /// it moved, it asks again.
    private func tellCaret() {
        guard window?.firstResponder === self else { return }
        let rect = caretScreenRect
        guard rect != announcedCaretRect else { return }
        announcedCaretRect = rect
        inputContext?.invalidateCharacterCoordinates()
    }

    /// Something that may have moved the cursor on the screen: output or
    /// anything else to draw (`setNeedsRender`), the pane's place or size in
    /// its split, its window dragged. Looked at a moment later, once for all
    /// that happen meanwhile (a flood of output tells the system 20 times a
    /// second at most, not at each frame) — and so always after the last of them.
    private func caretMayHaveMoved() {
        guard !caretCheckPending, window?.firstResponder === self else { return }
        caretCheckPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            self.caretCheckPending = false
            self.tellCaret()
        }
    }

    private var caretCheckPending = false

    @objc private func windowMoved(_ note: Notification) { caretMayHaveMoved() }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        caretMayHaveMoved()
    }

    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
}

/// A label over the terminal that clicks go through: the pane under it
/// takes them (focus, selection, a program's mouse), as if it weren't there.
final class PassThroughLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A pane's grip (beside its × on hover): pressing it starts the pane's drag
/// at once — no click to wait for, as a button would.
final class PaneGrip: NSView {
    var onPress: ((NSEvent) -> Void)?
    private let icon = NSImageView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 11
        icon.image = LineIcons.image("arrow.up.and.down.and.arrow.left.and.right", pointSize: 9.5, weight: .semibold, description: "Move Pane")
        icon.contentTintColor = .secondaryLabelColor
        addSubview(icon)
        // Only a drag does anything here (VoiceOver moves a pane by the
        // Move Pane commands): it isn't offered as a button that does nothing.
        icon.hideFromAccessibility()
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        icon.frame = bounds
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?(event) }
}
