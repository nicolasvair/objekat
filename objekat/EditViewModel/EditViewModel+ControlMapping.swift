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
//  - `addControlMapping` / `updateControlMapping` / `removeControlMapping` are the HAND's (and the API's) door:
//    one undo point each (M-CTL-01), the project marked modified. The point carries what was done to the mappings
//    (`MappingCutEffect`, the very value a cut leaves there) and not the whole list, so undoing something else never
//    touches them.
//
// Resolution is by MODEL only (`controlTargetResolves`): an object found by id, a plugin found in its
// chain, a bus found by id. No engine call: a mapping whose target is gone is not an error, it is an
// ORPHAN — it stays in the file, inert, and works again if the target comes back (an undo of the delete).

extension EditViewModel {

    // MARK: Load door

    /// Replaces the project's mappings. Never marks the project modified.
    func setControlMappings(_ list: [ControlMapping]) {
        // Another document is coming in (a new project, an opening, a tab restored): mapping mode stays behind.
        if controlLearn.active { stopControlLearning() }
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

    /// One gesture on the mappings, one undo point that carries it (M-CTL-01). `continues`: the setting a hand is sweeping (a
    /// bound being dragged): its values are one gesture, by the rule of the controllers' own sweeps.
    private func recordMappingEffect(_ effect: MappingCutEffect, continues sweep: String? = nil) {
        let rt = controlRuntime, now = ProcessInfo.processInfo.systemUptime
        if let sweep, !rt.mappingUndo.opensPoint(key: sweep, now: now, pushCount: undoPushCount, depth: undoStack.count),
           let top = undoStack.indices.last, let last = undoStack[top].mappingCuts.indices.last,
           undoStack[top].mappingCuts[last].changed.count == 1, let change = effect.changed.first,
           undoStack[top].mappingCuts[last].changed[0].after == change.before {
            undoStack[top].mappingCuts[last].changed[0].after = change.after
        } else {
            pushUndo()
            if let top = undoStack.indices.last { undoStack[top].mappingCuts.append(effect) }
        }
        controlMappings = effect.applied(to: controlMappings, reverse: false)
        isDirty = true
        if let sweep { rt.mappingUndo.wrote(key: sweep, now: now, pushCount: undoPushCount, depth: undoStack.count) }
    }

    /// Appends a mapping. The caller validates (@see `Commands+Mapping`); the model stores.
    func addControlMapping(_ mapping: ControlMapping) {
        recordMappingEffect(MappingCutEffect(added: [.init(mapping: mapping, after: nil)]))
    }

    /// Changes one mapping in place. Returns the result, or nil if there is no such mapping. Nothing happens, and no undo
    /// point is laid, when nothing actually changed.
    @discardableResult
    func updateControlMapping(id: UUID, _ change: (inout ControlMapping) -> Void) -> ControlMapping? {
        guard let old = controlMapping(id: id) else { return nil }
        var next = old
        change(&next)
        guard next != old else { return next }
        var sameButTravel = next
        sameButTravel.minValue = old.minValue; sameButTravel.maxValue = old.maxValue
        let sweep = sameButTravel != old ? nil
            : id.uuidString + (next.minValue != old.minValue ? ".min" : "") + (next.maxValue != old.maxValue ? ".max" : "")
        recordMappingEffect(MappingCutEffect(changed: [.init(before: old, after: next)]), continues: sweep)
        if old.source == next.source, old.target == next.target,
           old.minValue != next.minValue || old.maxValue != next.maxValue {
            rescaleControlTarget(next)
        }
        return next
    }

    /// Removes one mapping. Returns it, or nil if there is no such mapping.
    @discardableResult
    func removeControlMapping(id: UUID) -> ControlMapping? {
        guard let i = controlMappings.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = controlMappings[i]
        recordMappingEffect(MappingCutEffect(removed: [.init(mapping: removed, index: i)]))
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
                                    learning: Bool, claims: [ControlSource] = [],
                                    wholeDevices: [MidiDeviceRef] = []) -> ControlMidiSnapshot {
        guard !loading else { return ControlMidiSnapshot() }
        var cc: [String: Set<Int>] = [:], notes: [String: Set<Int>] = [:], order: [String] = []
        func device(_ ref: MidiDeviceRef) -> String? {
            guard let live = MidiInputResolver.resolve(MidiInputRef(id: ref.id, name: ref.name), in: devices),
                  !live.isComputerKeyboard, live.id != MidiInputResolver.allInputsID else { return nil }
            if cc[live.id] == nil { cc[live.id] = []; notes[live.id] = []; order.append(live.id) }
            return live.id
        }
        // The controls a running custom script is bound to are consumed like mapped ones (@see CustomScripts); a whole
        // device bound raw has every note and CC of every channel consumed.
        for d in wholeDevices {
            if let id = device(d) { cc[id]?.formUnion(0..<2048); notes[id]?.formUnion(0..<2048) }
        }
        for source in mappings.map(\.source) + claims {
            switch source {
            case .midiCC(let d, let channel, let number):
                if let id = device(d) { cc[id]?.insert((channel - 1) * 128 + number) }
            case .midiNote(let d, let channel, let note):
                if let id = device(d) { notes[id]?.insert((channel - 1) * 128 + note) }
            case .key, .osc:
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
                                            loading: isLoadingProject,
                                            learning: controlMidiLearning || CustomScripts.shared.learnTarget != nil,
                                            claims: customScriptClaims().controls,
                                            wholeDevices: customScriptClaims().devices)
        guard next != lastControlMidiSnapshot else { return }
        lastControlMidiSnapshot = next
        engine.setControlMidiSnapshot(next.devices.map { ["device": $0.id, "cc": $0.cc, "notes": $0.notes] as [String: Any] },
                                      learning: next.learning)
    }

    /// Arms or disarms the « consume everything » state. The learning gesture (`startControlLearning`, increment 5) owns it;
    /// `mapping.midi_filter {learning}` stays as the bare switch, session-only, dropped when a project loads or a tab changes.
    func setControlMidiLearning(_ on: Bool) {
        // Mapping mode cannot outlive the filter's consume-everything state it stands on.
        if !on, controlLearn.active { controlLearn.reset() }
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
            installControlRouting()
            controlBus.publish(event, origin: .midi)
        }
    }

    /// A control event that did not come from a device (`mapping.inject`).
    func injectControlEvent(_ event: ControlEvent) {
        installControlRouting()
        controlBus.publish(event, origin: .inject)
    }
}


// MARK: - Routing and application (increment 3 — docs/plan_midi_mapping.md, 2.5 to 2.10)
//
// What comes out of the bus goes through the pure `ControlRouter`, which says WHAT to write; this extension owns what the
// router must not know — whether a target is active here, what it is worth now, the undo, and the setters.
//
//  - ONE WRITER. Every write goes through the door the inspector uses for the same thing (`updateVolume`, `updatePan`,
//    `setSendLevel`, `setPluginParam` on the stem or the object, `setMute`); the model stays the sole author and no engine
//    call is made on the side. Several targets of one event share one `batchItemsMutation`.
//  - UNDO. A controller's movements are one gesture per source (`ControlUndoCoalescer`, 0.5 s); a button press is a
//    gesture of its own; a momentary release and an action never push. The point is pushed BEFORE the first modification,
//    and only if the event is going to change something (decided first, never pushed-then-popped).
//  - NOTHING HERE TOUCHES THE UNDO'S WHITELIST. The router's state, the routing table, the activity index live in
//    `ControlRuntime`, outside `items`: they cannot make an object "unrecoverable" on ⌘Z. The only thing that moves in the
//    model is the value itself (and the `automationTouchOrder` the setters already record).
//  - NOTHING IS REBUILT ON A KNOB MOVE. The activity index depends on windows and hierarchy; the router's own writes move
//    neither, so they are adopted into its stamp (`activityAdopted`) instead of costing an O(N) walk per CC.
//  - The CONTROLLER NEVER WRITES AUTOMATION, and an automated parameter is written all the same (its static value); the
//    curve is then put aside until the transport next starts rolling (INC 4, `noteControlWrite`; a state of play, outside
//    the undo and outside the file).

/// One write, planned: what it would do, decided before anything is touched.
private struct PlannedControlWrite {
    let write: ControlRouter.Write
    /// The value it lays, in the target's units (a switch: 1 on, 0 off) — for the log.
    let value: Float
    /// It would change the target (a write that lands where the target already stands is not an edit).
    let changes: Bool
    /// It edits the project: an undo point, a modified project. A solo is a state of listening: neither.
    var edits = true
    let apply: () -> Void
}

extension EditViewModel {

