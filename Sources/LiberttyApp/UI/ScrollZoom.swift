import AppKit

/// ⌃ and the wheel over a pane (`ctrl-scroll-zoom`): the text's size, 1
/// point per line scrolled, as increase_font_size and decrease_font_size
/// change it. A wheel's notch is a line; a trackpad's points are gathered
/// until there is one, the rest kept for the next event — but a change of
/// size moves the line's height too, so what is left over when one lands
/// goes with it rather than counting against the old height. Momentum is
/// what a trackpad goes on sending after the fingers lift, and doesn't
/// zoom: a flick would run away with the size.
///
/// (macOS's Accessibility zoom — "Use scroll gesture with modifier keys to
/// zoom" — takes ⌃ for the whole screen when it's on; the pane never sees
/// the scroll then, and neither does this.)
struct ScrollZoom {
    /// The points gathered so far, short of a line.
    private(set) var remainder: CGFloat = 0

    /// The points to change the text's size by for one scroll: positive is
    /// bigger, the direction the wheel scrolls up the scrollback in.
    mutating func steps(delta: CGFloat, precise: Bool, momentum: Bool, rowHeight: CGFloat) -> Double {
        guard rowHeight > 0, delta != 0, !momentum else { return 0 }
        guard precise else { return delta > 0 ? 1 : -1 }
        remainder += delta
        let steps = (remainder / rowHeight).rounded(.towardZero)
        // A change of size: the fraction left over was of the height before
        // it, so it goes.
        remainder = steps == 0 ? remainder : 0
        return Double(steps)
    }
}
