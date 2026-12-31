// An MPE stream becomes notes with their own curves — the pure unit `Mpe`.
//
//     swiftc -parse-as-library ../objekat/Shared/MpeDecoder.swift test_mpe_decoder.swift -o /tmp/tmpe && /tmp/tmpe
//
// Exit: 0 if every assertion passes, 1 otherwise.
import Foundation

@main struct Main {
    static func main() {
        var failed = 0
        func check(_ label: String, _ ok: Bool, _ detail: @autoclosure () -> Any = "") { print(ok ? "ok    \(label)" : "FAIL  \(label)  \(detail())"); if !ok { failed += 1 } }
        typealias M = Mpe.Message
        func m(_ t: Double, _ s: Int, _ a: Int, _ b: Int = 0) -> M { M(at: t, status: UInt8(s), d1: UInt8(a), d2: UInt8(b)) }
        func bend(_ t: Double, _ ch: Int, _ semis: Double, reach: Double = 48) -> M { let v = Int((semis / reach * 8192).rounded()) + 8192; return m(t, 0xE0 | ch, v & 127, v >> 7) }
        func rpn(_ ch: Int, _ n: Int, _ v: Int) -> [M] { [m(0, 0xB0 | ch, 101, 0), m(0, 0xB0 | ch, 100, n), m(0, 0xB0 | ch, 6, v)] }
        func decode(_ l: [M], known: Bool = false) -> Mpe.Decoded? { Mpe.decode(l, end: 10, perSecond: 1, known: known) }
        func near(_ a: Float, _ b: Double, _ e: Double = 0.02) -> Bool { abs(Double(a) - b) < e }
        /// The curve read between its points, as the engine does.
        func at(_ c: [Mpe.Point], _ t: Double) -> Double {
            guard let i = c.lastIndex(where: { $0.t <= t }) else { return Double(c.first?.v ?? 0) }
            guard i + 1 < c.count else { return Double(c[i].v) }
            return Double(c[i].v) + Double(c[i + 1].v - c[i].v) * (t - c[i].t) / (c[i + 1].t - c[i].t)
        }

        print("recognised")
        let two = [bend(0, 1, 0), m(0, 0x91, 60, 90), bend(0.5, 1, 2), m(0.2, 0x92, 64, 80), bend(0.6, 2, -1), m(1, 0x81, 60), m(1.2, 0x82, 64)].sorted { $0.at < $1.at }
        check("two notes, each bent on its channel", decode(two)?.notes.map(\.pitch) == [60, 64])
        check("one note alone could be a plain keyboard", decode([m(0, 0x91, 60, 90), bend(0.5, 1, 2), m(1, 0x81, 60)]) == nil)
        check("... unless its input is known, or says so", decode([m(0, 0x91, 60, 90), bend(0.5, 1, 2)], known: true) != nil
              && decode(rpn(0, 6, 15) + [m(0, 0x91, 60, 90)]) != nil)
        check("notes on the first channel only: not MPE, even known", decode([m(0, 0x90, 60, 90), bend(0.5, 0, 2), m(1, 0x80, 60)], known: true) == nil)
        check("no expression of their own: a plain file on several channels", decode([m(0, 0x91, 60, 90), m(0, 0x92, 64, 90)]) == nil)
        check("chords on a channel: instruments", decode([m(0, 0x91, 60, 9), m(0, 0x91, 64, 9), m(0, 0x92, 67, 9), bend(0.1, 1, 1), bend(0.1, 2, 1)]) == nil)
        check("a program each: instruments", decode([m(0, 0xC1, 5), m(0, 0xC2, 9)] + two) == nil)
        check("a volume each: instruments", decode([m(0, 0xB1, 7, 90), m(0, 0xB2, 7, 100)] + two) == nil)
        check("nothing at all", decode([]) == nil && decode([], known: true) == nil)

        print("the zones")
        let small = decode(rpn(0, 6, 2) + [bend(0, 1, 3), m(0, 0x91, 60, 9), bend(0, 5, 3), m(0, 0x95, 62, 9), bend(0.5, 0, 24)])
        check("outside the zone a note has no curve", small?.notes.map { $0.curves.bend.isEmpty } == [false, true], small as Any)
        check("the master and the rest speak for the clip", small?.shared.count == 2 && small?.shared.last?.status == 0xE0)
        let up = decode(rpn(15, 6, 3) + [bend(0, 14, 5), m(0, 0x9E, 60, 9), m(0.1, 0x90, 50, 9)])
        check("an upper zone", up?.notes[0].curves.bend.count == 1 && near(up!.notes[0].curves.bend[0].v, 5) && up?.notes[1].curves.bend.isEmpty == true)
        check("two zones share the channels", Mpe.members(rpn(0, 6, 10) + rpn(15, 6, 7), known: false) == .init(lower: 1..<8, upper: 8..<15)
              && Mpe.members(rpn(15, 6, 7) + rpn(0, 6, 10), known: false) == .init(lower: 1..<11, upper: 11..<15))
        check("a zone taken back", Mpe.members(rpn(0, 6, 15) + rpn(0, 6, 0), known: false) == nil)
        for a in 0...15 { for b in 0...15 { _ = Mpe.members(rpn(0, 6, a) + rpn(15, 6, b) + rpn(0, 6, b), known: false) } }     // never crashes

        print("the values")
        let reach = decode(rpn(0, 6, 15) + rpn(3, 0, 24) + [bend(0, 1, 12, reach: 24), m(0, 0x91, 60, 9)])
        check("the reach announced on one channel holds for the zone", near(reach!.notes[0].curves.bend[0].v, 12), reach as Any)
        check("the settings are not kept", reach?.shared.isEmpty == true)
        let start = decode([m(0, 0xB1, 74, 127), m(0, 0xD1, 127), bend(0, 1, 7), m(0.5, 0x91, 60, 9), m(0.6, 0x81, 60), m(1, 0xB1, 74, 64), m(1, 0xD1, 0), bend(1, 1, 0), m(1.1, 0x91, 62, 9)], known: true)!
        check("what was set before the note opens it", start.notes[0].curves == .init(bend: start.notes[0].curves.bend, pressure: [.init(t: 0, v: 1)], timbre: [.init(t: 0, v: 1)])
              && start.notes[0].curves.bend.count == 1 && near(start.notes[0].curves.bend[0].v, 7, 0.03), start)
        check("at rest: no curve", start.notes[1].curves == Mpe.Curves())
        check("a note never released", start.notes[1].end == 10)

        print("the curve")
        // A vibrato at 200 values a second, two seconds.
        var vib = [m(0, 0x91, 60, 9)]
        for i in 1...400 { let t = Double(i) / 200; vib.append(bend(t, 1, sin(t * 2 * .pi * 5) * 0.5)) }
        let v = decode(vib, known: true)!.notes[0].curves.bend
        check("a vibrato: far fewer points (\(v.count) for 400)", v.count < 130 && v.count > 40)
        check("... that say the same", stride(from: 0.0, to: 2, by: 0.005).allSatisfy { abs(at(v, $0) - sin($0 * 2 * .pi * 5) * 0.5) < 0.045 })
        let ramp = decode([m(0, 0x91, 60, 9)] + (0...200).map { bend(Double($0) / 100, 1, Double($0) / 50) }, known: true)!.notes[0].curves.bend
        check("a straight slide: two points", ramp.count == 2 && near(ramp[1].v, 4), ramp)
        let step = decode([m(0, 0x91, 60, 9), bend(1, 1, 2)], known: true)!.notes[0].curves.bend
        check("a value that held then stepped is no slope", step.count == 3 && abs(at(step, 0.99)) < 1e-6 && near(step[2].v, 2), step)
        check("in order", zip(v, v.dropFirst()).allSatisfy { $0.t < $1.t })
        let after = decode([m(0, 0x91, 60, 9), m(1, 0x81, 60), bend(1.5, 1, 5)], known: true)!.notes[0]
        check("what comes once released is not the note's", after.end == 1 && after.curves.bend.isEmpty)

        print(failed == 0 ? "ALL PASS" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)
    }
}
