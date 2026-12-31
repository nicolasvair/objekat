import AppKit
import Foundation

// MARK: - The release of a MOVE (clips and groups, no time selection)
//
// The drag handler used to hold all of this in `handleCanvasDrag`'s `phase == .ended`. It lives
// here so that the gesture AND a script (`debug.move_drop`, DEBUG only) go through the very same
// code — the nested-drop fault of 2 October 2026 could only be replayed headless that way. WHERE
// the objects land is decided by the pure `MoveDropResolution`; this function only carries the
// decision out through the existing primitives (reparent / eject / move in the group / root move),
// each of which owns its own crossfade refit, overlap settling, engine sync and send resync.

extension EditViewModel {

    /// Lets go of a move of `anchors` carried by `dt` seconds and `dl` DISPLAY rows.
    ///
    /// - `grabbedDisplayLane`: the row the grabbed block was drawn on when the hand took it.
    /// - `sourceGroupID`: the group the moved objects are children of (nil = root objects).
    /// - `insertionRow`: the block was let go in the GAP before this display row (@see
    ///   LaneInsertion): the objects are INSERTED there — the lanes below go down, the lanes the
    ///   selection empties close up — instead of being dropped on a lane. Re-planned here from the
    ///   real model; nil, or a plan that no longer holds, is the normal drop.
    /// - Returns what was done. `.cancel` = a drop onto the moved objects' own subtree: nothing
    ///   was touched and NO undo point was pushed. Otherwise exactly ONE undo point is pushed,
    ///   BEFORE the first change (the project's undo convention) — an insertion included: its
    ///   shift of the neighbours and the drop itself are the same undo step.
    @discardableResult
    func commitMoveDrop(ids: Set<UUID>,
                        anchors rawAnchors: [UUID: (start: Double, lane: Int)],
                        grabbedID: UUID,
                        grabbedDisplayLane: Int,
                        sourceGroupID: UUID?,
                        isAltCopy: Bool,
                        dt rawDt: Double, dl: Int,
                        insertionRow: Int? = nil,
                        carried: [TimelineComment] = []) -> MoveDropResolution.Decision {
        guard rawAnchors[grabbedID] != nil else { return .cancel }
        if isAltCopy, copiedPluginsGesture == nil {
            return copyingPlugins(of: ids.compactMap { find(id: $0) }) {
                commitMoveDrop(ids: ids, anchors: rawAnchors, grabbedID: grabbedID, grabbedDisplayLane: grabbedDisplayLane,
                               sourceGroupID: sourceGroupID, isAltCopy: true, dt: rawDt, dl: dl,
                               insertionRow: insertionRow, carried: carried)
            }
        }
        // The floor at t = 0, for every moved object at any depth (@see ZeroFloor). The drag has
        // already applied it — with its own memory of what reached 0 on the way — and this
        // stateless form is weaker than that, so it changes nothing there; it is what holds the
        // rule for a release that comes without a drag (`debug.move_drop`). Every primitive below
        // takes `dt` as it is.
        // Time locked: the release keeps every start whatever travel it is handed (@see timeLocked).
        // An infinite bus carried along changes rows, never time: it neither holds the others at 0 nor
        // lets its hidden start slide — its anchor is set back by `dt`, which every primitive adds.
        let timed = timedStarts(rawAnchors)
        let dt = timeLocked || timed.isEmpty ? 0
            : ZeroFloor.clampedDelta(startsAt: Array(timed.values), proposedDelta: rawDt)
        let rawAnchors = rawAnchors.reduce(into: rawAnchors) { out, kv in
            if timed[kv.key] == nil { out[kv.key]?.start -= dt }
        }

        // An insertion hands the primitives the selection brought to RANKS (0, 1, 2… without
        // holes) and the base lane `plan.lane + rank(grabbed)`: every one of them places an anchor
        // at `base + (anchor.lane − grabbed.lane)`, i.e. exactly `plan.lane + rank`.
        var anchors = rawAnchors
        var plan: LaneInsertion.Plan? = nil
        let rawDecision: MoveDropResolution.Decision
        if let ir = insertionRow,
           let p = laneInsertionPlan(row: ir, ids: ids, anchors: rawAnchors,
                                     sourceGroupID: sourceGroupID, isAltCopy: isAltCopy,
                                     carried: carried) {
            plan = p
            // The comments the hand carries along count in the ranks: they take rows of the block
            // too, and an object must not be laid on the row one of them is about to take.
            let ranks = LaneInsertion.movedRanks(
                insertionMovedLanes(ids: ids, anchors: rawAnchors, carried: carried,
                                    sourceGroupID: sourceGroupID))
            anchors = rawAnchors.reduce(into: [:]) { out, kv in
                out[kv.key] = (start: kv.value.start, lane: ranks[kv.key] ?? 0)
            }
            let lane = p.lane + (ranks[grabbedID] ?? 0)
            if let target = p.parentID {
                rawDecision = target == sourceGroupID ? .moveInSource(lane: lane)
                                                      : .reparent(groupID: target, lane: lane)
            } else {
                rawDecision = sourceGroupID == nil ? .root(lane: lane) : .eject(rootLane: lane)
            }
        } else {
            rawDecision = resolveMoveDrop(ids: ids, grabbedDisplayLane: grabbedDisplayLane,
                                       sourceGroupID: sourceGroupID, isAltCopy: isAltCopy, dl: dl)
        }
        guard let grabbedAnchor = anchors[grabbedID] else { return .cancel }
        // An open consolidated object protects its stage and its content root (@see sessionMoveDropGate):
        // a refusal leaves no undo point behind, like any other cancel.
        guard let decision = sessionMoveDropGate(ids: ids, sourceGroupID: sourceGroupID,
                                                 isAltCopy: isAltCopy, dt: dt, decision: rawDecision)
        else { refuse(L("refusal.consolidateOpen.scaffold")); return .cancel }

        // An instrument group takes no audio, no aux, no second instrument (E5): refused whole, before any undo point.
        if case .reparent(let targetGroup, _) = decision, refusesAdding(ids: ids, toGroup: targetGroup) {
            return .cancel
        }
        if plan == nil, refusesInfiniteRows(decision, ids: ids, anchors: anchors, grabbed: grabbedAnchor.lane,
                                            isAltCopy: isAltCopy) { return .cancel }
        // Nothing is touched before the guards: a `cancel`, or a decision that needs a source
        // group the objects do not have, leaves no undo point behind.
        switch decision {
        case .cancel: return decision
        case .eject, .moveInSource: if sourceGroupID == nil { return .cancel }
        case .reparent, .root: break
        }
        // A release that moves NOTHING — the floor at 0 held the whole travel, and the objects stay
        // on their own lanes in their own container — leaves no undo point (the project's
        // convention: no empty undo). A copy, an insertion or a change of container always does
        // something, and goes on.
        if !isAltCopy, plan == nil, abs(dt) < ZeroFloor.epsilon {
            switch decision {
            case .root(let lane) where lane == grabbedAnchor.lane: return decision
            case .moveInSource(let lane) where lane == grabbedAnchor.lane: return decision
            default: break
            }
        }
        // The scaffolding of an open consolidated object that this drop does not carry: a drop that would
        // overwrite it (delete, split or crop the stage or the content root under it) is REFUSED whole
        // (decision Q2, 2026-12-12) — the overwrite rule would otherwise leave the session without its stage.
        let scaffoldBefore: [UUID: (Double, Double)] = consolidateEditStack
            .flatMap { [$0.placementID, $0.contentRootID] }
            .filter { !ids.contains($0) }
            .reduce(into: [:]) { out, id in if let o = find(id: id) { out[id] = (o.startTime, o.duration) } }
        lastDropRefusedBySession = false
        guard settleCopiedPlugins() else { return .cancel }
        pushUndo()
        defer {
            let hurt = scaffoldBefore.contains { id, span in
                guard let o = find(id: id) else { return true }
                return abs(o.startTime - span.0) > 1e-9 || abs(o.duration - span.1) > 1e-9
            }
            if hurt {
                takeBackLastUndoPoint()
                lastDropRefusedBySession = true
                refuse(L("refusal.consolidateOpen.wouldCover"))
                NSLog("[OBJECT] drop refused: it would overwrite the stage of an open consolidated object")
            }
        }
        if let p = plan { applyLaneChanges(p.laneChanges) }

        switch decision {
        case .cancel:
            return decision

        case .reparent(let groupID, let lane):
            if let sgID = sourceGroupID {
                if isAltCopy {
                    selectedIDs = altReparentChildBetweenGroups(
                        childIDs: ids, sourceGroupID: sgID, targetGroupID: groupID,
                        anchors: anchors, grabbedID: grabbedID,
                        grabbedChildLane: lane, dt: dt)
                } else {
                    reparentChildBetweenGroups(
                        childIDs: ids, sourceGroupID: sgID, targetGroupID: groupID,
                        anchors: anchors, grabbedID: grabbedID,
                        grabbedChildLane: lane, dt: dt)
                }
            } else {
                reparentToGroup(
                    clipIDs: ids, groupID: groupID,
                    anchors: anchors, grabbedID: grabbedID,
                    grabbedChildLane: lane, dt: dt)
            }

        case .eject(let rootLane):
            guard let sgID = sourceGroupID else { return .cancel }
            if isAltCopy {
                selectedIDs = altEjectFromGroup(
                    childIDs: ids, groupID: sgID,
                    anchors: anchors, grabbedID: grabbedID,
                    dt: dt, baseLane: rootLane)
            } else {
                ejectFromGroup(
                    childIDs: ids, groupID: sgID,
                    anchors: anchors, grabbedID: grabbedID, dt: dt,
                    baseLane: rootLane)
            }

        case .moveInSource(let lane):
            guard let sgID = sourceGroupID else { return .cancel }
            // The grabbed object's travel in MODEL lanes of the source group's frame: every
            // anchor keeps its own model gap to it, whatever open sub-groups lie between them.
            let dLane = lane - grabbedAnchor.lane
            if isAltCopy {
                selectedIDs = altCopyChildrenInGroup(
                    childIDs: ids, groupID: sgID,
                    anchors: anchors, grabbedID: grabbedID,
                    dt: dt, dl: dLane)
            } else {
                // The crossfades FOLLOW: the zone is the span the two have in common,
                // and moving one of them changes that span, nothing more. What is refitted
                // is then invisible to `resolveOverlaps` below; what is not, it settles.
                rememberPlaces(anchors.keys)
                withCrossfadeRefit(around: ids) {
                    for (id, anchor) in anchors {
                        // `dt` is already floored (@see ZeroFloor): a carried group's children
                        // follow it wherever they land, before 0 included.
                        let newStart = anchor.start + dt
                        update(id: id) { item in
                            let d = newStart - item.startTime
                            item.startTime = newStart
                            if d != 0 { item.shiftContent(by: d) }   // children + the group's comments
                        }
                        updateLane(id: id, lane: max(0, anchor.lane + dLane))
                        if let obj = find(id: id) { syncPosition(obj) }
                    }
                    settleTempo(anchors.keys)
                }
                for id in anchors.keys { resolveOverlaps(for: id) }
            }

        case .root(let lane):
            // `lane` is the root lane of the row under the hand; the grabbed object's travel in
            // root MODEL lanes carries every anchor with its own gap.
            let dActual = lane - grabbedAnchor.lane
            if isAltCopy {
                var copies: [SoundObject] = []
                for (id, anchor) in anchors {
                    guard let obj = find(id: id) else { continue }
                    copies.append(makeAltCopy(obj,
                                              startTime: anchor.start + dt,
                                              lane: max(0, anchor.lane + dActual)))
                }
                for obj in copies { add(obj) }
                settleTempo(copies.map(\.id))
                // An infinite bus copied along: never two things on its row.
                settleCopiedRows(copies.map(\.id))
                // Every kind, as `altEjectFromGroup` and the paste do: a pose OVERWRITES wherever it
                // lands. Filtered to clips, an ⌥-copied GROUP was laid over its neighbour of the same
                // root lane, both intact and drawn on top of each other.
                for obj in copies { resolveOverlaps(for: obj.id) }
                selectedIDs = Set(copies.map(\.id))
            } else {
                // The crossfades FOLLOW the objects that carry them (@see refitCrossfade).
                // `dt` is ONE travel, already snapped by the gesture off the grabbed object (and
                // already stopped by the floor at 0): it is applied as is to every anchor, NEVER
                // re-snapped per object — that rounded each start to its own grid line and broke
                // the gaps between the moved objects (@see updateStartTime's `snap`).
                withCrossfadeRefit(around: ids) {
                    for (id, anchor) in anchors {
                        updateStartTime(id: id, newStart: anchor.start + dt, snap: false)
                        updateLane(id: id, lane: max(0, anchor.lane + dActual))
                    }
                }
                for id in anchors.keys { resolveOverlaps(for: id) }
            }
        }
        return decision
    }

