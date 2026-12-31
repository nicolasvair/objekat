import AppKit
import Foundation

// MARK: - Ripple editing, bounded by the container, aimed at the lanes one selected
//
// Removing a passage and closing the gap behind it: what came after slides back onto the hole's
// left edge. Reaper's "ripple edit", with one difference that is the whole point here — it is
// BOUNDED BY THE CONTAINER. Doing it inside a group moves objects OF THAT GROUP and nothing
// else: the group's neighbours, its parent and the rest of the timeline stay exactly where they
// are. A group is a closed world in time, so its inner montage can be reworked without the whole
// session sliding.
//
// Four decisions the gesture rests on, none of them obvious:
//
//  • ONLY the lanes one SELECTED are hollowed out and slide back — the lanes of the time
//    selection, or the lanes the selected / cut objects sit on. The other lanes of the container
//    stay exactly as they were. This is a DELIBERATE choice of the user, and it has a cost that
//    is written here so nobody discovers it by ear: until 29 September 2026 EVERY lane of the
//    scope was hollowed out, because ripple's reason for existing is to preserve the internal
//    synchronisation — an object on an unselected lane straddling the hole would otherwise be
//    spared while everything after it moved away from it. Now that lane is spared on purpose, so
//    **the synchronisation between the lanes is no longer guaranteed**: the ripple can pull the
//    selected lanes out of step with the ones left alone, and doing it on ALL the lanes is what
//    gives the old behaviour back.
//  • The scope is still the SHALLOWEST container the gesture touches. One top-level lane in the
//    time selection and the scope is the whole timeline — an unfolded group is then an object
//    among others, carried whole. The lanes are then intersected with the scope's: a selected lane
//    that lies outside it is left alone.
//  • What slides is decided per selected LANE, by unit: the shallowest object whose row is
//    selected, carried whole with everything under it (a group whose own row is selected is one
//    unit, its children rows or not). A sub-group only PARTIALLY selected — some of its children's
//    rows and not its own — keeps its window where it is, and the selected children slide inside
//    it in absolute time; the cost is that a child may slide out past the window's start.
//  • The container's own WINDOW shrinks by as much ONLY when every lane of the scope was selected
//    (which is the old behaviour, window included). Otherwise it does not move: the unselected
//    lanes still need the room, and shrinking would cut their tail.
//
// COMMENTS (lot I) sit on rows exactly as objects do, and slide by the same rule: a comment whose
// row is selected is taken by the START rule (one after the hole slides back, one that starts
// inside goes, one before stays — @see splicedInTime), a comment on a row that is not selected
// stays where it is. A row that holds only comments is a row like any other: selecting it, by a
// zone over it or by selecting its comments, aims the ripple at it; left unselected it neither
// moves nor stops the container's window from closing (@see CommentRules.commentRowsBlockWindowChange).
// The comments a taken unit CARRIES (a group's own, on whatever row) travel with it, by `shiftContent`.
//
// A row is named here by what it IS, not by where it is drawn — `RippleRow`, a parent and a base
// lane. The display lane of an object moves under the gesture's own hands (a group's rows follow
// the lanes its children occupy, and the carve can empty one), so the selection is translated
// into rows once, before anything is touched, and read back through them.

extension EditViewModel {

    /// The time remapping a ripple applies: what precedes the hole does not move, what follows it
    /// slides back by its length, and what falls INSIDE collapses onto its left edge.
    static func rippleMap(_ x: Double, removing lo: Double, _ hi: Double) -> Double {
        if x <= lo { return x }
        if x >= hi { return x - (hi - lo) }
        return lo
    }

    /// The time remapping an INSERTION applies (the mirror of `rippleMap`): what precedes `at` does
    /// not move, what is AT or after it slides forward by `length`. Read on a START or a point —
    /// an END that falls exactly on `at` belongs to what precedes the blank and stays (the callers
    /// that map an end say so, @see `rippleGrowContainer`).
    static func rippleInsertMap(_ x: Double, at: Double, length: Double) -> Double {
        x >= at ? x + length : x
    }

    /// The container a ripple acts in — `nil` = the whole timeline. The SHALLOWEST entry it
    /// touches decides (@see the header): that entry's parent is the scope.
    ///
    /// ONE reading for the two ways of aiming a ripple. A time selection names display LANES and
    /// an object selection names OBJECTS, but the rule that turns either into a scope is the same
    /// sentence, and a rule a destructive gesture rests on is one to write once.
    private func rippleScope(touching: (LaneEntry) -> Bool,
                             touchingComments: (PlacedComment) -> Bool = { _ in false }) -> UUID? {
        var best: (depth: Int, parent: UUID?)? = nil
        for e in laneEntries where touching(e) {
            if best == nil || e.depth < best!.depth { best = (e.depth, e.parentID) }
        }
        // A comment is at the depth of the objects of its own frame: the timeline's at 0, a group's
        // band one below that group.
        for p in visibleComments where touchingComments(p) {
            let depth = p.parentID.flatMap { pid in laneEntries.first { $0.item.id == pid }?.depth }
                .map { $0 + 1 } ?? 0
            if best == nil || depth < best!.depth { best = (depth, p.parentID) }
        }
        return best?.parent
    }

