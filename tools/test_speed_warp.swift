// The automated speed — the arithmetic of `SpeedWarp`, asserted with no screen.
//
//     swiftc -parse-as-library ../objekat/SoundObject/SpeedWarp.swift \
//         ../objekat/SoundObject/Automation.swift \
//         ../objekat/SoundObject/AutomationCurveShape.swift \
//         ../objekat/SoundObject/AutomationCurveMath.swift \
//         test_speed_warp.swift -o /tmp/speedwarp && /tmp/speedwarp
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

// What Automation.swift reads from the rest of the app.
let sendMinDb: Float = -60
let sendMaxDb: Float = 12

var fails: [String] = []
var total = 0

func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if ok { print("ok    " + label) }
    else { fails.append(label); print("FAIL  \(label)  \(detail)") }
}
func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) <= eps }

/// Brute-force ∫₀ᵗ rate(τ) dτ, on the warp's own instantaneous rate.
func numericSource(_ w: SpeedWarp, _ t: Double, steps: Int = 200_000) -> Double {
    let n = steps, h = t / Double(n)
    var s = 0.0
    for i in 0..<n { s += w.rate(at: (Double(i) + 0.5) * h) }
    return s * h
}

@main struct Main {
    static func main() {
        // 1. No curve = the static speed.
        let flat = SpeedWarp(points: [], staticRate: 2)
        check("static: W(3) = 6", near(flat.source(at: 3), 6))
        check("static: W⁻¹(6) = 3", near(flat.time(atSource: 6), 3))
        check("static: no engine string", flat.engineString == nil)

        // 2. One point = a plateau everywhere.
        let one = SpeedWarp(points: [AutomationPoint(t: 1, v: 12)], staticRate: 1)
        check("one point +12 st: W(2) = 4", near(one.source(at: 2), 4))
        check("one point: W(0) = 0", near(one.source(at: 0), 0))
        check("one point: W(-1) = -2", near(one.source(at: -1), -2))

        // 3. A straight ramp 0 → +12 st over 2 s: closed form 12/(6 ln2)·(2−1) = 2/ln2.
        let ramp = SpeedWarp(points: [AutomationPoint(t: 0, v: 0), AutomationPoint(t: 2, v: 12)], staticRate: 1)
        check("ramp: W(2) = 2/ln2", near(ramp.source(at: 2), 2 / log(2), 1e-12), "\(ramp.source(at: 2))")
        check("ramp: W(1) matches numeric", near(ramp.source(at: 1), numericSource(ramp, 1), 1e-8))
        check("ramp: holds +12 after", near(ramp.source(at: 3) - ramp.source(at: 2), 2, 1e-12))
        // 2 s of SOURCE on that ramp: the ramp eats 2/ln2 ≈ 2.885 > 2 → inside the ramp.
        let d = ramp.time(atSource: 2)
        // (2/ln2)(2^(t/2) − 1) = 2  ⇒  t = 2·log2(1 + ln2) ≈ 1.519 s.
        check("ramp: W⁻¹(2) = 2·log2(1+ln2)", near(d, 2 * log2(1 + log(2)), 1e-12), "\(d)")
        check("ramp: W(W⁻¹(2)) = 2", near(ramp.source(at: d), 2, 1e-12))

        // 4. Inverse round trip over a bent, multi-point curve, before/inside/after.
        let bent = SpeedWarp(points: [AutomationPoint(t: 0.5, v: -7, c: 0.6),
                                      AutomationPoint(t: 1.7, v: 19, c: -0.3),
                                      AutomationPoint(t: 2.2, v: 3, c: 1),
                                      AutomationPoint(t: 3.0, v: -24)], staticRate: 1)
        var worst = 0.0
        for i in -20...60 {
            let t = Double(i) * 0.07
            worst = max(worst, abs(bent.time(atSource: bent.source(at: t)) - t))
        }
        check("bent: W⁻¹∘W = id (worst \(worst))", worst < 1e-9)
        check("bent: W(2.9) matches numeric", near(bent.source(at: 2.9), numericSource(bent, 2.9), 1e-6),
              "\(bent.source(at: 2.9)) vs \(numericSource(bent, 2.9))")
        check("bent: monotone", (0..<100).allSatisfy { bent.source(at: Double($0) * 0.04) < bent.source(at: Double($0 + 1) * 0.04) })

        // 5. Extremes: ±48 st (×16 / ×1/16).
        let fast = SpeedWarp(points: [AutomationPoint(t: 0, v: 48)], staticRate: 1)
        let slow = SpeedWarp(points: [AutomationPoint(t: 0, v: -48)], staticRate: 1)
        check("+48 st = ×16", near(fast.source(at: 1), 16, 1e-9))
        check("−48 st = ×1/16", near(slow.source(at: 1), 1.0 / 16, 1e-12))
        let clamped = SpeedWarp(points: [AutomationPoint(t: 0, v: 90)], staticRate: 1)
        check("beyond +48 clamped", near(clamped.source(at: 1), 16, 1e-9))

        // 6. The mean rate of a segment does not depend on its length, and equals W's.
        let p = AutomationPoint(t: 0, v: 0, c: 0.4), q = AutomationPoint(t: 1, v: 12)
        let m1 = SpeedWarp.meanRate(p, q)
        let w1 = SpeedWarp(points: [p, q], staticRate: 1)
        let w5 = SpeedWarp(points: [p, AutomationPoint(t: 5, v: 12)], staticRate: 1)
        check("meanRate × 1 s = W(1)", near(m1, w1.source(at: 1), 1e-12))
        check("meanRate × 5 s = W(5)", near(5 * m1, w5.source(at: 5), 1e-9))

        // 7. The reflow: a point's VALUE raised, the points after it stay on their material.
        let old = [AutomationPoint(t: 0, v: 0), AutomationPoint(t: 1, v: 0),
                   AutomationPoint(t: 2, v: 0), AutomationPoint(t: 3, v: 0)]
        let oldW = SpeedWarp(points: old, staticRate: 1)
        var edited = old
        edited[1].v = 12                                       // the hand raised point 1
        let re = SpeedWarp.reflowed(old: old, new: edited, oldWarp: oldW)
        let newW = SpeedWarp(points: re, staticRate: 1)
        check("reflow: the edited point keeps its time", near(re[1].t, 1))
        check("reflow: point 0 untouched", near(re[0].t, 0))
        check("reflow: point 2 on its material (source 2)", near(newW.source(at: re[2].t), 2, 1e-9), "\(re[2].t)")
        check("reflow: point 3 on its material (source 3)", near(newW.source(at: re[3].t), 3, 1e-9))
        check("reflow: a speed-up brings the later points EARLIER", re[2].t < 2 && re[3].t < 3)
        check("reflow: storage order kept", re.map(\.v) == edited.map(\.v))

        // 8. A point MOVED in time stays under the hand; the others follow their material.
        var moved = old
        moved[1].t = 1.5; moved[1].v = -12
        let re2 = SpeedWarp.reflowed(old: old, new: moved, oldWarp: oldW)
        let w2 = SpeedWarp(points: re2, staticRate: 1)
        check("moved: stays at 1.5", near(re2[1].t, 1.5))
        check("moved: point 2 on source 2", near(w2.source(at: re2[2].t), 2, 1e-9))
        check("moved: point 3 on source 3", near(w2.source(at: re2[3].t), 3, 1e-9))

        // 9. No point untouched (a script replacing the curve): nothing moves.
        let all = [AutomationPoint(t: 0.3, v: 5), AutomationPoint(t: 1.1, v: -5)]
        check("all new: unchanged", SpeedWarp.reflowed(old: old, new: all, oldWarp: oldW) == all)

        // 10. The first point of a curve, on the static value: nothing heard changes.
        let first = [AutomationPoint(t: 0.7, v: Float(SpeedWarp.semitones(forRate: 1.5)))]
        let wf = SpeedWarp(points: first, staticRate: 1.5)
        check("first point on the static value: W unchanged", near(wf.source(at: 2), 3, 1e-6))

        // 11. Unreachable material: a huge speed-up just before an untouched point.
        var big = old
        big[1].v = 48
        let re3 = SpeedWarp.reflowed(old: old, new: big, oldWarp: oldW)
        check("unreachable: still increasing in time", re3[1].t < re3[2].t && re3[2].t < re3[3].t,
              "\(re3.map(\.t))")

        // 12. Engine string: one knot per straight segment, 32 per bent one.
        check("engine: straight ramp = 2 knots", ramp.engineString?.split(separator: ";").count == 2)
        check("engine: bent curve has its pieces", (bent.engineString?.split(separator: ";").count ?? 0) > 32)

        print(fails.isEmpty ? "ALL PASS (\(total))" : "\(fails.count) FAIL / \(total)")
        exit(fails.isEmpty ? 0 : 1)
    }
}
