import Foundation

// MARK: - The comments a time selection takes
//
// A comment is IN a zone (lo, hi, lanes — DISPLAY rows) when it STARTS in [lo, hi) — whole, for a copy,
// a duplicate, a translation; a DELETE cuts it like an object instead (@see carveComment) — AND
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

    /// The free comments a zone CUTS (a delete): the same rows and the same groups as
    /// `timeSelectionComments`, but every comment the range OVERLAPS, not only those starting in it — the
    /// range cuts a comment the way it cuts an object (@see CommentCrop.carve).
    func timeSelectionOverlappingComments(lo: Double, hi: Double, lanes: Set<Int>,
                                          capturedGroupIDs: Set<UUID>) -> [PlacedComment] {
        var out: [PlacedComment] = []
        for (parent, c) in allComments where c.startTime < hi && c.startTime + c.duration > lo {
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

    /// Cuts the comment `id` by the range [lo, hi) like an object: wholly inside it goes, over an edge the
    /// part inside goes, round the range it splits in two (the right piece a new comment with the same
    /// text). No undo, no dirty flag: the caller's gesture owns them. True if it changed anything.
    @discardableResult
    func carveComment(id: UUID, lo: Double, hi: Double) -> Bool {
        guard let loc = commentLocation(id: id),
              let cut = CommentCrop.carve((loc.comment.startTime, loc.comment.duration), lo: lo, hi: hi) else { return false }
        switch cut {
        case .remove:
            _ = removeComment(id: id, pushesUndo: false)
        case .keep(let start, let duration):
            mutateComment(id: id) { $0.startTime = start; $0.duration = duration }
        case .hole(let left, let leftDuration, let right, let rightDuration):
            mutateComment(id: id) { $0.startTime = left; $0.duration = leftDuration }
            var piece = loc.comment
            piece.id = UUID()
            piece.startTime = right
            piece.duration = rightDuration
            attachComment(piece, to: loc.parent)
        }
        pruneAnnotationSelection()
        return true
    }

    /// Splits the comment `id` at `t` like an object: the left piece keeps the id, the right one is a new
    /// comment with the same text. Refused (nil) when `t` is not strictly inside it or a piece would be
    /// shorter than `CommentCrop.minDuration`. No undo, no dirty flag.
    @discardableResult
    func splitComment(id: UUID, at t: Double) -> UUID? {
        guard let loc = commentLocation(id: id) else { return nil }
        let c = loc.comment
        guard t - c.startTime >= CommentCrop.minDuration,
              c.startTime + c.duration - t >= CommentCrop.minDuration else { return nil }
        mutateComment(id: id) { $0.duration = t - c.startTime }
        var piece = c
        piece.id = UUID()
        piece.startTime = t
        piece.duration = c.startTime + c.duration - t
        attachComment(piece, to: loc.parent)
        return piece.id
    }

    /// The comments a GROUP made from a time selection takes in, the way it takes its objects: the free
    /// comments of `frame` (nil = the timeline, else the open group the new one is born inside) drawn on the
    /// zone's rows are split at the two bounds, and the pieces lying inside come back. Call it BEFORE the
    /// objects move (the rows are read on the display as it stands). No undo, no dirty flag.
    func splitCommentsForGroup(lo: Double, hi: Double, lanes: Set<Int>, frame: UUID?) -> [UUID] {
        func inFrame() -> [PlacedComment] {
            timeSelectionOverlappingComments(lo: lo, hi: hi, lanes: lanes, capturedGroupIDs: [])
                .filter { $0.parentID == frame }
        }
        for p in inFrame() { splitComment(id: p.comment.id, at: lo) }
        for p in inFrame() { splitComment(id: p.comment.id, at: hi) }
        let eps = 1e-9
        return inFrame().filter { $0.comment.startTime >= lo - eps
                                  && $0.comment.startTime + $0.comment.duration <= hi + eps }
                        .map(\.comment.id)
    }

    /// The part of each free comment the zone covers — what a COPY of the zone takes, the way it takes the
    /// part of an object inside it: every comment the range overlaps, cut down to [lo, hi] (a piece shorter
    /// than `CommentCrop.minDuration` is left out). Same ids (a paste gives fresh ones).
    func timeSelectionCommentParts(lo: Double, hi: Double, lanes: Set<Int>,
                                   capturedGroupIDs: Set<UUID>) -> [PlacedComment] {
        timeSelectionOverlappingComments(lo: lo, hi: hi, lanes: lanes, capturedGroupIDs: capturedGroupIDs)
            .compactMap { p in
                let s = max(lo, p.comment.startTime), e = min(hi, p.comment.startTime + p.comment.duration)
                guard e - s >= CommentCrop.minDuration else { return nil }
                var c = p.comment
                c.startTime = s
                c.duration = e - s
                return PlacedComment(comment: c, absStart: s, displayLane: p.displayLane, parentID: p.parentID)
            }
    }

    /// Splits at `lo` and `hi` every free comment of the zone that crosses a bound — what a MOVE of the zone
    /// does to the objects before it carries what lies inside. No undo, no dirty flag.
    func splitTimeSelectionComments(lo: Double, hi: Double, lanes: Set<Int>, capturedGroupIDs: Set<UUID>) {
        for p in timeSelectionOverlappingComments(lo: lo, hi: hi, lanes: lanes, capturedGroupIDs: capturedGroupIDs) {
            splitComment(id: p.comment.id, at: lo)
        }
        for p in timeSelectionOverlappingComments(lo: lo, hi: hi, lanes: lanes, capturedGroupIDs: capturedGroupIDs) {
            splitComment(id: p.comment.id, at: hi)
        }
    }

    /// The same comments in the CLIPBOARD's convention: absolute start, DISPLAY row in `lane`.
    static func clipboardComments(_ placed: [PlacedComment]) -> [TimelineComment] {
        placed.map { var c = $0.comment; c.lane = $0.displayLane; return c }
    }

    /// A group's own comments are cut by [lo, hi) like its matter (@see carveComment), and so are those of
    /// the sub-groups the span reaches (the ones a cut of that span would window — @see windowedSubtree).
    /// The matter-removing half of a deletion for the notes written on what it hollows out; no undo, no
    /// dirty flag.
    func carveComments(_ lo: Double, _ hi: Double, underGroup id: UUID) {
        guard let g = find(id: id), case .group(let children, _) = g.kind else { return }
        for c in g.comments where c.startTime < hi && c.startTime + c.duration > lo {
            carveComment(id: c.id, lo: lo, hi: hi)
        }
        for child in children where child.isGroup && child.startTime < hi
            && child.startTime + child.duration > lo {
            carveComments(lo, hi, underGroup: child.id)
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
        // Laid where it was carried: it wins over what lay there (@see resolveCommentOverlaps).
        resolveCommentOverlaps(out)
        return out
    }

    /// `commentCarryPlan` + `applyCommentCarry` for a caller with no objects to move in between.
    @discardableResult
    func carryComments(_ notes: [TimelineComment], dt: Double, dl: Int, copying: Bool) -> [UUID] {
        applyCommentCarry(commentCarryPlan(notes, dl: dl), dt: dt, copying: copying)
    }
}
