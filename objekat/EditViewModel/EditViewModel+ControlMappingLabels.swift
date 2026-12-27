import Foundation

// MARK: - What a mapping is called (docs/plan_midi_mapping.md, 1.1 — increments 5 and 6)
//
// The words the « MIDI mapping » window and `mapping.learn.status` use for a source and for a function: « Twister · ch 1 ·
// CC 20 », « Kick 03 · Volume », « Stem Drums · Gain stage · Gain », « Action · Play / stop ». Pure reading of the model
// (no engine call but the plugin's parameter names, which are cached): safe to call while drawing a row.
//
// A target is returned in TWO parts, the owner and the function, because the window draws them in two weights; the
// one-line form (`controlTargetLabel`) joins them with « · » and is what a script reads.

extension EditViewModel {

    // MARK: Source

    private static let noteNames = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]

    /// A MIDI note number as the piano roll names it: 60 is C4, 0 is C-1.
    static func midiNoteName(_ note: Int) -> String {
        "\(noteNames[((note % 12) + 12) % 12])\(note / 12 - 1)"
    }

    /// The device's name as a person knows it: the name recorded with the mapping, the id when there is none.
    func controlDeviceName(_ ref: MidiDeviceRef) -> String {
        if let live = controlLiveDevice(ref), let info = midiInputs.first(where: { $0.id == live }), !info.name.isEmpty {
            return info.name
        }
        return ref.name.isEmpty ? ref.id : ref.name
    }

    /// « Twister · ch 1 · CC 20 » — « Twister · ch 1 · Note C4 » — « ⌥F5 ».
    func controlSourceLabel(_ source: ControlSource) -> String {
        switch source {
        case .midiCC(let device, let channel, let number):
            return L("mapping.source.cc", controlDeviceName(device), channel, number)
        case .midiNote(let device, let channel, let note):
            return L("mapping.source.note", controlDeviceName(device), channel, Self.midiNoteName(note))
        case .key(let chord):
            return chord.display.isEmpty ? L("mapping.source.keyCode", Int(chord.keyCode)) : chord.display
        case .osc(let address):
            return L("mapping.source.osc", address)
        }
    }

    // MARK: Target

    /// The name of a plugin of `plugins` (a chain, the branches of parallel blocks included), nil when it is not there.
    private func controlPluginName(_ key: UUID, in plugins: [ObjectPlugin]) -> String? {
        Self.findPlugin(key, in: plugins).map(\.name)
    }

    private func controlParamName(_ pluginKey: UUID, _ paramID: String) -> String {
        pluginParamInfos(pluginKey)[paramID]?.name ?? paramID
    }

    /// What a function is called, in two parts: whose it is (an object's or a bus's name; empty for an action) and what it
    /// is (« Volume », « Send → Reverb », « Pro-Q 3 · Freq 1 », « Play / stop »). A target the project no longer holds
    /// answers a « not found » owner.
    func controlTargetParts(_ target: ControlTarget) -> (owner: String, what: String) {
        let missing = L("mapping.target.missing")
        switch target {
        case .param(let id, let ref):
            guard let o = find(id: id) else { return (missing, controlRefLabel(ref, plugins: [])) }
            let plugins = o.plugins + o.instruments
            return (displayName(of: o), controlRefLabel(ref, plugins: plugins))
        case .stemPlugin(let stemID, let key, let paramID):
            guard let stem = stems.first(where: { $0.id == stemID }) else {
                return (missing, controlParamName(key, paramID))
            }
            let plugin = controlPluginName(key, in: stem.plugins)
            let what = [plugin, controlParamName(key, paramID)].compactMap { $0 }.joined(separator: " · ")
            return (stem.name, what)
        case .objectSwitch(let id, let kind):
            let what = kind == .solo ? L("mapping.target.solo") : L("mapping.target.mute")
            return (find(id: id).map { displayName(of: $0) } ?? missing, what)
        case .action(let action):
            return ("", controlActionLabel(action))
        }
    }

    private func controlRefLabel(_ ref: ParamRef, plugins: [ObjectPlugin]) -> String {
        switch ref {
        case .volume:                        return L("mapping.target.volume")
        case .pan:                           return L("mapping.target.pan")
        case .chainInGain, .chainOutGain, .speed:    return L("mapping.target.gain")
        case .videoEffect(_, let key):               return key
        case .send(let auxID):
            let aux = find(id: auxID).map { displayName(of: $0) } ?? L("mapping.target.missing")
            return L("mapping.target.send", aux)
        case .plugin(let key, let paramID):
            let plugin = controlPluginName(key, in: plugins)
            return [plugin, controlParamName(key, paramID)].compactMap { $0 }.joined(separator: " · ")
        }
    }

    /// The one-line form: « Kick 03 · Volume », « Play / stop ».
    func controlTargetLabel(_ target: ControlTarget) -> String {
        let p = controlTargetParts(target)
        return p.owner.isEmpty ? p.what : p.owner + " · " + p.what
    }

    /// An action's name; one this build does not know keeps its id (it is in the file, inert).
    func controlActionLabel(_ action: MappableAction) -> String {
        switch action {
        case .transportPlayStop: return L("mapping.action.transport.playStop")
        case .transportPlay:     return L("mapping.action.transport.play")
        case .transportStop:     return L("mapping.action.transport.stop")
        case .transportPause:    return L("mapping.action.transport.pause")
        case .transportRecord:   return L("mapping.action.transport.record")
        case .transportLoop:     return L("mapping.action.transport.loop")
        case .transportToStart:  return L("mapping.action.transport.toStart")
        case .navNextMarker:     return L("mapping.action.nav.nextMarker")
        case .navPrevMarker:     return L("mapping.action.nav.prevMarker")
        case .navZoomIn:         return L("mapping.action.nav.zoomIn")
        case .navZoomOut:        return L("mapping.action.nav.zoomOut")
        case .navScrollLeft:     return L("mapping.action.nav.scrollLeft")
        case .navScrollRight:    return L("mapping.action.nav.scrollRight")
        case .unknown(let id):   return L("mapping.action.unknown", id)
        }
    }
}
