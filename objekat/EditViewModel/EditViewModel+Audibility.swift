import Foundation

// MARK: - Composing the listening (object mute, stem mute, solo)
//
// Three layers decide an object's silence, and ONE SINGLE rule composes them — that of
// `AudibilitySnapshot`. The sound and the display both read it: two parallel rules
// would end up diverging, and the UI would lie — a dimmed object that is heard, or the reverse.
//
//     a DIRECT solo         → it is heard, whatever the mutes say
//     object ∨ stem mute    → silence
//     a solo active elsewhere → silence (everything outside the audible closure)
//
// "It is heard, whatever the mutes say" holds all the way down the chain: a group's fader
// MULTIPLIES what it contains. A muted group left at -96 dB
// would therefore stifle the very clip that has just been asked for — hence `soloRootAncestors`,
// which reopens the ancestors of a direct solo. It un-mutes nothing else: the group's other children
// are already silenced by the solo's filtering, and the group stays DISPLAYED muted (its mute still
// holds for them, and it will fall silent again as soon as the solo is lifted).
//
// The same path is opened IN TIME, and for the same reason. A group's window cuts its content
// and a child can
// perfectly well hang outside it — a window is a FRAME laid over absolute positions, not a crop of
// the children. So a child soloed from the caret's row or from the selection, where it sits past
// its group's edge, was asked for and stayed SILENT: the one gesture that says "I want to hear
// THIS" answered with nothing, and nothing on screen said why. A muted ancestor was already
// reopened by the direct solo; a bounded one was not, and it is the same stifling. So for as long
// as the direct solo lasts, the windows of the groups it goes through are handed OPEN to the engine — exactly
// the window an infinite group gets, the container following its children and no fade — and put
// back as soon as the solo moves off them (@see soloOpensWindow).
//
// Three limits, all deliberate. It is the ENGINE's window only: the model is not touched, so
// nothing is dirtied, nothing enters the undo, nothing is saved, and the block keeps drawing the
// window one set. A LOOPING group keeps its window: its window is a porthole onto a pattern, not
// an edge (@see [[loop-item-plan]]) — opening it would stop the repeat and play the raw children
// once, which is not "the same thing, with more of it" but another sound. And an INHERITED solo
// opens nothing, for the reason it wakes no mute: soloing a group or a stem is asking to hear it
// as it is, window included. What the opening costs is stated too: while a child is soloed, its
// ancestors' own FADES are not heard (a fade belongs to an edge, and the edge is gone for the
// time of the solo) — the child's own fades, and the groups' faders and FX, still are.
//
// The two mutes are a DISJUNCTION, not an order: neither of them can un-mute the other,
// so there is nothing to arbitrate between them. The only real arbitration is the solo's, and it
// turns on a distinction: "direct" = the object is itself in the solo's roots (confirmed
// or temporary), it is the gesture "I want to hear THIS object" and it wins over a mute; an
// INHERITED solo — from an ancestor group or a soloed stem — does NOT wake an explicit mute, because
// it is broader and later than the intention it would crush.
//
// The stem mute is not materialised on the objects: it is read from `stems`, as the solo is
// read from its session sets. Copying it into the objects would mean that un-muting a bus
// crushed the clip mutes. (In contrast: `assignStem` PROPAGATES the stemID into the descendants
// — but that is persistent data, not a listening state.)
//
// On the engine side none of these notions exists: -96 dB is laid on the object's fader. That fader
// is post-FX, UPSTREAM of the send tap that lives at the end of the chain — an object reduced to
// silence therefore also stops feeding the auxes, the reverb shared at the Main included. That is what
// replaces a mute of the bus: cutting at the source rather than at the bus's output. Two
// known costs: -96 dB is not a true zero (enough for the ear, not for a sample-accurate
// bounce), and the bus's FX tail now dies away by itself instead of being
// cut off dead.

extension EditViewModel {

    /// The "off" level pushed to the engine.
    static let silencedDb: Float = -96

    // MARK: The rule

    /// True if `item` is reduced to silence by the listening composition.
    func isSilenced(_ item: SoundObject) -> Bool { audibility.isSilenced(item) }

    /// True if `item` shows as muted (an object or stem mute, not lifted by a direct solo).
    func isMutedInMix(_ item: SoundObject) -> Bool { audibility.isMutedInMix(item) }

    /// The volume to push to the engine for `item`.
    func engineVolume(for item: SoundObject) -> Float {
        isSilenced(item) ? Self.silencedDb : item.volume
    }

