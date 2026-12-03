import Foundation
import LiberttyCore
import Metal
import Testing
@testable import LiberttyApp

/// Kitty graphics animations (`kitten icat` on a GIF, yazi's previews, a
/// program playing a spin of frames): libghostty-vt advances a playing
/// animation only when the embedder ticks it, and nothing ticked it, so every
/// animation showed its first frame for good. A frame prepared ticks once;
/// the next one is asked for when it is due, and the renderer uploads the new
/// frame like any image whose generation moved.
@Suite @MainActor struct KittyAnimationTests {
    /// Two 2×2 frames, red and blue, a gap of 30 ms each, played in a loop.
    private static func animation(gapMS: Int = 30) -> String {
        let red = "/wAA//8AAP//AAD//wAA/w=="
        let blue = "AAD//wAA//8AAP//AAD//w=="
        return "\u{1b}_Ga=T,f=32,s=2,v=2,i=1,q=1;\(red)\u{1b}\\"
            // The root frame's own gap: without one it is never shown.
            + "\u{1b}_Ga=a,r=1,z=\(gapMS),i=1\u{1b}\\"
            + "\u{1b}_Ga=f,f=32,s=2,v=2,i=1,z=\(gapMS),q=1;\(blue)\u{1b}\\"
            + "\u{1b}_Ga=p,i=1,c=2,r=2\u{1b}\\"
            + "\u{1b}_Ga=a,i=1,s=3\u{1b}\\"
    }

    private func makeSession(gapMS: Int = 30) throws -> TerminalSession {
        let session = try TerminalSession(size: GridSize(cols: 40, rows: 10, widthPx: 640, heightPx: 320), config: Config())
        session.setCellSize(widthPx: 16, heightPx: 32)
        session.show(Self.animation(gapMS: gapMS))
        return session
    }

    private func frame(_ session: TerminalSession) -> (generation: UInt64, pixel: [UInt8])? {
        let collected = session.kittyImages(cellWidth: 16, cellHeight: 32) { _, _ in true }
        guard let draw = collected.draws.first, let pixels = collected.pixels[draw.imageID] else { return nil }
        return (draw.generation, Array(pixels.1.rgba.prefix(4)))
    }

    /// The first frame drawn is the root's; past its gap the next tick shows
    /// the frame that is due, with its pixels and a new generation.
    @Test func aPlayingAnimationAdvances() async throws {
        let session = try makeSession()
        let first = try #require(frame(session))
        #expect(first.pixel == [255, 0, 0, 255])
        try await Task.sleep(for: .milliseconds(150))
        let second = try #require(frame(session))
        #expect(second.generation != first.generation)
        #expect(second.pixel == [0, 0, 255, 255])
    }

    /// A drawn frame schedules the next one; no animation leaves no timer
    /// behind (a pane with none draws no idle frames).
    @Test func theNextFrameIsAskedForWhenDue() async throws {
        let session = try makeSession()
        let wakes = Wakes()
        session.delegate = wakes
        // What showing it asked for; counted from here.
        try await settle()
        // (After the frame: drawing it is what schedules the tick, and its
        // count would read as a wake though no tick ran.)
        _ = frame(session)
        let before = wakes.count
        try await Task.sleep(for: .milliseconds(200))
        #expect(wakes.count > before)
        // Stopped: the last tick has nothing due, and nothing more is asked.
        session.show("\u{1b}_Ga=a,i=1,s=1\u{1b}\\")
        _ = frame(session)
        try await settle()
        let stopped = wakes.count
        try await Task.sleep(for: .milliseconds(200))
        #expect(wakes.count == stopped)
    }

    /// The renderer takes a new frame as a new image: the frame after the
    /// gap is drawn, not the texture from before.
    @Test func theRendererDrawsTheNewFrame() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let fonts = FontSet(pointSize: 13, scale: 2)
        let renderer = try TerminalRenderer(device: device, fonts: fonts)
        // A gap long enough that two frames back to back can't cross it.
        let session = try makeSession(gapMS: 1000)
        #expect(renderer.refresh(session))
        #expect(!renderer.refresh(session))
        try await Task.sleep(for: .milliseconds(1100))
        #expect(renderer.refresh(session))
        #expect(!renderer.refresh(session))
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(50)) }

    /// Counts the session's asks for a frame (each wakes its pane's display link).
    private final class Wakes: TerminalSessionDelegate {
        var count = 0
        func sessionNeedsRender(_ session: TerminalSession) { count += 1 }
        func sessionNeedsFrame(_ session: TerminalSession) { count += 1 }
        func sessionTitleChanged(_ session: TerminalSession, title: String) {}
        func sessionBell(_ session: TerminalSession) {}
        func sessionProgramStatusChanged(_ session: TerminalSession) {}
        func sessionExited(_ session: TerminalSession, status: Int32) {}
    }
}
