// The velocity bars under a piano roll (`Shared/MidiVelocityBand.swift`, I-MID-02), asserted with no screen.
//
//     swiftc -parse-as-library ../objekat/Shared/MidiVelocityBand.swift test_midi_velocity_band.swift -o /tmp/mvb && /tmp/mvb

import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FAIL  ") + what); if !ok { failures += 1 } }

@main struct Runner { static func main() {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()
    let bars = [MidiVelocityBand.Bar(id: a, beat: 0, velocity: 100), .init(id: b, beat: 1, velocity: 40),
                .init(id: c, beat: 1, velocity: 110), .init(id: d, beat: 2, velocity: 64)]
    func at(_ beat: Double, _ v: Int, _ sel: Set<UUID> = []) -> UUID? {
        MidiVelocityBand.bar(at: beat, value: v, reach: 0.2, among: bars, selected: sel)?.id
    }
    check(at(0.1, 0) == a, "the nearest bar, whatever the height")
    check(at(0.5, 100) == nil, "none far from every note")
    check(at(1.05, 100) == c && at(1.05, 30) == b, "a chord: the one whose top is nearest")
    check(at(1.05, 100, [b]) == b, "a chord: the selected one first")
    check(MidiVelocityBand.moved([a: 100, b: 40], by: 50) == [a: 127, b: 90], "carried together, held at 127")
    check(MidiVelocityBand.moved([a: 100, b: 40], by: 0) == [a: 100, b: 40], "and back where they were")
    check(MidiVelocityBand.moved([b: 40], by: -60) == [b: 0], "never under 0")
    let ramp = MidiVelocityBand.drawn(from: (0, 20), to: (2, 100), reach: 0, over: bars)
    check(ramp == [a: 20, b: 60, c: 60, d: 100], "a line drawn: each bar at its height")
    check(MidiVelocityBand.drawn(from: (2, 100), to: (0, 20), reach: 0, over: bars) == ramp, "the same drawn backwards")
    check(MidiVelocityBand.drawn(from: (1, 5), to: (1, 77), reach: 0.1, over: bars) == [b: 77, c: 77], "a still hand: its own height")
    exit(failures == 0 ? 0 : 1)
} }
