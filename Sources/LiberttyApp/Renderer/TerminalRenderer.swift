import CGhosttyVt
import Metal
import QuartzCore
import simd

struct RectInstance {
    var rect: SIMD4<Float>
    var color: UInt32
    /// Rounded corners, each one's radius in pixels: top-left in the low
    /// byte, then top-right, bottom-right, bottom-left. 0: square.
    var corners: UInt32 = 0
    /// Bit 0: a fillet, the square without the quarter disk round the
    /// corner bits 1–2 name (0 top-left, 1 top-right, 2 bottom-right, 3 bottom-left).
    var shape: UInt32 = 0
    var pad: UInt32 = 0

    static func corners(topLeft: Float, topRight: Float, bottomRight: Float, bottomLeft: Float) -> UInt32 {
        func byte(_ r: Float) -> UInt32 { UInt32(max(0, min(255, r.rounded()))) }
        return byte(topLeft) | byte(topRight) << 8 | byte(bottomRight) << 16 | byte(bottomLeft) << 24
    }
}

/// A cursor effect's or the copy shine's quad (Shaders.swift's `effect_*`).
struct EffectInstance {
    enum Kind: UInt32 { case solid = 1, streak, ring, shine }
    /// Its corners, in triangle strip order: top-left, top-right, bottom-left, bottom-right.
    var ab: SIMD4<Float>
    var cd: SIMD4<Float>
    var a: SIMD4<Float> = .zero
    var b: SIMD4<Float> = .zero
    var color: UInt32
    var kind: UInt32
    var corners: UInt32 = 0
    var pad: UInt32 = 0

    init(quad p: [SIMD2<Float>], a: SIMD4<Float> = .zero, b: SIMD4<Float> = .zero, color: UInt32, kind: Kind, corners: UInt32 = 0) {
        ab = SIMD4(p[0].x, p[0].y, p[1].x, p[1].y)
        cd = SIMD4(p[2].x, p[2].y, p[3].x, p[3].y)
        self.a = a
        self.b = b
        self.color = color
        self.kind = kind.rawValue
        self.corners = corners
    }

    /// An axis-aligned rect's quad.
    init(rect r: SIMD4<Float>, a: SIMD4<Float> = .zero, b: SIMD4<Float> = .zero, color: UInt32, kind: Kind, corners: UInt32 = 0) {
        self.init(quad: [SIMD2(r.x, r.y), SIMD2(r.x + r.z, r.y), SIMD2(r.x, r.y + r.w), SIMD2(r.x + r.z, r.y + r.w)],
                  a: a, b: b, color: color, kind: kind, corners: corners)
    }

    /// Its four corners.
    var points: [SIMD2<Float>] { [SIMD2(ab.x, ab.y), SIMD2(ab.z, ab.w), SIMD2(cd.x, cd.y), SIMD2(cd.z, cd.w)] }
}

struct GlyphInstance {
    var rect: SIMD4<Float>
    var uv: SIMD4<Float>
    var color: UInt32
    var flags: UInt32
    var pad: (UInt32, UInt32) = (0, 0)
}

struct Uniforms {
    var viewport: SIMD2<Float>
    var atlasSize: SIMD2<Float>
    var offset: SIMD2<Float> = .zero
}

/// Draws one terminal's render state into a CAMetalLayer.
///
/// Instances are cached per viewport row and only dirty rows are rebuilt, so a
/// frame where one line changed costs one line of work plus a memcpy.
final class TerminalRenderer {
    private struct Row {
        var rects: [RectInstance] = []
        var glyphs: [GlyphInstance] = []
        /// Column of each glyph, to find the one under the cursor.
        var glyphColumns: [UInt16] = []
        /// Columns where a wide character (CJK, emoji) starts: the cursor
        /// there covers both its cells.
        var wideColumns: Set<UInt16> = []
        /// Kitty Unicode placeholder cells (an image shows there instead).
        var placeholders: [KittyPlaceholders.Cell] = []
        /// Its cells' own backgrounds, as runs of one color (columns
        /// start..<end): what `window-padding-color = extend` carries out.
        var backgrounds: [(start: Int, end: Int, color: UInt32)] = []
        /// Not to be carried up or down (`extend`, after Ghostty): a cell in
        /// the default background (it's the padding's color already), a
        /// powerline glyph (drawn to fit its cell), or a prompt.
        var keepsPadding = false
        /// The columns selected on it. The selection is drawn from every
        /// row's at once: its corners depend on the rows above and below.
        var selection: Range<Int>?
    }

    /// `cursor-trail-style`: what a jump of the cursor leaves behind.
    enum TrailStyle: String, CaseIterable {
        /// Copies of the cursor, fading from where it was.
        case fade
        /// The cursor stretches to its new place, its leading edge first.
        case smear
        /// A tail tapering behind it.
        case comet
        /// Its outline grows and fades where it lands.
        case ripple
        /// A tail in every color.
        case rainbow

        /// How long it plays.
        var duration: CFTimeInterval {
            switch self {
            case .fade: 0.16
            case .smear: 0.15
            case .comet: 0.24
            case .ripple: 0.4
            case .rainbow: 0.3
            }
        }
    }

    /// `window-padding-color`: the padding in the background color, or in
    /// the colors of the cells at the grid's edges, carried out to the
    /// pane's edges (`extend`: not above or below a row that wouldn't look
    /// right so, on the normal screen; `extend-always`: every edge).
    enum PaddingColor: String, CaseIterable {
        case background, extend
        case extendAlways = "extend-always"
    }

    private final class FrameBuffers {
        var rects: MTLBuffer?
        var glyphs: MTLBuffer?
        var bands: MTLBuffer?
        var effects: MTLBuffer?
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let rectPipeline: MTLRenderPipelineState
    private let glyphPipeline: MTLRenderPipelineState
    private let effectPipeline: MTLRenderPipelineState
    private(set) var fonts: FontSet
    private var atlas: GlyphAtlas

    private let state: GhosttyRenderState
    private var rowIterator: GhosttyRenderStateRowIterator?
    private var rowCells: GhosttyRenderStateRowCells?
    private var rows: [Row] = []

    private let frames = [FrameBuffers(), FrameBuffers(), FrameBuffers()]
    private var frameIndex = 0
    private let inFlight = DispatchSemaphore(value: 2)

    private var scratchRects: [RectInstance] = []
    /// The padding above and below the grid in its edge rows' colors
    /// (`window-padding-color`): drawn first, where smooth scrolling doesn't move them.
    private var bandRects: [RectInstance] = []
    private var scratchGlyphs: [GlyphInstance] = []
    /// Cursor effects and the copy shine, over the rects and under the text.
    private var scratchEffects: [EffectInstance] = []
    private var codepoints = [UInt32](repeating: 0, count: 32)

    /// Grid origin inside the drawable, in pixels.
    var origin = SIMD2<Float>(0, 0)

    /// Smooth scrolling: how far (drawable px, under one row) the content is
    /// moved up from the row grid. The row below the viewport shows through
    /// at the bottom, read from the terminal's grid (GridRowCells).
    var pixelOffset: Float = 0
    private var drawnOffset: Float = 0
    private var belowRow: Row?
    private var columnCount: UInt16 = 0
    private(set) var background = Theme.named(Theme.defaultName).background
    var selectionColor = Theme.named(Theme.defaultName).selection
    /// Selected text's color (`selection-foreground`); nil: its own.
    var selectionForeground: RGB?
    /// The text under a block cursor (`cursor-text`); nil: the background.
    var cursorText: RGB?
    /// `cursor-trail`: a short fading trail behind the cursor as it moves,
    /// and `cursor-trail-style`, what it looks like.
    var cursorTrail = false
    var trailStyle = TrailStyle.fade
    /// The cursor's cell rect, the rect it drew in (a bar's, an
    /// underline's) and its grid place last frame; and the trail being
    /// drawn: from where it was, since when.
    private var lastCursorRect: SIMD4<Float>?
    private var lastCursorShape: SIMD4<Float>?
    private var lastCursorCell: (column: Int, row: Int)?
    private var trail: (from: SIMD4<Float>, fromShape: SIMD4<Float>, start: CFTimeInterval)?
    /// A trail plays, or the copy shine: the view keeps drawing frames until it's done.
    var isAnimating: Bool { trail != nil || shine != nil || glide != nil }
    /// `cursor-style-force`: the cursor in this shape whatever a program asks (nil: as it asks).
    var forcedCursorStyle: GhosttyCursorStyle?
    /// `cursor-thickness`: the cursor's stroke in points (times the display's
    /// scale, in pixels): a bar's or underline's width, a block's edge.
    var cursorThickness: Double = 1.5
    /// `cursor-rounded`: the cursor with rounded corners.
    var cursorRounded = false
    /// `cursor-smooth`: glide the cursor between cells instead of jumping.
    var cursorSmooth = false
    /// `bold-bright`: bold text in the theme's bright ANSI colors, always or
    /// for light or dark themes.
    var boldBright = Config.BoldBright.off
    /// Whether the theme drawn is dark (`bold-bright`).
    var themeIsDark = true
    /// Where the cursor was drawn last frame (`cursor-smooth`), and the glide
    /// in progress from where it was to its new cell.
    private var drawnCursorShape: SIMD4<Float>?
    private var glide: (from: SIMD4<Float>, to: SIMD4<Float>, start: CFTimeInterval)?
    static let glideDuration: CFTimeInterval = 0.08
    /// `cursor-blink-interval`, in seconds: how long each half of a blink lasts.
    var blinkInterval: TimeInterval = 0.6
    /// `selection-round-corners`.
    var roundSelection = true
    /// `copy-shine`, and the shine sweeping the selection that was copied:
    /// which columns of which rows, since when.
    var copyShine = true
    private var shine: (spans: [Range<Int>?], start: CFTimeInterval)?
    static let shineDuration: CFTimeInterval = 0.5
    /// The time effects are drawn at (snapshots set it, to draw one at a given moment).
    var clock: () -> CFTimeInterval = CACurrentMediaTime
    /// Below 1 the default background is translucent (`background-opacity`);
    /// cells with their own background color stay opaque.
    var backgroundOpacity: Double = 1
    var paddingColor = PaddingColor.background
    /// Ghostty's `minimum-contrast` (a WCAG ratio, 1–21): text that reads
    /// worse against its background is drawn white or black. Box drawing,
    /// blocks and powerline glyphs keep their colors (they meet backgrounds
    /// on purpose), as in Ghostty; emoji have their own.
    var minimumContrast: Double = 1
    /// `force-theme-palette`: text a program colors itself (24-bit, or
    /// palette entries 16–255) in the nearest of the theme's 16 colors and
    /// its text color, as the eye judges nearness (OKLab).
    var forceThemePalette = false {
        didSet { if forceThemePalette != oldValue { themedColors.removeAll() } }
    }
    /// `window-colorspace`: the space the drawable's values are in (its
    /// layer says so to the compositor; thumbnails are tagged with it).
    var colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    /// The colors text may be forced to, and what each color asked for
    /// became (a frame of 24-bit text asks for the same few again and again).
    private var themeTextColors: [OKLab] = []
    private var themeTextRGB: [RGB] = []
    private var themedColors: [UInt32: RGB] = [:]
    /// A full-screen program's screen: `extend` carries its edges anyway.
    private var alternateScreen = false
    /// Far enough past the grid to reach every drawable's edge (the GPU clips).
    private static let beyond: Float = 65536
    /// Find-in-scrollback matches in the viewport, drawn under the text.
    var searchHighlights: [SearchResult.Highlight] = []
    /// The cursor's blink phase (the view's timer flips it) and whether the
    /// last frame's cursor blinks at all (terminal modes, `cursor-style-blink`).
    var blinkOn = true
    private(set) var cursorBlinks = false