    // MARK: Wiring

    /// Subscribes the router to the bus. Idempotent; called wherever an event can first be published.
    func installControlRouting() {
        let rt = controlRuntime
        guard rt.busToken == nil else { return }
        rt.busToken = controlBus.subscribe { [weak self] event, _ in
            MainActor.assumeIsolated { self?.routeControlEvent(event) }
        }
    }

    /// The live device a mapping's or an event's reference stands for, or nil when there is none or it is not a source
    /// (« All MIDI Ins », the computer keyboard).
    func controlLiveDevice(_ ref: MidiDeviceRef) -> String? {
        guard let live = MidiInputResolver.resolve(MidiInputRef(id: ref.id, name: ref.name), in: midiInputs),
              !live.isComputerKeyboard, live.id != MidiInputResolver.allInputsID else { return nil }
        return live.id
    }

    /// The router's key of a mapping's source against the devices there are now.
    func controlKey(of source: ControlSource) -> ControlRouter.Key? {
        ControlRouter.key(of: source, device: { controlLiveDevice($0) })
    }

    // MARK: Table, position, activity

    /// The routing table: source → the mappings that listen to it. A KEY mapping whose key the app, the menu or the system
    /// already uses is IN CONFLICT (@see `controlKeyConflicts`) and is left out: it stays in the file, flagged and inert, and
    /// works again if the app ever gives the key back. The table is rebuilt when the mappings, the devices or the keyboard
    /// layout change (a key types another character on another layout).
    func controlRouteTable() -> [ControlRouter.Key: [ControlMapping]] {
        let rt = controlRuntime
        let layoutEpoch = KeyboardLayoutWatcher.shared.layoutEpoch
        if rt.tableEpoch != controlMappingsEpoch || rt.tableDevices != midiInputs || rt.tableLayoutEpoch != layoutEpoch {
            let conflicts = controlKeyConflicts()
            var table: [ControlRouter.Key: [ControlMapping]] = [:]
            for m in controlMappings {
                if conflicts[m.id] != nil { continue }
                if let k = controlKey(of: m.source) { table[k, default: []].append(m) }
            }
            rt.table = table
            rt.keyConflicts = conflicts
            rt.tableLayoutEpoch = layoutEpoch
            rt.tableEpoch = controlMappingsEpoch
            rt.tableDevices = midiInputs
            rt.router.prune(keeping: Set(controlMappings.map(\.id)))
        }
        return rt.table
    }

