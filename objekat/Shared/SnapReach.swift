import Foundation

/// What pulls an instant while a hand moves it (I-TIM-26) — ONE rule for every gesture that lands on something,
/// pure, so it is asserted alone (`tools/test_object_move_snap.swift`, `tools/test_selection_move_snap.swift`):
///
///   • the EDGE of a block on screen, less than 5 px away, comes before the grid, however near a line is;
///   • a MARK (a marker, a region's bound, the caret), less than 5 px away, unless a line of the grid is as near;
///   • else the grid.
struct SnapTargets: Equatable {
    /// The edges of the blocks: objects, the visible children of open groups, comments.
    var edges: [Double] = []
    var marks: [Double] = []

    /// Something stands at `t`: the guide lights up there, even when it is the grid that led to it.
    func contains(_ t: Double, within eps: Double) -> Bool {
        edges.contains { abs($0 - t) <= eps } || marks.contains { abs($0 - t) <= eps }
    }

    /// Drops what may not be landed on.
    func filtered(_ keep: (Double) -> Bool) -> SnapTargets {
        SnapTargets(edges: edges.filter(keep), marks: marks.filter(keep))
    }
}

enum SnapReach {
    /// How near a target must be, in pixels.
    static let pixels = 5.0

    static func gridPoint(near t: Double, interval: Double) -> Double {
        interval > 0 ? (t / interval).rounded() * interval : t
    }

    /// The target that takes the instant `t`, or nil when none is within `tolerance`. `gridTravel`: how far the
    /// grid would carry what the hand holds; nil when there is no grid.
    static func target(near t: Double, in targets: SnapTargets, tolerance: Double, gridTravel: Double?) -> Double? {
        var best: Double?
        func offer(_ target: Double) {
            let d = abs(target - t)
            if d < tolerance, d < best.map({ abs($0 - t) }) ?? .infinity { best = target }
        }
        targets.edges.forEach(offer)
        for m in targets.marks where abs(m - t) < (gridTravel ?? .infinity) - 1e-9 { offer(m) }
        return best
    }
}
