import Foundation

// MARK: - The click that comes free with a short drag

/// SwiftUI fires the canvas's tap at the end of a SHORT drag too: `onTapGesture` beside a
/// `DragGesture(minimumDistance: 3)` answers as well for a travel under some 45 px let go of in under
/// 0.75 s (measured on macOS 15, 19 December 2026 — the tap comes right after the drag's end, on the
/// same mouse-up). That click then did what a plain click does: a trim, a move or a fade of SEVERAL
/// objects ended with only the one under the hand selected.
///
/// It depends on how the two gestures are laid on the view (same measures):
///   • `.simultaneousGesture(drag)`: BOTH fire — what this type is for (the canvas);
///   • `.gesture(drag)` over a child's tap: the tap fires INSTEAD, the short drag is lost (the project
///     tabs, the stem strips and the colour tabs until then);
///   • `.highPriorityGesture(drag)`: the drag alone — the one to use wherever the view allows it.
///
/// The drag says what it was, the tap asks whether it is that drag's own.
/// A reference and not observed state: written during a drag, read by nothing on screen.
final class ClickAfterDrag {
    /// What the drag had taken hold of when the hand let go.
    enum Held {
        /// Nothing (a press the canvas ignores as a drag): the click is the gesture.
        case nothing
        /// Something that is moved, trimmed, faded, turned…
        case grip
        /// A time range being traced; `traced` = it has a length.
        case range(traced: Bool)
    }

    /// The undo journal as the gesture found it and as it leaves it: the one witness every edit shares.
    struct Journal: Equatable {
        var pushes: Int
        var depth: Int
    }

    /// Under this travel, a grip that changed nothing was a shaky click and stays a click.
    static let shakyClickPx: Double = 5
    /// The depth past which the undo stack no longer grows (@see EditViewModel.pushUndo).
    static let undoCap = 50

    private var before: Journal?
    private var endedAt: TimeInterval?

    /// Every frame of a drag, BEFORE it is handled: only the first one counts.
    func dragMoved(_ journal: Journal) {
        if before == nil { before = journal }
    }

    /// The drag is over; `event` is the timestamp of the mouse-up that ended it.
    func dragEnded(held: Held, travel: Double, journal: Journal, event: TimeInterval?) {
        let began = before ?? journal
        before = nil
        endedAt = Self.wasGesture(held: held, travel: travel, before: began, after: journal) ? event : nil
    }

    /// True if a click carried by that mouse-up belongs to the drag that has just ended.
    func swallows(clickAt event: TimeInterval?) -> Bool {
        guard let event, let endedAt else { return false }
        return event == endedAt
    }

    static func wasGesture(held: Held, travel: Double, before: Journal, after: Journal) -> Bool {
        switch held {
        case .nothing:           return false
        case .range(let traced): return traced
        case .grip:              return travel >= shakyClickPx || edited(before: before, after: after)
        }
    }

    /// A point was pushed and KEPT (a gesture that changed nothing takes its own back).
    static func edited(before: Journal, after: Journal) -> Bool {
        guard after.pushes != before.pushes else { return false }
        return after.depth > before.depth || (before.depth >= undoCap && after.depth >= undoCap)
    }
}