    /// Where the head is, for the activity question: the cursor when stopped, the playhead when rolling, the pause point.
    func controlPosition() -> (time: Double, kind: String) {
        controlRuntime.position?() ?? (cursorPosition, "cursor")
    }

    /// The activity index, rebuilt only when `items` has been written (outside the router's own writes) or the mappings'
    /// targets may have changed. One O(N) walk, for the target objects only.
    func controlActivityIndex() -> ControlActivityIndex {
        let rt = controlRuntime
        if rt.activityItemsStamp != itemsWriteCount || rt.activityEpoch != controlMappingsEpoch {
            rt.activity = ControlActivityIndex(items: items, targets: Set(controlMappings.compactMap { $0.target.objectID }))
            rt.activityItemsStamp = itemsWriteCount
            rt.activityEpoch = controlMappingsEpoch
            rt.activityBuilds += 1
        }
        return rt.activity
    }

    /// Whether a mapping's target is active at `t`: it must exist (the model's resolution, plugin-in-chain guard included),
    /// and an object must be under the head. A bus plugin and an action are always active; an infinite bus too, by its window.
    func controlTargetIsActive(_ target: ControlTarget, at t: Double, index: ControlActivityIndex) -> Bool {
        guard controlTargetResolves(target) else { return false }
        switch target {
        case .action, .stemPlugin:
            return true
        case .param(let id, _), .objectSwitch(let id, _):
            return index.isActive(id, at: t) ?? false
        }
    }

    // MARK: What a target is worth now

