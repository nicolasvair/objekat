import AppKit
import Foundation

extension EditViewModel {

    // MARK: - Internal engine sync

    /// Pushes the group's window to the engine (the [start,end] bounds + fades) onto the
    /// window+fade plugin at the end of the folder's chain. Restores the non-destructive windowing of
    /// the old ContainerClip + the bus fade (post-returns). To be called at creation, at
    /// move/resize (through syncPosition) and at a change of fade.
    /// A group marked INFINITE ignores its bounds: a [0, ∞) window with no fades — its inside
    /// is open onto the whole timeline (like an infinite aux, see `syncAuxWindow`). Without this the
    /// folder's gate went on cutting the children at the group's old bounds.
    ///
    /// A group a DIRECT SOLO goes through is pushed the same open window for as long as the solo
    /// lasts, so the soloed child is heard even where it hangs past the group's edge — the model's
    /// window is left alone, only the engine's is lifted (@see soloOpensWindow and the header of
    /// EditViewModel+Audibility). Read HERE, at the one door, so that a move, a crop or a fade made
    /// during the solo does not close it again behind the hand's back.
    func syncGroupWindow(_ group: SoundObject) {
        guard case .group = group.kind else { return }
        if group.isInfinite || soloOpensWindow(of: group) {
            // No window = nothing to overrun: the loop means nothing here, even if the
            // model still carried it (@see setObjectInfinite, which turns it off along the way).
            // A solo never opens a LOOPING group (`soloOpensWindow` refuses it), so dropping the
            // loop here never silences a repeat the solo was meant to let through.
            engine?.updateGroupWindow(group.id.uuidString,
                                      start: 0, end: Self.infiniteWindowEnd,
                                      fadeIn: 0, fadeOut: 0, loopEnabled: false,
                                      loopStart: 0, loopEnd: 0)
        } else {
            // IN/OUT bounds converted into ABSOLUTE EDIT seconds (+ startTime): the model carries
            // them LOCALLY (0 = the start of the group), but a group's container has its own
            // start as its offset — local time = EDIT time, and its children live there at their
            // absolute position. Giving the range in local terms therefore pointed at a region of the timeline where
            // there is nothing (the group fell entirely silent as soon as it did not start at 0).
            // @see SoundObject.loopRangeStart, refreshContainerSpanForKey:, [[loop-item-plan]]
            engine?.updateGroupWindow(group.id.uuidString,
                                      start: group.startTime,
                                      end: group.startTime + group.duration,
                                      fadeIn: group.fadeIn,
                                      fadeOut: group.fadeOut, loopEnabled: group.loopEnabled,
                                      loopStart: group.startTime + (group.loopRangeStart ?? 0),
                                      loopEnd: group.startTime + (group.loopRangeEnd ?? group.duration))
        }
    }

    /// Rebuilds a group in the engine on the folder model: a submix FolderTrack,
    /// its child clips moved into it (each on its own track, at an absolute position), its sub-groups
    /// = nested folders. `absoluteParentStart` is no longer used (absolute positions);
    /// kept for the callers' compatibility.
    func syncAddGroup(_ group: SoundObject,
                      children: [SoundObject],
                      parentGroupID: String?,
                      absoluteParentStart: Double) {
        guard let engine else { return }

        // The group is a ContainerClip laid on the track of ITS lane (the parent's when it
        // is nested: it will be moved into the parent container just afterwards anyway).
        engine.createGroupFolder(group.id.uuidString, lane: group.lane)
        // The bus fader (gain/pan) = an ObjGainPlugin on the folder.
        engine.updateVolume(engineVolume(for: group), pan: group.pan,
                            forID: group.id.uuidString)
        // The group's window (bounds) + fades = the window+fade plugin at the end of the folder's chain.
        syncGroupWindow(group)

        // Children: each object is born on a track of the pool at its absolute position, then is
        // moved into the container; a sub-group = a nested container (recursion).
        for child in children {
            switch child.kind {
            case .clip where child.isPicture:
                continue   // a picture has no engine object (@see engineAddClip)
            case .clip:
                // the GROUP's lane: the clip is born on a track that already exists, before being
                // moved into the container (its model lane is relative to the group).
                engineAddClip(child, lane: group.lane)
                engine.assignObject(child.id.uuidString, toGroupFolder: group.id.uuidString)
                syncSends(child)
            case .midiClip:
                // the GROUP's lane, like a clip: the MIDI object is born on a track that already
                // exists, before being moved into the container.
                engineAddMidiClip(child, lane: group.lane)
                engine.assignObject(child.id.uuidString, toGroupFolder: group.id.uuidString)
                syncSends(child)
            case .aux:
                // the GROUP's lane, as for a clip: the aux only passes through an
                // existing track before assignObject moves it into the container.
                engineAddAux(child, lane: group.lane)
                engine.assignObject(child.id.uuidString, toGroupFolder: group.id.uuidString)
            case .group(let grandchildren, _):
                syncAddGroup(child, children: grandchildren,
                             parentGroupID: group.id.uuidString,
                             absoluteParentStart: group.startTime)
            }
        }

        // The routing of the folder ITSELF: into the parent folder (nesting) or into its stem.
        // Done AFTER the children are added → the children follow the folder as it moves.
        if let parentID = parentGroupID {
            engine.assignObject(group.id.uuidString, toGroupFolder: parentID)
        } else if let sid = group.stemID {
            engine.assignObjects([group.id.uuidString], toStemID: sid.uuidString)
        }

        // The group's INSTRUMENT first (slot 0 of the container's chain), then the FX behind it. A group
        // with no child has no graph node: the instrument is still instantiated, ready for its editor.
        if !group.instruments.isEmpty { scheduleChainCompile(.instrument(group)) }
        if group.needsChainCompile { scheduleChainCompile(.plugins(group)) }
        // The sends of the group ITSELF (a group can send towards an aux). Idempotent; if
        // the target aux does not exist yet (a full rebuild), the bridge sync skips it and
        // resyncAllSends rewires at the end of the load/undo.
        syncSends(group)

        // A second pass over the children: a sender listed BEFORE the aux it aims at may have been
        // skipped on the first round. Idempotent.
        for child in children where !child.sends.isEmpty { syncSends(child) }
    }

    func allDescendantEngineIDs(of children: [SoundObject]) -> [String] {
        var ids: [String] = []
        for child in children {
            ids.append(child.id.uuidString)
            if case .group(let grandchildren, _) = child.kind {
                ids.append(contentsOf: allDescendantEngineIDs(of: grandchildren))
            }
        }
        return ids
    }

