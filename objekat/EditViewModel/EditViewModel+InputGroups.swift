import Foundation

// MARK: - The input groups of the Inputs tab (E-MID-07)
//
// A group is several inputs taken together: a name, a listening and effects of its own, and for each input its own name,
// pair and effects, copied from the list when the group was made and independent since (M-MID-22). It belongs to the
// project and to the undo, with its chains (@see InputChains). What is heard and at which level is session state.
//
// Heard: each input through its own chain, then the sum through the group's (S-MID-06). Nothing is heard until it is asked
// for, a MIDI input with an instrument included: it is already heard in the list.
//
// Dropped on the timeline, it becomes an ordinary group of recording zones (`dropInputGroup`).

extension EditViewModel {

    // MARK: Lookup

    /// The host of a rectangle's chain; nil while it has none.
    func inputHostID(_ slot: InputSlot) -> UUID? {
        guard let group = slot.group else {
            switch slot.source {
            case .audio(let ref)?: return audioInputHostID(ref)
            case .midi(let ref)?: return resolvedMidiInput(ref).flatMap { midiInputHostID($0) }
            case nil: return nil
            }
        }
        guard let source = slot.source else { return inputChains.group(group)?.id }
        let key = InputChains.key(source, group: group)
        return inputChains.audio[key]?.hostID ?? inputChains.midi[key]?.hostID
    }

    /// The host of a rectangle's chain, made (empty) if it had none; nil for a rectangle that is not there.
    func ensureInputHost(_ slot: InputSlot) -> UUID? {
        guard let id = slot.group else {
            switch slot.source {
            case .audio(let ref)?: return ensureAudioInputHost(ref)
            case .midi(let ref)?: return resolvedMidiInput(ref).map { ensureMidiInputHost($0) }
            case nil: return nil
            }
        }
        guard let group = inputChains.group(id) else { return nil }
        guard let source = slot.source else {
            if inputChains.audio[id.uuidString] == nil { inputChains.audio[id.uuidString] = InputChain(hostID: id, plugins: []) }
            return id
        }
        guard group.inputs.contains(source) else { return nil }
        if let host = inputHostID(slot) { return host }
        let host = UUID()
        switch source {
        case .audio: inputChains.audio[group.key(source)] = InputChain(hostID: host, plugins: [])
        case .midi(let ref): inputChains.midi[group.key(source)] = MidiInputChain(hostID: host, input: ref)
        }
        return host
    }

    /// The group whose chain the input `host` plays through; nil for a host of the list, and for a group's own.
    func inputGroup(ofHost host: UUID) -> UUID? {
        guard let key = inputChains.audioKey(ofHost: host) ?? inputChains.midiKey(ofHost: host),
              let group = InputChains.group(ofKey: key), group != host else { return nil }
        return group
    }

    /// The name on a rectangle.
    func inputSlotName(_ slot: InputSlot) -> String {
        guard let id = slot.group else { return slot.source.map { sourceName($0) } ?? "" }
        guard let group = inputChains.group(id) else { return "" }
        switch slot.source {
        case .audio(let ref)?: return inputName(ref, names: group.names)
        case .midi(let ref)?: return midiInputName(ref)
        case nil: return group.name
        }
    }

    /// A MIDI input goes by the name of its device.
    func canRenameInput(_ slot: InputSlot) -> Bool {
        if case .midi? = slot.source { return false }
        return slot != InputSlot()
    }

    /// In a group, a name is undoable like the rest of it.
    func renameInput(_ slot: InputSlot, to name: String) {
        guard let id = slot.group else {
            if case .audio(let ref)? = slot.source { renameInput(ref, to: name) }
            return
        }
        editInputGroup(id) { group in
            if case .audio(let ref)? = slot.source { return group.rename(ref, to: name) }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard slot.source == nil, !trimmed.isEmpty, trimmed != group.name else { return false }
            group.name = trimmed
            return true
        }
    }

    /// One undo point, and none when `change` answers that nothing changed.
    @discardableResult
    private func editInputGroup(_ id: UUID, _ change: (inout InputGroup) -> Bool) -> Bool {
        guard let i = inputChains.groups.firstIndex(where: { $0.id == id }) else { return false }
        var group = inputChains.groups[i]
        guard change(&group) else { return false }
        pushUndo()
        inputChains.groups[i] = group
        isDirty = true
        syncInputChains()
        return true
    }

    // MARK: Grouping (I-MID-16)

    /// The selected inputs of the LIST, in its order: the MIDI ones first.
    var selectedListInputs: [RecordSource] {
        midiInputs.filter { selectedMidiInputs.contains($0.id) }.map { .midi($0.ref) }
            + selectedRecordInputs.sorted().map { .audio($0) }
    }