    /// A plugin parameter's current value, 0…1 over its own range. One light engine read (never the whole parameter list).
    func controlPluginNormalized(_ pluginKey: UUID, _ paramID: String) -> Float? {
        guard let engine, let info = pluginParamInfos(pluginKey)[paramID] else { return nil }
        let v = engine.pluginParamValue(pluginKey.uuidString, index: Int32(info.index))
        guard v.isFinite else { return nil }
        let lo = info.range.lowerBound, hi = info.range.upperBound
        guard hi > lo else { return 0 }
        return ((v - lo) / (hi - lo)).clamped(to: 0...1)
    }

    /// The target's value now, in its own units — what the router measures a takeover against. nil = unknown.
    func controlCurrentUnits(_ target: ControlTarget) -> Float? {
        switch target {
        case .param(let id, let ref):
            guard let o = find(id: id) else { return nil }
            switch ref {
            case .volume: return o.volume
            case .pan:    return o.pan
            case .send(let auxID):
                guard let s = o.sends.first(where: { $0.auxID == auxID }) else { return nil }
                return s.enabled ? s.levelDb : sendMinDb
            case .plugin(let key, let paramID):
                return controlPluginNormalized(key, paramID)
            case .chainInGain, .chainOutGain, .speed, .videoEffect:
                return nil
            }
        case .stemPlugin(_, let key, let paramID):
            return controlPluginNormalized(key, paramID)
        case .objectSwitch(let id, let kind):
            switch kind {
            case .mute: return find(id: id).map { $0.isMuted ? 1 : 0 }
            case .solo: return find(id: id).map { soloedIDs.contains($0.id) ? 1 : 0 }
            }
        case .action:
            return nil
        }
    }

    // MARK: Routing

    /// One event off the bus: through the router, then onto the targets. Dropped while a project loads (the filter consumes
    /// nothing then either, and the model is not stable).
    func routeControlEvent(_ event: ControlEvent) {
        guard !isLoadingProject else { return }
        // A render that reads the live project (direct export, bake, consolidation): the controllers drive NOTHING. The filter has
        // consumed the message already (it reaches no instrument), and here it goes no further: no write, no hold, no undo
        // point, no action, no learning. @see `isRenderingForControllers`
        if isRenderingForControllers {
            ignoreControlEventDuringRender(event)
            return
        }
        // A custom script's named control waiting for its learn takes the first MIDI / OSC message that comes.
        if CustomScripts.shared.learnTarget != nil, learnCustomScriptControl(event) { return }
        // What a running custom script is bound to is the script's alone: queued for it, the mappings on it set aside.
        if let (session, control) = customScriptOwner(of: event.source) {
            CustomScripts.shared.deliver(event, control: control, to: session)
            return
        }
        // Mapping mode: what comes in makes a mapping, or is ignored; it drives nothing (@see `learnControlEvent`).
        if controlLearn.active { learnControlEvent(event); return }
        guard let key = controlKey(of: event.source) else { return }
        let rt = controlRuntime
        let mappings = controlRouteTable()[key] ?? []
        rt.eventsRouted += 1
        let t = controlPosition().time
        let index = controlActivityIndex()
        let env = ControlRouter.Environment(
            isActive: { self.controlTargetIsActive($0, at: t, index: index) },
            currentUnits: { self.controlCurrentUnits($0) })
        let writes = rt.router.route(event, key: key, mappings: mappings, env: env)
        guard !writes.isEmpty else { return }
        controlBus.annotateLast(applyControlWrites(writes, key: key))
    }

    /// The travel of `m` has just been edited: its target goes at once where the controller stands on the new travel. The rules are
    /// those of a movement of the controller — only an active object answers, nothing during a load or a render — under the
    /// undo point of the edit — and a controller whose position is not known moves nothing.
    func rescaleControlTarget(_ m: ControlMapping) {
        guard !isLoadingProject, !isRenderingForControllers, customScriptOwner(of: m.source) == nil,
              let key = controlKey(of: m.source), controlRouteTable()[key]?.contains(where: { $0.id == m.id }) == true
        else { return }
        let rt = controlRuntime
        let t = controlPosition().time
        let index = controlActivityIndex()
        let env = ControlRouter.Environment(
            isActive: { self.controlTargetIsActive($0, at: t, index: index) },
            currentUnits: { self.controlCurrentUnits($0) })
        guard let write = rt.router.rescale(m, key: key, env: env) else { return }
        // In mapping mode a setter's « touch » would designate the function: this write is nobody's touch.
        rt.isRescaling = true
        defer { rt.isRescaling = false }
        _ = applyControlWrites([write], key: key)
    }