    /// The IMMEDIATE parent group of an object, at any depth of
    /// nesting (nil if the object is top-level). The parent's startTime
    /// returned is absolute (the model's convention).
    ///
    /// A walk of the tree, O(N) — until the same `items` has been asked a few times in a row; from
    /// then on `parentIDMap()` answers in O(1) until the next change (the threshold is `find`'s: a
    /// loop of `update` + `parentGroup` would otherwise rebuild the map per iteration for a single
    /// read). The inspector's multiple selection asks for 2 parents per (sender, aux) pair.
    func parentGroup(for childID: UUID) -> SoundObject? {
        if parentIDCache == nil {
            parentLookupsSinceMutation += 1
            if parentLookupsSinceMutation <= 8 { return referenceParentGroup(for: childID) }
        }
        guard let parentID = parentIDMap()[childID] else { return nil }
        return find(id: parentID)
    }

    /// The tree walk — what `parentGroup(for:)` was before the map, kept as what the threshold
    /// falls back on and as the DEBUG oracle (@see `debug.selection_send_scope`).
    func referenceParentGroup(for childID: UUID) -> SoundObject? {
        func search(in arr: [SoundObject]) -> SoundObject? {
            for item in arr {
                guard case .group(let children, _) = item.kind else { continue }
                if children.contains(where: { $0.id == childID }) { return item }
                if let found = search(in: children) { return found }
            }
            return nil
        }
        return search(in: items)
    }

    /// True if `nodeID` is `ancestorID` itself or one of its descendants.
    func isSelfOrDescendant(_ nodeID: UUID, of ancestorID: UUID) -> Bool {
        if nodeID == ancestorID { return true }
        var p = parentGroup(for: nodeID)
        while let g = p {
            if g.id == ancestorID { return true }
            p = parentGroup(for: g.id)
        }
        return false
    }

    // MARK: - Adding a child (model + engine)

    func addChild(_ child: SoundObject, toGroupID requestedGroupID: UUID) {
        // Whatever is added to the stage of an open consolidated object goes into its content (E7).
        // A content that is a lone clip is first enveloped in a neutral group, which then receives it.
        var toGroupID = sessionDropTarget(requestedGroupID)
        if let wrapper = wrapSessionContentInGroup(stageID: requestedGroupID) { toGroupID = wrapper }
        addChild(child, toResolvedGroupID: toGroupID)
    }

    /// `addChild` once the target is settled (no session redirection). Never touches the model, the
    /// engine nor the undo stack when the target is not a group: a clip does not hold children, and
    /// the engine calls below would otherwise create objects the model does not have.
    func addChild(_ child: SoundObject, toResolvedGroupID toGroupID: UUID) {
        guard let group = find(id: toGroupID), case .group = group.kind else { return }
        var child = child
        child.stemID = group.stemID
        // …and its WHOLE sub-tree: a descendant has no bus of its own, it follows the root
        // group. Without the recursion, an incoming sub-group kept the bus it came from
        // in its own children — invisible until you read the scope of a send,
        // which is read from the stemID. @see assignStem
        if case .group(let grandchildren, let isExpanded) = child.kind {
            child.kind = .group(children: Self.propagatingStemID(group.stemID, in: grandchildren),
                                isExpanded: isExpanded)
        }
        update(id: toGroupID) { obj in
            guard case .group(let children, let isExpanded) = obj.kind else { return }
            obj.kind = .group(children: children + [child], isExpanded: isExpanded)
        }
        switch child.kind {
        case .clip where child.isPicture:
            break   // a picture has no engine object (@see engineAddClip)
        case .clip:
            engineAddClip(child)   // the clip is absolute on its track
            engine?.assignObject(child.id.uuidString, toGroupFolder: toGroupID.uuidString)
            syncSends(child)
        case .midiClip:
            engineAddMidiClip(child)
            engine?.assignObject(child.id.uuidString, toGroupFolder: toGroupID.uuidString)
            syncSends(child)
        case .aux:
            engineAddAux(child)
            engine?.assignObject(child.id.uuidString, toGroupFolder: toGroupID.uuidString)
        case .group(let grandchildren, _):
            // A child group: a nested folder + a recursive sync of the descendants.
            syncAddGroup(child, children: grandchildren,
                         parentGroupID: toGroupID.uuidString,
                         absoluteParentStart: group.startTime)
        }
        // The carrying plugins have just been born (and the sends just wired): the sub-tree's curves
        // are to be pushed again, as `syncAdd` does for a top-level object.
        pushAutomationTree(child)
        // And the fades' SHAPES, which travel beside them and for the same reason: the window
        // plugin is reborn with the object, straight, and only the model knows it was bent.
        // Without this, a group split inside another lost the shape of the edges the cut left
        // alone (@see pushFadeCurveTree, and `syncAdd` which does the same at the top level).
        pushFadeCurveTree(child)
        isDirty = true
    }

    // MARK: - Creating a group

    /// The open group whose band of sub-lanes contains ALL the target display lanes
    /// (the innermost one when nested); nil if the selection overruns to the root.
    /// This is the time selection's "where am I", the same rule as `placeClip`.
    func containerGroupEntry(forDisplayLanes lanes: Set<Int>) -> LaneEntry? {
        guard !lanes.isEmpty else { return nil }
        return laneEntries
            .filter { e in
                guard e.item.showsChildrenInline else { return false }
                let lo = e.displayLane + 1
                let hi = e.displayLane + e.item.childLaneCount
                return lanes.allSatisfy { $0 >= lo && $0 <= hi }
            }
            .max(by: { $0.displayLane < $1.displayLane })
    }