    /// Makes a group of inputs of the list, with a copy of their names, pairs and effects. They stay in the list. nil for
    /// fewer than two, and during a recording.
    @discardableResult
    func groupInputs(_ sources: [RecordSource], name: String? = nil) -> UUID? {
        let keys = Set(sources.flatMap { source -> [String] in
            guard case .audio(let ref) = source else { return [] }
            return [ref.key] + ref.channels.map { InputRef(first: $0, count: 1).key }
        })
        let group = InputGroup(name: name ?? newInputGroupName, inputs: sources, names: recordInputs.names.filter { keys.contains($0.key) })
        guard group.inputs.count > 1, !isRecording else { return nil }
        pushUndo()
        var chains = inputChains
        chains.groups.append(group)
        for source in group.inputs {
            let copy = inheritedChain(for: source)
            guard !copy.isNothing else { continue }
            switch source {
            case .audio: chains.audio[group.key(source)] = InputChain(hostID: UUID(), plugins: copy.plugins)
            case .midi(let ref):
                chains.midi[group.key(source)] = MidiInputChain(hostID: UUID(), input: ref, instrument: copy.instrument, plugins: copy.plugins)
            }
        }
        inputChains = chains
        openInputGroups.insert(group.id)
        selectedRecordInputs = []; selectedMidiInputs = []; selectedGroupSlots = [InputSlot(group: group.id)]
        isDirty = true
        return group.id
    }

    private var newInputGroupName: String {
        let taken = Set(inputChains.groups.map(\.name))
        return (1...).lazy.map { L("inputs.group.name", $0) }.first { !taken.contains($0) }!
    }

    /// ⌘G while the Inputs tab holds the keyboard: the selected inputs of the list.
    func groupSelectedInputs() {
        if groupInputs(selectedListInputs) == nil { refuse(L(isRecording ? "inputs.pair.refused.recording" : "inputs.group.refused")) }
    }

    /// The rectangles of the groups shown, top to bottom: what ⇧ ranges and the arrows walk.
    var shownGroupSlots: [InputSlot] {
        inputChains.groups.flatMap { g in
            [InputSlot(group: g.id)] + (openInputGroups.contains(g.id) ? g.inputs.map { InputSlot(group: g.id, source: $0) } : [])
        }
    }

    /// Takes a group away, its effects with it: the inputs are in the list, as they were. One undo point.
    @discardableResult
    func ungroupInputs(_ id: UUID) -> Bool {
        guard inputChains.group(id) != nil, !isRecording else { return false }
        pushUndo()
        inputChains.removeGroup(id)
        isDirty = true
        syncInputChains()
        return true
    }

    /// Two neighbouring inputs of a group as one, or a pair taken apart, without a change in the list.
    @discardableResult
    func pairInputs(first: Int, in group: UUID) -> Bool { !inputPairsLocked && editInputGroup(group) { $0.pair(first) } }
    @discardableResult
    func unpairInputs(first: Int, in group: UUID) -> Bool { !inputPairsLocked && editInputGroup(group) { $0.unpair(first) } }

    // MARK: Hearing

    /// Why this input of a group cannot be heard now; nil when it can.
    func groupInputRefusal(_ slot: InputSlot) -> String? {
        guard let id = slot.group, let source = slot.source, inputChains.group(id)?.inputs.contains(source) == true else { return "no such input" }
        switch source {
        case .audio(let ref):
            if recordChannelCount == 0 { return "the inputs are closed" }
            return InputPairing.isPresent(ref, channelCount: recordChannelCount) ? nil : "no such input"
        case .midi(let ref):
            if resolvedMidiInput(ref) == nil { return "no such MIDI input" }
            return inputHostID(slot).flatMap { inputInstrument($0) } == nil ? "this MIDI input has no instrument" : nil
        }
    }

    private func hearableInputs(of group: UUID) -> [InputSlot] {
        (inputChains.group(group)?.inputs ?? []).map { InputSlot(group: group, source: $0) }.filter { groupInputRefusal($0) == nil }
    }

    /// A group is heard when all it can play is.
    func isGroupInputHeard(_ slot: InputSlot) -> Bool {
        guard slot.source == nil, let group = slot.group else { return heardGroupInputs.contains(slot) && groupInputRefusal(slot) == nil }
        let all = hearableInputs(of: group)
        return !all.isEmpty && heardGroupInputs.isSuperset(of: all)
    }

