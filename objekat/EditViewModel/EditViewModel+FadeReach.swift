import Foundation

// MARK: - A fade pulled outwards: how far, onto whom, and what stops it
//
// Past the point where the fade is absorbed, the hand carries the EDGE: over the object's own hidden matter, then
// onto the neighbour, which opens a crossfade. Worked out once, when the hand comes down.

extension EditViewModel {

    struct FadeEdgeReach {
        /// Whom each object's edge spills onto, the zone already there and the gap still to cross.
        var neighbours: [UUID: UUID] = [:]
        var zones: [UUID: Double] = [:]
        var gaps:  [UUID: Double] = [:]
        /// The travel available outwards, in seconds: the smallest over the objects held.
        var room: Double = 0
        /// Why a crossfade goes no further than `room`; nil when what stops the edge is not a crossfade.
        var stop: SeamRefusal?
    }

    func fadeEdgeReach(of objs: [SoundObject], onRight: Bool) -> FadeEdgeReach {
        var reach = FadeEdgeReach()
        var tightest = Double.infinity
        for obj in objs {
            let (room, stop) = fadeEdgeRoom(of: obj, onRight: onRight, into: &reach)
            if room < tightest { tightest = room; reach.stop = stop }
        }
        reach.room = tightest.isFinite ? max(0, tightest) : (objs.isEmpty ? 0 : tightest)
        return reach
    }

    private func fadeEdgeRoom(of obj: SoundObject, onRight: Bool,
                              into reach: inout FadeEdgeReach) -> (Double, SeamRefusal?) {
        // How far this edge can travel at all: its own file, which is also how far it can REACH for a neighbour
        // that is no longer touching. A fade-in pulled outwards EXTENDS the left edge, which is a trim: the floor
        // at 0 is the trim's (@see ZeroFloor.trimLimit, R7).
        let own = onRight ? obj.contentRoomAfter
                          : -ZeroFloor.trimLimit(start: obj.startTime, room: obj.contentRoomBefore)
        guard let n = seamNeighbourAndGap(of: obj.id, onRight: onRight, within: own),
              let other = find(id: n.id) else { return (own, nil) }
        let pair = onRight ? (obj.id, n.id) : (n.id, obj.id)
        // A neighbour the seam refuses by NATURE (a picture against a sound, a looping object) is not a seam to
        // spill onto but a WALL: the edge may close the gap up to it and no further — run over it,
        // `resolveOverlaps` would eat it.
        if Self.isMixedMedia(obj, other) { return (min(own, n.gap), .mixedMedia) }
        if isLoopedGroupPorthole(obj) || isLoopedGroupPorthole(other) { return (min(own, n.gap), .porthole) }

        let zone = crossfadeZone(leftID: pair.0, rightID: pair.1)?.width ?? 0
        reach.neighbours[obj.id] = n.id
        reach.gaps[obj.id] = n.gap
        reach.zones[obj.id] = zone
        // Where the edge can reach a NEIGHBOUR the limit is not this object's own file but the gap plus what the
        // crossfade can hold: a side with nothing left would otherwise forbid a zone the other side could
        // perfectly well give — "if the matter is missing on one side, open on the other".
        let approach: SeamApproach = n.gap > 0 ? (onRight ? .leftGrows(n.gap) : .rightGrows(n.gap)) : .none
        switch seamHem(leftID: pair.0, rightID: pair.1, approach: approach) {
        case .success(let hem): return (n.gap + max(0, hem.maxWidth - zone), hem.stop(pin: nil))
        case .failure(let why): return (min(own, n.gap), why)
        }
    }
}

extension EditViewModel.SeamHem {
    /// What the widest zone of this seam runs into: the files, or the objects themselves (their other fade, their
    /// shortest length).
    func stop(pin: EditViewModel.ZonePin?) -> EditViewModel.SeamRefusal {
        let byFile: Bool
        switch pin {
        case .start: byFile = ceilingIsFile
        case .end:   byFile = floorIsFile
        case nil:    byFile = maxWidth >= byMaterial - EditViewModel.seamEpsilon
        }
        return byFile ? .noMaterial : .tooWide
    }
}

extension EditViewModel.SeamRefusal {
    /// The catalogue key of what the hand is told, on the orange line by the pointer (I-CRB-16). nil: nothing to
    /// say, there is no seam under the hand.
    var titleKey: String? {
        switch self {
        case .notSiblings, .gap: return nil
        case .mixedMedia:        return "hud.crossfade.refused.mixedMedia"
        case .porthole:          return "hud.crossfade.refused.porthole"
        case .noMaterial:        return "hud.crossfade.refused.noMaterial"
        case .tooWide:           return "hud.crossfade.refused.tooWide"
        }
    }
}