    func createGroupFromTimeSelection(_ sel: TimeSelection) {
        let t1 = sel.timeRange.lowerBound
        let t2 = sel.timeRange.upperBound
        guard t2 > t1 else { return }

        // A selection entirely INSIDE an open group → the new group is born inside it, as
        // the aux and the MIDI clip already are through `placeClip`. Without this, encapsulating a selection taken
        // inside a group manufactured a top-level group (empty, since the target objects
        // are children) laid alongside — you left the group without having asked to.
        if let container = containerGroupEntry(forDisplayLanes: sel.lanes) {
            // Never a second child for the stage of an open consolidated object (E7).
            if refusedBySession(.regroup, ids: [container.item.id].filter { sessionStageIDs.contains($0) }) { return }
            createGroupFromTimeSelection(sel, inGroupEntry: container)
            return
        }

        // sel.lanes = display lanes. The TOP-LEVEL objects (audio clips, MIDI clips,
        // auxes AND groups) whose display lane is in the selection are grouped: an open group
        // shifts the display lanes of the items below it, so comparing obj.lane (a base
        // lane) to sel.lanes would be wrong. An object overlapping a bound is split first
        // (audio, MIDI note-aware, aux, a group cut like the scissors cut it — a LOOPING one
        // gives another porthole onto its pattern, @see loopedGroupRightHalf); only the part entirely inside the selection comes in.
        // Groups used to be left out: a zone laid over groups only gave an EMPTY group, born on top
        // of them (bug "group écrase objets", 2026-12-15).
        func topLevelClipIDsInSelection() -> [UUID] {
            laneEntries.compactMap { e in
                guard e.parentID == nil,
                      e.item.isClip || e.item.isMIDI || e.item.isAux || e.item.isGroup,
                      sel.lanes.contains(e.displayLane) else { return nil }
                return e.item.id
            }
        }

        // The group's bus: asked for BEFORE the first split, so that "Cancel" does not leave
        // already cut objects behind it. The halves coming out of the splits carry the bus of
        // the object they came from — questioning the original objects comes to the same thing.
        let candidates = topLevelClipIDsInSelection().compactMap { find(id: $0) }
            .filter { $0.startTime < t2 && $0.startTime + $0.duration > t1 }
        // The stage of an open consolidated object is never cut nor regrouped (E7).
        if refusedBySession(.regroup, ids: Set(candidates.map(\.id))) { return }
        // An EMPTY group stays a wanted gesture (a container laid on a free zone), but never on top
        // of something: when the zone takes nothing (all it touches is an infinite bus, which has no
        // edge to cut at), a group that would cover it is refused, and says so, before anything moves.
        if !candidates.contains(where: { !$0.isInfiniteBus }),
           emptyGroupWouldOverlap(lane: baseLaneForDisplay(sel.lanes.min() ?? 0), lo: t1, hi: t2, among: items) {
            refuse(L("refusal.emptyGroup.wouldCover"))
            return
        }
        guard case .stem(let groupStem) = stemForNewGroup(from: candidates) else { return }

        pushUndo()

        // The comments of the zone come in like the objects (split at the bounds too) — read now, on the
        // display as it stands, before the objects leave their rows.
        let notes = splitCommentsForGroup(lo: t1, hi: t2, lanes: sel.lanes, frame: nil)

        // Splitting the clips crossing the bounds. The list is recomputed after each pass:
        // _splitInternal creates a new top-level item on the same lane.
        for id in topLevelClipIDsInSelection() {
            guard let c = find(id: id), !c.isInfiniteBus,   // no edge to split at (@see `cut`)
                  c.startTime < t1, c.startTime + c.duration > t1 else { continue }
            _ = _splitInternal(id: id, atTime: t1)
        }
        for id in topLevelClipIDsInSelection() {
            guard let c = find(id: id), !c.isInfiniteBus,   // no edge to split at (@see `cut`)
                  c.startTime < t2, c.startTime + c.duration > t2 else { continue }
            _ = _splitInternal(id: id, atTime: t2)
        }

        let inside: [SoundObject] = topLevelClipIDsInSelection().compactMap { id in
            guard let c = find(id: id),
                  c.startTime >= t1, c.startTime + c.duration <= t2 else { return nil }
            return c
        }

        // The group's lane = the base lane of the top of the selection; baseLaneForDisplay handles the
        // shift of open groups for the (rare) case of a selection with no clip.
        let minChildLane = inside.map(\.lane).min() ?? baseLaneForDisplay(sel.lanes.min() ?? 0)
        // Captures the plugin state BEFORE the engine removal further down (otherwise syncAddGroup
        // recreates them at their default values). See copiedPlugins / withCapturedPluginStates.
        // Their lanes inside the group: the RANK among the lanes taken in (no holes left, @see LaneCompaction).
        let laneRank = LaneCompaction.ranks(of: inside.map(\.lane))
        let children: [SoundObject] = Self.propagatingStemID(groupStem, in: inside.map { clip in
            var c = withCapturedPluginStates(clip); c.lane = laneRank[clip.lane] ?? 0; return c
        })

        let insideIDs = Set(inside.map(\.id))
        // `removeFromEngine`, not `removeSoundObject`: a group taken in leaves with its DESCENDANTS.
        // Removing its container alone kept them in the engine's maps, dead, and the `syncAdd` below
        // ran into them — a crash as soon as a cut group held another group (18 December 2026).
        for member in inside { removeFromEngine(member) }
        items.removeAll { insideIDs.contains($0.id) }
        selectedIDs.subtract(insideIDs)

        let group = SoundObject(
            startTime: t1, duration: t2 - t1,
            lane: minChildLane,
            stemID: groupStem,
            kind: .group(children: children, isExpanded: false)
        )
        items.append(group)
        syncAdd(group)
        // The group's bus may have changed the scope of a send. @see canRouteSend
        resyncAllSends()
        if !notes.isEmpty { adoptComments(notes, intoGroup: group.id, memberLanes: Set(inside.map(\.lane))) }
        selectedIDs = [group.id]
        timeSelection = nil
        isDirty = true
    }

    /// The same gesture as `createGroupFromTimeSelection`, but the selection is taken INSIDE an open
    /// group: its direct children are encapsulated (not the top-level objects, which are not
    /// in this group) and the resulting sub-group stays inside the parent.
    private func createGroupFromTimeSelection(_ sel: TimeSelection, inGroupEntry container: LaneEntry) {
        let t1       = sel.timeRange.lowerBound
        let t2       = sel.timeRange.upperBound
        let parentID = container.item.id

        // The DIRECT children of the group whose display lane is in the selection. Re-read on each pass:
        // a split inserts a new child on the same lane (see `_splitInternal`, case 2). Sub-groups
        // are excluded, as at the top level.
        func childIDsInSelection() -> [UUID] {
            laneEntries.compactMap { e in
                guard e.parentID == parentID,
                      e.item.isClip || e.item.isMIDI || e.item.isAux || e.item.isGroup,
                      sel.lanes.contains(e.displayLane) else { return nil }
                return e.item.id
            }
        }

        // The top level's refusal of an empty group that would cover something (@see there).
        let fallbackLane = max(0, (sel.lanes.min() ?? 0) - (container.displayLane + 1))
        let touched = childIDsInSelection().compactMap { find(id: $0) }
            .filter { $0.startTime < t2 && $0.startTime + $0.duration > t1 && !$0.isInfiniteBus }
        if touched.isEmpty, case .group(let siblings, _) = container.item.kind,
           emptyGroupWouldOverlap(lane: fallbackLane, lo: t1, hi: t2, among: siblings) {
            refuse(L("refusal.emptyGroup.wouldCover"))
            return
        }

        pushUndo()

        // The comments the parent carries on the zone's rows come in like its children (@see the top level).
        let notes = splitCommentsForGroup(lo: t1, hi: t2, lanes: sel.lanes, frame: parentID)

        for id in childIDsInSelection() {
            guard let c = find(id: id), !c.isInfiniteBus,   // no edge to split at (@see `cut`)
                  c.startTime < t1, c.startTime + c.duration > t1 else { continue }
            _ = _splitInternal(id: id, atTime: t1)
        }
        for id in childIDsInSelection() {
            guard let c = find(id: id), !c.isInfiniteBus,   // no edge to split at (@see `cut`)
                  c.startTime < t2, c.startTime + c.duration > t2 else { continue }
            _ = _splitInternal(id: id, atTime: t2)
        }

        let insideIDs = Set(childIDsInSelection().filter { id in
            guard let c = find(id: id) else { return false }
            return c.startTime >= t1 && c.startTime + c.duration <= t2
        })

        // A selection with no child at all: the sub-group is born all the same (empty), on the top lane of
        // the selection brought back into the parent's coordinates — the same stance as at the top level,
        // (the refusal when it would cover something is decided before the undo point, above).
        let memberLanes = Set(insideIDs.compactMap { find(id: $0)?.lane })
        guard let newID = makeSubgroup(from: insideIDs, in: parentID,
                                       bounds: t1...t2, fallbackLane: fallbackLane) else { return }
        if !notes.isEmpty { adoptComments(notes, intoGroup: newID, memberLanes: memberLanes) }
        selectedIDs   = [newID]
        timeSelection = nil
        isDirty       = true
    }

