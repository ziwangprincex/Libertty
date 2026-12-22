import LiberttyCore
import Metal
import SwiftUI

/// Plays a cursor jump using the terminal renderer when a setting changes or Replay is pressed.
struct CursorPreview: View {
    let config: Config
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var image: CGImage?
    @ViewState private var replay = 0
    @ViewState private var start = Cell(column: 5, row: 1)
    @ViewState private var destination = Cell(column: 22, row: 4)

    private struct Cell: Equatable {
        var column: Int
        var row: Int
        var position: String { "\u{1b}[\(row + 1);\(column + 1)H" }
    }

    private static let cols = 32, rows = 6

    private struct Inputs: Equatable {
        var config: Config
        var theme: Theme
        var scale: CGFloat
        var reduced: Bool
        var replay: Int
        var start: Cell
        var destination: Cell
    }

    var body: some View {
        let inputs = Inputs(config: config, theme: config.resolvedTheme, scale: scale,
                            reduced: reduceMotion || Motion.reduced, replay: replay, start: start, destination: destination)
        HStack {
            if let image {
                Image(decorative: image, scale: scale).interpolation(.none)
                    .contentShape(Rectangle())
                    .onTapGesture { point in
                        let cw = CGFloat(image.width) / (scale * CGFloat(Self.cols))
                        let ch = CGFloat(image.height) / (scale * CGFloat(Self.rows))
                        let cell = Cell(column: min(Self.cols - 1, max(0, Int(point.x / cw))),
                                        row: min(Self.rows - 1, max(0, Int(point.y / ch))))
                        guard cell != destination else { return }
                        start = destination
                        destination = cell
                    }
            }
            Spacer(minLength: 0)
            Button { replay += 1 } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.plain)
                .foregroundStyle(Color(inputs.theme.foreground.nsColor))
                .accessibilityLabel(L10n.t("Replay cursor preview"))
                .help(L10n.t("Replay cursor preview"))
                .probeAnchor(L10n.t("Replay cursor preview"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 110, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(inputs.theme.background.nsColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.t("Cursor preview"))
        .task(id: inputs) { await play(inputs) }
    }

    @MainActor private func play(_ inputs: Inputs) async {
        let config = inputs.config, scale = inputs.scale
        let fonts = FontSet(family: config.fontFamily, fallbacks: config.fontFallbacks, pointSize: 13, scale: scale)
        let width = Self.cols * fonts.cellWidth, height = Self.rows * fonts.cellHeight
        let grid = GridSize(cols: UInt16(Self.cols), rows: UInt16(Self.rows), widthPx: UInt16(clamping: width), heightPx: UInt16(clamping: height))
        guard let device = MTLCreateSystemDefaultDevice(), let renderer = try? TerminalRenderer(device: device, fonts: fonts),
              let session = try? TerminalSession(size: grid, config: config) else { return }
        renderer.take(config)
        renderer.backgroundOpacity = 1
        let sample = ["\u{1b}[35mfunc\u{1b}[0m greeting() {", "    \u{1b}[35mlet\u{1b}[0m name = \u{1b}[32m\"Merino\"\u{1b}[0m",
                      "    print(name)", "}", "greeting()"]
        session.show(sample.joined(separator: "\r\n") + inputs.start.position)
        func draw() { image = renderer.snapshotImage(session, width: width, height: height) }
        draw()
        if !inputs.reduced {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
        }
        session.show(inputs.destination.position)
        draw()
        while renderer.isAnimating && !inputs.reduced {
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            draw()
        }
        if renderer.cursorBlinks {
            for _ in 0..<2 {
                try? await Task.sleep(for: .seconds(renderer.blinkInterval))
                guard !Task.isCancelled else { return }
                renderer.blinkOn.toggle()
                draw()
            }
        }
    }
}
