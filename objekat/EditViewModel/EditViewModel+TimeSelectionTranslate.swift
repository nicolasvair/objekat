import Foundation

// MARK: - Taking a time selection by the hand (lot I)
//
// The start of the gesture that carries a ZONE, out of the drag handler: what the zone takes — its
// objects (cut at the two bounds without ⌥, copied as fragments with it) AND the free comments that
// start in it — and what the hand holds. A zone that holds comments only is carried like any other
// (a comment is a box of the timeline, @see FootprintRules): the gesture refuses only when the zone
// takes NOTHING. The release is `moveTranslatedItems` / `placeTranslatedFragments`, which already
// handled comments alongside objects.

/// What a zone translate carries, ready for a `MoveDragState`.
struct TimeSelectionTranslatePlan {
    /// The objects carried (the cut pieces, or the fragments of a copy). May be empty.
    var ids: Set<UUID>
    /// Their start and DISPLAY row (the translate's convention).
    var anchors: [UUID: (start: Double, lane: Int)]
    /// The object the hand holds; the held comment's id when the zone holds comments only.
    var grabbedID: UUID
    /// ⌥: the fragments to lay down, the originals staying.
    var fragments: [SoundObject]?
    /// The free comments of the zone (absolute start, DISPLAY row).
    var carried: [TimelineComment]
    /// The comment the hand holds, when no object is carried.
    var heldComment: (start: Double, duration: Double, displayLane: Int)?
    var isAltCopy: Bool
}

extension EditViewModel {

    /// Takes the zone `sel` by the point (`grabDisplayLane`, `grabTime`). nil = the zone takes
    /// nothing — no undo point is left behind. Otherwise ONE undo point has been pushed (before the
    /// first change, the cuts at the bounds included) and the objects carried are selected.
    func beginTimeSelectionTranslate(_ sel: TimeSelection, alt: Bool,
                                     grabDisplayLane: Int, grabTime: Double) -> TimeSelectionTranslatePlan? {
        let t1 = sel.timeRange.lowerBound
        let t2 = sel.timeRange.upperBound

        func held(_ notes: [TimelineComment]) -> (TimelineComment, (start: Double, duration: Double, displayLane: Int))? {
            let pick = notes.first { $0.lane == grabDisplayLane && $0.startTime <= grabTime
                                       && grabTime <= $0.startTime + $0.duration } ?? notes.first
            return pick.map { ($0, ($0.startTime, $0.duration, $0.lane)) }
        }

        if alt {
            // A copy: recursive fragments (clips, groups, children), an absolute startTime plus
            // lane = the display lane (the clipboard convention).
            let (fragments, captured) = makeTimeSelectionFragmentsCapturing(lo: t1, hi: t2, lanes: sel.lanes,
                                                                            forLater: true)
            // The zone's free comments are copied with it (the ones a taken group carries are in
            // its fragment).
            let notes = Self.clipboardComments(
                timeSelectionCommentParts(lo: t1, hi: t2, lanes: sel.lanes, capturedGroupIDs: captured))
            guard !fragments.isEmpty || !notes.isEmpty else { return nil }
            pushUndo()
            let anchors = Dictionary(uniqueKeysWithValues:
                fragments.map { ($0.id, (start: $0.startTime, lane: $0.lane)) })
            if !fragments.isEmpty {
                let grabbed = fragments.first { frag in
                    frag.lane == grabDisplayLane && frag.startTime <= grabTime
                        && grabTime <= frag.startTime + frag.duration
                } ?? fragments[0]
                return TimeSelectionTranslatePlan(ids: Set(fragments.map(\.id)), anchors: anchors,
                                                  grabbedID: grabbed.id, fragments: fragments,
                                                  carried: notes, heldComment: nil, isAltCopy: true)
            }
            guard let h = held(notes) else { return nil }
            return TimeSelectionTranslatePlan(ids: [], anchors: [:], grabbedID: h.0.id, fragments: [],
                                              carried: notes, heldComment: h.1, isAltCopy: true)
        }

        // A move. Nothing to do when the zone covers no object AND starts no comment.
        let overlapsObject = laneEntries.contains { e in
            sel.lanes.contains(e.displayLane) && !e.item.isInfiniteBus && e.absStart < t2 && e.absStart + e.item.duration > t1
        }
        let startsComment = !timeSelectionOverlappingComments(lo: t1, hi: t2, lanes: sel.lanes,
                                                              capturedGroupIDs: []).isEmpty
        guard overlapsObject || startsComment else { return nil }

        pushUndo()
        // A comment crossing a bound is split there, as the objects are just below: the part inside travels.
        splitTimeSelectionComments(lo: t1, hi: t2, lanes: sel.lanes, capturedGroupIDs: [])
        let inside = overlapsObject ? prepareTimeSelectionTranslate(sel) : []
        // The zone's free comments travel with it, read once the splits at the two bounds are
        // done: the groups carried whole carry their own.
        let notes = Self.clipboardComments(
            timeSelectionComments(lo: t1, hi: t2, lanes: sel.lanes,
                                  capturedGroupIDs: Set(inside.filter { $0.item.isGroup }.map(\.item.id))))
        guard !inside.isEmpty || !notes.isEmpty else {
            dropUndoPoint()
            return nil
        }
        if !inside.isEmpty { selectedIDs = Set(inside.map(\.item.id)) }

        // lane = the original DISPLAY lane: the final placement is done cut/paste style through
        // placeClip (moveTranslatedItems).
        let anchors = Dictionary(uniqueKeysWithValues:
            inside.map { ($0.item.id, (start: $0.absStart, lane: $0.displayLane)) })
        if !inside.isEmpty {
            let grabbed = inside.first { e in
                e.displayLane == grabDisplayLane && e.absStart <= grabTime
                    && grabTime <= e.absStart + e.item.duration
            } ?? inside[0]
            return TimeSelectionTranslatePlan(ids: Set(inside.map(\.item.id)), anchors: anchors,
                                              grabbedID: grabbed.item.id, fragments: nil,
                                              carried: notes, heldComment: nil, isAltCopy: false)
        }
        guard let h = held(notes) else { dropUndoPoint(); return nil }
        return TimeSelectionTranslatePlan(ids: [], anchors: [:], grabbedID: h.0.id, fragments: nil,
                                          carried: notes, heldComment: h.1, isAltCopy: false)
    }

    /// The release of a zone translate by `dt` seconds and `dl` display rows: the zone's own range
    /// follows. Returns the ids of the comments now at the target (the copies' under ⌥).
    @discardableResult
    func commitTimeSelectionTranslate(_ plan: TimeSelectionTranslatePlan, dt rawDt: Double, dl: Int) -> [UUID] {
        let dt = timeLocked ? 0 : rawDt   // @see timeLocked
        var laid: [UUID] = []
        let before = Set(allComments.map(\.comment.id))
        if plan.isAltCopy {
            guard let placed = placeTranslatedFragments(plan.fragments ?? [], dt: dt, dl: dl,
                                                        comments: plan.carried) else { dropUndoPoint(); return [] }
            selectedIDs = placed
        } else {
            moveTranslatedItems(plan.anchors, dt: dt, dl: dl, comments: plan.carried)
        }
        let after = allComments.map(\.comment.id)
        laid = plan.isAltCopy ? after.filter { !before.contains($0) }
                              : plan.carried.map(\.id).filter { after.contains($0) }
        return laid
    }
}