    /// True if an empty group laid on `lane` over `[lo, hi]` would overlap one of `siblings` — an
    /// infinite bus covering its whole lane.
    private func emptyGroupWouldOverlap(lane: Int, lo: Double, hi: Double,
                                        among siblings: [SoundObject]) -> Bool {
        siblings.contains { o in
            guard o.lane == lane else { return false }
            if o.isInfiniteBus { return true }
            return o.startTime < hi - 1e-9 && o.startTime + o.duration > lo + 1e-9
        }
    }

    /// The row a group covering [lo, hi] takes: its own, or the nearest one it covers nothing on (I-GRP-01),
    /// below before above.
    private func freeGroupLane(near lane: Int, lo: Double, hi: Double, among siblings: [SoundObject]) -> Int {
        var d = 0
        while true {
            for l in [lane + d, lane - d] where l >= 0
                && !emptyGroupWouldOverlap(lane: l, lo: lo, hi: hi, among: siblings) { return l }
            d += 1
        }
    }

    func createGroup(from ids: Set<UUID>) {
        if refusedBySession(.regroup, ids: ids) { return }
        // The selected top-level items: clips AND groups.
        let members = items.filter { ids.contains($0.id) }
        guard !members.isEmpty else { return }

        // The group's bus: that of the members if they share it, otherwise we ask. Decided BEFORE
        // any mutation — the question can be answered "Cancel". @see stemForNewGroup
        guard case .stem(let groupStem) = stemForNewGroup(from: members) else { return }

        pushUndo()

        let groupStart   = members.map(\.startTime).min()!
        let groupEnd     = members.map { $0.startTime + $0.duration }.max()!
        let groupLane    = freeGroupLane(near: members.min(by: { $0.startTime < $1.startTime })?.lane ?? 0,
                                         lo: groupStart, hi: groupEnd, among: items.filter { !ids.contains($0.id) })

        // Children: their lane relative to the new group, their startTime kept (absolute), their bus aligned on
        // the group's (a child has no bus of its own). The groups included keep their
        // own children/isExpanded. Captures the plugin state BEFORE removeFromEngine (otherwise
        // syncAddGroup recreates them at their default values).
        // Lanes: the RANK among the lanes taken in, so that 1, 3, 6 become 0, 1, 2 (@see LaneCompaction).
        let laneRank = LaneCompaction.ranks(of: members.map(\.lane))
        let children: [SoundObject] = Self.propagatingStemID(groupStem, in: members.map { m in
            var c = withCapturedPluginStates(m); c.lane = laneRank[m.lane] ?? 0; return c
        })

        // Engine removal (removeFromEngine handles a clip AND a group = descendants + folder),
        // then the model. syncAdd rebuilds the whole sub-tree on the folder model.
        for m in members {
            if let obj = find(id: m.id) { removeFromEngine(obj) }
        }
        items.removeAll { ids.contains($0.id) }
        selectedIDs.subtract(ids)

        let group = SoundObject(
            startTime: groupStart,
            duration: groupEnd - groupStart,
            lane: groupLane,
            stemID: groupStem,
            kind: .group(children: children, isExpanded: false)
        )
        items.append(group)
        syncAdd(group)
        // The group's bus may have changed the scope of a send (it is read from the stem at the
        // top level). resyncAllSends reconciles both ways. @see canRouteSend
        resyncAllSends()
        // The new group stays selected, like the two other grouping paths (the time selection and
        // the sub-group in `createGroup(from:in:)`): ⌘G leaves you holding what you just made.
        selectedIDs = [group.id]
        isDirty = true
    }

    /// The cmd+G entry point on an item selection (outside a TimeSelection).
    /// Routes: a sub-group inside a common parent, a top-level group at the root. Objects of different
    /// parents are refused, and it is said (I-GRP-01).
    func createGroupFromSelection(_ ids: Set<UUID>) {
        // An item one of whose ANCESTORS is itself selected already leaves with that ancestor:
        // keeping it would make two different parents count (the group and the root) and would send
        // everybody back to the top level — the new group was then born outside the group being
        // worked in. The same convention as `effectiveSelectedIDs`.
        let members: Set<UUID> = ids.filter { id in
            var ancestor = parentGroup(for: id)
            while let a = ancestor {
                if ids.contains(a.id) { return false }
                ancestor = parentGroup(for: a.id)
            }
            return true
        }
        guard !members.isEmpty else { return }
        let parentIDs = Set(members.map { parentGroup(for: $0)?.id })
        guard parentIDs.count == 1 else { refuse(L("refusal.group.parents")); return }
        // A MIXED selection (objects + comments): the comments laid in the frame the new group is
        // born into come with it (Q-D3). Read BEFORE the grouping, which resets the selection.
        let frame: UUID? = parentIDs.first ?? nil
        let notes = selectedCommentIDs(inFrame: frame)
        let memberLanes = Set(members.compactMap { find(id: $0)?.lane })
        if let commonParent = frame {
            createGroup(from: members, in: commonParent)   // all children of ONE SAME group
        } else {
            createGroup(from: members)
        }
        // The grouping leaves the new group alone selected; anything else means it was refused.
        if !notes.isEmpty, selectedIDs.count == 1, let newID = selectedIDs.first,
           !members.contains(newID), find(id: newID)?.isGroup == true {
            adoptComments(notes, intoGroup: newID, memberLanes: memberLanes)
        }
    }

