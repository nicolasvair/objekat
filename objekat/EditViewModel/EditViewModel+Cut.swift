import Foundation

extension EditViewModel {

    // MARK: - The source offsets of a cut

    /// The source offsets of the two halves of a clip cut at `splitTime` (absolute time). Each
    /// half is a trim of the original window — hence the same reverse mirroring as a trim:
    /// played forwards the left keeps the offset and the right advances, in reverse it is the opposite
    /// (@see WaveformShaping.retrimmedSourceOffset). Without this, cutting a reversed clip made
    /// the content of both pieces jump.
    func splitSourceOffsets(of clip: SoundObject, at splitTime: Double) -> (left: Double, right: Double) {
        let s = clip.startTime, d = clip.duration
        let so = clip.sourceOffset, sr = clip.speedRatio, rev = clip.isReversed
        let w = clip.speedCurveWarp
        return (WaveformShaping.retrimmedSourceOffset(so, oldStart: s, oldDuration: d,
                                                      newStart: s, newDuration: splitTime - s,
                                                      speedRatio: sr, warp: w, isReversed: rev),
                WaveformShaping.retrimmedSourceOffset(so, oldStart: s, oldDuration: d,
                                                      newStart: splitTime, newDuration: s + d - splitTime,
                                                      speedRatio: sr, warp: w, isReversed: rev))
    }

    // MARK: - Splitting the MIDI notes

    /// Distributes the notes of a MIDI clip either side of `splitBeat` (beats relative to the
    /// start of the clip): left = the notes starting before the bound, TRUNCATED at the bound;
    /// right = the notes starting at/after the bound, REBASED to 0 (fresh ids — note ids
    /// have to stay unique across every clip, see `selectedMidiNoteIDs`). The DAW
    /// convention: a note straddling the bound belongs to the left half, and its tail is not re-triggered
    /// on the right. Used by the note-aware split/truncation (the same behaviour as audio clips).
    static func splitMidiNotes(_ notes: [MidiNote], atBeat splitBeat: Double)
        -> (left: [MidiNote], right: [MidiNote]) {
        var left: [MidiNote] = [], right: [MidiNote] = []
        for n in notes {
            if n.startBeat < splitBeat {
                var ln = n
                ln.lengthBeats = min(n.lengthBeats, max(0.01, splitBeat - n.startBeat))
                left.append(ln)
            } else {
                right.append(MidiNote(pitch: n.pitch,
                                      startBeat: n.startBeat - splitBeat,
                                      lengthBeats: n.lengthBeats,
                                      velocity: n.velocity,
                                      disabled: n.disabled))
            }
        }
        return (left, right)
    }

    /// Converting timeline seconds → beats at the current tempo (MIDI clips = beats-based).
    func beatsFromSeconds(_ secs: Double) -> Double {
        secs * (engine?.getTempo() ?? 120) / 60.0
    }

    // MARK: - Scissors (split)

    func split(id: UUID, atTime splitTime: Double) {
        cut(ids: [id], atTime: splitTime, keeping: nil)
    }

    /// Cuts ONE OR SEVERAL objects at the same instant. `keeping == nil` = a plain division (both
    /// halves stay); otherwise the opposite half is deleted — that is the Cut tool's "cut by
    /// pulling" gesture (pulling right keeps the left, and vice versa).
    ///
    /// A cut does not re-aim the selection: the selection follows the MATTER. An object that was
    /// not selected has none of its pieces selected afterwards — a cut is not a pick. An object
    /// that WAS selected hands its selection to whichever piece survives it; when BOTH pieces
    /// survive (a plain division), it goes to the SHORTER one — a cut is most often made to throw
    /// a small scrap away (a breath, a click, a count-in), and pre-selecting that scrap saves the
    /// click that would otherwise follow. Ties go LEFT, which costs nothing: the left half always
    /// keeps the object's own id (@see `_splitInternal`), so the selection simply does not move.
    /// An object cut but never selected in the first place is left alone throughout. The actual
    /// side is decided by `cutSelectionSide` (`Shared/CutSelection.swift`), which is the whole
    /// reason that unit exists on its own — asserted with no screen, no model behind it.
    ///
    /// Returns the pieces the cut produced (both halves of a division, or the one survivor of an
    /// oriented cut) — NOT the selection, which may differ or may be untouched. A caller that
    /// wants to know what came out of the matter (@see `object.split_at`) needs that, independently
    /// of what the eye is watching.
    ///
    /// An INFINITE BUS (an aux or a group with no start and no end) is not concerned by a timeline
    /// cut at all: it is dropped from `ids` here, whoever the caller is (the Cut tool, C+⏎, the
    /// API's `object.split_at`, the isolation of a time selection). Its band spans the whole project,
    /// so a cut can only produce a second infinite bus laid over the first — a superposition.
    /// Doing it at this door, rather than at each caller, is what keeps the next caller from
    /// forgetting it (@see `cuttableIDs`).
    ///
    /// `windowOnly`: the CUT TOOL's rule for a group — only the group's WINDOW is cut, its children
    /// stay WHOLE in each half (@see `_splitInternal` case 3). So an id whose ancestor is cut too
    /// is dropped: cutting the group already settled what happens to its content, and cutting the
    /// child as well would undo the very point of the rule. Zone deletion (`carveTimeRange`) and
    /// the other internal callers stay deep (`windowOnly` false).
    ///
    /// MAPPINGS (docs/plan_midi_mapping.md 2.17, @see EditViewModel+MappingCut): a plain division of objects a mapping is
    /// aimed at ASKS, once for the whole gesture and BEFORE anything is touched — Left / Right / Both / Remove, or cancel
    /// (nothing moves, no undo point, `[]` comes back). `mappingOnCut` is the answer given in advance (the API's
    /// `mapping_on_cut`); a cut that keeps one side asks nothing, the mappings follow the survivor.
    @discardableResult
    func cut(ids requestedIDs: [UUID], atTime splitTime: Double, keeping: CutKeepSide?,
             windowOnly: Bool = false, mappingOnCut: MappingCutChoice? = nil) -> Set<UUID> {
        var ids = cuttableIDs(requestedIDs)
        if windowOnly { ids = droppingDescendants(ids) }
        guard !ids.isEmpty else { return [] }
        return mappingCutGesture(bothSurvive: keeping == nil ? cutSplitCandidates(ids: ids, atTime: splitTime) : [],
                                 override: mappingOnCut) {
            cutAsked(ids: ids, atTime: splitTime, keeping: keeping, windowOnly: windowOnly)
        } ?? []
    }

    /// `cut(ids:atTime:keeping:windowOnly:)` once the question to the mappings is settled.
    private func cutAsked(ids: [UUID], atTime splitTime: Double, keeping: CutKeepSide?,
                          windowOnly: Bool) -> Set<UUID> {
        // While playing, the cut is HEARD: the left half would go quiet at once while the right
        // one — its plugins still to instantiate, then the 120 ms damper on graph rebuilds —
        // enters the graph much later (a hole of 170-220 ms on a heavy project, more with UADx).
        // The engine holds the windows back and rebuilds right away at the end: the whole object
        // plays until the handover (one block of silence remains: the shortened clip's reader
        // starts cold in the new graph). Stopped, this does nothing.
        engine?.beginPlaybackEdit()
        defer { engine?.endPlaybackEdit() }
        pushUndo()
        let result = cutCore(ids: ids, atTime: splitTime, keeping: keeping, windowOnly: windowOnly)
        guard !result.isEmpty else {
            _ = undoStack.popLast()
            return []
        }
        return result
    }

