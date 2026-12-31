// The hand on the curves of the notes (`Timeline/MidiCurveGeometry.swift`): what is under it, what it sets, the frame.
//
//     swiftc -parse-as-library @sound_object.files ../objekat/Timeline/MidiCurveGeometry.swift \
//         ../objekat/Timeline/AutomationSelection.swift ../objekat/Shared/FineAdjust.swift ../objekat/Shared/Tuning.swift \
//         test_midi_curve_geometry.swift -o /tmp/tmcg && /tmp/tmcg
import CoreGraphics
import Foundation

@main struct Main {
    static func main() {
        var failed = 0
        func check(_ label: String, _ ok: Bool) { print(ok ? "ok    \(label)" : "FAIL  \(label)"); if !ok { failed += 1 } }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-4 }
        typealias G = MidiCurveGeometry
        typealias P = AutomationPoint
        let a = UUID(), b = UUID(), e = UUID()
        // a: beats 0…4, one point masked past the end; b: over it in time, two rows up; e: no curve. 100 px a beat, 10 a semitone.
        let pa = [P(t: 0, v: 0, c: 0.6), P(t: 2, v: 2), P(t: 3, v: 2), P(t: 6, v: 9)]
        let g = G(kind: .bend, pxPerBeat: 100, pxPerUnit: 10, traces: [
            .init(noteID: a, start: 0, length: 4, points: pa, y0: 200),
            .init(noteID: b, start: 1, length: 2, points: [P(t: 1, v: 0)], y0: 180),
            .init(noteID: e, start: 5, length: 1, points: [], y0: 100)])
        let ta = g.trace(a)!

        print("under the hand")
        check("a point", g.hit(at: .init(x: 3, y: 202)) == .point(.init(noteID: a, index: 0)))
        // Both notes have a point at (200, 180).
        check("two points at one place: the note selected answers", g.hit(at: .init(x: 200, y: 180), first: [b]) == .point(.init(noteID: b, index: 0))
              && g.hit(at: .init(x: 200, y: 180), first: [a]) == .point(.init(noteID: a, index: 1)))
        check("the selected ones first, not only", g.hit(at: .init(x: 3, y: 202), first: [b]) == .point(.init(noteID: a, index: 0)))
        let yl = g.y(ta, g.value(ta, at: 1))
        check("a line that bends", g.hit(at: .init(x: 100, y: yl + 3), first: [a]) == .line(a, points: [0, 1], owner: 0))
        check("a flat one does not", g.hit(at: .init(x: 250, y: 180), first: [a]) == .line(a, points: [1, 2], owner: nil))
        check("the end of a note: the line towards the masked point", g.hit(at: .init(x: 380, y: g.y(ta, g.value(ta, at: 3.8)))) == .line(a, points: [2, 3], owner: 2))
        check("a note with no curve: its line", g.hit(at: .init(x: 550, y: 103)) == .line(e, points: [], owner: nil))
        check("off the notes: nothing", g.hit(at: .init(x: 480, y: 100)) == nil && g.hit(at: .init(x: 550, y: 120)) == nil)
        check("a rectangle, without the masked point", g.points(in: .init(x: -5, y: 0, width: 1000, height: 400)).count == 4
              && g.points(in: .init(x: -5, y: 0, width: 1000, height: 400), among: [b]).count == 1)

        print("the line drawn")
        let line = g.path(ta)
        check("from the note's start to its end", near(line.first!.x, 0) && near(line.last!.x, 400) && near(line.last!.y, g.y(ta, g.value(ta, at: 4))))
        check("through its points, never backwards", line.contains { near($0.x, 200) && near($0.y, 180) } && zip(line, line.dropFirst()).allSatisfy { $0.x <= $1.x })
        check("curved: it follows the value played", line.allSatisfy { p in p.x == 0 || near(p.y, g.y(ta, g.value(ta, at: p.x / 100))) })
        check("no curve: at rest", g.path(g.trace(e)!).map(\.y) == [100, 100])

        print("what the hand sets")
        check("a tenth, held at the whole ones", near(Double(G.rounded(1.43, .bend, fine: false)), 1.4) && G.rounded(1.88, .bend, fine: false) == 2)
        check("⇧: a hundredth, not held", near(Double(G.rounded(1.884, .bend, fine: true)), 1.88))
        let third = Double(G.rounded(-0.05, .bend, fine: false, held: -0.137))
        check("held at a true height, no longer at the whole one", near(third, -0.137) && near(Double(G.rounded(0.02, .bend, fine: false, held: -0.137)), 0)
              && near(Double(G.rounded(-0.05, .bend, fine: true, held: -0.137)), -0.05))
        check("within the range", G.rounded(60, .bend, fine: false) == 48 && G.rounded(-1, .pressure, fine: true) == 0)
        let origs = [a: pa]
        let m = G.moved(origs, [.init(noteID: a, index: 1)], dt: 1.5, dv: 1, .bend)
        check("a point carried past another: in order, still taken", m.curves[a]!.map(\.t) == [0, 3, 3.5, 6] && m.taken == [.init(noteID: a, index: 2)] && m.curves[a]![2].v == 3)
        let up = G.moved([a: [P(t: 0, v: 40), P(t: 1, v: 47)]], [.init(noteID: a, index: 0), .init(noteID: a, index: 1)], dt: 0, dv: 5, .bend)
        check("together to the ceiling, differences kept", up.curves[a]!.map(\.v) == [41, 48])

        print("the frame")
        let two: Set<MidiCurvePointRef> = [.init(noteID: a, index: 0), .init(noteID: a, index: 1)]
        check("none under two points", g.frame(of: [.init(noteID: a, index: 0)], bandHeight: nil) == nil)
        let f = g.frame(of: two, bandHeight: nil)!
        check("round the points, no grip on one", f.span == .init(t0: 0, t1: 2) && f.box == CGRect(x: -10, y: 170, width: 220, height: 40))
        let wide = G.transformed(origs, two, .init(valueK: 2, time: .scale(anchor: 0, k: 0.5)), starts: [a: 0], .bend)
        check("the bend grows round the note's pitch, time stretches", wide.curves[a]![1] == P(t: 1, v: 4) && wide.curves[a]![0].v == 0 && wide.curves[a]![0].c == 0.6)
        let low = G.transformed(origs, two, .init(valueK: 2, anchorHigh: true), starts: [a: 0], .bend)
        check("pulled by the bottom: the same", low.curves[a]![1].v == 4)
        let press = G.transformed([a: [P(t: 0, v: 0.5), P(t: 1, v: 1)]], two, .init(valueK: 0.5, anchorHigh: true), starts: [a: 0], .pressure)
        check("a pressure pulled by the bottom keeps its top", press.curves[a]!.map(\.v) == [0.75, 1])
        let late = G.transformed([b: [P(t: 1, v: 0)]], [.init(noteID: b, index: 0)], .init(time: .scale(anchor: 0, k: 2)), starts: [b: 1], .bend)
        check("times are the clip's, whatever the note", late.curves[b]![0].t == 3)
        print(failed == 0 ? "ALL PASS" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)
    }
}
