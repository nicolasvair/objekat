import Foundation

extension EditViewModel {

    // MARK: - Selection

    func selectAll() {
        // A contextual Cmd+A: if we are "inside" a group (a child selected, or the
        // caret laid within the group's lane range) → selects its direct children — and, like an
        // object, its comments (@see CommentRules.selectAllTakesComments): the comments of the
        // same frame, the group's own list inside a group, the timeline's at the root.
        if let group = contextGroup(), case .group(let children, _) = group.kind {
            selectedIDs = Set(children.map(\.id))
            timeSelection = nil
            takeFrameComments(group.comments)
            return
        }
        selectedIDs = Set(items.map(\.id))
        takeFrameComments(comments)
    }

    /// ⌘A's comments: the frame's own list, in the annotation slot (replacing it).
    private func takeFrameComments(_ list: [TimelineComment]) {
        guard CommentRules.selectAllTakesComments else { return }
        let notes = list.map { AnnotationSel.comment($0.id) }
        if selectedAnnotations != notes { selectedAnnotations = notes }
    }

    /// The "current" group for a contextual Cmd+A, or nil if we are at the root level.
    /// - From the selection: if every selected item shares the same immediate
    ///   parent group (not the root), that is the one.
    /// - Otherwise, with no selection: the expanded group whose display-lane range
    ///   contains `caretLane` (the deepest one when nested).
    func contextGroup() -> SoundObject? {
        if !selectedIDs.isEmpty {
            let parentIDs = Set(selectedIDs.map { parentGroup(for: $0)?.id })
            if parentIDs.count == 1, let pid = parentIDs.first, let pid {
                return find(id: pid)
            }
            return nil
        }
        if let cl = caretLane {
            return laneEntries
                .filter { e in
                    // `showsChildrenInline`: a group switched to automation no longer shows its
                    // children — so its band can no longer serve as context for ⌘A, otherwise the
                    // shortcut would select invisible objects.
                    guard e.item.showsChildrenInline else { return false }
                    return cl >= e.displayLane + 1 && cl <= e.displayLane + e.item.childLaneCount
                }
                .max(by: { $0.displayLane < $1.displayLane })?
                .item
        }
        return nil
    }

    func select(_ id: UUID?, additive: Bool = false) {
        // A plain selection of an OBJECT puts the selected crossfades out; an additive one keeps
        // them (the mix, @see selectedCrossfades). One place says so rather than one per call site.
        if !additive { selectedCrossfades = [] }
        guard let id else { clearSelection(); return }
        if additive {
            if selectedIDs.contains(id) { selectedIDs.remove(id) }
            else { selectedIDs.insert(id) }
        } else {
            selectedIDs = [id]
        }
        if selectedIDs.count == 1 { listRevealToken += 1 }
    }

    func selectIDs(_ ids: Set<UUID>) {
        selectedCrossfades = []
        selectedIDs = ids
        if ids.count == 1 { listRevealToken += 1 }
    }