    // MARK: Applying it to the engine

    // MARK: The audibility gate of a send (docs/plan_sends_rework.md §1.6, Q-U1)

    /// True when the send `sender` → `aux` must be silent although its sender's own fader is open: an
    /// ANCESTOR group of the sender is silenced (muted, not reopened by a direct solo) and that group
    /// does not also hold the aux — a group's mute acts downstream of the sender's tap, so without
    /// this a muted group would go on feeding an aux outside itself. (Its volume, pan, window and fades
    /// reach the send by another way, @see EditViewModel+SendFollow.)
    ///
    /// Since INC 2 (Q-U12): also true when the SENDER itself is silenced — its own mute, its stem's, or a
    /// solo that filters it out — for a send that taps BEFORE the fader (@see tapsBeforeFader). The mute is a -96 dB push onto the fader, and the fader sits DOWNSTREAM of such a tap: left
    /// alone, a muted object would go on feeding its aux. A send taken after the fader needs nothing — the fader
    /// already silenced what it taps — and a gate there would only duplicate it.
    ///
    /// The solo of an aux (@see wetListening): an object of the WET ZONE — heard only through what it
    /// sends to a soloed aux — feeds no other aux (that would be heard on top of what was asked for),
    /// and at its ancestors only a MUTE gates it: a group the solo merely filters out is downstream of
    /// the tap, like its fader.
    func sendIsGated(sender: UUID, aux: UUID) -> Bool {
        let inWetZone = audibility.wetZone.contains(sender)
        if inWetZone, !audibility.wetAuxes.contains(aux) { return true }
        if let object = find(id: sender), let send = object.sends.first(where: { $0.auxID == aux }),
           Self.tapsBeforeFader(send, of: object), audibility.isSilenced(object) {
            return true
        }
        let parents = parentIDMap()
        guard var group = parents[sender] else { return false }       // a top-level sender: nothing above
        var auxAncestors: Set<UUID> = []
        var a = parents[aux]
        while let x = a { auxAncestors.insert(x); a = parents[x] }
        while true {
            if !auxAncestors.contains(group), let g = find(id: group),
               inWetZone ? audibility.isSilencedByMute(g) : audibility.isSilenced(g) { return true }
            guard let up = parents[group] else { return false }
            group = up
        }
    }

    /// Recomputes the listening snapshot, which the engine reads with the document. The only entry point after a
    /// change of solo or of bus mute, and after a rebuild (loading, undo/redo).
    /// Idempotent. The snapshot holds only what cannot be read from the object — a clip's mute,
    /// for its part, is always fresh, hence the small number of invalidation points.
    func refreshAudibility() {
        // A file ignores the solo (S-EXP-04): lifted for the time an export reads the project.
        let soloOn = hasAnySolo && !soloLiftedForExport
        let roots = soloOn ? soloRootIDs : []
        var ancestors: Set<UUID> = []
        for id in roots {
            var anc = parentGroup(for: id)
            while let a = anc, !ancestors.contains(a.id) {
                ancestors.insert(a.id)
                anc = parentGroup(for: a.id)
            }
        }
        let wet = wetListening(roots: roots)
        audibility = AudibilitySnapshot(
            soloRoots:         roots,
            soloActive:        soloOn,
            soloAudible:       soloOn ? soloAudibleObjectIDs : [],
            mutedStemIDs:      Set(stems.filter { $0.muted && $0.id != mainStemID }.map(\.id)),
            soloRootAncestors: ancestors,
            wetAuxes:          wet.auxes,
            wetOnlySenders:    wet.senders,
            wetZone:           wet.zone
        )
    }

    /// The engine is about to read the project for a FILE (`true`), or has done so. @see OBJEngineCore.onExportLiftsSolo
    func liftSoloForExport(_ lifted: Bool) {
        #if DEBUG
        if exportsKeepSolo { return }
        #endif
        guard lifted != soloLiftedForExport else { return }
        soloLiftedForExport = lifted
        if hasAnySolo { refreshAudibility() }
    }

    /// The composition of a file: the mutes and nothing else.
    var audibilityOfFile: AudibilitySnapshot { AudibilitySnapshot(mutedStemIDs: audibility.mutedStemIDs) }

    // MARK: A direct solo opens the windows on its way (@see the header of this file)

