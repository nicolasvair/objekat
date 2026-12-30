import CoreGraphics
import Foundation

/// The frame round several selected notes of a piano roll: its left or right edge stretches their TIMES, starts and lengths
/// together, the other edge standing still. The arithmetic is the automation box's (`AutomationTransform`), in beats instead
/// of seconds; only what is particular to notes is here. Pure (compiled alone by `tools/test_piano_roll_stretch.swift`).
enum PianoRollStretch {

    typealias Span = PianoRollResize.Span

    /// The selection never gets shorter than this, in beats: under it the notes would all land on one instant.
    static let minExtent = 0.05
    /// The shortest a squeezed note gets (a note already shorter keeps its length).
    static let minLength = 0.01

    /// From the first start to the last end. nil under two notes: one note has its own edges.
    static func extent(_ spans: [Span]) -> AutomationTransform.TimeSpan? {
        guard spans.count >= 2, let lo = spans.map(\.start).min(), let hi = spans.map(\.end).max(), hi > lo else { return nil }
        return .init(t0: lo, t1: hi)
    }

    /// The frame's rectangle: `rows` (the rows shown that hold a selected note) in height, the notes plus `margin` in width, so
    /// that a grip does not lie on a note's own edge; kept inside `0...width` where it can be grabbed.
    static func box(x0: Double, x1: Double, top: Double, bottom: Double, margin: Double, width: Double) -> CGRect? {
        let lo = max(0, x0 - margin), hi = min(width, x1 + margin)
        guard hi > lo, bottom > top else { return nil }
        return CGRect(x: lo, y: top, width: hi - lo, height: bottom - top)
    }

    /// Its two grips, out of the automation box's eight.
    static func grips(of box: CGRect) -> [(AutomationTransform.Handle, CGPoint)] {
        AutomationBoxGrips.centers(of: box).filter { $0.0.movesTime }
    }

    /// What pulling `handle` to `target` asks for. The left edge never takes a note before the clip's start (a note already
    /// masked behind it keeps its place), and the frame never closes on itself.
    static func request(_ handle: AutomationTransform.Handle, extent: AutomationTransform.TimeSpan, target: Double,
                        fine: Bool, travel: inout AutomationTransform.FineTravel) -> AutomationTransform.Request {
        let aimed = handle == .left ? max(target, min(0, extent.t0)) : target
        var r = AutomationTransform.request(handle, span: extent, verticalK: 1, targetT: aimed, fine: fine, travel: &travel)
        if case .scale(let anchor, let k) = r.time {
            r.time = .scale(anchor: anchor, k: max(k, min(1, minExtent / (extent.t1 - extent.t0))))
        }
        return r
    }

    /// The notes put through it, always from the ORIGINAL spans.
    static func apply(_ r: AutomationTransform.Request, to origs: [UUID: Span]) -> [UUID: Span] {
        origs.mapValues { o in
            let start = AutomationTransform.movedT(r, o.start)
            let length = AutomationTransform.movedT(r, o.end) - start
            return Span(start: start, length: max(length, min(minLength, o.length)))
        }
    }
}
