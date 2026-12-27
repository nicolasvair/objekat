// What an audio clip reads (`Shared/ClipReading.swift`): loop, reversal and speed curve in any combination, asserted with no screen.
//
//     swiftc -O -parse-as-library ../objekat/Shared/LoopRetrim.swift ../objekat/Shared/ClipReading.swift \
//         ../objekat/SoundObject/{SpeedWarp,Automation,AutomationCurveMath,AutomationCurveShape}.swift shim_send_range.swift \
//         test_clip_reading.swift -o /tmp/clipreading && /tmp/clipreading
//
// The oracle walks the file step by step, a tenth of a millisecond at a time, turning back at the pattern's end: no
// formula of the unit is used in it. Random clips, random windows.
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails: [String] = []
var total = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if ok { return }
    fails.append(label)
    if fails.count <= 20 { print("FAIL  \(label)  \(detail)") }
}

struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

@main struct Runner { static func main() {
    var g = SplitMix(state: 20261227)
    func r(_ x: ClosedRange<Double>) -> Double { Double.random(in: x, using: &g) }
    let file = 8.0

    func curve() -> [AutomationPoint] {
        (0..<Int.random(in: 1...4, using: &g)).map { _ in
            AutomationPoint(t: r(-2...8), v: Float(r(-9...9)), c: Bool.random(using: &g) ? 0 : Float(r(-0.9...0.9)))
        }
    }
    func clip(loop: Bool, rev: Bool, curved: Bool) -> ClipReading {
        let warp = curved ? SpeedWarp(points: curve(), staticRate: 1) : SpeedWarp(staticRate: r(0.4...2.5))
        // An entry well inside the file, a pattern around it.
        let entry = r(3...5), D = loop ? r(1...12) : 0
        let a = r(-1.5...1), b = a + r(0.1...1)
        var c = ClipReading(sourceOffset: 0, duration: D, fileDuration: file, warp: warp, isReversed: rev,
                            loopStart: loop ? warp.time(atSource: a) : nil, loopEnd: loop ? warp.time(atSource: b) : nil)
        if !loop { c.duration = warp.time(atSource: r(0.3...2.9)) }
        c.sourceOffset = ClipReading.sourceOffset(forEntry: entry, duration: c.duration, warp: warp, isReversed: rev)
        return c
    }
    let kinds = [false, true].flatMap { l in [false, true].flatMap { r in [false, true].map { (l, r, $0) } } }

    // ── What is read, against a walk through the file ─────────────────────────────────────────
    for round in 0..<40 {
        for (l, rv, cu) in kinds {
            let c = clip(loop: l, rev: rv, curved: cu), what = "#\(round) loop \(l) reversed \(rv) curve \(cu)"
            let slice = c.fileSlice, dir = rv ? -1.0 : 1.0
            // The left edge plays the entry, or IN when IN lies inside the clip.
            var at = c.entry
            if let s = slice, let a = c.loopStart, a > 0 { at = rv ? s.end : s.start }
            // An entry already past OUT (a left edge pulled far out): so many laps have gone by.
            if let s = slice { while rv ? at <= s.start : at >= s.end { at -= dir * (s.end - s.start) } }
            var worst = 0.0, t = 0.0
            let step = 1e-4
            while t < min(c.duration, 6) {
                let said = c.source(at: t)
                // On the turn itself the two may stand on either side of it.
                var gap = abs(said - at)
                if let s = slice { gap = min(gap, abs(gap - (s.end - s.start))) }
                worst = max(worst, gap)
                at += dir * step * c.warp.rate(at: t + step / 2)
                if let s = slice {
                    if !rv, at >= s.end { at -= s.end - s.start }
                    if rv, at <= s.start { at += s.end - s.start }
                }
                t += step
            }
            check("\(what): what is read", worst < 2e-4, "\(worst)")

            // The drawing's reader says the same, and a column is unfolded.
            let reader = ClipReading.Reader(c)
            for _ in 0..<20 {
                let t = r(0...c.duration), s = reader.span(from: t, to: t + 0.001)
                check("\(what): the reader", abs(reader.source(at: t) - c.source(at: t)) < 1e-12 && abs(s.0 - c.source(at: t)) < 1e-12
                      && abs(abs(s.1 - s.0) - c.warp.sourceSpan(from: t, to: t + 0.001)) < 1e-12)
            }
            // Its runs cover the time without a hole, each where it is heard.
            let (t0, t1) = (r(0...c.duration / 2), r(c.duration / 2...c.duration))
            var x = c.warp.source(at: t0)
            for run in reader.runs(from: t0, to: t1) {
                check("\(what): a run follows the other", abs(run.from + run.shift - x) < 1e-9)
                x = run.to + run.shift
                let mid = c.warp.time(atSource: (run.from + run.to) / 2 + run.shift)
                if run.to - run.from > 1e-6 {
                    check("\(what): a run is where it is heard", abs(reader.file((run.from + run.to) / 2) - c.source(at: mid)) < 1e-9)
                }
            }
            check("\(what): the runs end with the time", abs(x - c.warp.source(at: t1)) < 1e-9)
        }
    }

