import Foundation

/// Where a marker row's LABEL sits — one pure source, asserted with no screen
/// (`tools/test_marker_band_gesture.swift`).
///
/// The labels are pinned to the RIGHT edge of the viewport, just before the flag button that governs
/// the rows: « Name ● ⚑ ». A region or a marker at the very start of the project is then free of the
/// pill, and can be taken, dragged and cropped by its own edge. The view that draws the label
/// (`MarkerLaneHeaderView`) and the canvas that answers the hand (`TimelineView.markerLaneLabelHit`)
/// both read THIS arithmetic, which is what keeps the click exactly on what is drawn.
///
/// Every abscissa here is "in the viewport" (`x - scrollOffsetX`): the origin is the viewport's LEFT
/// edge and `vw` is the viewport's width. These views do not scroll with the content.
enum MarkerLaneHeaderGeometry {
    /// The flag button's width (26) and its trailing padding (6).
    static let clampExtentX: Double = 26 + 6
    /// Mirror of the row's trailing padding (3), between the pill and the flag button.
    static let rowTrailingPad: Double = 3
    /// The pill's own horizontal padding.
    static let pillPad: Double = 5
    static let dotSize: Double = 10
    /// `HStack(spacing: 4)` between the name and the dot.
    static let gap: Double = 4
    /// The widest a name is ever drawn, whatever room it has.
    static let nameMaxWidth: Double = 110
    /// Under this there is not even room for an ellipsis: the name gives up its place entirely.
    static let nameMinWidth: Double = 12
    /// The air kept in front of a mark (the same 3 px a mark's own name keeps ahead of the next one).
    static let air: Double = 3

    /// The pill's right edge.
    static func pillMaxX(vw: Double) -> Double { vw - clampExtentX - rowTrailingPad }
    /// The dot's left edge (it spans `dotMinX ... dotMinX + dotSize`).
    static func dotMinX(vw: Double) -> Double { pillMaxX(vw: vw) - pillPad - dotSize }
    /// The name's right edge.
    static func nameMaxX(vw: Double) -> Double { dotMinX(vw: vw) - gap }

    /// The room a row's name has (decision C): from the nearest mark's RIGHT edge standing to the
    /// left of the name, up to the name's own right edge. `edgesX` holds, for every mark of the row,
    /// its right edge in viewport x — `endTime` for a region, `time` for a point marker
    /// (`edge * pps - scroll`). The wall is the largest edge under `nameMaxX`; edges at or beyond it
    /// (under the dot or the flag) pull nothing. An empty row, or no wall: `nameMaxWidth`.
    ///
    /// A PINNED name and a SCROLLING band eventually collide, and zooming out is what brings it on.
    /// The name is what gives way — it is the one thing here that can be read from a fragment — and
    /// PROGRESSIVELY: the room there is, then an ellipsis, then nothing.
    static func nameRoom(edgesX: [Double], vw: Double) -> Double {
        let right = nameMaxX(vw: vw)
        var wall = -Double.greatestFiniteMagnitude
        for x in edgesX where x < right && x > wall { wall = x }
        guard wall > -Double.greatestFiniteMagnitude else { return nameMaxWidth }
        return min(nameMaxWidth, max(0, right - wall - pillPad - air))
    }

    /// The width the name is really drawn at: 0 when the room is under `nameMinWidth`, otherwise the
    /// measured width (rounded up) capped by the room. A rename field always takes `nameMaxWidth`.
    static func drawnNameWidth(measured: Double, room: Double, renaming: Bool) -> Double {
        if renaming { return nameMaxWidth }
        return room < nameMinWidth ? 0 : min(measured.rounded(.up), room)
    }

    /// The pill's left edge for a name drawn `w` wide (0 = the dot alone, with no gap).
    static func pillMinX(vw: Double, drawnNameWidth w: Double) -> Double {
        pillMaxX(vw: vw) - pillPad - dotSize - (w > 0 ? gap + w : 0) - pillPad
    }

    /// Decision E: the label as it really is, widened as far as the flag button (the 3 px between
    /// the pill and the button do not open a one-click hole). nil while the viewport is unmeasured.
    static func labelRange(vw: Double, drawnNameWidth w: Double) -> Range<Double>? {
        guard vw > 0 else { return nil }
        return pillMinX(vw: vw, drawnNameWidth: w)..<(vw - clampExtentX)
    }
}
