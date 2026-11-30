import Foundation

// MARK: - The control mappings, as the project keeps them (docs/plan_midi_mapping.md, 2.13)
//
// INCREMENT 1: storage, persistence, and the three writes the API's CRUD needs. INCREMENT 2 (at the end of this
// file): LISTENING — which MIDI sources the engine's filter must consume, and what comes back from it. Routing a
// value to its target, learning and the window are later increments and will live beside this in the same
// extension family.
//
// Two doors, exactly like the card's recording inputs (@see EditViewModel+Record), and for the same reason:
//
//  - `setControlMappings` is the LOAD door — a project opening, a tab restored, a new project. It replaces the
//    list and never marks the project modified.
//  - `addControlMapping` / `updateControlMapping` / `removeControlMapping` are the HAND's (and the API's) door.
//    They are OUTSIDE THE UNDO — a mapping is a setting of the session, not an edit of the matter (the loop is
//    outside it for the same reason) — but the project IS marked modified, so the next save writes them.
//    No `pushUndo` here, ever: ⌘Z neither undoes a mapping nor creates one. (The one thing that will touch
//    mappings through the history is the re-aiming caused by a CUT, plan 2.10 / 2.17, increment 3b.)
//
// Resolution is by MODEL only (`controlTargetResolves`): an object found by id, a plugin found in its
// chain, a bus found by id. No engine call: a mapping whose target is gone is not an error, it is an
// ORPHAN — it stays in the file, inert, and works again if the target comes back (an undo of the delete).

extension EditViewModel {

    // MARK: Load door

    /// Replaces the project's mappings. Never marks the project modified.
    func setControlMappings(_ list: [ControlMapping]) {
        if controlMappings != list { controlMappings = list }
    }

    // MARK: Reading

    func controlMapping(id: UUID) -> ControlMapping? {
        controlMappings.first { $0.id == id }
    }

    /// Whether what a mapping is aimed at still exists in the project. A MODEL question — an object by
    /// id, a plugin by id in that object's chain (`resolvesAutomationTarget`: the plugin must be IN the
    /// chain of THIS object, which is also what protects against an id duplicated in a hand-edited
    /// file), a bus by id and a plugin in ITS chain, an action this build knows.
    func controlTargetResolves(_ target: ControlTarget) -> Bool {
        switch target {
        case .param(let objectID, let ref):
            return find(id: objectID)?.resolvesAutomationTarget(ref) ?? false
        case .stemPlugin(let stemID, let pluginKey, _):
            guard let stem = stems.first(where: { $0.id == stemID }) else { return false }
            return SoundObject.containsPlugin(pluginKey, in: stem.plugins)
        case .objectSwitch(let objectID, _):
            return find(id: objectID) != nil
        case .action(let action):
            return action.isKnown
        }
    }

    // MARK: Writing (hand and API)

    /// Appends a mapping. The caller validates (@see `Commands+Mapping`); the model stores. Outside the undo.
    func addControlMapping(_ mapping: ControlMapping) {
        controlMappings.append(mapping)
        isDirty = true
    }

    /// Changes one mapping in place. Returns the result, or nil if there is no such mapping. Marks the project
    /// modified only if something actually changed. Outside the undo.
    @discardableResult
    func updateControlMapping(id: UUID, _ change: (inout ControlMapping) -> Void) -> ControlMapping? {
        guard let i = controlMappings.firstIndex(where: { $0.id == id }) else { return nil }
        var next = controlMappings[i]
        change(&next)
        if next != controlMappings[i] {
            controlMappings[i] = next
            isDirty = true
        }
        return next
    }

    /// Removes one mapping. Returns it, or nil if there is no such mapping. Outside the undo.
    @discardableResult
    func removeControlMapping(id: UUID) -> ControlMapping? {
        guard let i = controlMappings.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = controlMappings.remove(at: i)
        isDirty = true
        return removed
    }
}