    /// The body of `cut(ids:atTime:keeping:windowOnly:)` with NO undo of its own: the caller owns
    /// the transaction (`pushUndo` before, pop it if the result comes back empty) and has already
    /// filtered `ids` (`cuttableIDs`, `droppingDescendants`). It is the cut the "insert time"
    /// gesture reuses inside its own single undo step (@see EditViewModel+InsertTime), exactly as
    /// the ripple reuses `carveTimeRange`. Returns the pieces the cut produced, `[]` if nothing was
    /// cut — in which case it has touched nothing.
    func cutCore(ids: [UUID], atTime splitTime: Double, keeping: CutKeepSide?,
                 windowOnly: Bool) -> Set<UUID> {
        // The crossfades the cut objects are in, noted while they still stand — and this one
        // cannot simply be wrapped like a move (@see withCrossfadeRefit), because a split hands
        // the seam to a fragment that did not exist a moment ago.
        //
        // A zone is made of two EDGES: the left object's right edge, the right object's left one.
        // Splitting the LEFT member gives its right edge to the new half, so the pair is renamed
        // as the cut goes; splitting the RIGHT member leaves its left edge with the old id, so
        // there is nothing to rename. Then the geometry decides as usual — cut far from the zone
        // and the crossfade simply follows onto the fragment that carries it; cut THROUGH it and
        // the two are no longer side by side, so the fades go.
        var pairs = crossfadePairs(around: Set(ids))
        var result: Set<UUID> = []
        for id in ids {
            // An object already carried off by the cut of an ancestor no longer exists: it is skipped.
            guard let before = find(id: id) else { continue }
            // Read BRUT, before the split touches anything — the rule is about what the eye sees
            // in surbrillance at the moment of the cut, not about what remains reachable after.
            let wasSelected = selectedIDs.contains(id)
            // The fade-out the left half is OWED if the right one is about to be thrown away.
            // A split gives the fade to the right piece and leaves the left with none, which is
            // right for a division — but 'keep the left' is not a division, it is the END being
            // deleted, and there the fade stays, ending earlier (@see fadeOutAnchoredAtStart).
            // Its SHAPE comes back with it: the split clears both on the edge it opens (@see
            // freshCutCurve) and here the edge is not a new one — it is the object's own end,
            // arriving earlier, and a fade that keeps its length keeps its curve.
            let keptFadeOut = EditViewModel.fadeOutAnchoredAtStart(
                oldDuration: before.duration, oldFadeOut: before.fadeOut,
                newDuration: splitTime - before.startTime)
            let keptFadeOutCurve = before.fadeOutCurve
            guard let newID = _splitInternal(id: id, atTime: splitTime,
                                             windowOnly: windowOnly) else { continue }
            pairs = pairs.map {
                $0.left == id ? CrossfadePair(left: newID, right: $0.right) : $0
            }
            // The mappings aimed at this object: re-aimed, copied or removed (a division, with the answer of the gesture), or
            // following the survivor (a cut that keeps one side). BEFORE the switch below throws a piece away: the survivor's
            // plugins are read from the model.
            noteMappingSplit(before: before, id: id, newID: newID, keeping: keeping)
            switch keeping {
            case nil:      result.formUnion([id, newID])
            case .left?:   remove(id: newID)
                           forgetSolo([newID])   // inherited in `_splitInternal`, then thrown away
                           if keptFadeOut > 0 {
                               updateFadeOut(id: id, fadeOut: keptFadeOut)
                               updateFadeCurve(id: id, fadeOut: keptFadeOutCurve)
                           }
                           result.insert(id)
            case .right?:  remove(id: id);    result.insert(newID)
                           forgetSolo([id])      // the survivor (`newID`) already inherited it
            }
            // The selection follows the matter, and only for an object it was already watching.
            // The `.left` case writes NOTHING: the left half already carries the id `selectedIDs`
            // names, so touching the set here would only cost an `@Observable` invalidation and,
            // for a lone selected annotation elsewhere, nothing at all — deliberately minimal.
            guard wasSelected else { continue }
            if cutSelectionSide(objectStart: before.startTime, objectDuration: before.duration,
                                splitTime: splitTime, keeping: keeping) == .right {
                selectedIDs.remove(id)      // no-op if `remove(id:)` above already pruned it
                selectedIDs.insert(newID)
            }
        }
        // A half thrown away takes its seam with it: `refitCrossfade` then clears what is left.
        for p in pairs { refitCrossfade(leftID: p.left, rightID: p.right) }
        guard !result.isEmpty else { return [] }
        // A marker or a region left on a piece the cut swallowed no longer names anything —
        // the same pruning `applySnapshot` does after an undo (@see EditViewModel+UndoRedo).
        pruneAnnotationSelection()
        // And a crossfade zone naming one of the cut objects: the zone it named may no longer
        // exist (cut through, or one member gone), and ⌫ must not aim at it regardless
        // (@see TimelineKeyHandler).
        selectedCrossfades = selectedCrossfades.filter { !ids.contains($0.left) && !ids.contains($0.right) }
        isDirty = true
        return result
    }

    /// `ids` without those that have an ANCESTOR in `ids` too (a window-only cut of the ancestor
    /// leaves its content whole: the descendant is not to be cut on top of it).
    func droppingDescendants(_ ids: [UUID]) -> [UUID] {
        guard ids.count > 1 else { return ids }
        let set = Set(ids)
        return ids.filter { id in
            var cursor = parentGroup(for: id)
            while let p = cursor {
                if set.contains(p.id) { return false }
                cursor = parentGroup(for: p.id)
            }
            return true
        }
    }

    /// `ids` without the infinite buses (and without ids that name nothing): the objects a timeline
    /// cut can actually split. An infinite bus is skipped whether it is selected or under the cut
    /// line — it has no edge to cut at.
    func cuttableIDs(_ ids: [UUID]) -> [UUID] {
        // The stage and the content root of an open consolidated object are never split (E7).
        ids.filter { find(id: $0)?.isInfiniteBus != true && !isSessionScaffold($0) }
    }

    /// The objects concerned by a cut triggered on `id`. Alone → it. In a multiple selection it
    /// is part of → every selected object the cut instant crosses (the
    /// descendants of a selected object are excluded: cutting the parent already cuts them).
    /// An infinite bus is never a target: a click on one cuts nothing, and one inside the
    /// selection is left out.
    func cutTargetIDs(hit id: UUID, atTime t: Double) -> [UUID] {
        guard find(id: id)?.isInfiniteBus != true else { return [] }
        let selected = effectiveSelectedIDs
        guard selected.count > 1, selected.contains(id) else { return [id] }
        return laneEntries
            .filter { selected.contains($0.item.id) && !$0.item.isInfiniteBus }
            .filter { $0.absStart < t && $0.absStart + $0.item.duration > t }
            .map(\.item.id)
    }

