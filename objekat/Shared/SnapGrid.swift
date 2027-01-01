import Foundation

// The grid, as it is drawn AND as it snaps: one definition for the ruler, the timeline, the MIDI editor and the magnet
// (spec M-TMP-05, I-TMP-09, I-TMP-10). Pure. Test: tools/test_snap_grid.swift.

nonisolated let bpmGridThresholdPx: Double = 24.0
/// The minimum spacing of a MAJOR level: a more marked line, and the one that carries the
/// ruler's labels. Twice the normal threshold → the labels never touch.
nonisolated let gridMajorThresholdPx: Double = 48.0
/// The minimum spacing of a GHOST marker: the individual bars when the anchor has
/// moved on to a multiple (4, 8, 16…). Deliberately lower than the normal threshold — just
/// enough to stay legible, so that the density does not jump by a factor of 4 at a change of
/// step (the bar fades out gradually instead of vanishing all at once).
nonisolated let barGhostThresholdPx: Double = 10.0

/// The scale of the musical markers FROM the bar upwards: 1, then phrase lengths
/// (4, 8, 16, 32, 64 bars). Without it the bar stayed the widest marker whatever the
/// zoom: zoomed out, a line every 2 px instead of an adaptive grid.
/// The musical counterpart of `TimeLadder`.
nonisolated enum BarLadder {
    static let multiples: [Double] = [1, 4, 8, 16, 32, 64]

    /// The smallest multiple whose spacing reaches `minPx`. Past the last step we
    /// keep 64 bars: a wide grid is better than falling back to the bar, which would
    /// hatch the screen (that was exactly the bug).
    static func anchor(barWidthPx: Double, minPx: Double) -> Double {
        multiples.first { $0 * barWidthPx >= minPx } ?? multiples.last!
    }
}

/// The scale of the time grid's intervals (in seconds). The SINGLE source: the canvas's grid,
/// the snap and the ruler's graduations all draw on it — otherwise the three diverge.
nonisolated enum TimeLadder {
    static let intervals: [Double] = [0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 30, 60,
                                      120, 300, 600, 1800, 3600]

    /// The smallest interval whose spacing reaches `minPx`. The last step serves as a
    /// floor — never a fallback onto a fixed value, which would tighten the grid when zooming out.
    static func interval(pixelsPerSecond pps: Double, minPx: Double) -> Double {
        intervals.first { $0 * pps >= minPx } ?? intervals.last!
    }
}

/// One line of the grid.
nonisolated struct GridLine: Equatable {
    enum Kind: Equatable {
        /// The first line of a bar the zoom shows, `number` counted from 1; `major`: it carries the label.
        case bar(number: Int, major: Bool)
        /// A bar the zoom has given up as a marker, still legible.
        case ghostBar
        case halfBar, beat, halfBeat, quarterBeat
        /// The grid in seconds.
        case major, fine
    }
    let time: Double
    let opacity: Double
    let kind: Kind
}

