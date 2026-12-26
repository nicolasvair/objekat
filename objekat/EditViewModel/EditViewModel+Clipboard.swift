import Foundation

// MARK: - Clipboard

/// The five clipboards of the editor — each keeps its own shape; `Workspace` only follows WHICH TAB
/// each was last filled in (@see `EditViewModel.clipboardDidChangeHook`).
enum ClipboardKind: Hashable {
    case objects, midiNotes, automation, plugins, sends
}

struct ClipboardContent {
    var clips: [SoundObject]
    var originTime: Double
    var originLane: Int    // the display lane of the first item
    var selectionDuration: Double?
    var lanes: Set<Int>?   // the display lanes of the time selection
    /// The FREE comments copied (those of the timeline, or of a group that is not itself copied).
    /// The comments of a copied group travel inside `clips[*].comments`, with the group.
    var comments: [TimelineComment] = []
}

extension EditViewModel {

    // MARK: - Unified placement helpers

    /// The visual row a BASE lane is drawn on: every zone unfolded inline above it — an open
    /// group's children, an open piano roll, the automation bands — pushes it down by its
    /// `expandedSpan`.
    ///
    /// It lives HERE, in the view-model, rather than in the view that draws with it, for two
    /// reasons. It is the exact inverse of `baseLaneForDisplay` just below, and two inverses that
    /// do not count the same amount is this project's oldest recurring bug — side by side they
    /// cannot drift. And the command API answers with it (`comment.list`'s `display_lane`), which
    /// is what lets a script with no screen check that a comment follows its lane when a group
    /// opens.
    func displayLane(forBase baseLane: Int) -> Int {
        baseLane + items.reduce(0) { $0 + ($1.lane < baseLane ? $1.expandedSpan : 0) }
    }

    /// Converts a display lane into a base lane by counting the extra lanes reserved above it.
    ///
    /// This is the INVERSE of `displayLane(for:)` (display = base + Σ expandedSpan of the lanes < base).
    /// The two MUST count the same amount, otherwise the there-and-back mapping is wrong.
    /// A historic bug: only the `childLaneCount` of expanded groups was counted here, forgetting
    /// the other zones unfolded inline (a MIDI clip with the piano roll open = `pianoRollLaneSpan`).
    /// The consequence: an object dropped UNDER an open MIDI clip fell `pianoRollLaneSpan` (=2)
    /// lanes too low, because the piano roll's sub-lanes were not subtracted on the way back.
    /// `expandedSpan` unifies group + MIDI (see SoundObject.expandedSpan), exactly like
    /// `displayLane(for:)` and `buildLaneEntries`.
    ///
    /// One pass over `items` (the spans summed per lane, then a running prefix), not one pass per
    /// candidate row: the old `reduce` per row made a paste K × rows × N (audit perf 2026-11-16,
    /// item 1). Same arithmetic: extra(b) = Σ expandedSpan of the items whose lane < b.
    func baseLaneForDisplay(_ target: Int) -> Int {
        baseLaneMapper()(target)
    }

    /// `baseLaneForDisplay` with its table read ONCE: for a caller converting many rows while
    /// `items` does not move (a paste plans every target before laying anything down).
    func baseLaneMapper() -> (Int) -> Int {
        let rowLimit = 512
        var below = 0                                        // lanes < 0 count for every b ≥ 0
        var spanAt = [Int](repeating: 0, count: rowLimit)
        for item in items {
            let span = item.expandedSpan
            guard span != 0 else { continue }
            if item.lane < 0 { below += span } else if item.lane < rowLimit { spanAt[item.lane] += span }
        }
        return { target in
            var extra = below
            var b = 0
            while b < rowLimit {
                if b + extra >= target { return b }
                extra += spanAt[b]                           // lane b now lies above row b + 1
                b += 1
            }
            return b
        }
    }

    /// Where ONE pasted item lands: the group that receives it (nil = top level) and its lane in
    /// that container's own frame. Shared by `paste()` and `pasteCrossProjectPlan`, so the two
    /// paths cannot disagree on the rule.
    ///
    /// The rule: the paste TARGET is the lane the batch's first row lands on (`anchorDL`). When it
    /// falls inside an open group, the WHOLE batch goes into that group — a clipboard of N lanes
    /// dropped on a group's last sub-lane used to leave lane 1 inside and spill lanes 2…N onto the
    /// parent's rows (or onto the next group's header). Rows past the group's current span are
    /// legitimate sub-lanes: `childLaneCount` derives from the children, so the span grows by
    /// itself. An item whose own row falls inside a group NESTED in the target one still goes into
    /// that innermost group, as it always did. With no group under the anchor, nothing changes.
    ///
    /// `baseLane`: a `baseLaneMapper()` the caller built once for a whole batch (default: built here).
    /// Only the entries showing their children inline are read from `snapshot`, so a caller placing
    /// many items may pass `snapshot.filter(\.item.showsChildrenInline)` once instead of the whole list.
    func pastePlacement(targetDL: Int, anchorDL: Int, snapshot: [LaneEntry],
                        baseLane: ((Int) -> Int)? = nil) -> (groupID: UUID?, lane: Int) {
        func innermost(_ dl: Int) -> LaneEntry? {
            snapshot
                .filter { e in
                    guard e.item.showsChildrenInline else { return false }
                    return dl >= e.displayLane + 1 && dl <= e.displayLane + e.item.childLaneCount
                }
                .max(by: { $0.displayLane < $1.displayLane })
        }
        let own = innermost(targetDL)
        guard let anchorGroup = innermost(anchorDL) else {
            if let g = own { return (g.item.id, targetDL - (g.displayLane + 1)) }
            return (nil, (baseLane ?? baseLaneMapper())(targetDL))
        }
        if let g = own, isSelfOrDescendant(g.item.id, of: anchorGroup.item.id) {
            return (g.item.id, targetDL - (g.displayLane + 1))
        }
        return (anchorGroup.item.id, max(0, targetDL - (anchorGroup.displayLane + 1)))
    }

    /// Places a clip (absolute startTime, lane = a display lane) according to `snapshot`'s state.
    /// - If the display lane falls inside the child range of an expanded group → addChild.
    /// - Otherwise → add top-level with the corresponding base lane.
    /// `excludingGroups`: groups forbidden as a target (anti-cycle when an existing item
    /// is being replaced — a group must not land inside itself or a descendant).
    /// Returns the clip as it was placed (its final coordinates).
    @discardableResult
    func placeClip(_ clip: SoundObject, snapshot: [LaneEntry],
                   excludingGroups: Set<UUID> = []) -> SoundObject {
        let targetDL       = clip.lane
        let targetAbsStart = clip.startTime

        // The INNERMOST expanded group whose child range contains the target display lane.
        let groupEntry = snapshot
            .filter { e in
                guard e.item.showsChildrenInline,
                      !excludingGroups.contains(e.item.id) else { return false }
                return targetDL >= e.displayLane + 1
                    && targetDL <= e.displayLane + e.item.childLaneCount
            }
            .max(by: { $0.displayLane < $1.displayLane })

        var placed = clip
        if let gEntry = groupEntry {
            placed.lane      = targetDL - (gEntry.displayLane + 1)
            placed.startTime = targetAbsStart
            addChild(placed, toGroupID: gEntry.item.id)
        } else {
            placed.lane      = baseLaneForDisplay(targetDL)
            placed.startTime = targetAbsStart
            add(placed)
        }
        return placed
    }

    // MARK: - Deep copy (new UUIDs, recursively)

    /// A copy for an alt-drag: a copied group is folded (simpler to handle/display).
    func makeAltCopy(_ item: SoundObject, startTime: Double, lane: Int) -> SoundObject {
        var copy = makeCopy(item, startTime: startTime, lane: lane)
        if case .group(let children, _) = copy.kind {
            copy.kind = .group(children: children, isExpanded: false)
        }
        return copy
    }

    /// A deep copy (a new id) through `derivedCopy`: the copy inherits ALL the mix/routing/identity
    /// attributes (sends, chain gains, baseBPM, consolidated link…) — a copy
    /// of a consolidated instance stays an instance of the same definition.
    /// The sends INTERNAL to the sub-tree are rewired onto the copies (@see remappingSends).
    func makeCopy(_ item: SoundObject, startTime: Double, lane: Int) -> SoundObject {
        var idMap: [UUID: UUID] = [:]
        let copy = makeCopy(item, startTime: startTime, lane: lane, idMap: &idMap)
        return Self.remappingSends(copy, using: idMap)
    }

