import Foundation

#if DEBUG

// MARK: - The ORACLE of the multiple selection's caches (DEBUG only)
//
// `parentIDMap()`, `allAuxes`, `sendScope(forSenders:)` and `multiSelectionSnapshot` replaced
// per-call walks of the whole tree. What they replaced is kept HERE, word for word, as the
// reference they must agree with: no cache, no index, no map — a plain recursive walk of `items`
// for everything. `debug.selection_send_scope` (and `tools/scenario_selection_send_scope.py`) puts
// the two side by side after every kind of mutation that has to invalidate a cache.
// Not present in Release builds.

extension EditViewModel {

    /// A walk of the tree, no index (the reference for `find(id:)`'s cache).
    func _referenceFind(id: UUID) -> SoundObject? {
        func search(in arr: [SoundObject]) -> SoundObject? {
            for item in arr {
                if item.id == id { return item }
                if case .group(let children, _) = item.kind, let found = search(in: children) { return found }
            }
            return nil
        }
        return search(in: items)
    }

    func _referenceAllAuxes() -> [SoundObject] { allClips.filter(\.isAux) }

    /// The stem a node lives in, by the top-level ancestor, as a plain walk: nil = the Main (also when
    /// the recorded stem is not a stem of the project).
    private func _referenceEffectiveStem(of id: UUID) -> UUID? {
        var top = _referenceFind(id: id)
        var cursor = id
        while let p = referenceParentGroup(for: cursor) { top = p; cursor = p.id }
        guard let sid = top?.stemID, sid != mainStemID, stems.contains(where: { $0.id == sid }) else { return nil }
        return sid
    }

    /// `canRouteSend` for the wide scope (docs/plan_sends_rework.md §A.3), NAIVELY: no index, no node
    /// table — plain walks of `items`. An object reaches any aux of its own stem or of the Main, at any
    /// depth, except an aux inside itself (a group's own descendant) and an aux that is itself — and, for an
    /// AUX sender, a group of its own level (@see `auxDescends`).
    func _referenceCanRouteSend(from objectID: UUID, to auxID: UUID) -> Bool {
        guard objectID != auxID,
              let sender = _referenceFind(id: objectID),
              let aux = _referenceFind(id: auxID), aux.isAux
        else { return false }
        // The aux is inside the sender: the walk up from the aux meets the sender.
        var cursor = auxID
        while let p = referenceParentGroup(for: cursor) {
            if p.id == objectID { return false }
            cursor = p.id
        }
        let auxStem = _referenceEffectiveStem(of: auxID)
        guard auxStem == nil || auxStem == _referenceEffectiveStem(of: objectID) else { return false }
        // An AUX sender never descends into a group of its own level or deeper (`auxDescends`): the groups
        // above the target, nearest first; the sender's own container is one of them but not the nearest, or
        // (a top-level sender) the target is in a group of the sender's own stem.
        if sender.isAux {
            var above: [UUID] = []
            var up = auxID
            while let g = referenceParentGroup(for: up) { above.append(g.id); up = g.id }
            if let p = referenceParentGroup(for: objectID) {
                if above.first != p.id && above.contains(p.id) { return false }
            } else if !above.isEmpty && auxStem == _referenceEffectiveStem(of: objectID) {
                return false
            }
        }
        return true
    }

    /// The offer's tier (Q-U3), naively: 0 = same group and same stem, 1 = same stem, 2 = the Main's aux
    /// seen from a sender that lives in a stem.
    private func _referenceOfferTier(sender: UUID, aux: UUID) -> Int {
        guard _referenceEffectiveStem(of: aux) == _referenceEffectiveStem(of: sender) else { return 2 }
        return referenceParentGroup(for: sender)?.id == referenceParentGroup(for: aux)?.id ? 0 : 1
    }

    /// `overlappingAuxes(for:)` as it was: a filter over every aux, one `canRouteSend` each — then
    /// ordered by (offer tier, start, position in the project's own list).
    func _referenceOverlappingAuxes(for objectID: UUID) -> [SoundObject] {
        guard let obj = _referenceFind(id: objectID) else { return [] }
        let oStart = obj.startTime
        let oEnd   = obj.startTime + obj.duration
        let all = _referenceAllAuxes()
        let kept = all.enumerated().filter { (_, aux) in
            guard _referenceCanRouteSend(from: objectID, to: aux.id) else { return false }
            if aux.isInfiniteBus || obj.isInfiniteBus { return true }
            return aux.startTime < oEnd && (aux.startTime + aux.duration) > oStart
        }
        let sorted = kept.sorted { l, r in
            let tl = _referenceOfferTier(sender: objectID, aux: l.element.id)
            let tr = _referenceOfferTier(sender: objectID, aux: r.element.id)
            if tl != tr { return tl < tr }
            if l.element.startTime != r.element.startTime { return l.element.startTime < r.element.startTime }
            return l.offset < r.offset
        }
        return sorted.map { $0.element }
    }