    /// Moves the TIME SELECTION one displayed row up (`-1`) or down (`+1`) — the passage travels
    /// across the lanes while keeping the same span of time, and NOTHING moves with it: no object
    /// changes lane, nothing sounds different, no undo is pushed. This is the frame one has traced
    /// being slid onto another lane, not an edit. (Moving the MATTER is the drag, ⌥⌫ and the rest.)
    ///
    /// The selection keeps its HEIGHT: a range traced across three rows stays three rows tall.
    ///
    /// It travels over DISPLAY rows, and EMPTY ones are rows like any other — unlike an object
    /// selection, a time range on an empty lane means something (it is where a paste lands, where a
    /// comment is laid). So the walk does not skip anything, and it stops at the two ends: row 0 at
    /// the top, and at the bottom the last row the timeline actually draws — one free row under the
    /// lowest object, the group children and the open bands counted in. At the edge nothing moves
    /// and the selection is kept.
    ///
    /// With OBJECTS selected and no range traced, the frame is the one the objects FILL (@see
    /// `selectedObjectsFrame`): an object is a passage one can see, so one selects it rather than
    /// tracing over it — the same reading ⌥⌫ makes of an object selection. That first press
    /// materialises the frame AND moves it, in one step, and the objects are let go of: the frame
    /// has left them, and objects still selected under a range lying elsewhere would give ⌫ two
    /// answers. Nothing moves on the row they were on — this stays a gesture that edits nothing.
    ///
    /// Returns true when it did travel. At an end it returns false having touched NOTHING, the
    /// object selection included: a press that goes nowhere is a press that changes nothing.
    @discardableResult
    func stepTimeSelectionLanes(by delta: Int) -> Bool {
        guard delta != 0 else { return false }
        let adopting = timeSelection == nil
        guard let sel = timeSelection ?? selectedObjectsFrame(),
              let lo = sel.lanes.min(), let hi = sel.lanes.max() else { return false }

        // The last row the canvas draws: one row past the lowest object, plus everything unfolded
        // above it. @see TimelineView.visibleLanes, of which this is the model-side half.
        // A selection can legitimately sit BELOW it — one traces a range on the empty lanes the
        // canvas still covers down to the viewport's foot — so the room left underneath is clamped
        // at zero. Without that `lastRow - hi` goes negative and ↓ TELEPORTS the range upwards,
        // which is exactly what a bare `min(delta, …)` did.
        let lastRow = displayLane(forBase: (items.map(\.lane).max() ?? 0) + 1)
        let step = delta < 0 ? max(delta, -lo) : min(delta, max(0, lastRow - hi))
        guard step != 0 else { return false }

        // Adopted from an object selection: the objects — and the comments — are let go of as the
        // frame leaves them.
        if adopting {
            selectedIDs = []
            if !selectedAnnotations.isEmpty { selectedAnnotations = [] }
        }
        timeSelection = TimeSelection(timeRange: sel.timeRange,
                                      lanes: Set(sel.lanes.map { $0 + step }))
        caretLane = lo + step
        // The row the passage is travelling TOWARDS — its leading edge, and not the caret's: a
        // range three rows tall pushed downwards is followed by its foot. @see pendingLaneReveal.
        pendingLaneReveal = delta < 0 ? lo + step : hi + step
        return true
    }

    /// Moves the INSERTION CARET one displayed row up (`-1`) or down (`+1`) — the case where
    /// NOTHING is selected: a plain click has laid a point of insertion, and the arrows walk THAT
    /// point across the rows instead of falling through every branch and beeping.
    ///
    /// The same road as the time selection (@see stepTimeSelectionLanes), and for the same
    /// reasons: DISPLAY rows, the empty ones counted (a caret on an empty lane is where a paste
    /// lands), stopping at row 0 and at the last row the timeline draws, and NO undo — a caret is
    /// where one is ABOUT to work, not something one has changed.
    ///
    /// The clamp is written as a step and not as a `min` on the target, for the trap the range
    /// hit: a caret laid in the bottom headroom sits BELOW `lastRow`, and a `min(…, lastRow)`
    /// would teleport it upwards instead of leaving it where it is.
    ///
    /// The ⇧-click origin travels WITH it, keeping its instant: the origin IS the point the last
    /// click laid the caret at (@see timeSelectionOrigin), so an origin left on the row one has
    /// just walked off would make the next ⇧-click trace a range from a row nobody is on.
    @discardableResult
    func stepCaretLane(by delta: Int) -> Bool {
        guard delta != 0, timeSelection == nil, selectedIDs.isEmpty, let lane = caretLane else {
            return false
        }
        let lastRow = displayLane(forBase: (items.map(\.lane).max() ?? 0) + 1)
        let step = delta < 0 ? max(delta, -lane) : min(delta, max(0, lastRow - lane))
        guard step != 0 else { return false }
        caretLane = lane + step
        pendingLaneReveal = lane + step      // it must stay in sight. @see pendingLaneReveal
        if let origin = timeSelectionOrigin {
            timeSelectionOrigin = (lane: lane + step, time: origin.time)
        }
        return true
    }

