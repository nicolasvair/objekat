import Foundation

// MARK: - The doors of a group that carries an instrument (docs/plan_groupes_midi.md, E5)
//
// `GroupInstrumentRule` is the ONE place the rule is written; this file is the ONE place the gestures ask it.
// A door asks BEFORE it touches anything (before `pushUndo`, where the door pushes one itself), and a refusal is
// all-or-nothing: a gesture that carries several objects is refused whole, never trimmed.
//
// A refusal does three things: it tells the user (`notify`, journalled in headless), it is recorded in
// `groupInstrumentRefusal` (the command bus reads it back and answers `invalid_state` with `details.reason`), and
// the door returns without having changed the model. `edit { }` and the bus then take back the undo point they had
// pushed for a gesture that turned out to do nothing.

extension EditViewModel {

    /// `[target, parent, grandparent…]` for the group `id`; empty for nil (the root: no rule applies there).
    func instrumentChain(ofGroup id: UUID?) -> [SoundObject] {
        guard let id, let target = find(id: id) else { return [] }
        return [target] + ancestorChain(of: id)
    }

    /// The words of a refusal (literal keys, so that `xcstrings.py orphans` sees them).
    static func refusalText(_ refusal: GroupInstrumentRefusal) -> String {
        switch refusal {
        case .audioChild:             return L("groupInstrument.refused.audioChild")
        case .auxChild:               return L("groupInstrument.refused.auxChild")
        case .childWithInstrument:    return L("groupInstrument.refused.childWithInstrument")
        case .consolidatedChild:      return L("groupInstrument.refused.consolidatedChild")
        case .audioInput:             return L("groupInstrument.refused.audioInput")
        case .insideInstrumentGroup:  return L("groupInstrument.refused.insideInstrumentGroup")
        case .instrumentLeft:         return L("groupType.refused.instrumentLeft")
        case .branchesLeft:           return L("groupType.refused.branchesLeft")
        case .insideMIDIGroup:        return L("groupType.refused.insideMIDIGroup")
        case .infiniteRow:            return L("infinite.row.taken")
        }
    }

    /// Records and announces a refusal. Returns true if there was one.
    @discardableResult
    func refuseGroupInstrument(_ refusal: GroupInstrumentRefusal?) -> Bool {
        guard let refusal else { return false }
        groupInstrumentRefusal = refusal
        let reason = Self.refusalText(refusal)
        refuse(reason)
        return true
    }

    /// Would adding `objects` to the group `groupID` (nil = the root) break the rule? Refuses (and says so) if it would.
    func refusesAdding(_ objects: [SoundObject], toGroup groupID: UUID?) -> Bool {
        guard let groupID else { return false }
        let target = sessionDropTarget(groupID)
        return refuseGroupInstrument(GroupInstrumentRule.refusal(adding: objects, toChain: instrumentChain(ofGroup: target)))
    }

    /// The same, for objects already in the model, named by id.
    func refusesAdding(ids: Set<UUID>, toGroup groupID: UUID?) -> Bool {
        guard groupID != nil else { return false }
        return refusesAdding(ids.compactMap { find(id: $0) }, toGroup: groupID)
    }

    /// The same, for a batch whose objects each have their own target group (nil = the root): refused whole.
    func refusesAdding(targets: [(object: SoundObject, groupID: UUID?)]) -> Bool {
        var byGroup: [UUID: [SoundObject]] = [:]
        for t in targets { if let g = t.groupID { byGroup[g, default: []].append(t.object) } }
        for (gid, objects) in byGroup where refusesAdding(objects, toGroup: gid) { return true }
        return refusesInfiniteRow(targets.filter { $0.groupID == nil && !$0.object.isInfiniteBus }.map(\.object.lane))
    }

    /// Would laying finite objects on these ROOT rows (model lanes) put one on the row of an infinite bus (M-GRP-14)?
    /// Refuses (and says so) if it would. `leaving`: the objects the gesture takes away from their row.
    func refusesInfiniteRow(_ rows: [Int], leaving: Set<UUID> = []) -> Bool {
        guard !rows.isEmpty else { return false }
        let taken = Set(items.filter { $0.isInfiniteBus && !leaving.contains($0.id) }.map(\.lane))
        return refuseGroupInstrument(rows.contains { taken.contains(max(0, $0)) } ? .infiniteRow : nil)
    }

    /// Would putting an instrument on `objectID` (a group, or a MIDI clip) break the rule? Refuses (and says so) if it would.
    func refusesInstrument(on objectID: UUID, moving moved: (pluginID: UUID, from: UUID)? = nil) -> Bool {
        refuseGroupInstrument(instrumentRefusal(on: objectID, moving: moved))
    }

