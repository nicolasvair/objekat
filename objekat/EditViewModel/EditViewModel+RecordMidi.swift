import Foundation

// MARK: - MIDI recording zones (rec3-midi)
//
// A MIDI recording zone is a GROUP with a `recordMidiInput` (the counterpart of `recordInput`), recorded
// with the same transport button into the same kind of take: a child with handles, on the top lane, the
// previous takes muted or not by the zone's take mode, ONE undo. Where it differs:
//
//  - the source is a MIDI input the ENGINE lists (`midiInputs`), found again by id then by name;
//  - the zone may carry an INSTRUMENT (`SoundObject.instruments`, saved as `zoneInstruments`), put on the
//    group's own container like any group's: it plays the notes of the EMPTY clips below it, takes included.
//    A take is therefore always an empty clip (no instrument of its own). The armed zone owns a hidden track
//    the device is targeted at (`OBJEngineCore.setMidiZones:`) to capture, and that track plays nothing;
//  - a take is a `.midiClip` whose notes the engine hands over (`MidiTakePlanner` puts them in
//    beats relative to the take; a note before the take's start is a handle);
//  - no file: nothing to write in `samples/rec/`, so a MIDI-only recording does not need a saved project.

/// What the engine read off a MIDI zone's recording: the notes in seconds on the timeline.
struct RecordedMidi: Equatable {
    let zone: UUID
    let origin: Double
    let length: Double
    let notes: [MidiTakePlanner.RawNote]
    let expressions: [MidiExpressions.Raw]
    /// The controller played MPE: the notes hold their own curves.
    var mpe = false
}

extension RecordedMidi {
    /// The capture read as MPE; nil when it is not. `messages`: 16 bytes each, the time then the three bytes.
    init?(mpe messages: Data, zone: UUID, origin: Double, length: Double, known: Bool) {
        let list = messages.withUnsafeBytes { raw in
            stride(from: 0, to: raw.count - raw.count % 16, by: 16).map {
                Mpe.Message(at: raw.loadUnaligned(fromByteOffset: $0, as: Double.self), status: raw[$0 + 8], d1: raw[$0 + 9], d2: raw[$0 + 10])
            }
        }
        guard let read = Mpe.decode(list, end: origin + length, perSecond: 1, known: known) else { return nil }
        self.init(zone: zone, origin: origin, length: length,
                  notes: read.notes.map { .init(pitch: $0.pitch, start: $0.start, end: $0.end, velocity: $0.velocity, curves: $0.curves) },
                  expressions: read.shared.compactMap { m in
                      let (d1, d2) = (Int(m.d1), Int(m.d2))
                      switch m.kind {
                      case 0xA0: return .init(kind: .polyPressure(d1), time: m.at, value: d2)
                      case 0xB0: return .init(kind: .controller(d1), time: m.at, value: d2)
                      case 0xD0: return .init(kind: .channelPressure, time: m.at, value: d1)
                      default: return .init(kind: .pitchBend, time: m.at, value: d2 << 7 | d1)
                      }
                  }, mpe: true)
    }
}

extension EditViewModel {

    // MARK: The devices

    /// Reads the engine's list of MIDI inputs into `midiInputs`.
    func refreshMidiInputs() {
        guard let engine else { midiInputs = []; return }
        let list = engine.midiInputDevices().compactMap { d -> MidiInputInfo? in
            guard let id = d["id"] as? String else { return nil }
            return MidiInputInfo(id: id, name: d["name"] as? String ?? id,
                                 isVirtual: (d["virtual"] as? NSNumber)?.boolValue ?? false,
                                 enabled: (d["enabled"] as? NSNumber)?.boolValue ?? false,
                                 isComputerKeyboard: (d["computerKeyboard"] as? NSNumber)?.boolValue ?? false)
        }
        let ordered = MidiInputResolver.ordered(list)
        if ordered != midiInputs {
            MidiInputResolver.note(ordered)
            midiInputs = ordered
            recompileControlMidiSnapshot()      // a mapping finds its device again, or loses it (increment 2)
        }
        // Controller scripts follow their devices (launched on plugging in, stopped on unplugging).
        CustomScripts.shared.devicesChanged()
    }