    /// cmd+G on children of ONE SAME group: creates a sub-group INSIDE the parent.
    func createGroup(from ids: Set<UUID>, in parentID: UUID) {
        // Grouping inside the stage would give it a second child (E7).
        if refusedBySession(.regroup, ids: sessionStageIDs.contains(parentID) ? ids.union([parentID]) : ids) { return }
        guard let parent = find(id: parentID),
              case .group(let parentChildren, _) = parent.kind,
              parentChildren.contains(where: { ids.contains($0.id) }) else { return }
        pushUndo()
        guard let newID = makeSubgroup(from: ids, in: parentID,
                                       bounds: nil, fallbackLane: 0) else { return }
        selectedIDs = [newID]
        isDirty = true
    }

    /// Manufactures a sub-group INSIDE `parentID` from its direct children `ids` (already
    /// split if need be). `bounds` imposes the group's bounds (the time-selection case);
    /// nil = the span of the children kept. `fallbackLane` serves when no child is kept.
    /// Does NOT push an undo: the caller did so before its own mutations.
    @discardableResult
    private func makeSubgroup(from ids: Set<UUID>, in parentID: UUID,
                              bounds: ClosedRange<Double>?, fallbackLane: Int) -> UUID? {
        guard let parent = find(id: parentID),
              case .group(let parentChildren, _) = parent.kind else { return nil }
        let selected = parentChildren.filter { ids.contains($0.id) }
        guard bounds != nil || !selected.isEmpty else { return nil }

        // Children in absolute startTime: the sub-group's bounds.
        let groupStart = bounds?.lowerBound ?? selected.map(\.startTime).min()!
        let groupEnd   = bounds?.upperBound ?? selected.map { $0.startTime + $0.duration }.max()!
        let minLane    = freeGroupLane(near: selected.map(\.lane).min() ?? fallbackLane,   // lanes relative to the parent
                                       lo: groupStart, hi: groupEnd, among: parentChildren.filter { !ids.contains($0.id) })

        // The sub-group's children: their lane relative to the sub-group, their startTime kept (absolute).
        // Captures the plugin state BEFORE removeFromEngine (a re-sync through addChild otherwise defaults).
        // Their lanes: the RANK among the lanes taken in, no holes (@see LaneCompaction).
        let laneRank = LaneCompaction.ranks(of: selected.map(\.lane))
        let subChildren: [SoundObject] = selected.map { child in
            var c = withCapturedPluginStates(child); c.lane = laneRank[child.lane] ?? 0; c.stemID = nil; return c
        }

        // Removing the selected children from the parent (the engine first — they are still nested —
        // then the model).
        for child in selected {
            if let obj = find(id: child.id) { removeFromEngine(obj) }
        }
        update(id: parentID) { obj in
            guard case .group(let children, let isExpanded) = obj.kind else { return }
            obj.kind = .group(children: children.filter { !ids.contains($0.id) },
                              isExpanded: isExpanded)
        }
        selectedIDs.subtract(ids)

        // The sub-group: its lane relative to the parent, its startTime absolute; addChild re-syncs the engine.
        let subgroup = SoundObject(
            startTime: groupStart,
            duration: groupEnd - groupStart,
            lane: minLane,
            kind: .group(children: subChildren, isExpanded: false)
        )
        addChild(subgroup, toGroupID: parentID)
        return subgroup.id
    }

    // MARK: - Dissolving a group

    /// What the group's frame hid goes with it (I-GRP-03): its children keep the part that was heard, those wholly
    /// outside are deleted. A LOOPING group shows its pattern once, between its IN and its OUT. An infinite one
    /// frames nothing. Pushes no undo.
    private func cropChildrenToWindow(of id: UUID) {
        // The right half of a cut keeps what precedes its edge, hidden (M-GRP-08): cropped there, the head of the pattern
        // would be lost although every following repeat plays it. The content goes to the first whole repeat shown.
        if let g = find(id: id), !g.isInfiniteBus, let r = g.loopMarkerLocalRange, let f = g.loopMarkerFrame,
           f.shift > 0, r.end + f.shift <= g.duration + SliverFloor.duration {
            update(id: id) { o in
                o.shiftContent(by: f.shift)
                o.loopRangeStart = r.start + f.shift
                o.loopRangeEnd = r.end + f.shift
            }
            if let g = find(id: id) { syncPosition(g) }
        }
        guard let group = find(id: id), !group.isInfiniteBus, case .group(let children, _) = group.kind else { return }
        var lo = group.startTime, hi = lo + group.duration
        if let (a, b) = group.loopMarkerLocalRange {
            (lo, hi) = (max(lo, group.startTime + a), min(hi, group.startTime + b))
        }
        for child in children where !child.isInfiniteBus {
            let s = child.startTime, e = s + child.duration
            guard e > lo + SliverFloor.duration, s < hi - SliverFloor.duration else {
                remove(id: child.id); forgetSolo([child.id]); continue
            }
            // Cropped as the hand crops: nothing is cut (M-GRP-02). Its fades lose what was hidden of them.
            let from = max(s, lo), to = min(e, hi)
            guard to - from < child.duration - SliverFloor.duration else { continue }
            if from > s {
                updateTrim(id: child.id, newStart: from, newDuration: to - from)
            } else {
                updateDuration(id: child.id, duration: to - from)
            }
            updateFadeIn(id: child.id, fadeIn: Self.fadeInAnchoredAtEnd(oldStart: s, oldFadeIn: child.fadeIn, newStart: from))
            updateFadeOut(id: child.id, fadeOut: Self.fadeOutAnchoredAtStart(oldDuration: child.duration, oldFadeOut: child.fadeOut,
                                                                              newDuration: to - s))
        }
    }

