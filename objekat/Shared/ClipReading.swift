import Foundation

/// What an audio clip READS: the one arithmetic between a clip's window and its file, for every combination of a
/// speed curve, a reversal and a loop (M-GRP-10). Foundation only, compiled alone by `tools/test_clip_reading.swift`.
///
/// Three quantities, always in this order:
///
///     x = W(t)          source consumed after `t` seconds of clip (@see SpeedWarp; × speed without a curve)
///     p = xIn + (x − origin) mod L        the loop folds what is CONSUMED, never the time of the timeline
///     file = E + p      forwards;         file = E − p      reversed
///
/// `E` is the ENTRY, the place of the file the left edge opens on: the START of the range forwards, its END in reverse.
/// Folding x and not t is what lets the three combine: under a curve the laps have different lengths on the timeline and
/// the same one in the file, and the curve belongs to the clip's window, not to the pattern (S-CRB-07).
///
/// The bounds (`loopStart` / `loopEnd`) are seconds LOCAL to the clip, so in the file they are `E ± W(bound)`; what falls
/// outside the file is cut off the pattern. When IN lies inside the clip (`xIn > 0`) the left edge plays IN: the matter
/// before IN is never heard. That is `origin = min(0, xIn)`.
struct ClipReading: Equatable {
    /// START of the range read, seconds of the file. NEGATIVE for a reversed looping clip longer than what precedes its
    /// entry: the range `[offset, offset + W(duration)]` is then only the way `E` is written down.
    var sourceOffset: Double
    var duration: Double
    /// 0 = unknown: nothing is bounded on that side. `.infinity` = no file at all (a MIDI clip's pattern, whose notes
    /// stand for the matter): bounded on neither side.
    var fileDuration: Double
    var warp: SpeedWarp
    var isReversed: Bool
    /// The loop's IN / OUT, local seconds; nil = the clip does not loop.
    var loopStart: Double?
    var loopEnd: Double?

    /// The pattern, in source consumed since the left edge.
    struct Lap: Equatable {
        var xIn: Double
        var length: Double
        var origin: Double { min(0, xIn) }
    }

    var entry: Double { isReversed ? sourceOffset + warp.source(at: duration) : sourceOffset }

    /// What `sourceOffset` must be for the left edge to open on `entry`.
    static func sourceOffset(forEntry entry: Double, duration: Double, warp: SpeedWarp, isReversed: Bool) -> Double {
        isReversed ? entry - warp.source(at: duration) : entry
    }

    /// A place of the file for some source consumed, unfolded.
    private func file(_ p: Double) -> Double { isReversed ? entry - p : entry + p }

    /// The slice of the file the pattern repeats, `start < end` whatever the direction, inside the file.
    var fileSlice: (start: Double, end: Double)? {
        guard let a = loopStart, let b = loopEnd else { return nil }
        let u = file(warp.source(at: a)), v = file(warp.source(at: b))
        return (fileDuration == .infinity ? min(u, v) : max(0, min(u, v)), fileDuration > 0 ? min(fileDuration, max(u, v)) : max(u, v))
    }

    /// nil when the clip does not loop, or its pattern has no length.
    var lap: Lap? {
        guard let s = fileSlice, s.end - s.start > 1e-6 else { return nil }
        return Lap(xIn: isReversed ? entry - s.end : s.start - entry, length: s.end - s.start)
    }

    /// The place of the file heard `t` seconds after the left edge.
    func source(at t: Double) -> Double { file(folded(warp.source(at: t), lap)) }

    private func folded(_ x: Double, _ lap: Lap?) -> Double {
        guard let lap else { return x }
        return lap.xIn + LoopRetrim.phase(x - lap.origin, period: lap.length)
    }

    // MARK: - Asked many times (a drawing)

    /// The same reading with its entry and its lap worked out once: what a waveform asks, column after column.
    struct Reader {
        let clip: ClipReading
        let entry: Double
        let lap: Lap?

        init(_ clip: ClipReading) { self.clip = clip; entry = clip.entry; lap = clip.lap }

        func file(_ p: Double) -> Double { clip.isReversed ? entry - p : entry + p }
        func source(at t: Double) -> Double { file(clip.folded(clip.warp.source(at: t), lap)) }

        /// What is read between two instants, from the first one's place and UNFOLDED: the second one's own place may
        /// have jumped back over the end of a lap, and would take the whole pattern for one column.
        func span(from t0: Double, to t1: Double) -> (Double, Double) {
            let x0 = clip.warp.source(at: t0)
            let a = file(clip.folded(x0, lap))
            let travel = clip.warp.source(at: t1) - x0
            return (a, clip.isReversed ? a - travel : a + travel)
        }

        /// One straight run through the file: `p` from `from` to `to`, heard when `p + shift` has been consumed.
        struct Run { var from: Double; var to: Double; var shift: Double }

