import AppKit
import SwiftUI
import KubaiIcons

/// The interface's icons: [Kubai Icons](https://icons.kubai.design/) in its line style, each with
/// a motion of its own (MIT; see `Sources/KubaiIcons`).
///
/// AppKit controls hold a still picture (`NSImage`, a template that takes the control's tint).
/// A button told `LineIcons.animate(_:)` plays the icon's motion while the pointer is on it;
/// menus, table cells and anything drawn by hand get the still picture. SwiftUI views hold
/// `LineIcons.view(_:size:color:)`, which plays on hover. A name with no Kubai icon keeps its
/// SF Symbol.
enum LineIcons {
    /// The Kubai icon for an SF Symbol's name, as the app has always spelled it.
    static func icon(_ symbol: String) -> KubaiLineName? { names[symbol] }

    /// The icon data, read and indexed off the main thread (a third of a second), so the first
    /// icon drawn doesn't wait for it. An icon needed before that is read on the spot.
    static func prepare() {
        DispatchQueue.global(qos: .userInitiated).async { KubaiIcons.prepare() }
    }

    // MARK: Still pictures

    /// What a still picture was drawn from: the icon, its box, and its stroke.
    struct Picture {
        let name: KubaiLineName
        let box: CGFloat
        let stroke: Double
    }

    private static var stills: [String: NSImage] = [:]
    private static var pictures: [ObjectIdentifier: Picture] = [:]

    /// The box an icon is drawn in for an SF Symbol of `pointSize`: one that covers about as
    /// much as the symbol did (1.33×; a 12-point symbol's ink is 9 to 13 points, a Kubai
    /// icon's is 60–85% of its box).
    static func box(for pointSize: CGFloat) -> CGFloat { (pointSize * 4 / 3).rounded() }

    /// The stroke that reads as `weight` in that box (the icons are drawn for 1.5, 2 and 2.5).
    static func stroke(for weight: NSFont.Weight, box: CGFloat) -> Double {
        if box >= 40 { return 1.5 }
        return weight.rawValue >= NSFont.Weight.semibold.rawValue ? 2.5 : 2
    }

    /// `symbol` at `pointSize`, the size an SF Symbol was asked for (13, where none is asked
    /// for). The Kubai icon's still picture, a template image; nil if there is none, when the
    /// SF Symbol itself is returned.
    ///
    /// The picture is shared by the controls that show the same icon at the same size with the
    /// same words, so each keeps the description it was given. Must be called on the main
    /// thread, as all the drawing is.
    static func image(_ symbol: String, pointSize: CGFloat = 13, weight: NSFont.Weight = .regular,
                      description: String? = nil) -> NSImage? {
        MainActor.assumeIsolated {
            guard let name = names[symbol] else {
                return NSImage(systemSymbolName: symbol, accessibilityDescription: description)?
                    .withSymbolConfiguration(.init(pointSize: pointSize, weight: weight))
            }
            let box = box(for: pointSize), stroke = stroke(for: weight, box: box)
            let key = "\(name.rawValue)/\(Int(box))/\(stroke)/\(description ?? "")"
            if let hit = stills[key] { return hit }
            let renderer = ImageRenderer(content: KubaiLineIcon(name, progress: 0, size: box, strokeWidth: stroke, color: .black))
            renderer.scale = max(2, NSScreen.main?.backingScaleFactor ?? 2)
            guard let made = renderer.nsImage else { return nil }
            made.isTemplate = true
            made.accessibilityDescription = description
            stills[key] = made
            pictures[ObjectIdentifier(made)] = Picture(name: name, box: box, stroke: stroke)
            return made
        }
    }

    /// What `image` was drawn from, if `LineIcons.image` made it.
    static func picture(of image: NSImage?) -> Picture? {
        image.flatMap { pictures[ObjectIdentifier($0)] }
    }

    // MARK: Motion in AppKit

    /// Plays the motion of the Kubai icon `button` shows while the pointer is on it.
    ///
    /// The button holds its still picture as usual; the motion is a hosted icon laid over the
    /// picture's place while the pointer is there, taken away again once the pointer has left
    /// and the motion has run out. A hosted view would swallow the button's clicks, so the
    /// icon sits in a view that never takes one. Must be called on the main thread.
    static func animate(_ button: NSButton) {
        MainActor.assumeIsolated {
            guard !button.subviews.contains(where: { $0 is Stage }) else { return }
            button.addSubview(Stage(button: button))
        }
    }

