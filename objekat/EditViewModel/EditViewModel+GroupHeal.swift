import Foundation

// MARK: - Réunir (join): several objects that follow each other on a lane become ONE
//
// Groups first (the counterpart of the Cut tool: "group / edit / separate, then repair"), then MIDI clips,
// auxes and audio clips, by the same gesture and the same rules.
//
// THE RULES
//
//   • Input: ≥ 2 objects of ONE kind, same parent, same lane, following each other. A GAP between them is fine,
//     it stays a silence inside the result; something else lying in it is not. Overlapping is refused,
//     except for notes, which mix. Audio clips only when they are one source, continuous and touching:
//     one clip reads one stretch of one file, it cannot hold a silence. More than two are joined
//     in one go. A looping object, an infinite bus, a consolidated instance, an ARA source, the stage of an
//     open consolidated object or a bake refuses the whole (the entry is greyed, its tooltip says why).
//   • Result: ONE object. Its window is the union; it keeps the id, the name, the settings, the
//     plugins and the sends of the LEFT one, whatever the right one's are; the fade-in is the left's, the
//     fade-out the last one's, none at the junctions. The curves are joined end to end; one that only the
//     right one carried is kept, held at the left one's own setting until then (@see healChainedAutomation).
//   • Notes: what an outer edge masks stays masked there, what the junction masked goes (@see MidiContentWindow).
//   • What aimed at the right one (a send to an aux, a sidechain key) aims at the survivor.
//
// INSIDE TWO GROUPS
//
//   • The CHILDREN of both pieces are first CROPPED to their own piece at the junction (and only
//     there — the outer edges keep whatever overflow they had): a child that a window-only cut
//     duplicated therefore reappears as its two halves, and a child that is wholly outside its
//     piece's window (inaudible there) is dropped. That is what keeps the heal SOUND-PRESERVING
//     even for a child edited after the cut. Then what is jointive is joined:
//       - sub-groups (same lane, same settings, same label): healed recursively;
//       - audio clips: glued into ONE clip if same file, edges touching, source offset continuous
//         (the source offset is in SOURCE seconds — speed is taken into account, and the reverse
//         case has its own relation), same speed and direction, same gain/pan/mute/stem, equivalent
//         plugins and sends, compatible curves; the junction fades go;
//       - MIDI clips: one clip if same instrument and equivalent settings;
//       - auxes: glued under the same conditions as a clip (the senders that aimed at the right
//         one are re-aimed at the left, project-wide);
//       - anything else stays side by side, which is exactly what it sounded like before.
//   • After a window-only cut, healing gives back exactly the original: the same children (the
//     originals' ids), nothing left to glue.
//   • ONE undo point.
//
// The pure parts (cropping, gluing, equivalence, curve and marker joins) work on VALUES; the model
// and the engine are only touched by `performGroupHeal`, which does what case 3 of `_splitInternal`
// does (capture the plugin states, remove the pieces from the engine, put the merged group back).

/// Why a join is refused.
enum GroupHealRefusal: Error, Equatable {
    /// Fewer than two objects concerned.
    case needTwo
    /// The objects do not share a parent.
    case differentParents
    /// Another lane, an overlap (notes aside), or an object left alone.
    case notJointive
    /// Objects of different kinds on one lane.
    case mixedKinds
    /// Something else lies on the lane between the two.
    case obstructed
    /// Two sounds that are not the same source, continuous: one audio clip cannot hold both.
    case audioNotContinuous
    /// A looping object, an infinite bus, a consolidated instance, an open session's stage, a bake, an ARA source.
    case special

    /// The sentence the command API answers with (machine contract, English).
    var message: String {
        switch self {
        case .needTwo:            return "at least two objects are needed to join"
        case .differentParents:   return "the objects do not share the same parent"
        case .notJointive:        return "the objects cannot be joined (they must follow each other on one lane, without overlapping)"
        case .mixedKinds:         return "objects of different kinds cannot be joined"
        case .obstructed:         return "another object lies between them on the lane"
        case .audioNotContinuous: return "audio clips join only when they are one source, continuous and touching"
        case .special:            return "a looping object, an infinite bus, a consolidated group, an open session, an ARA source or a render under way prevents the join"
        }
    }

    /// The tooltip of the greyed menu entry.
    var tooltipKey: String {
        switch self {
        case .needTwo, .notJointive: return "menu.context.healGroups.refused.notJointive"
        case .differentParents:      return "menu.context.healGroups.refused.parents"
        case .mixedKinds:            return "menu.context.healGroups.refused.mixed"
        case .obstructed:            return "menu.context.healGroups.refused.obstructed"
        case .audioNotContinuous:    return "menu.context.healGroups.refused.audio"
        case .special:               return "menu.context.healGroups.refused.special"
        }
    }
}

/// What a heal will do: the chains of pieces to merge, each ordered by start (≥ 2 ids).
struct GroupHealPlan: Equatable {
    var chains: [[UUID]]
}

/// What a heal did.
struct GroupHealReport: Equatable {
    /// The merged groups (the left piece's id of each chain).
    var mergedIDs: [UUID]
    /// Pieces absorbed (ids that no longer exist).
    var absorbedPieceIDs: [UUID]
    /// Objects that vanished inside the groups (glued into a neighbour, or dropped as wholly
    /// outside their piece's window).
    var goneChildIDs: [UUID]
    /// How many pairs of children were glued / healed into one.
    var gluedCount: Int
}

/// What the recursion accumulates.
struct GroupHealContext {
    /// Object of the right-hand side → the left-hand object it became part of.
    var idMap: [UUID: UUID] = [:]
    /// Every object that vanished (glued, or dropped because wholly outside its piece).
    var gone: [UUID] = []
    var glued = 0
}

extension EditViewModel {

    /// Two edges closer than this (seconds) touch. Below one sample at any rate in use.
    static let healEps: Double = 1e-5
    /// Two source offsets closer than this (source seconds) are continuous.
    static let healSourceEps: Double = 1e-6

    // MARK: - Planning (what the menu asks)