        /// The runs heard between two instants: one without a loop, one per lap with it.
        func runs(from t0: Double, to t1: Double) -> [Run] {
            let x0 = clip.warp.source(at: t0), x1 = clip.warp.source(at: t1)
            guard let lap else { return [Run(from: x0, to: x1, shift: 0)] }
            let first = ((x0 - lap.origin) / lap.length).rounded(.down), last = ((x1 - lap.origin) / lap.length).rounded(.down)
            guard first <= last, last - first < 100_000 else { return [] }
            return stride(from: first, through: last, by: 1).map { k in
                let begins = lap.origin + k * lap.length            // where this lap starts, in source consumed
                let shift = begins - lap.xIn
                return Run(from: max(x0, begins) - shift, to: min(x1, begins + lap.length) - shift, shift: shift)
            }
        }

        /// The range of the file visited between two instants.
        func visited(from t0: Double, to t1: Double) -> (lo: Double, hi: Double) {
            var lo = Double.infinity, hi = -Double.infinity
            for r in runs(from: t0, to: t1) {
                let a = file(r.from), b = file(r.to)
                lo = min(lo, a, b); hi = max(hi, a, b)
            }
            return lo <= hi ? (lo, hi) : (0, 0)
        }
    }

    /// The instants (local seconds) in `range` at which a lap starts.
    func lapStarts(in range: ClosedRange<Double>) -> [Double] {
        guard let lap else { return [] }
        let first = ((warp.source(at: range.lowerBound) - lap.origin) / lap.length - 1e-9).rounded(.up)
        let last  = ((warp.source(at: range.upperBound) - lap.origin) / lap.length + 1e-9).rounded(.down)
        guard first <= last, last - first < 100_000 else { return [] }
        return stride(from: first, through: last, by: 1).map { warp.time(atSource: lap.origin + $0 * lap.length) }
    }

    // MARK: - Another window on the same sound

    /// The same sound seen through another window: its left edge moved by `delta` seconds (negative = pulled out), its
    /// length `duration`, its curve `warp` (already told in ITS time). What is heard at an instant both windows hold does
    /// not change — with a loop, the laps stay on their grid (M-GRP-09).
    ///
    /// Without a loop the offset stays at 0 or above: a file has nothing before its start.
    func window(movedBy delta: Double, duration newDuration: Double, warp newWarp: SpeedWarp) -> ClipReading {
        var r = self
        r.duration = newDuration
        r.warp = newWarp
        let travel = warp.source(at: delta)
        guard let lap else {
            // The edge that commands the range did not move: the very same number, not one rebuilt from it.
            let still = isReversed ? abs(delta + newDuration - duration) < 1e-12 : delta == 0
            if !still || (isReversed && newWarp != warp) {
                r.sourceOffset = max(0, Self.sourceOffset(forEntry: isReversed ? entry - travel : entry + travel,
                                                          duration: newDuration, warp: newWarp, isReversed: isReversed))
            }
            return r
        }
        if abs(delta) <= 1e-12 {
            // The right edge alone: the pattern is where it was. Its bounds are told again only if the curve changed.
            if isReversed {
                r.sourceOffset = Self.sourceOffset(forEntry: entry, duration: newDuration, warp: newWarp, isReversed: true)
            }
            if newWarp != warp {
                r.loopStart = newWarp.time(atSource: warp.source(at: loopStart ?? 0))
                r.loopEnd   = newWarp.time(atSource: warp.source(at: loopEnd ?? 0))
            }
            return r
        }
        let phase = LoopRetrim.phase(travel - lap.origin, period: lap.length)
        let newEntry = file(lap.xIn + phase)
        r.sourceOffset = Self.sourceOffset(forEntry: newEntry, duration: newDuration, warp: newWarp, isReversed: isReversed)
        r.loopStart = phase == 0 ? 0 : newWarp.time(atSource: -phase)      // never −0.0
        r.loopEnd   = newWarp.time(atSource: lap.length - phase)
        return r
    }

    /// Played the other way round, its laps where they are: each one is heard backwards in its own place. Its own inverse.
    /// The curve is NOT turned: it belongs to the window. Only for a looping clip.
    func reversedInPlace() -> ClipReading? {
        guard let s = fileSlice, let lap else { return nil }
        var r = self
        r.isReversed.toggle()
        r.sourceOffset = Self.sourceOffset(forEntry: s.start + s.end - entry, duration: duration, warp: warp,
                                           isReversed: r.isReversed)
        // The bounds told from what is really heard: one that ran past the file would let new matter in on the other side.
        let a = warp.time(atSource: lap.xIn), b = warp.time(atSource: lap.xIn + lap.length)
        if abs(a - (loopStart ?? a)) > 1e-9 { r.loopStart = a }
        if abs(b - (loopEnd ?? b)) > 1e-9 { r.loopEnd = b }
        return r
    }
}