    /// Listens to the engine's MIDI device list: refreshes it, re-arms the zones (the engine rebuilt its
    /// attachments) and re-checks which armed zones are still able to record. Idempotent.
    func installMidiHooks() {
        guard let engine else { return }
        engine.onMidiDevicesChanged = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshMidiInputs()
                self.armedGroupIDs = self.armedGroupIDs.filter { self.armRefusal(of: $0) == nil }
                self.syncMidiZones()
                self.syncGroupMonitors()    // a monitored zone waits for its device, and finds it again
                self.syncInputChains()      // a device that comes back finds its instrument again (E9)
            }
        }
        AudioDeviceStatus.shared.onSnapshotChange = { [weak self] in
            MainActor.assumeIsolated { self?.syncInputChains() }
        }
        refreshMidiInputs()
        installControlMidiHooks()
    }

    /// The present device `ref` stands for.
    func resolvedMidiInput(_ ref: MidiInputRef) -> MidiInputInfo? {
        MidiInputResolver.resolve(ref, in: midiInputs)
    }

    /// The name to show for a MIDI input: the present device's, else the one the project remembers.
    func midiInputName(_ ref: MidiInputRef) -> String {
        if let d = resolvedMidiInput(ref) { return d.displayName }
        if ref.name == MidiInputResolver.computerKeyboardInternalName { return KeyboardLayoutWatcher.shared.inputDisplayName }
        return ref.name.isEmpty ? L("midi.input.unnamed") : ref.name
    }

    /// The name to show for a source, audio or MIDI.
    func sourceName(_ source: RecordSource) -> String {
        switch source {
        case .audio(let ref): return inputName(ref)
        case .midi(let ref): return midiInputName(ref)
        }
    }

    /// Whether the source is there right now (the card has the input / the MIDI device is listed).
    func isRecordSourcePresent(_ source: RecordSource) -> Bool {
        switch source {
        case .audio(let ref): return isRecordInputPresent(ref)
        case .midi(let ref): return resolvedMidiInput(ref) != nil
        }
    }

    /// The loudest velocity played on each MIDI input since the last read (the engine clears it).
    func midiActivity() -> [String: Int] {
        (engine?.midiInputActivity() ?? [:]).mapValues { $0.intValue }
    }

    // MARK: The instrument's output on a MIDI input's meter (L10)

    /// The instrument of each listed MIDI input that has one: (device id, chain host, instrument id), in list order.
    func midiInputInstruments() -> [(device: String, host: UUID, instrument: UUID)] {
        midiInputs.compactMap { d in
            guard let key = midiChainKey(for: d), let chain = inputChains.midi[key], let inst = chain.instrument else { return nil }
            return (device: d.id, host: chain.hostID, instrument: inst.id)
        }
    }

    /// Asks the engine to measure the instruments of the MIDI inputs for `owner` (a view, or a script's read); an
    /// empty `ids` withdraws it. The engine measures the UNION of the owners' lists and keys the read on the plugin
    /// id, so one owner covers every host.
    func setMidiInstrumentMetering(owner: String, ids: [UUID]) {
        engine?.setMeteredPluginKeys(ids.map(\.uuidString), forOwner: owner)
    }

    /// The level (0...1 on `VUScale`) at the output of the instrument `device` is heard through; nil when it has no
    /// instrument, 0 when it has one but is not heard (nothing flows through the chain then; the row keeps the look of
    /// an input with an instrument). Reading EMPTIES the engine's peak hold.
    func midiInstrumentLevel(of device: MidiInputInfo, heard: Bool) -> Double? {
        guard let key = midiChainKey(for: device), let chain = inputChains.midi[key],
              let inst = chain.instrument else { return nil }
        guard heard else { return 0 }
        return pluginAudioLevel(objectID: chain.hostID, pluginID: inst.id)
    }

    /// What a drag that starts on `row` carries: when the row is part of the selection, every selected input
    /// (the MIDI ones first, in the order of the list, then the card's by channel); otherwise the row alone.
    /// The two lists share one gesture, so a selection holding both kinds is dragged whole.
    func draggedSources(startingFrom row: RecordSource) -> [RecordSource] {
        let inSelection: Bool
        switch row {
        case .audio(let r): inSelection = selectedRecordInputs.contains(r)
        case .midi(let m): inSelection = selectedMidiInputs.contains(m.id)
        }
        return inSelection ? selectedListInputs : [row]
    }

    // MARK: Capturing with the armed zones

    /// Tells the engine which MIDI zones are armed (zone + device), so that each one has the hidden track its
    /// device is targeted at, to capture the take. The track plays nothing: a zone's instrument lives on the
    /// group's own container and is heard through the take, never live (arming is not hearing).
    func syncMidiZones() {
        guard !isRecording, let engine else { return }
        var wanted: [[String: Any]] = []
        for id in Set(armedRecordZones) {
            guard let zone = find(id: id), let ref = zone.recordMidiInput,
                  let device = resolvedMidiInput(ref) else { continue }
            wanted.append(["zone": id.uuidString, "device": device.id])
        }
        engine.setMidiZones(wanted)
    }

    // MARK: Finishing

    /// The tempo the notes of a take are expressed against (`MidiNote` is in beats).
    private var recordingBPM: Double { tempo }

    /// The take a MIDI zone receives, as a model object: the notes in beats relative to the take's start
    /// (handles negative). A clip with no instrument of its own: the zone's plays the take. Nothing played = a clip with
    /// no note, still a take.
    func midiTakeObject(from midi: RecordedMidi, zone: SoundObject, plan: RecordTakePlanner.Plan) -> SoundObject {
        let bpm = recordingBPM
        let notes = MidiTakePlanner.notes(midi.notes, takeStart: plan.take.start, bpm: bpm) ?? []
        let lengthBeats = max(1.0, plan.take.duration * bpm / 60.0)
        var o = SoundObject(id: UUID(), startTime: plan.take.start, duration: plan.take.duration,
                            lane: plan.take.lane, kind: .midiClip(notes: notes, lengthBeats: lengthBeats))
        o.midiExpressions = MidiExpressions.lanes(midi.expressions, start: plan.take.start, bpm: bpm)
        o.mpe = midi.mpe
        return counted(o, in: tempoFrame(inside: zone.id))
    }
}

