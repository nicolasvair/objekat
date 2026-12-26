import Foundation

// MARK: - "Infinite" bus (an aux / group with no start/end)
//
// An aux or a group can be marked "infinite": it loses its start/end window and spans the WHOLE
// project, becoming a "normal" processing bus (e.g. a reverb active from beginning to end, or a
// permanent group submix). Reserved for the TOP LEVEL (a bus that runs the length of the
// timeline) and to ONE PER LANE — two infinites on the same row is impossible.

extension EditViewModel {

    /// True if there is ALREADY an infinite bus on this top-level lane (`excluding` aside).
    func laneHasInfiniteBus(lane: Int, excluding id: UUID? = nil) -> Bool {
        items.contains { $0.lane == lane && $0.id != id && $0.isInfiniteBus }
    }

    /// True if infinite can be turned on for `id`: a top-level aux/group. A neighbour already infinite
    /// is no longer an obstacle — the new bus gets a row of its own (see `moveInfiniteBusToOwnLane`).
    func canMakeInfinite(_ id: UUID) -> Bool {
        guard let obj = find(id: id), obj.canBeInfinite,
              items.contains(where: { $0.id == id }) else { return false }   // top level only
        return true
    }

    /// Turns infinite on / off for a top-level aux or group.
    func setObjectInfinite(id: UUID, on: Bool) {
        guard let obj = find(id: id), obj.canBeInfinite else { return }
        // An infinite is a top-level bus (it runs the length of the timeline): no infinite on a
        // child of a group.
        guard items.contains(where: { $0.id == id }) else {
            refuse(L("infinite.error.info"))
            return
        }
        guard obj.isInfinite != on else { return }
        pushUndo()
        update(id: id) {
            // The curves' zero moves with the flag (@see SoundObject.automationOrigin): from the start
            // to the timeline's zero, or back. The points travel by as much the other way, so every
            // one of them stays at the instant where it was drawn AND heard.
            let before = $0.automationOrigin
            $0.isInfinite = on
            $0.automation = $0.automation.shiftedInTime(by: before - $0.automationOrigin)
            // An infinite no longer has a window (nothing to overrun): the loop no longer means anything
            // (@see SoundObject.canLoop, [[loop-item-plan]]).
            if on { $0.loopEnabled = false }
        }
        if let o = find(id: id), !o.automation.isEmpty { pushAutomation(o) }
        // An infinite bus takes up the full width of its row: it would cover whatever was already
        // there. So it is given ITS row, inserted just below (the bus stays where the eye expects
        // it, its former neighbours keep theirs). Nothing to do if it was already alone there.
        if on { moveInfiniteBusToOwnLane(id: id) }
        // Applied to the engine: aux and group alike open/close their gate window
        // (infinite ↔ real start/end). For a group it is the folder's ObjWindowFade gate:
        // without this push, the inside of a group turned infinite stayed cut at the old bounds.
        if let updated = find(id: id) {
            if updated.isAux { syncAuxWindow(updated) } else { syncGroupWindow(updated) }
        }
        isDirty = true
    }

    /// True when infinite makes sense for ALL of `ids`: top-level auxes and groups only — no clip, no
    /// consolidated instance, no child of a group among them. The stage of an open consolidated object is a group for the time of the edit only: left out.
    func canToggleInfinite(_ ids: Set<UUID>) -> Bool {
        !ids.isEmpty && ids.allSatisfy { canMakeInfinite($0) && !isSessionScaffold($0) }
    }

    /// Turns infinite on / off for several objects in ONE undo point. Nothing happens
    /// when one of them cannot (@see canToggleInfinite) or when they all are already as asked.
    func setObjectsInfinite(ids: Set<UUID>, on: Bool) {
        guard canToggleInfinite(ids) else { return }
        let targets = items.filter { ids.contains($0.id) && $0.isInfinite != on }
            .sorted { ($0.lane, $0.startTime) < ($1.lane, $1.startTime) }.map(\.id)
        guard !targets.isEmpty else { return }
        singleUndoStep {
            syncingMovedRows { for id in targets { setObjectInfinite(id: id, on: on) } }
        }
    }

