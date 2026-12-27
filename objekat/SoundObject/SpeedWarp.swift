import Foundation

// The AUTOMATED speed of an audio clip — varispeed that varies along the object, tape-style:
// duration AND pitch follow it, and the object's length on the timeline is the time it takes to
// play its source range at the speed drawn.
//
// THE ONE QUANTITY everything here derives from is the integral of the speed,
//
//     W(t) = ∫₀ᵗ 2^(st(τ)/12) dτ        (seconds of SOURCE consumed after `t` seconds of clip)
//
// with `st` the curve in semitones (`ParamRef.speed`), in time RELATIVE to the object, like every
// other curve. Without a curve, W(t) = t × speedRatio — the static varispeed.
//
// TWO MIRRORS must stay identical, and that is why this is one unit and not a helper per caller:
//   • the engine (`ClipTimeWarp`, engine patch 0055) reads the source through the same W, from
//     the SAME knots this file produces (`engineString`);
//   • the model's geometry — the duration, the waveform, the cut, the trims — reads W here.
// A curved segment is therefore never integrated "exactly" on one side and sampled on the other:
// both sides see the same piecewise-LINEAR curve in semitones, whose exponential integrates in
// closed form. The sampling is in the segment's normalised PROGRESS (a fixed number of pieces per
// segment), so a segment's mean rate does not depend on its length — which is what lets the
// reflow below re-derive a segment's duration from the source it spans.
//
// THE REFLOW (`reflowed`) is the rule asked for on 10 December 2026: the curve's points are stored
// on the timeline like any other curve, but an edit of the speed makes the points it did NOT touch
// FOLLOW THE MATERIAL — they keep their source position, and their timeline time is re-derived.
// A point the gesture touched stays where the hand put it.
struct SpeedWarp: Equatable {

    /// Knots of the piecewise-linear curve, in local seconds and semitones, strictly increasing
    /// in time. Empty = the static speed (`staticRate`).
    private(set) var times: [Double] = []
    private(set) var semitones: [Double] = []
    /// C(times[i]), with C(times[0]) = 0.
    private var cumulative: [Double] = []
    /// C(0), so that W(0) = 0.
    private var origin: Double = 0
    /// The rate with no curve (the clip's static `speedRatio`).
    let staticRate: Double

    var isAutomated: Bool { !times.isEmpty }

    static let semitoneRange: ClosedRange<Double> = -48...48
    /// Pieces per bent segment (in progress, not in seconds).
    static let piecesPerBentSegment = 32
    /// The width of a step's edge, in progress.
    static let stepEdge = 1e-6

    static func rate(_ st: Double) -> Double { exp2(st / 12) }
    static func semitones(forRate r: Double) -> Double { 12 * log2(max(r, 1e-9)) }

    // MARK: - Construction

    /// A constant speed.
    init(staticRate: Double) {
        self.staticRate = max(staticRate, 1e-6)
    }

    /// The speed curve of a lane (`ParamRef.speed`), or the static rate if it has no point.
    init(points: [AutomationPoint], staticRate: Double) {
        self.staticRate = max(staticRate, 1e-6)
        let sorted = points.sorted { $0.t < $1.t }
        guard !sorted.isEmpty else { return }
        var kt: [Double] = [], kv: [Double] = []
        func push(_ t: Double, _ v: Double) {
            let v = min(max(v, Self.semitoneRange.lowerBound), Self.semitoneRange.upperBound)
            if let last = kt.last, t <= last {
                // A knot at the same instant (two points stacked): the later value wins.
                if t == last { kv[kv.count - 1] = v }
                return
            }
            kt.append(t); kv.append(v)
        }
        for i in sorted.indices {
            let p = sorted[i]
            guard i + 1 < sorted.count else { push(p.t, Double(p.v)); break }
            let q = sorted[i + 1]
            for (u, v) in Self.segmentKnots(p, q) {
                push(p.t + u * (q.t - p.t), v)
            }
        }
        times = kt; semitones = kv
        cumulative = [0]
        for i in 1..<max(kt.count, 1) where kt.count > 1 {
            cumulative.append(cumulative[i - 1] + Self.linearIntegral(kv[i - 1], kv[i], duration: kt[i] - kt[i - 1]))
        }
        origin = cumulativeAt(0)
    }

