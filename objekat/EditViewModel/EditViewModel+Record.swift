import Foundation

// MARK: - The card's recording inputs, as the project keeps them
//
// The model (`RecordInputsConfig`) holds the pairs and the names; the engine only needs the pairs, to
// describe its devices (`OBJEngineCore.setAudioInputStereoPairs`, which is harmless while the inputs
// are closed: they will be described with these pairs when they open).
//
// Two doors, and the difference is the whole point:
//  - `setRecordInputs` is the LOAD door — a project opening, a tab restored, a new project. It
//    replaces the config and tells the engine. It never marks the project modified.
//  - `editRecordInputs` is the HAND's (and the API's) door. Outside the undo (@see
//    project_undo_convention: a setting of the session is not an edit of the matter), but the
//    project IS marked modified, so the names and pairs are written on the next save.

extension EditViewModel {

    func setRecordInputs(_ config: RecordInputsConfig) {
        if recordInputs != config { recordInputs = config }
        engine?.setAudioInputStereoPairs(config.pairs.map { NSNumber(value: $0) })
        dropUnlistedMonitors()
    }

    /// Changes the config through `change` (which answers whether it changed anything), pushes the
    /// pairs to the engine and marks the project modified. Returns whether anything changed.
    @discardableResult
    func editRecordInputs(_ change: (inout RecordInputsConfig) -> Bool) -> Bool {
        var next = recordInputs
        guard change(&next) else { return false }
        // The card the inputs are taken from: the input card chosen in the audio menu, else the output's own.
        if next.deviceName == nil {
            let snap = AudioDeviceStatus.shared.snapshot
            next.deviceName = snap.inputDeviceName ?? snap.name
        }
        recordInputs = next
        engine?.setAudioInputStereoPairs(next.pairs.map { NSNumber(value: $0) })
        dropUnlistedMonitors()
        syncInputChains()
        isDirty = true
        return true
    }
}

// MARK: - What the Inputs tab and the `input.*` commands do

extension EditViewModel {

    /// The card's channel count while its inputs are open, else 0.
    var recordChannelCount: Int {
        guard let engine, engine.audioInputsOpen() else { return 0 }
        return engine.audioInputChannelNames().count
    }

    /// The bound a pairing is checked against: the card's channel count while open, else a limit so
    /// wide that nothing is cut — the pairs are channel NUMBERS, and a pair the present card cannot
    /// hold is "absent", not forgotten (it comes back with a card that has the channels). Validation
    /// against the real card is `InputPairing.visibleInputs`'s job, at the moment it is listed.
    var recordChannelLimit: Int { recordChannelCount > 0 ? recordChannelCount : InputPairing.anyCard }

    /// A listening stops with its rectangle: a pair taken apart, an input that went into one.
    private func dropUnlistedMonitors() {
        guard recordChannelCount > 0 else { return }
        let listed = Set(visibleRecordInputs)
        for ref in monitoredInputs where !listed.contains(ref) { _ = engine?.setAudioInputMonitor(false, first: ref.first, count: ref.count) }
    }

    /// The name shown for an input: the one the project gave it, else "In 3" / "In 1-2".
    func inputName(_ ref: InputRef) -> String { inputName(ref, names: recordInputs.names) }

    /// The same among the names of a list or of a group: a pair with no name of its own shows its two inputs' (I-MID-08).
    func inputName(_ ref: InputRef, names: [String: String]) -> String {
        if let custom = names[ref.key] { return custom }
        if ref.isStereo {
            let two = ref.channels.map { InputRef(first: $0, count: 1) }
            if two.contains(where: { names[$0.key] != nil }) { return two.map { inputName($0, names: names) }.joined(separator: " + ") }
        }
        return ref.isStereo ? L("inputs.name.stereo", ref.first + 1, ref.first + 2)
                            : L("inputs.name.mono", ref.first + 1)
    }

    func renameInput(_ ref: InputRef, to name: String) {
        editRecordInputs { $0.rename(ref, to: name) }
    }

