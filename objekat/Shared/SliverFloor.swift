import Foundation

/// The shortest piece of an object a time ZONE may take or leave behind.
///
/// A zone's bounds and the objects' edges are computed by different roads (the grid, a ⌘D that
/// lays the copy at `hi + (start − lo)`, a tempo remap…), so a bound meant to sit ON an edge lands a
/// few ulp off it. Taken literally, the zone then holds a piece of ~1e-16 s of the neighbour: copied
/// by ⌘D, it became an invisible clip; copied again, its end minus its start rounded to an exact 0 —
/// and for the engine a clip of no length is the whole file (the 18 December 2026 "stacked kicks":
/// invisible, and heard in full once the objects over them were deleted).
///
/// Below this length an overlap is the float's noise, not matter: a zone neither takes it nor
/// keeps it. 1 µs is far under a sample at any rate (≈ 21 µs at 48 kHz), so nothing audible is
/// ever lost to it.
enum SliverFloor {
    static let duration = 1e-6

    /// True when [lo, hi] holds less than the floor of [s, e] — the two only TOUCH.
    static func merelyTouches(s: Double, e: Double, lo: Double, hi: Double) -> Bool {
        min(e, hi) - max(s, lo) < duration
    }
}