    /// A cut from the keyboard — "C then ⏎". A time SELECTION laid down takes precedence: it is cut at its
    /// two bounds (see `splitAtTimeSelectionBounds`). Otherwise the cut is at the CARET (the black cursor),
    /// aimed at the object selection, failing that at the caret's lane.
    func splitAtCaret() {
        if timeSelection != nil { splitAtTimeSelectionBounds(); return }
        let t = cursorPosition
        let crossing = laneEntries.filter {
            !$0.item.isInfiniteBus
                && $0.absStart < t - 0.001 && $0.absStart + $0.item.duration > t + 0.001
        }
        let selected = effectiveSelectedIDs
        let targets: [LaneEntry]
        if !selected.isEmpty {
            targets = crossing.filter { selected.contains($0.item.id) }
        } else if let cl = caretLane {
            targets = crossing.filter { $0.displayLane == cl }
        } else {
            targets = []
        }
        guard !targets.isEmpty else { return }
        cut(ids: targets.map(\.item.id), atTime: t, keeping: nil, windowOnly: true)
    }

    /// Cuts at BOTH bounds of the time selection: entry AND exit. What is inside the selection
    /// becomes an object in its own right (and comes out selected, ready to be moved, deleted,
    /// grouped); what overruns stays either side. A single undo for both cuts.
    func splitAtTimeSelectionBounds() {
        guard let sel = timeSelection else { return }
        let t1 = sel.timeRange.lowerBound, t2 = sel.timeRange.upperBound
        guard t2 > t1 + 0.001 else { return }
        engine?.beginPlaybackEdit()           // @see cut(ids:atTime:keeping:)
        defer { engine?.endPlaybackEdit() }
        pushUndo()
        var didSplit = false
        // The RIGHT bound first: the left half keeps the original id, so the second cut
        // finds its targets as they were.
        for t in [t2, t1] {
            let targets = laneEntries
                .filter { sel.lanes.contains($0.displayLane) && !$0.item.isInfiniteBus }
                .filter { $0.absStart < t - 0.001 && $0.absStart + $0.item.duration > t + 0.001 }
                .map(\.item.id)
            // Window only for a group (the cut tool's rule): its content is left whole, so a child
            // of a group cut at the same instant is not cut on top of it.
            for id in droppingDescendants(targets) where find(id: id) != nil {
                if _splitInternal(id: id, atTime: t, windowOnly: true) != nil { didSplit = true }
            }
        }
        guard didSplit else { _ = undoStack.popLast(); return }
        selectedIDs = Set(laneEntries
            .filter { sel.lanes.contains($0.displayLane) }
            .filter { $0.absStart > t1 - 0.001 && $0.absStart + $0.item.duration < t2 + 0.001 }
            .map(\.item.id))
        isDirty = true
    }

    // MARK: - Cutting a detached sub-tree (the content of a group being split)

    /// Cuts a sub-tree at `splitTime` (absolute time): what stays on the left, what goes to
    /// the right. Works on VALUES already detached from the model and the engine — it is the
    /// content of a group whose folder has just been removed (case 3 of `_splitInternal`).
    ///
    ///  • a straddling clip / MIDI clip → split at the bound (note-aware for MIDI); the right
    ///    half gets cloned plugins, the sub-tree's engine instances having been
    ///    destroyed (the `stateXML` fallback of `copiedPlugins` restores the settings);
    ///  • a straddling GROUP → cut RECURSIVELY: its children are distributed, and themselves
    ///    cut if they straddle the bound. Cutting a group that holds others therefore cuts
    ///    all of its content and gives two groups, one on each side — instead of sending each
    ///    sub-group whole to the side where it weighed the most;
    ///  • a straddling AUX → stays WHOLE on the majority side. An aux is a bus, not matter:
    ///    cutting it finely is the dedicated gesture of case 2bis.
    ///
    /// `rightIDMap` accumulates the origin → right-half correspondences: the caller uses it
    /// to rewire the internal sends onto the copies.
    func splitSubtree(_ child: SoundObject, at splitTime: Double,
                      rightIDMap: inout [UUID: UUID])
        -> (left: SoundObject?, right: SoundObject?) {

        let childStart = child.startTime
        let childEnd   = childStart + child.duration
        if childEnd   <= splitTime { return (child, nil) }
        if childStart >= splitTime { return (nil, child) }

        // The curves are cut at the same instant as the matter, in time RELATIVE to the object, with
        // an interpolated point on each side (@see AutomationLane.split).
        let (autoL, autoR) = child.automation.splitInTime(at: splitTime - childStart)
        // The markers are cut at the same instant and in the same frame — a region straddling the
        // cut goes to both halves, like the object's own label (@see Array where Element == Marker).
        let (markL, markR) = child.markers.splitInTime(at: splitTime - childStart)

        switch child.kind {
        case .clip(let fp, _, let fd, let sr, let rev):
            let offsets = splitSourceOffsets(of: child, at: splitTime)
            var lc = child
            lc.duration = splitTime - childStart
            // The two faces of the cut are born bare, shape included (@see freshCutCurve); the
            // edges the cut did not touch keep theirs.
            lc.fadeOut      = 0
            lc.fadeOutCurve = Self.freshCutCurve
            lc.automation = autoL
            lc.markers    = markL
            lc.sourceOffset = offsets.left
            // derivedCopy: sends/chain gains/consolidated link inherited.
            var rc = child.derivedCopy(
                startTime: splitTime, duration: childEnd - splitTime, lane: child.lane,
                fadeIn: 0, fadeOut: child.fadeOut,
                fadeInCurve: Self.freshCutCurve,
                plugins: copiedPlugins(of: child),
                sends: copiedSends(of: child),
                automation: autoR,
                markers: markR,
                araSource: .some(copiedARASource(of: child)),
                kind: .clip(filePath: fp, sourceOffset: offsets.right,
                            fileDuration: fd, speedRatio: sr, isReversed: rev))
            // A LOOPING clip: the right piece is the same pattern seen through another window — its
            // offset AND its bounds follow the new edge (@see loopAnchoredRetrim).
            if let w = loopAnchoredRetrim(child, newStart: splitTime) { adopt(w, in: &rc) }
            rightIDMap[child.id] = rc.id
            return (lc, rc)

        case .midiClip(let notes, let lengthBeats):
            let splitBeat = beatsFromSeconds(splitTime - childStart)
            let (leftNotes, rightNotes) = Self.splitMidiNotes(notes, atBeat: splitBeat)
            var lc = child
            lc.duration = splitTime - childStart
            lc.fadeOut      = 0
            lc.fadeOutCurve = Self.freshCutCurve   // @see freshCutCurve
            lc.automation = autoL
            lc.markers    = markL
            lc.kind = .midiClip(notes: leftNotes,
                                lengthBeats: max(0.01, min(lengthBeats, splitBeat)))
            // A take of a recording through a loop: each half keeps looking through the sequence, from where it is.
            let seqRefs = child.liveMidiSequence.map {
                MidiSequenceWindow.split(ref: $0, original: notes, left: leftNotes, right: rightNotes, atBeat: splitBeat)
            }
            lc.midiSequence = seqRefs?.left
            let expr = MidiExpressions.split(child.midiExpressions, atBeat: splitBeat)
            lc.midiExpressions = expr.left
            var rc = child.derivedCopy(
                startTime: splitTime, duration: childEnd - splitTime, lane: child.lane,
                fadeIn: 0, fadeOut: child.fadeOut,
                fadeInCurve: Self.freshCutCurve,
                plugins: copiedPlugins(of: child),
                instruments: copiedInstruments(of: child),
                sends: copiedSends(of: child),
                automation: autoR,
                markers: markR,
                araSource: .some(copiedARASource(of: child)),
                kind: .midiClip(notes: rightNotes,
                                lengthBeats: max(0.01, lengthBeats - splitBeat)))
            rc.midiSequence = seqRefs?.right
            rc.midiExpressions = expr.right
            rightIDMap[child.id] = rc.id
            return (lc, rc)

        case .aux:
            if splitTime - childStart >= childEnd - splitTime { return (child, nil) }
            return (nil, child)

        case .group(let grandchildren, let isExpanded):
            // A LOOPING sub-group: two portholes onto the same pattern, its content not distributed.
            if let looped = loopedGroupRightHalf(child, children: grandchildren,
                                                 at: splitTime, idMap: &rightIDMap) {
                var lg = child
                lg.duration = splitTime - childStart
                lg.fadeIn   = min(child.fadeIn, lg.duration)
                lg.fadeOut      = 0
                lg.fadeOutCurve = Self.freshCutCurve   // @see freshCutCurve
                lg.automation = autoL
                lg.markers    = markL
                // The left half keeps every comment (it still sounds as before); the right one is a
                // porthole onto the same pattern, so it gets a COPY of them, laid like its children.
                var rg = child.derivedCopy(
                    startTime: splitTime, duration: childEnd - splitTime, lane: child.lane,
                    fadeIn: 0, fadeOut: min(child.fadeOut, childEnd - splitTime),
                    fadeInCurve: Self.freshCutCurve,
                    plugins: copiedPlugins(of: child),
                    instruments: copiedInstruments(of: child),   // E6
                    sends: copiedSends(of: child),
                    automation: autoR,
                    markers: markR,
                    comments: looped.comments,
                    araSource: .some(copiedARASource(of: child)),
                    kind: .group(children: looped.children, isExpanded: isExpanded))
                rg.loopRangeStart = looped.loopStart
                rg.loopRangeEnd   = looped.loopEnd
                rightIDMap[child.id] = rg.id
                return (lg, rg)
            }

            var innerLeft:  [SoundObject] = []
            var innerRight: [SoundObject] = []
            for grandchild in grandchildren {
                let (gl, gr) = splitSubtree(grandchild, at: splitTime, rightIDMap: &rightIDMap)
                if let gl { innerLeft.append(gl) }
                if let gr { innerRight.append(gr) }
            }
            // The left half keeps the sub-group's identity (id, plugins already captured);
            // only the right one is a copy, with new plugin UUIDs.
            var lg = child
            lg.duration = splitTime - childStart
            lg.fadeIn   = min(child.fadeIn, lg.duration)
            lg.fadeOut      = 0
            lg.fadeOutCurve = Self.freshCutCurve   // @see freshCutCurve
            lg.automation = autoL
            lg.markers    = markL
            lg.kind     = .group(children: innerLeft, isExpanded: isExpanded)
            // The group's own comments go WHOLE to the side where each one starts (a note that
            // straddles the cut is neither shortened nor duplicated).
            let (noteL, noteR) = child.comments.partitioned(at: splitTime)
            lg.comments = noteL
            let rg = child.derivedCopy(
                startTime: splitTime, duration: childEnd - splitTime, lane: child.lane,
                fadeIn: 0, fadeOut: min(child.fadeOut, childEnd - splitTime),
                fadeInCurve: Self.freshCutCurve,
                plugins: copiedPlugins(of: child),
                instruments: copiedInstruments(of: child),   // E6
                sends: copiedSends(of: child),
                automation: autoR,
                markers: markR,
                comments: noteR,
                araSource: .some(copiedARASource(of: child)),
                kind: .group(children: innerRight, isExpanded: isExpanded))
            rightIDMap[child.id] = rg.id
            return (lg, rg)
        }
    }

