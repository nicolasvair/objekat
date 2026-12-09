import Foundation

/// The crop of comments by one edge, as pure arithmetic (lot I, I6): several comments — and, in a mixed
/// selection, the objects trimmed beside them — take the SAME delta of edge, each one held back by its own
/// limits, and the gesture stops at the tightest. The same rule an object's trim follows
/// (`TimelineView+DragHandler`, "the clamp below is the MINIMUM over every anchor"), so a comment never gets a
/// delta of its own: if one of them hits its floor, they all stop.
///
/// Pure (no `SoundObject`, no view-model): compiled alone by `tools/test_group_comments.swift`.
nonisolated enum CommentCrop {
    enum Edge { case start, end }

    /// Below this a comment could no longer be grabbed at all — its two edge handles would cover the
    /// whole of it. A floor, not a snap: nothing rounds to it.
    static let minDuration: Double = 0.05

    /// A comment's box, in ABSOLUTE edit seconds.
    typealias Box = (start: Double, duration: Double)

    /// The interval the delta of the held edge may take, over every comment of the gesture.
    /// - `.end`: the duration may not fall below `minDuration`; no upper limit (a comment has no matter).
    /// - `.start`: the edge may not pass `minDuration` before the end, and it may not go below 0 (an edge
    ///   already before 0 is not extended at all — @see ZeroFloor.trimLimit).
    static func limits(_ boxes: [Box], edge: Edge) -> (lo: Double, hi: Double) {
        switch edge {
        case .end:
            return (boxes.map { minDuration - $0.duration }.max() ?? -.infinity, .infinity)
        case .start:
            // ZeroFloor.trimLimit(start:room: ∞), spelled out (that enum is main-actor isolated).
            let lo = boxes.map { $0.start < -1e-9 ? 0 : -$0.start }.max() ?? -.infinity
            let hi = boxes.map { $0.duration - minDuration }.min() ?? .infinity
            return (lo, hi)
        }
    }

    /// `dt` held inside `limits` (if the interval is empty — a comment already too short — the lower
    /// bound wins, so the crop never lengthens past what the shortest allows).
    static func clamped(_ dt: Double, _ boxes: [Box], edge: Edge) -> Double {
        let l = limits(boxes, edge: edge)
        return max(l.lo, min(l.hi, dt))
    }

    /// The box after the edge moved by `dt` (already clamped).
    static func applied(_ b: Box, edge: Edge, dt: Double) -> Box {
        switch edge {
        case .end:   return (b.start, b.duration + dt)
        case .start: return (b.start + dt, b.duration - dt)
        }
    }
}
