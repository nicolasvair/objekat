// The « Tempo » band (`Shared/TempoBandGeometry.swift`) and what is laid from the ruler (`Shared/TempoMap.swift`), with no screen.
//
//     swiftc -parse-as-library ../objekat/Shared/TempoMap.swift ../objekat/Shared/TempoText.swift ../objekat/Shared/FineAdjust.swift \
//         ../objekat/Timeline/AutomationSelection.swift ../objekat/Shared/TempoBandGeometry.swift \
//         test_tempo_band.swift -o /tmp/test_tempo_band && /tmp/test_tempo_band
//
// Exit: 0 if every assertion passes, 1 otherwise.

import CoreGraphics
import Foundation

var fails = 0
func check(_ label: String, _ ok: Bool, _ detail: Any = "") { print((ok ? "ok    " : "FAIL  ") + label + (ok ? "" : "  \(detail)")); if !ok { fails += 1 } }
func near(_ a: Double, _ b: Double, _ e: Double = 1e-3) -> Bool { abs(a - b) < e }
func P(_ list: [(Double, Double)]) -> [TempoPoint] { list.map { .init(at: $0.0, bpm: $0.1) } }
func S(_ list: [(Double, Int, Int)]) -> [TimeSignatureChange] { list.map { .init(at: $0.0, numerator: $0.1, denominator: $0.2) } }