    /// The same question as a SILENT read (nothing is announced, nothing recorded): the cursor of a drag asks it on every
    /// mouse movement, the door asks the loud one (`refusesInstrument`) when it acts. nil = an instrument can go there —
    /// or the object is not one that takes any (a bus, an audio clip: `pluginDropOutcome` refuses those on its own).
    ///
    /// `moving`: the instrument is MOVED here from `from` (not copied) — the rule judges the tree as it will be after the
    /// move, that instance gone from its source. Without it, an instrument could not go from a group down to its own child
    /// (the group still carries it) nor from a child up to its group (the child still carries it).
    func instrumentRefusal(on objectID: UUID, moving moved: (pluginID: UUID, from: UUID)? = nil) -> GroupInstrumentRefusal? {
        guard var object = find(id: objectID) else { return nil }
        var ancestors = ancestorChain(of: objectID)
        if let moved {
            object = Self.removingInstrument(moved.pluginID, of: moved.from, in: object)
            ancestors = ancestors.map { Self.removingInstrument(moved.pluginID, of: moved.from, in: $0) }
        }
        if object.isGroup {
            return GroupInstrumentRule.refusal(puttingInstrumentOn: object, ancestors: ancestors)
        }
        // A MIDI clip below a MIDI group has no instrument of its own.
        if object.isMIDI, ancestors.contains(where: \.isMIDIGroup) {
            return .childWithInstrument
        }
        return nil
    }

    /// `object` (and its subtree) with the instrument `pluginID` taken off the object `sourceID`, wherever that one sits.
    private static func removingInstrument(_ pluginID: UUID, of sourceID: UUID, in object: SoundObject) -> SoundObject {
        var o = object
        if o.id == sourceID { o.takeInstrument(pluginID) }
        if case .group(let children, let expanded) = o.kind {
            o.kind = .group(children: children.map { removingInstrument(pluginID, of: sourceID, in: $0) }, isExpanded: expanded)
        }
        return o
    }

    /// Would an AUDIO recording source on the zone `groupID` break the rule?
    func refusesAudioInput(on groupID: UUID) -> Bool {
        guard let group = find(id: groupID) else { return false }
        return refuseGroupInstrument(GroupInstrumentRule.refusal(settingAudioInputOn: group, ancestors: ancestorChain(of: groupID)))
    }

    /// The group (id) the display-lane placement of `clip` resolves to, by the rule of `placeClip`: the innermost open
    /// group whose child range holds `clip.lane`, nil for the root.
    func placementGroupID(forDisplayLane lane: Int, snapshot: [LaneEntry], excludingGroups: Set<UUID> = []) -> UUID? {
        snapshot
            .filter { e in
                guard e.item.showsChildrenInline, !excludingGroups.contains(e.item.id) else { return false }
                return lane >= e.displayLane + 1 && lane <= e.displayLane + e.item.childLaneCount
            }
            .max(by: { $0.displayLane < $1.displayLane })?
            .item.id
    }

    /// Would laying `clips` (display lanes) down through `placeClip` break the rule? Each is asked at the group it lands in.
    func refusesPlacing(_ clips: [SoundObject], snapshot: [LaneEntry], excludingGroups: Set<UUID> = [],
                        leaving: Set<UUID> = []) -> Bool {
        var byGroup: [UUID: [SoundObject]] = [:]
        var rootRows: [Int] = []
        for clip in clips {
            if let gid = placementGroupID(forDisplayLane: clip.lane, snapshot: snapshot, excludingGroups: excludingGroups) {
                byGroup[gid, default: []].append(clip)
            } else if !clip.isInfiniteBus {
                rootRows.append(baseLaneForDisplay(clip.lane))
            }
        }
        for (gid, objects) in byGroup where refusesAdding(objects, toGroup: gid) { return true }
        return refusesInfiniteRow(rootRows, leaving: leaving)
    }

    /// Is `id` an empty clip or a sub-group living under a MIDI group? Consolidating it would bake the host's
    /// notes into a wave that then sits among the host's children: the wave violates the rule (E6). The menu hides the
    /// entry, the doors call `refusesConsolidating`.
    func isUnderInstrumentHost(_ id: UUID) -> Bool {
        guard let object = find(id: id), object.isGroup || GroupInstrumentRule.isEmptyClip(object) else { return false }
        return ancestorChain(of: id).contains(where: \.isMIDIGroup)
    }

    func refusesConsolidating(_ id: UUID) -> Bool {
        isUnderInstrumentHost(id) && refuseGroupInstrument(.consolidatedChild)
    }

    /// The object a refused gesture left pending, read and cleared by the command bus.
    func takeGroupInstrumentRefusal() -> GroupInstrumentRefusal? {
        defer { groupInstrumentRefusal = nil }
        return groupInstrumentRefusal
    }

    // MARK: Audio or MIDI (M-MID-46, 47)