    /// True if a direct solo is holding `obj`'s window OPEN on the engine side right now: a group
    /// the path to a direct solo goes through (`soloRootAncestors`, the same set that reopens a
    /// muted ancestor's fader) — unless it LOOPS, its window being a porthole onto a pattern and not
    /// an edge — and an aux such a group hosts. The aux follows its host because it is part of the
    /// inside that was just opened: the soloed child is heard WITH its send (@see
    /// recomputeSoloAudible), and a return cut at its own bounds would give back the dry half only
    /// of what was asked for. Its other senders are already at -96 dB, post-fader, so opening it
    /// lets through nothing but the soloed child's share.
    ///
    /// Read when the document is handed to the engine (@see EditViewModel+RustEngine),
    /// so a move, a crop or a fade change made DURING the solo keeps the window open instead of
    /// quietly closing it again. An infinite object is open anyway and answers false here: it
    /// needs nothing from the solo.
    func soloOpensWindow(of obj: SoundObject) -> Bool {
        guard audibility.soloActive, !obj.isInfinite else { return false }
        switch obj.kind {
        case .group:
            return audibility.soloRootAncestors.contains(obj.id) && !obj.loopEnabled
        case .aux:
            guard let host = parentGroup(for: obj.id) else { return false }
            return soloOpensWindow(of: host)
        default:
            return false
        }
    }

    // MARK: Native mute of the empty MIDI clips (docs/plan_groupes_midi.md, E3)

    /// The ancestors of `id`, PARENT FIRST (`[parent, grandparent…]`), read from the model.
    func ancestorChain(of id: UUID) -> [SoundObject] {
        let parents = parentIDMap()
        var chain: [SoundObject] = []
        var cursor = parents[id]
        while let pid = cursor, let g = find(id: pid) {
            chain.append(g)
            cursor = parents[pid]
        }
        return chain
    }

    /// Is the NOTE side of the empty clip `clip` reduced to silence, given its `ancestors` (parent first)?
    /// The clip's own silence, or the silence of a group between it and its host (@see GroupInstrumentRule.midiSilenced).
    func midiSilence(of clip: SoundObject, ancestors: [SoundObject]) -> Bool {
        GroupInstrumentRule.midiSilenced(of: clip, ancestors: ancestors, isSilenced: { audibility.isSilenced($0) })
    }

    // MARK: The solo of an aux: hearing what is SENT to it