@main
enum TempoBandTest {
    static func main() {
        let plain = TempoMap(bpm: 120)
        // I-TMP-04, a passage.
        let p = plain.passage(16..<32, bpm: 90, signature: (3, 4))
        check("a passage: a jump at either end, what held before after it", p.points == P([(0, 120), (16, 120), (16, 90), (32, 90), (32, 120)]), p.points)
        check("a passage: its signature, and the one before after it", p.signatures == S([(0, 4, 4), (16, 3, 4), (32, 4, 4)]), p.signatures)
        check("a passage from the start: no jump there", plain.passage(0..<8, bpm: 90, signature: nil).points == P([(0, 90), (8, 90), (8, 120)]))
        let ramp = TempoMap(points: P([(0, 60), (40, 100)]))
        let q = ramp.passage(10..<20, bpm: 150, signature: nil)
        check("a passage in a ramp: the ramp goes on after it", near(q.bpm(atBeat: 30), ramp.bpm(atBeat: 30)) && near(q.bpm(atBeat: 5), ramp.bpm(atBeat: 5)) && near(q.bpm(atBeat: 15), 150), q.points)
        check("a passage laid twice changes nothing more", q.passage(10..<20, bpm: 150, signature: nil) == q, q.passage(10..<20, bpm: 150, signature: nil).points)
        check("a passage at the tempo and signature that hold: nothing", plain.passage(4..<8, bpm: 120, signature: (4, 4)) == plain)

        // I-TMP-05, the changes of signature.
        let marked = plain.markingSignature(at: 16), c = marked.settingSignature(1, 3, 4)
        check("a marker says what holds", marked.signatures == S([(0, 4, 4), (16, 4, 4)]) && marked.barIndex(atBeat: 20) == plain.barIndex(atBeat: 20))
        check("none at the start, nor where there is one", plain.markingSignature(at: 0) == plain && c.markingSignature(at: 16) == c)
        check("a change of signature", c.signatures == S([(0, 4, 4), (16, 3, 4)]))
        check("carried anywhere: the bar before it is cut short", c.movingSignature(1, to: 26.5).signatures == S([(0, 4, 4), (26.5, 3, 4)]) && c.movingSignature(1, to: 26.5).bar(6).end == 26.5)
        check("never onto the start, nor onto another", c.movingSignature(1, to: 0) == c && c.markingSignature(at: 28).settingSignature(2, 5, 4).movingSignature(2, to: 16).signatures.count == 3)
        check("taken away; the first one stays", c.removingSignature(1) == plain && c.removingSignature(0) == c)
        check("the one that holds is changed in place", c.settingSignature(1, 6, 8).signatures == S([(0, 4, 4), (16, 6, 8)]))
        check("given back the one before it: the marker stays", c.settingSignature(1, 4, 4) == marked)
        check("the first one is set like the others", plain.settingSignature(0, 3, 4).signatures == S([(0, 3, 4)]))

        // The hand under a ramp: the point stays where the hand is.
        let m = TempoMap(points: P([(0, 100), (16, 140), (32, 80), (32, 120), (64, 90)]))
        for (i, t, bpm) in [(1, 5.0, 170.0), (1, 9.0, 60.0), (2, 20.0, 80.0), (4, 40.0, 200.0), (0, 2.0, 100.0), (1, 14.5, 140.0)] {
            var out = m.points; out[i].bpm = bpm; out[i].at = m.beat(ofPoint: i, laidAt: t, bpm: bpm)
            check("point \(i) at \(bpm) laid at \(t) s falls there", near(m.with(points: out).time(at: out[i].at), t, 1e-6), m.with(points: out).time(at: out[i].at))
        }

        // The band.
        func geo(_ m: TempoMap, origin: Double = 0) -> TempoBandGeometry { .init(frame: TempoFrame(map: m, origin: origin), pps: 50, top: 50, height: 44, scale: TempoBandGeometry.scale(of: m)) }
        let g = geo(m)
        check("the scale fits the points", g.scale.contains(80) && g.scale.contains(140) && g.scale.upperBound - g.scale.lowerBound < 75, g.scale)
        check("one tempo: twenty beats around it", geo(plain).scale == 110...130)
        check("there and back", near(g.bpm(atY: g.y(97)), 97) && near(g.beat(atX: g.x(21)), 21))
        func at(_ i: Int) -> CGPoint { CGPoint(x: g.x(m.points[i].at), y: g.y(m.points[i].bpm)) }
        check("a point under the hand", m.points.indices.allSatisfy { g.hit(at($0)) == .point($0) })
        let mid = CGPoint(x: g.x(8), y: g.y(m.bpm(atBeat: 8)))
        check("the line holds by its two ends, by one past the last", g.hit(mid) == .line([0, 1]) && g.hit(CGPoint(x: g.x(90), y: g.y(90))) == .line([4]))
        check("one tempo: no point to take, the line sets it", geo(plain).hit(CGPoint(x: 0, y: geo(plain).y(120))) == .line([0]))
        check("away from the line, nothing", g.hit(CGPoint(x: g.x(8), y: 92)) == .empty)
        check("a zone takes its points, both sides of a jump", g.points(in: 10...32) == [1, 2, 3] && geo(plain).points(in: 0...9).isEmpty)
        check("a frame from two points on", g.box(of: [1]) == nil && g.box(of: [1, 2]) != nil && g.hit(CGPoint(x: g.box(of: [1, 2])!.minX, y: 72), picked: [1, 2]) == .grip(.left))

        let free: (Double, TempoFrame) -> Double = { t, _ in t }
        func drag(_ part: TempoBandGrab.Part, _ from: CGPoint, _ dx: Double, _ dy: Double, fine: Bool = false, _ snap: @escaping (Double, TempoFrame) -> Double) -> TempoMap {
            var s = TempoBandGrab(geo: g, part: part, start: from, fine: fine)
            return s.map(at: CGPoint(x: from.x + dx, y: from.y + dy), fine: fine, snapped: snap)
        }
        let up = drag(.line([0, 1]), mid, 30, -7, free)
        check("the line raised in one piece, by whole numbers, in place", up.points[0].bpm == (100 + 7 * g.bpmPerPoint).rounded() && up.points[1].bpm - up.points[0].bpm == 40 && up.points.map(\.at) == m.points.map(\.at), up.points)
        let tenth = drag(.line([0, 1]), mid, 0, -7, fine: true, free)
        check("under ⇧, by tenths", near(tenth.points[0].bpm, ((100 + 0.7 * g.bpmPerPoint) * 10).rounded() / 10, 1e-9) && tenth.points[0].bpm != 100, tenth.points)
        let one = drag(.point(1), at(1), 60, 9, free)
        check("a point follows the hand, whatever the ramps", near(one.time(at: one.points[1].at) * 50, Double(at(1).x) + 60, 0.01), one.points)
        check("raised alone, it does not leave its place", drag(.point(1), at(1), 3, -9, free).points[1].at == 16)
        let beats: (Double, TempoFrame) -> Double = { t, f in f.time(at: f.beat(at: t).rounded()) }
        let on = drag(.point(1), at(1), 60, 9, beats)
        check("on the grid: a whole beat of the map being made", on.points[1].at == on.points[1].at.rounded() && on.points[1].at > 16, on.points)
        check("several: the same step in time and in value", { var s = TempoBandGrab(geo: g, part: .points([1, 2], lead: 1), start: at(1), fine: false)
            let r = s.map(at: CGPoint(x: at(1).x + 40, y: at(1).y - 5), fine: false, snapped: beats), h = s.held.sorted().map { r.points[$0] }
            return h.count == 2 && h[0].at > 16 && near(h[1].at - h[0].at, 16) && h[0].bpm - 140 == h[1].bpm - 80 && h[0].bpm > 140 && r.points[0] == m.points[0] }())
        check("never past the bounds", drag(.line([0, 1]), mid, 0, -900, free).points[1].bpm == 300 && drag(.line([0, 1]), mid, 0, 900, free).points[0].bpm == 20)
        let box = g.box(of: [1, 2])!
        let wide = drag(.grip(.right, [1, 2]), CGPoint(x: box.maxX, y: 72), 100, 0, free)
        check("the frame stretches time, the other edge still", wide.points.contains { $0.at == 16 && $0.bpm == 140 } && near(wide.points.first { $0.bpm == 80 }!.at, g.beat(atX: Double(box.maxX) + 100)), wide.points)
        let tall = drag(.grip(.top, [1, 2]), CGPoint(x: box.midX, y: box.minY), 0, -22, free)
        check("pulled by its top, the tempi keep their proportions", tall.points[1].bpm == 210 && tall.points[2].bpm == 120, tall.points)

        // Copied, pasted.
        let took = TempoPassage(m, picked: [1, 2, 3], zone: 12...36)
        let laid = took.laid(on: m, at: 60)
        check("pasted: the points of the zone, in place of what was there", laid.points == P([(0, 100), (16, 140), (32, 80), (32, 120), (64, 140), (80, 80), (80, 120)]), laid.points)
        check("pasted on one tempo", took.laid(on: plain, at: 0).points == P([(4, 140), (20, 80), (20, 120)]))
        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)
    }
}