    /// The same copy, but one that FEEDS an `origin → copy` table instead of rewriting the sends.
    /// To be used for a BATCH (paste, multiple duplication): the table must cover the whole batch
    /// before the rewriting, since a sender and the aux it aims at may be two distinct items.
    /// The caller finishes with `remappingSends` on each copy.
    func makeCopy(_ item: SoundObject, startTime: Double, lane: Int,
                  idMap: inout [UUID: UUID]) -> SoundObject {
        let copy: SoundObject
        switch item.kind {
        case .clip(let fp, let so, let fd, let sr, let rev):
            copy = item.derivedCopy(
                startTime: startTime, duration: item.duration, lane: lane,
                fadeIn: item.fadeIn, fadeOut: item.fadeOut,
                plugins: copiedPlugins(of: item),
                sends: copiedSends(of: item),
                araSource: .some(copiedARASource(of: item)),
                kind: .clip(filePath: fp, sourceOffset: so, fileDuration: fd,
                            speedRatio: sr, isReversed: rev)
            )
        case .midiClip(let notes, let lengthBeats):
            copy = item.derivedCopy(
                startTime: startTime, duration: item.duration, lane: lane,
                fadeIn: item.fadeIn, fadeOut: item.fadeOut,
                plugins: copiedPlugins(of: item),
                instruments: copiedInstruments(of: item),
                sends: copiedSends(of: item),
                // Fresh note ids: without them, the copy and the original shared the identity
                // of every note — selecting then transposing / deleting in one of them
                // did it in ALL of them. @see EditViewModel.freshNoteIDs
                araSource: .some(copiedARASource(of: item)),
                kind: .midiClip(notes: Self.freshNoteIDs(notes), lengthBeats: lengthBeats)
            )
        case .aux:
            copy = item.derivedCopy(
                startTime: startTime, duration: item.duration, lane: lane,
                fadeIn: item.fadeIn, fadeOut: item.fadeOut,
                plugins: copiedPlugins(of: item),
                sends: copiedSends(of: item),
                araSource: .some(copiedARASource(of: item)),
                kind: .aux
            )
        case .group(let children, let isExpanded):
            let dt = startTime - item.startTime
            var copiedChildren: [SoundObject] = []
            copiedChildren.reserveCapacity(children.count)
            for child in children {
                copiedChildren.append(makeCopy(child, startTime: child.startTime + dt,
                                               lane: child.lane, idMap: &idMap))
            }
            copy = item.derivedCopy(
                startTime: startTime, duration: item.duration, lane: lane,
                fadeIn: item.fadeIn, fadeOut: item.fadeOut,
                plugins: copiedPlugins(of: item),
                instruments: copiedInstruments(of: item),   // a group's own instrument travels with it (E6)
                sends: copiedSends(of: item),
                // The notes of the group go with it, carried by the same `dt` as its children (they
                // are absolute like them) and under fresh ids: a selection names a comment by id.
                comments: item.copiedComments(shiftedBy: dt),
                araSource: .some(copiedARASource(of: item)),
                kind: .group(children: copiedChildren, isExpanded: isExpanded)
            )
        }
        idMap[item.id] = copy.id
        return copy
    }

    /// `plugins` with every sidechain key whose source is in `idMap` pointed at its copy — leaves,
    /// the voices of a rack, the instances of an FX link block, recursively.
    static func remappingSidechain(in plugins: [ObjectPlugin], using idMap: [UUID: UUID]) -> [ObjectPlugin] {
        plugins.map { p in
            var q = p
            if let sc = q.sidechain, let mapped = idMap[sc.sourceID] { q.sidechain = SidechainSource(sourceID: mapped) }
            if var rack = q.rack {
                rack.voices = rack.voices.map { remappingSidechain(in: $0, using: idMap) }
                q.rack = rack
            }
            if var block = q.fxBlock {
                block.plugins = remappingSidechain(in: block.plugins, using: idMap)
                q.fxBlock = block
            }
            return q
        }
    }

    /// Rewrites the sends of a copied sub-tree: a send that aimed at an object PRESENT in the
    /// table now aims at its copy. What is not in it — an aux left outside — is
    /// left as it is: the send stays valid there as long as the sender is its sibling.
    ///
    /// Without this pass, duplicating a group that holds its own aux gave a copy whose
    /// children went on feeding the ORIGINAL's aux — a send the engine refuses
    /// to wire (nothing crosses a container's boundary, @see canRouteSend), hence a silent aux
    /// in the copy and a send scheme to redo by hand.
    static func remappingSends(_ obj: SoundObject, using idMap: [UUID: UUID]) -> SoundObject {
        guard !idMap.isEmpty else { return obj }
        var o = obj
        for i in o.sends.indices {
            if let mapped = idMap[o.sends[i].auxID] { o.sends[i].auxID = mapped }
        }
        // The send CURVES aim at the aux by identifier too: without this, the send
        // rewired onto the aux's copy ended up driven by a curve left on the
        // original — hence no longer driven at all.
        o.automation = o.automation.map {
            AutomationLane(param: $0.param.remappingAux(using: idMap), points: $0.points)
        }
        o.automationTouchOrder = o.automationTouchOrder.map { $0.remappingAux(using: idMap) }
        // A sidechain key names its source by identifier too: a duplicated bass keyed by a duplicated
        // kick must follow the copy (a source OUTSIDE the batch keeps its key — the same project).
        o.plugins = remappingSidechain(in: o.plugins, using: idMap)
        o.instruments = remappingSidechain(in: o.instruments, using: idMap)
        if case .group(let children, let isExpanded) = o.kind {
            o.kind = .group(children: children.map { remappingSends($0, using: idMap) },
                            isExpanded: isExpanded)
        }
        return o
    }

    // MARK: - Copy / Cut / Paste

    /// Copies the selected items into the clipboard.
    /// Always stores (absStart, displayLane) — a uniform space, with no knowledge of the group.
    func copySelected() {
        guard !selectedIDs.isEmpty || !selectedCommentIDs.isEmpty else { return }
        sendClipboardIsLive = false     // a newer copy: ⌘V no longer means the sends

        // The content root of an open consolidated object is not copied alone (E7); the stage is,
        // as the CLOSED instance it stands for (@see itemsFoldingOpenSessions).
        let entries = laneEntries.filter { effectiveSelectedIDs.contains($0.item.id)
                                           && !sessionContentRootIDs.contains($0.item.id) }
        // The comments selected beside the objects (a mixed selection) or alone: the free ones are
        // copied here, those of a copied group travel inside it.
        let notes = selectedFreeCommentsForCopy(copiedObjectIDs: Set(entries.map(\.item.id)))
        guard !entries.isEmpty || !notes.isEmpty else { return }

        // The plugin state (stateXML) is frozen NOW: for a cut→paste, the original
        // engine instances will be destroyed before the paste, so copiedPlugins' live
        // capture would fail and the fallback onto this frozen stateXML is needed.
        let clips = entries.map { entry -> SoundObject in
            var abs = withCapturedPluginStates(folded(entry.item))
            abs.startTime = entry.absStart
            abs.lane      = entry.displayLane
            return abs
        }

        clipboard = ClipboardContent(
            clips: clips,
            originTime: (clips.map(\.startTime) + notes.map(\.startTime)).min()!,
            originLane: (clips.map(\.lane) + notes.map(\.lane)).min()!,
            selectionDuration: nil,
            lanes: nil,
            comments: notes
        )
        // Tabs INC2: lets `Workspace` hoist this clipboard, with its origin context, into its own
        // cross-project record — a no-op outside a multi-tab session (nil hook).
        clipboardDidChangeHook?(.objects)
    }

    func cutSelected() {
        guard !selectedIDs.isEmpty || !selectedCommentIDs.isEmpty else { return }
        copySelected()
        // The comments selected go too, in the same step (the caller's `edit` holds the one undo).
        // Read BEFORE the objects go: removing them prunes the selection.
        let notes = selectedCommentIDs
        if !selectedIDs.isEmpty { removeSelected() }
        for id in notes { _ = removeComment(id: id, pushesUndo: false) }
    }

    /// Pastes the clipboard.
    /// - With no time selection: the same lanes, at the cursor's position.
    /// - With a time selection: the selection's lanes (preserving the relative offsets),
    ///   starting from the beginning of the selection.
    func paste() {
        // Tabs INC2: a paste aimed at a DIFFERENT tab than the one the clipboard was copied from
        // goes through `CrossProjectImport` instead — `Workspace` alone knows whether that is the
        // case, hence the hook. Intra-project paste (the ordinary case, no hook or the hook
        // declining) is UNCHANGED below.
        if crossProjectPasteHook?() == true { return }
        guard let cb = clipboard, !cb.clips.isEmpty || !cb.comments.isEmpty else { return }
        copyingPlugins(of: cb.clips) {
            guard settleCopiedPlugins() else { return }
            pasteSettled(cb)
        }
    }