    /// Would this drop put two things on the row of an infinite bus (M-GRP-14, I-GRP-08)? Refused whole, and said.
    /// An infinite one being copied is not asked: its copy takes a row of its own (@see settleCopiedRows).
    private func refusesInfiniteRows(_ decision: MoveDropResolution.Decision, ids: Set<UUID>,
                                     anchors: [UUID: (start: Double, lane: Int)], grabbed: Int, isAltCopy: Bool) -> Bool {
        let lane: Int
        switch decision {
        case .root(let l), .eject(let l): lane = l
        default: return false
        }
        if case .root = decision, lane == grabbed, !isAltCopy { return false }   // in time only: the rows do not change
        let staying = isAltCopy ? [] : ids
        let buses = ids.filter { find(id: $0)?.isInfiniteBus == true }
        if !isAltCopy, !buses.isEmpty {
            let held = Set(items.filter { !ids.contains($0.id) }.map(\.lane))
            if buses.contains(where: { held.contains(max(0, (anchors[$0]?.lane ?? 0) + lane - grabbed)) }) {
                return refuseGroupInstrument(.infiniteRow)
            }
        }
        return refusesInfiniteRow(anchors.filter { !buses.contains($0.key) }.map { $0.value.lane + lane - grabbed },
                                  leaving: staying)
    }