    /// The link under the pointer while ⌘ is held, underlined (hint
    /// mode: every target's).
    var linkSpans: [TerminalLink.Span] = []

    /// Copy mode's cursor, a block where it is in the viewport (the
    /// program's own cursor is drawn hollow meanwhile); nil: none.
    struct MarkedCell: Equatable { var row: Int; var col: Int; var wide: Bool }
    var copyCursor: MarkedCell?
    private var drawnCopyCursor: MarkedCell?

    // Kitty graphics: this frame's placements, and textures by image id.
    private let imagePipeline: MTLRenderPipelineState
    private var imageDraws: [KittyImages.Draw] = []
    private var virtualPlacements: [KittyPlaceholders.Virtual] = []
    /// Images placed by placeholder cells this frame.
    private var placeholderDraws: [KittyImages.Draw] = []
    private var imageTextures: [UInt32: (generation: UInt64, texture: MTLTexture)] = [:]
    /// Input-method composition (e.g. Pinyin before a candidate is chosen),
    /// drawn underlined at the cursor over whatever the grid has there.
    var preedit = ""

    /// Autocomplete's suggestion (fish's ghost text): what the line would go
    /// on with, dimmed after the cursor, in the cells free there. Not the
    /// terminal's: nothing was typed until it's accepted.
    struct Ghost: Equatable {
        var text: String
        /// The cursor's cell, viewport rows and columns.
        var row: Int
        var col: Int
        /// Columns it may take (to the row's end, or before a right prompt).
        var room: Int
    }
    var ghost: Ghost?
    private var drawnGhost: Ghost?
    private var ghostGlyphs: [GlyphInstance] = []

    init(device: MTLDevice, fonts: FontSet) throws {
        self.device = device
        self.fonts = fonts
        guard let queue = device.makeCommandQueue() else { throw TerminalError.libghostty("command queue") }
        self.queue = queue
        atlas = GlyphAtlas.shared(device: device, fonts: fonts)
        (rectPipeline, glyphPipeline, imagePipeline, effectPipeline) = try Self.pipelines(device)

        var s: GhosttyRenderState?
        guard ghostty_render_state_new(nil, &s) == GHOSTTY_SUCCESS, let s,
              ghostty_render_state_row_iterator_new(nil, &rowIterator) == GHOSTTY_SUCCESS,
              ghostty_render_state_row_cells_new(nil, &rowCells) == GHOSTTY_SUCCESS
        else { throw TerminalError.libghostty("render state") }
        state = s
    }

    private typealias Pipelines = (rect: MTLRenderPipelineState, glyph: MTLRenderPipelineState, image: MTLRenderPipelineState,
                                   effect: MTLRenderPipelineState)
    nonisolated(unsafe) private static var compiled: [ObjectIdentifier: Pipelines] = [:]
    private static let compiledLock = NSLock()