    /// A render that READS THE LIVE PROJECT is under way: a direct export (a batch of regions included), the copy an export in
    /// the background is being made from, a bake, a consolidation or the cascade of re-bakes. The controllers are inert for as
    /// long as it lasts. An export in the background owns its copy: it blocks nothing, in any tab (M-CTL-14).
    var isRenderingForControllers: Bool {
        directExportIsRunning || exportJob?.pinsActiveDocument == true
            || !bakingIDs.isEmpty || !recomputingConsolidateIDs.isEmpty || isCascadingRebake
    }

    /// Lays « ignored_render » on the event's record, mapping by mapping, so that a script (and the window, later) can see that
    /// the controller was heard and deliberately not obeyed. Touches neither the router (its takeover state stays as it was),
    /// nor the model, nor the undo.
    private func ignoreControlEventDuringRender(_ event: ControlEvent) {
        let rt = controlRuntime
        rt.eventsIgnoredDuringRender += 1
        guard let key = controlKey(of: event.source), let mappings = controlRouteTable()[key], !mappings.isEmpty else { return }
        controlBus.annotateLast(mappings.map { m in
            if case .action(let a) = m.target {
                return .init(mappingID: m.id, kind: .action, ran: false, reason: "ignored_render", value: nil, action: a.id)
            }
            return .init(mappingID: m.id, kind: .write, ran: false, reason: "ignored_render", value: nil, action: nil)
        })
    }

    // MARK: Application

    /// The controller has just WRITTEN a target (plan 2.9): if that parameter carries a curve, the controller wins over it until
    /// the transport next starts rolling (`releaseControlAutomationOverrides`). Called AFTER the write, so that the explicit
    /// value the parameter falls back on is already the controller's — the other way round, the sound would take the old static
    /// value for the length of a block. Only a write that changes something comes here: the router's decision, not a mere
    /// message. Nothing is written into the model, nothing is pushed in the undo, nothing is saved.
    private func noteControlWrite(to target: ControlTarget) {
        guard case .param(let id, let ref) = target, isAutomated(ref, on: id),
              let engine, let t = Self.engineTarget(for: ref) else { return }
        let held = ControlAutomationOverride(objectID: id, ref: ref)
        let rt = controlRuntime
        guard !rt.automationOverrides.contains(held) else { return }
        rt.automationOverrides.append(held)
        rt.overridesRaised += 1
        engine.setAutomationOverride(true, forObject: id.uuidString, target: t.target, targetKey: t.key, paramID: t.paramID)
        if let object = find(id: id) { pushFollowMix(object) }
    }

    /// The controllers let go of the automation: every curve rules again. Called by every door that takes the transport from
    /// « not rolling » to « rolling » (`ObjekatSession.willStartRolling`) and by a project load or a tab switch. Idempotent;
    /// free when nothing is held.
    func releaseControlAutomationOverrides() {
        let rt = controlRuntime
        rt.overridesLifted += 1
        guard !rt.automationOverrides.isEmpty || (engine?.automationOverrideCount() ?? 0) > 0 else { return }
        let held = Set(rt.automationOverrides.map(\.objectID))
        rt.automationOverrides = []
        engine?.clearAutomationOverrides()
        for id in held { if let object = find(id: id) { pushFollowMix(object) } }
    }

    private func plannedPluginWrite(_ w: ControlRouter.Write, pluginKey: UUID, paramID: String,
                                    units v: Float) -> PlannedControlWrite? {
        guard let info = pluginParamInfos(pluginKey)[paramID] else { return nil }
        let engineValue = denormalizedPluginValue(v, pluginKey: pluginKey, paramID: paramID)
        let current = engine?.pluginParamValue(pluginKey.uuidString, index: Int32(info.index)) ?? .nan
        let span = max(info.range.upperBound - info.range.lowerBound, 1e-9)
        let changes = !current.isFinite || abs(engineValue - current) > span * 1e-5
        let index = info.index
        return PlannedControlWrite(write: w, value: v, changes: changes) { [self] in
            setPluginParam(pluginID: pluginKey, index: index, value: engineValue)
            // A gain stage's value also lives in the model (the drawn waveform reads it): the same mirror as the card's writes.
            if [GainStageValues.gainParamID, GainStageValues.panParamID, GainStageValues.muteParamID].contains(paramID),
               var values = gainStageValues(pluginKey) {
                switch paramID {
                case GainStageValues.gainParamID: values.gainDb = engineValue
                case GainStageValues.panParamID:  values.pan = engineValue
                case GainStageValues.muteParamID: values.muted = engineValue >= 0.5
                default: break
                }
                mirrorGainStageValues(pluginKey, values)
            }
        }
    }

