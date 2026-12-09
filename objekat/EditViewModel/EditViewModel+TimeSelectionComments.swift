import Foundation

// MARK: - The comments a time selection takes
//
// A comment is IN a zone (lo, hi, lanes — DISPLAY rows) when it STARTS in [lo, hi) — whole, never
// cropped, the rule every cut of this lot follows — AND
//   · the row it is drawn on is one of the zone's, or
//   · the group that carries it (at any depth) is itself taken by the zone: a group's fragment
//     carries its comments with it whatever row they sit on (@see makeTimeSelectionFragments).
// A comment held by a FOLDED group has no row on screen: only that group's fragment can take it.
//
// The functions below answer for the FREE comments — those no taken group already carries — which
// is what a copy, a delete, a duplicate and a translation have to handle by themselves.

extension EditViewModel {

    /// The free comments of the zone, each with the row it is drawn on and the group that holds it
    /// (nil = the timeline). `capturedGroupIDs` = the groups the same gesture takes whole: what they
    /// carry is theirs, not free.
    func timeSelectionComments(lo: Double, hi: Double, lanes: Set<Int>,
                               capturedGroupIDs: Set<UUID>) -> [PlacedComment] {
        var out: [PlacedComment] = []
        for (parent, c) in allComments where c.startTime >= lo && c.startTime < hi {
            guard let dl = displayLane(forBase: c.lane, inParent: parent), lanes.contains(dl) else { continue }
            var holder = parent
            var carried = false
            while let h = holder {
                if capturedGroupIDs.contains(h) { carried = true; break }
                holder = parentGroup(for: h)?.id
            }
            if carried { continue }
            out.append(PlacedComment(comment: c, absStart: c.startTime, displayLane: dl, parentID: parent))
        }
        return out
    }

    /// The same comments in the CLIPBOARD's convention: absolute start, DISPLAY row in `lane`.
    static func clipboardComments(_ placed: [PlacedComment]) -> [TimelineComment] {
        placed.map { var c = $0.comment; c.lane = $0.displayLane; return c }
    }

    /// A group's own comments that start in [lo, hi) go, and so do those of the sub-groups the span
    /// reaches (the ones a cut of that span would window — @see windowedSubtree). The matter-removing
    /// half of a deletion for the notes written on what it hollows out; no undo, no dirty flag.
    func dropComments(startingIn lo: Double, _ hi: Double, underGroup id: UUID) {
        guard let g = find(id: id), case .group(let children, _) = g.kind else { return }
        if g.comments.contains(where: { $0.startTime >= lo && $0.startTime < hi }) {
            update(id: id) { o in
                o.comments.removeAll { $0.startTime >= lo && $0.startTime < hi }
            }
            pruneAnnotationSelection()
        }
        for child in children where child.isGroup && child.startTime < hi
            && child.startTime + child.duration > lo {
            dropComments(startingIn: lo, hi, underGroup: child.id)
        }
    }

    // MARK: Carrying comments by (dt, rows)

    /// Where each of `notes` would land if it travelled `dl` display rows: the frame its target row
    /// belongs to (`commentAnchor(forDisplayLane:)`) and its base row there. Read on the display AS
    /// IT IS — a caller that is about to move objects asks BEFORE, and applies AFTER.
    func commentCarryPlan(_ notes: [TimelineComment], dl: Int)
        -> [(note: TimelineComment, parent: UUID?, lane: Int)] {
        notes.map { n in
            // A hand that did not change row leaves the comment in the frame and on the row it
            // has: reading them back off the display could re-home a note that was only slid
            // sideways (lot I — the rule a lone comment's drag always had, now common).
            if dl == 0, let loc = commentLocation(id: n.id) {
                return (n, loc.parent, loc.comment.lane)
            }
            let a = commentAnchor(forDisplayLane: max(0, n.lane + dl))
            return (n, a.parent, a.lane)
        }
    }

    /// Applies a plan: each comment moves by `dt` seconds into its target frame and row, or — when
    /// `copying` — a copy (fresh id, same text, colour and duration) is laid there and the original
    /// stays. Returns the ids that now sit at the target. No undo and no selection: the gesture that
    /// calls owns both. `notes` carry an ABSOLUTE start and a DISPLAY row (the clipboard's convention).
    @discardableResult
    func applyCommentCarry(_ plan: [(note: TimelineComment, parent: UUID?, lane: Int)],
                           dt: Double, copying: Bool) -> [UUID] {
        var out: [UUID] = []
        for (n, parent, lane) in plan {
            let start = ZeroFloor.clampedStart(from: n.startTime, to: n.startTime + dt)
            if copying {
                var c = n
                c.id = UUID()
                c.startTime = start
                c.lane = lane
                c.parentID = nil
                attachComment(c, to: parent)
                out.append(c.id)
            } else if moveComment(id: n.id, to: start, lane: lane, parent: .some(parent),
                                  pushesUndo: false) {
                out.append(n.id)
            }
        }
        if !out.isEmpty { isDirty = true }
        return out
    }

    /// `commentCarryPlan` + `applyCommentCarry` for a caller with no objects to move in between.
    @discardableResult
    func carryComments(_ notes: [TimelineComment], dt: Double, dl: Int, copying: Bool) -> [UUID] {
        applyCommentCarry(commentCarryPlan(notes, dl: dl), dt: dt, copying: copying)
    }
}
