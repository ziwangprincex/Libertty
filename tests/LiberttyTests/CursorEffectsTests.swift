import CGhosttyVt
import Foundation
import LiberttyCore
import Metal
import Testing
@testable import LiberttyApp

/// The cursor's and the selection's settings: `cursor-trail-style`,
/// `cursor-blink-interval`, `cursor-style-force`, `selection-round-corners`
/// and `copy-shine` (Rex 1.0's cursor and selection settings).
@Suite struct CursorSettingsTests {
    @Test func defaultsAndValues() {
        var c = Config()
        #expect(c.values(of: "cursor-trail-style") == ["fade"])
        #expect(c.values(of: "cursor-blink-interval") == ["600"])
        #expect(c.values(of: "cursor-style-force") == ["false"])
        #expect(c.values(of: "selection-round-corners") == ["true"])
        #expect(c.values(of: "copy-shine") == ["true"])
        for style in TerminalRenderer.TrailStyle.allCases {
            #expect(c.set("cursor-trail-style", style.rawValue) == nil)
            #expect(c.cursorTrailStyle == style)
        }
        #expect(c.set("cursor-trail-style", "Comet") == nil)
        #expect(c.cursorTrailStyle == .comet)
        #expect(c.set("cursor-trail-style", "unknown") != nil)
        #expect(c.set("cursor-trail-style", "") == nil)
        #expect(c.cursorTrailStyle == .fade)
    }

    @Test func blinkIntervalIsHeldToItsRange() {
        var c = Config()
        #expect(c.set("cursor-blink-interval", "350") == nil)
        #expect(c.cursorBlinkInterval == 350)
        _ = c.set("cursor-blink-interval", "10")
        #expect(c.cursorBlinkInterval == 100)
        _ = c.set("cursor-blink-interval", "99999")
        #expect(c.cursorBlinkInterval == 2000)
        #expect(c.set("cursor-blink-interval", "fast") != nil)
        #expect(c.set("cursor-blink-interval", "") == nil)
        #expect(c.cursorBlinkInterval == 600)
    }

    @Test func selectingAndTurningOffAShaderRoundTripsTheLegacyKeys() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("config")
        try "# My cursor\ncursor-trail-style = smear\ncursor-trail = false\nfont-size = 16\n".write(to: url, atomically: true, encoding: .utf8)
        let store = ConfigStore(url: url, watch: false)
        #expect(store.setCursorShader(.blazeTapered))
        #expect(store.savedConfig.cursorTrail && store.savedConfig.cursorTrailStyle == .blazeTapered)
        #expect(store.setCursorShader(nil))
        let reopened = ConfigStore(url: url, watch: false)
        #expect(!reopened.savedConfig.cursorTrail && reopened.savedConfig.cursorTrailStyle == .blazeTapered)
        #expect(try String(contentsOf: url).contains("# My cursor\ncursor-trail-style = blaze-tapered\ncursor-trail = false\nfont-size = 16"))
    }

    @Test func blinkSpeedPresetsKeepTheCustomInterval() {
        var c = Config()
        _ = c.set("cursor-blink-interval", "455")
        _ = c.set("cursor-style-blink", "false")
        #expect(c.effectiveBlinkInterval == 455 && !c.defaultCursorBlinks)
        for (speed, ms) in [("slow", 1000), ("normal", 600), ("fast", 350), ("custom", 455)] {
            #expect(c.set("cursor-blink-speed", speed) == nil)
            #expect(c.effectiveBlinkInterval == ms && c.defaultCursorBlinks)
        }
        #expect(c.set("cursor-blink-speed", "off") == nil)
        #expect(!c.defaultCursorBlinks)
        #expect(c.set("cursor-blink-speed", "") == nil)
        #expect(c.effectiveBlinkInterval == 455 && !c.defaultCursorBlinks)
    }

    @Test func switches() {
        var c = Config()
        for key in ["cursor-style-force", "selection-round-corners", "copy-shine"] {
            #expect(c.set(key, "false") == nil)
            #expect(c.values(of: key) == ["false"])
            #expect(c.set(key, "true") == nil)
            #expect(c.values(of: key) == ["true"])
            #expect(c.set(key, "maybe") != nil, "\(key)")
        }
        // Each has its control, and toggle_setting finds them switches.
        for key in ["cursor-style-force", "selection-round-corners", "copy-shine"] {
            #expect(SettingShape(key).isSwitch, "\(key)")
        }
        #expect(SettingShape("cursor-trail-style").choices == TerminalRenderer.TrailStyle.allCases.map(\.rawValue))
        #expect(SettingShape("cursor-blink-interval").range == 100...2000)
    }

    /// The GPU's structs and Swift's are laid out alike (Shaders.swift).
    @Test func instanceLayouts() {
        #expect(MemoryLayout<RectInstance>.stride == 32)
        #expect(MemoryLayout<EffectInstance>.stride == 96)
        #expect(RectInstance.corners(topLeft: 1, topRight: 2, bottomRight: 3, bottomLeft: 4) == 0x0403_0201)
        #expect(RectInstance.corners(topLeft: 300, topRight: -2, bottomRight: 0, bottomLeft: 0) == 0xff)
    }
}