// MARK: - Listening to MIDI (increment 2 — docs/plan_midi_mapping.md 2.3 / 2.4)
//
// The engine owns a FILTER in front of every incoming MIDI message (engine patch 0052). This side tells it, as an
// immutable SNAPSHOT, which sources are mapped — it consumes those whether or not their target is active, so a
// mapped controller never plays an instrument or lands in a take — and receives what it consumed, as events, on the
// main thread, to publish on the bus.
//
// The snapshot is RECOMPILED whenever what it is made of changes:
//  - the mappings (`controlMappings.didSet`: a new project, a load, a tab restored, every add / update / remove);
//  - a project LOADING (`loadState.didSet`): while one loads, the snapshot is empty and nothing is consumed — a
//    message that comes during a load goes to the instruments (decided, plan 2.14) — and learning is dropped;
//  - the list of MIDI devices (`refreshMidiInputs`): a mapping names a device by id and falls back on its name
//    (`MidiInputResolver`), so a controller that shows up under another id is found again, and one that is
//    unplugged simply stops being listed. A mapping on a device that is not there is inert, kept in the file.
// Two devices are never a source: « All MIDI Ins » (a mirror) and the computer keyboard (its own road, increment 8).
// A mapping naming either is accepted by the model and inert here.

/// What the engine's filter was last told. Compared, so an unchanged snapshot is not sent again.
struct ControlMidiSnapshot: Equatable {
    struct Device: Equatable {
        var id: String
        var cc: [Int]          // (channel − 1) × 128 + controller, sorted
        var notes: [Int]       // (channel − 1) × 128 + note, sorted
    }
    var devices: [Device] = []
    var learning = false
}

extension EditViewModel {

    /// The snapshot the project's mappings call for, against the devices listed now. Pure.
    static func controlMidiSnapshot(mappings: [ControlMapping], devices: [MidiInputInfo], loading: Bool,
                                    learning: Bool) -> ControlMidiSnapshot {
        guard !loading else { return ControlMidiSnapshot() }
        var cc: [String: Set<Int>] = [:], notes: [String: Set<Int>] = [:], order: [String] = []
        func device(_ ref: MidiDeviceRef) -> String? {
            guard let live = MidiInputResolver.resolve(MidiInputRef(id: ref.id, name: ref.name), in: devices),
                  !live.isComputerKeyboard, live.id != MidiInputResolver.allInputsID else { return nil }
            if cc[live.id] == nil { cc[live.id] = []; notes[live.id] = []; order.append(live.id) }
            return live.id
        }
        for m in mappings {
            switch m.source {
            case .midiCC(let d, let channel, let number):
                if let id = device(d) { cc[id]?.insert((channel - 1) * 128 + number) }
            case .midiNote(let d, let channel, let note):
                if let id = device(d) { notes[id]?.insert((channel - 1) * 128 + note) }
            case .key:
                break
            }
        }
        return ControlMidiSnapshot(
            devices: order.sorted().map { .init(id: $0, cc: (cc[$0] ?? []).sorted(), notes: (notes[$0] ?? []).sorted()) },
            learning: learning)
    }

    /// Compiles the snapshot and, if it differs from the last one, hands it to the engine. Idempotent; a no-op until the
    /// engine is there (`installMidiHooks` calls it once it is).
    func recompileControlMidiSnapshot() {
        guard let engine else { return }
        let next = Self.controlMidiSnapshot(mappings: controlMappings, devices: midiInputs,
                                            loading: isLoadingProject, learning: controlMidiLearning)
        guard next != lastControlMidiSnapshot else { return }
        lastControlMidiSnapshot = next
        engine.setControlMidiSnapshot(next.devices.map { ["device": $0.id, "cc": $0.cc, "notes": $0.notes] as [String: Any] },
                                      learning: next.learning)
    }

    /// Arms or disarms the « consume everything » state. The learning increment (5) owns the gesture; until then this is
    /// the one switch (`mapping.midi_filter {learning}`), session-only, dropped when a project loads or a tab changes.
    func setControlMidiLearning(_ on: Bool) {
        guard controlMidiLearning != on else { return }
        controlMidiLearning = on
        recompileControlMidiSnapshot()
    }

    /// Installs the receiver of what the filter consumed. Idempotent. Called with the other MIDI hooks.
    func installControlMidiHooks() {
        guard let engine else { return }
        engine.onControlMidiEvents = { [weak self] events in
            MainActor.assumeIsolated { self?.ingestControlMidiEvents(events) }
        }
        recompileControlMidiSnapshot()
    }

    /// What the engine consumed, normalised and published on the bus, oldest first.
    func ingestControlMidiEvents(_ events: [[String: Any]]) {
        for d in events {
            guard let event = ControlEvent(engine: d, deviceName: { id in
                midiInputs.first { $0.id == id }?.name ?? id
            }) else { continue }
            controlBus.publish(event, origin: .midi)
        }
    }

    /// A control event that did not come from a device (`mapping.inject`).
    func injectControlEvent(_ event: ControlEvent) {
        controlBus.publish(event, origin: .inject)
    }
}