    /// What `commitSelectionMove` did.
    struct SelectionMoveOutcome {
        /// The objects' decision; nil when there was no object to drop (comments alone).
        var decision: MoveDropResolution.Decision?
        /// The ids the comments now have (the copies' when ⌥), in carry order.
        var laidComments: [UUID] = []
    }

    /// The RELEASE of a move of a selection — objects AND the free comments the hand carries
    /// along, or comments alone (lot I): one door for the gesture and for `debug.move_drop`.
    ///
    /// The objects go through `commitMoveDrop` as they always did. The comments follow by the same
    /// `(dt, dl)` — each into the frame its target row belongs to, read on the display AS THE HAND
    /// SAW IT (before anything moves), and laid once the objects are down — or, when the release
    /// INSERTS between two rows (`insertionRow`), onto the rows the block opened, by rank. All in
    /// ONE undo point, pushed before the first change. A release that moves nothing pushes none.
    @discardableResult
    func commitSelectionMove(ids: Set<UUID>,
                             anchors: [UUID: (start: Double, lane: Int)],
                             grabbedID: UUID,
                             grabbedDisplayLane: Int,
                             sourceGroupID: UUID?,
                             carried: [TimelineComment],
                             isAltCopy: Bool,
                             dt rawDt: Double, dl: Int,
                             insertionRow: Int? = nil) -> SelectionMoveOutcome {
        // The floor at 0 over everything that travels, objects and comments alike (@see ZeroFloor).
        let dt = ZeroFloor.clampedDelta(
            startsAt: timedStarts(anchors).values + carried.map(\.startTime), proposedDelta: rawDt)

        // The comments' placement is read BEFORE the objects move (the rows shift under them).
        let insertPlan = insertionRow.flatMap {
            laneInsertionPlan(row: $0, ids: ids, anchors: anchors, sourceGroupID: sourceGroupID,
                              isAltCopy: isAltCopy, carried: carried)
        }
        let notePlan: [(note: TimelineComment, parent: UUID?, lane: Int)]
        if carried.isEmpty {
            notePlan = []
        } else if let p = insertPlan {
            notePlan = commentInsertionPlan(carried, plan: p, ids: ids, anchors: anchors,
                                            sourceGroupID: sourceGroupID)
        } else {
            notePlan = commentCarryPlan(carried, dl: dl)
        }
        let travelled = abs(dt) > ZeroFloor.epsilon || dl != 0 || insertPlan != nil

        var out = SelectionMoveOutcome()
        let undoPushes = undoPushCount
        if !ids.isEmpty {
            let decision = commitMoveDrop(
                ids: ids, anchors: anchors, grabbedID: grabbedID,
                grabbedDisplayLane: grabbedDisplayLane, sourceGroupID: sourceGroupID,
                isAltCopy: isAltCopy, dt: dt, dl: dl, insertionRow: insertionRow, carried: carried)
            out.decision = lastDropRefusedBySession ? .cancel : decision
            if case .cancel = out.decision { return out }
            guard !notePlan.isEmpty, travelled else { return out }
            // A release that left the objects where they were pushed no undo point: the comments,
            // which did move, need theirs.
            if undoPushCount == undoPushes { pushUndo() }
        } else {
            guard !notePlan.isEmpty, travelled else { return out }
            pushUndo()
            if let p = insertPlan { applyLaneChanges(p.laneChanges) }
        }
        out.laidComments = applyCommentCarry(notePlan, dt: dt, copying: isAltCopy)
        if isAltCopy, !out.laidComments.isEmpty {
            selectLaid(objects: ids.isEmpty ? [] : selectedIDs, comments: out.laidComments)
        }
        return out
    }

