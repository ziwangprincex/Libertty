import AppKit
import Testing
@testable import LiberttyApp

/// ⌃+scroll zoom (`ctrl-scroll-zoom`): 1 point of text size per line
/// scrolled, a trackpad's points gathered until there is one, momentum (what
/// it keeps sending after the fingers lift) ignored.
struct ScrollZoomTests {
    @Test func aNotchIsAPoint() {
        var zoom = ScrollZoom()
        #expect(zoom.steps(delta: 1, precise: false, momentum: false, rowHeight: 16) == 1)
        // A fast wheel arrives as several notches in one event: still 1 a notch.
        #expect(zoom.steps(delta: 3, precise: false, momentum: false, rowHeight: 16) == 1)
        #expect(zoom.steps(delta: -1, precise: false, momentum: false, rowHeight: 16) == -1)
        #expect(zoom.steps(delta: 0, precise: false, momentum: false, rowHeight: 16) == 0)
    }

    @Test func trackpadPointsAreGathered() {
        var zoom = ScrollZoom()
        #expect(zoom.steps(delta: 6, precise: true, momentum: false, rowHeight: 16) == 0)
        #expect(zoom.steps(delta: 6, precise: true, momentum: false, rowHeight: 16) == 0)   // 12: no line yet
        #expect(zoom.steps(delta: 6, precise: true, momentum: false, rowHeight: 16) == 1)   // 18: one line
        // What is left over when the size changes belonged to the height
        // before it, and goes.
        #expect(zoom.remainder == 0)
        #expect(zoom.steps(delta: 24, precise: true, momentum: false, rowHeight: 16) == 1)  // 1½ lines: one, not one and a half
        #expect(zoom.remainder == 0)
    }

    @Test func aFlickDoesNotRunAway() {
        var zoom = ScrollZoom()
        #expect(zoom.steps(delta: 40, precise: true, momentum: true, rowHeight: 16) == 0)
        #expect(zoom.remainder == 0)
        // Without a line's height there's nothing to count in.
        #expect(zoom.steps(delta: 16, precise: true, momentum: false, rowHeight: 0) == 0)
    }

    @Test func backwardsUndoes() {
        var zoom = ScrollZoom()
        #expect(zoom.steps(delta: 16, precise: true, momentum: false, rowHeight: 16) == 1)
        #expect(zoom.steps(delta: -16, precise: true, momentum: false, rowHeight: 16) == -1)
        #expect(zoom.steps(delta: -8, precise: true, momentum: false, rowHeight: 16) == 0)
        #expect(zoom.steps(delta: 8, precise: true, momentum: false, rowHeight: 16) == 0)
    }
}