@Suite struct SelectionShapeTests {
    let origin = SIMD2<Float>(20, 12)
    let cell = SIMD2<Float>(16, 34)

    func shapes(_ spans: [Range<Int>?], radius: Float = 6) -> [RectInstance] {
        TerminalRenderer.selectionShapes(spans, origin: origin, cell: cell, radius: radius, color: 0xff00_00ff)
    }

    func corners(_ r: RectInstance) -> [UInt32] { (0..<4).map { (r.corners >> ($0 * 8)) & 0xff } }

    @Test func oneLineIsRoundedAllRound() {
        let s = shapes([nil, 3..<9, nil])
        #expect(s.count == 1)
        #expect(s[0].rect == SIMD4<Float>(20 + 3 * 16, 12 + 34, 6 * 16, 34))
        #expect(corners(s[0]) == [6, 6, 6, 6])
        #expect(s[0].shape == 0)
    }

    @Test func squareWithoutARadius() {
        let s = shapes([6..<20, 0..<24, 0..<10], radius: 0)
        #expect(s.count == 3)
        #expect(s.allSatisfy { $0.corners == 0 && $0.shape == 0 })
    }

    /// A selection across lines: from column 6 on the first row, all of the
    /// second, to column 10 on the third. Outward corners round, those the
    /// next row carries straight on stay square, and where it steps in a
    /// fillet rounds the inside of the turn.
    @Test func steppedSelection() {
        let s = shapes([6..<20, 0..<24, 0..<10])
        let rows = s.filter { $0.shape == 0 }, fillets = s.filter { $0.shape & 1 == 1 }
        #expect(rows.count == 3)
        // tl, tr, br, bl
        #expect(corners(rows[0]) == [6, 6, 0, 0])
        #expect(corners(rows[1]) == [6, 6, 6, 0])
        #expect(corners(rows[2]) == [0, 0, 6, 6])
        // Under the first row's start and end (the second row goes on past
        // both), and over the third row's end (the second goes on past it).
        #expect(fillets.count == 3)
        let top0 = origin.y, top2 = origin.y + 2 * cell.y
        let left0 = origin.x + 6 * cell.x, right0 = origin.x + 20 * cell.x, right2 = origin.x + 10 * cell.x
        #expect(fillets.contains { $0.rect == SIMD4(left0 - 6, top0 + cell.y - 6, 6, 6) && $0.shape == 1 | 0 << 1 })
        #expect(fillets.contains { $0.rect == SIMD4(right0, top0 + cell.y - 6, 6, 6) && $0.shape == 1 | 1 << 1 })
        #expect(fillets.contains { $0.rect == SIMD4(right2, top2, 6, 6) && $0.shape == 1 | 2 << 1 })
    }

    /// A block (rectangle) selection is one box: no inner corners, its four
    /// outer ones round.
    @Test func blockIsOneBox() {
        let s = shapes([4..<9, 4..<9, 4..<9])
        #expect(s.count == 3)
        #expect(corners(s[0]) == [6, 6, 0, 0])
        #expect(corners(s[1]) == [0, 0, 0, 0])
        #expect(corners(s[2]) == [0, 0, 6, 6])
    }

    /// A radius never takes more than half a narrow selection.
    @Test func narrowSelection() {
        let s = shapes([2..<3], radius: 12)
        #expect(corners(s[0]) == [8, 8, 8, 8])
    }
}

@Suite struct CursorEffectShapeTests {
    let from = SIMD4<Float>(0, 0, 16, 34)
    let to = SIMD4<Float>(320, 0, 16, 34)

    @Test func smearLeadsWithItsFrontEdge() throws {
        let start = try #require(TerminalRenderer.smearQuad(from: from, to: to, progress: 0))
        #expect(start[0] == SIMD2(0, 0) && start[3] == SIMD2(16, 34))
        let mid = try #require(TerminalRenderer.smearQuad(from: from, to: to, progress: 0.3))
        // Moving right: the right corners are further on than the left.
        #expect(mid[1].x - 16 > mid[0].x)
        #expect(mid[3].x - 16 > mid[2].x)
        // As long as it takes: back to the cursor itself, nothing to draw.
        #expect(TerminalRenderer.smearQuad(from: from, to: to, progress: 1) == nil)
        #expect(TerminalRenderer.smearQuad(from: to, to: to, progress: 0) == nil)
    }