    /// The frame a set of selected OBJECTS AND COMMENTS fills: from the first one's start to the
    /// last one's end, over the DISPLAY rows they sit on — the rows, because that is the space the
    /// range travels in, and a child of an open group has no row of its own in the model's lanes.
    /// A comment is a box of the same rank as an object (@see FootprintRules.envelope).
    ///
    /// An INFINITE BUS is left out of it: its band has neither start nor end, and the window it
    /// still stores is not a passage anybody traced. A selection holding nothing else answers nil,
    /// and the arrows then do nothing rather than moving a frame nobody could see the sense of.
    func selectedObjectsFrame() -> TimeSelection? {
        guard let box = FootprintRules.envelope(of: selectedFootprints) else { return nil }
        return TimeSelection(timeRange: box.start...box.end, lanes: Set(box.laneLo...box.laneHi))
    }

    /// Selects ONE marker, region or comment — replacing whatever was selected. The single-mark
    /// door kept for the gestures that can only mean one (a menu item, a drag's grab, the creation
    /// of a mark); the clicks go through `handleMarkBandClick` and its modifiers.
    func selectAnnotation(_ sel: AnnotationSel?) {
        selectAnnotations(sel.map { [$0] } ?? [], additive: false)
    }

    /// Selects marks — markers and regions of the band, markers carried by objects, comments —
    /// exclusive with the objects, the crossfade, the time range and the notes, so that ⌫ and ⌘R
    /// have exactly one thing in front of them. `additive` adds to the marks already selected
    /// instead of replacing them (the objects and the rest were cleared by the first of them).
    /// @see AnnotationSel, which says why this is a slot of its own.
    func selectAnnotations(_ sels: [AnnotationSel], additive: Bool = false) {
        // The one exception to the exclusivity: COMMENTS added to a selection that holds objects
        // (⇧ / ⌘ click on a comment) join it, the objects staying. Markers and regions never mix.
        let addsOnlyComments = additive && !sels.isEmpty && sels.allSatisfy {
            if case .comment = $0 { return true }
            return false
        }
        if !addsOnlyComments { selectedIDs = [] }
        selectedCrossfades = []
        timeSelection = nil
        selectedMidiNoteIDs = []
        clearAutomationPointSelection()
        var merged = additive ? selectedAnnotations : []
        for sel in sels where !merged.contains(sel) { merged.append(sel) }
        if selectedAnnotations != merged { selectedAnnotations = merged }
    }

    /// Selects a marker ROW (its label was clicked, or its menu opened), or lets go of it (`nil`).
    /// Exclusive with everything else the timeline can hold selected — objects, crossfade, time
    /// range, marks, notes, automation points — so that ⌘R has exactly one thing in front of it; and
    /// the reverse is held by the `didSet`s of each of those slots (@see selectedMarkerLaneID).
    /// Hidden or unknown rows cannot be selected: the caller checks.
    func selectMarkerLane(_ id: UUID?) {
        if id != nil {
            clearSelection()               // objects, crossfade, range, marks, automation points
            selectedMidiNoteIDs = []       // `clearSelection` leaves the notes alone
        }
        if selectedMarkerLaneID != id { selectedMarkerLaneID = id }
    }

    /// Selects a crossfade — the zone, not its two objects — by the objects' own rule:
    ///  • plain: it alone, everything else let go of;
    ///  • ⌘ (`toggle`): it goes into or out of the crossfades selected, the OBJECTS staying;
    ///  • ⇧ (`extend`): every crossfade on screen inside the rectangle of display lanes × time that
    ///    the crossfades already selected and this one span is added, the objects staying. Nothing
    ///    selected yet: the plain selection. (The rectangle is the crossfades', not the objects':
    ///    ⇧ on a crossfade adds crossfades, ⇧ on an object adds objects.)
    /// ⌫ then closes every selected crossfade, and deletes the objects held with them, in one undo.
    func selectCrossfade(left: UUID, right: UUID, toggle: Bool = false, extend: Bool = false) {
        let pair = CrossfadeGrab.Pair(left: left, right: right)
        let live = liveSelectedCrossfades
        if (toggle || extend) && !live.isEmpty {
            timeSelection = nil
            selectedMidiNoteIDs = []
            selectedAnnotations = []
            clearAutomationPointSelection()
            selectedMarkerLaneID = nil
            if toggle {
                var next = live
                if next.contains(pair) { next.remove(pair) } else { next.insert(pair) }
                selectedCrossfades = next
            } else {
                selectedCrossfades = live.union(crossfadesSpanning(live.union([pair])))
            }
            return
        }
        if (toggle || extend) && !selectedIDs.isEmpty {
            // The first crossfade added to a selection of objects: the objects stay (the comments
            // do not — ⌫ reads them first and would leave the crossfade alone).
            selectedAnnotations = []
            selectedCrossfades = [pair]
            return
        }
        selectCrossfades([pair])
    }