    /// `paste()` once the plugins' question is answered.
    private func pasteSettled(_ cb: ClipboardContent) {
        restoreTrashedFiles(forItems: cb.clips)   // @see EditViewModel+DiskCleanup
        let snapshot = laneEntries

        // The time anchor and the lane shift according to the state of the selection
        let pasteTime: Double
        let laneShift: Int

        if let sel = timeSelection {
            pasteTime = sel.timeRange.lowerBound
            laneShift = (sel.lanes.min() ?? cb.originLane) - cb.originLane
        } else {
            pasteTime = cursorPosition
            laneShift = caretLane.map { $0 - cb.originLane } ?? 0
        }

        typealias PasteTarget = (copy: SoundObject, groupID: UUID?, lane: Int)
        var targets: [PasteTarget] = []
        var maxAbsEnd = pasteTime
        // What is pasted is laid down anew, so every pasted object is floored at 0 whatever the
        // original started at (@see ZeroFloor, R1); its descendants follow it. The paste point is
        // never before 0, so this only holds the rule.
        let pasteDt = ZeroFloor.clampedDelta(
            starts: (cb.clips.map(\.startTime) + cb.comments.map(\.startTime))
                .map { (absStart: $0, startedNegative: false, crossedZero: false) },
            proposedDelta: pasteTime - cb.originTime)
        // The origin → copy table of the WHOLE batch: an aux pasted at the same time as its senders
        // must receive from them, not stay plugged into the original aux (@see remappingSends).
        var idMap: [UUID: UUID] = [:]
        // Read once for the whole batch: nothing is laid down before every target is planned.
        let openGroups = snapshot.filter(\.item.showsChildrenInline)
        let baseLane = baseLaneMapper()

        for src in cb.clips {
            let newAbsStart = src.startTime + pasteDt
            let targetDL    = src.lane + laneShift
            let copy        = makeCopy(src, startTime: newAbsStart, lane: targetDL, idMap: &idMap)
            maxAbsEnd       = max(maxAbsEnd, newAbsStart + src.duration)

            let spot = pastePlacement(targetDL: targetDL, anchorDL: cb.originLane + laneShift,
                                      snapshot: openGroups, baseLane: baseLane)
            targets.append((copy, spot.groupID, spot.lane))
        }

        // An instrument group takes no audio, no aux, no second instrument (E5): the whole paste is refused, whole.
        // (A comment is no sound: it is not asked about.)
        if refusesAdding(targets: targets.map { t in var o = t.copy; o.lane = t.lane; return (o, t.groupID) }) { return }

        // The comments' places, read on the display as it is NOW — before the objects below move the rows.
        let notePlan = planCommentPaste(cb.comments, dt: pasteDt, laneShift: laneShift,
                                        anchorDL: cb.originLane + laneShift, snapshot: snapshot)
        for c in cb.comments { maxAbsEnd = max(maxAbsEnd, c.startTime + pasteDt + c.duration) }

        var allPasted: [SoundObject] = []
        batchItemsMutation {
            for (copy, groupID, lane) in targets {
                var placed = Self.remappingSends(copy, using: idMap)
                placed.lane = lane
                if let gid = groupID { addChild(placed, toGroupID: gid) } else { add(placed) }
                allPasted.append(placed)
            }
        }
        // A sender added BEFORE the aux it aims at could not be wired along the way: the
        // final reconciliation catches the order up (it is idempotent).
        resyncAllSends()

        // The "one infinite per row" rule: an infinite pasted onto a lane that already has one
        // becomes an ordinary bounded bus again.
        sanitizeInfiniteConflicts(newlyPlaced: allPasted.map(\.id))

        for obj in allPasted { resolveOverlaps(for: obj.id) }
        let pastedNotes = layCommentPlan(notePlan)
        // What was pasted is what is selected: the objects and, beside them, the comments — except
        // under a time selection, which owns ⌫ and the copies of its zone (comments included).
        selectLaid(objects: Set(allPasted.map(\.id)),
                   comments: cb.selectionDuration == nil ? pastedNotes : [])

        if let dur = cb.selectionDuration {
            let end = pasteTime + dur
            seekRequest   = end
            timeSelection = TimeSelection(
                timeRange: pasteTime...end,
                lanes: cb.lanes.map { Set($0.map { $0 + laneShift }) } ?? [cb.originLane + laneShift]
            )
        } else {
            seekRequest   = maxAbsEnd
            timeSelection = nil
        }
    }

    // MARK: - Time selection

    /// The fragments the time selection carries off. A bound falling INSIDE an object cuts it, so
    /// the fragment's edge there is one the selection has just opened: no fade, and no SHAPE
    /// either (@see freshCutCurve). A bound falling exactly on the object's own edge takes that
    /// edge as it stands, fade and curve — which is what the two ternaries say, on each field.
    func makeTimeSelectionFragments(lo: Double, hi: Double, lanes: Set<Int>) -> [SoundObject] {
        makeTimeSelectionFragmentsCapturing(lo: lo, hi: hi, lanes: lanes).fragments
    }

