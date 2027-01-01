// The tempo map (`Shared/TempoMap.swift`, M-TMP-01 to 05 and 12), asserted with no screen.
//
//     swiftc -parse-as-library ../objekat/Shared/TempoMap.swift test_tempo_map.swift -o /tmp/tm && /tmp/tm

import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, _ detail: Any = "") { print((ok ? "ok    " : "FAIL  ") + what + (ok ? "" : "  \(detail)")); if !ok { failures += 1 } }
func near(_ a: Double, _ b: Double, _ e: Double = 1e-9) -> Bool { abs(a - b) < e }

@main struct Runner { static func main() {
    let one = TempoMap(bpm: 120)
    check(near(one.time(at: 4), 2) && near(one.beat(at: 2), 4) && near(one.beat(at: -1), -2), "one tempo, before zero too")

    // 60 -> 120 in 6 crotchets: at a mean of 90, they last 4 s.
    let ramp = TempoMap(points: [.init(at: 0, bpm: 60), .init(at: 6, bpm: 120)])
    check(near(ramp.time(at: 6), 4), "a ramp lasts its crotchets at the mean tempo", ramp.time(at: 6))
    check(near(ramp.bpm(atTime: 2), 90), "straight in time: 90 half-way through the seconds", ramp.bpm(atTime: 2))
    check(near(ramp.time(at: 8), 5), "level after the last point")
    check(near(ramp.time(at: -1), -1), "level before the first")
    var worst = 0.0, sum = 0.0
    for i in -200...1200 { let q = Double(i) / 100; worst = max(worst, abs(ramp.beat(at: ramp.time(at: q)) - q)) }
    check(worst < 1e-9, "there and back", worst)
    for i in 0..<400_000 { sum += ramp.bpm(atTime: (Double(i) + 0.5) * 1e-5) / 60 * 1e-5 }
    check(near(sum, 6, 1e-6), "the beats are the integral of the tempo", sum)

    let jump = TempoMap(points: [.init(at: 0, bpm: 60), .init(at: 4, bpm: 60), .init(at: 4, bpm: 120)])
    check(near(jump.time(at: 4), 4) && near(jump.time(at: 6), 5) && jump.bpm(atBeat: 4) == 120, "two points at one place jump")
    check(near(jump.beat(at: 3), 3) && near(jump.beat(at: 5), 6), "… and back")
    let late = TempoMap(points: [.init(at: 4, bpm: 60), .init(at: 8, bpm: 120)])
    check(near(late.time(at: 0), 0) && near(late.time(at: 4), 4), "the zero stays the zero when the first point is later")
    check(TempoMap(bpm: 5).points[0].bpm == 20 && TempoMap(bpm: 999).points[0].bpm == 300, "20 to 300")

    let six = TempoMap(bpm: 120, numerator: 6, denominator: 8)
    check(near(six.bar(1).start, 3) && near(six.signatures[0].beatLength, 0.5), "6/8 is three crotchets, its beats quavers")
    let sigs = TempoMap(points: one.points, signatures: [.init(at: 0, numerator: 4, denominator: 4), .init(at: 10, numerator: 3, denominator: 4)])
    check(sigs.bar(2).start == 8 && sigs.bar(2).end == 10, "the bar before a change is cut short", sigs.bar(2))
    check(sigs.bar(3).start == 10 && sigs.bar(4).start == 13, "the change opens a bar")
    check(sigs.barIndex(atBeat: 9.9) == 2 && sigs.barIndex(atBeat: 10) == 3 && sigs.barIndex(atBeat: -1) == -1, "bar numbers")
    check(sigs.snapped(9.8, step: 4) == 10 && sigs.snapped(11.2, step: 1) == 11, "the grid lands on the change")

    func shape(_ m: TempoMap) -> [[Double]] { m.points.map { [$0.at, $0.bpm] } }
    let ins = jump.inserting(2, at: 2)
    check(near(ins.time(at: 6), 6) && near(ins.time(at: 8), 7), "time inserted takes the tempo of the place", shape(ins))
    let insRamp = ramp.inserting(3, at: 6)
    check(near(insRamp.time(at: 6), 4) && near(insRamp.time(at: 9), 5.5), "… at the end of a ramp too", shape(insRamp))
    let mid = ramp.inserting(2, at: 3), v = ramp.bpm(atBeat: 3)
    check(near(mid.time(at: 5), ramp.time(at: 3) + 120 / v) && near(mid.time(at: 8) - mid.time(at: 5), 4 - ramp.time(at: 3)), "inside a ramp: both halves unchanged", shape(mid))
    check(mid.removing(3..<5).time(at: 6).distance(to: 4).magnitude < 1e-9, "… and removed again", shape(mid.removing(3..<5)))
    let rem = jump.removing(3..<5)
    check(near(rem.time(at: 3), 3) && near(rem.time(at: 5), 4), "time removed: what follows keeps its tempo", shape(rem))
    let dup = jump.duplicating(3..<5)
    check(near(dup.time(at: 5), 4.5) && near(dup.time(at: 6), 5.5) && near(dup.time(at: 7), 6), "time duplicated copies the zone's", shape(dup))
    let sIns = sigs.inserting(4, at: 4), sRem = sigs.removing(8..<11), sDup = sigs.duplicating(8..<13)
    check(sIns.signatures.map(\.at) == [0, 14], "insertion: the change goes later", sIns.signatures)
    check(sRem.signatures.map(\.at) == [0, 8] && sRem.signatures[1].numerator == 3, "removal: what follows keeps its signature", sRem.signatures)
    check(sDup.signatures.map(\.at) == [0, 10, 13, 15], "duplication: 4/4 again, then 3/4", sDup.signatures)

    let back = try! JSONDecoder().decode(TempoMap.self, from: JSONEncoder().encode(ramp))
    check(back == ramp && near(back.time(at: 6), 4), "written and read")
    let f = TempoFrame(map: ramp, origin: 10)
    check(near(f.time(at: 6), 14) && near(f.time(from: 10, plus: 6), 14) && near(f.beats(from: 10, to: 14), 6), "laid on the timeline")
    print("\(failures) failed"); exit(failures == 0 ? 0 : 1)
} }