    /// How long a motion may run after the pointer has left, before its view is taken away
    /// (the longest motion of an icon the app uses is about 1.5 s).
    private static let linger: TimeInterval = 2.2

    /// A view that never takes a click, covers its button, and says when the pointer is over it.
    final class Stage: NSView {
        private weak var button: NSButton?
        private var host: NSHostingView<MotionIcon>?
        private var model: Motion?
        private var isOver = false
        private var leaving: DispatchWorkItem?
        /// While the motion plays: the still picture the button had, and the blank one of its
        /// size that stands in for it (so the button's layout doesn't stir).
        private var still: NSImage?
        private var blank: NSImage?
        /// Looks at the button now and then while a motion plays: a button that changes its
        /// icon under the pointer (reload becoming stop) plays the new one.
        private var watch: Timer?

        init(button: NSButton) {
            self.button = button
            super.init(frame: button.bounds)
            autoresizingMask = [.width, .height]
            hideFromAccessibility()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        /// The button's own size, always, and not the size it had when the
        /// stage was made: a button laid out afterwards (a titlebar's, a pane
        /// header's) left the stage short, and the motion drawn in it sat
        /// where the picture used to be — or off it, when the stage was still
        /// empty. (Pinned once it has the button to be pinned to.)
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            guard let button, superview === button, !pinned else { return }
            pinned = true
            translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                leadingAnchor.constraint(equalTo: button.leadingAnchor),
                trailingAnchor.constraint(equalTo: button.trailingAnchor),
                topAnchor.constraint(equalTo: button.topAnchor),
                bottomAnchor.constraint(equalTo: button.bottomAnchor),
            ])
        }

        private var pinned = false

        /// The box the motion is drawn in (the still picture's).
        private var box: CGFloat = 0

        /// The motion sits where the button's cell puts its picture now, which
        /// isn't always where it was when the pointer arrived: a button that
        /// was still being laid out then moves its picture under it.
        override func layout() {
            super.layout()
            placeHost()
        }

        private func placeHost() {
            guard let host, let button, box > 0 else { return }
            let rect = (button.cell as? NSButtonCell)?.imageRect(forBounds: button.bounds) ?? button.bounds
            host.frame = NSRect(x: rect.midX - box / 2, y: rect.midY - box / 2, width: box, height: box)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateTrackingAreas()
            // A button taken out of its window (its pane closed) gets its picture back.
            if window == nil { dismiss(force: true) }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            guard window != nil else { return }
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                            owner: self, userInfo: nil))
        }

        override func mouseEntered(with event: NSEvent) { hover(true) }
        override func mouseExited(with event: NSEvent) { hover(false) }

        /// Whether a motion is on show, and of which icon (the tests ask).
        var isPlaying: Bool { host != nil }
        var playing: KubaiLineName? { model?.name }

        private func hover(_ on: Bool) {
            isOver = on
            leaving?.cancel()
            guard !on else { return show() }
            model?.active = false
            let leave = DispatchWorkItem { [weak self] in self?.dismiss() }
            leaving = leave
            DispatchQueue.main.asyncAfter(deadline: .now() + LineIcons.linger, execute: leave)
        }

        private func show() {
            guard let button else { return }
            let picture: Picture
            if button.image !== blank {
                // The pointer has just arrived, or the button has changed its icon since.
                // Not an icon with a motion (a symbol the mapping has no icon for): the button
                // keeps whatever picture it has now.
                guard let current = LineIcons.picture(of: button.image) else { return end() }
                picture = current
                still = button.image
                let blank = NSImage(size: NSSize(width: current.box, height: current.box))
                blank.accessibilityDescription = still?.accessibilityDescription
                button.image = blank
                self.blank = blank
            } else if let model {
                // Back before the last motion had run out: it starts again.
                picture = Picture(name: model.name, box: model.size, stroke: model.stroke)
            } else {
                return
            }
            let model = self.model ?? Motion(picture: picture)
            model.name = picture.name
            model.size = picture.box
            model.stroke = picture.stroke
            model.tint = button.contentTintColor ?? .labelColor
            model.dimmed = !button.isEnabled
            if host == nil {
                let host = NSHostingView(rootView: MotionIcon(model: model))
                // None of the window's parts is a safe area over a button: in
                // a full-size-content window the titlebar is one, and SwiftUI
                // drew the motion under it — an icon in the top row sat a
                // titlebar's height low, over the row below.
                host.safeAreaRegions = []
                host.autoresizingMask = [.width, .height]
                addSubview(host)
                self.host = host
                self.model = model
            }
            // Over the picture, where the button's cell puts it — and again
            // whenever the button lays itself out (see `placeHost`).
            box = picture.box
            placeHost()
            needsLayout = true
            if watch == nil {
                let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    guard let button = self.button, button.window != nil, !button.isHidden else { return self.dismiss(force: true) }
                    if button.image !== self.blank { self.show() }
                    self.placeHost()
                }
                RunLoop.main.add(timer, forMode: .common)
                watch = timer
            }
            // The motion plays when `isActive` turns true: a moment after the view is there.
            model.active = false
            DispatchQueue.main.async { [weak model] in model?.active = true }
        }

        /// Takes the motion away and gives the button its still picture back.
        func dismiss(force: Bool = false) {
            guard force || !isOver else { return }
            let (blank, still) = (self.blank, self.still)
            end()
            if let blank, let button, button.image === blank { button.image = still }
        }

        /// Takes the motion away, leaving the button the picture it has now.
        private func end() {
            watch?.invalidate()
            watch = nil
            host?.removeFromSuperview()
            host = nil
            model = nil
            still = nil
            blank = nil
        }
    }

    private final class Motion: ObservableObject {
        @Published var name: KubaiLineName
        @Published var size: CGFloat
        @Published var stroke: Double
        @Published var tint: NSColor
        @Published var active = false
        @Published var dimmed = false

        init(picture: Picture) {
            name = picture.name
            size = picture.box
            stroke = picture.stroke
            tint = .labelColor
        }
    }

    private struct MotionIcon: View {
        @ObservedObject var model: Motion
        var body: some View {
            KubaiLineIcon(model.name, isActive: model.active, size: model.size, strokeWidth: model.stroke,
                          color: Color(nsColor: model.tint))
                .opacity(model.dimmed ? 0.4 : 1)
                .ignoresSafeArea()
        }
    }

    // MARK: SwiftUI

    /// The icon for an SF Symbol's name, which plays its motion when the pointer reaches it.
    ///
    /// `size` is the icon's box: a symbol drawn at `s` points is `s * 4/3` here. `label` is what
    /// VoiceOver says, when the icon is all there is to say.
    static func view(_ symbol: String, size: CGFloat = 16, color: Color = .primary, label: String? = nil) -> some View {
        LineIconView(symbol: symbol, size: size, color: color, label: label)
    }

    private struct LineIconView: View {
        let symbol: String
        let size: CGFloat
        let color: Color
        let label: String?
        var body: some View {
            if let name = LineIcons.names[symbol] {
                KubaiLineIcon(name, size: size, strokeWidth: LineIcons.stroke(for: .regular, box: size), color: color, label: label)
            } else if let label {
                Image(systemName: symbol).font(.system(size: size * 0.8)).accessibilityLabel(label)
            } else {
                Image(systemName: symbol).font(.system(size: size * 0.8)).accessibilityHidden(true)
            }
        }
    }

    // MARK: Names

    /// Every SF Symbol the app names, and the Kubai icon that says the same. Keep it complete:
    /// `LineIconsTests` fails for an icon the app uses that is missing here.
    static let names: [String: KubaiLineName] = [
        "app.badge": .palette, "apple.terminal": .terminal,
        "apple.terminal.fill": .terminal, "arrow.clockwise": .rotateCw,
        "arrow.counterclockwise": .rotateCcw, "arrow.down": .arrowDown,
        "arrow.down.circle": .circleArrowDown, "arrow.down.right.and.arrow.up.left": .shrink,
        "arrow.down.to.line": .arrowDownToLine, "arrow.left": .arrowLeft,
        "arrow.left.arrow.right": .arrowLeftRight, "arrow.left.arrow.right.circle": .arrowLeftRight,
        "arrow.left.arrow.right.square": .arrowLeftRight, "arrow.left.square": .squareArrowLeft,
        "arrow.left.to.line": .arrowLeftToLine, "arrow.right": .arrowRight,
        "arrow.right.square": .squareArrowRight, "arrow.right.to.line": .arrowRightToLine,
        "arrow.triangle.2.circlepath": .sync, "arrow.triangle.branch": .gitBranch,
        "arrow.trianglehead.2.clockwise.rotate.90": .rotateCw, "arrow.turn.left.up": .cornerUpLeft,
        "arrow.up": .arrowUp, "arrow.up.and.down.and.arrow.left.and.right": .move,
        "arrow.up.and.down.text.horizontal": .lineHeight, "arrow.up.arrow.down": .arrowUpDown,
        "arrow.up.backward.and.arrow.down.forward": .minimize, "arrow.up.forward.app": .externalLink,
        "arrow.up.forward.square": .squareArrowUpRight, "arrow.up.left.and.arrow.down.right": .maximize,
        "arrow.up.left.and.arrow.down.right.rectangle": .fullscreen, "arrow.up.right.square": .squareArrowUpRight,
        "arrow.up.to.line": .arrowUpToLine, "arrow.uturn.backward": .undo2,
        "arrow.uturn.backward.circle": .undo2, "arrow.uturn.backward.square": .undo2,
        "arrow.uturn.forward.circle": .redo2, "arrow.uturn.forward.square": .redo2,
        "bell.badge.fill": .bell, "book.pages": .bookOpen,
        "bubble.left.and.text.bubble.right": .messagesSquare, "camera.fill": .camera,
        "character.cursor.ibeam": .textCursor, "character.textbox": .textCursorInput,
        "chart.bar": .chartBar, "checkmark": .check,
        "checkmark.circle": .circleCheck, "checkmark.circle.fill": .circleCheck,
        "checkmark.square": .checkbox, "chevron.backward.2": .chevronsLeft,
        "chevron.down": .chevronDown, "chevron.forward.2": .chevronsRight,
        "chevron.left": .chevronLeft, "chevron.left.2": .chevronsLeft,
        "chevron.left.forwardslash.chevron.right": .code, "chevron.right": .chevronRight,
        "chevron.right.2": .chevronsRight, "chevron.up": .chevronUp,
        "circle": .circle, "circle.dotted": .circleDashed,
        "circle.fill": .dot, "circle.lefthalf.filled": .contrast,
        "clock.arrow.circlepath": .history, "cup.and.saucer": .coffee,
        "cursorarrow.rays": .mousePointerClick, "cylinder.split.1x2": .database,
        "doc.badge.plus": .filePlus, "doc.on.clipboard": .clipboardPaste,
        "doc.on.doc": .copy, "doc.plaintext": .fileText,
        "doc.richtext": .fileText, "doc.text": .fileText,
        "doc.zipper": .fileArchive, "dot.radiowaves.left.and.right": .radioTower,
        "drop": .droplet, "ellipsis": .moreHorizontal,
        "ellipsis.circle": .circleEllipsis, "equal.square": .equal,
        "exclamationmark.bubble": .messageSquareWarning, "exclamationmark.circle": .circleAlert,
        "exclamationmark.circle.fill": .circleAlert, "exclamationmark.octagon": .octagonAlert,
        "exclamationmark.triangle": .triangleAlert, "exclamationmark.triangle.fill": .triangleAlert,
        "externaldrive.fill": .hardDrive, "eye": .eye,
        "eye.circle.fill": .eye, "eye.fill": .eye,
        "face.smiling": .smile, "filemenu.and.selection": .command,
        "flame": .flame, "folder": .folder,
        "folder.fill": .folder, "gauge.with.dots.needle.33percent": .gauge,
        "gear": .settings, "hammer": .hammer,
        "hammer.fill": .hammer, "hand.raised": .handGrab,
        "info.circle": .info, "inset.filled.topleft.topright.bottomleft.bottomright.rectangle": .grid,
        "key": .keyRound, "keyboard": .keyboard,
        "light.max": .sunMedium, "line.3.horizontal.decrease.circle": .filter,
        "line.3.horizontal.decrease.circle.fill": .filter, "lock.display": .lock,
        "macwindow": .appWindow, "magnifyingglass": .search,
        "mic.fill": .mic, "minus.circle": .circleMinus,
        "moon": .moon, "moon.fill": .moon,
        "moon.stars": .moonStar, "moon.zzz": .moon,
        "network": .network, "nosign": .circleSlash,
        "option": .keyboard, "paintbrush": .paintbrush,
        "paintbrush.pointed": .paintbrush, "paintpalette": .palette,
        "paintpalette.fill": .palette, "pencil": .pencil,
        "pencil.line": .pencilLine, "photo": .image,
        "photo.badge.plus": .imagePlus, "pip": .pictureInPicture,
        "pip.enter": .pictureInPicture, "plus": .plus,
        "plus.circle": .circlePlus, "plus.circle.fill": .circlePlus,
        "plus.forwardslash.minus": .gitCompare, "plus.square": .plusSquare,
        "puzzlepiece.extension": .puzzle, "puzzlepiece.extension.fill": .puzzle,
        "rectangle.3.group": .appWindows, "rectangle.bottomhalf.inset.filled": .panelBottom,
        "rectangle.bottomthird.inset.filled": .panelBottom, "rectangle.dashed": .squareDashed,
        "rectangle.dashed.badge.record": .monitor, "rectangle.grid.2x2": .grid,
        "rectangle.leadinghalf.inset.filled": .panelLeftOpen, "rectangle.on.rectangle": .appWindows,
        "rectangle.portrait.and.arrow.right": .squareArrowRight, "rectangle.righthalf.inset.filled": .panelRight,
        "rectangle.split.1x2": .squareSplitVertical, "rectangle.split.2x1": .squareSplitHorizontal,
        "rectangle.split.2x2": .grid, "rectangle.split.3x1": .kanban,
        "rectangle.stack": .layers, "rectangle.topthird.inset.filled": .panelTopOpen,
        "rectangle.tophalf.inset.filled": .panelTopOpen, "scribble.variable": .penTool,
        "selection.pin.in.out": .textSelect, "server.rack": .serverRack,
        "sidebar.left": .sidebar, "sidebar.right": .panelRight,
        "slider.horizontal.3": .sliders, "speaker.slash": .volumeX,
        "speaker.wave.2": .volume2, "square.and.arrow.down": .download,
        "square.and.arrow.up": .upload, "square.and.pencil": .squarePen,
        "square.arrowtriangle.4.outward": .fullscreen, "square.dashed": .squareDashed,
        "square.filled.on.square": .bringToFront, "square.grid.2x2": .grid,
        "square.on.square": .appWindows, "square.on.square.intersection.dashed": .squaresIntersect,
        "square.split.2x2": .grid, "square.stack.3d.up": .layers,
        "star.fill": .star, "sun.max.fill": .sun,
        "terminal": .terminal, "terminal.fill": .terminal,
        "text.append": .clipboardType, "text.line.first.and.arrowtriangle.forward": .listPlus,
        "text.magnifyingglass": .textSearch, "text.page.badge.magnifyingglass": .fileSearch,
        "textformat": .type, "textformat.size": .textSize,
        "textformat.size.larger": .zoomIn, "textformat.size.smaller": .zoomOut,
        "tray.and.arrow.down": .inboxArrowDown, "tray.and.arrow.up": .inboxArrowUp,
        "uiwindow.split.2x1": .splitView, "wand.and.rays": .wand,
        "wand.and.stars": .wandSparkles, "wifi.slash": .wifiOff,
        "xmark": .x, "xmark.circle": .circleX,
        "xmark.circle.fill": .circleX, "xmark.rectangle": .squareX,
        "xmark.rectangle.portrait": .squareX, "xmark.square": .squareX,
        "airplane": .plane, "bird": .bird,
        "bolt": .zap, "book": .bookOpen,
        "command": .command, "cpu": .cpu,
        "curlybraces": .braces, "cylinder": .database,
        "diamond": .diamond, "globe": .globe,
        "hare": .rabbit, "heart": .heart,
        "hexagon": .hexagon, "shippingbox": .package,
        "sparkle": .sparkle, "sparkles": .sparkles,
        "swift": .bird, "clock": .clock,
        "minus": .minus, "safari": .globe,
        "power": .power, "gearshape": .settings,
        "square.stack.3d.up.badge.automatic": .layersPlus,
        "eraser": .eraser, "link": .link,
        "macwindow.badge.plus": .appWindow,
        // The file tree's own: a file of no known kind, and an application bundle.
        "doc": .file, "app": .appWindow,
        "square": .square,
    ]
}
