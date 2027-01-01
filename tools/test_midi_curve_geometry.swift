// The hand on the curves of the notes (`Timeline/MidiCurveGeometry.swift`): what is under it, what it sets, the frame.
//
//     swiftc -parse-as-library @sound_object.files ../objekat/Shared/BeatScale.swift ../objekat/Timeline/MidiCurveGeometry.swift \
//         ../objekat/Timeline/AutomationSelection.swift ../objekat/Shared/FineAdjust.swift \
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
        let g = G(kind: .bend, scale: BeatScale(pxPerBeat: 100), pxPerUnit: 10, traces: [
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

        print("on a note's body (I-MID-34)")
        // Rows of 24 px: a sixth is 4 px; `a` has its first point at (0, 200).
        let h = G(kind: .bend, scale: BeatScale(pxPerBeat: 100), pxPerUnit: 24, traces: [.init(noteID: a, start: 0, length: 4, points: [P(t: 0, v: 0), P(t: 3, v: 0)], y0: 200)])
        let line = G.Hit.line(a, points: [0, 1], owner: nil), start = G.Hit.point(.init(noteID: a, index: 0))
        check("the line within a sixth of a row, the note beyond", h.hit(at: .init(x: 150, y: 204), under: .body(edge: false)) == line
              && h.hit(at: .init(x: 150, y: 205), under: .body(edge: false)) == nil)
        check("off the notes it reaches further", h.hit(at: .init(x: 150, y: 205)) == line)
        check("the edge wins over the line", h.hit(at: .init(x: 20, y: 200), under: .body(edge: true)) == nil)
        check("... not over a point, in the middle of its height", h.hit(at: .init(x: 2, y: 203), under: .body(edge: true)) == start
              && h.hit(at: .init(x: 2, y: 206), under: .body(edge: true)) == nil)
        let low = G(kind: .bend, scale: BeatScale(pxPerBeat: 100), pxPerUnit: 8, traces: h.traces)
        check("rows too low: the note's body is the note's", low.hit(at: .init(x: 150, y: 200), under: .body(edge: false)) == nil
              && low.hit(at: .init(x: 150, y: 200)) == line)

        print("the line drawn")
        let drawn = g.path(ta)
        check("from the note's start to its end", near(drawn.first!.x, 0) && near(drawn.last!.x, 400) && near(drawn.last!.y, g.y(ta, g.value(ta, at: 4))))
        check("through its points, never backwards", drawn.contains { near($0.x, 200) && near($0.y, 180) } && zip(drawn, drawn.dropFirst()).allSatisfy { $0.x <= $1.x })
        check("curved: it follows the value played", drawn.allSatisfy { p in p.x == 0 || near(p.y, g.y(ta, g.value(ta, at: p.x / 100))) })
        check("no curve: at rest", g.path(g.trace(e)!).map(\.y) == [100, 100])

        print("what the hand sets")
        check("free: a tenth, even close to a whole one", near(Double(G.rounded(1.43, .bend, fine: false)), 1.4) && near(Double(G.rounded(1.88, .bend, fine: false)), 1.9))
        check("snapped: always on the line", G.rounded(1.43, .bend, fine: false, line: 1) == 1)
        check("⇧: a hundredth, never snapped", near(Double(G.rounded(1.884, .bend, fine: true, line: 2)), 1.88))
        let thirds = TuningGrid(tuning: Tuning(id: "x", name: try! JSONDecoder().decode(Tuning.Name.self, from: Data("\"X\"".utf8)),
                                               degrees: (0..<12).map { .init(ratio: "", deviation: $0 == 4 ? -0.137 : 0) }), root: 0)
        let onE = G.Trace(noteID: a, start: 0, length: 4, points: [], y0: 0, pitch: 64)
        let grid = G(kind: .bend, scale: BeatScale(pxPerBeat: 100), pxPerUnit: 10, traces: [onE], line: { p, b, _ in thirds.nearest(pitch: p, bend: b) }), plain = G(kind: .bend, scale: BeatScale(pxPerBeat: 100), pxPerUnit: 10, traces: [onE])
        func set(_ g: G, _ v: Double, fine: Bool = false, snap: Bool = true) -> Double { Double(g.rounded(onE, v, atBeat: 0, fine: fine, snap: snap)) }
        check("the semitones, from anywhere between", set(plain, 0.45) == 0 && set(plain, 0.55) == 1 && set(plain, -1.4) == -1)
        check("the intervals instead, when they are shown", near(set(grid, 0.3), -0.137) && set(grid, 0.6) == 1)
        check("⌘ lets go: tenths; ⇧: hundredths, snap on or not", near(set(grid, 0.3, snap: false), 0.3) && near(set(grid, -0.05, fine: true), -0.05)
              && near(set(grid, 0.984, fine: true, snap: false), 0.98))
        let pressed = G(kind: .pressure, scale: BeatScale(pxPerBeat: 100), pxPerUnit: 60, traces: [onE])
        // c: a note on C4 that rises a semitone over its two beats, selected; `onE` is tuned to it.
        let c = G.Trace(noteID: b, start: 1, length: 2, points: [P(t: 0, v: 0), P(t: 2, v: 1)], y0: 0, pitch: 60)
        let tuned = G(kind: .bend, scale: BeatScale(pxPerBeat: 100), pxPerUnit: 10, traces: [onE, c], guide: b, just: 12 * log2(1.25))
        func green(_ v: Double, _ beat: Double, snap: Bool = true) -> Double { Double(tuned.rounded(onE, v, atBeat: beat, fine: false, snap: snap)) }
        check("a true third over the note selected", near(green(-0.2, 1), -0.13686) && near(green(-0.2, 0), -0.13686))
        check("... which follows its curve, and holds after its end", near(green(0.8, 3), 0.86314) && near(green(0.8, 9), 0.86314))
        check("the grid when it is nearer; free, neither", green(0.05, 1) == 0 && near(green(-0.2, 1, snap: false), -0.2))
        check("the note selected has no line of its own", tuned.rounded(c, 0.2, atBeat: 1, fine: false, snap: true) == 0)
        check("the pressure has no pitch grid", near(set(pressed, 0.434), 0.43))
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
        let bottom = G.transformed(origs, two, .init(valueK: 2, anchorHigh: true), starts: [a: 0], .bend)
        check("pulled by the bottom: the same", bottom.curves[a]![1].v == 4)
        let off = G.transformed([a: [P(t: 0, v: 0.25), P(t: 1, v: 2.25)]], [.init(noteID: a, index: 0), .init(noteID: a, index: 1)], .init(valueK: 2), starts: [a: 0], .bend)
        check("round the pitch the note starts at", off.curves[a]!.map(\.v) == [0.25, 4.25])
        let press = G.transformed([a: [P(t: 0, v: 0.5), P(t: 1, v: 1)]], two, .init(valueK: 0.5, anchorHigh: true), starts: [a: 0], .pressure)
        check("a pressure pulled by the bottom keeps its top", press.curves[a]!.map(\.v) == [0.75, 1])
        let late = G.transformed([b: [P(t: 1, v: 0)]], [.init(noteID: b, index: 0)], .init(time: .scale(anchor: 0, k: 2)), starts: [b: 1], .bend)
        check("times are the clip's, whatever the note", late.curves[b]![0].t == 3)
        print(failed == 0 ? "ALL PASS" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)
    }
}