    /// The normal drop's decision: WHERE the release lands, from the row under the hand
    /// (@see MoveDropResolution). Extracted unchanged from `commitMoveDrop`.
    private func resolveMoveDrop(ids: Set<UUID>, grabbedDisplayLane: Int, sourceGroupID: UUID?,
                                 isAltCopy: Bool, dl: Int) -> MoveDropResolution.Decision {
        let row = MoveDropResolution.finalRow(grabbedDisplayLane: grabbedDisplayLane, dl: dl)

        // The open groups whose band holds the row — nothing else matters to the resolution.
        var openGroups: [MoveDropResolution.OpenGroup] = []
        for e in laneEntries where e.item.showsChildrenInline {
            let span = e.item.childLaneCount
            let cl = row - e.displayLane - 1
            guard cl >= 0 && cl < span else { continue }
            var kids: [MoveDropResolution.Lane] = []
            if case .group(let children, _) = e.item.kind {
                kids = children.map { MoveDropResolution.Lane(lane: $0.lane, span: $0.expandedSpan) }
            }
            openGroups.append(MoveDropResolution.OpenGroup(
                id: e.item.id, displayLane: e.displayLane, childLaneCount: span,
                isMoved: ids.contains { isSelfOrDescendant(e.item.id, of: $0) },
                children: kids))
        }
        return MoveDropResolution.resolve(
            row: row,
            sourceGroupID: sourceGroupID,
            // An ⌥ copy from the ROOT lands on the root only (it always did); from inside a group
            // it may enter another group.
            allowsGroupTarget: !isAltCopy || sourceGroupID != nil,
            openGroups: openGroups,
            rootSiblings: items.map { MoveDropResolution.Lane(lane: $0.lane, span: $0.expandedSpan) })
    }
}