    /// Can these objects be joined, and into which chains? `zone`: the time selection's range; a junction
    /// (the gap between the two included) counts only if the range COVERS it, and an object of the range that
    /// has no partner is simply not concerned; without one (a selection of objects) every object must belong
    /// to a chain. Two objects follow each other when they are of the same kind, on the same lane of the same
    /// parent, with nothing else between them: a GAP is allowed (it stays a silence), an overlap is not —
    /// except for notes, which mix. Audio clips join only when they are one source, continuous.
    ///
    /// Pure read of the model — nothing is touched.
    func planGroupHeal(ids: [UUID], zone: ClosedRange<Double>? = nil) -> Result<GroupHealPlan, GroupHealRefusal> {
        struct Row: Hashable { let parent: UUID?; let lane: Int }
        var seen = Set<UUID>()
        var rows: [Row: [SoundObject]] = [:]
        var parents = Set<UUID?>()
        for id in ids {
            guard seen.insert(id).inserted, let o = find(id: id) else { continue }
            let parent = parentGroup(for: id)?.id
            parents.insert(parent)
            rows[Row(parent: parent, lane: o.lane), default: []].append(o)
        }
        guard rows.values.reduce(0, { $0 + $1.count }) >= 2 else { return .failure(.needTwo) }
        if zone == nil {
            if rows.values.contains(where: { $0.contains(where: healIsSpecial) }) { return .failure(.special) }
            guard parents.count == 1 else { return .failure(.differentParents) }
        }

        var chains: [[SoundObject]] = []
        var strays = 0
        var why: GroupHealRefusal? = nil
        for (row, members) in rows {
            let sorted = members.sorted { $0.startTime < $1.startTime }
            let siblings = row.parent.flatMap { find(id: $0) }.map { Self.healChildren(of: $0) } ?? items
            var run: [SoundObject] = [sorted[0]]
            var runEnd = sorted[0].startTime + sorted[0].duration
            for g in sorted.dropFirst() {
                let end = g.startTime + g.duration
                if let refusal = healPairRefusal(run[run.count - 1], g, junction: runEnd, zone: zone, siblings: siblings) {
                    why = why ?? refusal
                    if run.count >= 2 { chains.append(run) } else { strays += 1 }
                    run = [g]
                    runEnd = end
                } else {
                    run.append(g)
                    runEnd = max(runEnd, end)
                }
            }
            if run.count >= 2 { chains.append(run) } else { strays += 1 }
        }
        guard !chains.isEmpty else {
            return .failure(why ?? (parents.count > 1 ? .differentParents : .notJointive))
        }
        if zone == nil && strays > 0 { return .failure(why ?? .notJointive) }

        // A looping or consolidated group straddling a junction cannot be cropped: refuse now,
        // rather than half way through.
        for chain in chains {
            for k in 0..<(chain.count - 1) {
                let l = chain[k], r = chain[k + 1]
                if Self.healChildren(of: l).contains(where: { healStraddlerBlocks($0, at: l.startTime + l.duration) })
                    || Self.healChildren(of: r).contains(where: { healStraddlerBlocks($0, at: r.startTime) }) {
                    return .failure(.special)
                }
            }
        }
        chains.sort { ($0[0].lane, $0[0].startTime) < ($1[0].lane, $1[0].startTime) }
        return .success(GroupHealPlan(chains: chains.map { $0.map(\.id) }))
    }

    /// An object no join can take, whatever lies beside it.
    private func healIsSpecial(_ o: SoundObject) -> Bool {
        if o.isInfiniteBus || isSessionScaffold(o.id) || isBaking(o.id) || o.araSource != nil { return true }
        if o.isGroup { return o.consolidateID != nil || isLoopedGroupPorthole(o) }
        return o.loopEnabled
    }

    /// Why `r` cannot follow `l` in one object (nil = it can). `junction`: where what has been joined so far
    /// ends (`l`'s own end, or further when notes overlap).
    private func healPairRefusal(_ l: SoundObject, _ r: SoundObject, junction: Double,
                                 zone: ClosedRange<Double>?, siblings: [SoundObject]) -> GroupHealRefusal? {
        let eps = Self.healEps
        if healIsSpecial(l) || healIsSpecial(r) { return .special }
        if let zone, !(zone.lowerBound < min(junction, r.startTime) && max(junction, r.startTime) < zone.upperBound) {
            return .notJointive
        }
        switch (l.kind, r.kind) {
        case (.group, .group):               if groupType(of: l.id) != groupType(of: r.id) { return .mixedKinds }
        case (.aux, .aux):                   break
        case (.midiClip, .midiClip):         break
        case (.clip, .clip):
            guard l.isPicture == r.isPicture else { return .mixedKinds }
            guard Self.healContinuousOffset(l, r) != nil else { return .audioNotContinuous }
        default:
            return .mixedKinds
        }
        if r.startTime < junction - eps, !l.isMIDI { return .notJointive }
        let between = siblings.contains {
            $0.id != l.id && $0.id != r.id && $0.lane == l.lane && !$0.isInfiniteBus
                && $0.startTime < r.startTime - eps && $0.startTime + $0.duration > junction + eps
        }
        return between ? .obstructed : nil
    }

    /// True if `obj` straddles `junction` and could not be cropped there (a looping or consolidated
    /// group, a looping or ARA clip), looking inside the groups that will be healed in turn.
    private func healStraddlerBlocks(_ obj: SoundObject, at junction: Double) -> Bool {
        let eps = Self.healEps
        guard !obj.isInfiniteBus else { return false }
        let start = obj.startTime, end = obj.startTime + obj.duration
        guard start < junction - eps, end > junction + eps else { return false }
        switch obj.kind {
        case .clip, .midiClip:
            return obj.loopEnabled || obj.araSource != nil
        case .aux:
            return false
        case .group(let children, _):
            if isLoopedGroupPorthole(obj) || obj.consolidateID != nil { return true }
            return children.contains { healStraddlerBlocks($0, at: junction) }
        }
    }

    static func healChildren(of obj: SoundObject) -> [SoundObject] {
        if case .group(let children, _) = obj.kind { return children }
        return []
    }

    // MARK: - Doors