    /// The scope of a ripple laid on these DISPLAY lanes.
    func rippleContainerID(forLanes lanes: Set<Int>) -> UUID? {
        rippleScope(touching: { lanes.contains($0.displayLane) },
                    touchingComments: { lanes.contains($0.displayLane) })
    }

    /// A row of the timeline, named by what it is and not by where it is drawn: the object it hangs
    /// under (`nil` = the top level) and its BASE lane there. The display lane is a function of the
    /// whole structure and changes as the gesture proceeds; this one does not.
    struct RippleRow: Hashable {
        let parent: UUID?
        let lane: Int
    }

    /// The rows the given DISPLAY lanes name.
    func rippleRows(forLanes lanes: Set<Int>) -> Set<RippleRow> {
        var rows = Set(laneEntries.filter { lanes.contains($0.displayLane) }
            .map { RippleRow(parent: $0.parentID, lane: $0.item.lane) })
        // A row that holds comments only is a row all the same (lot I).
        for p in visibleComments where lanes.contains(p.displayLane) {
            rows.insert(RippleRow(parent: p.parentID, lane: p.comment.lane))
        }
        return rows
    }

    // MARK: - The comments a ripple or an insertion reaches

    /// The comment lists the gesture reads: the container's own (`nil` = the timeline's), and those
    /// of the groups under it that are NOT taken as a unit — a group whose row is selected carries
    /// its comments with it (`shiftContent`, the carve) and its list is left to that.
    func rippleCommentOwners(container: UUID?, rows: Set<RippleRow>) -> [UUID?] {
        var out: [UUID?] = [container]
        func walk(_ children: [SoundObject], parent: UUID?) {
            for c in children {
                guard case .group(let ch, _) = c.kind else { continue }
                // An infinite group is never carried as a unit: its comments are reached by their rows.
                if rows.contains(RippleRow(parent: parent, lane: c.lane)), !c.isInfiniteBus { continue }
                out.append(c.id)
                walk(ch, parent: c.id)
            }
        }
        walk(rippleDirectChildren(of: container), parent: container)
        return out
    }

    /// Rewrites, by `transform`, the free comments of the scope whose ROW is selected (`nil` = the
    /// comment goes). The one door of a ripple and of an insertion for comments — both only differ
    /// by the transformation. `skipTimeline`: the caller moves the timeline's own comments as a
    /// whole (the ruler: time itself goes), so this pass leaves that list alone and nothing is
    /// shifted twice. Pushes no undo. Returns how many comments changed.
    @discardableResult
    func rippleComments(container: UUID?, rows: Set<RippleRow>, skipTimeline: Bool = false,
                        transform: (TimelineComment) -> TimelineComment?) -> Int {
        var changed = 0
        for owner in rippleCommentOwners(container: container, rows: rows) {
            if owner == nil && skipTimeline { continue }
            let list = owner.map { find(id: $0)?.comments ?? [] } ?? comments
            // A FOLDED infinite group shows no row of its own: its row answers for its comments, as
            // it does for its children (@see insertionUnits).
            let byBusRow = owner.map { isFoldedInfiniteGroup($0, onRows: rows) } ?? false
            var out: [TimelineComment] = []
            var touched = 0
            for c in list {
                guard byBusRow || rows.contains(RippleRow(parent: owner, lane: c.lane)) else { out.append(c); continue }
                let t = transform(c)
                if t != c { touched += 1 }
                if let t { out.append(t) }
            }
            guard touched > 0 else { continue }
            changed += touched
            if let owner { update(id: owner) { $0.comments = out } } else { comments = out }
        }
        if changed > 0 { pruneAnnotationSelection() }
        return changed
    }

    /// True when a row of the scope holds comments and is NOT among `rows` — what would stop the
    /// window from changing if a comments-only row counted (@see CommentRules).
    func rippleHasUnselectedCommentRow(container: UUID?, rows: Set<RippleRow>) -> Bool {
        for owner in rippleCommentOwners(container: container, rows: [])
        where !(owner == nil && container != nil) {
            let list = owner.map { find(id: $0)?.comments ?? [] } ?? comments
            if list.contains(where: { !rows.contains(RippleRow(parent: owner, lane: $0.lane)) }) { return true }
        }
        return false
    }