    /// The knots of ONE segment, in its normalised progress u ∈ [0, 1), with their values in
    /// semitones — the end point is left to the next segment (or the last push).
    static func segmentKnots(_ p: AutomationPoint, _ q: AutomationPoint) -> [(Double, Double)] {
        let v0 = Double(p.v), v1 = Double(q.v), c = Double(p.c)
        if c == 0 || v0 == v1 || q.t <= p.t { return [(0, v0)] }
        let us: [Double]
        if abs(c) >= 1 {
            us = [0, stepEdge, 1 - stepEdge]
        } else {
            us = (0..<piecesPerBentSegment).map { Double($0) / Double(piecesPerBentSegment) }
        }
        return us.map { ($0, v0 + (v1 - v0) * AutomationCurveShape.progress($0, c: c)) }
    }

    /// The MEAN rate of a segment p → q over its progress: ∫₀¹ rate(st(u)) du, computed on the
    /// same knots as the warp. Independent of the segment's duration — the whole point.
    static func meanRate(_ p: AutomationPoint, _ q: AutomationPoint) -> Double {
        var knots = segmentKnots(p, q)
        knots.append((1, Double(q.v)))
        var sum = 0.0
        for j in 1..<knots.count {
            sum += linearIntegral(knots[j - 1].1, knots[j].1, duration: knots[j].0 - knots[j - 1].0)
        }
        return max(sum, 1e-12)
    }

    /// ∫ over `duration` seconds of a speed going linearly from `s0` to `s1` semitones.
    static func linearIntegral(_ s0: Double, _ s1: Double, duration d: Double) -> Double {
        guard d > 0 else { return 0 }
        if abs(s1 - s0) < 1e-9 { return rate(s0) * d }
        let b = (s1 - s0) / d                                  // semitones per second
        return 12 / (b * log(2)) * (rate(s1) - rate(s0))
    }

    // MARK: - W and its inverse

    private func cumulativeAt(_ t: Double) -> Double {
        guard let first = times.first, let last = times.last else { return t * staticRate }
        if t <= first { return Self.rate(semitones[0]) * (t - first) }
        if t >= last { return cumulative[cumulative.count - 1] + Self.rate(semitones[semitones.count - 1]) * (t - last) }
        let i = upperIndex(t) - 1
        let d = t - times[i]
        let s0 = semitones[i]
        let b = (semitones[i + 1] - s0) / (times[i + 1] - times[i])
        return cumulative[i] + Self.linearIntegral(s0, s0 + b * d, duration: d)
    }

    /// First knot index whose time is > t.
    private func upperIndex(_ t: Double) -> Int {
        var lo = 0, hi = times.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if times[mid] <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Seconds of SOURCE consumed from the clip's start to local time `t` (negative before it).
    func source(at t: Double) -> Double {
        isAutomated ? cumulativeAt(t) - origin : t * staticRate
    }

    /// Source consumed between two local times.
    func sourceSpan(from a: Double, to b: Double) -> Double { source(at: b) - source(at: a) }

    /// The local time at which `s` seconds of source have been consumed — W⁻¹. W is strictly
    /// increasing (a speed is never zero), so this is always defined.
    func time(atSource s: Double) -> Double {
        guard isAutomated else { return s / staticRate }
        let c = s + origin
        if c <= 0 { return times[0] + c / Self.rate(semitones[0]) }
        let last = cumulative.count - 1
        if c >= cumulative[last] { return times[last] + (c - cumulative[last]) / Self.rate(semitones[last]) }
        // The segment holding c.
        var lo = 0, hi = last
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if cumulative[mid] <= c { lo = mid } else { hi = mid }
        }
        let x = c - cumulative[lo]
        let dt = times[lo + 1] - times[lo]
        let s0 = semitones[lo], s1 = semitones[lo + 1]
        let r0 = Self.rate(s0)
        if abs(s1 - s0) < 1e-9 { return times[lo] + x / r0 }
        let b = (s1 - s0) / dt
        let arg = 1 + x * b * log(2) / (12 * r0)
        return times[lo] + 12 / b * log2(max(arg, 1e-300))
    }

    /// The same curve told from an origin `delta` seconds later: what a clip carries once its left edge moved by as much.
    func shifted(by delta: Double) -> SpeedWarp {
        guard isAutomated, delta != 0 else { return self }
        var w = self
        w.times = times.map { $0 - delta }
        w.origin = w.cumulativeAt(0)
        return w
    }