    private func plannedControlWrite(_ w: ControlRouter.Write) -> (PlannedControlWrite?, String) {
        switch (w.target, w.value) {
        case (.param(let id, let ref), .units(let v)):
            guard let o = find(id: id) else { return (nil, "target_not_found") }
            if o.isPicture { return (nil, "no_sound") }
            switch ref {
            case .volume:
                let n = Self.roundedVolume(v)
                return (PlannedControlWrite(write: w, value: n, changes: n != o.volume) { [self] in
                    updateVolume(id: id, volume: v)
                }, "")
            case .pan:
                let n = v.clamped(to: -1...1)
                return (PlannedControlWrite(write: w, value: n, changes: abs(n - o.pan) > 1e-6) { [self] in
                    updatePan(id: id, pan: v)
                }, "")
            case .send(let auxID):
                guard let s = o.sends.first(where: { $0.auxID == auxID }) else { return (nil, "target_not_found") }
                let n = v.clamped(to: sendMinDb...sendMaxDb)
                let cur = s.enabled ? s.levelDb : sendMinDb
                return (PlannedControlWrite(write: w, value: n, changes: abs(n - cur) > 1e-4) { [self] in
                    setSendLevel(from: id, to: auxID, levelDb: v)
                }, "")
            case .plugin(let key, let paramID):
                if let p = plannedPluginWrite(w, pluginKey: key, paramID: paramID, units: v) { return (p, "") }
                return (nil, "target_not_ready")
            case .chainInGain, .chainOutGain, .speed:
                return (nil, "legacy_target")
            case .videoEffect:
                return (nil, "not_mappable")
            }
        case (.stemPlugin(_, let key, let paramID), .units(let v)):
            if let p = plannedPluginWrite(w, pluginKey: key, paramID: paramID, units: v) { return (p, "") }
            return (nil, "target_not_ready")
        case (.objectSwitch(let id, let kind), .flag(let on)):
            guard let o = find(id: id) else { return (nil, "target_not_found") }
            switch kind {
            case .mute:
                return (PlannedControlWrite(write: w, value: on ? 1 : 0, changes: o.isMuted != on) { [self] in
                    setMute(id: id, on)
                }, "")
            case .solo:
                return (PlannedControlWrite(write: w, value: on ? 1 : 0, changes: soloedIDs.contains(id) != on,
                                            edits: false) { [self] in
                    setSoloHold(objectID: id, on)
                }, "")
            }
        default:
            return (nil, "mismatch")
        }
    }