    /// Joins the objects of a selection (the menu's `.objects` scope, `group.heal`).
    @discardableResult
    func healGroups(ids: [UUID]) -> Result<GroupHealReport, GroupHealRefusal> {
        switch planGroupHeal(ids: ids) {
        case .failure(let why): return .failure(why)
        case .success(let plan): return performGroupHeal(plan)
        }
    }

    /// Joins the objects the time selection crosses whose junction it covers (the menu's `.zone`
    /// scope, `timesel.heal`).
    @discardableResult
    func healGroups(inZone sel: TimeSelection) -> Result<GroupHealReport, GroupHealRefusal> {
        let ids = timeSelectionTargets(sel).map(\.item.id)
        switch planGroupHeal(ids: ids, zone: sel.timeRange) {
        case .failure(let why): return .failure(why)
        case .success(let plan): return performGroupHeal(plan)
        }
    }

    /// The object menu's entry, or nil when the scope holds fewer than two objects (nothing to
    /// join, nothing to say). Greyed, with the reason as its tooltip, when they cannot be joined.
    func healMenuEntry(scope: ObjectActionScope, targetIDs: [UUID]) -> ObjectMenuEntry? {
        guard Set(targetIDs).filter({ find(id: $0) != nil }).count >= 2 else { return nil }
        let zone: ClosedRange<Double>?
        if case .zone(let sel) = scope { zone = sel.timeRange } else { zone = nil }
        switch planGroupHeal(ids: targetIDs, zone: zone) {
        case .success:
            return ObjectMenuEntry(action: .healGroups, title: L("menu.context.healGroups"),
                                   toolTip: L("menu.context.healGroups.help"))
        case .failure(let why):
            return ObjectMenuEntry(action: .healGroups, title: L("menu.context.healGroups"),
                                   isEnabled: false, toolTip: L(why.tooltipKey))
        }
    }

    // MARK: - Execution (model + engine)

    /// Merges every chain of the plan. ONE undo point, popped if nothing could be done. A chain
    /// that fails half way (it cannot, the plan has checked, but a value-level refusal is
    /// possible) leaves its pieces untouched and the others go on.
    func performGroupHeal(_ plan: GroupHealPlan) -> Result<GroupHealReport, GroupHealRefusal> {
        pushUndo()

        var report = GroupHealReport(mergedIDs: [], absorbedPieceIDs: [], goneChildIDs: [], gluedCount: 0)
        var projectMap: [UUID: UUID] = [:]
        var soloPairs: [(from: UUID, to: UUID)] = []
        var refusal: GroupHealRefusal? = nil

        for chain in plan.chains {
            let live = chain.compactMap { find(id: $0) }
            guard live.count == chain.count, live.count >= 2 else { continue }
            let parent = parentGroup(for: live[0].id)
            // The plugin states, frozen BEFORE the engine instances are destroyed: the children
            // keep their ids and their `stateXML`, so the re-sync restores their settings.
            let pieces = live.map { withCapturedPluginStates($0) }

            var ctx = GroupHealContext()
            var merged = pieces[0]
            do {
                for k in 1..<pieces.count {
                    merged = try healPair(merged, pieces[k], ctx: &ctx)
                }
            } catch {
                refusal = (error as? GroupHealRefusal) ?? .special
                continue
            }
            merged = Self.healRetargeted(merged, ctx.idMap)

            // The pieces leave the engine, then the model; the merged group takes their place.
            for p in live { removeFromEngine(p) }
            let gone = Set(chain)
            if let parent {
                update(id: parent.id) { obj in
                    guard case .group(let pChildren, let pExpanded) = obj.kind else { return }
                    obj.kind = .group(children: pChildren.filter { !gone.contains($0.id) },
                                      isExpanded: pExpanded)
                }
                addChild(merged, toGroupID: parent.id)
            } else {
                items.removeAll { gone.contains($0.id) }
                items.append(merged)
                syncAdd(merged)
            }

            report.mergedIDs.append(merged.id)
            report.absorbedPieceIDs.append(contentsOf: chain.dropFirst())
            report.goneChildIDs.append(contentsOf: ctx.gone)
            report.gluedCount += ctx.glued
            for (from, to) in ctx.idMap { projectMap[from] = to }
            for piece in chain.dropFirst() { soloPairs.append((piece, chain[0])) }
            for (from, to) in ctx.idMap { soloPairs.append((from, to)) }
        }

        guard !report.mergedIDs.isEmpty else {
            dropUndoPoint()
            return .failure(refusal ?? .notJointive)
        }

        // What outside the groups aimed at an object that was glued into a neighbour (a send to an
        // aux, a sidechain key, a curve on a send) now aims at the survivor.
        if !projectMap.isEmpty {
            let before = items
            items = items.map { Self.healRetargeted($0, projectMap) }
            healRecompileSenders(from: before, to: items)
        }
        resyncAllSends()
        inheritSolo(soloPairs)
        forgetSolo(report.absorbedPieceIDs + report.goneChildIDs)
        selectedIDs = Set(report.mergedIDs)
        let vanished = Set(report.absorbedPieceIDs + report.goneChildIDs)
        selectedCrossfades = selectedCrossfades.filter { !vanished.contains($0.left) && !vanished.contains($0.right) }
        pruneAnnotationSelection()
        isDirty = true
        return .success(report)
    }

    /// `obj` (sub-tree included) with whatever aimed at an object of `map` aimed at its survivor. A sender fed
    /// BOTH halves of an aux (what cutting an aux makes it do): it keeps one send, not two to the same aux.
    static func healRetargeted(_ obj: SoundObject, _ map: [UUID: UUID]) -> SoundObject {
        guard !map.isEmpty else { return obj }
        func sends(_ o: SoundObject) -> SoundObject {
            var o = o
            for old in o.sends.map(\.auxID) {
                guard let new = map[old] else { continue }
                o = o.sends.contains { $0.auxID == new } ? o.removingSends([old])
                                                         : o.retargetingSend(from: old, to: new)
            }
            if case .group(let children, let isExpanded) = o.kind {
                o.kind = .group(children: children.map(sends), isExpanded: isExpanded)
            }
            return o
        }
        return remappingSends(sends(obj), using: map)
    }

