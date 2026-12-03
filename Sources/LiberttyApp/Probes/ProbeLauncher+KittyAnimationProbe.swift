#if LIBERTTY_PROBES
import AppKit
import CGhosttyVt
import LiberttyCore
import Foundation

extension ProbeLauncher {
    /// `Libertty --kitty-animation-probe FIXTURE`: a two-frame kitty animation
    /// shown by a real program plays — past a frame's gap the image's
    /// generation moves on, which is what the renderer re-uploads by.
    static func kittyAnimationProbe() -> Never {
        Persistence.setUp(wanted: true)
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--kitty-animation-probe"), i + 1 < args.count else { exit(2) }
        func generations(_ s: TerminalSession) -> [UInt32: UInt64] {
            // Asking is what ticks a playing animation (once per frame
            // prepared), as drawing one does.
            let found = s.kittyImages(cellWidth: 16, cellHeight: 32) { _, _ in false }
            var gens: [UInt32: UInt64] = [:]
            for draw in found.draws { gens[draw.imageID] = draw.generation }
            return gens
        }
        func wait(_ seconds: TimeInterval, for check: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                if check() { return true }
            }
            return check()
        }
        do {
            let session = try TerminalSession(size: GridSize(cols: 40, rows: 12, widthPx: 640, heightPx: 384))
            session.setCellSize(widthPx: 16, heightPx: 32)
            try session.start(command: "python3 \(args[i + 1])")
            var before: [UInt32: UInt64] = [:]
            guard wait(5, for: {
                before = generations(session)
                return !before.isEmpty
            }) else {
                print("kitty-animation: no image placed")
                exit(1)
            }
            var after = before
            // Two frames of 150 ms: a tick past one's gap shows the other.
            _ = wait(1.0, for: {
                after = generations(session)
                return after != before
            })
            print("before: \(before)")
            print("after:  \(after)")
            print(after != before ? "kitty-animation: plays" : "kitty-animation: stalled")
            session.terminate()
            exit(after == before ? 1 : 0)
        } catch {
            print("kitty-animation: \(error)")
            exit(1)
        }
    }
}
#endif
