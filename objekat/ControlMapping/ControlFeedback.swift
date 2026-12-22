import Foundation

// MARK: - Feedback to the controller (MIDI mapping, step 2: the LED rings of a Midi Fighter Twister)
//
// A mapping with `feedback` on SENDS its target's value back to the control it listens to, on the device's output of the
// SAME NAME (a controller is one name for its input and its output: « Midi Fighter Twister » both ways). What is sent is
// the message the control itself sends, with the value the control would have to send to put the target where it is:
//
//   a CC        → the same CC on the same channel, 0…127 (a Twister's ring follows; its encoder, in absolute mode, then
//                 stands there too — the next turn moves on from the target's value, which makes a takeover moot);
//   a note      → a note-on on the same channel, velocity 127 (on) or 0 (off);
//   a button    → 127 when the target is ON (a mute engaged, a toggle at its max, a transport action whose state is on), 0
//                 otherwise — on a Twister's switch (CC on channel 2) that is the ring's active / inactive colour.
//
// Rules (decided 2026-12-11, step 2):
//  - SEVERAL mappings on one control: the first one in the mappings' order whose target is active speaks; none active →
//    0 (the ring goes dark: nothing under the head answers to this knob).
//  - Sent only when the 7-bit value CHANGES (per output, status and number), checked 20 times a second: a head that rolls
//    over automation, an undo, a load, a tab switch, a hand on the timeline — every one of them is caught the same way.
//  - Never sent from a key (a keyboard has no LED), never during a project load.
//  - Mappings inverted or with their own ends are sent through the same law the router reads (the inverse of it).
// Pure part here; the reading of the model and the sending in EditViewModel+ControlFeedback.

/// One message sent (or that would have been, had the output been found), for `mapping.feedback` and the tests.
struct ControlFeedbackRecord {
    var mappingID: UUID?
    var device: String
    var output: String?
    var status: Int
    var data1: Int
    var data2: Int
    var delivered: Bool
    var time: Double
}

/// What the feedback remembers while the app runs. Session only, never saved.
struct ControlFeedbackState {
    /// The destinations of the system, re-read every two seconds (a device plugged in is found without a callback).
    var outputs: [(identifier: String, name: String)] = []
    var outputsReadAt: Double = -.infinity
    /// The last value sent per « output | status | number »: what is sent again only if it changes.
    var lastSent: [String: Int] = [:]
    /// The project load seen last: a load, a tab switch or a new project sends everything again.
    var seenLoadToken = Int.min
    var log: [ControlFeedbackRecord] = []
    var sent = 0
    var undelivered = 0
    var ticks = 0
    /// Tests: a source whose device has no output of its name counts as DELIVERED (to an in-memory sink), so that the router
    /// can be checked moving on from the position the feedback gave. Session only, off by default.
    var testSink = false
    static let logCapacity = 512
}

enum ControlFeedbackMath {

    /// The 0…127 a CONTINUOUS mapping sends for a target standing at `units` (its own units): the inverse of the router's law.
    static func continuousValue(units: Float, mapping: ControlMapping) -> Int? {
        guard let b = ControlTargetLaw.bounds(of: mapping) else { return nil }
        let n = ControlTargetLaw.normalized(forUnits: units, min: b.min, max: b.max)
        let raw = mapping.invert ? 1 - n : n
        return Int((raw * 127).rounded())
    }

    /// The 0 / 127 a BUTTON mapping sends for a target that is ON or not.
    static func buttonValue(on: Bool) -> Int { on ? 127 : 0 }

    /// Whether a button mapped onto a parameter (a toggle or a momentary between `min` and `max`) shows ON: the target is
    /// nearer the end the press sends it to.
    static func buttonIsOn(units: Float, mapping: ControlMapping) -> Bool? {
        if mapping.target.isStageMute { return units >= 0.5 }
        guard let b = ControlTargetLaw.bounds(of: mapping) else { return nil }
        let n = ControlTargetLaw.normalized(forUnits: units, min: b.min, max: b.max)
        return (mapping.invert ? 1 - n : n) >= 0.5
    }

    /// The short message the source's control itself sends, carrying `value`. nil for a key.
    static func message(for source: ControlSource, value: Int) -> (status: Int, data1: Int, data2: Int)? {
        let v = Swift.min(Swift.max(value, 0), 127)
        switch source {
        case .midiCC(_, let ch, let number):
            return (0xB0 | ((ch - 1) & 0x0F), number & 0x7F, v)
        case .midiNote(_, let ch, let note):
            return (0x90 | ((ch - 1) & 0x0F), note & 0x7F, v >= 64 ? 127 : 0)
        case .key, .osc:
            return nil
        }
    }

    /// The device a source comes from (nil for a key).
    static func device(of source: ControlSource) -> MidiDeviceRef? {
        switch source {
        case .midiCC(let d, _, _), .midiNote(let d, _, _): return d
        case .key, .osc: return nil
        }
    }

    /// The output of the same name as the input device: exact first, then ignoring case and surrounding spaces.
    static func outputIdentifier(forDeviceNamed name: String, in outputs: [(identifier: String, name: String)]) -> String? {
        if let o = outputs.first(where: { $0.name == name }) { return o.identifier }
        let n = name.trimmingCharacters(in: .whitespaces).lowercased()
        return outputs.first { $0.name.trimmingCharacters(in: .whitespaces).lowercased() == n }?.identifier
    }
}