    /// Every entry belonging to `container`'s sub-tree — `nil` = every entry there is.
    func rippleScopeEntries(in container: UUID?) -> [LaneEntry] {
        guard let container else { return laneEntries }
        var parentOf: [UUID: UUID?] = [:]
        for e in laneEntries { parentOf[e.item.id] = e.parentID }
        var out: [LaneEntry] = []
        for e in laneEntries {
            var p = e.parentID
            while let pid = p {
                if pid == container { out.append(e); break }
                p = parentOf[pid] ?? nil
            }
        }
        return out
    }

    /// What a ripple aimed at `onLanes` really takes, inside `scope`: the entries on those lanes,
    /// and everything under one of them — an object whose row is selected is a unit, and the carve
    /// reaches its whole content (@see `carveTimeRange`, `_cutGroupChildren`).
    func rippleTaken(scope: [LaneEntry], onLanes: Set<Int>, container: UUID?) -> [LaneEntry] {
        let byID = Dictionary(scope.map { ($0.item.id, $0) }, uniquingKeysWith: { a, _ in a })
        return scope.filter { e in
            var cur: LaneEntry? = e
            while let x = cur {
                if onLanes.contains(x.displayLane) { return true }
                guard let p = x.parentID, p != container else { return false }
                cur = byID[p]
            }
            return false
        }
    }

    /// The display lanes of `scope` the rows name.
    func rippleOnLanes(scope: [LaneEntry], rows: Set<RippleRow>) -> Set<Int> {
        Set(scope.filter { rows.contains(RippleRow(parent: $0.parentID, lane: $0.item.lane)) }
            .map(\.displayLane))
    }

    /// The display lanes a ripple aimed at `lanes` would take — what the ⌥ cut's preview band
    /// paints. The same reading the gesture itself makes, so the band cannot promise what the
    /// ripple will not do.
    func rippleTakenLanes(forLanes lanes: Set<Int>) -> Set<Int> {
        let container = rippleContainerID(forLanes: lanes)
        let scope = rippleScopeEntries(in: container)
        let on = rippleOnLanes(scope: scope, rows: rippleRows(forLanes: lanes))
        return Set(rippleTaken(scope: scope, onLanes: on, container: container).map(\.displayLane))
    }

    // MARK: - The primitive