    /// What the group `id` takes, a group above it included; nil for anything that has no type (not a group, or an instance).
    func groupType(of id: UUID) -> GroupType? {
        guard let g = find(id: id), g.isGroup, !g.isConsolidateInstance else { return nil }
        return GroupInstrumentRule.isMIDI(g, ancestors: ancestorChain(of: id)) ? .midi : .audio
    }

    /// Why the group `id` cannot become of type `type` — nil if it can, or if it is already.
    func groupTypeRefusal(_ type: GroupType, of id: UUID) -> GroupInstrumentRefusal? {
        guard let g = find(id: id), groupType(of: id) != type else { return nil }
        return GroupInstrumentRule.refusal(turning: g, to: type, ancestors: ancestorChain(of: id))
    }

    /// The hand's choice, one undo step; the input of the old type goes with it, the effects stay. Refused whole (and said so),
    /// nothing while a recording runs. Returns whether the group is of that type now.
    @discardableResult
    func setGroupType(_ type: GroupType, of id: UUID) -> Bool {
        guard let now = groupType(of: id) else { return false }
        if now == type { return true }
        if isRecording || refuseGroupInstrument(groupTypeRefusal(type, of: id)) { return false }
        let hadSource = find(id: id)?.recordSource != nil
        pushUndo()
        if hadSource { applyRecordSource(nil, toGroup: id) }
        update(id: id) { o in
            if type == .midi { o.becomeMIDIGroup() } else { o.groupType = .audio }
        }
        isDirty = true
        return true
    }

    // MARK: What the synoptic shows (E7)

    /// Why the instrument slot of the group `id` is closed, as a sentence — nil when an instrument can be put there
    /// (or when it already has one). Pure: nothing is announced, the slot only greys and says why in its tooltip.
    func instrumentSlotRefusalText(of id: UUID) -> String? {
        guard let object = find(id: id), object.isGroup, object.instruments.isEmpty else { return nil }
        return GroupInstrumentRule.refusal(puttingInstrumentOn: object, ancestors: ancestorChain(of: id))
            .map { Self.refusalText($0) }
    }

    /// The head line of a group (I-MID-44, 48); nil for anything else, a consolidated instance included.
    func synopticGroupHead(_ id: UUID) -> SynopticGroupHead? {
        guard let g = find(id: id), let type = groupType(of: id) else { return nil }
        let above = ancestorChain(of: id).filter { $0.isGroup && $0.isMIDIGroup }
        var playedBy: String? = nil
        if let top = above.last {
            playedBy = above.first { !$0.instruments.isEmpty }.map { L("synoptic.midi.playedBy", $0.displayName) }
                ?? L("synoptic.midi.noHost", top.displayName)
        }
        return SynopticGroupHead(name: g.displayName, type: type,
                                 refusal: groupTypeRefusal(type == .audio ? .midi : .audio, of: id).map { Self.refusalText($0) },
                                 playedBy: playedBy)
    }

    /// The name of the group that plays the notes of the empty clip `object` (nil = nobody: it is muted).
    func hostName(ofEmptyClip object: SoundObject) -> String? {
        GroupInstrumentRule.host(of: object, ancestors: ancestorChain(of: object.id))
            .flatMap { find(id: $0)?.displayName }
    }

    // MARK: Passive chains (plan 2.5)
    //
    // The FX of an empty clip, and of a sub-group below a host, are compiled but DISABLED on the engine side: an
    // effect that has no MIDI to pass would eat the notes of the host (P11). The model keeps the user's choice
    // (`isEnabled`), the engine gets `isEnabled && !passive`.

    /// Is the chain of `object` passive? `ancestors` (parent first) is read only when the answer depends on it.
    func isChainPassive(_ object: SoundObject, ancestors: () -> [SoundObject]) -> Bool {
        if GroupInstrumentRule.isEmptyClip(object) { return true }
        guard object.isGroup, object.instruments.isEmpty else { return false }
        return ancestors().contains { $0.isGroup && !$0.instruments.isEmpty }
    }

    /// Recompiles the rack of every object whose passivity changed since it was last pushed (a host that appeared,
    /// vanished or changed place). Cheap when nothing changed: one walk, no engine call.
    func refreshPassiveChains() {
        guard engine != nil else { return }
        var changed: [SoundObject] = []
        func walk(_ nodes: [SoundObject], underHost: Bool) {
            for o in nodes {
                let passive = GroupInstrumentRule.isEmptyClip(o) || (o.isGroup && o.instruments.isEmpty && underHost)
                if !o.plugins.isEmpty, passive != passiveChainIDs.contains(o.id) { changed.append(o) }
                if case .group(let children, _) = o.kind {
                    walk(children, underHost: underHost || (o.isGroup && !o.instruments.isEmpty))
                }
            }
        }
        walk(items, underHost: false)
        for o in changed { compileRack(objectID: o.id) }
    }
}