    /// Selects exactly these crossfades and nothing else (the plain click, a gesture that has just
    /// made several at once).
    func selectCrossfades(_ pairs: Set<CrossfadeGrab.Pair>) {
        selectedIDs = []
        timeSelection = nil
        selectedMidiNoteIDs = []
        selectedAnnotations = []
        clearAutomationPointSelection()
        selectedMarkerLaneID = nil
        selectedCrossfades = pairs
    }

    /// The selected pairs that are still crossfades — what ⌫, the drag and the overlay act on. A pair
    /// can outlive its zone (an undo, a move that pulled the two apart), and closing a pair that is no
    /// longer one would butt-join two objects that have nothing to do with each other.
    var liveSelectedCrossfades: Set<CrossfadeGrab.Pair> {
        guard !selectedCrossfades.isEmpty else { return [] }
        return selectedCrossfades.filter { crossfadeZone(leftID: $0.left, rightID: $0.right) != nil }
    }

    /// Every crossfade SHOWN (on a row, at any depth) that meets the rectangle — display lanes ×
    /// absolute time — these pairs span. The ⇧ of `selectCrossfade`.
    func crossfadesSpanning(_ pairs: Set<CrossfadeGrab.Pair>) -> Set<CrossfadeGrab.Pair> {
        let shown = visibleCrossfadeZones()
        let boxes = shown.filter { pairs.contains(CrossfadeGrab.Pair(left: $0.leftID, right: $0.rightID)) }
        guard let t0 = boxes.map(\.start).min(), let t1 = boxes.map(\.end).max(),
              let l0 = boxes.map(\.lane).min(), let l1 = boxes.map(\.lane).max() else { return [] }
        return Set(shown.filter { $0.lane >= l0 && $0.lane <= l1 && $0.end > t0 && $0.start < t1 }
            .map { CrossfadeGrab.Pair(left: $0.leftID, right: $0.rightID) })
    }

    /// ⌫ on selected crossfades: each one closes (@see closeCrossfade) and the objects held with
    /// them are deleted, all in ONE undo. A crossfade one of whose objects goes is not closed first —
    /// it goes with the object.
    func deleteSelectedCrossfadesAndObjects() {
        let pairs = liveSelectedCrossfades
        let doomed = effectiveSelectedIDs
        edit {
            for p in pairs.sorted(by: { $0.left.uuidString < $1.left.uuidString })
            where !doomed.contains(p.left) && !doomed.contains(p.right) {
                closeCrossfade(leftID: p.left, rightID: p.right)
            }
            if !selectedIDs.isEmpty { removeSelected() }
        }
        selectedCrossfades = []
    }

    func clearSelection() {
        selectedCrossfades = []
        selectedIDs = []
        // An empty click lets go of what the inspector was showing on its own as well: the click on the
        // time half of an object, which also comes through here, names it again right after.
        inspectedID = nil
        timeSelection = nil
        selectedAnnotations = []
        clearAutomationPointSelection()
        selectedMarkerLaneID = nil
    }

    // MARK: - The inspector's target

