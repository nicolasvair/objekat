// The expressions of a MIDI clip — the pure unit `MidiExpressions`.
//
//     swiftc -parse-as-library ../objekat/SoundObject/MidiExpressions.swift test_midi_expressions.swift -o /tmp/tme && /tmp/tme
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails = 0, total = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> Any = "") {
    total += 1
    if !ok { fails += 1; print("FAIL  \(name)   \(detail())") }
}

@main
enum Run {
    typealias E = MidiExpressions
    static func flat(_ l: MidiExpressionLane?) -> [Double] { (l?.points ?? []).flatMap { [($0.beat * 1e6).rounded() / 1e6, Double($0.value)] } }

    static func main() {
        for k in [MidiExpressionKind.controller(1), .controller(127), .pitchBend, .channelPressure, .polyPressure(60)] {
            check("the code round-trips: \(k.code)", MidiExpressionKind(code: k.code) == k)
        }
        check("unknown codes refused", ["cc128", "cc", "poly-1", "x"].allSatisfy { MidiExpressionKind(code: $0) == nil })

        // Recording, 120 bpm: 2 beats a second, from t = 10.
        func cc(_ t: Double, _ v: Int, _ n: Int = 1) -> E.Raw { .init(kind: .controller(n), time: t, value: v) }
        var l = E.lanes([cc(10, 5), cc(10.5, 5), cc(11, 9), cc(11.002, 10), cc(11.004, 12), cc(9, 3)], start: 10, bpm: 120)
        check("sorted, repeats dropped, thinned onto the last value, the handle negative", flat(l[0]) == [-2, 3, 0, 5, 2, 12], flat(l[0]))
        l = E.lanes([cc(10, 0, 64), cc(10.001, 127, 64), cc(10.002, 0, 64)], start: 10, bpm: 120)
        check("a pedal is never thinned", l[0].points.count == 3)
        l = E.lanes([cc(10, 4), cc(11, 9), cc(11.001, 4)], start: 10, bpm: 120)
        check("a bump thinned away leaves no repeat", flat(l[0]) == [0, 4], flat(l[0]))
        l = E.lanes([cc(10, 1), .init(kind: .pitchBend, time: 10, value: 99999), cc(10, 1, 2)], start: 10, bpm: 120)
        check("one lane per kind, in order, bounded", l.map(\.kind.code) == ["bend", "cc1", "cc2"] && l[0].points[0].value == 16383)

        let a = [MidiExpressionLane(kind: .pitchBend, points: [.init(beat: 0, value: 8192), .init(beat: 2, value: 9000), .init(beat: 5, value: 8192)])]
        check("shifted: the points behind the edge are kept", flat(E.shifted(a, by: 3)[0]) == [-3, 8192, -1, 9000, 2, 8192])
        check("shifted back: as it was", flat(E.shifted(E.shifted(a, by: 3), by: -3)[0]) == flat(a[0]))
        let cut = E.split(a, atBeat: 3)
        check("cut: the left its points, the right starts at the value in force",
              flat(cut.left[0]) == [0, 8192, 2, 9000] && flat(cut.right[0]) == [0, 9000, 2, 8192], cut)
        check("cut on a point: it goes right, once", flat(E.split(a, atBeat: 2).right[0]) == [0, 9000, 3, 8192])
        check("cut then joined: what was there", flat(E.joined(cut.left, cut.right, atBeat: 3)[0]) == flat(a[0]),
              E.joined(cut.left, cut.right, atBeat: 3))
        check("joined to a clip with nothing: the bend rests", flat(E.joined(cut.left, [], atBeat: 3)[0]) == [0, 8192, 2, 9000, 3, 8192])
        let held = E.joined(a, lengthA: 3, E.shifted(a, by: 3), atBeat: 3)
        check("joined, the two halves masking each other: what was there", flat(held[0]) == flat(a[0]), held)
        check("joined over a silence: rests at the end of the first", flat(E.joined(a, lengthA: 3, cut.right, atBeat: 4)[0])
              == [0, 8192, 2, 9000, 3, 8192, 4, 9000, 6, 8192], E.joined(a, lengthA: 3, cut.right, atBeat: 4))
        check("window", flat(E.window(a, offsetBeats: 1, lengthBeats: 3)[0]) == [0, 8192, 1, 9000])
        check("a window before the first point of a lane has no lane", E.window([.init(kind: .pitchBend, points: [.init(beat: 9, value: 1)])],
                                                                                offsetBeats: 0, lengthBeats: 3).isEmpty)

        let p = E.played(E.shifted(a, by: 3), from: 0, to: 1.5)
        check("played: the value in force at the edge, the rest before the end", flat(p[0]) == [0, 9000, 1.498, 8192], flat(p[0]))
        check("played: at rest at the end, nothing added", flat(E.played(a, from: 0, to: 8)[0]) == flat(a[0]))
        check("played: a volume is left where it is",
              flat(E.played([.init(kind: .controller(7), points: [.init(beat: 1, value: 80)])], from: 0, to: 4)[0]) == [1, 80])
        check("played: a pedal is released", flat(E.played([.init(kind: .sustain, points: [.init(beat: 1, value: 127)])], from: 0, to: 4)[0])
              == [1, 127, 3.998, 0])
        check("played: the pattern of a loop", flat(E.played(a, from: 3, to: 6)[0]) == [3, 9000, 5, 8192])

        let data = try! JSONEncoder().encode(a)
        check("JSON round-trip", try! JSONDecoder().decode([MidiExpressionLane].self, from: data) == a, String(data: data, encoding: .utf8)!)
        check("an unknown kind throws (the reader drops it)",
              (try? JSONDecoder().decode(MidiExpressionLane.self, from: Data(#"{"kind":"zz","points":[]}"#.utf8))) == nil)

        print("\(total - fails)/\(total) OK")
        exit(fails == 0 ? 0 : 1)
    }
}
