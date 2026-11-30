import Foundation

// MARK: - The normalised control event (docs/plan_midi_mapping.md, 2.2 and 2.1)
//
// Whatever the source — a MIDI controller (increment 2), the computer keyboard (increment 8), later OSC, a serial
// port, a script — what travels from the source to the rest is ONE shape: a `ControlEvent`. It is the contract of the
// later steps of the external-control work, so it stays small and says nothing about where it came from beyond
// `source`.
//
//  - a CC is a VALUE (0…1, the 0…127 divided by 127; `raw` keeps the integer);
//  - a note or a key is a PRESS (with a velocity 0…1) or a RELEASE; a note-on of velocity 0 is already a release
//    when it reaches here (the engine's filter says `off`).
//
// Pure Foundation + the model's `ControlSource`: the file compiles alone beside `ControlMapping.swift`.

struct ControlEvent: Equatable {

    enum Payload: Equatable {
        /// A continuous value, 0…1.
        case value(Float)
        /// A button or a key going down; `velocity` 0…1 (1 for a key, which has none).
        case press(velocity: Float)
        /// A button or a key coming up.
        case release
    }

    let source: ControlSource
    let payload: Payload
    /// A monotonic clock (`ProcessInfo.systemUptime`'s): for a MIDI message, the moment it arrived on the thread that
    /// delivered it — not the moment the main thread got round to it.
    let timestamp: TimeInterval
    /// The integer the controller sent (0…127), for diagnostics and for a velocity; nil when there is none.
    let raw: Int?

    init(source: ControlSource, payload: Payload, timestamp: TimeInterval, raw: Int? = nil) {
        self.source = source
        self.payload = payload
        self.timestamp = timestamp
        self.raw = raw
    }
}

extension ControlEvent {

    /// A message the engine's MIDI filter consumed (`OBJEngineCore.onControlMidiEvents`): `{device, kind: "cc"|"on"|"off",
    /// channel 1…16, number 0…127, value 0…127, t}`. `deviceName` gives the name to carry in the source for a device id
    /// (the source also remembers it, for a project opened where the id differs). nil for anything malformed.
    init?(engine d: [String: Any], deviceName: (String) -> String) {
        guard let id = d["device"] as? String, let kind = d["kind"] as? String,
              let channel = (d["channel"] as? NSNumber)?.intValue, (1...16).contains(channel),
              let number = (d["number"] as? NSNumber)?.intValue, (0...127).contains(number),
              let value = (d["value"] as? NSNumber)?.intValue, (0...127).contains(value),
              let t = (d["t"] as? NSNumber)?.doubleValue else { return nil }
        let device = MidiDeviceRef(id: id, name: deviceName(id))
        switch kind {
        case "cc":
            self.init(source: .midiCC(device: device, channel: channel, number: number),
                      payload: .value(Float(value) / 127), timestamp: t, raw: value)
        case "on":
            self.init(source: .midiNote(device: device, channel: channel, note: number),
                      payload: .press(velocity: Float(value) / 127), timestamp: t, raw: value)
        case "off":
            self.init(source: .midiNote(device: device, channel: channel, note: number),
                      payload: .release, timestamp: t, raw: 0)
        default:
            return nil
        }
    }
}
