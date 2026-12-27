import Foundation

/// The velocities under the notes of a piano roll, one bar per note (I-MID-02): which bar the hand holds, and what its
/// gestures write. Pure: asserted by `tools/test_midi_velocity_band.swift`.
enum MidiVelocityBand {
    struct Bar: Equatable { let id: UUID; let beat: Double; let velocity: Int }

    /// The bar under the hand at `beat`, within `reach` beats. Several notes on one beat: a selected one first, then the
    /// one whose top is nearest the hand (`value`).
    static func bar(at beat: Double, value: Int, reach: Double, among bars: [Bar], selected: Set<UUID>) -> Bar? {
        let near = bars.filter { abs($0.beat - beat) <= reach }
        guard let closest = near.map({ abs($0.beat - beat) }).min() else { return nil }
        let there = near.filter { abs($0.beat - beat) <= closest + 1e-6 }
        let pool = there.contains { selected.contains($0.id) } ? there.filter { selected.contains($0.id) } : there
        return pool.min { abs($0.velocity - value) < abs($1.velocity - value) }
    }

    /// The bars carried by `delta`, each held at 0…127 from where IT started: the differences come back when the hand does.
    static func moved(_ origs: [UUID: Int], by delta: Int) -> [UUID: Int] {
        origs.mapValues { min(127, max(0, $0 + delta)) }
    }

    /// The pencil from one place of the hand to the next: every bar crossed takes the height of the line at its beat.
    static func drawn(from a: (beat: Double, value: Double), to b: (beat: Double, value: Double), reach: Double, over bars: [Bar]) -> [UUID: Int] {
        let (l, r) = a.beat <= b.beat ? (a, b) : (b, a)
        var out: [UUID: Int] = [:]
        for bar in bars where bar.beat >= l.beat - reach && bar.beat <= r.beat + reach {
            let f = r.beat - l.beat < 1e-9 ? nil : min(1, max(0, (bar.beat - l.beat) / (r.beat - l.beat)))
            let v = f.map { l.value + (r.value - l.value) * $0 } ?? b.value
            out[bar.id] = min(127, max(0, Int(v.rounded())))
        }
        return out
    }
}