    /// Takes the span [lo, hi] out of the given ROWS of `container` and closes the gap: those rows
    /// are hollowed out, then what is left standing after `hi` on them comes back onto `lo`, and
    /// the container's own window shrinks by as much — but only if the rows are every row of the
    /// container (@see the header). `container == nil` ⇒ the whole timeline.
    ///
    /// Returns false if the gesture would change nothing (a degenerate range, no row of the scope
    /// selected, nothing to slide) — the caller then drops its undo rather than leaving an empty
    /// step.
    ///
    /// Pushes NO undo and clears no selection: the caller owns the transaction, as with
    /// `carveTimeRange`, whose matter-removing work this reuses whole.
    @discardableResult
    func rippleRemoveTimeRange(lo: Double, hi: Double, container: UUID?, rows: Set<RippleRow>,
                               skipTimelineComments: Bool = false, joinGroups: Bool = false) -> Bool {
        let hole = hi - lo
        guard hole > 0.001 else { return false }
        // A ripple at the root (or in a stage) slides what follows the hole IN TIME — stages and
        // mirrors included, which a session does not allow (@see sessionRefusal(.moveInTime)).
        if !consolidateEditStack.isEmpty, container == nil || sessionStageIDs.contains(container!) {
            refuse(L("refusal.consolidateOpen.time"))
            return false
        }

        // A porthole scope is refused: the window of a LOOPING group is laid on a repeating
        // pattern, not on an edge (@see isLoopedGroupPorthole). Shortening the pattern under the
        // porthole would change every repeat at once, including those the gesture never touched.
        if let container, let obj = find(id: container), isLoopedGroupPorthole(obj) { return false }

        // Read BEFORE anything moves: the display lanes are about to change under us.
        let scope = rippleScopeEntries(in: container)
        let onLanes = rippleOnLanes(scope: scope, rows: rows)
        // A selection that names comments rows only (a zone over them) has no object row: the
        // gesture then only moves comments.
        guard !onLanes.isEmpty || !rows.isEmpty else { return false }
        let takenIDs = Set(rippleTaken(scope: scope, onLanes: onLanes, container: container).map { $0.item.id })
        // An infinite bus is never carved nor slid, so it cannot be required to be selected.
        var coversScope = scope.allSatisfy { $0.item.isInfiniteBus || takenIDs.contains($0.item.id) }
        if CommentRules.commentRowsBlockWindowChange, coversScope {
            coversScope = !rippleHasUnselectedCommentRow(container: container, rows: rows)
        }

        // "Réunir": the joinable groups the hole would split in two are left out of the carve, and
        // the hole is taken out INSIDE them instead (@see EditViewModel+TimeJoin).
        let joining = joinGroups ? Set(joinCandidates(removing: lo, hi, container: container, rows: rows)) : []
        let carved = onLanes.isEmpty ? false
            : carveTimeRange(lo: lo, hi: hi, lanes: onLanes, excluding: joining)
        // The infinite buses on a selected row: never carved themselves, but their curves — and what a
        // group holds — lose the passage and close up like the rest (the mirror of the insertion).
        let buses = insertionUnits(container: container, rows: rows).blankedBuses
        var busChanged = false
        for id in buses where rippleInfiniteBus(id, lo: lo, hi: hi, joining: joining) { busChanged = true }
        for gid in joining { joinRemoveTime(group: gid, lo: lo, hi: hi) }

        // The FREE comments of the scope (the container's own, the timeline's, the groups' that no
        // taken unit carries): the passage taken out of their time takes them by the START rule —
        // one after the hole slides back, one that starts inside goes, one before stays (@see
        // splicedInTime) — but only on the ROWS that are selected, like the objects. The container
        // is not in the list of what slides below (it stays put, only its window shrinks), so this
        // is the one place its notes are reached: no double shift.
        let notesMoved = rippleComments(container: container, rows: rows,
                                        skipTimeline: skipTimelineComments) { c in
            [c].splicedInTime(removing: lo, to: hi).first
        } > 0

        // AFTER the carve: it creates objects (the right half of a straddling object, laid down at
        // `hi`), and those are precisely the ones that have to slide.
        var toShift: [UUID] = []
        func collect(_ children: [SoundObject], parent: UUID?) {
            for c in children {
                if c.isInfiniteBus {
                    // Never slid, its finite children are — by their rows, or by its own when folded.
                    guard case .group(let ch, _) = c.kind else { continue }
                    if c.showsChildrenInline { collect(ch, parent: c.id) }
                    else if rows.contains(RippleRow(parent: parent, lane: c.lane)) {
                        toShift += ch.filter { !$0.isInfiniteBus && $0.startTime >= hi - 1e-6 }.map(\.id)
                    }
                    continue
                }
                if rows.contains(RippleRow(parent: parent, lane: c.lane)) {
                    // A unit: its row is selected, so it goes whole, everything under it too.
                    if c.startTime >= hi - 1e-6 { toShift.append(c.id) }
                } else if c.showsChildrenInline, case .group(let ch, _) = c.kind {
                    // Only PARTIALLY selected: its window stays, its selected children slide.
                    collect(ch, parent: c.id)
                }
            }
        }
        collect(rippleDirectChildren(of: container), parent: container)

        guard carved || busChanged || !joining.isEmpty || !toShift.isEmpty || notesMoved else { return false }

        rememberPlaces(toShift)
        batchItemsMutation {
            for id in toShift {
                update(id: id) { o in
                    o.startTime -= hole
                    // An object's own curves are held in time RELATIVE to it: they travel with it,
                    // there is nothing to rebase. Its children and its comments, on the other hand,
                    // carry ABSOLUTE times and have to follow their group by hand (@see shiftContent).
                    o.shiftContent(by: -hole)
                }
            }
        }
        for id in toShift {
            if let o = find(id: id) { syncPosition(o) }
        }
        followingOwnTempo(of: coversScope ? container : nil) { settleTempo(toShift) }

        // The window only comes back when EVERY lane of the container went through the ripple:
        // otherwise the lanes left alone still run to the old end.
        if let container, coversScope { rippleShrinkContainer(container, lo: lo, hi: hi); ownTempoLoses(container, lo: lo, hi: hi) }
        return true
    }

    /// True for a folded infinite group whose own row is among `rows`.
    private func isFoldedInfiniteGroup(_ id: UUID, onRows rows: Set<RippleRow>) -> Bool {
        guard let g = find(id: id), g.isGroup, g.isInfiniteBus, !g.showsChildrenInline else { return false }
        return rows.contains(RippleRow(parent: parentGroup(for: id)?.id, lane: g.lane))
    }

    /// An infinite bus's share of a ripple: its curves and its marks lose the passage and, for a FOLDED group (its
    /// children have no row for `carveTimeRange` to reach), so does its content — by the very rules of
    /// the carve: a sub-group or an aux spanning the hole is split, unless it is `joining` (the caller
    /// closes it up itself). Slides nothing: `rippleRemoveTimeRange` does. True if anything changed.
    private func rippleInfiniteBus(_ id: UUID, lo: Double, hi: Double, joining: Set<UUID>) -> Bool {
        guard let g = find(id: id) else { return false }
        let changed = spliceTime(inBus: id, lo: lo, hi: hi)
        guard case .group(let children, _) = g.kind, !g.showsChildrenInline else { return changed }
        let met = children.filter { c in
            !c.isInfiniteBus && !joining.contains(c.id)
                && c.startTime < hi - 1e-6 && c.startTime + c.duration > lo + 1e-6
        }
        guard !met.isEmpty else { return changed }
        let spanning = met.filter { c in
            (c.isGroup || c.isAux) && c.startTime < lo - 1e-6 && c.startTime + c.duration > hi + 1e-6
        }
        if !spanning.isEmpty {
            _ = cutCore(ids: cuttableIDs(spanning.map(\.id)), atTime: lo, keeping: nil, windowOnly: false)
        }
        _cutGroupChildren(groupID: id, cutLo: lo, cutHi: hi)
        return true
    }