    // MARK: - Windowing a detached sub-tree (the content of a fragmented group)

    /// Restricts a DETACHED sub-tree to the window [lo, hi] (absolute times): two
    /// `splitSubtree` cuts, keeping only what falls between the two. This is the time selection's
    /// cut applied to the CONTENT of a fragmented group — the same rules, the same code: clips
    /// and MIDI trimmed at the bounds, sub-groups cut recursively, an aux whole on the
    /// majority side, a looping sub-group treated as a porthole.
    ///
    /// `idMap` accumulates origin → fragment to rewire the internal sends (@see
    /// remappingSends). Only the LEFT cut feeds it: on the right, the half that goes is
    /// thrown away — recording it would aim at an object that exists nowhere.
    func windowedSubtree(_ children: [SoundObject], from lo: Double, to hi: Double,
                         idMap: inout [UUID: UUID]) -> [SoundObject] {
        var out: [SoundObject] = []
        for child in children {
            guard let afterLo = splitSubtree(child, at: lo, rightIDMap: &idMap).right else { continue }
            var discarded: [UUID: UUID] = [:]
            guard let inside = splitSubtree(afterLo, at: hi, rightIDMap: &discarded).left else { continue }
            out.append(inside)
        }
        return out
    }

    // MARK: - Cutting a LOOPING group

    /// True if the object is a group whose loop is ACTIVE and bounded: its window is no longer
    /// an edge but a porthole laid on a repeating pattern. So its content is never
    /// cut — only the porthole is moved or narrowed (@see loopedGroupRightHalf).
    func isLoopedGroupPorthole(_ obj: SoundObject) -> Bool {
        guard obj.isGroup, obj.loopEnabled, obj.canLoop,
              let a = obj.loopRangeStart, let b = obj.loopRangeEnd else { return false }
        return b - a > 0.001
    }