    func disbandGroup(id: UUID) {
        if refusedBySession(.ungroup, ids: [id]) { return }
        if isRecording, recordingZones.contains(where: { $0.id == id }) { refuseDeletingRecordingZone(); return }
        guard find(id: id)?.isGroup == true else { return }
        guard !isBaking(id) else { return }   // a bake under way: the sub-tree is locked
        pushUndo()
        cropChildrenToWindow(of: id)
        guard let group = find(id: id),
              case .group(let children, _) = group.kind else { return }

        // The children's tracks PERSIST: disbandGroupFolder brings the direct members up
        // to the folder's parent (the enclosing folder, the stem, or the root) and deletes the folder.
        // No engine re-sync → no capture/restoration of plugins needed.
        let directChildIDs = children.map { $0.id.uuidString }
        engine?.disbandGroupFolder(id.uuidString, memberIDs: directChildIDs)

        // Model: the children brought up. Their lane made absolute (+ group.lane), their startTime already absolute,
        // their stemID aligned on the group's (consistent with the engine: they inherit the parent folder's).
        let restored: [SoundObject] = children.map {
            var c = $0; c.lane += group.lane; c.stemID = group.stemID; return c
        }

        // The comments the group held come up like its children: the row made the enclosing
        // frame's (+ group.lane), the time left as it is (absolute, as a child's) — and, like a child
        // sent below zero by a crop, a note before zero KEEPS its negative time: dissolving is
        // opening, not deleting, and nothing here floors anything. @see TimelineComment
        let carried: [TimelineComment] = group.comments.map {
            var q = $0; q.lane += group.lane; return q
        }

        // The group took up only ONE model lane; its content claims as many as its
        // lowest inner row. The unfolded children therefore fell onto the lanes of what
        // lived below — an invisible stacking for as long as the group existed (unfolded, the
        // room was made for it by `expandedSpan`, which counts for the DISPLAY only). So
        // everything that follows is pushed down by the number of lanes added: the
        // layout stays the one that was in front of your eyes before dissolving.
        let extraLanes = max(0, children.map(\.lane).max() ?? 0)

        if let parent = parentGroup(for: id) {
            update(id: parent.id) { obj in
                guard case .group(let pChildren, let isExpanded) = obj.kind else { return }
                let pushed = pChildren.filter { $0.id != id }.map { sib -> SoundObject in
                    guard sib.lane > group.lane else { return sib }
                    var s = sib; s.lane += extraLanes; return s
                }
                obj.kind = .group(children: pushed + restored, isExpanded: isExpanded)
                obj.comments += carried
            }
        } else {
            removeFromItems(id: id)
            comments += carried
            if extraLanes > 0 {
                for i in items.indices where items[i].lane > group.lane {
                    items[i].lane += extraLanes
                }
            }
            items.append(contentsOf: restored)
        }
        // The membership has changed: a send between siblings can become routable or stop
        // being so. resyncAllSends reconciles both ways.
        resyncAllSends()
        isDirty = true
    }

    // MARK: - Expansion

    /// What a double click on a group's body does. PURE, so the rule can be read (and asserted)
    /// without a model behind it.
    enum GroupDoubleClickOutcome: Equatable {
        /// The ordinary toggle (`toggleGroupExpansion`): fold or unfold the content.
        case toggleContent
        /// The group's automation band is showing: fold the group AND drop the band in one go.
        case closeGroupAndAutomation
    }

    /// With the automation band open the children are hidden, so the ordinary toggle only gives
    /// the content back (band closed, group still open) and closing the group took a second double
    /// click, through the objects. A double click on the group while its curves are showing means
    /// "I am done with this group": it folds, and the band goes with it.
    static func groupDoubleClickOutcome(automationOpen: Bool) -> GroupDoubleClickOutcome {
        automationOpen ? .closeGroupAndAutomation : .toggleContent
    }

    /// The group's double click (@see TimelineView+TapHandler). `toggleGroupExpansion` itself is
    /// left alone: the hem, the list and the API rely on its "band first, content second" order.
    func doubleClickGroup(id: UUID) {
        let automationOpen = find(id: id)?.automationOpen ?? false
        switch Self.groupDoubleClickOutcome(automationOpen: automationOpen) {
        case .toggleContent:
            toggleGroupExpansion(id: id)
        case .closeGroupAndAutomation:
            update(id: id) { obj in
                obj.automationOpen = false
                guard case .group(let children, _) = obj.kind else { return }
                obj.kind = .group(children: children, isExpanded: false)
            }
            // Remembered AFTER the fold, which is the only place it is ever set: reopening the
            // group (any door, @see toggleGroupExpansion) brings the curves back, not the content.
            groupsFoldedFromAutomation.insert(id)
            isDirty = true
        }
    }

    /// THE door that folds or unfolds a group — the double click, the hem, the sound list, the
    /// API and the reveal all come through here, so the "reopen on the automation band" rule lives
    /// once. A group folded from its curves (`doubleClickGroup`) reopens on them, the state being
    /// found again exactly as it was left; every other way of folding forgets that memory, and
    /// `restoringAutomation: false` is for a caller that wants the CONTENT whatever happened before
    /// (`revealInTimeline` — a hidden child cannot be shown by a band).
    func toggleGroupExpansion(id: UUID, restoringAutomation: Bool = true) {
        // The automation band is open: it takes the children's place. Toggling `isExpanded`
        // would then change nothing on screen — the gesture would look dead. The content is given back
        // first, the unfolded state being found again as it was left.
        if find(id: id)?.automationOpen == true {
            setAutomationOpen(id: id, false)
            return
        }
        let willExpand = !isGroupExpanded(id)
        // The memory is consumed by an unfold and dropped by a fold; either way it is gone after.
        let reopenOnAutomation = willExpand && restoringAutomation
            && groupsFoldedFromAutomation.contains(id)
        groupsFoldedFromAutomation.remove(id)
        update(id: id) { obj in
            guard case .group(let children, let isExpanded) = obj.kind else { return }
            obj.kind = .group(children: children, isExpanded: !isExpanded)
            if reopenOnAutomation { obj.automationOpen = true }
        }
        // Two groups open on the SAME lane unfold their insides onto the same band of
        // sub-lanes: the two contents overlap and neither is legible any more. As long as there
        // is no stacking of the bands, exclusivity settles it — opening one closes the
        // neighbour. Nothing to do with nesting: a group INSIDE a group stays possible,
        // only siblings on the same lane exclude each other.
        if willExpand { collapseGroupsSharingLane(with: id) }
    }

