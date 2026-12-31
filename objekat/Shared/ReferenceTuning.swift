import Foundation

// MARK: - The reference of a project, and what follows it (spec M-MID-39 to 44)
//
// One or several MPE clips dictate the heights; the notes of the clips that follow take theirs from the chord the reference plays
// where they start. Nothing is written: the correction is found again from the document, for the engine and for the eye.
//
// Three rules, each on its own here: WHEN a content plays (`TimePass`), WHICH chord holds then (`ReferenceTuning`), and WHERE each of
// the twelve degrees sounds with it (`ChordFit`). Pure: `tools/test_reference_tuning.swift`.

/// What an MPE clip is to the tuning of the project. None = free.
nonisolated enum TuningRole: String, Codable, Sendable { case reference, follows }

/// A stretch of the timeline on which a content plays straight on: its own time + `shift` = the timeline, on [from, to).
nonisolated struct TimePass: Equatable, Sendable {
    var shift: Double
    var from: Double
    var to: Double

    static let whole = TimePass(shift: 0, from: -.infinity, to: .infinity)
    /// Past that, the last one goes on.
    static let most = 20_000

    /// The same content seen through a window [start, end) that may loop: a bounded group, or a clip. `loop`: IN and OUT from `start`.
    /// The left edge plays IN; an IN before the edge starts in the middle of a turn (the engine's own rule, `Fold` in map.rs).
    static func through(_ outer: [TimePass], start: Double, end: Double, loop: (from: Double, to: Double)? = nil) -> [TimePass] {
        var out: [TimePass] = []
        for o in outer {
            let lo = max(o.from, start + o.shift), hi = min(o.to, end + o.shift)
            guard hi > lo else { continue }
            guard let loop, loop.to - loop.from > 1e-3, lo.isFinite, hi.isFinite else { out.append(.init(shift: o.shift, from: lo, to: hi)); continue }
            let per = loop.to - loop.from, zero = start + min(0, loop.from) + o.shift
            var k = ((lo - zero) / per + 1e-9).rounded(.down)
            while zero + k * per < hi - 1e-9, out.count < most {
                let t = zero + k * per
                out.append(.init(shift: t - (start + loop.from), from: max(lo, t), to: min(hi, t + per)))
                k += 1
            }
        }
        return out
    }
}

/// Where the twelve degrees sound with a chord.
nonisolated enum ChordFit {
    /// The intervals known, within the octave, and what each costs: the more its numbers weigh once the octaves are taken off, the
    /// less simple it is.
    private static let ratios: [(at: Double, cost: Double)] = [(1, 1), (16, 15), (10, 9), (9, 8), (8, 7), (7, 6), (6, 5), (5, 4), (9, 7), (4, 3),
        (7, 5), (45, 32), (64, 45), (10, 7), (3, 2), (8, 5), (5, 3), (12, 7), (7, 4), (16, 9), (9, 5), (15, 8)].map { n, d in
        func odd(_ x: Int) -> Double { var x = x; while x % 2 == 0 { x /= 2 }; return Double(x) }
        return (12 * log2(Double(n) / Double(d)), log2(odd(n) * odd(d)))
    }
    /// An interval that is none of them, and what a cent beside one of them costs.
    private static let stranger = 8.0, perSemitone = 50.0

    private static func folded(_ x: Double) -> Double { x - 12 * (x / 12).rounded() }        // -6…6

    private static func cost(_ interval: Double) -> Double {
        ratios.reduce(stranger) { min($0, $1.cost + abs(folded(interval - $1.at)) * perSemitone) }
    }

    /// For C to B, how far from the piano each sounds with `chord` (heights in semitones). In the chord: as there, octaves apart, and
    /// as the lowest when it holds two. Foreign: within a quarter tone, where the ratios with the whole chord are the simplest; at a
    /// tie, the nearest to the piano.
    static func deviations(_ chord: [Double]) -> [Double] {
        let chord = chord.sorted()
        guard !chord.isEmpty else { return Array(repeating: 0, count: 12) }
        return (0..<12).map { pc in
            if let own = chord.first(where: { ((Int($0.rounded()) - pc) % 12 + 12) % 12 == 0 }) { return own - own.rounded() }
            let places = [0] + chord.flatMap { h in ratios.map { folded(h + $0.at - Double(pc)) } }.filter { abs($0) <= 0.5 + 1e-9 }
            var best = (x: 0.0, cost: Double.infinity)
            for x in places {
                let c = chord.reduce(0) { $0 + cost(Double(pc) + x - $1) }
                if c < best.cost - 1e-6 || c < best.cost + 1e-6 && abs(x) < abs(best.x) { best = (x, c) }
            }
            return best.x
        }
    }
}

/// The chords of the reference along the timeline, as the heights they give the twelve degrees.
nonisolated struct ReferenceTuning: Equatable, Sendable {
    struct Note: Equatable, Sendable {
        /// Seconds of the timeline.
        var start: Double, end: Double
        /// Semitones, where it starts to sound.
        var height: Double
    }

    /// When each begins; the first holds before, the last after.
    private(set) var times: [Double] = []
    private(set) var degrees: [[Double]] = []

    /// A chord that comes this soon after a note is already the note's: two hands never strike together.
    static let early = 0.05

    init?(_ notes: [Note]) {
        let notes = notes.filter { $0.end > $0.start }
        guard !notes.isEmpty else { return nil }
        let starts = notes.indices.sorted { notes[$0].start < notes[$1].start }, ends = notes.indices.sorted { notes[$0].end < notes[$1].end }
        var i = 0, j = 0, held: Set<Int> = []
        var states: [(time: Double, struck: Bool, chord: [Double])] = []
        var known: [[Double]: [Double]] = [:]
        while j < ends.count {
            let t = min(i < starts.count ? notes[starts[i]].start : .infinity, notes[ends[j]].end)
            var struck = false
            while i < starts.count, notes[starts[i]].start <= t + 1e-6 { held.insert(starts[i]); i += 1; struck = true }
            while j < ends.count, notes[ends[j]].end <= t + 1e-6 { held.remove(ends[j]); j += 1 }
            var chord = held.map { notes[$0].height }.sorted()
            if chord.isEmpty {
                // A silence keeps the last chord: the one held before the fingers left, one after the other.
                guard var k = states.indices.last else { continue }
                while k > 0, !states[k].struck, states[k].time > t - Self.early { k -= 1 }
                chord = states[k].chord
            }
            states.append((t, struck, chord))
            let d = known[chord] ?? ChordFit.deviations(chord)
            known[chord] = d
            if degrees.last != d { times.append(t); degrees.append(d) }
        }
        guard !times.isEmpty else { return nil }
    }

    func index(at t: Double) -> Int {
        var lo = 0, hi = times.count
        while lo < hi { let m = (lo + hi) / 2; if times[m] <= t + Self.early + 1e-9 { lo = m + 1 } else { hi = m } }
        return max(0, lo - 1)
    }

    /// Where a note that starts at `t`, near `height`, sounds.
    func height(_ height: Double, at t: Double) -> Double {
        let n = height.rounded()
        return n + degrees[index(at: t)][(Int(n) % 12 + 12) % 12]
    }

    /// The bend that brings a note of `pitch` to the line nearest to where `bend` has it.
    func nearest(pitch: Int, bend: Double, at t: Double) -> Double {
        let k = bend.rounded()
        return [k - 1, k, k + 1].map { height(Double(pitch) + $0, at: t) - Double(pitch) }.min { abs($0 - bend) < abs($1 - bend) } ?? bend
    }
}
