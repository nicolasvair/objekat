import Foundation

// MARK: - Objects and comments as ONE kind of box (lot I)
//
// The rectangular rules of the timeline — what the rubber band encloses, what a ⇧-click covers,
// the frame the arrows adopt — are written once over `TimelineFootprint` (@see FootprintRules) and
// read here from what is really ON SCREEN: the objects of `laneEntries` and the comments of
// `visibleComments`. A comment still never enters `selectedIDs` (mute, solo, FX, bake and the
// inspector go on ignoring it without a line of code): `applySelection` is where the two kinds are
// told apart again.

extension EditViewModel {

    /// The objects on screen as footprints.
    var objectFootprints: [TimelineFootprint] {
        laneEntries.map {
            TimelineFootprint(id: $0.item.id, isComment: false, absStart: $0.absStart,
                              absEnd: $0.absStart + $0.item.duration, displayLane: $0.displayLane,
                              parentID: $0.parentID, isInfiniteBus: $0.item.isInfiniteBus)
        }
    }

    /// The comments on screen as footprints.
    var commentFootprints: [TimelineFootprint] {
        visibleComments.map(Self.footprint(of:))
    }

    static func footprint(of p: PlacedComment) -> TimelineFootprint {
        TimelineFootprint(id: p.id, isComment: true, absStart: p.absStart, absEnd: p.absEnd,
                          displayLane: p.displayLane, parentID: p.parentID)
    }

    /// Everything a rectangle can take: the objects and the comments that are on screen.
    var selectableFootprints: [TimelineFootprint] { objectFootprints + commentFootprints }

    /// The footprints of what is selected now — the selected objects and the selected comments.
    var selectedFootprints: [TimelineFootprint] {
        let notes = Set(selectedCommentIDs)
        return selectableFootprints.filter { $0.isComment ? notes.contains($0.id) : selectedIDs.contains($0.id) }
    }

    /// Writes a rectangle's result into the selection: the objects into `selectedIDs`, the comments
    /// into the annotation slot — DIRECTLY, not through `selectAnnotations`, which would drop the
    /// time selection the rectangle has just traced. Replaces the previous annotation selection
    /// (a fresh rectangle is a fresh pick; markers cannot stay selected beside it).
    func applySelection(ids: Set<UUID>, comments: [UUID]) {
        withMixedSelection { selectedIDs = ids }
        let notes = comments.map { AnnotationSel.comment($0) }
        if selectedAnnotations != notes { selectedAnnotations = notes }
    }

    func applySelection(_ fps: [TimelineFootprint]) {
        let s = FootprintRules.split(fps)
        applySelection(ids: s.ids, comments: s.comments)
    }
}