    /// `list` with at most ONE group showing its children per lane of each container, or nil when it
    /// already holds. The one kept: an open consolidated stage (`keep`), else the one that was NOT showing
    /// its children in `previous` (the hand just opened it, or a drop just brought it), else the first.
    /// Pure, O(N); `previous` is only walked when a conflict exists.
    nonisolated static func oneOpenGroupPerLane(_ list: [SoundObject], previous: [SoundObject],
                                                keep: Set<UUID>) -> [SoundObject]? {
        func hasConflict(_ l: [SoundObject]) -> Bool {
            var lanes = Set<Int>()
            for o in l where o.showsChildrenInline {
                if !lanes.insert(o.lane).inserted { return true }
            }
            return l.contains { o in
                if case .group(let ch, _) = o.kind { return hasConflict(ch) }
                return false
            }
        }
        guard hasConflict(list) else { return nil }
        var wasShowing = Set<UUID>()
        func collect(_ l: [SoundObject]) {
            for o in l {
                if o.showsChildrenInline { wasShowing.insert(o.id) }
                if case .group(let ch, _) = o.kind { collect(ch) }
            }
        }
        collect(previous)
        func fix(_ l: [SoundObject]) -> [SoundObject] {
            var winner: [Int: UUID] = [:]
            var rank: [Int: Int] = [:]
            for o in l where o.showsChildrenInline {
                let r = keep.contains(o.id) ? 2 : (wasShowing.contains(o.id) ? 0 : 1)
                if winner[o.lane] == nil || r > rank[o.lane]! { winner[o.lane] = o.id; rank[o.lane] = r }
            }
            return l.map { o in
                guard case .group(let ch, let e) = o.kind else { return o }
                var n = o
                let open = o.showsChildrenInline ? winner[o.lane] == o.id : e
                n.kind = .group(children: fix(ch), isExpanded: open)
                return n
            }
        }
        return fix(list)
    }

    /// Closes the open groups sharing `id`'s lane inside the same container
    /// (siblings in `items` at the first level, siblings of the same child list otherwise).
    private func collapseGroupsSharingLane(with id: UUID) {
        guard let target = find(id: id) else { return }
        let siblings: [SoundObject]
        if let parent = parentGroup(for: id), case .group(let children, _) = parent.kind {
            siblings = children
        } else {
            siblings = items
        }
        for sibling in siblings where sibling.id != id && sibling.lane == target.lane {
            // `showsChildrenInline`: a sibling switched to automation already no longer shows its
            // children. Folding its `isExpanded` behind its back would be invisible at the time and
            // would be discovered later, on coming back to the content — a group closed for no reason.
            guard sibling.showsChildrenInline else { continue }
            update(id: sibling.id) { obj in
                guard case .group(let children, _) = obj.kind else { return }
                obj.kind = .group(children: children, isExpanded: false)
            }
        }
    }

    func isGroupExpanded(_ id: UUID) -> Bool {
        guard let item = find(id: id), case .group(_, let e) = item.kind else { return false }
        return e
    }

    // MARK: - Moves (drag)

    func reparentToGroup(
        clipIDs: Set<UUID>, groupID: UUID,
        anchors: [UUID: (start: Double, lane: Int)],
        grabbedID: UUID, grabbedChildLane: Int, dt: Double
    ) {
        // An instrument group takes no audio, no aux, no second instrument: the whole move is refused, whole.
        if refusesAdding(ids: clipIDs, toGroup: groupID) { return }
        // Entering a container ENDS every crossfade the movers were in: a zone lives
        // between siblings of one lane, and these stop being siblings of what they
        // leave behind. Nothing put the zone's fades away, and each object went on
        // wearing the one the zone had given it (@see withCrossfadeRefit).
        withCrossfadeRefit(around: clipIDs) {
            guard let group = find(id: groupID), case .group = group.kind else { return }
            guard let grabbedBaseLane = anchors[grabbedID]?.lane else { return }

            var moved: [SoundObject] = []
            for clipID in clipIDs {
                guard let obj = find(id: clipID), let anchor = anchors[clipID] else { continue }
                if isSelfOrDescendant(groupID, of: clipID) { continue }   // anti-cycle
                var child = withCapturedPluginStates(obj)   // freezes the state before the engine round trip
                // `dt` comes floored (@see ZeroFloor, commitMoveDrop).
                let newStart = anchor.start + dt
                let dStart   = newStart - obj.startTime
                child.startTime = newStart
                child.lane = max(0, grabbedChildLane + (anchor.lane - grabbedBaseLane))
                child.stemID = group.stemID
                if dStart != 0 { child.shiftContent(by: dStart) }
                moved.append(child)
            }
            guard !moved.isEmpty else { return }

            let movedIDs = Set(moved.map(\.id))
            for id in movedIDs {
                if let obj = find(id: id) { removeFromEngine(obj) }   // the original top level
                removeFromItems(id: id)
            }
            selectedIDs.subtract(movedIDs)

            for child in moved { addChild(child, toGroupID: groupID) }
            for child in moved { resolveOverlaps(for: child.id) }
            // The membership has changed: a send between siblings can become routable or stop
            // being so. resyncAllSends reconciles both ways.
            resyncAllSends()
            isDirty = true
        }
    }

    func ejectFromGroup(
        childIDs: Set<UUID>, groupID: UUID,
        anchors: [UUID: (start: Double, lane: Int)],
        grabbedID: UUID, dt: Double, baseLane: Int
    ) {
        // Leaving a container ENDS every crossfade the ejected were in, for the same
        // reason as entering one: a zone lives between siblings (@see withCrossfadeRefit).
        withCrossfadeRefit(around: childIDs) {
            guard let group = find(id: groupID),
                  case .group(let children, let isExpanded) = group.kind else { return }
            guard let grabbedBaseLane = anchors[grabbedID]?.lane else { return }

            var ejected: [SoundObject] = []
            for childID in childIDs {
                guard let child = children.first(where: { $0.id == childID }),
                      let anchor = anchors[childID] else { continue }
                var top = withCapturedPluginStates(child)   // freezes the state before the engine round trip
                // It becomes a ROOT object: floored at 0 on arrival, whatever it started at
                // (@see ZeroFloor.rootStart).
                let newStart = ZeroFloor.rootStart(anchor.start + dt)
                let dStart   = newStart - child.startTime
                top.startTime = newStart
                top.lane = max(0, baseLane + (anchor.lane - grabbedBaseLane))
                if dStart != 0 { top.shiftContent(by: dStart) }
                ejected.append(top)
            }

            // Engine removal of the sub-tree BEFORE mutating the model (removeFromEngine: the track for
            // a clip, descendants + folder for a group).
            for childID in childIDs {
                if let obj = find(id: childID) { removeFromEngine(obj) }
            }
            update(id: groupID) { obj in
                obj.kind = .group(children: children.filter { !childIDs.contains($0.id) },
                                  isExpanded: isExpanded)
            }
            for obj in ejected {
                items.append(obj)
                syncAdd(obj)
                if obj.isClip || obj.isMIDI {
                    engine?.updateFade(in: obj.fadeIn, fadeOut: obj.fadeOut, forID: obj.id.uuidString)
                }
            }
            // A pose OVERWRITES, wherever it lands (the same rule as `reparentToGroup`, as the move
            // within a level and as `altEjectFromGroup`): an object brought up to the root over a
            // neighbour of the same lane used to sit ON it, both intact and superposed — the only
            // door of the drop that never settled its overlaps. Done inside the refit so that the
            // crossfades the ejected objects were in are still recognised as such and left alone.
            for obj in ejected { resolveOverlaps(for: obj.id) }
            // The membership has changed: a send between siblings can become routable or stop
            // being so. resyncAllSends reconciles both ways.
            resyncAllSends()
            isDirty = true
        }
    }