    /// The content and IN/OUT bounds of the RIGHT half of a **looping** group cut at
    /// `splitTime` — `nil` if the group does not loop (an ordinary cut, with the content distributed).
    ///
    /// A looping group no longer has an edge: its window is a porthole laid on a repeating
    /// pattern (@see [[loop-item-plan]]). Cutting in the middle of a repeat must therefore NOT
    /// distribute the children either side — the cut most often falls after the
    /// content, and the right half ended up empty — but lay TWO portholes onto the same
    /// pattern. The left keeps the content as it is (it sounds exactly as before); the
    /// right gets a copy of it, shifted so that the IN point lands on the REPEAT of the grid
    /// that falls as close as possible TO THE LEFT of the cut. The engine then derives an offset
    /// equal to the current phase (@see refreshContainerSpanForKey:): the repeat under way carries
    /// on identically across the cut.
    ///
    /// That grid starts at `min(start, IN)`, not at IN: a group whose IN lies inside it plays IN
    /// on its LEFT EDGE (`GroupWaveformView.expand` draws the same origin). So the shift is a whole
    /// number of periods only for an IN at or before the edge; for an IN past it, it also takes
    /// back the `a` that separates the two. Counting the periods from IN made the right half late
    /// by `a mod P` (by `(cut − start) mod P` for a cut before IN).
    ///
    /// The corollary: the bounds returned are NEGATIVE or zero — the IN point of the right
    /// half precedes its own start. It is the same freedom as the "sampler-style" loop points
    /// of an audio clip (@see SoundObject.loopRangeStart); the display can draw
    /// repeats set on an origin earlier than the block (@see GroupWaveformView).
    ///
    /// `idMap` accumulates origin → copy so that the internal sends follow (@see
    /// remappingSends), as for an ordinary cut.
    func loopedGroupRightHalf(_ group: SoundObject, children: [SoundObject],
                              at splitTime: Double,
                              idMap: inout [UUID: UUID])
        -> (children: [SoundObject], comments: [TimelineComment], loopStart: Double, loopEnd: Double)? {

        guard group.loopEnabled, group.canLoop,
              let a = group.loopRangeStart, let b = group.loopRangeEnd,
              let rot = LoopRetrim.rotation(startTime: group.startTime, loopStart: a, loopEnd: b,
                                            at: splitTime)
        else { return nil }

        // ROTATED, not merely shifted (user's decision, 2026-12-15): with the content only carried by
        // whole periods, IN/OUT came out ≤ 0 and the right half's material lay BEHIND its own left
        // edge — out of reach until one trimmed the block back. The pattern is cut at the phase the
        // cut falls on, the part already played goes to the end of the first repeat, and the half
        // starts on IN = 0: it sounds the same and everything is editable from its edge
        // (@see LoopRetrim.rotation). What lies outside IN/OUT travels along, kept just outside.
        // The pieces are cut from the ORIGINALS (their live plugin states), then copied; the
        // throwaway map: those pieces never live anywhere, only their copies do.
        var pieces = children
        for bound in rot.cuts {
            var scratch: [UUID: UUID] = [:]
            pieces = pieces.flatMap { piece -> [SoundObject] in
                let s = piece.startTime, e = s + piece.duration
                guard s < bound - LoopRetrim.Rotation.eps, e > bound + LoopRetrim.Rotation.eps
                else { return [piece] }
                let (l, r) = splitSubtree(piece, at: bound, rightIDMap: &scratch)
                return [l, r].compactMap { $0 }
            }
        }
        let copies = pieces.map { makeCopy($0, startTime: $0.startTime + rot.move(forStart: $0.startTime),
                                           lane: $0.lane, idMap: &idMap) }
        // The group's own comments sit on its content like the children do: the right half gets a
        // COPY of them (fresh ids), carried with the material they start on, the originals staying left.
        let notes = group.comments.flatMap { c in
            [c].shiftedInTime(by: rot.move(forStart: c.startTime)).withFreshIDs
        }
        return (copies, notes, 0, rot.period)
    }

    /// What keeps the phase of a looping group whose left edge comes to lie at `time`: how far its
    /// content must move, and its IN/OUT bounds local to that new edge (@see loopedGroupRightHalf
    /// for the reasoning). `nil` if the group does not loop.
    ///
    /// `extending`: a TRIM, whose edge may also go out beyond the grid's origin (the pattern then
    /// gains cycles, the content moving by whole periods) — @see LoopRetrim.porthole, the arithmetic.
    func portholeRebased(_ group: SoundObject, at time: Double, extending: Bool = false)
        -> (shift: Double, loopStart: Double, loopEnd: Double)? {

        guard group.loopEnabled, group.canLoop,
              let a = group.loopRangeStart, let b = group.loopRangeEnd,
              let p = LoopRetrim.porthole(startTime: group.startTime, loopStart: a, loopEnd: b,
                                          at: time, allowEarlier: extending)
        else { return nil }
        return (p.shift, p.loopStart, p.loopEnd)
    }

    /// Cuts a PICTURE object in two, in the model alone (it has no engine clip, no plugin, no send).
    /// Same arithmetic as a sound clip's cut: the source offset advances by the cut's travel × speed,
    /// the curves and the marks are split, the left half's right edge is bare, the right half's left
    /// edge too; `video` travels with both halves (`derivedCopy`). Top-level or child of a group.
    /// Returns the right half's id, nil if the instant is not strictly inside the object.
    private func splitPicture(_ original: SoundObject, atTime splitTime: Double) -> UUID? {
        guard case .clip(let filePath, _, let fileDuration, let speedRatio, let isReversed) = original.kind
        else { return nil }
        let parent = parentGroup(for: original.id)
        // The margins are those of the sound clip's two cases (a child keeps 10 ms on each side).
        let margin = parent == nil ? 0.0 : 0.01
        let splitRel = splitTime - original.startTime
        guard splitRel > margin, splitRel < original.duration - margin else { return nil }
        let offsets = splitSourceOffsets(of: original, at: splitTime)
        let (autoL, autoR) = original.automation.splitInTime(at: splitRel)
        let (markL, markR) = original.markers.splitInTime(at: splitRel)
        let rightID = UUID()
        let right = original.derivedCopy(
            id: rightID, startTime: splitTime, duration: original.duration - splitRel, lane: original.lane,
            fadeIn: 0, fadeOut: min(original.fadeOut, original.duration - splitRel),
            fadeInCurve: Self.freshCutCurve,
            plugins: [], sends: [], automation: autoR, markers: markR, araSource: .some(nil),
            kind: .clip(filePath: filePath, sourceOffset: offsets.right, fileDuration: fileDuration,
                        speedRatio: speedRatio, isReversed: isReversed))
        func cutLeft(_ o: inout SoundObject) {
            o.duration = splitRel
            o.automation = autoL
            o.markers = markL
            o.sourceOffset = offsets.left
            o.fadeIn = min(o.fadeIn, splitRel)
            o.fadeOut = 0
            o.fadeOutCurve = Self.freshCutCurve   // @see freshCutCurve
        }
        if let parent {
            update(id: parent.id) { obj in
                guard case .group(var children, let isExpanded) = obj.kind,
                      let ci = children.firstIndex(where: { $0.id == original.id }) else { return }
                cutLeft(&children[ci])
                children.insert(right, at: ci + 1)
                obj.kind = .group(children: children, isExpanded: isExpanded)
            }
            isDirty = true
        } else if let i = items.firstIndex(where: { $0.id == original.id }) {
            cutLeft(&items[i])
            items.append(right)
        } else {
            return nil
        }
        return rightID
    }