extension EditViewModel {

    /// The takes a MIDI zone receives from a capture made THROUGH a loop: one take per pass that
    /// crosses the zone's window (`plan`, `RecordLoopPlanner`), all looking through ONE shared sequence — what the
    /// keyboard played during the whole capture, `MidiTakePlanner.notes` taken ONCE, and what it
    /// sent besides (`MidiExpressions`), in beats from the capture's origin. A take is an ordinary empty-instrument `.midiClip`
    /// whose notes are only its window of the sequence (`MidiSequenceWindow`); the window resolves again when its
    /// edges move. nil when no pass gives a take; a pass where nothing was played is a clip with no note. The caller registers the
    /// sequence (`midiSequences`) when it keeps the takes.
    func midiLoopTakes(from midi: RecordedMidi, plan: RecordLoopPlanner.Plan, zone: UUID)
        -> (sequence: MidiSequence, objects: [SoundObject])? {
        let frame = tempoFrame(inside: zone)
        let bpm = recordingBPM
        guard !plan.takes.isEmpty else { return nil }
        let notes = MidiTakePlanner.notes(midi.notes, takeStart: midi.origin, bpm: bpm) ?? []
        let expressions = MidiExpressions.lanes(midi.expressions, start: midi.origin, bpm: bpm)
        let sequence = MidiSequence(id: UUID(), notes: notes, expressions: expressions.isEmpty ? nil : expressions)
        let perSecond = bpm / 60
        let objects = plan.takes.map { t -> SoundObject in
            let lengthBeats = max(1.0, t.duration * perSecond)
            var o = SoundObject(id: UUID(), startTime: t.start, duration: t.duration, lane: t.lane,
                                kind: .midiClip(notes: [], lengthBeats: lengthBeats))
            let ref = MidiSequenceRef(id: sequence.id, offsetBeats: t.sourceOffset * perSecond)
            let window = MidiSequenceWindow.notes(of: notes, offsetBeats: ref.offsetBeats,
                                                  lengthBeats: t.duration * perSecond, clipID: o.id)
            o.kind = .midiClip(notes: window, lengthBeats: lengthBeats)
            o.midiSequence = ref.signed(window)
            o.midiExpressions = MidiExpressions.window(expressions, offsetBeats: ref.offsetBeats,
                                                       lengthBeats: t.duration * perSecond)
            o.isMuted = !t.audible
            o.mpe = midi.mpe
            // Where the tempo varies, a pass is not worth the same crotchets as its neighbour: each take holds the capture for itself.
            if frame.map.constantBPM != tempo {
                o.kind = .midiClip(notes: Self.freshNoteIDs(MidiContentWindow.rebased(notes, by: ref.offsetBeats)), lengthBeats: lengthBeats)
                o.midiExpressions = MidiExpressions.shifted(expressions, by: ref.offsetBeats)
                o.midiSequence = nil
                return counted(o, in: frame)
            }
            return o
        }
        return (sequence, objects)
    }
}

extension MidiInputInfo {
    /// The name to SHOW — the one place that decides it (the Inputs panel, the synoptic's choices, the zones'
    /// names, the API): « All MIDI Ins » and the computer keyboard are localised, never shown under the
    /// internal name the engine gives them (the keyboard is named after the layout in use: « Clavier AZERTY »);
    /// any other device keeps its own.
    var displayName: String {
        if id == MidiInputResolver.allInputsID { return L("midi.all_inputs") }
        if isComputerKeyboard { return KeyboardLayoutWatcher.shared.inputDisplayName }
        return name
    }
}