    /// The chains whose send markers, or whose sends' own plugins, a join has just changed are compiled again
    /// (the sends themselves follow with the bridge sync).
    private func healRecompileSenders(from before: [SoundObject], to after: [SoundObject]) {
        for (a, b) in zip(before, after) where a != b {
            if a.sends.map(\.plugins) != b.sends.map(\.plugins) { compileRack(objectID: b.id) }
            else if ObjectPlugin.sendMarkerPlaces(in: a.plugins) != ObjectPlugin.sendMarkerPlaces(in: b.plugins) {
                recompileForSendMarker(b.id)
            }
            healRecompileSenders(from: Self.healChildren(of: a), to: Self.healChildren(of: b))
        }
    }

    // MARK: - Joining two objects (values)

    /// ONE object out of `l` then `r`, of the same kind (the plan has checked what can follow what). The LEFT
    /// one gives its identity and its settings, whatever the right one's are.
    func healPair(_ l: SoundObject, _ r: SoundObject, ctx: inout GroupHealContext) throws -> SoundObject {
        let merged: SoundObject?
        switch (l.kind, r.kind) {
        case (.group, .group):       return try healPairValues(l, r, ctx: &ctx)
        case (.midiClip, .midiClip): merged = healJoinMidi(l, r, map: ctx.idMap)
        case (.aux, .aux):           merged = healJoinAux(l, r, map: ctx.idMap)
        case (.clip, .clip):         merged = healJoinClip(l, r, map: ctx.idMap)
        default:                     merged = nil
        }
        guard let merged else { throw GroupHealRefusal.special }
        ctx.idMap[r.id] = l.id          // a send, a key that named the right one names the survivor
        return merged
    }

    // MARK: - Healing two groups (values)

    /// ONE group out of `l` and `r`, consecutive pieces of the same lane (`r` starts where `l`
    /// ends, or later: the gap between them holds nothing). Neither is modified; nothing is touched
    /// in the model or the engine.
    /// `rightIn`: what the content of `r` is counted in when it is no longer what the model says.
    func healPairValues(_ l: SoundObject, _ r: SoundObject, rightIn: TempoFrame? = nil, ctx: inout GroupHealContext) throws -> SoundObject {
        guard case .group(let lch, let lexp) = l.kind, case .group(let rch, let rexp) = r.kind else {
            throw GroupHealRefusal.special
        }
        let eps = Self.healEps
        let junction = r.startTime
        let leftEnd = l.startTime + l.duration
        let touching = abs(junction - leftEnd) <= eps

        // 1. Each piece's children are cropped to the piece, at the junction only.
        var left: [SoundObject] = []
        for c in lch {
            if let kept = try healCropped(c, lo: nil, hi: touching ? junction : leftEnd) { left.append(kept) } else { ctx.gone.append(c.id) }
        }
        var right: [SoundObject] = []
        for c in rch {
            if let kept = try healCropped(c, lo: junction, hi: nil) { right.append(kept) } else { ctx.gone.append(c.id) }
        }
        // The left one's map rules; nothing moves, the notes of the right one are counted again (M-TMP-16).
        let into = tempoFrame(inside: l.id), was = r.ownTempo ?? rightIn ?? tempoFrame(inside: r.id)
        right = right.map { recounted($0, from: was, to: into) }

        // 2. What touches at the junction is joined: auxes, then sub-groups, then clips and MIDI —
        //    in that order, because a sub-group's recursion and a clip's sends both read the table
        //    of auxes already joined.
        var consumed = Set<Int>()
        for pass in 0..<3 {
            for ri in right.indices where !consumed.contains(ri) {
                let rObj = right[ri]
                let wantsPass = rObj.isAux ? 0 : (rObj.isGroup ? 1 : 2)
                guard wantsPass == pass else { continue }

                // An infinite aux has no edge: its twin on the left is the same bus.
                if rObj.isInfiniteBus {
                    guard rObj.isAux,
                          let li = left.firstIndex(where: {
                              $0.isAux && $0.isInfiniteBus && $0.lane == rObj.lane
                                  && Self.healMixEquivalent($0, rObj, ctx.idMap) }) else { continue }
                    consumed.insert(ri)
                    ctx.idMap[rObj.id] = left[li].id
                    ctx.gone.append(rObj.id)
                    ctx.glued += 1
                    continue
                }
                guard touching, abs(rObj.startTime - junction) <= eps else { continue }

                for li in left.indices {
                    let lObj = left[li]
                    guard lObj.lane == rObj.lane, !lObj.isInfiniteBus,
                          abs(lObj.startTime + lObj.duration - junction) <= eps else { continue }
                    var merged: SoundObject? = nil
                    switch (lObj.kind, rObj.kind) {
                    case (.clip, .clip):
                        merged = healGlueClip(lObj, rObj, map: ctx.idMap)
                    case (.midiClip, .midiClip):
                        merged = healGlueMidi(lObj, rObj, map: ctx.idMap)
                    case (.aux, .aux):
                        merged = healGlueAux(lObj, rObj, map: ctx.idMap)
                    case (.group, .group):
                        guard Self.healSubgroupsMatch(lObj, rObj, ctx.idMap),
                              !isLoopedGroupPorthole(lObj), !isLoopedGroupPorthole(rObj) else { break }
                        var sub = ctx
                        if let m = try? healPairValues(lObj, rObj, rightIn: into, ctx: &sub) {
                            merged = m
                            ctx = sub
                        }
                    default:
                        break
                    }
                    if let merged {
                        left[li] = merged
                        consumed.insert(ri)
                        ctx.idMap[rObj.id] = lObj.id
                        ctx.gone.append(rObj.id)
                        ctx.glued += 1
                        break
                    }
                }
            }
        }
        var children = left
        for ri in right.indices where !consumed.contains(ri) { children.append(right[ri]) }

        // 3. The group itself: the LEFT piece's identity, the union of the windows.
        var m = l
        healExtend(&m, by: r, automation: healChainedAutomation(l, r, auxMap: ctx.idMap))
        // The notes of the two pieces, in ABSOLUTE time: a deep cut shared them out by the START
        // rule (the two lists never hold the same note), a window-only cut gave each half ALL of
        // them (the right half with fresh ids). Both come back together here: a note both halves
        // hold — same row, same place, same length — is ONE, the one the half whose window shows
        // it keeps (the start rule at the junction), under its ORIGINAL id (@see healJoinedComments).
        m.comments = Self.healJoinedComments(l.comments, r.comments, junction: junction)
        m.kind = .group(children: children, isExpanded: lexp || rexp)
        return m
    }

