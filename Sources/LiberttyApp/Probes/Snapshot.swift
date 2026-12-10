#if LIBERTTY_PROBES
import AppKit
import LiberttyCore
import ImageIO
import Metal
import UniformTypeIdentifiers

/// `Libertty --snapshot out.png [--cols N] [--rows N] [--font-size PT] -- COMMAND`
///
/// Runs COMMAND in a terminal of the given size without opening a window,
/// waits for it to exit, and writes the final frame as a PNG. Used for visual
/// checks and regression tests of the renderer.
enum Snapshot {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--snapshot"), flag + 1 < args.count else { return }
        let output = args[flag + 1]
        func value(_ name: String, _ fallback: Int) -> Int {
            guard let i = args.firstIndex(of: name), i + 1 < args.count, let v = Int(args[i + 1]) else { return fallback }
            return v
        }
        let cols = value("--cols", 80), rows = value("--rows", 24)
        // Defaults, not the user's config, unless asked: snapshots are regression references.
        var config = args.contains("--use-config") ? ConfigStore.shared.config : Config()
        // Test images don't change with the system's light/dark appearance.
        if !args.contains("--use-config") { config.theme = ThemeSpec(light: Theme.defaultName, dark: Theme.defaultName) }
        // Flags come before `--` and the command.
        let flags = args.prefix(while: { $0 != "--" })
        func refuse(_ message: String) -> Never {
            FileHandle.standardError.write("snapshot: \(message)\n".data(using: .utf8)!)
            exit(2)
        }
        // `--set KEY=VALUE`, as many as wanted: settings of the snapshot's own
        // (`KEY=` goes back to the default).
        for (i, arg) in flags.enumerated() where arg == "--set" {
            guard i + 1 < flags.count else { refuse("--set needs KEY=VALUE") }
            let pair = flags[i + 1].split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, !pair[0].isEmpty else { refuse("--set \(flags[i + 1]): expected KEY=VALUE") }
            if let problem = config.set(pair[0], pair[1]) { refuse("\(flags[i + 1]): \(problem)") }
        }
        // `--pixels X,Y;X,Y`: print those pixels' colors (#rrggbb, premultiplied
        // by the background's opacity) after the screen text.
        let points = flags.firstIndex(of: "--pixels").flatMap { $0 + 1 < flags.count ? flags[$0 + 1] : nil } ?? ""
        pixels = points.split(separator: ";").map { point in
            let n = point.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard n.count == 2 else { refuse("--pixels \(points): expected X,Y;X,Y") }
            return (n[0], n[1])
        }
        let fontSize = CGFloat(value("--font-size", Int(config.fontSize)))
        let command = args.firstIndex(of: "--").map { args[($0 + 1)...].joined(separator: " ") } ?? "true"
        // `--shell`: the login shell with integration, instead of a command;
        // `--resize COLSxROWS` after `--wait MS`, then `--settle MS`; prints the screen text.
        let shell = args.contains("--shell")
        // `--resize 25x12,90x12`: one or more sizes, visited in order.
        let resize: [(Int, Int)] = args.firstIndex(of: "--resize").map { i in
            guard i + 1 < args.count else { return [] }
            return args[i + 1].split(separator: ",").compactMap { step in
                let n = step.split(separator: "x").compactMap { Int($0) }
                return n.count == 2 ? (n[0], n[1]) : nil
            }
        } ?? []
        let frames = value("--render-frames", 0)
        // `--scroll-up N --offset PERCENT`: N rows into the history, and that
        // share of a row further (smooth scrolling's in-between position).
        scrollUp = value("--scroll-up", 0)
        offsetPercent = value("--offset", 0)
        // `--select-all`: everything selected, as ⌘A does, when it's drawn.
        selectAll = flags.contains("--select-all")
        // `--select COL,ROW-COL,ROW`: from one viewport cell to another, both
        // included (`--select-block`: the block between them).
        func cells(_ name: String) -> ((Int, Int), (Int, Int))? {
            guard let i = flags.firstIndex(of: name), i + 1 < flags.count else { return nil }
            let ends = flags[i + 1].split(separator: "-").map { $0.split(separator: ",").compactMap { Int($0) } }
            guard ends.count == 2, ends.allSatisfy({ $0.count == 2 }) else { refuse("\(name) \(flags[i + 1]): expected COL,ROW-COL,ROW") }
            return ((ends[0][0], ends[0][1]), (ends[1][0], ends[1][1]))
        }
        if let range = cells("--select") { selection = (range.0, range.1, false) }
        if let range = cells("--select-block") { selection = (range.0, range.1, true) }
        // `--effect-from COL,ROW --effect-at MS`: the cursor jumped here from
        // that cell, MS milliseconds ago (its trail, as drawn then);
        // `--shine-at MS`: the selection was copied MS milliseconds ago.
        if let i = flags.firstIndex(of: "--effect-from"), i + 1 < flags.count {
            let n = flags[i + 1].split(separator: ",").compactMap { Int($0) }
            guard n.count == 2 else { refuse("--effect-from \(flags[i + 1]): expected COL,ROW") }
            effectFrom = (n[0], n[1])
        }
        effectAt = Double(value("--effect-at", 0)) / 1000
        if flags.contains("--shine-at") { shineAt = Double(value("--shine-at", 0)) / 1000 }

