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

    /// The rows the frame takes, counted from the first one shown: negative above the view, past the last one below it.
    /// `used`: the crop's pitches, ascending; nil when every semitone has its row.
    static func rows(of pitches: some Sequence<Int>, top: Int, used: [Int]?) -> ClosedRange<Int>? {
        let all: [Int]
        if let used {
            guard let first = used.firstIndex(of: top) else { return nil }
            all = pitches.compactMap { p in used.firstIndex(of: p).map { first - $0 } }
        } else {
            all = pitches.map { top - $0 }
        }
        guard let lo = all.min(), let hi = all.max() else { return nil }
        return lo...hi
    }

    /// The frame's rectangle: `top` and `bottom` (the rows of the notes, in the view or not) in height, the notes plus `margin` in width, so
    /// that a grip does not lie on a note's own edge; kept inside `0...width` where it can be grabbed.
    static func box(x0: Double, x1: Double, top: Double, bottom: Double, margin: Double, width: Double) -> CGRect? {
        let lo = max(0, x0 - margin), hi = min(width, x1 + margin)
        guard hi > lo, bottom > top else { return nil }
        return CGRect(x: lo, y: top, width: hi - lo, height: bottom - top)
    }

    /// Its two grips, out of the automation box's eight, in the middle of what the view (`height`) shows of it.
    static func grips(of box: CGRect, height: Double) -> [(AutomationTransform.Handle, CGPoint)] {
        let top = max(0, box.minY), bottom = min(height, box.maxY)
        guard bottom > top else { return [] }
        return AutomationBoxGrips.centers(of: CGRect(x: box.minX, y: top, width: box.width, height: bottom - top)).filter { $0.0.movesTime }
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