    /// Lays the router's writes on their targets, and answers what became of each mapping, in the order the router gave.
    func applyControlWrites(_ writes: [ControlRouter.Write], key: ControlRouter.Key) -> [ControlEventBus.Outcome] {
        let rt = controlRuntime
        var outcomes: [UUID: ControlEventBus.Outcome] = [:]
        var planned: [PlannedControlWrite] = []

        for w in writes {
            if case .trigger = w.value {
                guard case .action(let action) = w.target else { continue }
                let r = rt.runAction?(action) ?? .refused("no_session")
                outcomes[w.mappingID] = .init(mappingID: w.mappingID, kind: .action, ran: r.ran, reason: r.reason,
                                              value: nil, action: action.id)
                continue
            }
            let (plan, reason) = plannedControlWrite(w)
            if let plan {
                planned.append(plan)
                if !plan.changes {
                    outcomes[w.mappingID] = .init(mappingID: w.mappingID, kind: .write, ran: false, reason: "unchanged",
                                                  value: plan.value, action: nil)
                }
            } else {
                outcomes[w.mappingID] = .init(mappingID: w.mappingID, kind: .write, ran: false, reason: reason,
                                              value: nil, action: nil)
            }
        }

        let changing = planned.filter(\.changes)
        if !changing.isEmpty {
            let now = ProcessInfo.processInfo.systemUptime
            let pressed = changing.contains { $0.edits && $0.write.isButton && !$0.write.isRelease }
            let sweeping = changing.contains { !$0.write.isButton }
            // The travel a hand is editing has laid its own point: what it moves goes back with it.
            let opens = rt.isRescaling ? false : pressed || (sweeping
                && rt.undo.opensPoint(key: key, now: now, pushCount: undoPushCount, depth: undoStack.count))
            // The activity index stays valid across writes that move no window: remember whether it is fresh NOW.
            let indexWasFresh = rt.activityItemsStamp == itemsWriteCount && rt.activityEpoch == controlMappingsEpoch
            if opens { pushUndo(); rt.undoPointsOpened += 1 }
            batchItemsMutation {
                for p in changing {
                    p.apply()
                    noteControlWrite(to: p.write.target)
                }
            }
            if changing.contains(where: \.edits) { isDirty = true }
            rt.writesApplied += changing.count
            if !rt.isRescaling, changing.contains(where: { $0.edits && !$0.write.isRelease }) {
                rt.undo.wrote(key: key, now: now, pushCount: undoPushCount, depth: undoStack.count)
            }
            if indexWasFresh {
                rt.activityItemsStamp = itemsWriteCount
                rt.activityAdopted += 1
            }
            for p in changing {
                outcomes[p.write.mappingID] = .init(mappingID: p.write.mappingID, kind: .write, ran: true, reason: nil,
                                                    value: p.value, action: nil)
            }
        }
        return writes.compactMap { outcomes[$0.mappingID] }
    }

    // MARK: Reading back (the API's `mapping.state` / `mapping.activity`)

    struct ControlMappingState {
        let mapping: ControlMapping
        let targetFound: Bool
        /// The source's device is plugged in (a key is always there).
        let sourceLive: Bool
        /// Active at the position asked about; false for an orphan or a source that is absent.
        let activeNow: Bool
        let lastControllerValue: Float?
        let synced: Bool?
        let engaged: Bool
        /// A key the app (or the system, or the computer keyboard) already uses: the mapping is inert (increment 8).
        let conflict: UserKeyDecision?
    }

    /// Every mapping's state at `t` (the head if nil), and where `t` came from.
    func controlMappingStates(at t: Double? = nil) -> (position: Double, source: String, states: [ControlMappingState]) {
        let rt = controlRuntime
        let head = controlPosition()
        let time = t ?? head.time
        let index = controlActivityIndex()
        _ = controlRouteTable()   // brings the key conflicts up to date
        let conflicts = rt.keyConflicts
        let states = controlMappings.map { m -> ControlMappingState in
            let key = controlKey(of: m.source)
            let found = controlTargetResolves(m.target)
            let conflict = conflicts[m.id]
            return ControlMappingState(
                mapping: m, targetFound: found, sourceLive: key != nil,
                activeNow: key != nil && conflict == nil && controlTargetIsActive(m.target, at: time, index: index),
                lastControllerValue: key.flatMap { rt.router.lastValue[$0] },
                synced: rt.router.synced[m.id],
                engaged: rt.router.engaged.contains(m.id),
                conflict: conflict)
        }
        return (time, t == nil ? head.kind : "given", states)
    }

    /// The marks of the visible marker rows, as the positions `nav.nextMarker` / `nav.prevMarker` walk through.
    func controlMarkerTimes() -> [Double] {
        Array(Set(visibleMarkerLanes.flatMap { $0.markers.map(\.time) })).sorted()
    }
    func nextMarkerTime(after t: Double) -> Double? { controlMarkerTimes().first { $0 > t + 1e-4 } }
    func previousMarkerTime(before t: Double) -> Double? { controlMarkerTimes().last { $0 < t - 1e-4 } }
}


// MARK: - Custom scripts (@see CustomScripts)

extension EditViewModel {

    /// Two sources name the same control (devices resolved against those there now).
    func sameControl(_ a: ControlSource, _ b: ControlSource) -> Bool {
        if case .osc(let x) = a, case .osc(let y) = b { return x == y }
        guard let ka = controlKey(of: a), let kb = controlKey(of: b) else { return false }
        return ka == kb
    }