        do {
            try render(command: shell ? nil : command, config: config, cols: cols, rows: rows, fontSize: fontSize,
                       to: output, benchFrames: frames, resize: resize,
                       wait: Double(value("--wait", 1500)) / 1000, settle: Double(value("--settle", 800)) / 1000)
            print(output)
            exit(0)
        } catch {
            FileHandle.standardError.write("snapshot failed: \(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }

    nonisolated(unsafe) private static var pixels: [(Int, Int)] = []
    nonisolated(unsafe) private static var scrollUp = 0
    nonisolated(unsafe) private static var offsetPercent = 0
    nonisolated(unsafe) private static var selectAll = false
    nonisolated(unsafe) private static var selection: ((Int, Int), (Int, Int), Bool)?
    nonisolated(unsafe) private static var effectFrom: (Int, Int)?
    nonisolated(unsafe) private static var effectAt: Double = 0
    nonisolated(unsafe) private static var shineAt: Double?

    private final class ExitWaiter: TerminalSessionDelegate {
        var exited = false
        func sessionNeedsRender(_ session: TerminalSession) {}
        func sessionTitleChanged(_ session: TerminalSession, title: String) {}
        func sessionBell(_ session: TerminalSession) {}
        func sessionProgramStatusChanged(_ session: TerminalSession) {}
        func sessionExited(_ session: TerminalSession, status: Int32) { exited = true }
    }

    private static func render(command: String?, config: Config, cols: Int, rows: Int, fontSize: CGFloat,
                               to path: String, benchFrames: Int, resize: [(Int, Int)] = [],
                               wait: Double = 0, settle: Double = 0) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw TerminalError.libghostty("no Metal device") }
        let scale: CGFloat = 2
        let fonts = FontSet(family: config.fontFamily, fallbacks: config.fontFallbacks, styles: config.fontStyles,
                            pointSize: fontSize, scale: scale,
                            cellHeightAdjust: config.adjustCellHeight, cellWidthAdjust: config.adjustCellWidth,
                            thicken: config.fontThicken ? CGFloat(config.fontThickenStrength) / 255 : 0)
        let initStart = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let renderer = try TerminalRenderer(device: device, fonts: fonts)
        renderer.selectionColor = config.resolvedTheme.selection
        renderer.selectionForeground = config.resolvedTheme.selectionForeground
        renderer.cursorText = config.resolvedTheme.cursorText
        renderer.ligatures = config.ligatures
        renderer.backgroundOpacity = config.backgroundOpacity
        renderer.paddingColor = config.windowPaddingColor
        renderer.minimumContrast = config.minimumContrast
        renderer.forceThemePalette = config.forceThemePalette
        renderer.colorSpace = config.windowColorspace.cgColorSpace
        renderer.cursorTrail = config.cursorTrail
        renderer.trailStyle = config.cursorTrailStyle
        renderer.forcedCursorStyle = config.cursorStyleForce ? TerminalRenderer.cursorStyle(config.cursorStyle) : nil
        renderer.roundSelection = config.selectionRoundCorners
        renderer.copyShine = config.copyShine
        // Effects are drawn at a moment of the snapshot's choosing.
        var now: CFTimeInterval = 1000
        renderer.clock = { now }
        if benchFrames > 0 {
            FileHandle.standardError.write(String(format: "renderer init: %.1f ms\n",
                Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - initStart) / 1e6).data(using: .utf8)!)
        }