    /// The objects a ripple slides: the DIRECT children of the scope (their own descendants travel
    /// with them). `nil` = the top-level objects.
    func rippleDirectChildren(of container: UUID?) -> [SoundObject] {
        guard let container else { return items }
        guard let obj = find(id: container), case .group(let children, _) = obj.kind else { return [] }
        return children
    }

    /// Shrinks the scope's own window by what the hole took from it, so that the gap is really
    /// closed rather than turned into silence at the end of the group. Nothing OUTSIDE moves: the
    /// group's neighbours and its parent keep their positions, only the group's end comes back.
    func rippleShrinkContainer(_ id: UUID, lo: Double, hi: Double) {
        guard let obj = find(id: id) else { return }
        // No window to shrink (the mirror of `growContainer`).
        if obj.isInfiniteBus { spliceTime(inBus: id, lo: lo, hi: hi); return }
        let s = obj.startTime, e = s + obj.duration
        let ns = Self.rippleMap(s, removing: lo, hi)
        let ne = Self.rippleMap(e, removing: lo, hi)
        // A hole that swallowed the whole group leaves an EMPTY group rather than none: making the
        // very container the gesture was aimed at vanish under one's hands would be a surprise, and
        // deleting it is one keystroke away.
        let dur = max(0.01, ne - ns)
        guard abs(ns - s) > 1e-9 || abs(dur - obj.duration) > 1e-9 else { return }

        update(id: id) { o in
            // The window's curves are spliced, not divided: the group keeps one identity, and its
            // automation has to lose the same slice as its content (@see splicedInTime). In time
            // relative to the object, hence the two bounds rebased on its OLD start.
            o.automation = o.automation.splicedInTime(removing: lo - s, to: hi - s)
            // The markers lose the same slice: one that named the removed passage named material
            // that has gone, and is dropped rather than slid onto its neighbour.
            o.markers    = o.markers.splicedInTime(removing: lo - s, to: hi - s)
            // A LOOPING container is refused upstream; a group whose loop is merely armed keeps
            // bounds expressed locally — remapped in ABSOLUTE terms, they stay opposite the same
            // material.
            if let a = o.loopRangeStart { o.loopRangeStart = Self.rippleMap(s + a, removing: lo, hi) - ns }
            if let b = o.loopRangeEnd   { o.loopRangeEnd   = Self.rippleMap(s + b, removing: lo, hi) - ns }
            o.startTime = ns
            o.duration  = dur
            // The window has shrunk, so the fades have to come back inside it — through the same
            // `clampFades` every other window-shortening path uses (the carve just above, the
            // overlap policy). Written by hand here, it clamped in the other order, and the two
            // disagreed about which fade gives way when they no longer both fit.
            EditViewModel.clampFades(&o)
        }
        if let updated = find(id: id) { syncPosition(updated) }
    }

    // MARK: - The two gestures

    /// ⌥⌫ over a time selection: the passage goes, and the scope closes up behind it.
    ///
    /// When the selection was traced in the RULER (its time half or its BPM half — one band, one
    /// gesture, @see `timeSelectionFromRuler`), it is TIME that goes, not just the matter on the
    /// lanes: the marks of the band follow (@see `rippleMarkerLanes`). The same range covering
    /// every lane but traced in the timeline leaves them where they are — the rubber band names
    /// lanes, the ruler names the timeline itself.
    func rippleDeleteTimeSelection(mappingOnCut: MappingCutChoice? = nil, joinGroups: Bool? = nil) {
        guard let sel = timeSelection else { return }
        let lo = sel.timeRange.lowerBound
        let hi = sel.timeRange.upperBound
        let container = rippleContainerID(forLanes: sel.lanes)
        let rows = rippleRows(forLanes: sel.lanes)
        // Join the groups the hole would split, or keep them cut — asked first, when there is one.
        guard let join = settleJoinGroups(candidates: joinCandidates(removing: lo, hi, container: container, rows: rows),
                                          override: joinGroups) else { return }
        // The ripple hollows out every row of its scope: an object straddling the passage is cut in two, and a mapping aimed
        // at it asks which piece it goes with — once, before anything is touched (@see EditViewModel+MappingCut).
        mappingCutGesture(bothSurvive: rippleSplitCandidates(lo: lo, hi: hi, container: container, rows: rows),
                          override: mappingOnCut) {
            rippleDeleteTimeSelectionAsked(lo: lo, hi: hi, container: container, rows: rows, join: join)
        }
    }