    /// The same fragments, and the groups they took WHOLE: what such a group carries (its comments
    /// included) is in its fragment, so the zone's FREE comments are the ones no taken group holds
    /// (@see timeSelectionComments).
    /// `skipping`: groups that give NO fragment (nor their content): a duplicate that joins them
    /// copies inside them instead (@see EditViewModel+TimeJoin). They count as captured.
    /// `forLater`: the fragments are copied again when they are laid (@see `fragmentsKeepPlugins`).
    func makeTimeSelectionFragmentsCapturing(lo: Double, hi: Double, lanes: Set<Int>,
                                             skipping: Set<UUID> = [], forLater: Bool = false)
        -> (fragments: [SoundObject], captured: Set<UUID>) {
        fragmentsKeepPlugins = forLater
        defer { fragmentsKeepPlugins = false }
        var capturedGroupIDs: Set<UUID> = []
        var fragments: [SoundObject] = []

        for rawEntry in laneEntries {
            guard lanes.contains(rawEntry.displayLane) else { continue }
            // An infinite bus gives NO fragment: it spans the whole project, so a zone is never a
            // passage OF it (its stored window is a leftover nobody sees — reading it made a second
            // bus, on a row of its own, whenever the zone happened to meet it). Not captured either:
            // its children shown on the zone's rows are fragments of their own. A FOLDED infinite
            // group shows none: `duplicateSelected` copies its content inside it.
            if rawEntry.item.isInfiniteBus { continue }
            // An open stage / a mirror is a CLOSED instance for whatever leaves the session: it
            // becomes a clip here (a fragment of it), and its content below is skipped.
            var entry = rawEntry
            if let closed = closedFormIfOpenOrNil(rawEntry.item) {
                entry = LaneEntry(displayLane: rawEntry.displayLane, item: closed, absStart: rawEntry.absStart,
                                  depth: rawEntry.depth, parentID: rawEntry.parentID,
                                  expandedSpan: rawEntry.expandedSpan)
                capturedGroupIDs.insert(rawEntry.item.id)
            }
            let s = entry.absStart
            let e = s + entry.item.duration
            guard s < hi && e > lo else { continue }
            // A bound a few ulp past an edge is not matter: the neighbour only TOUCHES the zone
            // (@see SliverFloor — the 18 December 2026 invisible, audible kicks).
            guard !SliverFloor.merelyTouches(s: s, e: e, lo: lo, hi: hi) else { continue }
            // Excluded if ANY ancestor has already been captured (the recursive group fragment).
            var ancestor = parentGroup(for: entry.item.id)
            var coveredByAncestor = false
            while let a = ancestor {
                if capturedGroupIDs.contains(a.id) { coveredByAncestor = true; break }
                ancestor = parentGroup(for: a.id)
            }
            if coveredByAncestor { continue }
            if skipping.contains(entry.item.id) { capturedGroupIDs.insert(entry.item.id); continue }

            let fragStart = max(s, lo)
            let fragEnd   = min(e, hi)
            // The fragment starts at `fragStart` whereas the matter, for its part, has not moved:
            // its curves rebase on that new start, exactly like the MIDI notes
            // just below (@see AutomationLane.shifted). A fragment starting at the object's
            // edge → a null shift.
            let fragAutomation = entry.item.automation.shiftedInTime(by: -(fragStart - s))
            let fragMarkers    = entry.item.markers.shiftedInTime(by: -(fragStart - s))

            switch entry.item.kind {

            case .clip(let fp, let so, let fd, let sr, let rev):
                // The consolidated link is ALWAYS kept (even trimmed): any piece of an
                // instance stays linked to its definition (consistent with the split).
                var frag = entry.item.derivedCopy(
                    startTime: fragStart, duration: fragEnd - fragStart,
                    lane: entry.displayLane,
                    fadeIn:  fragStart == s ? entry.item.fadeIn  : 0,
                    fadeOut: fragEnd   == e ? entry.item.fadeOut : 0,
                    fadeInCurve:  fragStart == s ? entry.item.fadeInCurve  : Self.freshCutCurve,
                    fadeOutCurve: fragEnd   == e ? entry.item.fadeOutCurve : Self.freshCutCurve,
                    plugins: copiedPlugins(of: entry.item),
                    sends: copiedSends(of: entry.item),
                    automation: fragAutomation,
                    markers: fragMarkers,
                    araSource: .some(copiedARASource(of: entry.item)),
                    kind: .clip(filePath: fp, sourceOffset: so + (fragStart - s) * sr,
                                fileDuration: fd, speedRatio: sr, isReversed: rev)
                )
                // A LOOPING clip's fragment is the same pattern seen through another window: the
                // IN/OUT bounds follow the fragment's start with the offset (@see loopAnchoredRetrim).
                // Read from the entry's ABSOLUTE start `s` (the frame `fragStart` lives in).
                var whole = entry.item
                whole.startTime = s
                if fragStart != s, let w = loopAnchoredRetrim(whole, newStart: fragStart) {
                    adopt(w, in: &frag)
                }
                fragments.append(frag)

            case .midiClip:
                // The same semantics as audio clips: the fragment is the same matter seen through a
                // shorter window — it plays the selection, and pulling its edges out gives the rest
                // of the clip back (@see midiPiece).
                let piece = midiPiece(of: entry.item, from: fragStart - s, to: fragEnd - s, freshIDs: true)
                var frag = entry.item.derivedCopy(
                    startTime: fragStart, duration: fragEnd - fragStart,
                    lane: entry.displayLane,
                    fadeIn:  fragStart == s ? entry.item.fadeIn  : 0,
                    fadeOut: fragEnd   == e ? entry.item.fadeOut : 0,
                    fadeInCurve:  fragStart == s ? entry.item.fadeInCurve  : Self.freshCutCurve,
                    fadeOutCurve: fragEnd   == e ? entry.item.fadeOutCurve : Self.freshCutCurve,
                    plugins: copiedPlugins(of: entry.item),
                    instruments: copiedInstruments(of: entry.item),
                    sends: copiedSends(of: entry.item),
                    automation: fragAutomation,
                    markers: fragMarkers,
                    araSource: .some(copiedARASource(of: entry.item)),
                    kind: .midiClip(notes: piece.notes, lengthBeats: piece.lengthBeats)
                )
                adopt(piece, in: &frag)
                fragments.append(frag)

            case .aux:
                fragments.append(entry.item.derivedCopy(
                    startTime: fragStart, duration: fragEnd - fragStart,
                    lane: entry.displayLane,
                    fadeIn:  fragStart == s ? entry.item.fadeIn  : 0,
                    fadeOut: fragEnd   == e ? entry.item.fadeOut : 0,
                    fadeInCurve:  fragStart == s ? entry.item.fadeInCurve  : Self.freshCutCurve,
                    fadeOutCurve: fragEnd   == e ? entry.item.fadeOutCurve : Self.freshCutCurve,
                    plugins: copiedPlugins(of: entry.item),
                    sends: copiedSends(of: entry.item),
                    automation: fragAutomation,
                    markers: fragMarkers,
                    araSource: .some(copiedARASource(of: entry.item)),
                    kind: .aux
                ))

            case .group(let children, let isExpanded):
                capturedGroupIDs.insert(entry.item.id)
                // Plugin states captured over the WHOLE sub-tree (copiedPlugins' stateXML
                // fallback at paste time, the engine instances being destroyed at cut time).
                let capturedChildren: [SoundObject] = {
                    if case .group(let c, _) = withCapturedPluginStates(entry.item).kind { return c }
                    return children
                }()
                // The content is CUT at the fragment's bounds, by the cut's own
                // functions (@see windowedSubtree/splitSubtree): what the fragment carries off
                // is exactly what the selection showed. A non-destructive windowing — whole
                // children, kept outside the folder's bounds — gave a copied group whose
                // content lived beside its window.
                //
                // Except for a LOOPING group: it no longer has an edge, its window is a porthole
                // onto a repeating pattern. The selection there almost always falls in a repeat,
                // hence AFTER the content — trimming it would have left it empty. The fragment is then
                // ANOTHER porthole onto the same pattern: the content copied, shifted onto the repeat
                // under way, the IN/OUT bounds rebased on the fragment's start. Exactly what
                // cutting a looping group does (@see loopedGroupRightHalf).
                var idMap: [UUID: UUID] = [:]
                let looped = loopedGroupRightHalf(entry.item, children: capturedChildren,
                                                  at: fragStart, idMap: &idMap)
                let fragChildren = (looped?.children
                    ?? windowedSubtree(capturedChildren, from: fragStart, to: fragEnd, idMap: &idMap))
                    .map { Self.remappingSends($0, using: idMap) }
                var frag = entry.item.derivedCopy(
                    startTime: fragStart, duration: fragEnd - fragStart,
                    lane: entry.displayLane,
                    fadeIn:  fragStart == s ? entry.item.fadeIn  : 0,
                    fadeOut: fragEnd   == e ? entry.item.fadeOut : 0,
                    fadeInCurve:  fragStart == s ? entry.item.fadeInCurve  : Self.freshCutCurve,
                    fadeOutCurve: fragEnd   == e ? entry.item.fadeOutCurve : Self.freshCutCurve,
                    plugins: copiedPlugins(of: entry.item),
                    instruments: copiedInstruments(of: entry.item),   // E6
                    sends: copiedSends(of: entry.item),
                    automation: fragAutomation,
                    markers: fragMarkers,
                    // The comments that START in the zone, whole and under fresh ids (a pasted
                    // copy moves them by `makeCopy`'s own shift). A LOOPING group's fragment is
                    // another porthole onto the same pattern: it gets a shifted copy of them all.
                    comments: looped?.comments ?? entry.item.comments.inSpan(lo, hi).withFreshIDs,
                    araSource: .some(copiedARASource(of: entry.item)),
                    kind: .group(children: fragChildren, isExpanded: isExpanded)
                )
                if let looped {
                    frag.loopRangeStart = looped.loopStart
                    frag.loopRangeEnd   = looped.loopEnd
                }
                fragments.append(frag)
            }
        }
        return (fragments, capturedGroupIDs)
    }

    /// Copies the fragments in the time selection (display lanes).
    func copyTimeSelection() {
        guard let sel = timeSelection else { return }
        sendClipboardIsLive = false     // a newer copy: ⌘V no longer means the sends
        let lo = sel.timeRange.lowerBound
        let hi = sel.timeRange.upperBound
        let (fragments, captured) = makeTimeSelectionFragmentsCapturing(lo: lo, hi: hi, lanes: sel.lanes, forLater: true)
        // The zone's FREE comments travel in the clipboard beside the fragments (the ones a taken
        // group carries are in its fragment): a zone over notes alone is a copy like any other.
        let notes = Self.clipboardComments(
            timeSelectionCommentParts(lo: lo, hi: hi, lanes: sel.lanes, capturedGroupIDs: captured))
        guard !fragments.isEmpty || !notes.isEmpty else { return }
        clipboard = ClipboardContent(
            clips: fragments,
            originTime: lo,
            originLane: sel.lanes.min()!,
            selectionDuration: hi - lo,
            lanes: sel.lanes,
            comments: notes
        )
        // Tabs INC2: a zone is hoisted exactly as an object copy is — without this, a zone copied
        // here left the cross-tab record stale (or empty): a brand-new tab pasted nothing, or the
        // OLD objects of an earlier copy. The fragments are already cold (`copiedPlugins` captured
        // their state, the bins of a run are in `fxLinks`).
        clipboardDidChangeHook?(.objects)
    }

    /// ⌘X over a time selection. The question to the mappings (@see EditViewModel+MappingCut) comes BEFORE the copy: a
    /// cancelled cut must not have put anything on the clipboard.
    func cutTimeSelection(mappingOnCut: MappingCutChoice? = nil) {
        guard let sel = timeSelection else { return }
        mappingCutGesture(bothSurvive: carveSplitCandidates(lo: sel.timeRange.lowerBound, hi: sel.timeRange.upperBound,
                                                            lanes: sel.lanes),
                          override: mappingOnCut) {
            copyTimeSelection()
            deleteTimeSelection()
        }
    }

    /// Deletes the content of the time selection (with no copy to the clipboard). A hole pierced INSIDE an object a mapping is
    /// aimed at leaves two pieces and asks which one the mapping goes with (@see EditViewModel+MappingCut).
    func deleteTimeSelection(mappingOnCut: MappingCutChoice? = nil) {
        guard let sel = timeSelection else { return }
        mappingCutGesture(bothSurvive: carveSplitCandidates(lo: sel.timeRange.lowerBound, hi: sel.timeRange.upperBound,
                                                            lanes: sel.lanes),
                          override: mappingOnCut) {
            let lo = sel.timeRange.lowerBound, hi = sel.timeRange.upperBound
            // The notes the zone hollows out are cut with the matter: the FREE ones here (read before
            // anything moves), those a carved group carries inside `carveTimeRange`. The ripple
            // calls `carveTimeRange` alone and has its own rule for the free ones (@see
            // EditViewModel+Ripple), so this half stays out of it.
            let carvedGroups = Set(carveAffectedEntries(lo: lo, hi: hi, lanes: sel.lanes)
                .filter { $0.item.isGroup }.map(\.item.id))
            // Cut like objects: wholly inside they go, over an edge they are cropped, round the range split.
            let cut = timeSelectionOverlappingComments(lo: lo, hi: hi, lanes: sel.lanes,
                                                       capturedGroupIDs: carvedGroups)
            pushUndo()
            guard carveTimeRange(lo: lo, hi: hi, lanes: sel.lanes) || !cut.isEmpty else {
                dropUndoPoint()
                return
            }
            for d in cut { carveComment(id: d.comment.id, lo: lo, hi: hi) }
            selectedIDs   = []
            timeSelection = nil
            isDirty       = true
        }
    }