    /// `selectionSendAuxes()` as it was (sorted by display lane alone — a tie there was left to the
    /// iteration order of a `Set`, so a comparison reads the LANES, not the order inside a lane).
    func _referenceSelectionSendAuxes() -> [SoundObject] {
        let senders = selectedIDs.compactMap { _referenceFind(id: $0) }
        var seen = Set<UUID>()
        var result: [SoundObject] = []
        for s in senders {
            for aux in _referenceOverlappingAuxes(for: s.id) where seen.insert(aux.id).inserted {
                result.append(aux)
            }
        }
        func laneOf(_ id: UUID) -> Int {
            laneEntries.first { $0.item.id == id }?.displayLane ?? (_referenceFind(id: id)?.lane ?? 0)
        }
        // The nearest tier any selected sender gives the aux (Q-U3), then the lane.
        var offered: [UUID: Set<UUID>] = [:]    // sender → the auxes offered to it (time overlap too)
        for s in senders { offered[s.id] = Set(_referenceOverlappingAuxes(for: s.id).map(\.id)) }
        func tierOf(_ aux: SoundObject) -> Int {
            senders.filter { offered[$0.id]?.contains(aux.id) ?? false }
                .map { _referenceOfferTier(sender: $0.id, aux: aux.id) }.min() ?? 0
        }
        return result.sorted { l, r in
            let tl = tierOf(l), tr = tierOf(r)
            if tl != tr { return tl < tr }
            return laneOf(l.id) < laneOf(r.id)
        }
    }

    /// `selectedSenders(toAux:)` as it was.
    func _referenceSelectedSenders(toAux auxID: UUID) -> [UUID] {
        selectedIDs.compactMap { _referenceFind(id: $0) }
            .filter { _referenceOverlappingAuxes(for: $0.id).contains { $0.id == auxID } }
            .map(\.id)
    }