    /// Hears an input of a group, or all of them (`slot` with no input). nil on success, otherwise why not.
    @discardableResult
    func setGroupInputMonitor(_ slot: InputSlot, on: Bool) -> String? {
        guard let id = slot.group, let group = inputChains.group(id) else { return "no such input group" }
        if on {
            let asked = slot.source == nil ? hearableInputs(of: id) : [slot]
            if asked.isEmpty { return group.inputs.lazy.compactMap { self.groupInputRefusal(InputSlot(group: id, source: $0)) }.first ?? "nothing to hear" }
            if slot.source != nil, let why = groupInputRefusal(slot) { return why }
            heardGroupInputs.formUnion(asked)
        } else {
            heardGroupInputs = heardGroupInputs.filter { $0.group != id || (slot.source != nil && $0 != slot) }
        }
        syncInputChains()
        return nil
    }

    func setGroupInputGain(_ slot: InputSlot, db: Double) {
        let range = GainStageValues.gainRange
        groupInputGains[slot] = min(max(db, Double(range.lowerBound)), Double(range.upperBound))
        syncInputGroups()
    }

    /// The delay an input of a group is heard with; a group's is its slowest input's (I-AUD-13).
    func monitorDelay(ofGroupInput slot: InputSlot) -> MonitorDelay? {
        guard let engine, let id = slot.group, let group = inputChains.group(id) else { return nil }
        guard let source = slot.source else {
            return group.inputs.compactMap { monitorDelay(ofGroupInput: InputSlot(group: id, source: $0)) }.max { $0.samples < $1.samples }
        }
        guard groupInputRefusal(slot) == nil, let host = ensureInputHost(slot) else { return nil }
        let midi: Bool
        if case .midi = source { midi = true } else { midi = false }
        return MonitorDelay(engine.monitorDelay(ofInputHost: host.uuidString, midi: midi))
    }

    /// Tells the engine which inputs play through which group, at which levels, and which are heard. The whole set.
    func syncInputGroups() {
        guard let engine else { return }
        engine.setInputGroups(inputChains.groups.map { group -> [String: Any] in
            let inputs = group.inputs.compactMap { source -> [String: Any]? in
                let slot = InputSlot(group: group.id, source: source)
                guard let host = inputHostID(slot) else { return nil }
                return ["host": host.uuidString, "db": groupInputGains[slot] ?? 0,
                        "heard": heardGroupInputs.contains(slot) && groupInputRefusal(slot) == nil]
            }
            return ["host": group.id.uuidString, "db": groupInputGains[InputSlot(group: group.id)] ?? 0, "inputs": inputs]
        })
    }

    /// Forgets the listening, the selection and the popup of what an undo, an ungrouping or a pairing took away.
    func dropLostGroupState() {
        func there(_ slot: InputSlot) -> Bool {
            guard let id = slot.group else { return true }
            guard let group = inputChains.group(id) else { return false }
            return slot.source.map(group.inputs.contains) ?? true
        }
        if !heardGroupInputs.allSatisfy(there) { heardGroupInputs = heardGroupInputs.filter(there) }
        if !groupInputGains.keys.allSatisfy(there) { groupInputGains = groupInputGains.filter { there($0.key) } }
        if !selectedGroupSlots.allSatisfy(there) { selectedGroupSlots = selectedGroupSlots.filter(there) }
        if let open = openInputStrip, !there(open) { openInputStrip = nil }
        if let renamed = renamingInput, !there(renamed) { renamingInput = nil }
    }

    // MARK: On the timeline (I-MID-17)

    /// What a drag that starts on a rectangle of a group carries: the group whole, or its selected inputs, or the one alone.
    func draggedInputs(startingFrom slot: InputSlot) -> InputDrag {
        guard let id = slot.group, let group = inputChains.group(id), let source = slot.source else { return InputDrag(group: slot.group) }
        guard selectedGroupSlots.contains(slot) else { return InputDrag(group: id, sources: [source]) }
        return InputDrag(group: id, sources: group.inputs.filter { selectedGroupSlots.contains(InputSlot(group: id, source: $0)) })
    }

    /// The label of a zone born from an input of a group: its name there, when the zone would not show it by itself.
    func zoneLabel(for source: RecordSource, group: UUID?) -> String? {
        guard let group else { return nil }
        let name = inputSlotName(InputSlot(group: group, source: source))
        return name.isEmpty || name == sourceName(source) ? nil : name
    }

    /// What releasing the drag there would do: one plan per lane taken.
    func planInputDrag(_ drag: InputDrag, displayLane: Int, time: Double, visibleSpanSecs: Double, pixelsPerSecond pps: Double) -> [RecordZonePlanner.Plan] {
        drag.isWholeGroup
            ? [planInputGroupDrop(displayLane: displayLane, time: time, visibleSpanSecs: visibleSpanSecs, pixelsPerSecond: pps)]
            : planRecordDrops(count: drag.sources.count, displayLane: displayLane, time: time, visibleSpanSecs: visibleSpanSecs, pixelsPerSecond: pps)
    }

