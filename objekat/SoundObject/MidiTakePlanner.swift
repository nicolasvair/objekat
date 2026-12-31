import Foundation

// MARK: - What a MIDI recording becomes in a zone — the pure rules
//
// The engine hands over what the keyboard played as NOTES in absolute seconds on the timeline (a note still
// held at the stop is closed there). What a take stores of them is decided HERE:
//
//   - a note's timing is in BEATS relative to the take's start, at the project's tempo (`MidiNote`'s unit); a
//     note that begins BEFORE the take (the take is cropped to the zone's window, the capture is longer) has a
//     negative `startBeat` — a HANDLE, kept in the model and not played until the edge is pulled out;
//   - a note is as long as the key was held: the sustain pedal is one of the take's expressions (@see MidiExpressions);
//   - `shift` moves everything in time (a fixed correction, seconds; the engine already applies the output
//     latency, so the planner's own is 0);
//   - a recording with no note answers nil: the caller makes a clip with no note of it.
//
// A plain Foundation unit with no model behind it (tools/test_midi_take_planner.swift).

enum MidiTakePlanner {

    /// A note as the engine reports it: seconds on the timeline.
    struct RawNote: Equatable {
        var pitch: Int
        var start: Double
        var end: Double
        var velocity: Int
        /// Its own (MPE), in seconds from its start.
        var curves = Mpe.Curves()
    }

    /// The notes of the take, in beats relative to `takeStart`, ordered by start (then pitch); nil when the
    /// recording holds no note.
    /// - Parameter bpm: the project's tempo.
    static func notes(_ raw: [RawNote], takeStart: Double, bpm: Double, shift: Double = 0) -> [MidiNote]? {
        let valid = raw.filter { (0...127).contains($0.pitch) && $0.end >= $0.start }
        guard !valid.isEmpty, bpm > 0 else { return nil }

        let perSecond = bpm / 60
        let out = valid.map { n -> MidiNote in
            var m = MidiNote(pitch: n.pitch,
                     startBeat: (n.start + shift - takeStart) * perSecond,
                     lengthBeats: max(0.01, (n.end - n.start) * perSecond),
                     velocity: min(127, max(1, n.velocity)))
            m.curves = MidiNoteCurves(n.curves, scale: perSecond)
            m.curves.settle(&m.pitch)
            return m
        }
        return out.sorted { a, b in a.startBeat != b.startBeat ? a.startBeat < b.startBeat : a.pitch < b.pitch }
    }
}
