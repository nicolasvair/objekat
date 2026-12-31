// What follows the reference (`Shared/ReferenceTuning.swift`): when a content plays, which chord holds, where the degrees sound.
//
//     swiftc -parse-as-library ../objekat/Shared/ReferenceTuning.swift test_reference_tuning.swift -o /tmp/trt && /tmp/trt
import Foundation

@main struct Main {
    static func main() {
        var failed = 0
        func check(_ label: String, _ ok: Bool, _ detail: Any = "") { print(ok ? "ok    \(label)" : "FAIL  \(label)   \(detail)"); if !ok { failed += 1 } }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }
        func r(_ n: Double, _ d: Double) -> Double { 12 * log2(n / d) }
        let third = r(5, 4), fifth = r(3, 2)

        let c = ChordFit.deviations([60, 60 + third, 60 + fifth])
        check("in the chord: its own heights", near(c[0], 0) && near(c[4], third - 4) && near(c[7], fifth - 7), c)
        check("A over C E G: 5/3, a fourth over the E", near(c[9], r(5, 3) - 9), c[9])
        check("D: 9/8, a fifth over the G", near(c[2], r(9, 8) - 2), c[2])
        check("B: 15/8", near(c[11], r(15, 8) - 11), c[11])
        check("never past a quarter tone", c.allSatisfy { abs($0) <= 0.5 + 1e-6 })
        check("the lowest of two E", near(ChordFit.deviations([60, 64.1, 76 - 0.2])[4], 0.1))
        let moved = ChordFit.deviations([60.3, 60.3 + third, 60.3 + fifth])
        check("a chord higher takes all with it", (0..<12).allSatisfy { near(moved[$0] - 0.3, c[$0]) || abs(moved[$0]) > 0.19 }, moved)
        check("no chord: the piano", ChordFit.deviations([]) == Array(repeating: 0, count: 12))

        typealias N = ReferenceTuning.Note
        // C then F, a silence, G.
        let ref = ReferenceTuning([N(start: 1, end: 2, height: 60), N(start: 1, end: 1.97, height: 60 + third),
                                   N(start: 2, end: 3, height: 65.2), N(start: 5, end: 6, height: 67.1)])!
        func e(_ t: Double) -> Double { ref.height(64, at: t) - 64 }
        check("held over its length", near(e(1.5), third - 4), e(1.5))
        check("before the first, the first", near(e(0), third - 4), e(0))
        check("50 ms before the next: the next", near(ref.height(65, at: 1.96), 65.2) && !near(ref.height(65, at: 1.9), 65.2))
        check("in a silence, the last", near(ref.height(65, at: 4), 65.2))
        check("after the last, the last", near(ref.height(67, at: 99), 67.1) && near(ref.height(43, at: 5), 43.1))
        let let_go = ReferenceTuning([N(start: 0, end: 1, height: 60), N(start: 0, end: 1.02, height: 60 + third)])!
        check("fingers that leave one after the other: the whole chord", near(let_go.height(60, at: 3), 60) && near(let_go.height(64, at: 3), 60 + third))
        check("nothing dictates: none", ReferenceTuning([]) == nil && ReferenceTuning([N(start: 1, end: 1, height: 60)]) == nil)
        check("the nearest line", near(ref.nearest(pitch: 60, bend: 4.2, at: 1.5), third) && near(ref.nearest(pitch: 64, bend: 0, at: 1.5), third - 4))

        typealias T = TimePass
        check("a window", T.through([.whole], start: 2, end: 5) == [T(shift: 0, from: 2, to: 5)])
        let loop = T.through([.whole], start: 2, end: 5, loop: (1, 2))
        check("a loop: the edge plays IN", loop == [T(shift: -1, from: 2, to: 3), T(shift: 0, from: 3, to: 4), T(shift: 1, from: 4, to: 5)], loop)
        let before = T.through([.whole], start: 2, end: 4, loop: (-0.5, 0.5))
        check("IN before the edge: in the middle of a turn", before == [T(shift: 0, from: 2, to: 2.5), T(shift: 1, from: 2.5, to: 3.5), T(shift: 2, from: 3.5, to: 4)], before)
        let nested = T.through(loop, start: 3.5, end: 3.75)
        check("in a loop, at every turn", nested.map(\.from) == [2.5, 3.5, 4.5] && nested.map(\.to) == [2.75, 3.75, 4.75], nested)
        check("outside the pattern: never", T.through(T.through([.whole], start: 2, end: 2.5, loop: (0, 1)), start: 2.6, end: 2.9).isEmpty)
        check("a tiny loop has an end", T.through([.whole], start: 0, end: 1e6, loop: (0, 0.01)).count == T.most)
        print(failed == 0 ? "ALL PASS" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)
    }
}