    // ── Another window on the same sound ──────────────────────────────────────────────────────
    for round in 0..<4000 {
        let (l, rv, cu) = kinds[round % 8]
        let c = clip(loop: l, rev: rv, curved: cu), what = "#\(round) loop \(l) reversed \(rv) curve \(cu)"
        let delta = l ? r(-3...min(3, c.duration * 0.9)) : r(0...c.duration * 0.6)
        let d = l ? r(0.2...12) : r(0.05...(c.duration - delta))
        let w = c.window(movedBy: delta, duration: d, warp: c.warp.shifted(by: delta))
        for _ in 0..<30 {
            let t = r(max(0, delta)...max(max(0, delta), min(c.duration, delta + d)))
            let p = c.source(at: t), q = w.source(at: t - delta)
            var gap = abs(p - q)
            if let s = c.lap { gap = min(gap, abs(gap - s.length)) }
            check("\(what): the same sound through another window", gap < 1e-7, "\(p) \(q) at \(t), delta \(delta)")
        }
        // Laid back: the same reading.
        let back = w.window(movedBy: -delta, duration: c.duration, warp: c.warp)
        for _ in 0..<5 {
            let t = r(0...c.duration)
            var gap = abs(back.source(at: t) - c.source(at: t))
            if let s = c.lap { gap = min(gap, abs(gap - s.length)) }
            check("\(what): out and back", gap < 1e-6, "\(gap)")
        }
        if l, let turned = c.reversedInPlace(), let s = c.fileSlice {
            for _ in 0..<10 {
                let t = r(0...c.duration)
                var gap = abs(turned.source(at: t) - (s.start + s.end - c.source(at: t)))
                gap = min(gap, abs(gap - (s.end - s.start)))
                check("\(what): each lap turned in its place", gap < 1e-7, "\(gap)")
            }
            let twice = turned.reversedInPlace()
            check("\(what): turned twice, itself", twice != nil && abs(twice!.sourceOffset - c.sourceOffset) < 1e-9
                  && abs((twice!.loopStart ?? 0) - (c.loopStart ?? 0)) < 1e-9 && twice!.isReversed == c.isReversed)
        }
        // The laps start where the file jumps.
        for t in c.lapStarts(in: 0...min(c.duration, 5)) where t > 1e-3 && t < c.duration - 1e-3 {
            let jump = abs(c.source(at: t + 1e-6) - c.source(at: t - 1e-6))
            check("\(what): a lap starts there", abs(jump - (c.lap?.length ?? 0)) < 1e-4, "\(jump)")
        }
    }
    print(fails.isEmpty ? "ALL PASS (\(total))" : "\(fails.count) FAILED of \(total)")
    exit(fails.isEmpty ? 0 : 1)
} }