    /// The pairs are FIXED while a recording runs: the engine re-describes its input devices when they
    /// change, which stops the take and loses it. Same family of refusals as New / Open / a tab switch
    /// (@see `exportPinsActiveDocument`): the hand finds the entries greyed, the API answers
    /// `invalid_state`, and these three doors refuse whatever the caller (they return false, nothing moves).
    var inputPairsLocked: Bool { isRecording }

    /// Reads channels `first` and `first + 1` as ONE stereo input. Refused (false) during a recording.
    @discardableResult
    func pairInputs(first: Int) -> Bool {
        guard !inputPairsLocked else { return false }
        let limit = recordChannelLimit
        let changed = editRecordInputs { $0.pair(first, channelCount: limit) }
        if changed { purgeRecordInputSelection() }
        return changed
    }

    /// Refused (false) during a recording.
    @discardableResult
    func unpairInputs(first: Int) -> Bool {
        guard !inputPairsLocked else { return false }
        let changed = editRecordInputs { $0.unpair(first) }
        if changed { purgeRecordInputSelection() }
        return changed
    }

    /// Replaces every pair (the machine's door). Refused (false) during a recording.
    @discardableResult
    func setInputPairs(_ firsts: [Int]) -> Bool {
        guard !inputPairsLocked else { return false }
        let limit = recordChannelLimit
        let changed = editRecordInputs { $0.setPairs(firsts, channelCount: limit) }
        if changed { purgeRecordInputSelection() }
        return changed
    }

    /// Drops from the Inputs selection the inputs that are no longer listed (a pairing swallowed them, a
    /// pair was taken apart). The panel does the same on its poll; the model does it at the change, so a
    /// reader that is not on screen (⌘R, `input.selection`) never sees a ghost.
    func purgeRecordInputSelection() {
        guard !selectedRecordInputs.isEmpty else { return }
        let listed = Set(visibleRecordInputs)
        if !selectedRecordInputs.isSubset(of: listed) {
            selectedRecordInputs = selectedRecordInputs.intersection(listed)
        }
    }

    /// Opens the card's inputs. nil on success, otherwise why not.
    func enableRecordInputs() -> String? {
        guard let engine else { return "no engine" }
        let why = engine.openAudioInputs()
        AudioDeviceStatus.shared.inputAttempt(why)
        return why
    }

    /// Hears (or stops hearing) an input in the mix. nil on success, otherwise why not.
    func setInputMonitor(_ ref: InputRef, on: Bool) -> String? {
        guard let engine else { return "no engine" }
        if on, recordChannelCount > 0, !visibleRecordInputs.contains(ref) { return "no such input" }
        // The chain first when the input is about to be heard (no dry instant), after when it stops (E9).
        if on, let host = audioInputHostID(ref), inputChains.audio[ref.key]?.isEmpty == false { mountInputHost(host) }
        let why = engine.setAudioInputMonitor(on, first: ref.first, count: ref.count)
        syncInputChains()
        return why
    }

    /// Sets the LISTENING level of an input in dB, held to the synoptic's gain range (-24...+24). Hearing
    /// only: the recording is taken before it. The engine owns it, it is not saved. nil on success,
    /// otherwise why not.
    func setInputMonitorGain(_ ref: InputRef, db: Double) -> String? {
        guard let engine else { return "no engine" }
        let range = GainStageValues.gainRange
        let clamped = min(max(Float(db), range.lowerBound), range.upperBound)
        return engine.setAudioInputMonitorGain(clamped, first: ref.first, count: ref.count)
    }

    /// The listening level of an input in dB (0 until one was set).
    func inputMonitorGain(_ ref: InputRef) -> Double {
        Double(engine?.audioInputMonitorGainFirst(ref.first, count: ref.count) ?? 0)
    }

    /// The inputs being heard right now (the engine owns this; it is not saved).
    var monitoredInputs: [InputRef] {
        (engine?.audioInputMonitors() ?? []).compactMap { d in
            guard let f = d["first"]?.intValue, let c = d["count"]?.intValue else { return nil }
            return InputRef(first: f, count: c)
        }
    }

    /// What the tab lists, in the order of the channels, a pair in the place of its two inputs.
    var visibleRecordInputs: [InputRef] {
        InputPairing.visibleInputs(channelCount: recordChannelCount, pairs: recordInputs.pairs)
    }
}