    /// The running script a source is bound to, and the control name when it is a named one.
    func customScriptOwner(of source: ControlSource) -> (CustomScripts.Session, String?)? {
        let cs = CustomScripts.shared
        guard !cs.sessions.isEmpty else { return nil }
        for s in cs.sessions.values.sorted(by: { $0.folder < $1.folder }) where !s.stopping {
            guard let b = customScriptBindings[s.folder] else { continue }
            if let name = b.controlName(for: source, same: sameControl) { return (s, name) }
            switch source {
            case .midiCC(let d, _, _), .midiNote(let d, _, _):
                if let id = controlLiveDevice(d), b.devices.contains(where: { controlLiveDevice($0) == id }) { return (s, nil) }
            case .osc(let address):
                if b.takesOSC(address) { return (s, nil) }
            case .key:
                break
            }
        }
        return nil
    }

    /// What the running scripts hold, for the engine's filter: named MIDI controls, and whole devices.
    func customScriptClaims() -> (controls: [ControlSource], devices: [MidiDeviceRef]) {
        var controls: [ControlSource] = [], devices: [MidiDeviceRef] = []
        for s in CustomScripts.shared.sessions.values where !s.stopping {
            guard let b = customScriptBindings[s.folder] else { continue }
            controls += b.controls.values
            devices += b.devices
        }
        return (controls, devices)
    }

    /// Whether a mapping's source is held by a running script (the mapping is set aside meanwhile, its LED too).
    func controlMappingClaimedByScript(_ m: ControlMapping) -> Bool {
        customScriptOwner(of: m.source) != nil
    }

    /// A script started, stopped, or its bindings moved: the engine's filter follows at once.
    func controlClaimsChanged() {
        recompileControlMidiSnapshot()
    }

    /// Changes one script's binding (the sheet, the API): the project is modified.
    func editCustomScriptBinding(_ folder: String, _ change: (inout CustomScriptBinding) -> Void) {
        var b = customScriptBindings[folder] ?? CustomScriptBinding()
        change(&b)
        guard b != customScriptBindings[folder] else { return }
        customScriptBindings[folder] = b
        isDirty = true
    }

    /// The learn of a named control: the first MIDI note / CC (on a real device) or OSC message binds it. A release never
    /// does. True when the event was taken.
    func learnCustomScriptControl(_ event: ControlEvent) -> Bool {
        guard let target = CustomScripts.shared.learnTarget else { return false }
        if case .release = event.payload { return true }
        switch event.source {
        case .midiCC, .midiNote, .osc: break
        case .key: return false
        }
        editCustomScriptBinding(target.folder) { $0.controls[target.control] = event.source }
        CustomScripts.shared.stopLearning()
        return true
    }

    /// Sends a value 0…1 back to a control: a CC as value × 127, a note on at ≥ 0.5, an OSC address as a float.
    @discardableResult
    func sendToControlSource(_ source: ControlSource, value: Double) -> Bool {
        switch source {
        case .osc(let address):
            return OSCBridge.shared.send(address: address, args: [Float(value)])
        case .midiCC, .midiNote:
            guard let d = ControlFeedbackMath.device(of: source),
                  let m = ControlFeedbackMath.message(for: source, value: Int((value * 127).rounded())) else { return false }
            return sendMidi(toOutputNamed: d.name, status: m.status, data1: m.data1, data2: m.data2).delivered
        case .key:
            return false
        }
    }

    /// One raw message to the MIDI output named `name` (exact, then ignoring case).
    func sendMidi(toOutputNamed name: String, status: Int, data1: Int, data2: Int) -> (output: String?, delivered: Bool) {
        guard let engine else { return (nil, false) }
        let outs = engine.midiOutputDevices().compactMap { d -> (identifier: String, name: String)? in
            guard let i = d["identifier"], let n = d["name"] else { return nil }
            return (i, n)
        }
        guard let output = ControlFeedbackMath.outputIdentifier(forDeviceNamed: name, in: outs) else { return (nil, false) }
        return (output, engine.sendMidi(toOutput: output, status: Int32(status), data1: Int32(data1), data2: Int32(data2)))
    }
}