    func dropInputs(_ drag: InputDrag, displayLane: Int, time: Double, visibleSpanSecs: Double, pixelsPerSecond pps: Double) {
        if drag.isWholeGroup, let id = drag.group {
            dropInputGroup(id, displayLane: displayLane, time: time, visibleSpanSecs: visibleSpanSecs, pixelsPerSecond: pps)
            return
        }
        // The drag names a MIDI input by its id alone: the whole reference is the list's, or the group's.
        let known = drag.group.map { inputChains.group($0)?.inputs ?? [] } ?? midiInputs.map { .midi($0.ref) }
        let sources = drag.sources.map { source -> RecordSource in
            guard case .midi(let asked) = source else { return source }
            return known.first { if case .midi(let ref) = $0 { return ref.id == asked.id } else { return false } } ?? source
        }
        dropRecordSources(sources, group: drag.group, displayLane: displayLane, time: time, visibleSpanSecs: visibleSpanSecs, pixelsPerSecond: pps)
    }

    /// What dropping an input group there would do. It takes one row, and never an existing group.
    func planInputGroupDrop(displayLane: Int, time: Double, visibleSpanSecs: Double, pixelsPerSecond pps: Double) -> RecordZonePlanner.Plan {
        let plan = planRecordDrop(displayLane: displayLane, time: time, visibleSpanSecs: visibleSpanSecs, pixelsPerSecond: pps)
        if case .assign = plan { return .refuse(.inputGroupOnGroup) }
        return plan
    }

    /// Makes a timeline group of the same name, with the group's effects and one recording zone per input, each with the
    /// input's own (M-MID-23). One undo point; from there it is a group like any other.
    @discardableResult
    func dropInputGroup(_ id: UUID, displayLane: Int, time: Double, visibleSpanSecs: Double,
                        pixelsPerSecond pps: Double) -> (plan: RecordZonePlanner.Plan, group: UUID?) {
        lastDropInheritance = [:]
        let plan = planInputGroupDrop(displayLane: displayLane, time: time, visibleSpanSecs: visibleSpanSecs, pixelsPerSecond: pps)
        guard let group = inputChains.group(id), case .create(let start, let end, _) = plan else {
            refuseRecordDrop([plan])
            return (plan, nil)
        }
        let chains = group.inputs.map { inheritedChain(for: $0, group: id) }
        let zones = zip(group.inputs, chains).enumerated().map { row, input -> SoundObject in
            var zone = SoundObject(startTime: start, duration: end - start, lane: row,
                                   label: zoneLabel(for: input.0, group: id), kind: .group(children: [], isExpanded: false))
            zone.recordSource = input.0
            zone.plugins = input.1.plugins
            return zone
        }
        var made = SoundObject(startTime: start, duration: end - start, lane: displayLane, label: group.name,
                               kind: .group(children: zones, isExpanded: true))
        made.plugins = inputChains.audio[id.uuidString].map { independentCopies(capturingPluginStates($0.plugins)) } ?? []
        if refusesPlacing([made], snapshot: laneEntries) { return (plan, nil) }
        pushUndo()
        let placed = placeClip(made, snapshot: laneEntries)
        for (zone, chain) in zip(zones, chains) { giveInheritedChain(chain, to: zone.id) }
        if let s = timeSelection, start == max(0, s.timeRange.lowerBound), end <= s.timeRange.upperBound { timeSelection = nil }
        selectedIDs = [placed.id]
        isDirty = true
        return (plan, placed.id)
    }

    // MARK: A timeline group that holds recording zones

    /// The zones the [ o ] and the speaker of a group act on: itself when it has an input, else the zones it holds. The
    /// buttons of such a group are only a hand on theirs: nothing is kept for it.
    func recordZones(of item: SoundObject) -> [SoundObject] {
        if item.recordSource != nil { return Self.isRecordableZone(item) ? [item] : [] }
        guard case .group(let children, _) = item.kind, Self.isRecordableZone(item) else { return [] }
        return children.filter { $0.recordSource != nil && Self.isRecordableZone($0) }
    }

    /// The groups whose zones are all armed: their [ o ] blinks with them.
    var armedZoneHolders: [UUID] {
        let armed = armedRecordZones
        let holders = Set(armed.compactMap { parentGroup(for: $0)?.id })
        return holders.filter { id in find(id: id).map { recordZoneIcon(of: $0, channels: AudioDeviceStatus.shared.snapshot.inputChannels) == .armed } ?? false }
    }
}
