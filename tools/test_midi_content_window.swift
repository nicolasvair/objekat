// MidiContentWindow — a MIDI clip is a window on all the notes it holds: the shift of a cut, the join, the
// anchored loop, asserted with no screen and no engine.
//
//     swiftc -parse-as-library ../objekat/Shared/LoopRetrim.swift ../objekat/SoundObject/MidiSequenceWindow.swift ../objekat/SoundObject/MidiExpressions.swift \
//         ../objekat/SoundObject/MidiContentWindow.swift test_midi_content_window.swift -o /tmp/tmcw && /tmp/tmcw
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

struct MidiNote: Identifiable, Codable, Equatable {
    var id = UUID()
    var pitch: Int
    var startBeat: Double
    var lengthBeats: Double
    var velocity: Int = 100
    var disabled = false
    init(id: UUID = UUID(), pitch: Int, startBeat: Double, lengthBeats: Double, velocity: Int = 100) {
        self.id = id; self.pitch = pitch; self.startBeat = startBeat
        self.lengthBeats = lengthBeats; self.velocity = velocity
    }
}

typealias W = MidiContentWindow
var fails: [String] = []
var total = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if !ok { fails.append(name); print("FAIL  \(name)  \(detail)") }
}
func near(_ a: Double, _ b: Double, _ e: Double = 1e-9) -> Bool { abs(a - b) < e }
func note(_ p: Int, _ s: Double, _ l: Double = 0.5) -> MidiNote { MidiNote(pitch: p, startBeat: s, lengthBeats: l) }
func places(_ n: [MidiNote]) -> [String] {
    n.map { String(format: "%d@%.4f+%.4f", $0.pitch, $0.startBeat, $0.lengthBeats) }.sorted()
}

@main
struct Main {
    static func main() {
        let eight = (0..<8).map { note(60 + $0, Double($0)) }

        // MARK: a cut, then its join
        for cut in [4.0, 3.25, 0.5, 7.9] {
            let right = W.rebased(eight, by: cut)
            check("cut at \(cut): the right half holds all", right.count == 8)
            let back = W.joined(eight, lengthA: cut, right, offsetB: cut)
            check("cut at \(cut), joined: the original exactly", places(back) == places(eight), "\(places(back))")
        }
        let held = [note(60, 1, 5)]
        check("a note cut through is whole again",
              places(W.joined(held, lengthA: 3, W.rebased(held, by: 3), offsetB: 3)) == places(held))

        // MARK: join of two strangers
        let gap = W.joined([note(60, 0, 9), note(61, 5)], lengthA: 4, [note(70, -1), note(71, 0), note(72, 9)], offsetB: 6)
        check("a gap: a's end cuts its ringing note, what the junction masked goes, b's outer mask stays",
              places(gap) == places([note(60, 0, 4), note(71, 6), note(72, 15)]), "\(places(gap))")
        let lap = W.joined([note(60, 0), note(61, 3)], lengthA: 4, [note(70, 0), note(71, 1)], offsetB: 2)
        check("an overlap: every note shown stays", places(lap) == places([note(60, 0), note(61, 3), note(70, 2), note(71, 3)]))
        let outer = W.joined([note(60, -2), note(61, 0)], lengthA: 4, [note(70, 0)], offsetB: 4)
        check("what a masks behind its left edge stays masked", outer.contains { $0.startBeat == -2 })

        // MARK: the loop — what is heard at an instant must not change when an edge or a cut moves the window
        func heard(_ notes: [MidiNote], _ i: Double, _ o: Double, at t: Double) -> Set<Int> {
            let w = W.engineLoop(loopIn: i, loopOut: o)
            let p = w.start + (t + w.phase).truncatingRemainder(dividingBy: w.end - w.start)
            return Set(W.patternNotes(notes, loopIn: i, loopOut: o)
                .filter { $0.startBeat <= p + 1e-9 && p + 1e-9 < $0.startBeat + $0.lengthBeats }.map(\.pitch))
        }
        for (i, o) in [(0.0, 2.0), (1.0, 4.0), (-0.5, 2.5)] {
            for d in [0.3, 1.0, 2.0, 5.7, -0.4, -3.0] {
                guard let a = W.anchoredLoop(loopIn: i, loopOut: o, shift: d) else { check("anchored", false); continue }
                check("IN \(i) shift \(d): IN in ]−P, 0]", a.loopIn <= 0 && a.loopIn > -(o - i) && near(a.loopOut - a.loopIn, o - i))
                let moved = W.rebased(eight, by: a.noteShift)
                var same = true
                for k in 0..<97 {
                    let t = max(0, d) + Double(k) * 0.1234
                    if heard(eight, i, o, at: t) != heard(moved, a.loopIn, a.loopOut, at: t - d) { same = false }
                }
                check("IN \(i) shift \(d): the same notes at the same instants", same)
            }
        }
        let cross = W.patternNotes([note(60, -1, 2), note(61, 3)], loopIn: -0.5, loopOut: 2.5)
        check("pattern: a note crossing IN starts on it, one past OUT is out",
              places(cross) == places([note(60, 0, 1.5)]), "\(places(cross))")
        check("no period, no loop", W.anchoredLoop(loopIn: 1, loopOut: 1, shift: 1) == nil)

        // MARK: what is shown
        check("shows: start in, end out", W.shows(note(60, 0), lengthBeats: 4) && !W.shows(note(60, 4), lengthBeats: 4)
              && !W.shows(note(60, -0.1), lengthBeats: 4))

        // MARK: a take gives back the whole capture
        let seq = MidiSequence(id: UUID(), notes: eight)
        let w = MidiSequenceWindow.notes(of: eight, offsetBeats: 2, lengthBeats: 3, clipID: UUID())
        let ref = MidiSequenceRef(id: seq.id, offsetBeats: 2).signed(w)
        let all = MidiSequenceWindow.absorbed(ref: ref, current: w, sequence: seq)
        check("absorbed: the whole capture, in the clip's frame, no duplicate", places(all) == places(W.rebased(eight, by: 2)))
        check("absorbed: the notes it had keep their ids", Set(w.map(\.id)).isSubset(of: Set(all.map(\.id))))
        let copy = w.map { note($0.pitch, $0.startBeat, $0.lengthBeats) }
        check("absorbed: a copy (fresh ids) doubles nothing",
              MidiSequenceWindow.absorbed(ref: ref.signed(copy), current: copy, sequence: seq).count == 8)

        print(fails.isEmpty ? "ALL PASS (\(total))" : "\(fails.count) FAILED of \(total)")
        exit(fails.isEmpty ? 0 : 1)
    }
}