    /// The instantaneous rate at local time `t` (what is heard: 2 = an octave up).
    func rate(at t: Double) -> Double {
        guard let first = times.first, let last = times.last else { return staticRate }
        if t <= first { return Self.rate(semitones[0]) }
        if t >= last { return Self.rate(semitones[semitones.count - 1]) }
        let i = upperIndex(t) - 1
        let u = (t - times[i]) / (times[i + 1] - times[i])
        return Self.rate(semitones[i] + (semitones[i + 1] - semitones[i]) * u)
    }

    // MARK: - The engine's copy

    /// The knots as the engine reads them (`ClipTimeWarp::fromString`): `t:st;t:st;…`, nil with
    /// no curve.
    var engineString: String? {
        guard isAutomated else { return nil }
        return zip(times, semitones).map { String(format: "%.9f:%.9f", $0, $1) }.joined(separator: ";")
    }

    // MARK: - The reflow

    /// The speed points after an edit, re-derived so that every point the edit did NOT touch stays
    /// on its MATERIAL. `old` = the points before the edit (nil = no curve before: the static
    /// speed ruled), `new` = the points the edit produced, in STORAGE order — which is kept.
    ///
    /// A point is UNTOUCHED when it is identical (t, v, c) to a point of `old`: its source position
    /// is read through the OLD warp and its time re-derived from its predecessor in the NEW curve.
    /// Any other point (moved, revalued, rebent, new) stays at the time the hand gave it, its
    /// source position following from the curve before it. Processing in time order makes it
    /// sequential — a segment's duration depends only on the source it spans and its two ends'
    /// values (@see meanRate) — so there is nothing circular to solve.
    ///
    /// An untouched point the edit has made unreachable (its material already played before the
    /// point preceding it — a big speed-up just before it) keeps its distance in SOURCE from its
    /// predecessor, and every untouched point after it shifts with it: the spans after the edit
    /// are preserved rather than collapsed.
    static func reflowed(old: [AutomationPoint]?, new: [AutomationPoint],
                         oldWarp: SpeedWarp) -> [AutomationPoint] {
        guard !new.isEmpty else { return new }
        var pool = old ?? []
        var untouched = [Bool](repeating: false, count: new.count)
        for (k, p) in new.enumerated() {
            if let j = pool.firstIndex(where: { (o: AutomationPoint) -> Bool in o == p }) {
                untouched[k] = true
                pool.remove(at: j)
            }
        }
        guard untouched.contains(true) else { return new }

        let order = new.indices.sorted { new[$0].t < new[$1].t }
        var out = new
        var prevT = 0.0, prevU = 0.0
        var prev: AutomationPoint? = nil
        var prevOldU: Double? = nil
        var shift = 0.0
        let minSpan = 1e-6
        for k in order {
            var p = new[k]
            if p.t <= 0, prev == nil || prevT <= 0 {
                // Matter hidden behind a trimmed left edge: no gesture reaches it, its time is the
                // anchor the visible curve is derived from. Its source position is the old one
                // (an approximation only when the segment straddling zero is edited).
                prevU = oldWarp.source(at: p.t)
                prevOldU = prevU
                prevT = p.t
                prev = p
                out[k] = p
                continue
            }
            if untouched[k] {
                let oldU = oldWarp.source(at: p.t)
                var u = oldU + shift
                if let pp = prev {
                    if u <= prevU + minSpan {
                        // Unreachable: keep the old source distance to the predecessor.
                        let gap = max(minSpan, prevOldU.map { oldU - $0 } ?? minSpan)
                        shift += (prevU + gap) - u
                        u = prevU + gap
                    }
                    p.t = prevT + (u - prevU) / meanRate(pp, p)
                } else {
                    // Before the first point the curve holds its value (a plateau), from 0.
                    p.t = u / rate(Double(p.v))
                }
                prevU = u
                prevOldU = oldU
            } else {
                if let pp = prev {
                    prevU += (p.t - prevT) * meanRate(pp, p)
                } else {
                    prevU = p.t * rate(Double(p.v))
                }
                prevOldU = oldWarp.source(at: p.t)
            }
            prevT = p.t
            prev = p
            out[k] = p
        }
        return out
    }
}
