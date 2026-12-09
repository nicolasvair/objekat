import Foundation

// MARK: - The band of an infinite bus — where it lies on screen, and nothing else
//
// An INFINITE bus (an aux or a group with no start/end) has no time edges: its band is set on the
// VISIBLE WINDOW, a few pixels inside the viewport's edges so that its rounded corners can be seen
// (@see InfiniteBusBandView). Three readings depend on that one span and MUST agree:
//
//  - the display (`InfiniteBusBandView`: the band itself and, under the Send tool, its knob columns);
//  - the gestures' hit-testing (`sendClipHits` → `sendRowHit`);
//  - the red send links (`drawSendLinks`), which set off from the centre of a column's on/off button.
//
// A knob one can see and cannot turn is what happens the day they drift. It is a unit of its own,
// depending on nothing, for the reason `SendColumns` is one: it can be compiled alone and asserted
// with no screen (@see tools/test_send_columns.swift).
enum InfiniteBusBandGeometry {
    /// The margin between the band and the viewport's edges, so that the radius can be seen.
    static let inset: Double = 3
    /// The narrowest a band is drawn, whatever the viewport.
    static let minWidth: Double = 80

    /// The band's span in CONTENT coordinates: `x` its left edge, `width` its width, for the
    /// exact horizontal scroll and the viewport's width.
    static func span(scrollX: Double, viewportWidth: Double) -> (x: Double, width: Double) {
        (scrollX + inset, max(minWidth, viewportWidth - 2 * inset))
    }
}