    /// `windowOnly` only concerns a GROUP (case 3): the window is cut in two and the children are
    /// not — each half keeps ALL of them whole (the left the originals, the right independent
    /// copies with fresh ids, as the looped path already does), a child overflowing the window
    /// being muted outside it. Every other caller keeps the deep cut (false).
    @discardableResult
    func _splitInternal(id: UUID, atTime splitTime: Double, windowOnly: Bool = false) -> UUID? {
        // An instance of a consolidated object IS a clip: the split is allowed. Both halves
        // stay linked to the same definition. NB: detaching one half restores the WHOLE
        // original sub-tree (the sidecar stands for the whole), positioned at the start of the half — so it
        // can overrun. An accepted behaviour.

        // The stage and the content root of an open consolidated object are never split (E7).
        if isSessionScaffold(id) { return nil }

        // A PICTURE (an imported video's image) has no engine clip: `splitSoundObject` would answer NO
        // and the cut would silently do nothing. It is cut in the model alone.
        if let picture = find(id: id), picture.isPicture { return splitPicture(picture, atTime: splitTime) }

        // Case 1: a top-level clip
        if let i = items.firstIndex(where: { $0.id == id }),
           case .clip(let filePath, _, let fileDuration,
                      let speedRatio, let isReversed) = items[i].kind {

            let original = items[i]
            let splitRel = splitTime - original.startTime
            guard splitRel > 0, splitRel < original.duration else { return nil }
            let offsets = splitSourceOffsets(of: original, at: splitTime)

            let newID = UUID()
            guard let engine,
                  engine.splitSoundObject(withID: id.uuidString,
                                          atTime: splitTime,
                                          newID: newID.uuidString) else { return nil }

            // Cutting the curves: the left half keeps its frame of reference, the right is rebased on
            // the cut, each with an interpolated point at the bound (@see AutomationLane.split).
            let (autoL, autoR) = original.automation.splitInTime(at: splitRel)
            let (markL, markR) = original.markers.splitInTime(at: splitRel)

            items[i].duration = splitRel
            items[i].automation = autoL
            items[i].markers = markL
            items[i].sourceOffset = offsets.left
            let leftFadeIn  = min(items[i].fadeIn, splitRel)
            let leftFadeOut = 0.0
            items[i].fadeIn  = leftFadeIn
            items[i].fadeOut = leftFadeOut
            // The left half's new right edge: no length, and no SHAPE either — the engine keeps
            // the window plugin of the object as it was, curve included (@see freshCutCurve).
            items[i].fadeOutCurve = Self.freshCutCurve
            engine.updateFade(in: leftFadeIn, fadeOut: leftFadeOut, forID: id.uuidString)

            let rightFadeOut = min(original.fadeOut, original.duration - splitRel)
            // derivedCopy: the right half inherits the sends/chain gains/consolidated link
            // (it stays an instance of the same definition). The left clip keeps the original
            // (its engine instances intact); the right-hand piece gets plugins cloned with
            // the state captured live, for a split identical in sound.
            var rightObject = original.derivedCopy(
                id: newID,
                startTime: splitTime,
                duration: original.duration - splitRel,
                lane: original.lane,
                fadeIn: 0,
                fadeOut: rightFadeOut,
                fadeInCurve: Self.freshCutCurve,
                plugins: copiedPlugins(of: original),
                sends: copiedSends(of: original),
                automation: autoR,
                markers: markR,
                araSource: .some(copiedARASource(of: original)),
                kind: .clip(
                    filePath: filePath,
                    // sourceOffset in source seconds: the edge advances by splitRel on the timeline →
                    // splitRel×speed in the source. And in reverse, the roles of the two edges
                    // swap over (@see splitSourceOffsets).
                    sourceOffset: offsets.right,
                    fileDuration: fileDuration,
                    speedRatio: speedRatio,
                    isReversed: isReversed
                )
            )
            // A LOOPING clip: the right half is the same pattern seen through another window — its
            // offset AND its IN/OUT bounds follow the new left edge (@see loopAnchoredRetrim).
            if let w = loopAnchoredRetrim(original, newStart: splitTime) { adopt(w, in: &rightObject) }
            items.append(rightObject)
            engine.updateFade(in: 0, fadeOut: rightFadeOut, forID: newID.uuidString)
            // The engine split makes the right clip with NO loop and the left one with a flat offset
            // (@see OBJEngineCore splitSoundObjectWithID:): both are laid again from the model.
            pushLoopWindow(items[i])
            pushLoopWindow(rightObject)
            // The right half is a FRESH engine clip (`splitSoundObject` makes it with `insertWaveClip`,
            // not through `engineAddClip`): its Melodyne source is set up from the archive its
            // `derivedCopy` carries, the left half keeping the live instance.
            if rightObject.araSource != nil { syncARASource(rightObject) }
            syncSends(rightObject)   // the right half feeds the same auxes as the left

            if !rightObject.plugins.isEmpty { syncPlugins(rightObject) }
            // The two halves now carry DIFFERENT curves, and `splitSoundObject`
            // has copied only the engine clip: both have to be pushed again. LAST,
            // once the sends are wired and the right half's rack is compiled — with no carrier,
            // a send or plugin curve would have nowhere to write itself.
            pushAutomation(items[i])
            pushAutomation(rightObject)
            // And the SHAPES: nothing on this path relays them (no `syncPosition`, and
            // `setWindowForKey` says nothing of the curve), so the engine would keep the shape the
            // object had on the very edge the cut has just cleared.
            pushFadeCurveTree(items[i])
            pushFadeCurveTree(rightObject)
            inheritSolo([(id, newID)])   // last: the listening reads the finished tree
            return newID
        }

        // Case 2: a clip that is the child of a group (at any depth of nesting)
        if let group = parentGroup(for: id),
           let child = find(id: id),
           case .clip(let fp, _, let fd, let sr, let rev) = child.kind {

            let splitRelChild = splitTime - child.startTime
            guard splitRelChild > 0.01, splitRelChild < child.duration - 0.01 else { return nil }
            let offsets = splitSourceOffsets(of: child, at: splitTime)

            guard let engine else { return nil }
            // The folder model: a child = its own track. A direct engine split (the track
            // supports splitSoundObject), then the right fragment is reassigned into the folder.
            // gain/pan/speed/pitch/reverse are copied by splitSoundObject; the fades and the
            // plugins (cloned with a frozen state) are restored on the Swift side.
            let captured = withCapturedPluginStates(child)

            let (autoL, autoR) = child.automation.splitInTime(at: splitRelChild)
            let (markL, markR) = child.markers.splitInTime(at: splitRelChild)

            var leftChild = captured
            leftChild.duration = splitRelChild
            leftChild.fadeIn   = min(child.fadeIn, splitRelChild)
            leftChild.fadeOut      = 0
            leftChild.fadeOutCurve = Self.freshCutCurve   // @see freshCutCurve
            leftChild.automation = autoL
            leftChild.markers    = markL
            leftChild.sourceOffset = offsets.left

            let rightID = UUID()
            // derivedCopy: sends/chain gains/consolidated link inherited by the right half.
            var rightChild = child.derivedCopy(
                id: rightID,
                startTime: splitTime,
                duration: child.startTime + child.duration - splitTime,
                lane: child.lane,
                fadeIn: 0, fadeOut: min(child.fadeOut, child.startTime + child.duration - splitTime),
                fadeInCurve: Self.freshCutCurve,
                plugins: copiedPlugins(of: captured),
                sends: copiedSends(of: captured),
                automation: autoR,
                markers: markR,
                araSource: .some(copiedARASource(of: captured)),
                kind: .clip(filePath: fp, sourceOffset: offsets.right,
                            fileDuration: fd, speedRatio: sr, isReversed: rev)
            )
            // A LOOPING clip: same pattern, another window (@see loopAnchoredRetrim).
            if let w = loopAnchoredRetrim(child, newStart: splitTime) { adopt(w, in: &rightChild) }

            guard engine.splitSoundObject(withID: id.uuidString,
                                          atTime: splitTime,
                                          newID: rightID.uuidString) else { return nil }
            engine.assignObject(rightID.uuidString, toGroupFolder: group.id.uuidString)
            syncSends(rightChild)

            update(id: group.id) { obj in
                guard case .group(var children, let isExpanded) = obj.kind,
                      let ci = children.firstIndex(where: { $0.id == id }) else { return }
                children[ci] = leftChild
                children.insert(rightChild, at: ci + 1)
                obj.kind = .group(children: children, isExpanded: isExpanded)
            }

            // The fades of both fragments (splitSoundObject does not set them).
            engine.updateFade(in: leftChild.fadeIn, fadeOut: 0, forID: leftChild.id.uuidString)
            engine.updateFade(in: 0, fadeOut: rightChild.fadeOut, forID: rightChild.id.uuidString)
            pushLoopWindow(leftChild)    // the engine split leaves no loop on the right, a flat offset on the left
            pushLoopWindow(rightChild)
            if rightChild.araSource != nil { syncARASource(rightChild) }   // as in case 1

            if !rightChild.plugins.isEmpty { syncPlugins(rightChild) }
            // As in case 1, and for the same reason: last, with the carriers in place.
            pushAutomation(leftChild)
            pushAutomation(rightChild)
            pushFadeCurveTree(leftChild)    // the cleared shapes, as in case 1
            pushFadeCurveTree(rightChild)

            isDirty = true
            inheritSolo([(id, rightID)])
            return rightID
        }

        // Case 2bis: an aux (top-level or a child) — split into TWO windows.
        // Left = the original aux (id/bus/sends kept), its window trimmed to [start, split].
        // Right = a new aux (cloned plugins); the senders that fed the original
        // feed the right half TOO → the reverb stays continuous either side.
        if let original = find(id: id), case .aux = original.kind {
            let splitRel = splitTime - original.startTime
            guard splitRel > 0.01, splitRel < original.duration - 0.01 else { return nil }
            let parent = parentGroup(for: id)

            // copiedPlugins backfills a linkGroupID onto the ORIGINAL's plugins (in items)
            // → the right half is linked to the left. To be called BEFORE re-reading `left`,
            // otherwise that backfill would be crushed.
            let rightPlugins = copiedPlugins(of: original)
            // An aux SENDS since format 42: the right half feeds the same auxes as the left, with its own
            // copies of the plugins its sends carry (fresh ids, live states). Same order as `copiedPlugins`:
            // it writes the captured states back onto the original, so `left` is re-read after.
            let rightSends = copiedSends(of: original)
            let (autoL, autoR) = original.automation.splitInTime(at: splitRel)
            let (markL, markR) = original.markers.splitInTime(at: splitRel)
            guard var left = find(id: id) else { return nil }   // the FRESHLY linked original
            left.duration = splitRel
            left.fadeOut      = 0
            left.fadeOutCurve = Self.freshCutCurve   // @see freshCutCurve
            left.automation = autoL
            left.markers    = markL

            let rightID = UUID()
            let right = original.derivedCopy(
                id: rightID, startTime: splitTime, duration: original.duration - splitRel,
                lane: original.lane,
                fadeIn: 0, fadeOut: original.fadeOut,
                fadeInCurve: Self.freshCutCurve,
                plugins: rightPlugins,
                sends: rightSends,
                automation: autoR,
                markers: markR,
                araSource: .some(copiedARASource(of: original)),
                kind: .aux
            )

            // Model: replace the original with `left`, insert `right` just after.
            if let parent {
                update(id: parent.id) { obj in
                    guard case .group(var ch, let e) = obj.kind,
                          let i = ch.firstIndex(where: { $0.id == id }) else { return }
                    ch[i] = left
                    ch.insert(right, at: i + 1)
                    obj.kind = .group(children: ch, isExpanded: e)
                }
            } else {
                if let i = items.firstIndex(where: { $0.id == id }) { items[i] = left }
                items.append(right)
            }

            // Engine: left = a simple window update (track/plugins/bus unchanged);
            // right = a new aux, put back into the group if the original was in one.
            syncAuxWindow(left)
            pushAutomation(left)   // the left is not re-added: its trimmed curve is still to be pushed
            pushFadeCurveTree(left)   // …and its cleared fade-out shape, which the window says nothing of
            engineAddAux(right)
            pushFadeCurveTree(right)
            if let parent { engine?.assignObject(rightID.uuidString, toGroupFolder: parent.id.uuidString) }
            // The right half's own sends (their send plugins are laid by the coalesced bridge sync, a
            // mini-chain by the compile `engineAddAux` schedules). A chain that holds only a send's marker
            // is not a chain to compile for `needsChainCompile`, but the engine needs it to place the send.
            syncSends(right)
            if !right.needsChainCompile, ObjectPlugin.chainEntryCount(right.plugins) > 0,
               right.plugins.contains(where: { $0.isSendMarker }) {
                recompileForSendMarker(rightID)
            }

            // The sends targeting the original aux target the right half too.
            duplicateSendsTarget(from: id, to: rightID)

            isDirty = true
            inheritSolo([(id, rightID)])
            return rightID
        }

        // Case 2ter: a MIDI clip (top-level or a child) — a note-aware split, the same behaviour
        // as audio clips. No engine splitSoundObject: the right half = a complete NEW MIDI
        // object (a cloned instrument, cloned+linked plugins), the notes distributed/rebased through
        // splitMidiNotes (a straddling note is truncated on the left, not re-triggered on the right).
        if let original = find(id: id),
           case .midiClip(let notes, let lengthBeats) = original.kind {

            let splitRel = splitTime - original.startTime
            guard splitRel > 0.01, splitRel < original.duration - 0.01 else { return nil }
            let parent = parentGroup(for: id)

            let splitBeat = beatsFromSeconds(splitRel)
            let (leftNotes, rightNotes) = Self.splitMidiNotes(notes, atBeat: splitBeat)

            // copiedPlugins backfills a linkGroupID onto the ORIGINAL (see the aux case) → re-read
            // `left` AFTER. The right instrument = a new instance (its state captured live).
            let rightPlugins     = copiedPlugins(of: original)
            let rightInstruments = copiedInstruments(of: original)
            let rightSends       = copiedSends(of: original)     // the plugins its sends carry (INC 3)
            let (autoL, autoR)   = original.automation.splitInTime(at: splitRel)
            let (markL, markR)   = original.markers.splitInTime(at: splitRel)
            guard var left = find(id: id) else { return nil }
            left.duration = splitRel
            left.fadeIn   = min(left.fadeIn, splitRel)
            left.fadeOut      = 0
            left.fadeOutCurve = Self.freshCutCurve   // @see freshCutCurve
            left.automation = autoL
            left.markers    = markL
            left.kind     = .midiClip(notes: leftNotes,
                                      lengthBeats: max(0.01, min(lengthBeats, splitBeat)))
            // A take of a recording through a loop: each half keeps looking through the sequence, from where it is.
            let seqRefs = original.liveMidiSequence.map {
                MidiSequenceWindow.split(ref: $0, original: notes, left: leftNotes, right: rightNotes, atBeat: splitBeat)
            }
            left.midiSequence = seqRefs?.left
            let expr = MidiExpressions.split(original.midiExpressions, atBeat: splitBeat)
            left.midiExpressions = expr.left

            let rightID = UUID()
            var right = original.derivedCopy(
                id: rightID, startTime: splitTime, duration: original.duration - splitRel,
                lane: original.lane,
                fadeIn: 0, fadeOut: min(original.fadeOut, original.duration - splitRel),
                fadeInCurve: Self.freshCutCurve,
                plugins: rightPlugins, instruments: rightInstruments,
                sends: rightSends,
                automation: autoR,
                markers: markR,
                araSource: .some(copiedARASource(of: original)),
                kind: .midiClip(notes: rightNotes,
                                lengthBeats: max(0.01, lengthBeats - splitBeat)))
            right.midiSequence = seqRefs?.right
            right.midiExpressions = expr.right

            // Model: replace the original with `left`, insert `right` just after.
            if let parent {
                update(id: parent.id) { obj in
                    guard case .group(var ch, let e) = obj.kind,
                          let i = ch.firstIndex(where: { $0.id == id }) else { return }
                    ch[i] = left
                    ch.insert(right, at: i + 1)
                    obj.kind = .group(children: ch, isExpanded: e)
                }
            } else {
                if let i = items.firstIndex(where: { $0.id == id }) { items[i] = left }
                items.append(right)
            }

            // Engine: left = the same object (its window + truncated notes pushed again);
            // right = a complete new MIDI object, put back into the group or the stem.
            syncPosition(left)
            syncMidiNotes(left)
            engine?.updateFade(in: left.fadeIn, fadeOut: 0, forID: id.uuidString)
            engineAddMidiClip(right)
            if let parent {
                engine?.assignObject(rightID.uuidString, toGroupFolder: parent.id.uuidString)
            } else if let sid = right.stemID {
                engine?.assignObjects([rightID.uuidString], toStemID: sid.uuidString)
            }
            engine?.updateFade(in: 0, fadeOut: right.fadeOut, forID: rightID.uuidString)
            pushFadeCurveTree(right)   // `syncPosition(left)` has already relayed the left's
            syncSends(right)

            isDirty = true
            inheritSolo([(id, rightID)])
            return rightID
        }

        // Case 3: a group (top-level or nested)
        if let original = find(id: id),
           case .group(let children, let isExpanded) = original.kind {

            let splitRel = splitTime - original.startTime
            guard splitRel > 0, splitRel < original.duration else { return nil }

            // Captures the plugin state of the WHOLE sub-tree BEFORE removeFromEngine
            // (which destroys the engine instances of the group and its descendants).
            // The captured children are then distributed: they keep their UUIDs +
            // frozen stateXML, so the engine re-sync restores their settings.
            let capturedOriginal = withCapturedPluginStates(original)
            let splitChildren = { () -> [SoundObject] in
                if case .group(let c, _) = capturedOriginal.kind { return c }
                return children
            }()

            // Engine removal (removeFromEngine: descendants + folder, whatever the
            // nesting), THEN model removal.
            let parent = parentGroup(for: id)
            removeFromEngine(original)
            if let parent {
                update(id: parent.id) { obj in
                    guard case .group(let pChildren, let pExpanded) = obj.kind else { return }
                    obj.kind = .group(children: pChildren.filter { $0.id != id },
                                      isExpanded: pExpanded)
                }
            } else {
                items.removeAll { $0.id == id }
            }

            var leftChildren:  [SoundObject] = []
            var rightChildren: [SoundObject] = []
            var rightIDMap: [UUID: UUID] = [:]

            // A LOOPING group: the content is not distributed, the two halves are two
            // portholes onto the same pattern (@see loopedGroupRightHalf).
            let looped = loopedGroupRightHalf(original, children: splitChildren,
                                              at: splitTime, idMap: &rightIDMap)
            // The group's own comments: whole to the side where each starts — except for a looping
            // group (the right half gets a shifted COPY of all of them, the left keeps its own) and
            // for the cut tool's window-only cut: the children stay WHOLE on both sides (the right
            // half gets copies), so do the notes — each half carries all of them, the right half
            // ids fresh (Q-I1, lot I), and what lies outside a half's window is veiled there
            // (@see PlacedComment.window). `Réunir` gives the original back, ids included (@see
            // healJoinedComments).
            var leftNotes  = original.comments
            var rightNotes: [TimelineComment] = []
            if let looped {
                leftChildren  = splitChildren
                rightChildren = looped.children
                rightNotes    = looped.comments
            } else if windowOnly {
                rightNotes = original.copiedComments(shiftedBy: 0)
                // The cut tool: only the WINDOW is cut. The children stay whole on both sides —
                // the originals on the left, independent copies (fresh ids, plugins cloned from
                // the captured state, no link between the two) on the right. `Réunir` gives the
                // original back (@see EditViewModel+GroupHeal).
                leftChildren  = splitChildren
                rightChildren = splitChildren.map {
                    makeCopy($0, startTime: $0.startTime, lane: $0.lane, idMap: &rightIDMap)
                }
            } else {
                (leftNotes, rightNotes) = original.comments.partitioned(at: splitTime)
                for child in splitChildren {
                    let (l, r) = splitSubtree(child, at: splitTime, rightIDMap: &rightIDMap)
                    if let l { leftChildren.append(l) }
                    if let r { rightChildren.append(r) }
                }
            }
            // The internal sends follow the cut: in the right half, what aimed at an
            // object of the group now aims at ITS right half (@see remappingSends). Without this,
            // the right-hand children went on feeding the auxes left behind on the left — sends
            // the engine refuses to wire, the container's boundary having changed.
            rightChildren = rightChildren.map { Self.remappingSends($0, using: rightIDMap) }

            let rightID = UUID()
            // derivedCopy: BOTH halves of the group inherit the sends/chain gains (a
            // group can send towards an aux — before this fix the sends survived the split on the
            // model side nowhere). The engine wiring of the sends goes through syncAddGroup.
            // The GROUP's curves are cut like a clip's; those of its children
            // have already been cut by `splitSubtree`, each in its own child's frame of reference.
            let (autoL, autoR) = original.automation.splitInTime(at: splitRel)
            let (markL, markR) = original.markers.splitInTime(at: splitRel)
            let left = original.derivedCopy(
                id: original.id, startTime: original.startTime, duration: splitRel,
                lane: original.lane,
                fadeIn: min(original.fadeIn, splitRel), fadeOut: 0,
                fadeOutCurve: Self.freshCutCurve,
                plugins: copiedPlugins(of: capturedOriginal),
                instruments: copiedInstruments(of: capturedOriginal),   // E6
                sends: copiedSends(of: capturedOriginal),
                automation: autoL,
                markers: markL,
                comments: leftNotes,
                araSource: .some(copiedARASource(of: capturedOriginal)),
                kind: .group(children: leftChildren, isExpanded: isExpanded)
            )
            var right = original.derivedCopy(
                id: rightID, startTime: splitTime, duration: original.duration - splitRel,
                lane: original.lane,
                fadeIn: 0, fadeOut: min(original.fadeOut, original.duration - splitRel),
                fadeInCurve: Self.freshCutCurve,
                plugins: copiedPlugins(of: capturedOriginal),
                instruments: copiedInstruments(of: capturedOriginal),   // E6
                sends: copiedSends(of: capturedOriginal),
                automation: autoR,
                markers: markR,
                comments: rightNotes,
                araSource: .some(copiedARASource(of: capturedOriginal)),
                kind: .group(children: rightChildren, isExpanded: isExpanded)
            )
            // IN/OUT bounds rebased on the new start: the loop resumes in phase
            // (@see loopedGroupRightHalf).
            if let looped {
                right.loopRangeStart = looped.loopStart
                right.loopRangeEnd   = looped.loopEnd
            }

            if let parent {
                // Reinsertion into the parent: addChild handles the model AND the recursive
                // engine sync (a nested folder + its descendants).
                addChild(left,  toGroupID: parent.id)
                addChild(right, toGroupID: parent.id)
            } else {
                items.append(left)
                items.append(right)
                syncAdd(left)
                syncAdd(right)
            }
            isDirty = true
            // The group's own solo goes to its right half; a soloed DESCENDANT (a child soloed on
            // its own) goes to its right-hand fragment, which `rightIDMap` names (origin → copy).
            var soloPairs: [(from: UUID, to: UUID)] = [(id, rightID)]
            for (from, to) in rightIDMap { soloPairs.append((from, to)) }
            inheritSolo(soloPairs)
            return rightID
        }

        return nil
    }
}