    /// The shaders, compiled from source once per GPU (there's no offline
    /// compiler with the Command Line Tools): every pane after the first
    /// takes them as they are.
    private static func pipelines(_ device: MTLDevice) throws -> Pipelines {
        compiledLock.lock()
        defer { compiledLock.unlock() }
        if let made = compiled[ObjectIdentifier(device)] { return made }
        let library = try device.makeLibrary(source: shaderSource, options: nil)
        func pipeline(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: vertex)
            desc.fragmentFunction = library.makeFunction(name: fragment)
            let color = desc.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = true
            color.rgbBlendOperation = .add
            color.alphaBlendOperation = .add
            color.sourceRGBBlendFactor = .one  // shaders output premultiplied color
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: desc)
        }
        let made = (try pipeline("rect_vertex", "rect_fragment"), try pipeline("glyph_vertex", "glyph_fragment"),
                    try pipeline("image_vertex", "image_fragment"), try pipeline("effect_vertex", "effect_fragment"))
        compiled[ObjectIdentifier(device)] = made
        return made
    }

    deinit {
        ghostty_render_state_row_cells_free(rowCells)
        ghostty_render_state_row_iterator_free(rowIterator)
        ghostty_render_state_free(state)
    }

    func setFonts(_ fonts: FontSet) {
        self.fonts = fonts
        atlas = GlyphAtlas.shared(device: device, fonts: fonts)
        rows.removeAll()
        rowsGeneration = -1
    }

    // MARK: Frame

    /// Draw a frame if anything changed. `force` redraws even when the
    /// terminal is clean (resize, focus, font change). Returns whether a frame
    /// was presented.
    @discardableResult
    func render(_ session: TerminalSession, into layer: CAMetalLayer, focused: Bool, force: Bool,
                onPresented: ((CFTimeInterval) -> Void)? = nil) -> Bool {
        if prepare(session, focused: focused, force: force) { contentVersion &+= 1 }
        // Each layer showing this terminal (the pane, a picture in picture)
        // gets every new frame, whichever display link built it.
        let key = ObjectIdentifier(layer)
        guard force || presentedVersions[key] != contentVersion else { return false }
        presentedVersions[key] = contentVersion
        return present(into: layer, onPresented: onPresented)
    }

    /// Bumped whenever the instances change.
    private var contentVersion = 0
    private var presentedVersions: [ObjectIdentifier: Int] = [:]

    /// A layer that no longer shows this terminal.
    func forget(_ layer: CAMetalLayer) { presentedVersions[ObjectIdentifier(layer)] = nil }

    /// Render the current state into an offscreen texture and wait for the
    /// GPU (snapshots and visual tests).
    func renderOffscreen(_ session: TerminalSession, into texture: MTLTexture) {
        prepare(session, focused: true, force: true)
        contentVersion &+= 1
        inFlight.wait()
        guard let commands = queue.makeCommandBuffer() else {
            inFlight.signal()
            return
        }
        encode(target: texture, commands: commands)
        let semaphore = inFlight
        commands.addCompletedHandler { _ in semaphore.signal() }
        commands.commit()
        commands.waitUntilCompleted()
    }

    /// How `config` has terminals drawn: the theme's selection and cursor
    /// text, the trail, ligatures, the panes' opacity, padding color and
    /// contrast (a pane, and Settings' preview).
    func take(_ config: Config) {
        let theme = config.resolvedTheme
        selectionColor = theme.selection
        selectionForeground = theme.selectionForeground
        cursorText = theme.cursorText
        cursorTrail = config.cursorTrail
        trailStyle = config.cursorTrailStyle
        forcedCursorStyle = config.cursorStyleForce ? Self.cursorStyle(config.cursorStyle) : nil
        cursorThickness = config.cursorThickness
        cursorRounded = config.cursorRounded
        cursorSmooth = config.cursorSmooth
        boldBright = config.boldBright
        themeIsDark = theme.isDark
        blinkInterval = Double(config.cursorBlinkInterval) / 1000
        roundSelection = config.selectionRoundCorners
        copyShine = config.copyShine
        ligatures = config.ligatures
        backgroundOpacity = config.paneOpacity
        paddingColor = config.windowPaddingColor
        minimumContrast = config.minimumContrast
        forceThemePalette = config.forceThemePalette
        colorSpace = config.windowColorspace.cgColorSpace
    }

    /// The config's cursor style as libghostty-vt names it.
    static func cursorStyle(_ style: Config.CursorStyle) -> GhosttyCursorStyle {
        switch style {
        case .block: GHOSTTY_CURSOR_STYLE_BLOCK
        case .bar: GHOSTTY_CURSOR_STYLE_BAR
        case .underline: GHOSTTY_CURSOR_STYLE_UNDERLINE
        case .block_hollow: GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW
        }
    }

    /// The current frame as an image (tab overview thumbnails), `width` ×
    /// `height` drawable pixels.
    func snapshotImage(_ session: TerminalSession, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height,
                                                            mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        renderOffscreen(session, into: texture)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return pixels.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?
                .makeImage()
        }
    }

    /// Snapshot the session and rebuild instances. Returns false when there
    /// is nothing new to draw.
    @discardableResult
    private func prepare(_ session: TerminalSession, focused: Bool, force: Bool) -> Bool {
        session.updateRenderState(state)
        let highlights = session.searchResult.highlights
        let highlightsChanged = highlights != searchHighlights
        searchHighlights = highlights
        let imagesChanged = updateImages(session)

        var dirty = GHOSTTY_RENDER_STATE_DIRTY_FALSE
        _ = ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_DIRTY, &dirty)
        let offsetChanged = pixelOffset != drawnOffset
        drawnOffset = pixelOffset
        // The composition's glyphs go into the atlas before the rows are
        // placed: one that fills it then wipes it before them, not after.
        // (The same for a suggestion's.)
        warmPreedit()
        warmGhost()
        // Wiped since the rows were placed (by a composition, last frame):
        // they point at overwritten space, every one of them.
        let atlasMoved = atlas.generation != rowsGeneration
        // libghostty's dirty state is about rows: a cursor that only moved
        // (← and → at a prompt, a program putting it elsewhere) leaves every
        // row clean, and the screen would show it where it was until
        // something else drew a frame (the blink, half a second on).
        var cursorNow = GhosttyRenderStateCursor()
        cursorNow.size = MemoryLayout<GhosttyRenderStateCursor>.size
        _ = ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cursorNow)
        let cursorKey = DrawnCursor(cursorNow)
        let cursorChanged = cursorKey != drawnCursor
        let changed = dirty != GHOSTTY_RENDER_STATE_DIRTY_FALSE || force || highlightsChanged || imagesChanged || atlasMoved
            || cursorChanged || copyCursor != drawnCopyCursor
        let ghostChanged = ghost != drawnGhost
        guard changed || offsetChanged || isAnimating || ghostChanged else { return false }
        drawnCursor = cursorKey
        drawnCopyCursor = copyCursor
        drawnGhost = ghost
        // Only the offset moved, or a trail fades (or the shine), or the suggestion changed:
        // the rows stand; the instances are put together again (the shader
        // shifts them).
        if !changed, pixelOffset == 0 || belowRow != nil || ((isAnimating || ghostChanged) && !offsetChanged) {
            if pixelOffset == 0 { belowRow = nil }
            assembleInstances(colors: defaultColors(), focused: lastFocused)
            return true
        }
        lastFocused = focused

        var cols: UInt16 = 0, rowCount: UInt16 = 0
        _ = ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLS, &cols)
        _ = ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_ROWS, &rowCount)
        columnCount = cols

        let colors = defaultColors()
        background = colors.background
        lastForeground = colors.foreground
        alternateScreen = session.renderedAlternateScreen

        let rebuildAll = dirty == GHOSTTY_RENDER_STATE_DIRTY_FULL || rows.count != Int(rowCount) || force || atlasMoved
        if rows.count != Int(rowCount) { rows = Array(repeating: Row(), count: Int(rowCount)) }

        // Ligatures break at the cursor: the rows it left and entered are rebuilt.
        var cursor = GhosttyRenderStateCursor()
        cursor.size = MemoryLayout<GhosttyRenderStateCursor>.size
        _ = ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cursor)
        let now: (row: Int, col: Int)? = cursor.viewport_has_value ? (Int(cursor.viewport_y), Int(cursor.viewport_x)) : nil
        var extra = Set<Int>()
        if ligatures, now?.row != shapingCursor?.row || now?.col != shapingCursor?.col {
            if let old = shapingCursor?.row { extra.insert(old) }
            if let new = now?.row { extra.insert(new) }
        }
        shapingCursor = now

        var generation = atlas.generation
        rebuildRows(all: rebuildAll, colors: colors, also: extra)
        updateBelowRow(session, colors: colors)
        // The atlas was wiped mid-frame (full: a long run of new CJK, a big
        // font): every glyph placed before it points at overwritten space.
        // Again until a pass fits (a few at most: one pass is one screen).
        for _ in 0..<3 where atlas.generation != generation {
            generation = atlas.generation
            rebuildRows(all: true, colors: colors, also: [])
            updateBelowRow(session, colors: colors)
        }
        rowsGeneration = atlas.generation
        _ = ghostty_render_state_clean(state)
        updatePlaceholderDraws()

        assembleInstances(colors: colors, focused: focused)
        return true
    }

    private var lastFocused = true

    /// The cursor as last drawn: where, and how.
    private var drawnCursor: DrawnCursor?
    private struct DrawnCursor: Equatable {
        var inView: Bool, x: UInt16, y: UInt16, wideTail: Bool
        var visible: Bool, blinking: Bool, password: Bool, style: UInt32

        init(_ c: GhosttyRenderStateCursor) {
            inView = c.viewport_has_value
            // (Out of view, its place is undefined.)
            x = inView ? c.viewport_x : 0
            y = inView ? c.viewport_y : 0
            wideTail = inView && c.wide_tail
            visible = c.visible
            blinking = c.blinking
            password = c.password_input
            style = UInt32(c.visual_style.rawValue)
        }
    }

    /// Take the session's changes as a frame would, without drawing one:
    /// whether there was anything new to draw (tests).
    @discardableResult
    func refresh(_ session: TerminalSession, focused: Bool = true) -> Bool {
        prepare(session, focused: focused, force: false)
    }

    /// As if the cursor had been in that cell last frame, a block: the next
    /// frame takes where it is now for a jump from there (snapshots).
    func pretendCursorWas(column: Int, row: Int) {
        let cw = Float(fonts.cellWidth), ch = Float(fonts.cellHeight)
        let cell = SIMD4(origin.x + Float(column) * cw, origin.y + Float(row) * ch, cw, ch)
        lastCursorRect = cell
        lastCursorShape = cell
        lastCursorCell = (column, row)
        drawnCursorShape = cell
        glide = nil
    }

    /// Images shown by placeholder cells, from this frame's rows.
    private func updatePlaceholderDraws() {
        guard !virtualPlacements.isEmpty else {
            placeholderDraws = []
            return
        }
        placeholderDraws = rows.enumerated().flatMap { y, row in
            row.placeholders.isEmpty ? [] : KittyPlaceholders.draws(row.placeholders, y: y, virtuals: virtualPlacements,
                                                                     cellWidth: fonts.cellWidth, cellHeight: fonts.cellHeight)
        }
    }

    /// This frame's 256 colors (underline colors may name one).
    private var framePalette = [GhosttyColorRgb](repeating: GhosttyColorRgb(), count: 256)

    /// `force-theme-palette`'s choices: the theme's 16 colors as this frame
    /// has them (a program may have changed one, OSC 4) and its text color.
    /// Returns whether they changed (what was forced before is stale).
    private func updateThemeTextColors(_ colors: Colors) -> Bool {
        let now = framePalette.prefix(16).map { RGB($0.r, $0.g, $0.b) } + [colors.foreground]
        guard now != themeTextRGB else { return false }
        themeTextRGB = now
        themeTextColors = now.map(OKLab.init)
        themedColors.removeAll()
        return true
    }

    /// The theme color text in `color` is drawn in (`force-theme-palette`).
    private func themed(_ color: RGB) -> RGB {
        guard !themeTextRGB.isEmpty else { return color }
        let key = color.packed()
        if let hit = themedColors[key] { return hit }
        let result = Self.nearest(to: color, among: themeTextRGB, labs: themeTextColors) ?? color
        if themedColors.count > 4096 { themedColors.removeAll(keepingCapacity: true) }
        themedColors[key] = result
        return result
    }

    /// The color of `choices` nearest `color` in OKLab (`labs` are theirs, in order); nil with none.
    static func nearest(to color: RGB, among choices: [RGB], labs: [OKLab]? = nil) -> RGB? {
        let target = OKLab(color)
        let labs = labs ?? choices.map(OKLab.init)
        var best: (index: Int, distance: Double)?
        for (i, lab) in labs.enumerated() {
            let d = target.distance(to: lab)
            if best == nil || d < best!.distance { best = (i, d) }
        }
        return best.map { choices[$0.index] }
    }

    /// Whether a style color is one a program picked itself: 24-bit, or a
    /// palette entry past the theme's 16.
    private static func programChosen(_ color: GhosttyStyleColor) -> Bool {
        switch color.kind {
        case GHOSTTY_STYLE_COLOR_RGB: true
        case GHOSTTY_STYLE_COLOR_PALETTE: color.value.palette >= 16
        default: false
        }
    }

    /// SGR 58: the underline's own color, when a program set one (Neovim's diagnostics).
    private func underlineColor(_ style: GhosttyStyle) -> UInt32? {
        let c = style.underline_color
        switch c.kind {
        case GHOSTTY_STYLE_COLOR_PALETTE:
            let p = framePalette[Int(c.value.palette)]
            return RGB(p.r, p.g, p.b).packed()
        case GHOSTTY_STYLE_COLOR_RGB:
            return RGB(c.value.rgb.r, c.value.rgb.g, c.value.rgb.b).packed()
        default:
            return nil
        }
    }

    /// The row under the viewport, while smooth scrolling shows part of it.
    private func updateBelowRow(_ session: TerminalSession, colors: Colors) {
        guard pixelOffset > 0 else {
            belowRow = nil
            return
        }
        var palette = [GhosttyColorRgb](repeating: GhosttyColorRgb(), count: 256)
        _ = palette.withUnsafeMutableBufferPointer { ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLOR_PALETTE, $0.baseAddress) }
        let cols = Int(columnCount)
        belowRow = session.withRowBelowViewport { terminal, y in
            var cells = GridRowCells(terminal: terminal, y: y, cols: cols, palette: palette)
            return buildRow(y: rows.count, colors: colors, selection: nil, cells: &cells)
        }
    }

    /// Placements to draw, uploading images whose pixels changed. Returns
    /// whether anything about them differs from the last frame.
    private func updateImages(_ session: TerminalSession) -> Bool {
        let collected = session.kittyImages(cellWidth: fonts.cellWidth, cellHeight: fonts.cellHeight) { id, generation in
            imageTextures[id]?.generation != generation
        }
        let draws = collected.draws, pixels = collected.pixels
        let virtualsChanged = collected.virtuals.map(\.imageID) != virtualPlacements.map(\.imageID)
            || collected.virtuals.map(\.generation) != virtualPlacements.map(\.generation)
        virtualPlacements = collected.virtuals
        for (id, (generation, image)) in pixels {
            if let texture = KittyImages.texture(image, device: device) { imageTextures[id] = (generation, texture) }
        }
        // Images no longer placed anywhere visible give their memory back.
        if imageTextures.count > draws.count + virtualPlacements.count + 8 {
            let live = Set(draws.map(\.imageID) + virtualPlacements.map(\.imageID))
            imageTextures = imageTextures.filter { live.contains($0.key) }
        }
        guard draws != imageDraws || virtualsChanged else { return false }
        imageDraws = draws
        return true
    }

    private struct Colors {
        var background: RGB
        var foreground: RGB
        var cursor: RGB
    }

    private func defaultColors() -> Colors {
        var bg = GhosttyColorRgb(), fg = GhosttyColorRgb(), cursor = GhosttyColorRgb()
        var hasCursor = false
        _ = ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLOR_BACKGROUND, &bg)
        _ = ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLOR_FOREGROUND, &fg)
        _ = ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLOR_CURSOR_HAS_VALUE, &hasCursor)
        if hasCursor { _ = ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLOR_CURSOR, &cursor) }
        let foreground = RGB(fg.r, fg.g, fg.b)
        return Colors(background: RGB(bg.r, bg.g, bg.b), foreground: foreground,
                      cursor: hasCursor ? RGB(cursor.r, cursor.g, cursor.b) : foreground)
    }

    // MARK: Rows → instances

    private func rebuildRows(all: Bool, colors: Colors, also extra: Set<Int>) {
        guard ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &rowIterator) == GHOSTTY_SUCCESS
        else { return }
        // For underline colors given as palette entries (SGR 58:5).
        _ = framePalette.withUnsafeMutableBufferPointer {
            ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLOR_PALETTE, $0.baseAddress)
        }
        // The theme's colors changed under forced text: every row's text again.
        let choicesChanged = forceThemePalette && updateThemeTextColors(colors)
        let all = all || choicesChanged
        var y = 0
        while ghostty_render_state_row_iterator_next(rowIterator), y < rows.count {
            defer { y += 1 }
            if !all, !extra.contains(y) {
                var rowDirty = false
                _ = ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_DIRTY, &rowDirty)
                if !rowDirty { continue }
            }
            guard ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &rowCells) == GHOSTTY_SUCCESS
            else { continue }
            var selection = GhosttyRenderStateRowSelection()
            selection.size = MemoryLayout<GhosttyRenderStateRowSelection>.size
            let selected = ghostty_render_state_row_get(
                rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_SELECTION, &selection) == GHOSTTY_SUCCESS
            var cells = StateRowCells(cells: rowCells)
            rows[y] = buildRow(y: y, colors: colors,
                               selection: selected ? Int(selection.start_x)...Int(selection.end_x) : nil, cells: &cells)
            // A prompt's row keeps the padding above or below it as it is.
            if paddingColor == .extend, y == 0 || y == rows.count - 1, !rows[y].keepsPadding {
                var raw: GhosttyRow = 0
                var prompt = GHOSTTY_ROW_SEMANTIC_NONE
                if ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_RAW, &raw) == GHOSTTY_SUCCESS {
                    _ = ghostty_row_get(raw, GHOSTTY_ROW_DATA_SEMANTIC_PROMPT, &prompt)
                }
                if prompt != GHOSTTY_ROW_SEMANTIC_NONE { rows[y].keepsPadding = true }
            }
        }
    }

    /// `font-feature = -calt` (or -liga) turns these off.
    var ligatures = true

    /// A printable ASCII cell whose glyph may become a ligature's alternate.
    private struct AsciiCell {
        var x: Int
        var code: UInt16
        var style: FontSet.Style
        var color: UInt32
        var left: Float
        var top: Float
    }
    private var asciiCells: [AsciiCell] = []
    /// The cursor's cell as of this frame's rows, and the row being built.
    private var shapingCursor: (row: Int, col: Int)?
    private var buildingRow = -1

    /// Powerline's shapes drawn to fit their cells (Ghostty's list): carried
    /// into the padding, they'd stretch.
    /// Box drawing, block elements, legacy computing symbols and powerline
    /// glyphs: drawn to meet the cells around them (Ghostty's `noMinContrast`).
    private static func isGraphicsElement(_ cp: UInt32) -> Bool {
        switch cp {
        case 0x2500...0x259F, 0x1FB00...0x1FBFF, 0x1CC00...0x1CEBF, 0xE0B0...0xE0D7: true
        default: false
        }
    }

    private static func isPowerline(_ cp: UInt32) -> Bool {
        switch cp {
        case 0xE0B0...0xE0C8, 0xE0CA, 0xE0CC...0xE0D2, 0xE0D4: true
        default: false
        }
    }

    /// Characters ligatures are made of; a word needs two in a row to be shaped.
    private static func ligaturePart(_ c: UInt16) -> Bool {
        switch c {
        case 0x21, 0x23...0x26, 0x2A, 0x2B, 0x2D...0x2F, 0x3A...0x3F, 0x40, 0x5C, 0x5E, 0x5F, 0x7C, 0x7E,
             0x28, 0x29, 0x5B, 0x5D, 0x7B, 0x7D: true
        default: false
        }
    }

    /// Emit the row's ASCII glyphs, shaping words like `->`, `!==`, `|>`.
    private func flushAscii(into row: inout Row) {
        var start = 0
        let cursorX = buildingRow == shapingCursor?.row ? shapingCursor?.col : nil
        while start < asciiCells.count {
            // A word: consecutive cells of one style and color, never across
            // the cursor (its block redraws one cell's glyph), as Ghostty splits runs.
            var end = start + 1
            while end < asciiCells.count, asciiCells[end].x == asciiCells[end - 1].x + 1,
                  asciiCells[end].style == asciiCells[start].style, asciiCells[end].color == asciiCells[start].color,
                  asciiCells[end].x != cursorX, asciiCells[end - 1].x != cursorX { end += 1 }
            var alternates: [CGGlyph?]?
            if ligatures, end - start >= 2,
               (start + 1..<end).contains(where: { Self.ligaturePart(asciiCells[$0].code) && Self.ligaturePart(asciiCells[$0 - 1].code) }) {
                alternates = fonts.contextualGlyphs(asciiCells[start..<end].map(\.code), style: asciiCells[start].style)
            }
            for i in start..<end {
                let cell = asciiCells[i]
                let entry = alternates?[i - start].flatMap { atlas.entry(glyph: $0, style: cell.style) }
                    ?? atlas.entry(scalar: UInt32(cell.code), style: cell.style, span: 1)
                guard let e = entry, e.width > 0 else { continue }
                row.glyphs.append(GlyphInstance(
                    rect: SIMD4(cell.left + Float(e.offsetX), cell.top + Float(e.offsetY), Float(e.width), Float(e.height)),
                    uv: SIMD4(Float(e.x), Float(e.y), Float(e.width), Float(e.height)),
                    color: cell.color, flags: e.isColor ? 1 : 0))
                row.glyphColumns.append(UInt16(cell.x))
            }
            start = end
        }
        asciiCells.removeAll(keepingCapacity: true)
    }

    private func buildRow<Cells: RowCellSource>(y: Int, colors: Colors, selection: ClosedRange<Int>?,
                                                cells: inout Cells) -> Row {
        buildingRow = y
        var row = Row()
        let cw = Float(fonts.cellWidth), ch = Float(fonts.cellHeight)
        let top = origin.y + Float(y) * ch
        var x = 0
        asciiCells.removeAll(keepingCapacity: true)

        while cells.next() {
            defer { x += 1 }
            let left = origin.x + Float(x) * cw

            let graphemes = cells.graphemeCount
            var style = GhosttyStyle()
            _ = cells.style(&style)
            // The cell's code points, read once (a single one without the array).
            var cp: UInt32 = 0
            if graphemes == 1 {
                cp = cells.firstCodepoint()
            } else if graphemes > 1 {
                let count = Int(graphemes)
                if codepoints.count < count { codepoints = [UInt32](repeating: 0, count: count) }
                codepoints.withUnsafeMutableBufferPointer { cells.codepoints($0) }
                cp = codepoints[0]
            }
            if cp == KittyPlaceholders.codepoint {
                // An image cell: nothing to draw as text.
                if graphemes == 1 { codepoints[0] = cp }
                row.placeholders.append(KittyPlaceholders.cell(x: x, style: style, codepoints: codepoints[0..<Int(graphemes)]))
                continue
            }

            var fg = colors.foreground
            if graphemes > 0 || style.inverse, let color = cells.foreground() { fg = color }
            // `bold-bright`: bold text in the theme's bright ANSI colors.
            if style.bold, appliesBoldBright, !style.inverse,
               let index = cells.foregroundPaletteIndex(), index < 8 {
                let bright = framePalette[Int(index) + 8]
                fg = RGB(bright.r, bright.g, bright.b)
            }
            var bg = cells.background()
            // Its own background, as Ghostty judges whether a row may be carried.
            let ownBackground = bg
            if style.inverse {
                (fg, bg) = (bg ?? colors.background, fg)
            }

            let span = graphemes > 0 && cells.isWide ? 2 : 1
            if span == 2 { row.wideColumns.insert(UInt16(x)) }

            if let bg {
                let color = bg.packed()
                row.rects.append(RectInstance(rect: SIMD4(left, top, cw * Float(span), ch), color: color))
                if paddingColor != .background {
                    // (A wide character's second cell is inside its run already.)
                    if let last = row.backgrounds.last, last.end >= x, last.color == color {
                        row.backgrounds[row.backgrounds.count - 1].end = max(last.end, x + span)
                    } else {
                        row.backgrounds.append((x, x + span, color))
                    }
                }
            }
            if paddingColor != .background, ownBackground == nil || ownBackground == colors.background {
                row.keepsPadding = true
            }
            if paddingColor != .background, graphemes > 0, Self.isPowerline(cp) { row.keepsPadding = true }

            guard graphemes > 0, !style.invisible else { continue }
            // (Reversed, the text is in what was asked for as the background.)
            if forceThemePalette, Self.programChosen(style.inverse ? style.bg_color : style.fg_color) { fg = themed(fg) }
            if minimumContrast > 1, !Self.isGraphicsElement(cp) {
                fg = fg.readable(on: bg ?? colors.background, minimum: minimumContrast)
            }
            if let selectionForeground, let selection, selection.contains(x) { fg = selectionForeground }
            let fgColor = fg.packed(alpha: style.faint ? 128 : 255)

            var fontStyle: FontSet.Style = []
            if style.bold { fontStyle.insert(.bold) }
            if style.italic { fontStyle.insert(.italic) }

            let entry: GlyphAtlas.Entry?
            if graphemes == 1 {
                if cp > 0x20, cp < 0x7F, span == 1 {
                    // Drawn after the row, once ligatures are known.
                    asciiCells.append(AsciiCell(x: x, code: UInt16(cp), style: fontStyle, color: fgColor, left: left, top: top))
                    appendDecorations(style: style, color: fgColor, left: left, top: top, width: cw, into: &row)
                    continue
                }
                entry = atlas.entry(scalar: cp, style: fontStyle, span: span)
            } else {
                let count = Int(graphemes)  // read into `codepoints` above
                var cluster = String.UnicodeScalarView()
                for cp in codepoints[0..<count] { if let s = Unicode.Scalar(cp) { cluster.append(s) } }
                entry = atlas.entry(cluster: String(cluster), style: fontStyle, span: span)
            }

            if let e = entry, e.width > 0 {
                row.glyphs.append(GlyphInstance(
                    rect: SIMD4(left + Float(e.offsetX), top + Float(e.offsetY), Float(e.width), Float(e.height)),
                    uv: SIMD4(Float(e.x), Float(e.y), Float(e.width), Float(e.height)),
                    color: fgColor, flags: e.isColor ? 1 : 0))
                row.glyphColumns.append(UInt16(x))
            }

            appendDecorations(style: style, color: fgColor, left: left, top: top, width: cw * Float(span), into: &row)
        }

        flushAscii(into: &row)

        // The edge cells' colors out to the pane's sides.
        if paddingColor != .background {
            if let first = row.backgrounds.first, first.start == 0, origin.x > 0 {
                row.rects.append(RectInstance(rect: SIMD4(0, top, origin.x, ch), color: first.color))
            }
            if let last = row.backgrounds.last, last.end >= x {
                row.rects.append(RectInstance(rect: SIMD4(origin.x + Float(x) * cw, top, Self.beyond, ch), color: last.color))
            }
        }

        // (Drawn over the cell backgrounds and under the text, with the rows'
        // round it: assembleInstances.)
        row.selection = selection.map { $0.lowerBound..<($0.upperBound + 1) }
        return row
    }

    /// Whether `bold-bright` brightens bold text for the theme drawn.
    private var appliesBoldBright: Bool {
        switch boldBright {
        case .off: false
        case .always: true
        case .light: !themeIsDark
        case .dark: themeIsDark
        }
    }

    private func appendDecorations(style: GhosttyStyle, color: UInt32, left: Float, top: Float,
                                   width: Float, into row: inout Row) {
        let thickness = Float(fonts.underlineThickness)
        if style.underline != GHOSTTY_SGR_UNDERLINE_NONE {
            let y = top + Float(fonts.underlinePosition)
            let line = underlineColor(style) ?? color
            switch style.underline {
            case GHOSTTY_SGR_UNDERLINE_DOUBLE:
                row.rects.append(RectInstance(rect: SIMD4(left, y, width, thickness), color: line))
                row.rects.append(RectInstance(rect: SIMD4(left, y - thickness * 2, width, thickness), color: line))
            case GHOSTTY_SGR_UNDERLINE_CURLY:
                // A wave, one period per cell, in steps a pixel or two wide.
                let step = max(1, Float(fonts.scale)), amplitude = max(thickness, Float(fonts.cellHeight) / 16)
                let period = Float(fonts.cellWidth)
                var x: Float = 0
                while x < width {
                    let phase = (left + x - origin.x).truncatingRemainder(dividingBy: period) / period
                    let dy = amplitude * sin(phase * 2 * .pi)
                    row.rects.append(RectInstance(rect: SIMD4(left + x, y - dy, min(step, width - x), thickness), color: line))
                    x += step
                }
            case GHOSTTY_SGR_UNDERLINE_DOTTED, GHOSTTY_SGR_UNDERLINE_DASHED:
                let dotted = style.underline == GHOSTTY_SGR_UNDERLINE_DOTTED
                let on = dotted ? max(thickness, Float(fonts.scale)) : Float(fonts.cellWidth) / 2
                let gap = dotted ? on : Float(fonts.cellWidth) / 4
                var x: Float = 0
                while x < width {
                    row.rects.append(RectInstance(rect: SIMD4(left + x, y, min(on, width - x), thickness), color: line))
                    x += on + gap
                }
            default:
                row.rects.append(RectInstance(rect: SIMD4(left, y, width, thickness), color: line))
            }
        }
        if style.strikethrough {
            row.rects.append(RectInstance(
                rect: SIMD4(left, top + Float(fonts.strikethroughPosition), width, thickness), color: color))
        }
        if style.overline {
            row.rects.append(RectInstance(rect: SIMD4(left, top, width, thickness), color: color))
        }
    }

    // MARK: Cursor & assembly

    private func assembleInstances(colors: Colors, focused: Bool) {
        scratchRects.removeAll(keepingCapacity: true)
        scratchGlyphs.removeAll(keepingCapacity: true)
        scratchEffects.removeAll(keepingCapacity: true)
        // Above the first row and below the last (or the one smooth
        // scrolling shows under it), their cells' colors.
        bandRects.removeAll(keepingCapacity: true)
        if paddingColor != .background, let first = rows.first, let last = belowRow ?? rows.last {
            let always = paddingColor == .extendAlways || alternateScreen
            let cw = Float(fonts.cellWidth)
            func carry(_ row: Row, from y: Float, height: Float) {
                for run in row.backgrounds {
                    let left = run.start == 0 ? 0 : origin.x + Float(run.start) * cw
                    let right = run.end >= Int(columnCount) ? origin.x + Float(columnCount) * cw + Self.beyond
                        : origin.x + Float(run.end) * cw
                    bandRects.append(RectInstance(rect: SIMD4(left, y, right - left, height), color: run.color))
                }
            }
            if origin.y > 0, always || !first.keepsPadding { carry(first, from: 0, height: origin.y) }
            if always || !last.keepsPadding {
                carry(last, from: origin.y + Float(rows.count) * Float(fonts.cellHeight), height: Self.beyond)
            }
        }
        for row in rows {
            scratchRects.append(contentsOf: row.rects)
        }
        // The selection over the cells' backgrounds, its outline from every
        // row's columns (rounded where it turns, `selection-round-corners`).
        if rows.contains(where: { $0.selection != nil }) {
            scratchRects += selectionShapes(rows.map(\.selection))
        }
        if let s = shine {
            let progress = Float((clock() - s.start) / Self.shineDuration)
            if progress >= 1 || progress < 0 { shine = nil } else { scratchEffects += shineEffects(s.spans, progress: progress) }
        }
        if let belowRow { scratchRects.append(contentsOf: belowRow.rects) }
        if !searchHighlights.isEmpty {
            let cw = Float(fonts.cellWidth), ch = Float(fonts.cellHeight)
            // System find colors: yellow for every match, orange for the current one.
            let match = RGB(0xff, 0xd6, 0x0a).packed(alpha: 0x70), current = RGB(0xff, 0x9f, 0x0a).packed(alpha: 0xc0)
            for h in searchHighlights where h.row < rows.count {
                scratchRects.append(RectInstance(
                    rect: SIMD4(origin.x + Float(h.columns.lowerBound) * cw, origin.y + Float(h.row) * ch,
                                Float(h.columns.count) * cw, ch),
                    color: h.selected ? current : match))
            }
        }
        if !linkSpans.isEmpty {
            let cw = Float(fonts.cellWidth), ch = Float(fonts.cellHeight)
            let thickness = max(Float(fonts.underlineThickness), Float(fonts.scale))
            for span in linkSpans where span.row < rows.count {
                scratchRects.append(RectInstance(
                    rect: SIMD4(origin.x + Float(span.columns.lowerBound) * cw,
                                origin.y + Float(span.row) * ch + Float(fonts.underlinePosition),
                                Float(span.columns.count) * cw, thickness),
                    color: colors.foreground.packed()))
            }
        }

        var cursor = GhosttyRenderStateCursor()
        cursor.size = MemoryLayout<GhosttyRenderStateCursor>.size
        _ = ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cursor)

        var cursorGlyph: GlyphInstance?, copyCursorGlyph: GlyphInstance?
        /// Where a block cursor covers a cell this frame (a suggestion's first character there takes its text color).
        var blockCell: (row: Int, col: Int)?
        cursorBlinks = cursor.blinking && focused && preedit.isEmpty && copyCursor == nil
        // A trail runs out even while the cursor isn't drawn (a blink's off half).
        if let t = trail, clock() - t.start >= trailStyle.duration { trail = nil }
        if !preedit.isEmpty, cursor.viewport_has_value {
            appendPreedit(at: cursor, colors: colors)
        } else if cursorBlinks, !blinkOn {
            // The off half of a blink: no cursor this frame.
        } else if cursor.visible, cursor.viewport_has_value, Int(cursor.viewport_y) < rows.count {
            let row = rows[Int(cursor.viewport_y)]
            // On a wide character's second cell: the character's first. On a
            // wide character: both its cells (Ghostty's way), so the block
            // doesn't cut it in half and hide the rest.
            let column = cursor.wide_tail && cursor.viewport_x > 0 ? cursor.viewport_x - 1 : cursor.viewport_x
            let cells: Float = row.wideColumns.contains(column) ? 2 : 1
            let cw = Float(fonts.cellWidth), ch = Float(fonts.cellHeight)
            let left = origin.x + Float(column) * cw
            let top = origin.y + Float(cursor.viewport_y) * ch
            let width = cw * cells
            let color = colors.cursor.packed()
            // `cursor-thickness`: 0.5 to 3 points, in drawable pixels.
            let thin = max(1, Float(CGFloat(cursorThickness) * fonts.scale).rounded())

            // `cursor-style-force`: the configured shape, whatever the program asked for.
            var style = forcedCursorStyle ?? cursor.visual_style
            if !focused || copyCursor != nil { style = GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW }
            let cell = SIMD4(left, top, width, ch)
            // Where it draws: a bar's or an underline's strip of the cell.
            let shape = switch style {
            case GHOSTTY_CURSOR_STYLE_BAR: SIMD4(left, top, thin, ch)
            case GHOSTTY_CURSOR_STYLE_UNDERLINE: SIMD4(left, top + ch - thin, width, thin)
            default: cell
            }

            // `cursor-smooth`: glide from where it was drawn to its new cell.
            var at = shape
            if cursorSmooth, focused, preedit.isEmpty, !Motion.reduced {
                let now = clock()
                if let g = glide {
                    let p = Float((now - g.start) / Self.glideDuration)
                    if p >= 1 || p < 0 {
                        glide = nil
                    } else {
                        at = g.from + (g.to - g.from) * (1 - pow(1 - p, 3))
                        // Moved again mid-glide: go on from here.
                        if g.to != shape { glide = (from: at, to: shape, start: now) }
                    }
                }
                if let last = drawnCursorShape, glide == nil, last != shape, last.z == shape.z, last.w == shape.w {
                    glide = (from: last, to: shape, start: now)
                    at = last
                }
                drawnCursorShape = shape
            } else {
                glide = nil
                drawnCursorShape = nil
            }
            let resting = glide == nil

            // `cursor-trail`: where it moved from fades out behind it.
            let place = (column: Int(column), row: Int(cursor.viewport_y))
            if cursorTrail, focused, !Motion.reduced {
                let now = clock()
                // A jump of the cursor itself: not the cells changing size
                // (a font zoom, a resize), nor typing or output going on.
                if let last = lastCursorRect, let from = lastCursorCell, last.z == cell.z, last.w == cell.w,
                   Self.isJump(from: from, to: place) {
                    trail = (last, lastCursorShape ?? last, now)
                }
                lastCursorRect = cell
                lastCursorShape = shape
                lastCursorCell = place
                if let t = trail {
                    let progress = Float((now - t.start) / trailStyle.duration)
                    if progress >= 1 || progress < 0 {
                        trail = nil
                    } else {
                        appendTrail(from: t.from, fromShape: t.fromShape, to: cell, shape: shape, progress: progress,
                                    color: colors.cursor)
                    }
                }
            } else {
                lastCursorRect = nil
                lastCursorShape = nil
                lastCursorCell = nil
                trail = nil
            }

            // `cursor-rounded`: the corners rounded; a bar or underline is a capsule.
            let radius: Float = cursorRounded && style != GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW
                ? (style == GHOSTTY_CURSOR_STYLE_BLOCK ? min(width, ch) * 0.22 : thin / 2).rounded() : 0
            func cursorRect(_ r: SIMD4<Float>) -> RectInstance {
                RectInstance(rect: r, color: color,
                             corners: radius > 0 ? RectInstance.corners(topLeft: radius, topRight: radius, bottomRight: radius, bottomLeft: radius) : 0)
            }
            switch style {
            case GHOSTTY_CURSOR_STYLE_BLOCK:
                scratchRects.append(cursorRect(at))
                if resting {
                    blockCell = (Int(cursor.viewport_y), Int(column))
                    // Redraw the glyph under the block in the background color (or
                    // `cursor-text`) so it stays legible.
                    if let i = row.glyphColumns.firstIndex(of: column) {
                        var g = row.glyphs[i]
                        if g.flags & 1 == 0 { g.color = (cursorText ?? colors.background).packed() }
                        cursorGlyph = g
                    }
                }
            case GHOSTTY_CURSOR_STYLE_BAR, GHOSTTY_CURSOR_STYLE_UNDERLINE:
                scratchRects.append(cursorRect(at))
            default:  // hollow block
                scratchRects.append(RectInstance(rect: SIMD4(at.x, at.y, at.z, thin), color: color))
                scratchRects.append(RectInstance(rect: SIMD4(at.x, at.y + at.w - thin, at.z, thin), color: color))
                scratchRects.append(RectInstance(rect: SIMD4(at.x, at.y, thin, at.w), color: color))
                scratchRects.append(RectInstance(rect: SIMD4(at.x + at.z - thin, at.y, thin, at.w), color: color))
            }
        }

        // Copy mode's cursor: a block, its character in the background color over it.
        if let mark = copyCursor, mark.row >= 0, mark.row < rows.count, mark.col >= 0, mark.col < Int(columnCount) {
            let cw = Float(fonts.cellWidth), ch = Float(fonts.cellHeight)
            scratchRects.append(RectInstance(
                rect: SIMD4(origin.x + Float(mark.col) * cw, origin.y + Float(mark.row) * ch, cw * (mark.wide ? 2 : 1), ch),
                color: colors.cursor.packed()))
            let row = rows[mark.row]
            if let i = row.glyphColumns.firstIndex(of: UInt16(mark.col)) {
                var g = row.glyphs[i]
                if g.flags & 1 == 0 { g.color = (cursorText ?? colors.background).packed() }
                copyCursorGlyph = g
            }
        }

        for row in rows {
            scratchGlyphs.append(contentsOf: row.glyphs)
        }
        if let belowRow { scratchGlyphs.append(contentsOf: belowRow.glyphs) }
        appendGhost(colors: colors, blockCell: blockCell)
        if let cursorGlyph { scratchGlyphs.append(cursorGlyph) }
        scratchGlyphs.append(contentsOf: ghostGlyphs)
        if let copyCursorGlyph { scratchGlyphs.append(copyCursorGlyph) }
        if !preedit.isEmpty { scratchGlyphs.append(contentsOf: preeditGlyphs) }
    }

    /// The suggestion's glyphs, rasterized ahead (as the composition's are).
    private func warmGhost() {
        guard let ghost, ghost.room > 0 else { return }
        var column = 0
        for character in ghost.text {
            let span = character.unicodeScalars.first.map(Self.isWide) == true ? 2 : 1
            guard column + span <= ghost.room else { break }
            let scalars = character.unicodeScalars
            _ = scalars.count == 1
                ? atlas.entry(scalar: scalars.first!.value, style: [], span: span)
                : atlas.entry(cluster: String(character), style: [], span: span)
            column += span
        }
    }

    /// How much of the text's color a suggestion has: 3.5:1 or more on the
    /// default themes' backgrounds (it's read before it's taken), and still
    /// well short of what's typed (some 15:1).
    static let ghostAlpha: UInt8 = 140

    /// The suggestion's glyphs, dimmed, from the cursor's cell on as far as
    /// it has room. Under a block cursor its first character takes the
    /// cursor's text color, as the grid's would. Not while composing.
    private func appendGhost(colors: Colors, blockCell: (row: Int, col: Int)?) {
        ghostGlyphs.removeAll(keepingCapacity: true)
        guard let ghost, preedit.isEmpty, ghost.row < rows.count, ghost.room > 0 else { return }
        let cw = Float(fonts.cellWidth), ch = Float(fonts.cellHeight)
        let top = origin.y + Float(ghost.row) * ch
        var column = 0
        let dim = colors.foreground.packed(alpha: Self.ghostAlpha)
        for character in ghost.text {
            let span = character.unicodeScalars.first.map(Self.isWide) == true ? 2 : 1
            guard column + span <= ghost.room else { break }
            let scalars = character.unicodeScalars
            let entry = scalars.count == 1
                ? atlas.entry(scalar: scalars.first!.value, style: [], span: span)
                : atlas.entry(cluster: String(character), style: [], span: span)
            if let e = entry, e.width > 0 {
                let left = origin.x + Float(ghost.col + column) * cw
                var color = dim
                if column == 0, let b = blockCell, b.row == ghost.row, b.col == ghost.col {
                    color = (cursorText ?? colors.background).packed()
                }
                ghostGlyphs.append(GlyphInstance(
                    rect: SIMD4(left + Float(e.offsetX), top + Float(e.offsetY), Float(e.width), Float(e.height)),
                    uv: SIMD4(Float(e.x), Float(e.y), Float(e.width), Float(e.height)),
                    color: color, flags: e.isColor ? 1 : 0))
            }
            column += span
        }
    }

    /// Whether the cursor going `from` one cell `to` another is a jump worth
    /// a trail: not a step along its row (typing, output, a backspace, a wide
    /// character), nor a return to the line's start on its row or the next
    /// (a newline, output scrolling the screen, a progress bar redrawn).
    static func isJump(from: (column: Int, row: Int), to: (column: Int, row: Int)) -> Bool {
        if from == to { return false }
        if to.row == from.row, abs(to.column - from.column) <= 2 { return false }
        if to.column <= 1, to.row == from.row || to.row == from.row + 1 { return false }
        return true
    }

    /// The trail `progress` (0 to 1) of the way through: cell-sized
    /// rects from its tail to the cursor, the tail catching up as it goes,
    /// fainter toward the tail and as a whole as it fades.
    static func trailRects(from: SIMD4<Float>, to: SIMD4<Float>, progress: Float, color: RGB, steps: Int = 8) -> [RectInstance] {
        let p = max(0, min(1, progress))
        let eased = 1 - (1 - p) * (1 - p)
        let tail = from + (to - from) * eased
        guard abs(tail.x - to.x) + abs(tail.y - to.y) > 0.5 else { return [] }
        return (0..<steps).map { k in
            let f = Float(k) / Float(steps)
            let rect = tail + (to - tail) * f
            let alpha = (1 - p) * 0.45 * (Float(k) + 1) / Float(steps)
            return RectInstance(rect: rect, color: color.packed(alpha: UInt8(max(0, min(255, alpha * 255)))))
        }
    }

    /// The trail `progress` of the way through, in `trailStyle`'s look.
    private func appendTrail(from: SIMD4<Float>, fromShape: SIMD4<Float>, to cell: SIMD4<Float>, shape: SIMD4<Float>,
                             progress: Float, color: RGB) {
        switch trailStyle {
        case .fade:
            scratchRects += Self.trailRects(from: from, to: cell, progress: progress, color: color)
        case .smear:
            if let quad = Self.smearQuad(from: fromShape, to: shape, progress: progress) {
                scratchEffects.append(EffectInstance(quad: quad, color: color.packed(), kind: .solid))
            }
        case .comet, .rainbow:
            if let streak = Self.streak(from: from, to: cell, progress: progress, color: color, rainbow: trailStyle == .rainbow) {
                scratchEffects.append(streak)
            }
        case .ripple:
            scratchEffects.append(Self.ripple(around: cell, progress: progress, color: color, scale: Float(fonts.scale)))
        }
    }

    /// `smear`: the cursor's shape stretched from where it was to where it
    /// is, `progress` of the way: each corner on its way from its old place
    /// to its new one, those leading the move arriving first and the
    /// trailing ones last, so it pulls out ahead and catches up. Nil once
    /// it's back to the cursor's own shape (or it didn't move).
    static func smearQuad(from: SIMD4<Float>, to: SIMD4<Float>, progress: Float) -> [SIMD2<Float>]? {
        let p = max(0, min(1, progress))
        func corners(_ r: SIMD4<Float>) -> [SIMD2<Float>] {
            [SIMD2(r.x, r.y), SIMD2(r.x + r.z, r.y), SIMD2(r.x, r.y + r.w), SIMD2(r.x + r.z, r.y + r.w)]
        }
        let old = corners(from), new = corners(to)
        let center = SIMD2(to.x + to.z / 2, to.y + to.w / 2)
        let motion = center - SIMD2(from.x + from.z / 2, from.y + from.w / 2)
        let distance = simd_length(motion)
        guard distance > 0.5 else { return nil }
        let direction = motion / distance
        let quad = (0..<4).map { i -> SIMD2<Float> in
            let offset = new[i] - center
            // 1: the corner on both sides it moves toward; -1: the far one.
            let lead = ((offset.x < 0 ? -1 : 1) * direction.x + (offset.y < 0 ? -1 : 1) * direction.y)
                / max(0.001, abs(direction.x) + abs(direction.y))
            let span = 1 - 0.55 * (lead + 1) / 2
            let t = min(1, p / span)
            let eased = 1 - (1 - t) * (1 - t) * (1 - t)
            return old[i] + (new[i] - old[i]) * eased
        }
        guard zip(quad, new).contains(where: { simd_length($0 - $1) > 0.5 }) else { return nil }
        return quad
    }

    /// `comet` (and `rainbow`): a tail from the cursor's old cell to its new
    /// one, as wide as the cursor at its head and tapering away from it,
    /// fainter toward its end; the end catches up and it fades as `progress`
    /// goes. Nil once it's too short to see.
    static func streak(from: SIMD4<Float>, to: SIMD4<Float>, progress: Float, color: RGB, rainbow: Bool) -> EffectInstance? {
        let p = max(0, min(1, progress))
        let center = SIMD2(to.x + to.z / 2, to.y + to.w / 2)
        let start = SIMD2(from.x + from.z / 2, from.y + from.w / 2)
        let eased = 1 - (1 - p) * (1 - p)
        let tail = start + (center - start) * eased
        let distance = simd_length(center - tail)
        guard distance > 1 else { return nil }
        let along = (center - tail) / distance, across = SIMD2(-along.y, along.x)
        // It ends where its way in meets the cursor's edge (the cursor draws itself).
        let reach = min(along.x != 0 ? to.z / 2 / abs(along.x) : .infinity, along.y != 0 ? to.w / 2 / abs(along.y) : .infinity)
        let head = center - along * reach
        let length = distance - reach
        guard length > 1 else { return nil }
        // The cursor's own extent across the way it moved.
        let headWidth = abs(across.x) * to.z + abs(across.y) * to.w
        let half = headWidth / 2 + 1, margin: Float = 1
        return EffectInstance(
            quad: [tail + across * half - along * margin, head + across * half + along * margin,
                   tail - across * half - along * margin, head - across * half + along * margin],
            a: SIMD4(tail.x, tail.y, head.x, head.y),
            b: SIMD4(headWidth * 0.15, headWidth, 0.8 * (1 - p), rainbow ? p * 0.6 : -1),
            color: color.packed(), kind: .streak)
    }

    /// `ripple`: the cursor's outline, grown `progress` of the way out from
    /// its cell and fading as it goes.
    static func ripple(around cell: SIMD4<Float>, progress: Float, color: RGB, scale: Float) -> EffectInstance {
        let p = max(0, min(1, progress))
        let eased = 1 - (1 - p) * (1 - p) * (1 - p)
        let grow = eased * max(cell.z, cell.w) * 1.2
        let center = SIMD2(cell.x + cell.z / 2, cell.y + cell.w / 2)
        let half = SIMD2(cell.z / 2, cell.w / 2) + grow
        let width = max(1.5, 1.5 * scale)
        let radius = min(half.x, half.y) * (0.2 + 0.5 * eased)
        let reach = half + width + 2
        return EffectInstance(
            rect: SIMD4(center.x - reach.x, center.y - reach.y, reach.x * 2, reach.y * 2),
            a: SIMD4(center.x, center.y, half.x, half.y), b: SIMD4(radius, width, 0.9 * (1 - p) * (1 - p), 0),
            color: color.packed(), kind: .ring)
    }

    // MARK: Selection

    /// The corners' radius of a rounded selection, in pixels.
    var selectionRadius: Float { (min(Float(fonts.cellWidth) * 0.4, Float(fonts.cellHeight) * 0.25)).rounded() }

    private func selectionShapes(_ spans: [Range<Int>?]) -> [RectInstance] {
        Self.selectionShapes(spans, origin: origin, cell: SIMD2(Float(fonts.cellWidth), Float(fonts.cellHeight)),
                             radius: roundSelection ? selectionRadius : 0, color: selectionColor.packed())
    }

    /// The selection, a rect a row (`spans`: the columns selected on each
    /// row, top to bottom), as its outline goes: with `radius`, a corner
    /// where it turns outward is rounded, and where it turns inward (a
    /// selection across lines that steps in or out) a fillet in the corner
    /// beside it rounds that one too. A corner where the row above or below
    /// carries the edge straight on stays square.
    static func selectionShapes(_ spans: [Range<Int>?], origin: SIMD2<Float>, cell: SIMD2<Float>, radius: Float,
                                color: UInt32) -> [RectInstance] {
        var shapes: [RectInstance] = []
        func covers(_ y: Int, _ x: Int) -> Bool { y >= 0 && y < spans.count && spans[y]?.contains(x) == true }
        for (y, span) in spans.enumerated() {
            guard let span, !span.isEmpty else { continue }
            let s = span.lowerBound, e = span.upperBound
            let left = origin.x + Float(s) * cell.x, right = origin.x + Float(e) * cell.x
            let top = origin.y + Float(y) * cell.y, bottom = top + cell.y
            let rect = SIMD4(left, top, right - left, cell.y)
            guard radius > 0 else {
                shapes.append(RectInstance(rect: rect, color: color))
                continue
            }
            // Each corner's neighbours in the rows above and below: the cell
            // just outside its edge, and the one just inside.
            let upOut = covers(y - 1, s - 1), upIn = covers(y - 1, s)
            let upEndIn = covers(y - 1, e - 1), upEndOut = covers(y - 1, e)
            let downOut = covers(y + 1, s - 1), downIn = covers(y + 1, s)
            let downEndIn = covers(y + 1, e - 1), downEndOut = covers(y + 1, e)
            let r = min(radius, rect.z / 2, rect.w / 2)
            shapes.append(RectInstance(rect: rect, color: color, corners: RectInstance.corners(
                topLeft: upIn ? 0 : r, topRight: upEndIn ? 0 : r, bottomRight: downEndIn ? 0 : r, bottomLeft: downIn ? 0 : r)))
            // Inner corners: the row above or below goes on past this one's end.
            let f = min(radius, cell.x / 2, cell.y / 2)
            func fillet(_ x: Float, _ y: Float, round corner: UInt32) {
                shapes.append(RectInstance(rect: SIMD4(x, y, f, f), color: color, shape: 1 | corner << 1))
            }
            if upOut && upIn { fillet(left - f, top, round: 3) }
            if upEndIn && upEndOut { fillet(right, top, round: 2) }
            if downOut && downIn { fillet(left - f, bottom - f, round: 0) }
            if downEndIn && downEndOut { fillet(right, bottom - f, round: 1) }
        }
        return shapes
    }

    /// Start the copy shine (`copy-shine`) over what was selected in the
    /// last frame (⌘C, copy on select, copy mode's y, which leaves nothing
    /// selected). Whether it started: with nothing selected, or Reduce
    /// Motion on, it doesn't.
    @discardableResult
    func shineSelection() -> Bool {
        guard copyShine, !Motion.reduced else { return false }
        let spans = rows.map(\.selection)
        guard spans.contains(where: { $0 != nil }) else { return false }
        shine = (spans, clock())
        return true
    }

    /// The shine `p` of the way across: a slanted band of light sweeping
    /// the selection's rows from its left to past its right, brightening
    /// and fading as it goes.
    private func shineEffects(_ spans: [Range<Int>?], progress p: Float) -> [EffectInstance] {
        let shapes = selectionShapes(spans).filter { $0.shape == 0 }
        guard let first = shapes.first else { return [] }
        var minX = first.rect.x, maxX = first.rect.x + first.rect.z, minY = first.rect.y, maxY = first.rect.y + first.rect.w
        for r in shapes {
            minX = min(minX, r.rect.x)
            maxX = max(maxX, r.rect.x + r.rect.z)
            minY = min(minY, r.rect.y)
            maxY = max(maxY, r.rect.y + r.rect.w)
        }
        let halfWidth = max(Float(fonts.cellWidth) * 2.5, (maxX - minX) * 0.08)
        let slant = min(0.4, (maxX - minX) / max(1, maxY - minY) * 0.25)
        let eased = p < 0.5 ? 2 * p * p : 1 - (2 - 2 * p) * (2 - 2 * p) / 2
        // From wholly before its left edge to wholly past its right.
        let from = minX - halfWidth, to = maxX + halfWidth + (maxY - minY) * slant
        let center = from + (to - from) * eased
        let strength = 0.6 * sin(Float.pi * p)
        // Light on a selection dark enough to show it; on a pale one, the text's color.
        let light = selectionColor.luminance < 0.7 ? RGB(255, 255, 255) : lastForeground
        return shapes.map {
            EffectInstance(rect: $0.rect, a: SIMD4(center, halfWidth, slant, strength), b: SIMD4(minY, 0, 0, 0),
                           color: light.packed(), kind: .shine, corners: $0.corners)
        }
    }

    /// The default text color, as of the last rows built.
    private var lastForeground = RGB(255, 255, 255)

    // MARK: GPU

    /// Lay the composition out cell by cell from the cursor: an opaque backing
    /// so the grid underneath doesn't show through, the text, and an underline.
    /// The atlas generation the rows' glyphs were placed in.
    private var rowsGeneration = -1

    /// The composition's glyphs, rasterized ahead (appendPreedit then finds them).
    private func warmPreedit() {
        for character in preedit {
            let span = character.unicodeScalars.first.map(Self.isWide) == true ? 2 : 1
            let scalars = character.unicodeScalars
            _ = scalars.count == 1
                ? atlas.entry(scalar: scalars.first!.value, style: [], span: span)
                : atlas.entry(cluster: String(character), style: [], span: span)
        }
    }

    private func appendPreedit(at cursor: GhosttyRenderStateCursor, colors: Colors) {
        let cw = Float(fonts.cellWidth), ch = Float(fonts.cellHeight)
        let top = origin.y + Float(cursor.viewport_y) * ch
        var left = origin.x + Float(cursor.viewport_x) * cw
        let start = left
        var glyphs: [GlyphInstance] = []
        for character in preedit {
            let span = character.unicodeScalars.first.map(Self.isWide) == true ? 2 : 1
            let scalars = character.unicodeScalars
            let entry = scalars.count == 1
                ? atlas.entry(scalar: scalars.first!.value, style: [], span: span)
                : atlas.entry(cluster: String(character), style: [], span: span)
            if let e = entry, e.width > 0 {
                glyphs.append(GlyphInstance(
                    rect: SIMD4(left + Float(e.offsetX), top + Float(e.offsetY), Float(e.width), Float(e.height)),
                    uv: SIMD4(Float(e.x), Float(e.y), Float(e.width), Float(e.height)),
                    color: colors.foreground.packed(), flags: e.isColor ? 1 : 0))
            }
            left += cw * Float(span)
        }
        let width = left - start
        scratchRects.append(RectInstance(rect: SIMD4(start, top, width, ch), color: colors.background.packed()))
        scratchRects.append(RectInstance(
            rect: SIMD4(start, top + Float(fonts.underlinePosition), width, Float(fonts.underlineThickness)),
            color: colors.cursor.packed()))
        // Composition sits above the grid's glyphs: append after them in assembleInstances.
        preeditGlyphs = glyphs
    }

    private var preeditGlyphs: [GlyphInstance] = []

    /// East Asian wide and emoji presentation ranges, for laying out
    /// composition text that hasn't reached the terminal (which would
    /// otherwise decide widths) yet.
    private static func isWide(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60,
             0xFFE0...0xFFE6, 0x1F300...0x1F64F, 0x1F900...0x1F9FF, 0x20000...0x3FFFD:
            true
        default:
            false
        }
    }

    // MARK: GPU

    private func present(into layer: CAMetalLayer, onPresented: ((CFTimeInterval) -> Void)? = nil) -> Bool {
        inFlight.wait()
        guard let drawable = layer.nextDrawable(),
              let commands = queue.makeCommandBuffer() else {
            inFlight.signal()
            return false
        }
        if let onPresented { drawable.addPresentedHandler { onPresented($0.presentedTime) } }
        encode(target: drawable.texture, commands: commands)

        let semaphore = inFlight
        commands.addCompletedHandler { _ in semaphore.signal() }
        if layer.presentsWithTransaction {
            // Live resize: present inside the current Core Animation transaction
            // so the window edge and the grid move together, without stretching.
            // The drawable must be presented this way whenever the flag is on:
            // a command-buffer present is never released, and the next
            // `nextDrawable()` then stalls for its full one-second timeout.
            commands.commit()
            commands.waitUntilScheduled()
            drawable.present()
        } else {
            commands.present(drawable)
            commands.commit()
        }
        return true
    }

    private func encode(target: MTLTexture, commands: MTLCommandBuffer) {
        let frame = frames[frameIndex]
        frameIndex = (frameIndex + 1) % frames.count

        let rectBuffer = upload(scratchRects, into: &frame.rects)
        let glyphBuffer = upload(scratchGlyphs, into: &frame.glyphs)
        let bandBuffer = upload(bandRects, into: &frame.bands)
        let effectBuffer = upload(scratchEffects, into: &frame.effects)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        // Premultiplied, as the layer composites it.
        let a = backgroundOpacity
        pass.colorAttachments[0].clearColor = MTLClearColor(
            red: Double(background.r) / 255 * a, green: Double(background.g) / 255 * a,
            blue: Double(background.b) / 255 * a, alpha: a)

        var uniforms = Uniforms(
            viewport: SIMD2(Float(target.width), Float(target.height)),
            atlasSize: SIMD2(Float(atlas.size), Float(atlas.size)),
            offset: SIMD2(0, -drawnOffset))

        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let bandBuffer, !bandRects.isEmpty {
            // In place, outside the scrolling rows' scissor.
            var still = uniforms
            still.offset = .zero
            encoder.setRenderPipelineState(rectPipeline)
            encoder.setVertexBuffer(bandBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&still, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: bandRects.count)
        }
        if drawnOffset > 0, !rows.isEmpty {
            // Moved rows stay inside the grid (not over the padding).
            let top = max(0, Int(origin.y)), height = Int(Float(rows.count) * Float(fonts.cellHeight))
            encoder.setScissorRect(MTLScissorRect(x: 0, y: top, width: target.width,
                                                  height: max(1, min(height, target.height - top))))
        }
        drawImages(.belowBackground, encoder, &uniforms)
        if let rectBuffer, !scratchRects.isEmpty {
            encoder.setRenderPipelineState(rectPipeline)
            encoder.setVertexBuffer(rectBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                   instanceCount: scratchRects.count)
        }
        if let effectBuffer, !scratchEffects.isEmpty {
            // Cursor effects and the copy shine: over the rects, under the text.
            encoder.setRenderPipelineState(effectPipeline)
            encoder.setVertexBuffer(effectBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                   instanceCount: scratchEffects.count)
        }
        drawImages(.belowText, encoder, &uniforms)
        if let glyphBuffer, !scratchGlyphs.isEmpty {
            encoder.setRenderPipelineState(glyphPipeline)
            encoder.setVertexBuffer(glyphBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentTexture(atlas.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                   instanceCount: scratchGlyphs.count)
        }
        drawImages(.aboveText, encoder, &uniforms)
        encoder.endEncoding()
    }

    private struct ImageInstance {
        var rect: SIMD4<Float>
        var uv: SIMD4<Float>
    }

    private func drawImages(_ layer: KittyImages.Layer, _ encoder: MTLRenderCommandEncoder, _ uniforms: inout Uniforms) {
        var pipelineSet = false
        for draw in imageDraws + placeholderDraws where draw.layer == layer {
            guard let texture = imageTextures[draw.imageID]?.texture else { continue }
            if !pipelineSet {
                encoder.setRenderPipelineState(imagePipeline)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
                pipelineSet = true
            }
            var instance = ImageInstance(rect: SIMD4(draw.rect.x + origin.x, draw.rect.y + origin.y, draw.rect.z, draw.rect.w),
                                         uv: draw.uv)
            encoder.setVertexBytes(&instance, length: MemoryLayout<ImageInstance>.stride, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }

    private func upload<T>(_ items: [T], into slot: inout MTLBuffer?) -> MTLBuffer? {
        guard !items.isEmpty else { return slot }
        let bytes = items.count * MemoryLayout<T>.stride
        if slot == nil || slot!.length < bytes {
            // Grow geometrically so steady-state frames never allocate.
            slot = device.makeBuffer(length: max(bytes, (slot?.length ?? 0) * 2, 64 * 1024),
                                     options: .storageModeShared)
        }
        guard let buffer = slot else { return nil }
        items.withUnsafeBytes { raw in
            buffer.contents().copyMemory(from: raw.baseAddress!, byteCount: bytes)
        }
        return buffer
    }
}

/// Where `buildRow` reads a row's cells: the render state, or (for the row
/// smooth scrolling shows below the viewport) the terminal's grid.
private protocol RowCellSource {
    mutating func next() -> Bool
    var graphemeCount: UInt32 { get }
    /// False (and `style` untouched) for an unstyled cell.
    func style(_ style: inout GhosttyStyle) -> Bool
    func background() -> RGB?
    func foreground() -> RGB?
    var isWide: Bool { get }
    func firstCodepoint() -> UInt32
    func codepoints(_ buffer: UnsafeMutableBufferPointer<UInt32>)
}

private extension RowCellSource {
    /// The palette entry the cell's foreground names (0–255), nil when it
    /// has a color of its own or none (`bold-bright`).
    func foregroundPaletteIndex() -> UInt8? {
        var s = GhosttyStyle()
        guard style(&s), s.fg_color.kind == GHOSTTY_STYLE_COLOR_PALETTE else { return nil }
        return s.fg_color.value.palette
    }
}

private struct StateRowCells: RowCellSource {
    let cells: GhosttyRenderStateRowCells?

    func next() -> Bool { ghostty_render_state_row_cells_next(cells) }

    var graphemeCount: UInt32 {
        var n: UInt32 = 0
        _ = ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_LEN, &n)
        return n
    }

    func style(_ style: inout GhosttyStyle) -> Bool {
        var has = false
        _ = ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_HAS_STYLING, &has)
        if has { _ = ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style) }
        return has
    }

    func background() -> RGB? {
        var c = GhosttyColorRgb()
        return ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &c) == GHOSTTY_SUCCESS
            ? RGB(c.r, c.g, c.b) : nil
    }

    func foreground() -> RGB? {
        var c = GhosttyColorRgb()
        return ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &c) == GHOSTTY_SUCCESS
            ? RGB(c.r, c.g, c.b) : nil
    }

    var isWide: Bool {
        var raw: GhosttyCell = 0
        var wide = GHOSTTY_CELL_WIDE_NARROW
        return ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw) == GHOSTTY_SUCCESS
            && ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide) == GHOSTTY_SUCCESS && wide == GHOSTTY_CELL_WIDE_WIDE
    }

    func firstCodepoint() -> UInt32 {
        // The call writes as much of the cluster as fits: the first is enough.
        var cp: UInt32 = 0
        withUnsafeMutablePointer(to: &cp) { codepoints(UnsafeMutableBufferPointer(start: $0, count: 1)) }
        return cp
    }

    func codepoints(_ buffer: UnsafeMutableBufferPointer<UInt32>) {
        // (Since libghostty-vt 1.0 the key takes a GhosttyCodepointBuffer, not a bare pointer.)
        var graphemes = GhosttyCodepointBuffer(ptr: buffer.baseAddress, cap: buffer.count, len: 0)
        _ = ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF, &graphemes)
    }
}