    private func rippleDeleteTimeSelectionAsked(lo: Double, hi: Double, container: UUID?, rows: Set<RippleRow>,
                                                join: Bool) {
        // Read BEFORE anything writes `timeSelection` (its didSet drops the ruler origin). The
        // band's marks and the loop live on the TIMELINE: a ripple scoped inside a group never moves them.
        let marksFollow = timeSelectionFromRuler && container == nil
        pushUndo()
        if marksFollow { tempoMapFollows.insert(nil) }
        defer { tempoMapFollows.remove(nil) }
        let rippled = rippleRemoveTimeRange(lo: lo, hi: hi, container: container, rows: rows,
                                            skipTimelineComments: marksFollow, joinGroups: join)
        // The marks move even when no object did (a ruler range over an empty stretch with only
        // marks after it is still time being removed). The timeline's comments are laid beside the
        // same material as the band's marks and travel with them.
        var marksMoved = false
        if marksFollow {
            let band = rippleMarkerLanes(removing: lo, hi)
            let notes = rippleComments(removing: lo, hi)
            let loop  = rippleLoopRegion(removing: lo, hi)   // all three run: no short-circuit
            let map = followTime { $0.removing($0.beat(at: lo)..<$0.beat(at: hi)) }     // the project's map too (M-TMP-12)
            marksMoved = band || notes || loop || map
        }
        guard rippled || marksMoved else {
            dropUndoPoint()
            return
        }
        selectedIDs   = []
        timeSelection = nil
        isDirty       = true
    }

    /// The marker band's share of a ruler ripple: the span [lo, hi] is taken out of every row,
    /// hidden ones included (hiding a row is not opting out of the timeline's time). Same rule as
    /// an object's own markers under a ripple (`splicedInTime`): a mark AFTER the hole slides back
    /// by its length; a point marker INSIDE it disappears (it named material that has gone); a
    /// region loses the part overlapping the hole and keeps the rest, and disappears if wholly
    /// swallowed. Pushes no undo — the ripple's own transaction holds it. Returns true if anything
    /// changed.
    @discardableResult
    func rippleMarkerLanes(removing lo: Double, _ hi: Double) -> Bool {
        guard hi - lo > 0.001 else { return false }
        var changed = false
        var survivors = Set<UUID>()
        for i in markerLanes.indices {
            let spliced = markerLanes[i].markers.splicedInTime(removing: lo, to: hi)
            survivors.formUnion(spliced.map(\.id))
            if spliced != markerLanes[i].markers {
                markerLanes[i].markers = spliced
                changed = true
            }
        }
        // A mark swallowed by the hole must not stay selected (⌫ would aim at nothing).
        if changed {
            let pruned = selectedAnnotations.filter {
                if case .laneMarker(_, let m) = $0 { return survivors.contains(m) }
                return true
            }
            if pruned != selectedAnnotations { selectedAnnotations = pruned }
        }
        return changed
    }

    /// The timeline's comments' share of a ruler ripple (@see `splicedInTime` on comments): one that
    /// starts after the hole slides back by its length, one that starts inside it goes, one that
    /// starts before it stays. Pushes no undo — the ripple's own transaction holds it (comments are
    /// in the undo snapshot). Returns true if anything changed.
    @discardableResult
    func rippleComments(removing lo: Double, _ hi: Double) -> Bool {
        guard hi - lo > 0.001 else { return false }
        let spliced = comments.splicedInTime(removing: lo, to: hi)
        guard spliced != comments else { return false }
        comments = spliced
        // A comment swallowed by the hole must not stay selected (⌫ would aim at nothing).
        pruneAnnotationSelection()
        return true
    }

    /// The scope of a ripple laid on OBJECTS.
    ///
    /// Read off `laneEntries`, hence off what is ON SCREEN, and that is why the callers filter
    /// their ids through `rippleVisibleIDs` first: an object with no display row would answer
    /// `nil` here — the whole timeline — for something that plainly lives inside a group.
    func rippleContainerID(forObjects ids: Set<UUID>) -> UUID? {
        rippleScope { ids.contains($0.item.id) }
    }