    @Test func rexShadersFollowTheCursorShapeAndMovement() {
        let bar = SIMD4<Float>(0, 0, 2, 34)
        #expect(!TerminalRenderer.TrailStyle.warp.animates(distance: 34, shape: bar, jump: true))
        #expect(TerminalRenderer.TrailStyle.comet.animates(distance: 8, shape: bar, jump: false))
        #expect(!TerminalRenderer.TrailStyle.comet.animates(distance: 8, shape: from, jump: false))
        #expect(TerminalRenderer.TrailStyle.frozen.animates(distance: 8, shape: bar, jump: false))
    }

    @Test func rippleGrowsAndFades() {
        let a = TerminalRenderer.ripple(around: to, progress: 0.1, color: RGB(255, 0, 0), scale: 2)
        let b = TerminalRenderer.ripple(around: to, progress: 0.8, color: RGB(255, 0, 0), scale: 2)
        #expect(b.a.z > a.a.z && b.a.w > a.a.w)
        #expect(b.b.z < a.b.z)
        // Centred on the cursor's cell.
        #expect(a.a.x == 328 && a.a.y == 17)
    }

    @Test func everyStyleEnds() {
        for style in TerminalRenderer.TrailStyle.allCases { #expect(style.duration > 0 && style.duration <= 0.5) }
    }
}

/// The effects animate only while they play: frames while they do, none
/// after (an idle pane draws nothing).
@Suite(.serialized) @MainActor struct CursorEffectFrameTests {
    func make() throws -> (TerminalRenderer, TerminalSession) {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let fonts = FontSet(pointSize: 13, scale: 2)
        let renderer = try TerminalRenderer(device: device, fonts: fonts)
        let session = try TerminalSession(size: GridSize(cols: 40, rows: 4, widthPx: UInt16(40 * fonts.cellWidth),
                                                         heightPx: UInt16(4 * fonts.cellHeight)), config: Config())
        return (renderer, session)
    }

    @Test func theCopyShinePlaysAndStops() throws {
        let saved = Motion.forceReduced
        defer { Motion.forceReduced = saved }
        Motion.forceReduced = false
        guard !Motion.reduced else { return }  // (the Mac's Reduce Motion is on)
        let (renderer, session) = try make()
        var now: CFTimeInterval = 100
        renderer.clock = { now }
        session.show("copy this text")
        _ = renderer.refresh(session)
        // Nothing selected: nothing to shine.
        #expect(!renderer.shineSelection())
        session.selectAll()
        #expect(renderer.refresh(session))
        #expect(renderer.shineSelection())
        #expect(renderer.isAnimating)
        now += 0.2
        #expect(renderer.refresh(session))
        now += TerminalRenderer.shineDuration
        _ = renderer.refresh(session)
        #expect(!renderer.isAnimating)
        #expect(!renderer.refresh(session))
        // Off, or with Reduce Motion: none.
        renderer.copyShine = false
        #expect(!renderer.shineSelection())
        renderer.copyShine = true
        Motion.forceReduced = true
        #expect(!renderer.shineSelection())
    }

    @Test func aTrailPlaysAndStopsInEveryStyle() throws {
        let saved = Motion.forceReduced
        defer { Motion.forceReduced = saved }
        Motion.forceReduced = false
        guard !Motion.reduced else { return }
        for style in TerminalRenderer.TrailStyle.allCases {
            let (renderer, session) = try make()
            var now: CFTimeInterval = 100
            renderer.clock = { now }
            renderer.cursorTrail = true
            renderer.trailStyle = style
            session.show("\u{1b}[2 q\u{1b}[4;30H")
            renderer.pretendCursorWas(column: 0, row: 0)
            _ = renderer.refresh(session)
            #expect(renderer.isAnimating, "\(style)")
            now += style.duration / 2
            #expect(renderer.refresh(session), "\(style)")
            now += style.duration
            _ = renderer.refresh(session)
            #expect(!renderer.isAnimating, "\(style)")
            #expect(!renderer.refresh(session), "\(style)")
        }
    }

    @Test func aForcedStyleIsTaken() throws {
        let (renderer, _) = try make()
        var c = Config()
        _ = c.set("cursor-style", "underline")
        renderer.take(c)
        #expect(renderer.forcedCursorStyle == nil)
        _ = c.set("cursor-style-force", "true")
        _ = c.set("cursor-blink-interval", "350")
        renderer.take(c)
        #expect(renderer.forcedCursorStyle == GHOSTTY_CURSOR_STYLE_UNDERLINE)
        #expect(renderer.blinkInterval == 0.35)
    }
}