/// One screen row read through grid references (under the session's lock).
private struct GridRowCells: RowCellSource {
    let terminal: GhosttyTerminal
    let y: UInt32
    let cols: Int
    let palette: [GhosttyColorRgb]
    private var x = -1
    private var ref = GhosttyGridRef()
    private var raw: GhosttyCell = 0
    private var scalars = [UInt32](repeating: 0, count: 16)
    private var count = 0
    private var cellStyle: GhosttyStyle?

    init(terminal: GhosttyTerminal, y: UInt32, cols: Int, palette: [GhosttyColorRgb]) {
        self.terminal = terminal
        self.y = y
        self.cols = cols
        self.palette = palette
    }

    mutating func next() -> Bool {
        x += 1
        guard x < cols else { return false }
        var point = GhosttyPoint()
        point.tag = GHOSTTY_POINT_TAG_SCREEN
        point.value.coordinate = GhosttyPointCoordinate(x: UInt16(x), y: y)
        ref = GhosttyGridRef()
        raw = 0
        count = 0
        cellStyle = nil
        guard ghostty_terminal_grid_ref(terminal, point, &ref) == GHOSTTY_SUCCESS else { return true }
        _ = ghostty_grid_ref_cell(&ref, &raw)
        var n = 0
        if ghostty_grid_ref_graphemes(&ref, &scalars, scalars.count, &n) == GHOSTTY_SUCCESS { count = n }
        var styled = false
        if ghostty_cell_get(raw, GHOSTTY_CELL_DATA_HAS_STYLING, &styled) == GHOSTTY_SUCCESS, styled {
            var s = GhosttyStyle()
            if ghostty_grid_ref_style(&ref, &s) == GHOSTTY_SUCCESS { cellStyle = s }
        }
        return true
    }