    /// The ones of `ids` that have a display row. A ripple is a DISPLAYED gesture from end to end:
    /// its scope comes from `laneEntries`, and the lanes it hollows out come from there too.
    ///
    /// The filter is not tidiness, it is the difference between a ripple and a wreck. A selection
    /// survives its group being folded — collapsing prunes nothing, and opening a group folds the
    /// sibling on its lane by itself — so a child one can no longer see stays perfectly selectable.
    /// Rippled as it is, it answers no container at all: the range would be carved out of the
    /// WHOLE session and would split the very group the object sits inside. And even given its
    /// true container by hand, the scope's lanes are not on screen either, so nothing would be
    /// carved while the group's children slid anyway — matter left standing, moved.
    ///
    /// Refusing is the honest answer rather than a repair: a ripple that names its lanes by what
    /// is on screen has nothing to name for an object one cannot see, and a scope one cannot see
    /// is collateral one cannot see coming. Unfolding the group puts the gesture back within reach.
    func rippleVisibleIDs(_ ids: Set<UUID>) -> Set<UUID> {
        let shown = Set(laneEntries.map(\.item.id))
        return ids.intersection(shown)
    }

    /// ⌥⌫ with objects selected and NO time selection: each one's span goes, and the scope closes
    /// over it. It is the ripple a hand reaches for first — an object is a passage one can see, so
    /// one selects it rather than tracing a range over it — and without this branch ⌥⌫ fell back
    /// on the plain delete, which removes the matter and leaves the hole gaping.
    ///
    /// The objects are taken from the LAST to the FIRST: closing a gap only ever moves what comes
    /// AFTER it, so those still to be done keep the positions just read. The other way round we
    /// would be guessing where they had slid to.
    ///
    /// A MIXED selection is rippled "like an object" (the user's decision of 9 December 2026, which
    /// replaces Q-D5): the selected FREE comments — those not carried by a selected group, which takes
    /// them along — are passages like the objects. Their span goes too, in the same last-to-first
    /// order and the same scope (the shallowest entry touched, objects and comments together), the
    /// rows being those of the objects AND of the comments. Example: O 0–1 s, C 2–4 s, X at 6 s on
    /// O's row, O and C selected → O and C go, X arrives at 3 s.
    @discardableResult
    func rippleDeleteSelectedObjects(mappingOnCut: MappingCutChoice? = nil) -> Bool {
        // `effectiveSelectedIDs`, not `selectedIDs`: a child whose ancestor is selected too is
        // dropped. Its span is already inside its parent's, and rippling it in the parent's own
        // scope would close the same gap twice.
        let remaining = rippleVisibleIDs(effectiveSelectedIDs).filter { !isSessionScaffold($0) }
        guard !remaining.isEmpty else { return false }
        // The selected comments a selected group does not already carry (`lane` = their DISPLAY row).
        let free = selectedCommentIDs.isEmpty ? [] : selectedFreeCommentsForCopy(copiedObjectIDs: effectiveSelectedIDs)
        let freeIDs = Set(free.map(\.id))
        // An infinite bus has no span to take out (the window it stores is hidden); its row still
        // counts, so its curves lose what the others' spans take.
        let spans = remaining.filter { find(id: $0)?.isInfiniteBus != true }
        guard !spans.isEmpty || !free.isEmpty else { return false }
        let container = rippleScope(touching: { remaining.contains($0.item.id) },
                                    touchingComments: { freeIDs.contains($0.id) })
        // The rows the SELECTED objects and comments sit on, read once: they go one by one and the
        // rows are what stays (@see RippleRow).
        let rows = rippleRows(forLanes: Set(laneEntries.filter { remaining.contains($0.item.id) }.map(\.displayLane))
                                .union(free.map(\.lane)))
        // An object of another row straddling one of the spans is cut in two by the ripple, and a mapping aimed at it asks
        // which piece it goes with — once for the whole gesture, read on the geometry as it is NOW (the spans are
        // taken one by one afterwards, but only what comes AFTER a gap ever moves).
        var straddled = spans.compactMap { find(id: $0) }.reduce(into: Set<UUID>()) { acc, o in
            acc.formUnion(rippleSplitCandidates(lo: o.startTime, hi: o.startTime + o.duration,
                                                container: container, rows: rows))
        }
        for c in free {
            straddled.formUnion(rippleSplitCandidates(lo: c.startTime, hi: c.endTime, container: container, rows: rows))
        }
        return mappingCutGesture(bothSurvive: straddled, override: mappingOnCut) {
            rippleDeleteSelectedObjectsAsked(spans, comments: freeIDs, container: container, rows: rows)
        } ?? false
    }

    private func rippleDeleteSelectedObjectsAsked(_ ids: Set<UUID>, comments commentIDs: Set<UUID>,
                                                  container: UUID?, rows: Set<RippleRow>) -> Bool {
        var remaining = ids
        var remainingNotes = commentIDs
        pushUndo()
        var closed = false
        // Re-read at every step rather than take a snapshot: a removal can have trimmed or
        // destroyed an object still on the list (two selected objects overlapping in time, on two
        // lanes of the same scope). An id that no longer resolves is simply dropped.
        while true {
            let obj = remaining.compactMap { find(id: $0) }.max(by: { $0.startTime < $1.startTime })
            let note = remainingNotes.compactMap { commentLocation(id: $0)?.comment }
                .max(by: { $0.startTime < $1.startTime })
            // The LAST one first, whichever kind (an object wins a tie: a comment is laid over matter).
            let span: (lo: Double, hi: Double)
            if let obj, note == nil || obj.startTime >= note!.startTime {
                remaining.remove(obj.id)
                span = (obj.startTime, obj.startTime + obj.duration)
            } else if let note {
                remainingNotes.remove(note.id)
                span = (note.startTime, note.endTime)
            } else { break }
            if rippleRemoveTimeRange(lo: span.lo, hi: span.hi, container: container, rows: rows) { closed = true }
        }
        guard closed else { dropUndoPoint(); return false }
        selectedIDs = []
        isDirty     = true
        return true
    }

