import Foundation

// MARK: - Two comments never lie on top of each other (18 December 2026)
//
// A comment behaves like an object (lot I), and an object is never freely superposed on another
// (`resolveOverlaps`): the one just laid WINS and the one underneath is cut back where it is covered —
// trimmed over an edge, split round a hole, gone when wholly covered. Comments used to pile up on a row
// (a move, a crop, a paste, a creation over another), and the click then took whichever was drawn last.
//
// Same frame (the timeline, or the same group's band) and same row only: a comment in another frame is
// on another row of the screen. The cut itself is `carveComment`, the very one a deleted range makes.
// Called on RELEASE / once per command, never on every frame of a gesture.

extension EditViewModel {

    /// Cuts every OTHER comment of the same frame and row that the comments `placed` now cover. The
    /// placed ones never cut each other (a group of comments carried together keeps its own layout).
    /// No undo, no dirty flag beyond the cut's: the caller's gesture owns them. True if anything changed.
    @discardableResult
    func resolveCommentOverlaps(_ placed: [UUID]) -> Bool {
        let placedSet = Set(placed)
        var changed = false
        for id in placed {
            guard let loc = commentLocation(id: id) else { continue }
            let me = loc.comment
            let lo = me.startTime, hi = me.startTime + me.duration
            // Re-read for each placed comment: an earlier cut may have split a victim in two.
            let victims = commentsOfFrame(loc.parent).filter { c in
                !placedSet.contains(c.id) && c.lane == me.lane
                    && CommentOverlap.covers(lo: lo, hi: hi, start: c.startTime, duration: c.duration)
            }
            for v in victims where carveComment(id: v.id, lo: lo, hi: hi) { changed = true }
        }
        if changed { isDirty = true }
        return changed
    }

    /// The comments held by one frame: the timeline's (nil) or that group's.
    func commentsOfFrame(_ parent: UUID?) -> [TimelineComment] {
        guard let p = parent else { return comments }
        return find(id: p)?.comments ?? []
    }
}