    /// WHAT THE INSPECTOR SHOWS AND ACTS ON — the one door.
    ///
    /// The selection when there is one; otherwise the object a click on the time half of its block
    /// named (`inspectedID`), if it is still in the model; otherwise nothing. Everything in the
    /// inspector that decides which object(s) it is about reads THIS, and nothing else does: the
    /// timeline's keys and tools keep reading `selectedIDs` (⌫, ⌘C, ⌘X, ⌘D, ⌘V, ↑ / ↓ belong to the
    /// caret and to what is selected, whatever the inspector happens to show).
    ///
    /// A single object's controls are already addressed by id (the synoptic's callbacks all take the
    /// object they were built for), so an inspected object needs no second path through them: with an
    /// empty selection, they act on it alone.
    var inspectorTargetIDs: Set<UUID> {
        if !selectedIDs.isEmpty { return selectedIDs }
        guard let id = inspectedID, find(id: id) != nil else { return [] }
        return [id]
    }

    /// The object the inspector is showing on its own — nil when the selection speaks, or when the
    /// inspected object has left the model (read at once, before `scheduleInspectedPrune` forgets it).
    var inspectedObjectID: UUID? {
        guard selectedIDs.isEmpty, let id = inspectedID, find(id: id) != nil else { return nil }
        return id
    }

    /// A click on the time half of an object's block: the caret and the range are the click's, the
    /// inspector is shown that object, and the Object tab comes forward.
    func inspect(_ id: UUID) {
        inspectedID = id
        requestInspector()
    }

    /// The inspected object leaves with the object: forgotten at the end of the run-loop turn that
    /// removed it (a drag writes `items` at every frame — one pass for all of them), so an undo that
    /// brings it back does not bring the outline and the panel with it.
    func scheduleInspectedPrune() {
        guard !inspectedPrunePending else { return }
        inspectedPrunePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.inspectedPrunePending = false
            if let id = self.inspectedID, self.find(id: id) == nil { self.inspectedID = nil }
        }
    }

    /// The effective IDs for multi-item operations: excludes any item one of whose direct
    /// ancestors is itself selected (avoids a double move / double copy).
    var effectiveSelectedIDs: Set<UUID> {
        let selected = selectedIDs
        return selected.filter { id in
            // Excluded if ANY ancestor (parent, grandparent…) is selected.
            var ancestor = parentGroup(for: id)
            while let a = ancestor {
                if selected.contains(a.id) { return false }
                ancestor = parentGroup(for: a.id)
            }
            return true
        }
    }

    /// Returns the current TimeSelection, or the frame the selected objects fill.
    ///
    /// The fallback goes through `selectedObjectsFrame()`, which reads `laneEntries` (ABSOLUTE
    /// times, DISPLAY rows), and not the top-level `items`: the children of an open group have a
    /// container-relative `startTime` and a base lane that means nothing on the timeline, so
    /// reading them off `items` ignored them altogether (a ⇧-click after selecting a child would
    /// forget the child). One definition, whatever the depth of the object.
    func baseTimeSelection() -> TimeSelection? {
        timeSelection ?? selectedObjectsFrame()
    }

    /// The origin a ⇧-click extends the time selection FROM, or nil when there is none to trust.
    ///
    /// SELF-VALIDATING rather than book-kept, and that is the whole reason it is a function: the
    /// anchor is good while nothing else has taken the selection over — either nothing at all is
    /// selected (the caret alone, which is the case ⇧ was missing entirely), or the range traced
    /// still hangs off this very point. A range made by a rubber band, or the frame read off an
    /// object selection (`selectedObjectsFrame`, at any depth), therefore answers nil and the old extension takes it (@see
    /// `TimelineView.handleCanvasTap`) — so no drag, no command and no undo has to remember to
    /// clear anything, which is exactly how a second anchor would go stale.
    func timeSelectionExtendOrigin() -> (lane: Int, time: Double)? {
        guard let a = timeSelectionOrigin else { return nil }
        guard let sel = timeSelection else { return baseTimeSelection() == nil ? a : nil }
        let onBound = abs(sel.timeRange.lowerBound - a.time) < 1e-9
                   || abs(sel.timeRange.upperBound - a.time) < 1e-9
        return onBound && sel.lanes.contains(a.lane) ? a : nil
    }
}
