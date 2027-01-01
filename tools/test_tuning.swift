// The tunings an extension brings, and where they put the hand (`Shared/Tuning.swift`).
//
//     swiftc -parse-as-library ../objekat/Shared/Tuning.swift test_tuning.swift \
//         -o /tmp/ttun && /tmp/ttun scripts/just-intervals/tunings.json scripts/just-intervals/intervals.json
import Foundation

@main struct Main {
    static func main() throws {
        var failed = 0
        func check(_ label: String, _ ok: Bool) { print(ok ? "ok    \(label)" : "FAIL  \(label)"); if !ok { failed += 1 } }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }
        let all = try Tuning.read(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        let just = all[0], deviations = just.degrees.map { ($0.deviation * 100).rounded() }
        check("the extension's three", all.map(\.id) == ["just", "harmonic", "pythagorean"])
        // The textbook values, in cents from the equal degree.
        check("just, in cents", deviations == [0, 12, 4, 16, -14, -2, -10, 2, 14, -16, 18, -12])
        check("the natural seventh", (all[1].degrees[10].deviation * 100).rounded() == -31)
        check("Pythagorean thirds are wide", (all[2].degrees[4].deviation * 100).rounded() == 8)

        let onD = TuningGrid(tuning: just, root: 2)
        check("counted from the reference, below it too", onD.degree(ofPitch: 66).ratio == "5/4" && onD.degree(ofPitch: 1).ratio == "15/8" && onD.degree(ofPitch: 62).ratio == "1/1")
        check("a note drawn to its own height", near(onD.nearest(pitch: 66, bend: 0), -0.137))
        check("... and to the next degree's when bent there", near(onD.nearest(pitch: 66, bend: 1.05), 0.98))
        check("between two, the nearest", near(onD.nearest(pitch: 66, bend: 0.4), -0.137) && near(onD.nearest(pitch: 66, bend: 0.45), 0.98))

        check("the frequencies: A4 is 440, middle C 261.63, an octave doubles", PitchGridMode.hertz(pitch: 69) == 440
              && near(PitchGridMode.hertz(pitch: 60), 261.6256) && near(PitchGridMode.hertz(pitch: 57, bend: 12), 440)
              && abs(PitchGridMode.hertz(pitch: 64, bend: -0.1369) - 261.6256 * 5 / 4) < 0.01)

        let intervals = try JustInterval.read(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
        check("the extension's intervals, the simplest ratio first", intervals.map(\.ratio) == ["2/1", "3/2", "4/3", "5/3", "5/4", "7/4", "6/5", "8/5"])
        check("... in semitones", intervals.map { ($0.semitones * 100).rounded() / 100 } == [12, 7.02, 4.98, 8.84, 3.86, 9.69, 3.16, 8.14])
        check("... named in each language", intervals[1].name.shown(in: "fr") == "Quinte" && intervals[1].name.shown(in: "de") == "Fifth")
        func refusedIntervals(_ ratios: [String]) -> Bool {
            let json = try! JSONSerialization.data(withJSONObject: ["intervals": ratios.map { ["name": "X", "ratio": $0] }])
            return (try? JustInterval.read(json)) == nil
        }
        check("none, twice the same, no ratio, under 1: refused", refusedIntervals([]) && refusedIntervals(["3/2", "3/2"]) && refusedIntervals(["abc"])
              && refusedIntervals(["2/3"]) && !refusedIntervals(["3/2"]))

        func refused(_ ratios: [String]) -> Bool {
            let json = try! JSONSerialization.data(withJSONObject: ["tunings": [["id": "x", "name": "X", "ratios": ratios]]])
            return (try? Tuning.read(json)) == nil
        }
        let good = just.degrees.map(\.ratio)
        func with(_ i: Int, _ r: String) -> [String] { var g = good; g[i] = r; return g }
        check("read back", !refused(good))
        check("eleven, no ratio, zero, out of place, a first that moves: refused",
              refused(Array(good.dropLast())) && refused(with(3, "abc")) && refused(with(3, "6/0")) && refused(with(4, "3/2")) && refused(with(0, "81/80")))
        print(failed == 0 ? "ALL PASS" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)
    }
}