    /// The whole comparison, for the live selection: every line of the answer is one thing the
    /// cached path said that the reference did not (an empty `mismatches` is agreement).
    /// - `parentSample`: how many objects have their `parentGroup(for:)` compared with the walk
    ///   (every one when the project is small; a spread sample plus every selected object otherwise).
    func _selectionSendScopeAudit(parentSample: Int) -> (mismatches: [String], info: [String: Int], newMs: Double, referenceMs: Double) {
        var bad: [String] = []
        var info: [String: Int] = [:]

        // --- the cached path ---------------------------------------------------------------
        let t0 = CFAbsoluteTimeGetCurrent()
        let snap = multiSelectionSnapshot
        let newAuxes = selectionSendAuxes()
        var newSenders: [UUID: Set<UUID>] = [:]
        for a in newAuxes { newSenders[a.id] = Set(selectedSenders(toAux: a.id)) }
        var newOverlap: [UUID: [UUID]] = [:]
        for o in snap.objects { newOverlap[o.id] = overlappingAuxes(for: o.id).map(\.id) }
        let newMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000

        // --- the reference ------------------------------------------------------------------
        let t1 = CFAbsoluteTimeGetCurrent()
        let refAuxes = _referenceSelectionSendAuxes()
        var refSenders: [UUID: Set<UUID>] = [:]
        for a in refAuxes { refSenders[a.id] = Set(_referenceSelectedSenders(toAux: a.id)) }
        var refOverlap: [UUID: [UUID]] = [:]
        for id in selectedIDs { refOverlap[id] = _referenceOverlappingAuxes(for: id).map(\.id) }
        let refMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000

        // The selection itself.
        let refObjects = selectedIDs.compactMap { _referenceFind(id: $0) }
        if Set(snap.objects.map(\.id)) != Set(refObjects.map(\.id)) { bad.append("snapshot objects differ from the selection") }
        for (a, b) in zip(snap.objects, snap.objects.dropFirst()) where a.startTime > b.startTime {
            bad.append("snapshot objects not sorted by start"); break
        }

        // The auxes and who reaches them.
        if Set(newAuxes.map(\.id)) != Set(refAuxes.map(\.id)) { bad.append("selectionSendAuxes: different set of auxes") }
        let newLanes = newAuxes.map { a in laneEntries.first { $0.item.id == a.id }?.displayLane ?? (find(id: a.id)?.lane ?? 0) }
        let refLanes = refAuxes.map { a in laneEntries.first { $0.item.id == a.id }?.displayLane ?? (_referenceFind(id: a.id)?.lane ?? 0) }
        if newLanes != refLanes { bad.append("selectionSendAuxes: lane order \(newLanes) vs \(refLanes)") }
        if newSenders != refSenders { bad.append("selectedSenders(toAux:) differ") }
        for id in selectedIDs where newOverlap[id] ?? [] != refOverlap[id] ?? [] {
            bad.append("overlappingAuxes(for: \(id.uuidString)) \(newOverlap[id] ?? []) vs \(refOverlap[id] ?? [])")
        }
        if Set(refOverlap.compactMap { $0.value.isEmpty ? nil : $0.key })
            != Set(snap.auxesBySender.keys) { bad.append("snapshot auxesBySender keys differ") }

        // The cached flat list of auxes.
        if allAuxes.map(\.id) != _referenceAllAuxes().map(\.id) { bad.append("allAuxes cache is stale") }

        // The uniform values, as the view used to compute them from `selectedObjects`.
        func uniform<T: Equatable>(_ v: [T]) -> T? {
            guard let f = v.first, v.allSatisfy({ $0 == f }) else { return nil }
            return f
        }
        let sounds = refObjects.filter(\.isClip)
        if uniform(refObjects.map(\.volume)) != snap.uniformVolume { bad.append("uniformVolume") }
        if uniform(refObjects.map(\.pan)) != snap.uniformPan { bad.append("uniformPan") }
        if uniform(refObjects.map { $0.stemID ?? mainStemID }) != snap.uniformStemID { bad.append("uniformStemID") }
        if uniform(sounds.map(\.isReversed)) != snap.uniformReversed { bad.append("uniformReversed") }
        let refSemis: Double? = {
            let vals = sounds.map(\.speedRatio)
            guard let f = vals.first, vals.allSatisfy({ abs($0 - f) < 1e-6 }) else { return nil }
            return 12 * log2(f)
        }()
        if refSemis != snap.uniformSemis { bad.append("uniformSemis") }
        if snap.mutedCount != refObjects.filter(\.isMuted).count { bad.append("mutedCount") }
        if snap.volumeSignature != Dictionary(refObjects.map { ($0.id, $0.volume) }, uniquingKeysWith: { a, _ in a }) {
            bad.append("volumeSignature")
        }
        if snap.panSignature != Dictionary(refObjects.map { ($0.id, $0.pan) }, uniquingKeysWith: { a, _ in a }) {
            bad.append("panSignature")
        }

        // The parent map against the walk.
        var all: [UUID] = []
        func collect(_ arr: [SoundObject]) {
            for o in arr {
                all.append(o.id)
                if case .group(let children, _) = o.kind { collect(children) }
            }
        }
        collect(items)
        var sample = Set(selectedIDs)
        let step = max(1, all.count / max(1, parentSample))
        for i in stride(from: 0, to: all.count, by: step) { sample.insert(all[i]) }
        var parentChecked = 0
        for id in sample {
            parentChecked += 1
            if parentGroup(for: id)?.id != referenceParentGroup(for: id)?.id {
                bad.append("parentGroup(for: \(id.uuidString)) differs from the walk")
            }
            if parentIDMap()[id] != referenceParentGroup(for: id)?.id {
                bad.append("parentIDMap()[\(id.uuidString)] differs from the walk")
            }
        }
        // The map must hold NOTHING for an id that is gone, nor miss one that is there.
        let map = parentIDMap()
        let expectedParents = all.count - items.count   // everything but the top level has a parent
        if map.count != expectedParents { bad.append("parentIDMap has \(map.count) entries, the tree has \(expectedParents) children") }

        info = ["selected": selectedIDs.count, "auxes_in_scope": newAuxes.count,
                "aux_total": allAuxes.count, "objects_total": all.count,
                "parents_checked": parentChecked]
        return (bad, info, newMs, refMs)
    }
}

#endif