    /// Hollows the range [lo, hi] out of the given DISPLAY lanes and returns whether it took
    /// anything. It is `deleteTimeSelection`'s matter-removing half, taken out so that the
    /// RIPPLE can reuse it before closing the gap (@see EditViewModel+Ripple) — it pushes no
    /// undo of its own and touches neither the selection nor `isDirty`: the caller owns the
    /// transaction.
    ///
    /// An infinite bus is never carved: it has no start and no end (it spans the whole project by
    /// definition), so a time selection can neither shorten, split nor remove it. Its finite
    /// children, when the selection covers them, are carved like any object.
    @discardableResult
    func carveTimeRange(lo: Double, hi: Double, lanes: Set<Int>, excluding: Set<UUID> = []) -> Bool {
        // `excluding`: groups the caller takes the span out of itself (joined, @see EditViewModel+TimeJoin) —
        // removed AFTER the ancestor filter, so their content is left alone too.
        let affected = carveAffectedEntries(lo: lo, hi: hi, lanes: lanes).filter { !excluding.contains($0.item.id) }
        guard !affected.isEmpty else { return false }

        for entry in affected {
            let id = entry.item.id
            let s  = entry.absStart
            let e  = s + entry.item.duration
            guard find(id: id) != nil else { continue }

            // A LOOPING group: its window is a porthole onto a repeating pattern, not an
            // edge. Removing the selection therefore cuts NOTHING of its content — only the porthole is moved
            // or narrowed, exactly as with the cut (@see loopedGroupRightHalf).
            // Without this, a selection laid in a repeat (the common case: it falls after the
            // content) emptied the group.
            let porthole = isLoopedGroupPorthole(entry.item)
            // An edge within the float's noise of a bound counts as ON it: a piece of ~1e-16 s
            // kept on either side would be an invisible object (@see SliverFloor).
            let headIn = s >= lo - SliverFloor.duration
            let tailIn = e <= hi + SliverFloor.duration

            if headIn && tailIn {
                remove(id: id)

            } else if !headIn && tailIn {
                // The END goes, and the object keeps its fade-out: the curve's START stays where
                // it is and the fade ends earlier with the edge (@see fadeOutAnchoredAtStart).
                // Clearing it, which is what this did, made the passage after the selection stop
                // dead. `clampFades` stays the last word — the piece must never open part-way down
                // a curve longer than itself.
                update(id: id) { o in
                    let fo = EditViewModel.fadeOutAnchoredAtStart(oldDuration: o.duration,
                                                                  oldFadeOut: o.fadeOut,
                                                                  newDuration: lo - s)
                    o.duration = lo - s
                    o.fadeOut  = fo
                    EditViewModel.clampFades(&o)
                }
                if let obj = find(id: id) {
                    syncPosition(obj)
                    if obj.isClip || obj.isMIDI {
                        if obj.isMIDI { syncMidiNotes(obj) }
                        engine?.updateFade(in: obj.fadeIn, fadeOut: obj.fadeOut, forID: id.uuidString)
                    } else if case .group = obj.kind, !porthole {
                        _cutGroupChildren(groupID: id, cutLo: lo, cutHi: e)
                    }
                }

            } else if headIn && !tailIn, porthole, let before = find(id: id),
                      let rightID = _splitInternal(id: id, atTime: hi) {
                // A LOOPING group whose HEAD goes: exactly the scissors' 'keep the right' at `hi`, so
                // the survivor is the pattern ROTATED onto its new edge (IN = 0, everything editable
                // from the edge, what lies outside IN/OUT kept just outside — @see
                // loopedGroupRightHalf). Shifting by whole periods, which is what this did, left the
                // content behind the new edge, out of reach. Like the scissors, the survivor is a new
                // object (the split rebuilds both halves); its fade-in is the one the head deletion
                // owes (@see fadeInAnchoredAtEnd), shape included.
                noteMappingSplit(before: before, id: id, newID: rightID, keeping: .right)
                remove(id: id)
                forgetSolo([id])
                let fi = EditViewModel.fadeInAnchoredAtEnd(oldStart: s, oldFadeIn: before.fadeIn,
                                                           newStart: hi)
                if fi > 0 {
                    update(id: rightID) { o in
                        o.fadeIn = fi
                        o.fadeInCurve = before.fadeInCurve
                        EditViewModel.clampFades(&o)
                    }
                    if let obj = find(id: rightID) { syncPosition(obj) }
                }

            } else if headIn && !tailIn {
                let delta = hi - s
                update(id: id) { obj in
                    let rebased = porthole ? portholeRebased(obj, at: hi) : nil
                    // The START goes, and the object keeps its fade-in: the curve's END stays where
                    // it is and the fade begins later, shortened by exactly what was taken (@see
                    // fadeInAnchoredAtEnd). Clearing it, which is what this did, made the passage
                    // after the selection start dead on. The mirror of the fade-out branch above.
                    let fi = EditViewModel.fadeInAnchoredAtEnd(oldStart: s,
                                                               oldFadeIn: obj.fadeIn,
                                                               newStart: hi)
                    // A LOOPING clip keeps its pattern anchored: the offset AND the IN/OUT bounds
                    // follow the new left edge (@see loopAnchoredRetrim) — read before the start moves.
                    let loopWindow = loopAnchoredRetrim(obj, newStart: obj.startTime + delta)
                    obj.startTime    += delta
                    // A MIDI clip has no source offset: its notes are relative to its start, so they
                    // are laid in the new frame (and a looping one's bounds with them).
                    if obj.isMIDI { adopt(midiPiece(of: obj, from: delta, freshIDs: false), in: &obj) }
                    else if let loopWindow { adopt(loopWindow, in: &obj) }
                    else { obj.sourceOffset += delta * obj.speedRatio }  // timeline delta → source = delta×speed
                    obj.duration      = e - hi
                    obj.fadeIn        = fi
                    EditViewModel.clampFades(&obj)   // the mirror of the branch above
                    // The start has advanced, the matter has not: the curves realign on it
                    // (the same rule as `updateTrim`).
                    obj.automation    = obj.automation.shiftedInTime(by: -delta)
                    obj.markers       = obj.markers.shiftedInTime(by: -delta)
                    // A porthole: the block has just advanced without the pattern moving, so its
                    // bounds and its content are laid on the repeat under way at the new edge, which
                    // leaves the loop in phase. The bounds become negative, like the right half of a
                    // cut (@see loopedGroupRightHalf).
                    if let rebased, case .group = obj.kind {
                        obj.shiftContent(by: rebased.shift)   // children and the group's comments
                        obj.loopRangeStart = rebased.loopStart
                        obj.loopRangeEnd   = rebased.loopEnd
                    }
                }
                if let obj = find(id: id) {
                    syncPosition(obj)
                    if obj.isClip || obj.isMIDI {
                        if obj.isMIDI { syncMidiNotes(obj) }
                        // What the model kept, not a zero: the fade-in survives the cut, shortened.
                        engine?.updateFade(in: obj.fadeIn, fadeOut: obj.fadeOut, forID: id.uuidString)
                    } else if case .group = obj.kind, !porthole {
                        _cutGroupChildren(groupID: id, cutLo: s, cutHi: hi)
                    }
                }

            } else {
                // The hole splits the object in two (an infinite bus never gets here: it is
                // filtered out of `affectedAll`).
                let beforeHole = entry.item
                guard let rightID = _splitInternal(id: id, atTime: hi) else {
                    // A safety net (split refused: degenerate bounds…): truncate at the
                    // selection's left edge rather than do nothing. What is left is an object whose
                    // END has gone, so it keeps its fade-out like the branch above — the net is a
                    // truncation, not a hole.
                    update(id: id) { o in
                        let fo = EditViewModel.fadeOutAnchoredAtStart(oldDuration: o.duration,
                                                                      oldFadeOut: o.fadeOut,
                                                                      newDuration: lo - s)
                        o.duration = lo - s
                        o.fadeOut  = fo
                        EditViewModel.clampFades(&o)
                    }
                    if let obj = find(id: id) {
                        syncPosition(obj)
                        engine?.updateFade(in: obj.fadeIn, fadeOut: obj.fadeOut, forID: id.uuidString)
                    }
                    continue
                }
                // Both pieces survive (the hole sits BETWEEN them): the mappings aimed at the object follow the answer
                // the gesture settled before it began (@see EditViewModel+MappingCut).
                noteMappingSplit(before: beforeHole, id: id, newID: rightID, keeping: nil)
                update(id: id) { $0.duration = lo - s; $0.fadeOut = 0; EditViewModel.clampFades(&$0) }
                if let obj = find(id: id) {
                    syncPosition(obj)
                    if obj.isClip || obj.isMIDI {
                        if obj.isMIDI { syncMidiNotes(obj) }
                        engine?.updateFade(in: obj.fadeIn, fadeOut: 0, forID: id.uuidString)
                    } else if case .group = obj.kind, !porthole {
                        // A porthole: `_splitInternal` has already laid the right half in phase,
                        // and the left keeps its pattern intact — nothing to remove between the two.
                        _cutGroupChildren(groupID: id, cutLo: lo, cutHi: hi)
                    }
                }
            }
        }

        // The notes written on the matter that has just gone: a group's own comments are cut by the
        // hollowed span like its matter (whatever the row they sit on), at every depth the span
        // reaches. A looping group keeps them — its content is a pattern, nothing was removed.
        for entry in affected where entry.item.isGroup && !isLoopedGroupPorthole(entry.item) {
            carveComments(lo, hi, underGroup: entry.item.id)
        }

        return true
    }