    /// ⌥⌫ on COMMENTS alone (Q-I2): a comment is a passage one can see, like an object, so its
    /// span goes and the scope closes behind it — on the comment's own row, and on whatever shares
    /// that display row with it (an object there is carved like any matter in a ripple). The
    /// comments are taken from the LAST to the FIRST, as the objects are: closing a gap only moves
    /// what comes after it. ONE undo step; nothing happens (no undo point) if nothing closed.
    @discardableResult
    func rippleDeleteSelectedComments() -> Bool {
        let selected = Set(selectedCommentIDs)
        let placed = visibleComments.filter { selected.contains($0.id) }
        guard !placed.isEmpty else { return false }
        let container = rippleScope(touching: { _ in false },
                                    touchingComments: { selected.contains($0.id) })
        let rows = rippleRows(forLanes: Set(placed.map(\.displayLane)))
        var remaining = placed.map(\.id)
        pushUndo()
        var closed = false
        while let c = remaining.compactMap({ commentLocation(id: $0)?.comment })
                .max(by: { $0.startTime < $1.startTime }) {
            remaining.removeAll { $0 == c.id }
            if rippleRemoveTimeRange(lo: c.startTime, hi: c.endTime,
                                     container: container, rows: rows) { closed = true }
        }
        guard closed else { dropUndoPoint(); return false }
        selectedAnnotations = []
        isDirty = true
        return true
    }

    /// The hole an ⌥ cut-by-dragging would close: the half the gesture throws away, read off the
    /// object one GRABBED. Pulling right keeps the left, so what goes is [the cut → that object's
    /// end]; pulling left is its mirror image. `nil` if the object has gone or the half is empty.
    ///
    /// It is the grabbed object that gives the length, and not the widest of the selection: a
    /// gesture has one grip, and it is what one is holding that has to answer for what it does.
    func rippleCutRange(grabbedID: UUID, atTime t: Double, keeping: CutKeepSide) -> (lo: Double, hi: Double)? {
        guard let obj = find(id: grabbedID) else { return nil }
        let s = obj.startTime, e = s + obj.duration
        let range = keeping == .left ? (lo: t, hi: e) : (lo: s, hi: t)
        return range.hi > range.lo + 0.001 ? range : nil
    }

    /// ⌥ + cut by dragging: the half pulled away goes, and the scope closes up over its span. The
    /// scope is read the same way as for the time selection — the shallowest of the objects the
    /// cut aims at.
    func rippleCut(ids: [UUID], grabbedID: UUID, atTime t: Double, keeping: CutKeepSide,
                   mappingOnCut: MappingCutChoice? = nil) {
        guard let range = rippleCutRange(grabbedID: grabbedID, atTime: t, keeping: keeping) else { return }
        let lanes = Set(laneEntries.filter { ids.contains($0.item.id) }.map(\.displayLane))
        let container = rippleContainerID(forLanes: lanes)
        let rows = rippleRows(forLanes: lanes)
        // The cut itself keeps ONE side (the mappings follow the survivor, no question); what asks is the ripple that closes
        // over it, which hollows out every row of the scope and cuts in two what straddles the span.
        mappingCutGesture(bothSurvive: rippleSplitCandidates(lo: range.lo, hi: range.hi, container: container, rows: rows),
                          override: mappingOnCut) {
            rippleCutAsked(range: range, container: container, rows: rows)
        }
    }

    private func rippleCutAsked(range: (lo: Double, hi: Double), container: UUID?, rows: Set<RippleRow>) {
        pushUndo()
        guard rippleRemoveTimeRange(lo: range.lo, hi: range.hi, container: container, rows: rows) else {
            dropUndoPoint()
            return
        }
        // No `selectedIDs = []` here: the selection follows the matter, same rule as an ordinary
        // cut (@see EditViewModel+Cut). Whatever `carveTimeRange` swallows is pruned by
        // `remove(id:)`; what survives keeps its id — `keeping: .left` truncates it in place,
        // `.right` only advances its start — so a selected grabbed object is simply still there,
        // still named the same, with nothing to rewrite.
        timeSelection = nil
        isDirty       = true
    }
}