        let session = try TerminalSession(size: GridSize(
            cols: UInt16(cols), rows: UInt16(rows),
            widthPx: UInt16(cols * fonts.cellWidth), heightPx: UInt16(rows * fonts.cellHeight)), config: config)
        let waiter = ExitWaiter()
        session.delegate = waiter
        session.setCellSize(widthPx: UInt32(fonts.cellWidth), heightPx: UInt32(fonts.cellHeight))
        try session.start(command: command)
        func run(for seconds: Double) {
            let until = Date().addingTimeInterval(seconds)
            while !waiter.exited, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }
        if command == nil {
            // An interactive shell never exits by itself.
            run(for: wait)
            var current = cols
            for (c, r) in resize {
                // A column per frame, as a drag or a split animation goes.
                while current != c {
                    current += c < current ? -1 : 1
                    session.resize(to: GridSize(cols: UInt16(current), rows: UInt16(r),
                                                widthPx: UInt16(current * fonts.cellWidth), heightPx: UInt16(r * fonts.cellHeight)),
                                   cellWidthPx: UInt32(fonts.cellWidth), cellHeightPx: UInt32(fonts.cellHeight))
                    run(for: 0.008)
                }
                run(for: settle)
            }
            session.selectAll()
            print(session.selectedText() ?? "", terminator: "\n----\n")
            session.clearSelection()
        } else {
            run(for: 10)
        }

        let p = config.padding
        renderer.origin = SIMD2(Float(p.left * scale), Float(p.top * scale))
        if scrollUp > 0 { session.scroll(rows: -scrollUp) }
        if selectAll { session.selectAll() }
        if let (a, b, block) = selection { session.select(from: a, to: b, rectangle: block) }
        renderer.pixelOffset = Float(fonts.cellHeight * offsetPercent) / 100
        let width = Int((CGFloat(cols * fonts.cellWidth) + (p.left + p.right) * scale).rounded(.up))
        let height = Int((CGFloat(rows * fonts.cellHeight) + (p.top + p.bottom) * scale).rounded(.up))

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: desc) else { throw TerminalError.libghostty("texture") }
        renderer.renderOffscreen(session, into: texture)
        if let (col, row) = effectFrom {
            // The cursor was there last frame: this one starts its trail…
            renderer.pretendCursorWas(column: col, row: row)
            renderer.renderOffscreen(session, into: texture)
            // …and this, the one drawn, is so far into it.
            now += effectAt
            renderer.renderOffscreen(session, into: texture)
        }
        if let shineAt {
            renderer.shineSelection()
            now += shineAt
            renderer.renderOffscreen(session, into: texture)
        }

        if benchFrames > 0 {
            // Forced full redraws (what a resize or split drag costs per frame), CPU + GPU.
            var times: [Double] = []
            for _ in 0..<benchFrames {
                let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                renderer.renderOffscreen(session, into: texture)
                times.append(Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e6)
            }
            times.sort()
            FileHandle.standardError.write(String(
                format: "full frame %dx%d: median %.2f ms, p95 %.2f ms\n",
                cols, rows, times[times.count / 2], times[times.count * 95 / 100]).data(using: .utf8)!)
        }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        for (x, y) in Self.pixels where x >= 0 && y >= 0 && x < width && y < height {
            let i = (y * width + x) * 4  // BGRA
            print(String(format: "pixel %d,%d #%02x%02x%02x", x, y, pixels[i + 2], pixels[i + 1], pixels[i]))
        }
        // Tagged with the space the values are in (window-colorspace).
        let image: CGImage? = pixels.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: renderer.colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?
                .makeImage()
        }
        guard let image,
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                         UTType.png.identifier as CFString, 1, nil)
        else { throw TerminalError.libghostty("png") }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw TerminalError.libghostty("png write") }
    }
}
#endif