nonisolated enum SnapGrid: Equatable {
    /// Even steps, in seconds; `major`: the marked ones.
    case even(fine: Double, major: Double)
    /// Bars and beats of a map, at a zoom. Each bar chooses its subdivisions by its own width on screen: where the tempo
    /// varies, a slower passage shows more of them.
    case bars(TempoFrame, pixelsPerSecond: Double)

    static func seconds(pixelsPerSecond pps: Double) -> SnapGrid {
        .even(fine: TimeLadder.interval(pixelsPerSecond: pps, minPx: bpmGridThresholdPx),
              major: TimeLadder.interval(pixelsPerSecond: pps, minPx: gridMajorThresholdPx))
    }

    /// What one bar shows. `steps`: from the bar's start, in crotchets, the finest last.
    private struct Bar {
        var anchor: Int, major: Int, ghosts: Bool
        var steps: [(length: Double, opacity: Double, kind: GridLine.Kind)] = []
    }

    private static func bar(_ n: Int, _ f: TempoFrame, _ pps: Double) -> (start: Double, end: Double, shows: Bar) {
        let b = f.map.bar(n), s = f.map.signature(atBeat: b.start)
        // A bar cut short is as dense as a whole one.
        let beatPx = (f.map.time(at: b.end) - f.map.time(at: b.start)) * pps * s.beatLength / (b.end - b.start)
        let barPx = beatPx * Double(s.numerator)
        let anchor = Int(BarLadder.anchor(barWidthPx: barPx, minPx: bpmGridThresholdPx))
        var out = Bar(anchor: anchor, major: Int(BarLadder.anchor(barWidthPx: barPx, minPx: gridMajorThresholdPx)),
                      ghosts: anchor > 1 && barPx >= barGhostThresholdPx)
        guard anchor == 1 else { return (b.start, b.end, out) }
        let beats = beatPx > bpmGridThresholdPx
        if !beats, s.numerator >= 4, barPx / 2 > bpmGridThresholdPx { out.steps.append((s.barLength / 2, 0.08, .halfBar)) }
        if beats { out.steps.append((s.beatLength, 0.16, .beat)) }
        if beatPx / 2 > bpmGridThresholdPx { out.steps.append((s.beatLength / 2, 0.08, .halfBeat)) }
        if beatPx / 4 > bpmGridThresholdPx { out.steps.append((s.beatLength / 4, 0.04, .quarterBeat)) }
        return (b.start, b.end, out)
    }

    /// The bar that opens the group of `size` bars `n` is in.
    private static func opening(_ n: Int, _ size: Int) -> Int { Int((Double(n) / Double(size)).rounded(.down)) * size }

    /// The two lines around `t`, in seconds: the first at or before it, the second after.
    func cell(at t: Double) -> (lower: Double, upper: Double) {
        switch self {
        case .even(let fine, _):
            guard fine > 0 else { return (t, t) }
            let k = (t / fine + 1e-9).rounded(.down)
            return (k * fine, (k + 1) * fine)
        case .bars(let f, let pps):
            let q = f.beat(at: t) + 1e-9, n = f.map.barIndex(atBeat: q)
            let b = Self.bar(n, f, pps)
            // The nearest bar shown, this one included, on either side: each decides for itself.
            func shown(_ from: Int, _ way: Int) -> Double {
                var k = from
                while true {
                    let b = Self.bar(k, f, pps)
                    if b.shows.ghosts || k == Self.opening(k, b.shows.anchor) { return b.start }
                    k += way
                }
            }
            guard let step = b.shows.steps.last?.length else { return (f.time(at: shown(n, -1)), f.time(at: shown(n + 1, 1))) }
            let lower = b.start + ((q - b.start) / step).rounded(.down) * step
            return (f.time(at: lower), f.time(at: lower + step < b.end - 1e-6 ? lower + step : shown(n + 1, 1)))
        }
    }

    /// The steps shown around `t`, in seconds, the widest first.
    func steps(at t: Double) -> [Double] {
        switch self {
        case .even(let fine, let major): return major > fine ? [major, fine] : [fine]
        case .bars(let f, let pps):
            let b = Self.bar(f.map.barIndex(atBeat: f.beat(at: t)), f, pps), perBeat = 60 / f.bpm(at: t)
            let bar = f.map.signature(atBeat: b.start).barLength * perBeat
            var out = [Double(b.shows.anchor) * bar]
            if b.shows.major > b.shows.anchor { out.insert(Double(b.shows.major) * bar, at: 0) }
            if b.shows.ghosts { out.append(bar) }
            return out + b.shows.steps.map { $0.length * perBeat }
        }
    }

    func nearest(to t: Double) -> Double {
        let c = cell(at: t)
        return t - c.lower < c.upper - t ? c.lower : c.upper
    }

    /// Every line from `lo` to `hi`, bars first in each bar. Lines of several levels on the same instant are all given.
    func lines(from lo: Double, to hi: Double) -> [GridLine] {
        guard hi >= lo else { return [] }
        var out: [GridLine] = []
        switch self {
        case .even(let fine, let major):
            func lay(_ step: Double, _ opacity: Double, _ kind: GridLine.Kind) {
                guard step > 0 else { return }
                var k = (lo / step).rounded(.up)
                while k * step <= hi { out.append(GridLine(time: k * step, opacity: opacity, kind: kind)); k += 1 }
            }
            if major > fine { lay(major, 0.12, .major); lay(fine, 0.08, .fine) } else { lay(fine, 0.16, .major) }
        case .bars(let f, let pps):
            var n = f.map.barIndex(atBeat: f.beat(at: lo))
            while true {
                let b = Self.bar(n, f, pps), t = f.time(at: b.start)
                if t > hi { break }
                let anchor = b.shows.anchor
                if n == Self.opening(n, anchor) {
                    let major = n == Self.opening(n, b.shows.major)
                    if t >= lo {
                        if major, b.shows.major > anchor { out.append(GridLine(time: t, opacity: 0.16, kind: .ghostBar)) }
                        out.append(GridLine(time: t, opacity: b.shows.major > anchor ? 0.10 : 0.16, kind: .bar(number: n + 1, major: major)))
                    }
                } else if b.shows.ghosts, t >= lo {
                    out.append(GridLine(time: t, opacity: 0.05, kind: .ghostBar))
                }
                for s in b.shows.steps {
                    var q = b.start
                    while q < b.end - 1e-6 {
                        let t = f.time(at: q)
                        if t > hi { break }
                        if t >= lo { out.append(GridLine(time: t, opacity: s.opacity, kind: s.kind)) }
                        q += s.length
                    }
                }
                n = f.map.isSimple && anchor > 1 && !b.shows.ghosts ? Self.opening(n, anchor) + anchor : n + 1
            }
        }
        return out
    }
}