    var graphemeCount: UInt32 { UInt32(count) }

    func style(_ style: inout GhosttyStyle) -> Bool {
        guard let cellStyle else { return false }
        style = cellStyle
        return true
    }

    private func resolve(_ color: GhosttyStyleColor) -> RGB? {
        switch color.kind {
        case GHOSTTY_STYLE_COLOR_PALETTE:
            let c = palette[Int(color.value.palette)]
            return RGB(c.r, c.g, c.b)
        case GHOSTTY_STYLE_COLOR_RGB:
            return RGB(color.value.rgb.r, color.value.rgb.g, color.value.rgb.b)
        default:
            return nil
        }
    }

    func background() -> RGB? {
        if let cellStyle, let c = resolve(cellStyle.bg_color) { return c }
        // A cell with only a background (erased in a color).
        var tag = GHOSTTY_CELL_CONTENT_CODEPOINT
        guard ghostty_cell_get(raw, GHOSTTY_CELL_DATA_CONTENT_TAG, &tag) == GHOSTTY_SUCCESS else { return nil }
        if tag == GHOSTTY_CELL_CONTENT_BG_COLOR_PALETTE {
            var index: GhosttyColorPaletteIndex = 0
            _ = ghostty_cell_get(raw, GHOSTTY_CELL_DATA_COLOR_PALETTE, &index)
            let c = palette[Int(index)]
            return RGB(c.r, c.g, c.b)
        }
        if tag == GHOSTTY_CELL_CONTENT_BG_COLOR_RGB {
            var c = GhosttyColorRgb()
            _ = ghostty_cell_get(raw, GHOSTTY_CELL_DATA_COLOR_RGB, &c)
            return RGB(c.r, c.g, c.b)
        }
        return nil
    }

    func foreground() -> RGB? { cellStyle.flatMap { resolve($0.fg_color) } }

    var isWide: Bool {
        var wide = GHOSTTY_CELL_WIDE_NARROW
        return ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide) == GHOSTTY_SUCCESS && wide == GHOSTTY_CELL_WIDE_WIDE
    }

    func firstCodepoint() -> UInt32 { count > 0 ? scalars[0] : 0 }

    func codepoints(_ buffer: UnsafeMutableBufferPointer<UInt32>) {
        for i in 0..<min(count, buffer.count) { buffer[i] = scalars[i] }
    }
}
