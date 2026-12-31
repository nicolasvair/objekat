// The grid that is drawn and that snaps (`Shared/SnapGrid.swift`), and the scale of the MIDI editor (`Shared/BeatScale.swift`),
// asserted with no screen.
//
//     swiftc -parse-as-library ../objekat/Shared/TempoMap.swift ../objekat/Shared/SnapGrid.swift ../objekat/Shared/BeatScale.swift \
//         test_snap_grid.swift -o /tmp/test_snap_grid && /tmp/test_snap_grid
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails = 0
func check(_ label: String, _ ok: Bool, _ detail: Any = "") { print((ok ? "ok    " : "FAIL  ") + label + (ok ? "" : "  \(detail)")); if !ok { fails += 1 } }
func near(_ a: Double, _ b: Double, _ e: Double = 1e-6) -> Bool { abs(a - b) < e }
func near(_ a: [Double], _ b: [Double]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { near($0, $1, 1e-4) } }
func bars(_ g: SnapGrid, _ lo: Double, _ hi: Double) -> [(Int, Double)] {
    g.lines(from: lo, to: hi).compactMap { if case .bar(let n, _) = $0.kind { return (n, $0.time) } else { return nil } }
}

@main
enum SnapGridTest {
    static func main() {
        // One tempo: what the grid was before the maps, step for step.
        for (bpm, num, den) in [(120.0, 4, 4), (97, 3, 4), (140, 6, 8), (60, 7, 8), (200, 5, 4)] {
            let f = TempoFrame(map: TempoMap(bpm: bpm, numerator: num, denominator: den))
            for pps in [0.5, 2, 5, 11, 20, 40, 55, 90, 160, 300, 900] {
                let beat = 60 / bpm * 4 / Double(den), bar = beat * Double(num), bpx = beat * pps, barPx = bar * pps
                let anchor = BarLadder.anchor(barWidthPx: barPx, minPx: 24)
                var step = bar * anchor
                if anchor > 1 && barPx >= 10 { step = bar }
                if bpx <= 24 && num >= 4 && bar / 2 * pps > 24 { step = bar / 2 }
                if bpx > 24 { step = beat }
                if bpx / 2 > 24 { step = beat / 2 }
                if bpx / 4 > 24 { step = beat / 4 }
                let g = SnapGrid.bars(f, pixelsPerSecond: pps)
                var bad: [String] = []
                for k in 0..<400 {
                    let t = Double(k) * 0.3137159 + 0.0111
                    // Within a bar the steps start again from its first beat (5/4 or 7/8 cut in halves).
                    let inBar = step < bar, base = inBar ? (t / bar).rounded(.down) * bar : 0
                    var want = base + ((t - base) / step).rounded() * step
                    if inBar { want = min(want, base + bar); if base + bar - t < abs(want - t) { want = base + bar } }
                    if !near(g.nearest(to: t), want) { bad.append("\(t): \(g.nearest(to: t)) for \(want)") }
                }
                check("one tempo \(bpm) \(num)/\(den) at \(pps) px/s", bad.isEmpty, bad.prefix(3))
            }
        }
        let s = SnapGrid.seconds(pixelsPerSecond: 100)
        check("seconds: the finest step the zoom shows", near(s.nearest(to: 1.3), 1.5) && near(s.nearest(to: -0.2), 0), s)
        check("seconds: the lines", near(Array(Set(s.lines(from: 0.9, to: 2.1).map(\.time))).sorted(), [1, 1.5, 2]), s.lines(from: 0.9, to: 2.1))

        // A jump from 120 to 60 at bar 3: bars twice as long, twice as many lines in them.
        let jump = TempoFrame(map: TempoMap(points: [.init(at: 0, bpm: 120), .init(at: 8, bpm: 120), .init(at: 8, bpm: 60)]))
        let g = SnapGrid.bars(jump, pixelsPerSecond: 60)
        check("a jump: the bars stand on the map", near(bars(g, 0, 12.5).map(\.1), [0, 2, 4, 8, 12]), bars(g, 0, 12.5))
        check("a jump: the slower passage is divided further", near(g.cell(at: 1.1).lower, 1) && near(g.cell(at: 1.1).upper, 1.5) && near(g.cell(at: 5.1).upper, 5.5), (g.cell(at: 1.1), g.cell(at: 5.1)))
        // What is drawn is what snaps.
        let ramp = TempoFrame(map: TempoMap(points: [.init(at: 0, bpm: 60), .init(at: 32, bpm: 180)],
                                            signatures: [.init(at: 0, numerator: 4, denominator: 4), .init(at: 10, numerator: 3, denominator: 4), .init(at: 22, numerator: 6, denominator: 8)]), origin: 1.5)
        for pps in [1.0, 4, 9, 30, 120, 500] {
            let g = SnapGrid.bars(ramp, pixelsPerSecond: pps), times = Set(g.lines(from: 0, to: 60).map { ($0.time * 1e5).rounded() })
            let missed = (0..<300).map { Double($0) * 0.13 + 2 }.filter { t in !times.contains { abs($0 - g.nearest(to: t) * 1e5) < 2 } }
            check("a ramp and three signatures: what snaps is drawn, at \(pps) px/s", missed.isEmpty, missed.prefix(4))
        }
        check("a signature opens a bar, the one before cut short", bars(SnapGrid.bars(ramp, pixelsPerSecond: 60), 0, 30).map { ($0.1 * 1000).rounded() }
            .contains(((ramp.time(at: 10)) * 1000).rounded()), bars(SnapGrid.bars(ramp, pixelsPerSecond: 60), 0, 30))
        check("before a group's bar 1 the bars go on, numbered down", bars(SnapGrid.bars(TempoFrame(map: TempoMap(bpm: 120), origin: 5), pixelsPerSecond: 60), 0.5, 5.5).map(\.0) == [-1, 0, 1])

        let b = BeatScale(frame: ramp, start: 3, pixelsPerSecond: 100)
        check("the MIDI scale: there and back", (0..<60).allSatisfy { near(b.beat(atX: b.x(Double($0) * 0.61)), Double($0) * 0.61) })
        check("the MIDI scale: a beat is drawn where it sounds", near(b.x(4), (ramp.time(from: 3, plus: 4) - 3) * 100))
        let snapped = b.snapped(3.3, to: .bars(ramp, pixelsPerSecond: 100))
        check("the MIDI scale: snapped on the map's lines", near(SnapGrid.bars(ramp, pixelsPerSecond: 100).nearest(to: 3 + b.seconds(3.3)), 3 + b.seconds(snapped)))
        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)
    }
}
