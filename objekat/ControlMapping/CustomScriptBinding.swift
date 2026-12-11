import Foundation

// MARK: - What a project ties a custom script to (@see CustomScripts)
//
// A custom script declares NAMES (`"controls": ["volume", "rec"]` in its manifest); the project says which real control
// each name is, learnt from the mapping window's Custom scripts sheet. The script's code then holds no device name and no
// CC number: change controller, learn again, nothing to edit. Beside the named controls, raw bindings hand the script
// EVERYTHING a whole MIDI device sends, or every OSC address under a prefix. Saved in the project (format 47, key
// `customScripts`, keyed by the script's folder name), outside the undo like the OSC settings.

struct CustomScriptBinding: Codable, Equatable {

    /// Switched on in the sheet. Off: never launched, whatever is plugged in.
    var enabled = false
    /// Named control → the real control (a MIDI CC / note of a device, or an OSC address).
    var controls: [String: ControlSource] = [:]
    /// Whole MIDI devices: their notes and CCs, all channels, go to the script (and the output of the same name is its).
    var devices: [MidiDeviceRef] = []
    /// OSC: an exact address (« /fader1 ») or a prefix ending in « / » or « * » (« /twister/* »).
    var oscPrefixes: [String] = []

    init() {}

    enum CodingKeys: String, CodingKey { case enabled, controls, devices, oscPrefixes }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        controls = try c.decodeIfPresent([String: ControlSource].self, forKey: .controls) ?? [:]
        devices = try c.decodeIfPresent([MidiDeviceRef].self, forKey: .devices) ?? []
        oscPrefixes = try c.decodeIfPresent([String].self, forKey: .oscPrefixes) ?? []
    }

    /// Whether an OSC address falls under one of the raw prefixes.
    func takesOSC(_ address: String) -> Bool {
        oscPrefixes.contains { Self.oscMatches(prefix: $0, address: address) }
    }

    static func oscMatches(prefix: String, address: String) -> Bool {
        var p = prefix
        if p.hasSuffix("*") { p.removeLast(); return address.hasPrefix(p) }
        if p.hasSuffix("/") { return address.hasPrefix(p) }
        return address == p
    }

    /// The name a learnt source answers to, if one does (`same` compares two sources, devices resolved by the caller).
    func controlName(for source: ControlSource, same: (ControlSource, ControlSource) -> Bool) -> String? {
        controls.sorted { $0.key < $1.key }.first { same($0.value, source) }?.key
    }
}