    /// The entries `carveTimeRange` works on: the objects of `lanes` the range [lo, hi] overlaps, without the infinite buses
    /// and the stage of an open consolidated object, and without those an affected ANCESTOR will take care of itself. A
    /// function of its own so that the question a cut puts to the mappings (`carveSplitCandidates`) reads the very same set
    /// as the carve — two copies of this predicate would drift.
    func carveAffectedEntries(lo: Double, hi: Double, lanes: Set<Int>) -> [LaneEntry] {
        let affectedAll = laneEntries.filter { e in
            if e.item.isInfiniteBus { return false }
            if isSessionScaffold(e.item.id) { return false }   // E7: the stage / content root stay
            return lanes.contains(e.displayLane)
                && e.absStart < hi
                && e.absStart + e.item.duration > lo
                && !SliverFloor.merelyTouches(s: e.absStart, e: e.absStart + e.item.duration, lo: lo, hi: hi)
        }.sorted { $0.depth < $1.depth }
        let affectedGroupIDs = Set(affectedAll.compactMap { e -> UUID? in
            guard case .group = e.item.kind else { return nil }
            return e.item.id
        })
        return affectedAll.filter { e in
            // Excluded if ANY ancestor is already affected (it will take care of it itself).
            var ancestor = parentGroup(for: e.item.id)
            while let a = ancestor {
                if affectedGroupIDs.contains(a.id) { return false }
                ancestor = parentGroup(for: a.id)
            }
            return true
        }
    }

    /// Removes the range [cutLo, cutHi] (absolute) from the DIRECT children of `groupID`,
    /// at any depth of nesting. Child groups touched are
    /// deleted / truncated recursively; a child covering the whole range is
    /// split in two (a clip) or has its descendants in the range removed (a group,
    /// whose container bounds then straddle a silent hole).
    func _cutGroupChildren(groupID: UUID, cutLo: Double, cutHi: Double) {
        guard let group = find(id: groupID),
              case .group(let children, _) = group.kind else { return }

        var updated:         [SoundObject] = []
        var needsPosResync:  [UUID]        = []
        var needsMidiResync: [UUID]        = []   // notes + fades to push again (trimmed MIDI clips)

        for child in children {
            let absStart = child.startTime
            let absEnd   = absStart + child.duration

            // Outside the cut range — or merely touching it (@see SliverFloor): unchanged
            if absEnd <= cutLo || absStart >= cutHi
                || SliverFloor.merelyTouches(s: absStart, e: absEnd, lo: cutLo, hi: cutHi) {
                updated.append(child)
                continue
            }
            // An edge within the float's noise of a bound counts as ON it (no sliver kept).
            let headIn = absStart >= cutLo - SliverFloor.duration
            let tailIn = absEnd   <= cutHi + SliverFloor.duration

            switch child.kind {
            case .clip(let fp, let so, let fd, let sr, let rev):
                if headIn && tailIn {
                    // entirely inside the range: deleted
                    engine?.removeSoundObject(withID: child.id.uuidString)
                    selectedIDs.remove(child.id)

                } else if !headIn && tailIn {
                    // overlaps cutLo: truncate the end at cutLo
                    var c = child
                    c.duration = cutLo - absStart
                    c.fadeOut  = 0
                    let loopBounds = clipLoopFileBounds(c)
                    engine?.updatePosition(c.startTime, duration: c.duration,
                                           sourceOffset: so, loopEnabled: c.loopEnabled,
                                           loopRangeStart: loopBounds.start, loopRangeEnd: loopBounds.end,
                                           forID: c.id.uuidString)
                    engine?.updateFade(in: c.fadeIn, fadeOut: 0, forID: c.id.uuidString)
                    pushAutomation(c)   // the start is unchanged, but the curve follows the geometry pushed
                    updated.append(c)

                } else if headIn && !tailIn {
                    // overlaps cutHi: truncate the start at cutHi
                    let delta = cutHi - absStart
                    var c = child
                    // A LOOPING clip keeps its pattern anchored: the offset AND the IN/OUT bounds follow
                    // the new left edge (@see loopAnchoredRetrim); any other clip advances by delta × speed.
                    if let w = loopAnchoredRetrim(child, newStart: cutHi) { adopt(w, in: &c) }
                    else { c.sourceOffset += delta * sr }
                    c.startTime     = cutHi
                    c.duration      = absEnd - cutHi
                    c.fadeIn        = 0
                    c.automation    = child.automation.shiftedInTime(by: -delta)
                    c.markers       = child.markers.shiftedInTime(by: -delta)
                    let loopBounds = clipLoopFileBounds(c)
                    engine?.updatePosition(c.startTime, duration: c.duration,
                                           sourceOffset: c.sourceOffset, loopEnabled: c.loopEnabled,
                                           loopRangeStart: loopBounds.start, loopRangeEnd: loopBounds.end,
                                           forID: c.id.uuidString)
                    engine?.updateFade(in: 0, fadeOut: c.fadeOut, forID: c.id.uuidString)
                    pushAutomation(c)   // the start has moved → so has the edit time of the points
                    updated.append(c)

                } else {
                    // covers the whole range: a left + right split
                    let (autoL, autoR) = child.automation.splitInTime(at: cutLo - absStart)
                    let (markL, markR) = child.markers.splitInTime(at: cutLo - absStart)
                    var left = child
                    left.duration   = cutLo - absStart
                    // Both faces of the hole are edges this cut has opened: no length, and no
                    // shape lying in wait behind it (@see freshCutCurve).
                    left.fadeOut      = 0
                    left.fadeOutCurve = Self.freshCutCurve
                    left.automation = autoL
                    left.markers    = markL
                    let loopBounds = clipLoopFileBounds(left)
                    engine?.updatePosition(left.startTime, duration: left.duration,
                                           sourceOffset: so, loopEnabled: left.loopEnabled,
                                           loopRangeStart: loopBounds.start, loopRangeEnd: loopBounds.end,
                                           forID: left.id.uuidString)
                    engine?.updateFade(in: left.fadeIn, fadeOut: 0, forID: left.id.uuidString)
                    pushAutomation(left)
                    // The cleared SHAPE too: the engine still holds the window plugin of the
                    // child as it was, and no length carries a curve with it.
                    pushFadeCurveTree(left)
                    updated.append(left)

                    // derivedCopy: the right half inherits the sends/chain gains/consolidated
                    // link (a piece of an instance stays linked to its definition).
                    // The right half picks the cut up at `cutLo` AND THEN jumps the hole: its
                    // curves rebase on its real start, `cutHi`.
                    var right = child.derivedCopy(
                        startTime: cutHi, duration: absEnd - cutHi, lane: child.lane,
                        fadeIn: 0, fadeOut: child.fadeOut,
                        fadeInCurve: Self.freshCutCurve,
                        plugins: copiedPlugins(of: child),
                        sends: copiedSends(of: child),
                        automation: autoR.shiftedInTime(by: -(cutHi - cutLo)),
                        markers: markR.shiftedInTime(by: -(cutHi - cutLo)),
                        araSource: .some(copiedARASource(of: child)),
                        kind: .clip(filePath: fp, sourceOffset: so + (cutHi - absStart) * sr,
                                    fileDuration: fd, speedRatio: sr, isReversed: rev)
                    )
                    // A LOOPING clip's right half: the same pattern through another window.
                    if let w = loopAnchoredRetrim(child, newStart: cutHi) { adopt(w, in: &right) }
                    engineAddClip(right)   // the clip is absolute on its track
                    engine?.assignObject(right.id.uuidString, toGroupFolder: groupID.uuidString)
                    syncSends(right)
                    pushAutomation(right)
                    pushFadeCurveTree(right)
                    updated.append(right)
                }

            case .midiClip:
                // The same rules as audio clips: the notes are relative to the start of the clip, so
                // a head that goes shifts them; what falls outside a piece is masked, not removed
                // (@see midiPiece). Covering the whole range = a left + right split.
                if headIn && tailIn {
                    removeFromEngine(child)
                    selectedIDs.remove(child.id)

                } else if !headIn && tailIn {
                    // overlaps cutLo: truncate the end at cutLo (notes cut at the bound)
                    var c = child
                    c.duration = cutLo - absStart
                    c.fadeOut  = 0
                    adopt(midiPiece(of: child, from: 0, to: cutLo - absStart, freshIDs: false), in: &c)
                    needsPosResync.append(c.id)
                    needsMidiResync.append(c.id)
                    updated.append(c)

                } else if headIn && !tailIn {
                    // overlaps cutHi: truncate the start at cutHi (notes rebased)
                    var c = child
                    c.startTime  = cutHi
                    c.duration   = absEnd - cutHi
                    c.fadeIn     = 0
                    c.automation = child.automation.shiftedInTime(by: -(cutHi - absStart))
                    c.markers    = child.markers.shiftedInTime(by: -(cutHi - absStart))
                    adopt(midiPiece(of: child, from: cutHi - absStart, freshIDs: false), in: &c)
                    needsPosResync.append(c.id)
                    needsMidiResync.append(c.id)
                    updated.append(c)

                } else {
                    // covers the whole range: a left + right split (like an audio clip)
                    let (autoL, autoR) = child.automation.splitInTime(at: cutLo - absStart)
                    let (markL, markR) = child.markers.splitInTime(at: cutLo - absStart)
                    var left = child
                    left.duration   = cutLo - absStart
                    left.fadeOut      = 0
                    left.fadeOutCurve = Self.freshCutCurve   // @see freshCutCurve
                    left.automation = autoL
                    left.markers    = markL
                    adopt(midiPiece(of: child, from: 0, to: cutLo - absStart, freshIDs: false), in: &left)
                    needsPosResync.append(left.id)
                    needsMidiResync.append(left.id)
                    updated.append(left)

                    let rightPiece = midiPiece(of: child, from: cutHi - absStart, freshIDs: true)
                    var right = child.derivedCopy(
                        startTime: cutHi, duration: absEnd - cutHi, lane: child.lane,
                        fadeIn: 0, fadeOut: child.fadeOut,
                        fadeInCurve: Self.freshCutCurve,
                        plugins: copiedPlugins(of: child),
                        instruments: copiedInstruments(of: child),
                        sends: copiedSends(of: child),
                        automation: autoR.shiftedInTime(by: -(cutHi - cutLo)),
                        markers: markR.shiftedInTime(by: -(cutHi - cutLo)),
                        araSource: .some(copiedARASource(of: child)),
                        kind: .midiClip(notes: rightPiece.notes, lengthBeats: rightPiece.lengthBeats))
                    adopt(rightPiece, in: &right)
                    engineAddMidiClip(right)
                    engine?.assignObject(right.id.uuidString, toGroupFolder: groupID.uuidString)
                    engine?.updateFade(in: 0, fadeOut: right.fadeOut, forID: right.id.uuidString)
                    syncSends(right)
                    pushAutomation(right)
                    pushFadeCurveTree(right)
                    updated.append(right)
                }

            case .aux:
                if headIn && tailIn {
                    removeFromEngine(child)   // entirely inside the range → deleted
                    selectedIDs.remove(child.id)
                } else {
                    // truncates the window; the internal hole stays silent through track gating.
                    var c = child
                    if !headIn && tailIn {
                        c.duration = cutLo - absStart
                    } else if headIn && !tailIn {
                        c.startTime  = cutHi
                        c.duration   = absEnd - cutHi
                        c.automation = child.automation.shiftedInTime(by: -(cutHi - absStart))
                        c.markers    = child.markers.shiftedInTime(by: -(cutHi - absStart))
                    }
                    needsPosResync.append(c.id)   // syncPosition → window
                    updated.append(c)
                }

            case .group:
                if headIn && tailIn {
                    // a sub-group entirely inside the range: deleted completely (recursively)
                    removeFromEngine(child)
                    selectedIDs.remove(child.id)
                } else {
                    // truncated or holed: cut its own children in the range first,
                    // then adjust its bounds if they encroach.
                    _cutGroupChildren(groupID: child.id, cutLo: cutLo, cutHi: cutHi)
                    var c = find(id: child.id) ?? child
                    if !headIn && tailIn {
                        c.duration = cutLo - absStart
                    } else if headIn && !tailIn {
                        c.startTime  = cutHi
                        c.duration   = absEnd - cutHi
                        c.automation = c.automation.shiftedInTime(by: -(cutHi - absStart))
                        c.markers    = c.markers.shiftedInTime(by: -(cutHi - absStart))
                    }
                    // covers the whole range → bounds unchanged (a silent internal hole)
                    needsPosResync.append(c.id)
                    updated.append(c)
                }
            }
        }

        update(id: groupID) { obj in
            guard case .group(_, let isExpanded) = obj.kind else { return }
            obj.kind = .group(children: updated, isExpanded: isExpanded)
        }
        for cid in needsPosResync {
            if let obj = find(id: cid) { syncPosition(obj) }
        }
        for cid in needsMidiResync {
            guard let obj = find(id: cid) else { continue }
            syncMidiNotes(obj)
            engine?.updateFade(in: obj.fadeIn, fadeOut: obj.fadeOut, forID: cid.uuidString)
        }
    }

