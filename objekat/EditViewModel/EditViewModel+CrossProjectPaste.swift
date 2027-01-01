import Foundation

// MARK: - Cross-project paste (tabs INC2)

/// The applying half of `CrossProjectImport` (@see `SoundObject/CrossProjectImport.swift` for the
/// PURE planning half, and `project_multi_project_tabs_plan` in memory for the whole design).
/// `EditViewModel` knows nothing about tabs — `Workspace` is the one that decides a paste is
/// cross-project at all (@see `crossProjectPasteHook`, `EditViewModel.swift`) and hands over the
/// already-hoisted, already-frozen clipboard. This file only ever PLACES what `plan()` already
/// computed, through the SAME primitives `paste()` itself uses (`add`/`addChild`/`resyncAllSends`/
/// `resolveOverlaps`) — so the two paths stay visibly siblings rather than two independent
/// placement engines that could drift apart.
extension EditViewModel {

    /// Places a cross-project paste. Called from `crossProjectPasteHook`, itself called at the TOP
    /// of `paste()` — so this runs inside whatever undo wrapper the CALLER of `paste()` already
    /// pushed (`vm.edit { vm.paste() }` for the keyboard, `undo: .bus` for `clipboard.paste`),
    /// exactly as intra-project `paste()` itself never calls `pushUndo()` on its own. One call in,
    /// one undo point out.
    func pasteCrossProjectPlan(_ clipboard: CrossProjectImport.Clipboard, frames: [TempoFrame]) {
        let snapshot = laneEntries

        // The SAME kind of anchor `paste()` computes (time selection, else cursor + caret) — only
        // the ORIGIN lane it is measured against comes from the hoisted clipboard rather than from
        // `self.clipboard` (a different project's `originLane` means nothing here).
        let pasteTime: Double
        let pasteLane: Int
        if let sel = timeSelection {
            pasteTime = sel.timeRange.lowerBound
            pasteLane = sel.lanes.min() ?? clipboard.originLane
        } else {
            pasteTime = cursorPosition
            pasteLane = caretLane ?? clipboard.originLane
        }

        let target = CrossProjectImport.PasteTarget(pasteTime: pasteTime, pasteLane: pasteLane)
        let result = CrossProjectImport.plan(clipboard, target: target)
        guard !result.clips.isEmpty || !result.comments.isEmpty else { return }

        typealias Placement = (copy: SoundObject, groupID: UUID?, lane: Int)
        var targets: [Placement] = []
        var maxAbsEnd = pasteTime

        // Read once for the whole batch (@see paste()).
        let openGroups = snapshot.filter(\.item.showsChildrenInline)
        let baseLane = baseLaneMapper()
        for copy in result.clips {
            let targetDL = copy.lane
            let spot = pastePlacement(targetDL: targetDL, anchorDL: pasteLane, snapshot: openGroups,
                                      baseLane: baseLane)
            targets.append((copy, spot.groupID, spot.lane))
            maxAbsEnd = max(maxAbsEnd, copy.startTime + copy.duration)
        }

        // An instrument group takes no audio, no aux, no second instrument (E5): the whole paste is refused, whole,
        // before anything is registered on this side.
        if refusesAdding(targets: targets.map { t in var o = t.copy; o.lane = t.lane; return (o, t.groupID) }) { return }

        // The free comments land like the objects do (`pastePlacement`: the open group under the
        // anchor row takes them, else the timeline) — their place is read on the display as it is
        // NOW, before the objects below move the rows. (`plan` already shifted start and row.)
        let notePlan = planCommentPaste(result.comments, dt: 0, laneShift: 0,
                                        anchorDL: pasteLane, snapshot: snapshot)
        for c in result.comments { maxAbsEnd = max(maxAbsEnd, c.startTime + c.duration) }

        // New consolidated definitions and where their wave actually lives (the source project's
        // OWN folder — media is never copied, @see `consolidateFallbackDirs`) are registered
        // BEFORE the objects that reference them are added, so the very first sync finds them.
        for def in result.newConsolidateDefinitions {
            consolidateDefinitions[def.id] = def
        }
        // The pasted blocks' bins are NEW ones (never the source project's ids): registered here,
        // before the chains that name them are compiled.
        fxLinks += result.newFXLinks
        for (id, folder) in result.consolidateOriginFolders {
            consolidateOriginFolders[id] = folder
        }

        var allPasted: [SoundObject] = []
        batchItemsMutation {
            for (copy, groupID, lane) in targets {
                var placed = copy
                placed.lane = lane
                if let gid = groupID { addChild(placed, toGroupID: gid) } else { add(placed) }
                allPasted.append(placed)
            }
        }

        // From one project to another the notes keep their bars, whatever the grid (M-PRJ-18): what holds them is laid by this one's tempo.
        if frames.count == targets.count, clipboard.clips.count == targets.count {
            for (i, t) in targets.enumerated() { tempoPlaces[t.copy.id] = TempoPlace(frame: frames[i], start: clipboard.clips[i].startTime) }
            settleTempo(targets.map(\.copy.id), musical: true)
        }

        let pastedNotes = layCommentPlan(notePlan)

        // A sender added before the aux it aims at could not be wired along the way — the same
        // idempotent catch-up `paste()` relies on; every send here is ALREADY remapped or dropped
        // by `plan()`, so no `remappingSends`/idMap step is needed on this side at all.
        resyncAllSends()
        sanitizeInfiniteConflicts(newlyPlaced: allPasted.map(\.id))
        for obj in allPasted { resolveOverlaps(for: obj.id) }

        // The same final state as `paste()`: a ZONE copy comes back as a zone (Q1) — the selection
        // is re-created over the pasted span, on the lanes shifted by the same amount the objects
        // were — and then owns ⌫ and the copies of its zone, comments included.
        if let dur = clipboard.selectionDuration {
            selectLaid(objects: Set(allPasted.map(\.id)), comments: [])
            let end = pasteTime + dur
            let laneShift = pasteLane - clipboard.originLane
            seekRequest = end
            timeSelection = TimeSelection(
                timeRange: pasteTime...end,
                lanes: clipboard.lanes.map { Set($0.map { $0 + laneShift }) }
                    ?? [clipboard.originLane + laneShift])
        } else {
            selectLaid(objects: Set(allPasted.map(\.id)), comments: pastedNotes)
            seekRequest = maxAbsEnd
            timeSelection = nil
        }
        isDirty = true
        if result.droppedSends > 0 {
            notify(L("tabs.paste.droppedSends.title"),
                   Ln("tabs.paste.droppedSends.info", result.droppedSends, result.droppedSends), style: .informational)
        }
    }
}