    /// Runs `body`, then tells the engine about every top-level object whose row it changed: the lane only
    /// reaches the engine through `syncPosition` (@see moveInfiniteBlock).
    private func syncingMovedRows(_ body: () -> Void) {
        let before = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.lane) })
        body()
        for o in items { if let row = before[o.id], row != o.lane { syncPosition(o) } }
    }

    /// Moves an infinite bus onto an EMPTY row, inserted just under its current one: every
    /// top-level object on the following rows moves down a notch. A no-op if it is already alone on
    /// its own. No undo of its own: called inside `setObjectInfinite`'s transaction.
    func moveInfiniteBusToOwnLane(id: UUID) {
        guard let obj = find(id: id), items.contains(where: { $0.id == id }) else { return }
        let lane = obj.lane
        guard items.contains(where: { $0.id != id && $0.lane == lane }) else { return }
        batchItemsMutation {
            for other in items where other.id != id && other.lane > lane {
                update(id: other.id) { $0.lane += 1 }
            }
            update(id: id) { $0.lane = lane + 1 }
        }
    }

    /// What a row would answer to an infinite bus set down on it: the row itself, plus the bus it
    /// would trade places with. `nil` = refused, and asking costs nothing — the hand's preview
    /// reads it on every frame so the refusal is SEEN before the hand lets go.
    ///
    /// A bus is a BAND and not a block: it takes the whole width of its row, so "which row" is the
    /// only question its move asks, and a row that already holds matter has no room left for it.
    /// Three cases, and the middle one is what makes the gesture worth having:
    ///
    ///  • an EMPTY row → it simply goes there;
    ///  • a row holding ONE other infinite bus and nothing else → the two SWAP. Reordering a
    ///    stack of buses is what one reaches for this gesture to do, and without the swap it
    ///    would need a free row to shuffle through — two full-width bands trading rows is exact,
    ///    reversible, and leaves every other object where it was;
    ///  • anything else (a clip, a group, several objects) → REFUSED. The bus would cover them
    ///    whole, which is the very thing `moveInfiniteBusToOwnLane` exists to avoid at creation.
    ///
    /// The row it already sits on is refused too: there is nothing to do there, and saying so here
    /// is what keeps an empty undo point off the stack at the end of a gesture that went nowhere.
    func infiniteBusLanding(id: UUID, toLane target: Int) -> (lane: Int, swaps: UUID?)? {
        guard let bus = find(id: id), bus.isInfiniteBus,
              items.contains(where: { $0.id == id }) else { return nil }
        let lane = max(0, target)
        guard let landing = infiniteBlockLanding(ids: [id], by: lane - bus.lane) else { return nil }
        return (lane, landing.displaced.keys.first)
    }

    // MARK: - Several at once (19 December 2026)

    /// What an infinite bus held by the hand carries with it: every TOP-LEVEL object selected — the
    /// other infinite buses and the finite objects alike, all of them going up or down by the same
    /// number of rows, never in time. A selected child of a group stays in its group; the stage of an
    /// open consolidated object stays where it is.
    func infiniteBlockIDs(grabbed id: UUID) -> Set<UUID> {
        let picked = effectiveSelectedIDs.union([id])
        return Set(items.map(\.id).filter { picked.contains($0) && !isSessionScaffold($0) })
    }

    /// The rows a block would land on, `delta` base rows further: the single bus's rule
    /// (@see infiniteBusLanding), read over the whole block. `nil` = refused WHOLE.
    ///
    ///  • an infinite bus of the block never lands on a row that holds finite matter staying there;
    ///  • the infinite buses standing where the block arrives take the rows it leaves, in order (the
    ///    swap, for any number of them) — refused when it leaves too few free ones;
    ///  • a finite object of the block lands as any drop does: it overwrites. Not the stage of an open
    ///    consolidated object, though.
    func infiniteBlockLanding(ids: Set<UUID>, by delta: Int) -> (lanes: [UUID: Int], displaced: [UUID: Int])? {
        let block = items.filter { ids.contains($0.id) }
        guard delta != 0, let top = block.map(\.lane).min(), top + delta >= 0 else { return nil }
        let rest = items.filter { !ids.contains($0.id) }
        let finiteRows = Set(rest.filter { !$0.isInfiniteBus }.map(\.lane))
        let targets = Set(block.map { $0.lane + delta })
        for o in block {
            if o.isInfiniteBus {
                if finiteRows.contains(o.lane + delta) { return nil }
            } else if rest.contains(where: {
                isSessionScaffold($0.id) && $0.lane == o.lane + delta
                    && $0.startTime < o.startTime + o.duration && $0.startTime + $0.duration > o.startTime
            }) { return nil }
        }
        let pushed = rest.filter { $0.isInfiniteBus && targets.contains($0.lane) }.sorted { $0.lane < $1.lane }
        let free = Set(block.map(\.lane)).subtracting(targets).subtracting(rest.map(\.lane)).sorted()
        guard pushed.count <= free.count else { return nil }
        return (Dictionary(uniqueKeysWithValues: block.map { ($0.id, $0.lane + delta) }),
                Dictionary(uniqueKeysWithValues: zip(pushed.map(\.id), free)))
    }

    /// The base rows a travel of `dl` DISPLAY rows means for the block held by `id` (the row under the
    /// hand decides), stopped where its highest object reaches row 0 — and the display travel that is
    /// left once stopped, which is what the preview draws.
    func infiniteBlockTravel(grabbed id: UUID, ids: Set<UUID>, dl: Int) -> (display: Int, base: Int) {
        guard let bus = find(id: id) else { return (0, 0) }
        let block = items.filter { ids.contains($0.id) }
        let topRow = block.map { displayLane(forBase: $0.lane, inParent: nil) ?? $0.lane }.min() ?? 0
        let display = max(dl, -topRow)
        let own = displayLane(forBase: bus.lane, inParent: nil) ?? bus.lane
        let base = baseLaneForDisplay(own + display) - bus.lane
        return (display, max(base, -(block.map(\.lane).min() ?? 0)))
    }

    /// Moves the block `delta` base rows, by the rule above; false = refused, nothing touched. The free
    /// comments of the TIMELINE among the selected ones (`notes`) go with it. No undo of its own.
    @discardableResult
    func moveInfiniteBlock(ids: Set<UUID>, by delta: Int, notes: Set<UUID> = []) -> Bool {
        guard let landing = infiniteBlockLanding(ids: ids, by: delta) else { return false }
        let finite = Set(landing.lanes.keys.filter { find(id: $0)?.isInfiniteBus != true })
        // The crossfades follow the objects that carry them, as in any move (@see commitMoveDrop).
        withCrossfadeRefit(around: finite) {
            batchItemsMutation {
                for (id, lane) in landing.displaced { updateLane(id: id, lane: lane) }
                for (id, lane) in landing.lanes { updateLane(id: id, lane: lane) }
            }
            // The lane only reaches the engine through `syncPosition` — a bus whose row had moved in
            // the model alone would still be fed by its old carrying track.
            for id in Array(landing.displaced.keys) + Array(landing.lanes.keys) {
                if let obj = find(id: id) { syncPosition(obj) }
            }
        }
        for id in finite { resolveOverlaps(for: id) }
        let carried = comments.filter { notes.contains($0.id) }
        if !carried.isEmpty {
            applyCommentCarry(carried.map { (note: $0, parent: nil, lane: max(0, $0.lane + delta)) },
                              dt: 0, copying: false)
        }
        isDirty = true
        return true
    }

    // MARK: - ⌥: the copy of what an infinite bus carries

    /// True if a copy of the block can be laid `delta` base rows further. A copy never refuses an occupied
    /// row (an infinite copy gets a row of its own, @see settleCopiedRows); only the stage of an open
    /// consolidated object does, which is neither overwritten nor copied.
    func canCopyInfiniteBlock(ids: Set<UUID>, by delta: Int) -> Bool {
        let block = items.filter { ids.contains($0.id) }
        guard delta != 0, let top = block.map(\.lane).min(), top + delta >= 0,
              !block.contains(where: { isSessionScaffold($0.id) }) else { return false }
        return !block.contains { o in
            !o.isInfiniteBus && items.contains {
                isSessionScaffold($0.id) && $0.lane == o.lane + delta
                    && $0.startTime < o.startTime + o.duration && $0.startTime + $0.duration > o.startTime
            }
        }
    }

    /// Lays a COPY of the block `delta` base rows further, never in time: the originals stay, the copies
    /// are what is selected. False = refused, nothing touched. No undo of its own.
    @discardableResult
    func copyInfiniteBlock(ids: Set<UUID>, by delta: Int, notes: Set<UUID> = []) -> Bool {
        guard canCopyInfiniteBlock(ids: ids, by: delta) else { return false }
        let carried = comments.filter { notes.contains($0.id) }
        // The copies first, then the laying: the sends between them are rewired onto the copies (as paste).
        var idMap: [UUID: UUID] = [:]
        let raw = items.filter { ids.contains($0.id) }.map { o -> SoundObject in
            var copy = makeCopy(folded(o), startTime: o.startTime, lane: o.lane + delta, idMap: &idMap)
            if case .group(let children, _) = copy.kind {   // folded, as every ⌥ copy (@see makeAltCopy)
                copy.kind = .group(children: children, isExpanded: false)
            }
            return copy
        }
        let copies = raw.map { Self.remappingSends($0, using: idMap) }
        batchItemsMutation { for copy in copies { add(copy) } }
        resyncAllSends()
        settleCopiedRows(copies.map(\.id))
        for copy in copies { resolveOverlaps(for: copy.id) }
        let laid = carried.isEmpty ? [] : applyCommentCarry(
            carried.map { (note: $0, parent: nil, lane: max(0, $0.lane + delta)) }, dt: 0, copying: true)
        selectLaid(objects: Set(copies.map(\.id)), comments: laid)
        isDirty = true
        return true
    }

    /// The rows of freshly laid copies: an infinite copy landing on an occupied row gets its own just below
    /// (@see sanitizeInfiniteConflicts), and an infinite bus met by a finite copy gets its own likewise
    /// (@see giveInfiniteBusesOwnRow). No undo of its own.
    func settleCopiedRows(_ ids: [UUID]) {
        let placed = items.filter { ids.contains($0.id) }.sorted { $0.lane < $1.lane }
        syncingMovedRows {
            sanitizeInfiniteConflicts(newlyPlaced: placed.filter(\.isInfiniteBus).map(\.id))
        }
        giveInfiniteBusesOwnRow(metBy: Set(placed.filter { !$0.isInfiniteBus }.map(\.id)))
    }

    /// Moves an infinite bus onto another TOP-LEVEL row, by the rule above. Returns the row it
    /// ended on, or `nil` when the move is refused — the caller has then changed nothing at all.
    ///
    /// No undo of its own: the caller owns the transaction (the drag pushes one point for the
    /// gesture, the API command pushes it on the bus).
    @discardableResult
    func moveInfiniteBus(id: UUID, toLane target: Int) -> Int? {
        guard let bus = find(id: id),
              let landing = infiniteBusLanding(id: id, toLane: target),
              moveInfiniteBlock(ids: [id], by: landing.lane - bus.lane) else { return nil }
        return landing.lane
    }

    /// After a move that changed rows: every infinite bus now sharing its row with one of `ids` — or
    /// being one of them and landed on others — gets a row of its own just below, as after a paste
    /// (@see sanitizeInfiniteConflicts). No undo of its own.
    func giveInfiniteBusesOwnRow(metBy ids: Set<UUID>) {
        let rows = Set(items.filter { ids.contains($0.id) }.map(\.lane))
        let buses = items.filter { $0.isInfiniteBus && rows.contains($0.lane) }.map(\.id)
        guard !buses.isEmpty else { return }
        let before = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.lane) })
        for id in buses { moveInfiniteBusToOwnLane(id: id) }
        // The lane only reaches the engine through `syncPosition` (@see moveInfiniteBlock).
        for o in items where before[o.id] != o.lane { syncPosition(o) }
    }

    /// The starts of `anchors` a horizontal travel acts on: an infinite bus has none.
    func timedStarts(_ anchors: [UUID: (start: Double, lane: Int)]) -> [UUID: Double] {
        anchors.filter { find(id: $0.key)?.isInfiniteBus != true }.mapValues(\.start)
    }

    /// The box of the synoptic (I-GRP-07, the only door). Over a selection that can all be infinite, it answers for
    /// the whole of it: a mixed one becomes all infinite (I-GRP-09).
    func toggleObjectInfinite(id: UUID) {
        guard let obj = find(id: id) else { return }
        if selectedIDs.count > 1, selectedIDs.contains(id), canToggleInfinite(selectedIDs) {
            setObjectsInfinite(ids: selectedIDs, on: !selectedIDs.allSatisfy { find(id: $0)?.isInfinite == true })
            return
        }
        setObjectInfinite(id: id, on: !obj.isInfinite)
    }

    /// After a paste / a duplication: gives ITS row to every freshly placed infinite bus that
    /// lands on an already occupied row — an infinite bus covers the full width, two on the same
    /// row would overlap. It keeps its infinite (before, it lost it and went back to being a
    /// bounded aux/group). To be called in the same transaction as the placement (no undo of its own).
    /// Returns the buses that were moved.
    @discardableResult
    func sanitizeInfiniteConflicts(newlyPlaced ids: [UUID]) -> [UUID] {
        var moved: [UUID] = []
        for id in ids {
            guard let obj = find(id: id), obj.isInfiniteBus,
                  items.contains(where: { $0.id == id }) else { continue }
            if items.contains(where: { $0.lane == obj.lane && $0.id != id }) {
                moveInfiniteBusToOwnLane(id: id)
                moved.append(id)
            }
        }
        return moved
    }
}