    // MARK: - Translating the time selection

    /// Prepares the move of a time selection's content: splits at both bounds
    /// everything that overlaps them (clips, groups, children — ancestors first), then
    /// returns the entries entirely contained in the selection, ancestors excluded
    /// (a contained group moves with its children).
    func prepareTimeSelectionTranslate(_ sel: TimeSelection) -> [LaneEntry] {
        let lo = sel.timeRange.lowerBound
        let hi = sel.timeRange.upperBound

        for t in [lo, hi] {
            var done: Set<UUID> = []
            while true {
                let candidates = laneEntries
                    .filter { e in
                        !done.contains(e.item.id)
                            && !e.item.isInfiniteBus     // no edge to split at (@see `cut`)
                            && sel.lanes.contains(e.displayLane)
                            // A bound within the float's noise of an edge cuts nothing (@see SliverFloor).
                            && e.absStart < t - SliverFloor.duration
                            && e.absStart + e.item.duration > t + SliverFloor.duration
                    }
                    .sorted { $0.depth < $1.depth }
                guard let e = candidates.first else { break }
                done.insert(e.item.id)
                _ = _splitInternal(id: e.item.id, atTime: t)
            }
        }

        let insideAll = laneEntries.filter { e in
            sel.lanes.contains(e.displayLane)
                && !e.item.isInfiniteBus              // its stored window is hidden: a zone never holds it
                && !isSessionScaffold(e.item.id)      // E7: the stage does not move in time
                && e.absStart >= lo - SliverFloor.duration
                && e.absStart + e.item.duration <= hi + SliverFloor.duration
        }
        let insideIDs = Set(insideAll.map(\.item.id))
        return insideAll.filter { e in
            var ancestor = parentGroup(for: e.item.id)
            while let a = ancestor {
                if insideIDs.contains(a.id) { return false }
                ancestor = parentGroup(for: a.id)
            }
            return true
        }
    }

    /// The final move of a time-selection translate, cut/paste style:
    /// each item (anchors: absolute startTime, lane = the original DISPLAY lane) is
    /// removed from its current position (top-level or a child, at any depth) then
    /// put back at (start + dt, displayLane + dl) through placeClip — so it can change
    /// lane, enter a group or leave one freely.
    func moveTranslatedItems(_ anchors: [UUID: (start: Double, lane: Int)],
                             dt rawDt: Double, dl: Int, comments notes: [TimelineComment] = []) {
        // The one floor of every move (@see ZeroFloor): the carried objects stop at 0 (the drag
        // has floored `dt` already; this holds it for any other caller), their descendants follow.
        let dt = ZeroFloor.clampedDelta(startsAt: anchors.values.map(\.start) + notes.map(\.startTime),
                                        proposedDelta: rawDt)
        let snapshot = laneEntries

        // Anti-cycle: a moved item (or a descendant of a moved group) cannot
        // serve as the target group.
        var excluded = Set(anchors.keys)
        func collectDescendants(_ objs: [SoundObject]) {
            for o in objs {
                excluded.insert(o.id)
                if case .group(let ch, _) = o.kind { collectDescendants(ch) }
            }
        }
        for id in anchors.keys {
            if let obj = find(id: id), case .group(let ch, _) = obj.kind {
                collectDescendants(ch)
            }
        }

        // The zone's free comments travel with it: their target frame is read NOW, on the display
        // the hand was looking at, and applied once the objects are down.
        let noteCarry = commentCarryPlan(notes, dl: dl)

        // An instrument group takes no audio, no aux, no second instrument (E5): asked BEFORE anything is lifted out.
        let carried: [SoundObject] = anchors.compactMap { id, anchor in
            guard var obj = find(id: id) else { return nil }
            obj.lane = max(0, anchor.lane + dl)
            return obj
        }
        if refusesPlacing(carried, snapshot: snapshot, excludingGroups: excluded, leaving: Set(anchors.keys)) { return }

        // A translate lifts each object out and puts it back somewhere else — another
        // lane, inside a group, out of one. Every one of those ENDS a crossfade, and
        // the fades have to go with it (@see withCrossfadeRefit).
        withCrossfadeRefit(around: Set(anchors.keys)) {
            var placed: [SoundObject] = []
            for (id, anchor) in anchors {
                guard var obj = find(id: id) else { continue }

                // Removal from the current position (the engine first — removeFromEngine
                // leans on parentGroup, so the item must still be in the model).
                removeFromEngine(obj)
                if let parent = parentGroup(for: id) {
                    update(id: parent.id) { p in
                        guard case .group(let ch, let e) = p.kind else { return }
                        p.kind = .group(children: ch.filter { $0.id != id }, isExpanded: e)
                    }
                } else {
                    removeFromItems(id: id)
                }

                // The new position (a group's descendants shifted by the same delta).
                let newStart = anchor.start + dt
                let dStart   = newStart - obj.startTime
                obj.startTime = newStart
                if dStart != 0 { obj.shiftContent(by: dStart) }
                obj.lane = max(0, anchor.lane + dl)

                placed.append(placeClip(obj, snapshot: snapshot, excludingGroups: excluded))
            }

            for obj in placed { resolveOverlaps(for: obj.id) }
            applyCommentCarry(noteCarry, dt: dt, copying: false)
            selectedIDs = Set(placed.map(\.id))
            isDirty = true
        }
    }