    /// Soloing an aux is asking to hear what passes THROUGH it: its return and its FX, fed by the sends
    /// that reach it — and not the senders' direct sound, nor the rest of the project. The solo's
    /// filtering would silence those senders at their fader, and their fader is what a post-fader send
    /// taps: the aux would turn over empty. So the senders of a DIRECTLY soloed aux that the solo does
    /// not already make heard are lifted out of the filtering — fader open, every send to another aux
    /// gated (@see sendIsGated) — and their direct output is cut by the engine at the tail of their
    /// chain, downstream of every tap (@see OBJEngineCore `setWetOnlyObjectIDs:`).
    ///
    /// `senders` holds the OUTERMOST sender of each path only: a group that sends carries its
    /// children's sound into that send, so a child of it that also sends directly keeps its dry
    /// (it flows into the group, whose own dry is cut). `zone` is those senders with all they contain.
    ///
    /// What it does NOT do, deliberately: an aux heard by INHERITANCE (a soloed group or stem holding it)
    /// pulls nothing in — soloing a group is hearing it as it is; a sender already audible (soloed itself,
    /// or alongside) is heard whole, dry included; a muted sender stays silent (its fader is silenced by
    /// the mute, and a pre-fader send by its gate — Q-U12).
    ///
    /// A chain of auxes (X → A → B, B soloed): A is not heard either, so it is pulled in like X — it joins
    /// the wet zone, its direct output is cut, and the sends it keeps are those towards an aux of the
    /// chain. `auxes` therefore holds the soloed auxes AND the auxes that feed them (`wetAuxes`: the
    /// sends towards them are not gated).
    ///
    /// THE KEY SOURCES A SOLO LEAVES OUT join them (S-MIX-25): a compressor that is heard goes on ducking under the kick
    /// the solo filtered out. Such a source is in the wet zone — it plays, whole, its own auxes and the keys it needs
    /// itself included — and its direct output is cut, here behind its key's tap (`setWetOnlyObjectIDs:`). It may be a
    /// STEM: its objects play into it, and the stem's own output is cut. A source already heard, even in part (one child of
    /// the group is soloed), keys with what is heard of it.
    func wetListening(roots: Set<UUID>) -> (auxes: Set<UUID>, senders: Set<UUID>, zone: Set<UUID>) {
        guard hasAnySolo, !(roots.isEmpty && soloAudibleObjectIDs.isEmpty) else { return ([], [], []) }
        let flat = allObjectsFlat
        let soloed = Set(flat.lazy.filter { $0.isAux && roots.contains($0.id) }.map(\.id))
        let keys = acceptedKeyRoutes
        guard !(soloed.isEmpty && keys.isEmpty) else { return ([], [], []) }

        let audible = soloAudibleObjectIDs
        func feeds(_ o: SoundObject, _ targets: Set<UUID>) -> Bool {
            o.sends.contains(where: { $0.isRouted && targets.contains($0.auxID)
                                      && sendIsAcceptedByPlan(from: o.id, to: $0.auxID) })
        }
        let parents = parentIDMap()
        let stemIDs = Set(stems.map(\.id))
        let audibleStems = Set(flat.lazy.filter { audible.contains($0.id) }.map { $0.stemID ?? self.mainStemID })

        // The UPSTREAM closure (an aux sends too, format 42): the auxes that are not heard already and that
        // feed a soloed aux, then those that feed them, and so on. They are the chain that ends in the
        // soloed aux, heard like a sender is: through what they send down the chain, and nothing else.
        // A key source goes the same way: it brings the auxes it contains, which bring what feeds them.
        var fed = soloed, keySources: Set<UUID> = [], keyStems: Set<UUID> = []
        var candidates: Set<UUID> = [], zone: Set<UUID> = []
        var grew = true
        while grew {
            grew = false
            candidates = keySources
            for o in flat where !audible.contains(o.id) && feeds(o, fed) {
                candidates.insert(o.id)
                if o.isAux, fed.insert(o.id).inserted { grew = true }
            }
            // Depth first, a parent before its children: one pass is enough.
            zone = candidates
            var ofKeySources = keySources
            for o in flat {
                let parent = parents[o.id]
                if keyStems.contains(o.stemID ?? mainStemID) || parent.map(ofKeySources.contains) == true { ofKeySources.insert(o.id) }
                if ofKeySources.contains(o.id) || parent.map(zone.contains) == true { zone.insert(o.id) }
                if o.isAux, ofKeySources.contains(o.id), !audible.contains(o.id), fed.insert(o.id).inserted { grew = true }
            }
            for (host, source) in keys where stemIDs.contains(host) || audible.contains(host) || zone.contains(host) {
                if stemIDs.contains(source) {
                    if !audibleStems.contains(source), keyStems.insert(source).inserted { grew = true }
                } else if !audible.contains(source), keySources.insert(source).inserted { grew = true }
            }
        }
        guard !(candidates.isEmpty && keyStems.isEmpty) else { return (fed, [], []) }

        let senders = candidates.filter { id in
            var top = id, a = parents[id]
            while let x = a { if candidates.contains(x) { return false }; top = x; a = parents[x] }
            return keyStems.isEmpty || !keyStems.contains(find(id: top)?.stemID ?? mainStemID)
        }
        return (fed, senders.union(keyStems), zone)
    }

    /// The keys that are really laid: (host of the keyed plugin, source), as the last bridge sync decided them.
    private var acceptedKeyRoutes: [(host: UUID, source: UUID)] {
        guard let last = bridgeLastTopology else { return [] }
        return last.routes.enumerated().compactMap { i, route in
            guard case .sidechain = route.consumer, last.plan.refused[i] == nil else { return nil }
            return (route.host, route.source)
        }
    }

    /// The sources whose KEY is cut because a group above them is muted (S-MIX-26): that mute sits downstream of the tap,
    /// as it does for a send. A group the solo merely leaves out cuts nothing.
    var shutKeySources: Set<UUID> {
        let sources = Set(acceptedKeyRoutes.map(\.source))
        guard !sources.isEmpty else { return [] }
        return sources.filter { ancestorChain(of: $0).contains(where: { audibility.isSilencedByMute($0) }) }
    }

    /// Every object in the project, flattened, groups included (`allClips` gives only the leaves).
    /// With no lane arithmetic: only the mix and the listening state are read here.
    var allObjectsFlat: [SoundObject] {
        var result: [SoundObject] = []
        func walk(_ arr: [SoundObject]) {
            for o in arr {
                result.append(o)
                if case .group(let children, _) = o.kind { walk(children) }
            }
        }
        walk(items)
        return result
    }
}