    func reparentChildBetweenGroups(
        childIDs: Set<UUID>, sourceGroupID: UUID, targetGroupID: UUID,
        anchors: [UUID: (start: Double, lane: Int)],
        grabbedID: UUID, grabbedChildLane: Int, dt: Double
    ) {
        if refusesAdding(ids: childIDs, toGroup: targetGroupID) { return }
        // Changing container ENDS every crossfade the movers were in, both with what
        // they leave and with what they join (@see withCrossfadeRefit).
        withCrossfadeRefit(around: childIDs) {
            guard let source = find(id: sourceGroupID),
                  case .group(let srcChildren, _) = source.kind,
                  let target = find(id: targetGroupID), case .group = target.kind else { return }
            guard let grabbedBaseLane = anchors[grabbedID]?.lane else { return }

            var moved: [SoundObject] = []
            for childID in childIDs {
                guard let child = srcChildren.first(where: { $0.id == childID }),
                      let anchor = anchors[childID] else { continue }
                if isSelfOrDescendant(targetGroupID, of: childID) { continue }   // anti-cycle
                var c = withCapturedPluginStates(child)   // freezes the state before the engine round trip
                // `dt` comes floored (@see ZeroFloor, commitMoveDrop).
                let newStart = anchor.start + dt
                let dStart   = newStart - child.startTime
                c.startTime = newStart
                c.lane = max(0, grabbedChildLane + (anchor.lane - grabbedBaseLane))
                c.stemID = target.stemID
                if dStart != 0 { c.shiftContent(by: dStart) }
                moved.append(c)
            }
            guard !moved.isEmpty else { return }
            let movedIDs = Set(moved.map(\.id))

            // Engine removal of the sub-tree BEFORE mutating the model (still in the source).
            for id in movedIDs {
                if let obj = find(id: id) { removeFromEngine(obj) }
            }
            update(id: sourceGroupID) { obj in
                guard case .group(let children, let isExpanded) = obj.kind else { return }
                obj.kind = .group(children: children.filter { !movedIDs.contains($0.id) },
                                  isExpanded: isExpanded)
            }
            for child in moved { addChild(child, toGroupID: targetGroupID) }
            for child in moved { resolveOverlaps(for: child.id) }
            // The membership has changed: a send between siblings can become routable or stop
            // being so. resyncAllSends reconciles both ways.
            resyncAllSends()
            isDirty = true
        }
    }

    // MARK: - Alt-copy from a group

    @discardableResult
    func altEjectFromGroup(
        childIDs: Set<UUID>, groupID: UUID,
        anchors: [UUID: (start: Double, lane: Int)],
        grabbedID: UUID, dt: Double, baseLane: Int
    ) -> Set<UUID> {
        guard let group = find(id: groupID),
              case .group(let children, _) = group.kind else { return [] }
        guard let grabbedBaseLane = anchors[grabbedID]?.lane else { return [] }
        var copies: [SoundObject] = []
        for childID in childIDs {
            guard let child = children.first(where: { $0.id == childID }),
                  let anchor = anchors[childID] else { continue }
            // A copy laid at the ROOT: floored there on arrival (@see ZeroFloor.rootStart).
            copies.append(makeAltCopy(child,
                startTime: ZeroFloor.rootStart(anchor.start + dt),
                lane: max(0, baseLane + (anchor.lane - grabbedBaseLane))))
        }
        for obj in copies { add(obj) }
        // Every kind, as with paste (resolveOverlaps handles clips, MIDI, auxes and groups).
        for obj in copies { resolveOverlaps(for: obj.id) }
        // The membership has changed: a send between siblings can become routable or stop
        // being so. resyncAllSends reconciles both ways.
        resyncAllSends()
        isDirty = true
        return Set(copies.map(\.id))
    }

    @discardableResult
    func altReparentChildBetweenGroups(
        childIDs: Set<UUID>, sourceGroupID: UUID, targetGroupID: UUID,
        anchors: [UUID: (start: Double, lane: Int)],
        grabbedID: UUID, grabbedChildLane: Int, dt: Double
    ) -> Set<UUID> {
        guard let source = find(id: sourceGroupID),
              case .group(let srcChildren, _) = source.kind,
              find(id: targetGroupID) != nil else { return [] }
        guard let grabbedBaseLane = anchors[grabbedID]?.lane else { return [] }
        if refusesAdding(ids: childIDs, toGroup: targetGroupID) { return [] }
        var copies: [SoundObject] = []
        for childID in childIDs {
            guard let child = srcChildren.first(where: { $0.id == childID }),
                  let anchor = anchors[childID] else { continue }
            let copyStart = anchor.start + dt   // `dt` comes floored (@see ZeroFloor, commitMoveDrop)
            copies.append(makeAltCopy(child,
                startTime: copyStart,
                lane: max(0, grabbedChildLane + (anchor.lane - grabbedBaseLane))))
        }
        for copy in copies { addChild(copy, toGroupID: targetGroupID) }
        for copy in copies { resolveOverlaps(for: copy.id) }
        // The membership has changed: a send between siblings can become routable or stop
        // being so. resyncAllSends reconciles both ways.
        resyncAllSends()
        isDirty = true
        return Set(copies.map(\.id))
    }

    @discardableResult
    func altCopyChildrenInGroup(
        childIDs: Set<UUID>, groupID: UUID,
        anchors: [UUID: (start: Double, lane: Int)],
        grabbedID: UUID, dt: Double, dl: Int
    ) -> Set<UUID> {
        guard let group = find(id: groupID),
              case .group(let children, _) = group.kind else { return [] }
        var copies: [SoundObject] = []
        for childID in childIDs {
            guard let child = children.first(where: { $0.id == childID }),
                  let anchor = anchors[childID] else { continue }
            // A copy INSIDE its group: `dt` comes floored (@see ZeroFloor, commitMoveDrop).
            copies.append(makeAltCopy(child,
                startTime: anchor.start + dt,
                lane: max(0, anchor.lane + dl)))
        }
        for copy in copies { addChild(copy, toGroupID: groupID) }
        for copy in copies { resolveOverlaps(for: copy.id) }
        // The membership has changed: a send between siblings can become routable or stop
        // being so. resyncAllSends reconciles both ways.
        resyncAllSends()
        isDirty = true
        return Set(copies.map(\.id))
    }
}