    /// @see `TimelineComment.joined` (pure, tested alone).
    static func healJoinedComments(_ l: [TimelineComment], _ r: [TimelineComment],
                                   junction: Double) -> [TimelineComment] {
        TimelineComment.joined(l, r, junction: junction)
    }

    // MARK: - Cropping a child to its piece

    /// `obj` restricted to `[lo, hi]` (either bound may be nil = no limit): nil if nothing of it
    /// is inside. The ids and the plugins are kept — it is the same object, shorter. A piece cut
    /// off at an edge is born bare on that side, like a cut (@see `freshCutCurve`).
    func healCropped(_ obj: SoundObject, lo: Double?, hi: Double?) throws -> SoundObject? {
        guard !obj.isInfiniteBus else { return obj }
        let eps = Self.healEps
        var o = obj
        if let hi, o.startTime + o.duration > hi + eps {
            if o.startTime >= hi - eps { return nil }
            o = try healKeepLeft(o, at: hi)
        }
        if let lo, o.startTime < lo - eps {
            if o.startTime + o.duration <= lo + eps { return nil }
            o = try healKeepRight(o, at: lo)
        }
        return o
    }

    /// Cropping something that straddles the junction cannot be done for these: refuse.
    private func healAssertCroppable(_ o: SoundObject) throws {
        switch o.kind {
        case .clip, .midiClip:
            if o.loopEnabled || o.araSource != nil { throw GroupHealRefusal.special }
        case .aux:
            break
        case .group:
            if isLoopedGroupPorthole(o) || o.consolidateID != nil { throw GroupHealRefusal.special }
        }
    }

    /// `o` without what follows `t` (absolute): the LEFT half of a cut, same id.
    private func healKeepLeft(_ o: SoundObject, at t: Double) throws -> SoundObject {
        try healAssertCroppable(o)
        let rel = t - o.startTime
        var n = o
        n.duration = rel
        n.fadeIn = min(o.fadeIn, rel)
        n.fadeOut = 0
        n.fadeOutCurve = Self.freshCutCurve
        n.automation = o.automation.splitInTime(at: rel).left
        n.markers = o.markers.splitInTime(at: rel).left
        n.comments = o.comments.partitioned(at: t).left   // a sub-group's notes: the start rule
        switch o.kind {
        case .clip:
            n.takeMatter(of: o.reading, from: 0)
        case .midiClip:
            adopt(midiPiece(of: o, from: 0, to: rel, freshIDs: false), in: &n)
        case .aux, .group:
            break   // a window: its content (a group's children) is not cut here
        }
        return n
    }

    /// `o` without what precedes `t` (absolute): the RIGHT half of a cut, same id.
    private func healKeepRight(_ o: SoundObject, at t: Double) throws -> SoundObject {
        try healAssertCroppable(o)
        let rel = t - o.startTime
        let newDuration = o.duration - rel
        var n = o
        n.startTime = t
        n.duration = newDuration
        n.fadeIn = 0
        n.fadeInCurve = Self.freshCutCurve
        n.fadeOut = min(o.fadeOut, newDuration)
        n.automation = o.automation.splitInTime(at: rel).right
        n.markers = o.markers.splitInTime(at: rel).right
        n.comments = o.comments.partitioned(at: t).right   // a sub-group's notes: the start rule
        switch o.kind {
        case .clip:
            n.takeMatter(of: o.reading, from: rel)
        case .midiClip:
            adopt(midiPiece(of: o, from: rel, freshIDs: false), in: &n)
        case .aux, .group:
            break
        }
        return n
    }

    // MARK: - Gluing two neighbours into one
    //
    // `healGlue…`: two children of a healed group, joined only when nothing can be heard of it (the same
    // settings on both sides, touching). `healJoin…`: the gesture itself, where the left one's settings rule.

    /// The source offset of the ONE audio clip `a` then `b` would make, nil if they are not the same matter,
    /// touching and continuous.
    static func healContinuousOffset(_ a: SoundObject, _ b: SoundObject) -> Double? {
        guard case .clip(let fa, let soa, let fda, let sra, let ra) = a.kind,
              case .clip(let fb, let sob, let fdb, let srb, let rb) = b.kind,
              fa == fb, ra == rb, abs(sra - srb) < 1e-9, abs(fda - fdb) < 1e-6,
              a.lane == b.lane, a.consolidateID == b.consolidateID,
              !a.hasSpeedCurve, !b.hasSpeedCurve,
              abs((a.startTime + a.duration) - b.startTime) <= healEps else { return nil }
        // The source offset is in SOURCE seconds: a piece of `d` timeline seconds consumes
        // `d × speed` of the file. Forward: the right one starts where the left one stops. In
        // reverse the roles of the two edges swap (@see ClipReading.window).
        if !ra { return abs(sob - (soa + a.duration * sra)) <= healSourceEps ? soa : nil }
        return abs(soa - (sob + b.duration * sra)) <= healSourceEps ? sob : nil
    }

    /// ONE audio clip out of `a` then `b`, or nil if they are not the same matter, continuous.
    func healGlueClip(_ a: SoundObject, _ b: SoundObject, map: [UUID: UUID]) -> SoundObject? {
        guard let offset = Self.healContinuousOffset(a, b), Self.healMixEquivalent(a, b, map),
              let auto = healStrictAutomation(a, b, map: map) else { return nil }
        var m = a
        healExtend(&m, by: b, automation: auto)
        m.sourceOffset = offset
        return m
    }

    private func healJoinClip(_ a: SoundObject, _ b: SoundObject, map: [UUID: UUID]) -> SoundObject? {
        guard let offset = Self.healContinuousOffset(a, b) else { return nil }
        var m = a
        healExtend(&m, by: b, automation: healChainedAutomation(a, b, auxMap: map))
        m.sourceOffset = offset
        return m
    }

