import Foundation

// MARK: - The comments in the clipboard
//
// `ClipboardContent.comments` holds the FREE comments copied — the timeline's own, and those of a
// group that is not itself copied — with an ABSOLUTE start and a DISPLAY row (the convention of
// `clips`: a uniform space with no knowledge of the group). The comments of a group that IS copied
// travel inside it (`SoundObject.comments`, shifted and re-identified by `makeCopy`).
//
// Laying them down follows the objects' own rule (`pastePlacement`: the whole batch goes into the
// open group under its anchor row), and converts the row into the frame it lands in with the pair
// every comment conversion goes through (`baseLaneForDisplay(_:inParent:)`).

/// A copy of a comment waiting to be laid: the frame it goes into (nil = the timeline) and the
/// comment as it will be stored there — fresh id, shifted start, base row of that frame.
struct PlannedComment {
    var comment: TimelineComment
    var parent: UUID?
}

extension EditViewModel {

    /// The selected comments a copy has to carry ITSELF: those no copied group already carries.
    /// A comment held by a group that is copied (at any depth above it) travels inside that group;
    /// one held by a folded group has no row on screen to be pasted back on, and is left out.
    /// Start ABSOLUTE, row = DISPLAY row.
    func selectedFreeCommentsForCopy(copiedObjectIDs: Set<UUID>) -> [TimelineComment] {
        selectedCommentIDs.compactMap { id in
            guard let loc = commentLocation(id: id),
                  let dl = displayLane(forBase: loc.comment.lane, inParent: loc.parent) else { return nil }
            var holder = loc.parent
            while let h = holder {
                if copiedObjectIDs.contains(h) { return nil }
                holder = parentGroup(for: h)?.id
            }
            var c = loc.comment
            c.lane = dl
            return c
        }
    }

    /// Where the copies of `notes` land — read on the CURRENT display (so before the objects of the
    /// same gesture are laid down, which would move the rows): each is shifted by `dt` seconds and
    /// `laneShift` rows, given a fresh id, and routed by `pastePlacement` (`anchorDL` = the row the
    /// batch's first row lands on). Nothing is written.
    func planCommentPaste(_ notes: [TimelineComment], dt: Double, laneShift: Int, anchorDL: Int,
                          snapshot: [LaneEntry]) -> [PlannedComment] {
        notes.map { src in
            var c = src
            c.id = UUID()
            c.startTime = src.startTime + dt
            let targetDL = max(0, src.lane + laneShift)
            let spot = pastePlacement(targetDL: targetDL, anchorDL: anchorDL, snapshot: snapshot)
            c.lane = spot.groupID.map { baseLaneForDisplay(targetDL, inParent: $0) }
                ?? baseLaneForDisplay(targetDL)
            return PlannedComment(comment: c, parent: spot.groupID)
        }
    }

    /// Lays planned comments down and returns their ids. No undo, no selection: the gesture owns both.
    @discardableResult
    func layCommentPlan(_ plan: [PlannedComment]) -> [UUID] {
        for p in plan { attachComment(p.comment, to: p.parent) }
        if !plan.isEmpty { isDirty = true }
        let ids = plan.map(\.comment.id)
        resolveCommentOverlaps(ids)        // pasted over another: it wins (@see resolveCommentOverlaps)
        return ids
    }

    /// Selects what a paste, a duplicate or a copy-drag has just laid down: the objects, and the
    /// comments beside them (the mix is born here, deliberately — @see withMixedSelection).
    func selectLaid(objects: Set<UUID>, comments ids: [UUID]) {
        selectedIDs = objects
        guard !ids.isEmpty else { return }
        withMixedSelection { selectedIDs = objects }
        selectedAnnotations = ids.map { AnnotationSel.comment($0) }
    }
}
