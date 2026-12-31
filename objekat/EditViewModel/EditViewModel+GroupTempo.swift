import Foundation

// MARK: - A group's own tempo (spec docs/spec/modele/tempo.md, M-TMP-09, M-TMP-12 to 18)
//
// `SoundObject.ownTempo` is what the content of the group follows instead of the map above. Its bar 1 is an absolute instant,
// like the start of a child: whatever carries the content carries it. The group itself stays an object of the frame above, its
// start laid by the tempo there and its length its own.

extension EditViewModel {

    /// Why `id` cannot be given, or lose, a tempo of its own; nil: it can.
    func ownTempoRefusal(_ id: UUID) -> String? {
        guard let g = find(id: id), g.isGroup, !isSessionScaffold(id), !isLiveMirror(id), !isBaking(id) else { return L("tempo.own.refused.kind") }
        return g.isInfiniteBus ? L("tempo.own.refused.infinite") : nil
    }

    /// Gives the group the map it followed, told from its start (M-TMP-13): nothing moves, nothing changes to the ear.
    @discardableResult
    func giveOwnTempo(_ id: UUID) -> Bool {
        if let why = ownTempoRefusal(id) { refuse(why); return false }
        guard let g = find(id: id), g.ownTempo == nil else { return false }
        pushUndo()
        let own = tempoFrame(of: id).rooted(at: g.startTime)
        update(id: id) { $0.ownTempo = own }
        isDirty = true
        return true
    }

    /// Puts the group back on the map above (M-TMP-14): in bars its content is laid by it, in seconds nothing moves.
    @discardableResult
    func removeOwnTempo(_ id: UUID) -> Bool {
        if let why = ownTempoRefusal(id) { refuse(why); return false }
        guard let g = find(id: id), let own = g.ownTempo else { return false }
        pushUndo()
        let above = tempoFrame(of: id)
        var bare = g
        bare.ownTempo = nil
        if gridMode == .bpm {
            let gap = above.beat(at: g.startTime) - own.beat(at: g.startTime)
            bare = retimed(bare, place: { above.time(at: own.beat(at: $0) + gap) }, picture: { $0 })
        } else {
            bare = recounted(bare, from: own, to: above)
        }
        lay(bare)
        resolveOverlaps(for: id)
        return true
    }

    /// Replaces the group's own map, as `applyTempoMap` does the project's: its content follows, its start does not move.
    func applyOwnTempo(_ id: UUID, _ map: TempoMap, continuing: Bool = false) {
        guard ownTempoRefusal(id) == nil, let now = find(id: id), let own = now.ownTempo, own.map != map else { return }
        if !continuing { pushUndo() }
        guard map.points != own.map.points else {
            update(id: id) { $0.ownTempo?.map = map }
            isDirty = true
            return
        }
        let base: TempoGesture
        if continuing, let g = tempoGesture, g.group == id, g.written == itemsWriteCount { base = g } else {
            base = TempoGesture(map: own.map, items: [now], markerLanes: [], comments: [], loopRegion: nil, timeSelection: nil, group: id, written: 0)
        }
        guard let was = base.items.first, let from = was.ownTempo else { return }
        var laid = was
        laid.ownTempo = nil
        var to = TempoFrame(map: map, origin: from.origin)
        if gridMode == .bpm {
            // The crotchet at its start stays there.
            to.origin = was.startTime - map.time(at: from.beat(at: was.startTime))
            let frame = to
            laid = retimed(laid, place: { frame.time(at: from.beat(at: $0)) }, picture: { $0 })
        } else {
            laid = recounted(laid, from: from, to: to)
        }
        laid.ownTempo = to
        lay(laid)
        if !continuing { resolveOverlaps(for: id) }
        tempoGesture = base
        tempoGesture?.written = itemsWriteCount
    }

    private func lay(_ o: SoundObject) {
        update(id: o.id) { $0 = o }
        syncPosition(o)
        isDirty = true
    }

    // MARK: Time opened or closed inside (M-TMP-12)

    /// The own map of `id` takes the blank just opened in all of its content: the tempo and the bar of the place, or those
    /// of the zone when it is being duplicated.
    func ownTempoTakes(_ id: UUID, at t: Double, length: Double, zoneStart: Double? = nil) {
        guard let own = find(id: id)?.ownTempo else { return }
        var f = own
        if t <= own.origin + 1e-9 { f.origin += length } else {
            let q = own.beat(at: t)
            if let z = zoneStart, z >= own.origin - 1e-9 { f.map = own.map.duplicating(max(0, own.beat(at: z))..<q) }
            else { f.map = own.map.inserting(length * own.map.bpm(atBeat: q) / 60, at: q) }
        }
        update(id: id) { $0.ownTempo = f }
    }

    /// The own map of `id` loses the passage taken out of all of its content.
    func ownTempoLoses(_ id: UUID, lo: Double, hi: Double) {
        guard let own = find(id: id)?.ownTempo else { return }
        var f = own
        if hi <= own.origin { f.origin -= hi - lo } else {
            f.map = own.map.removing(max(0, own.beat(at: lo))..<own.beat(at: hi))
            f.origin = min(own.origin, lo)
        }
        update(id: id) { $0.ownTempo = f }
    }

    /// What is laid while `body` runs in the group `id` is laid as it was: its own map is about to follow.
    func followingOwnTempo<T>(of id: UUID?, _ body: () -> T) -> T {
        guard let id, find(id: id)?.ownTempo != nil, tempoMapFollows.insert(id).inserted else { return body() }
        defer { tempoMapFollows.remove(id) }
        return body()
    }

    // MARK: Out of a consolidated object (M-TMP-18)

    /// `group`, just detached and laid in `place`, keeps the map it was rendered with only where that says something: another
    /// one than the place's, for a group. The notes of a lone clip are counted again.
    func settledTempo(ofDetached group: SoundObject, wasGroup: Bool, in place: TempoFrame) -> SoundObject {
        guard let own = group.ownTempo, case .group(let children, let open) = group.kind else { return group }
        var g = group
        let end = max(group.startTime + group.duration, children.map { $0.startTime + $0.duration }.max() ?? 0)
        let start = min(group.startTime, children.map(\.startTime).min() ?? group.startTime)
        if !wasGroup || own.counts(like: place, from: start, to: end) {
            g.ownTempo = nil
            g.kind = .group(children: children.map { recounted($0, from: own, to: place) }, isExpanded: open)
        } else if children.count == 1, children[0].ownTempo != nil {
            g.ownTempo = nil          // the content has its own: nothing follows the frame's
        }
        return g
    }
}
