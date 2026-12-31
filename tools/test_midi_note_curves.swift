// The curves of one MIDI note (@see MidiNoteCurves): order, range, frame, file.
//
//     swiftc -parse-as-library @sound_object.files test_midi_note_curves.swift -o /tmp/tmnc && /tmp/tmnc
import Foundation

@main struct Main {
    static func main() throws {
        var failed = 0
        func check(_ label: String, _ ok: Bool) { print(ok ? "ok    \(label)" : "FAIL  \(label)"); if !ok { failed += 1 } }
        var n = MidiNote(pitch: 60, startBeat: 1, lengthBeats: 2)
        check("no curve, no key", !String(decoding: try JSONEncoder().encode(n), as: UTF8.self).contains("bend"))
        n.curves.bend = MidiNoteCurves.clean([.init(t: 1, v: 99), .init(t: -0.5, v: -2, c: 0.5), .init(t: .nan, v: 0)], .bend)
        n.curves.timbre = MidiNoteCurves.clean([.init(t: 0, v: 1.5)], .timbre)
        check("in order, in range, finite", n.curves.bend.map(\.t) == [-0.5, 1] && n.curves.bend.map(\.v) == [-2, 48] && n.curves.timbre[0].v == 1)
        check("the file gives it back", try JSONDecoder().decode(MidiNote.self, from: JSONEncoder().encode(n)) == n)
        check("a note of before reads with none", try JSONDecoder().decode(MidiNote.self, from: Data(#"{"pitch":60,"startBeat":0,"lengthBeats":1}"#.utf8)).curves.isEmpty)
        check("an incomplete point is left out", MidiNoteCurves.points(flat: [0, 1, 0, 2, 3], .bend).count == 1)
        var m = n
        m.curves.rebase(by: 0.25)
        check("the left edge pulled in: the curve stays where it was", m.curves.bend.map(\.t) == [-0.75, 0.75])
        m.curves.rebase(by: -0.25)
        check("... and back", m == n)
        m.curves.scale(by: 2)
        check("stretched, curvature kept", m.curves.bend.map(\.t) == [-1, 2] && m.curves.bend[0].c == 0.5)
        func settled(_ pitch: Int, _ points: [AutomationPoint]) -> (Int, [Float], Bool) {
            var p = pitch, c = MidiNoteCurves(bend: points)
            let moved = c.settle(&p)
            return (p, c.bend.map { ($0.v * 100).rounded() / 100 }, moved)
        }
        check("the number follows the start of the curve, the pitch heard stays", settled(60, [.init(t: 0, v: 2.2), .init(t: 1, v: -1)]) == (62, [0.2, -3], true))
        check("a quarter tone away: nothing", settled(60, [.init(t: 0, v: 0.5), .init(t: 1, v: 7)]) == (60, [0.5, 7], false))
        check("the start is read between two points", settled(60, [.init(t: -1, v: 0), .init(t: 1, v: -4)]) == (58, [2, -2], true))
        check("out of the range of the bend: the number stays", settled(60, [.init(t: 0, v: 3), .init(t: 1, v: -47)]) == (60, [3, -47], false))
        check("... or of the keyboard", settled(126, [.init(t: 0, v: 3)]) == (126, [3], false))
        check("no curve, nothing", settled(60, []) == (60, [], false))
        let seq = MidiSequenceWindow.notes(of: [n], offsetBeats: 0.5, lengthBeats: 4, clipID: UUID())
        check("a take's window keeps the curves", seq.count == 1 && seq[0].curves == n.curves && seq[0].id != n.id && seq[0].startBeat == 0.5)
        var o = SoundObject(startTime: 0, duration: 1, lane: 0, label: "m", kind: .midiClip(notes: [n], lengthBeats: 4))
        o.mpe = true
        check("the object in the file", try JSONDecoder().decode(SoundObject.self, from: JSONEncoder().encode(o)).mpe)
        o.scaleMidiBeats(by: 2)
        check("beats counted again: curves too", o.midiNotes[0].curves.bend.map(\.t) == [-1, 2])
        print(failed == 0 ? "ALL PASS" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)
    }
}