    /// ONE MIDI clip out of `a` then `b`: if the instrument and the settings are the same.
    func healGlueMidi(_ a: SoundObject, _ b: SoundObject, map: [UUID: UUID]) -> SoundObject? {
        guard a.isMIDI, b.isMIDI, a.lane == b.lane, a.mpe == b.mpe, a.tuningRole == b.tuningRole,
              abs((a.startTime + a.duration) - b.startTime) <= Self.healEps,
              Self.healMixEquivalent(a, b, map),
              let auto = healStrictAutomation(a, b, map: map) else { return nil }
        return healMidiContent(a, b, automation: auto)
    }

    private func healJoinMidi(_ a: SoundObject, _ b: SoundObject, map: [UUID: UUID]) -> SoundObject? {
        healMidiContent(a, b, automation: healChainedAutomation(a, b, auxMap: map))
    }

    /// `a` stretched over `b`, its notes and `b`'s in one clip (@see MidiContentWindow.joined): what is masked at
    /// the two outer ends stays there, what is masked at the junction goes, a note a cut went through is whole.
    private func healMidiContent(_ a: SoundObject, _ b: SoundObject, automation: [AutomationLane]) -> SoundObject {
        let offset = beats(of: a.id, at: a.startTime, to: b.startTime - a.startTime)
        let lengthA = beats(of: a.id, at: a.startTime, to: a.duration)
        // Two roles in one clip: the reference stays one, anything else is free, and every note keeps the height it was heard at.
        let role = a.tuningRole == b.tuningRole ? a.tuningRole : [a.tuningRole, b.tuningRole].contains(.reference) ? .reference : nil
        let a = a.tuningRole == role ? a : frozenTuning(a), b = b.tuningRole == role ? b : frozenTuning(b)
        var m = a
        m.tuningRole = role
        healExtend(&m, by: b, automation: automation)
        // Two windows on ONE sequence that follow each other: one longer window on it.
        if a.mpe == b.mpe, let ra = a.liveMidiSequence, let rb = b.liveMidiSequence, ra.id == rb.id,
           abs(offset - lengthA) < 1e-4, abs(ra.offsetBeats + offset - rb.offsetBeats) < 1e-4 {
            let notes = a.midiNotes.filter { $0.startBeat < lengthA - MidiContentWindow.epsilon }
                      + MidiContentWindow.rebased(b.midiNotes, by: -offset)
            m.kind = .midiClip(notes: notes, lengthBeats: offset + b.midiLengthBeats)
            m.midiSequence = ra.signed(notes)
            m.midiExpressions = MidiExpressions.joined(a.midiExpressions, lengthA: lengthA, b.midiExpressions, atBeat: offset)
            return m
        }
        // One MPE, the other not: the clip is MPE, and curves nobody heard do not come to light.
        func heard(_ o: SoundObject) -> SoundObject {
            var o = absorbingMidiSequence(o)
            if a.mpe != b.mpe, !o.mpe { o.midiNotes = o.midiNotes.map { var n = $0; n.curves = MidiNoteCurves(); return n } }
            return o
        }
        let x = heard(a), y = heard(b)
        m.mpe = a.mpe || b.mpe
        m.kind = .midiClip(notes: MidiContentWindow.joined(x.midiNotes, lengthA: lengthA, y.midiNotes, offsetB: offset),
                           lengthBeats: max(a.midiLengthBeats, offset + b.midiLengthBeats))
        m.midiExpressions = MidiExpressions.joined(x.midiExpressions, lengthA: lengthA, y.midiExpressions, atBeat: offset)
        m.midiSequence = nil
        return m
    }

    /// ONE aux out of `a` then `b`: the return stays continuous.
    func healGlueAux(_ a: SoundObject, _ b: SoundObject, map: [UUID: UUID]) -> SoundObject? {
        guard a.isAux, b.isAux, !a.isInfinite, !b.isInfinite,
              a.lane == b.lane,
              abs((a.startTime + a.duration) - b.startTime) <= Self.healEps,
              Self.healMixEquivalent(a, b, map),
              let auto = healStrictAutomation(a, b, map: map) else { return nil }
        var m = a
        healExtend(&m, by: b, automation: auto)
        return m
    }

    private func healJoinAux(_ a: SoundObject, _ b: SoundObject, map: [UUID: UUID]) -> SoundObject? {
        var m = a
        healExtend(&m, by: b, automation: healChainedAutomation(a, b, auxMap: map))
        return m
    }

    /// `m` (the left piece) stretched over `b` (the right one): the window is the union, the
    /// fade-in stays the left's and the fade-out becomes the right's — the junction keeps none.
    private func healExtend(_ m: inout SoundObject, by b: SoundObject, automation: [AutomationLane]) {
        let leftDuration = m.duration
        let offset = b.startTime - m.startTime
        // Notes may overlap: the one that ends last gives the end and its fade.
        if offset + b.duration >= leftDuration {
            m.duration = offset + b.duration
            m.fadeOut = b.fadeOut
            m.fadeOutCurve = b.fadeOutCurve
        }
        m.fadeIn = min(m.fadeIn, m.duration)
        m.fadeOut = min(m.fadeOut, m.duration)
        m.automation = automation
        // A mark hidden behind the edge that goes was not shown: it does not come to light.
        m.markers = Self.healJoinedMarkers(m.markers.filter { $0.time <= leftDuration + 1e-6 },
                                           b.markers.filter { $0.endTime >= -1e-6 }, leftDuration: offset)
    }

    // MARK: - Equivalence (pure)

    /// The plugin ids of `b` → the ones of `a`, by position (the lists are equivalent, hence the
    /// same shape). The three roots: the chain, the instruments, the sends' mini-chains.
    static func healPluginRemap(from b: SoundObject, to a: SoundObject) -> [UUID: UUID] {
        var remap = SoundObject.pluginIDRemap(from: b.plugins, to: a.plugins)
        remap.merge(SoundObject.pluginIDRemap(from: b.instruments, to: a.instruments)) { x, _ in x }
        remap.merge(SendChain.pluginIDRemap(from: b.sends, to: a.sends)) { x, _ in x }
        return remap
    }