    /// Places the fragments of an alt-translate of a time selection (a copy):
    /// a shift of (dt, dl display lanes) then routing through placeClip (top-level or a group).
    /// nil = the plugins' question was cancelled: nothing laid.
    func placeTranslatedFragments(_ frags: [SoundObject], dt rawDt: Double, dl: Int,
                                  comments notes: [TimelineComment] = []) -> Set<UUID>? {
        copyingPlugins(of: frags) {
            settleCopiedPlugins() ? placeSettledFragments(frags, dt: rawDt, dl: dl, comments: notes) : nil
        }
    }

    private func placeSettledFragments(_ frags: [SoundObject], dt rawDt: Double, dl: Int,
                                       comments notes: [TimelineComment]) -> Set<UUID> {
        // The one floor of every move (@see ZeroFloor); the drag has applied it already.
        let dt = ZeroFloor.clampedDelta(startsAt: frags.map(\.startTime) + notes.map(\.startTime),
                                        proposedDelta: rawDt)
        let snapshot = laneEntries
        let copies = frags.map { makeCopy($0, startTime: $0.startTime + dt, lane: max(0, $0.lane + dl)) }
        // An instrument group takes no audio, no aux, no second instrument (E5): the whole translate is refused.
        if refusesPlacing(copies, snapshot: snapshot) { return [] }
        var placed: [SoundObject] = []
        for f in copies {
            placed.append(placeClip(f, snapshot: snapshot))
        }
        for obj in placed { resolveOverlaps(for: obj.id) }
        // The zone's comments are copied too (the originals stay: it is a copy), into the frame
        // each target row belongs to.
        carryComments(notes, dt: dt, dl: dl, copying: true)
        return Set(placed.map(\.id))
    }

    /// `joinedGroups`: over a time selection, groups left out of the copy (@see duplicateTimeSelectionInserting).
    func duplicateSelected(joinedGroups: Set<UUID> = []) {
        copyingPlugins(of: duplicatedObjects()) {
            if settleCopiedPlugins() { duplicateSettled(joinedGroups: joinedGroups) }
        }
    }

    /// What `duplicateSelected` is about to copy, for the plugins' question.
    func duplicatedObjects() -> [SoundObject] {
        guard let sel = timeSelection else {
            return laneEntries.filter { effectiveSelectedIDs.contains($0.item.id) }.map(\.item)
        }
        return laneEntries.filter {
            sel.lanes.contains($0.displayLane) && $0.absStart < sel.timeRange.upperBound
                && $0.absStart + $0.item.duration > sel.timeRange.lowerBound
        }.map(\.item)
    }

    private func duplicateSettled(joinedGroups: Set<UUID>) {
        if let sel = timeSelection {
            // ── The time-selection branch ─────────────────────────────────────────
            let lo  = sel.timeRange.lowerBound
            let hi  = sel.timeRange.upperBound
            let dur = hi - lo

            let (fragments, captured) = makeTimeSelectionFragmentsCapturing(lo: lo, hi: hi, lanes: sel.lanes,
                                                                            skipping: joinedGroups)
            // The zone's free comments are copied with it, `dur` further: the same rule as the
            // fragments (their rows kept, laid where the eye would put them).
            let notes = Self.clipboardComments(
                timeSelectionCommentParts(lo: lo, hi: hi, lanes: sel.lanes, capturedGroupIDs: captured))
            // The folded infinite groups of the zone give no copy of themselves: their own content
            // of the zone is doubled INSIDE them.
            let foldedBuses = laneEntries.filter {
                sel.lanes.contains($0.displayLane) && $0.item.isGroup && $0.item.isInfiniteBus
                    && !$0.item.showsChildrenInline
            }.map(\.item.id)
            var inside: [UUID] = []
            for gid in foldedBuses {
                let notesBefore = Set(find(id: gid)?.comments.map(\.id) ?? [])
                inside += joinCopyZone(group: gid, lo: lo, hi: hi, joined: joinedGroups, skipping: joinedGroups)
                resolveCommentOverlaps((find(id: gid)?.comments ?? []).map(\.id).filter { !notesBefore.contains($0) })
            }
            for id in inside { resolveOverlaps(for: id) }
            guard !fragments.isEmpty || !notes.isEmpty || !inside.isEmpty else { return }

            let snapshot = laneEntries
            let notePlan = planCommentPaste(notes, dt: dur, laneShift: 0,
                                            anchorDL: sel.lanes.min() ?? 0, snapshot: snapshot)
            var placed: [SoundObject] = []

            batchItemsMutation {
                // Two stages: all the copies first (the origin → copy table must cover
                // the whole batch), then laying them down once the sends are rewired onto the copies.
                var idMap: [UUID: UUID] = [:]
                var copies: [SoundObject] = []
                for frag in fragments {
                    // makeCopy recursively shifts ALL the descendants (sub-groups included)
                    // by the same delta (hi - lo); indispensable ever since the fragments
                    // started including nested sub-groups.
                    copies.append(makeCopy(frag, startTime: hi + (frag.startTime - lo),
                                           lane: frag.lane, idMap: &idMap))
                }
                for copy in copies {
                    placed.append(placeClip(Self.remappingSends(copy, using: idMap),
                                            snapshot: snapshot))
                }
            }
            resyncAllSends()

            sanitizeInfiniteConflicts(newlyPlaced: placed.map(\.id))
            for obj in placed { resolveOverlaps(for: obj.id) }
            layCommentPlan(notePlan)
            selectedIDs = Set(placed.map(\.id)).union(inside)
            seekRequest = hi + dur
            timeSelection = TimeSelection(timeRange: hi...(hi + dur), lanes: sel.lanes)

        } else {
            // ── The item-selection branch ─────────────────────────────────────────
            guard !selectedIDs.isEmpty || !selectedCommentIDs.isEmpty else { return }

            let entries = laneEntries.filter { effectiveSelectedIDs.contains($0.item.id)
                                               && !sessionContentRootIDs.contains($0.item.id) }
            // The free comments selected (alone or beside objects) are duplicated like the objects:
            // the copy lands right after the whole selection, objects AND comments.
            let notes = selectedFreeCommentsForCopy(copiedObjectIDs: Set(entries.map(\.item.id)))
            guard !entries.isEmpty || !notes.isEmpty else { return }

            let originTime = (entries.map(\.absStart) + notes.map(\.startTime)).min()!
            let endTime    = (entries.map { $0.absStart + $0.item.duration }
                              + notes.map { $0.startTime + $0.duration }).max()!
            let snapshot   = laneEntries
            let anchorDL   = (entries.map(\.displayLane) + notes.map(\.lane)).min()!
            let notePlan   = planCommentPaste(notes, dt: endTime - originTime, laneShift: 0,
                                              anchorDL: anchorDL, snapshot: snapshot)
            var added:      [SoundObject] = []
            var maxAbsEnd:  Double        = endTime

            batchItemsMutation {
                // Two stages, like the time-selection branch: the copies first (a complete origin →
                // copy table), then laying them down with the sends rewired onto the copies.
                var idMap: [UUID: UUID] = [:]
                var copies: [SoundObject] = []
                for entry in entries {
                    let newAbsStart = endTime + (entry.absStart - originTime)
                    let closed = folded(entry.item)
                    copies.append(makeCopy(closed, startTime: newAbsStart,
                                           lane: entry.displayLane, idMap: &idMap))
                    maxAbsEnd = max(maxAbsEnd, newAbsStart + closed.duration)
                }
                for copy in copies {
                    added.append(placeClip(Self.remappingSends(copy, using: idMap),
                                           snapshot: snapshot))
                }
            }
            resyncAllSends()

            sanitizeInfiniteConflicts(newlyPlaced: added.map(\.id))
            // Every kind, as with paste (resolveOverlaps handles clips, MIDI, auxes and groups).
            for dup in added { resolveOverlaps(for: dup.id) }
            let dupNotes = layCommentPlan(notePlan)
            for p in notePlan { maxAbsEnd = max(maxAbsEnd, p.comment.startTime + p.comment.duration) }
            selectLaid(objects: Set(added.map(\.id)), comments: dupNotes)
            seekRequest = maxAbsEnd
        }
    }
}