    /// A plugin's state without the identifiers a rebuilt engine reassigns (`id="…"`).
    static func healNormalisedState(_ xml: String?) -> String? {
        guard let xml, !xml.isEmpty else { return nil }
        return xml.replacingOccurrences(of: #"\sid="[^"]*""#, with: "", options: .regularExpression)
    }

    static func healPluginsEquivalent(_ x: [ObjectPlugin], _ y: [ObjectPlugin], _ map: [UUID: UUID],
                                      ignoringState: Bool = false) -> Bool {
        guard x.count == y.count else { return false }
        for (a, b) in zip(x, y) where !healPluginEquivalent(a, b, map, ignoringState: ignoringState) { return false }
        return true
    }

    /// Same plugin, same setting: identity (never the ids), on/off, link, sidechain key (through
    /// `map`) and — unless `ignoringState` — the saved state. The instances of an ATTACHED bin
    /// are mirrors of its definition, so their states are not compared.
    static func healPluginEquivalent(_ a: ObjectPlugin, _ b: ObjectPlugin, _ map: [UUID: UUID],
                                     ignoringState: Bool = false) -> Bool {
        if let ma = a.sendMarker {
            guard let mb = b.sendMarker else { return false }
            return ma.auxID == (map[mb.auxID] ?? mb.auxID)
        }
        if b.sendMarker != nil { return false }
        if let pa = a.channelPick {
            guard let pb = b.channelPick else { return false }
            return pa.mode == pb.mode && a.linkGroupID == b.linkGroupID
        }
        if b.channelPick != nil { return false }
        if let fa = a.fxBlock {
            guard let fb = b.fxBlock, fa.linkID == fb.linkID, fa.isDetached == fb.isDetached,
                  fa.local == fb.local, a.isEnabled == b.isEnabled else { return false }
            return healPluginsEquivalent(fa.plugins, fb.plugins, map, ignoringState: !fa.isDetached)
        }
        if b.fxBlock != nil { return false }
        if let ra = a.rack {
            guard let rb = b.rack, ra.wetDb == rb.wetDb, ra.voiceMutes == rb.voiceMutes,
                  ra.instrumentSlots == rb.instrumentSlots,
                  ra.voices.count == rb.voices.count else { return false }
            for (x, y) in zip(ra.voices, rb.voices)
            where !healPluginsEquivalent(x, y, map, ignoringState: ignoringState) { return false }
            return true
        }
        if b.rack != nil { return false }
        guard a.identifier == b.identifier, a.formatName == b.formatName, a.name == b.name,
              a.manufacturer == b.manufacturer, a.isEnabled == b.isEnabled,
              a.linkGroupID == b.linkGroupID, a.detachedLinkGroupID == b.detachedLinkGroupID else { return false }
        if let sa = a.sidechain {
            guard let sb = b.sidechain, sa.sourceID == (map[sb.sourceID] ?? sb.sourceID) else { return false }
        } else if b.sidechain != nil {
            return false
        }
        if ignoringState { return true }
        return healNormalisedState(a.stateXML) == healNormalisedState(b.stateXML)
    }

    static func healSendsEquivalent(_ x: [AuxSend], _ y: [AuxSend], _ map: [UUID: UUID]) -> Bool {
        guard x.count == y.count else { return false }
        for (a, b) in zip(x, y) {
            guard a.auxID == (map[b.auxID] ?? b.auxID), a.levelDb == b.levelDb, a.enabled == b.enabled,
                  a.tap == b.tap, a.followsMix == b.followsMix, healPluginsEquivalent(a.plugins, b.plugins, map) else { return false }
        }
        return true
    }

    /// Two objects that would sound the same side by side as joined: same fader, pan, mute, bus,
    /// channel mode, instance link, tempo reference, plugins, instruments and sends; none of them
    /// looping or carrying an ARA source. `map` aims the right-hand side's aux ids at the left's.
    static func healMixEquivalent(_ a: SoundObject, _ b: SoundObject, _ map: [UUID: UUID]) -> Bool {
        a.volume == b.volume && a.pan == b.pan && a.isMuted == b.isMuted && a.stemID == b.stemID
            && a.channelMode == b.channelMode && a.consolidateID == b.consolidateID
            && a.baseBPM == b.baseBPM && a.isInfinite == b.isInfinite
            && !a.loopEnabled && !b.loopEnabled && a.araSource == nil && b.araSource == nil
            && healPluginsEquivalent(a.plugins, b.plugins, map)
            && healPluginsEquivalent(a.instruments, b.instruments, map)
            && healSendsEquivalent(a.sends, b.sends, map)
    }

    /// Two sub-groups that are the same group cut in two: the same settings AND the same name.
    static func healSubgroupsMatch(_ a: SoundObject, _ b: SoundObject, _ map: [UUID: UUID]) -> Bool {
        a.isGroup && b.isGroup && a.label == b.label && a.consolidateID == nil
            && healMixEquivalent(a, b, map)
    }

    // MARK: - Joining curves and marks (pure)

    /// How wide a jump between two joined curves is drawn: two points cannot share an instant.
    static let healStep: Double = 0.001

    /// One curve out of `l`'s (a piece `leftDuration` long) and `r`'s, laid `offset` later — each as it was
    /// heard: the left one up to its end, the right one from its start, whatever lay behind those edges gone.
    /// When they meet (a cut leaves its interpolated point on both sides) the junction keeps one point;
    /// otherwise the left one HOLDS its last value until the right one starts.
    static func healChained(_ l: AutomationLane, _ r: AutomationLane, leftDuration: Double,
                            offset: Double) -> [AutomationPoint] {
        let end = min(leftDuration, offset)
        let tail = r.split(at: 0).right.shifted(by: offset).sortedPoints
        let head = l.split(at: end).left.sortedPoints
        guard let vr = tail.first?.v else { return head }
        let vl = AutomationCurveMath.value(at: end, in: l.sortedPoints, default: l.param.neutralValue)
        // What the left one had BEFORE its own start (masked by a trim) is kept, as on any outer edge.
        let masked = l.sortedPoints.filter { $0.t < 0 && $0.t < end }
        let before = head.filter { $0.t < offset - 1e-9 }
        let kept = before.first.map { f in masked.filter { $0.t < f.t } + before } ?? before
        if offset - leftDuration <= healEps, abs(vl - vr) <= 1e-4 { return kept + tail }
        return kept.filter { $0.t < offset - healStep } + [AutomationPoint(t: offset - healStep, v: vl)] + tail
    }

    /// The curves of two pieces about to be glued in silence: nil if the two do not curve the same parameters
    /// (the clips are then left side by side — a curve that exists on one side only would change what the
    /// other side sounds like). `r`'s parameters are carried over onto `l`'s plugins by position (their chains
    /// are equivalent) and onto its auxes through `map`.
    private func healStrictAutomation(_ a: SoundObject, _ b: SoundObject, map: [UUID: UUID]) -> [AutomationLane]? {
        let remap = Self.healPluginRemap(from: b, to: a)
        var right: [ParamRef: AutomationLane] = [:]
        for lane in b.automation where !lane.points.isEmpty {
            guard let ref = SoundObject.remapping(lane.param, with: remap) else { return nil }
            right[ref.remappingAux(using: map)] = lane
        }
        let left = a.automation.filter { !$0.points.isEmpty }
        guard Set(left.map(\.param)) == Set(right.keys) else { return nil }
        return left.map { lane in
            AutomationLane(param: lane.param,
                           points: Self.healChained(lane, right[lane.param]!, leftDuration: a.duration,
                                                    offset: b.startTime - a.startTime))
        }
    }

    /// The curves of `l` then `r` in ONE object, where the left one's settings rule. Nothing is lost for being on
    /// one side only: a parameter only `l` curves holds its last value over `r`; one only `r` curves is held
    /// at `l`'s own setting until `r` starts. A curve goes only when `l` has nothing it could drive (no such
    /// plugin, no send to that aux).
    private func healChainedAutomation(_ l: SoundObject, _ r: SoundObject, auxMap: [UUID: UUID]) -> [AutomationLane] {
        let remap = Self.healPluginMatch(from: r, to: l)
        let offset = r.startTime - l.startTime
        var right: [(param: ParamRef, lane: AutomationLane)] = []
        for lane in r.automation where !lane.points.isEmpty {
            guard let ref = SoundObject.remapping(lane.param, with: remap)?.remappingAux(using: auxMap),
                  !right.contains(where: { $0.param == ref }) else { continue }
            if case .send(let aux) = ref, !l.sends.contains(where: { (auxMap[$0.auxID] ?? $0.auxID) == aux }) { continue }
            if case .videoEffect(let effect, _) = ref, VideoEffectChain.find(effect, in: l.videoEffects) == nil { continue }
            right.append((ref, lane))
        }
        var out: [AutomationLane] = l.automation.map { lane in
            guard !lane.points.isEmpty else { return lane }
            guard let k = right.firstIndex(where: { $0.param == lane.param }) else {
                return lane.points.contains { $0.t > l.duration } ? lane.split(at: l.duration).left : lane
            }
            let r = right.remove(at: k)
            return AutomationLane(param: lane.param,
                                  points: Self.healChained(lane, r.lane, leftDuration: l.duration, offset: offset))
        }
        for (ref, lane) in right {
            let start = lane.split(at: 0).right.sortedPoints.first?.v ?? ref.neutralValue
            let held = healStaticValue(ref, on: l) ?? start
            let flat = AutomationLane(param: ref, points: [AutomationPoint(t: 0, v: held)])
            let points = Self.healChained(flat, lane, leftDuration: l.duration, offset: offset)
            if let i = out.firstIndex(where: { $0.param == ref }) { out[i].points = points }
            else { out.append(AutomationLane(param: ref, points: points)) }
        }
        return out
    }

    /// A parameter's own setting on `o`, whatever kind it is (nil: nothing can say).
    private func healStaticValue(_ ref: ParamRef, on o: SoundObject) -> Float? {
        if case .send(let aux) = ref { return o.sends.first { $0.auxID == aux }?.levelDb }
        if let v = automationStaticValue(ref, on: o) { return v }
        guard case .plugin(let key, let paramID) = ref else { return nil }
        return pluginCurrentValue(pluginKey: key, paramID: paramID)
    }

    /// The plugin ids of `b` → those of `a`, for two chains that may DIFFER: the first plugin of the same
    /// identity not taken yet, in reading order, in the same root (chain, instruments, sends).
    static func healPluginMatch(from b: SoundObject, to a: SoundObject) -> [UUID: UUID] {
        var match: [UUID: UUID] = [:]
        let roots = [(b.plugins, a.plugins), (b.instruments, a.instruments),
                     (b.sends.flatMap(\.plugins), a.sends.flatMap(\.plugins))]
        for (from, to) in roots {
            var free = SoundObject.pluginLeaves(to)
            for p in SoundObject.pluginLeaves(from) {
                guard let i = free.firstIndex(where: { $0.identifier == p.identifier && $0.formatName == p.formatName })
                else { continue }
                match[p.id] = free.remove(at: i).id
            }
        }
        return match
    }

    /// The marks of `l` and of `r` (rebased on its own start) as the marks of ONE object. A region
    /// a cut divided in two — it ends where the other begins, same name, same hue — is mended.
    static func healJoinedMarkers(_ l: [Marker], _ r: [Marker], leftDuration: Double) -> [Marker] {
        var out = l
        var rest = r.map { m -> Marker in var q = m; q.time += leftDuration; return q }
        for i in out.indices where out[i].isRegion && abs(out[i].endTime - leftDuration) <= 1e-6 {
            if let j = rest.firstIndex(where: {
                $0.isRegion && abs($0.time - leftDuration) <= 1e-6
                    && $0.name == out[i].name && $0.colorIndex == out[i].colorIndex }) {
                out[i].duration += rest[j].duration
                rest.remove(at: j)
            }
        }
        return out + rest
    }
}
