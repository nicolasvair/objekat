// The « Curves » and « LUT » image effects' arithmetic (@see objekat/Shared/VideoCurves.swift): the
// monotone curve (through its points, never overshooting, flat outside), the tables (master over the
// channel), the `.cube` reader (3D, 1D, domain, comments, refusals), the built-in looks (in range, each
// changes something), the cube resampling, and the effect's Codable round trip.
//
// From `tools/`:
//
//     swiftc -parse-as-library \
//         ../objekat/Shared/VideoCurves.swift ../objekat/Shared/VideoShader.swift ../objekat/Shared/TempoMap.swift ../objekat/Shared/VideoTimeMap.swift ../objekat/Shared/VideoTransform.swift \
//         ../objekat/Shared/WaveformShaping.swift ../objekat/SoundObject/DrawnGain.swift ../objekat/SoundObject/FadeCurve.swift \
//         ../objekat/SoundObject/SpeedWarp.swift ../objekat/SoundObject/Automation.swift \
//         ../objekat/SoundObject/AutomationCurveMath.swift ../objekat/SoundObject/AutomationCurveShape.swift \
//         shim_send_range.swift test_video_curves_lut.swift -o /tmp/vcl && /tmp/vcl
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails: [String] = []
var count = 0
func check(_ ok: Bool, _ what: String) {
    count += 1
    if !ok { fails.append(what); print("FAIL  \(what)") }
}
func near(_ a: Double, _ b: Double, _ eps: Double = 1e-6) -> Bool { abs(a - b) <= eps }
func P(_ x: Double, _ y: Double) -> VideoCurvePoint { VideoCurvePoint(x: x, y: y) }

@main
struct Main {
    static func main() {
        typealias M = VideoCurveMath

        // ---- The curve ----
        let line = VideoCurveSet.line
        check((0...10).allSatisfy { near(M.value(at: Double($0) / 10, in: line), Double($0) / 10) }, "the line is the identity")
        let s = [P(0, 0), P(0.25, 0.15), P(0.75, 0.85), P(1, 1)]
        check(s.allSatisfy { near(M.value(at: $0.x, in: s), $0.y) }, "the curve goes through its points")
        var mono = true, prev = -1.0
        for i in 0...1000 { let v = M.value(at: Double(i) / 1000, in: s); if v < prev - 1e-12 { mono = false }; prev = v }
        check(mono, "monotone points give a monotone curve")
        let steep = [P(0, 0), P(0.5, 1), P(1, 1)]
        check((0...100).allSatisfy { M.value(at: Double($0) / 100, in: steep) <= 1 + 1e-12 }, "no overshoot past the plateau")
        let inner = [P(0.2, 0.3), P(0.8, 0.6)]
        check(near(M.value(at: 0.05, in: inner), 0.3) && near(M.value(at: 0.95, in: inner), 0.6), "flat before the first / after the last point")
        let messy = M.normalized([P(0.7, 2), P(-1, 0.2), P(0.7, 0.1), P(0.3, 0.5)])
        check(messy.map(\.x) == [0, 0.3, 0.7] && messy.last!.y == 1, "normalized: sorted, clamped, one point per x")
        check(M.normalized([]) == line && M.normalized([P(0.5, 0.4)]).count == 2, "normalized: never fewer than two points")
        check(M.isLine(line) && !M.isLine(s), "isLine")
        let unsorted = [P(1, 1), P(0, 0), P(0.5, 0.8)]
        check(near(M.value(at: 0.5, in: unsorted), 0.8), "an unsorted curve is read sorted")

        // ---- The set and its tables ----
        var set = VideoCurveSet()
        check(set.isIdentity, "a new set draws nothing")
        set[.red] = [P(0, 0), P(1, 0.5)]
        check(!set.isIdentity, "one curve bent: not the identity")
        let t = set.table(count: 3)
        check(t.count == 9, "a table of 3 entries × RGB")
        check(near(Double(t[6]), 0.5, 1e-6) && near(Double(t[7]), 1) && near(Double(t[8]), 1), "red halved at the top, green and blue untouched")
        set.master = [P(0, 0), P(1, 0.5)]
        let t2 = set.table(count: 3)
        check(near(Double(t2[6]), 0.25, 1e-6) && near(Double(t2[7]), 0.5, 1e-6), "the master applies OVER the channel")
        var inv = VideoCurveSet(); inv[.master] = [P(0, 1), P(1, 0)]
        check(near(Double(inv.table(count: 2)[0]), 1) && near(Double(inv.table(count: 2)[3]), 0), "an inverting master")

        // ---- .cube ----
        let id2 = """
        # a comment
        TITLE "identity"
        LUT_3D_SIZE 2
        0 0 0
        1 0 0
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
        """
        let c2 = try? VideoCubeParser.parse(id2)
        check(c2?.size == 2 && c2?.rgb.count == 24 && c2?.rgb[3] == 1, "a 2³ identity is read, red fastest")
        check(c2?.rgbaData.count == 8 * 4 * 4, "RGBA float32 for CoreImage")
        let d = try? VideoCubeParser.parse("DOMAIN_MIN 0 0 0\nDOMAIN_MAX 2 2 2\n" + id2)
        check(d?.domainMax == [2, 2, 2], "DOMAIN_MAX read")
        let oneD = try? VideoCubeParser.parse("LUT_1D_SIZE 2\n0 0 0\n0.5 1 1\n")
        check(oneD?.size == 33 && near(Double(oneD!.rgb[32 * 3]), 0.5, 1e-6), "a 1D table made into a cube (red at the top = 0.5)")
        func refused(_ t: String) -> Bool { (try? VideoCubeParser.parse(t)) == nil }
        check(refused("LUT_3D_SIZE 2\n0 0 0\n"), "too few entries: refused")
        check(refused("0 0 0\n1 1 1\n"), "no size: refused")
        check(refused("LUT_3D_SIZE 2\n0 0\n"), "a short line: refused")
        check(refused("LUT_3D_SIZE 1\n0 0 0\n"), "a size of 1: refused")
        check(refused("DOMAIN_MIN 1 1 1\nDOMAIN_MAX 0 0 0\n" + id2), "an inverted domain: refused")
        let crlf = id2.replacingOccurrences(of: "\n", with: "\r\n")
        check((try? VideoCubeParser.parse(crlf))?.size == 2, "Windows line ends")

        // ---- Built-in looks ----
        for look in VideoLUTLook.allCases {
            let cube = look.cube(size: 9)
            check(cube.rgb.count == 9 * 9 * 9 * 3 && cube.rgb.allSatisfy { $0 >= 0 && $0 <= 1 }, "\(look): in range")
            var changes = false
            for i in stride(from: 0, to: cube.rgb.count, by: 3) {
                let n = i / 3, r = n % 9, g = (n / 9) % 9, b = n / 81
                if abs(Double(cube.rgb[i]) - Double(r) / 8) > 0.02 || abs(Double(cube.rgb[i + 1]) - Double(g) / 8) > 0.02
                    || abs(Double(cube.rgb[i + 2]) - Double(b) / 8) > 0.02 { changes = true; break }
            }
            check(changes, "\(look): changes the picture")
        }
        let bw = VideoLUTLook.blackWhite.apply(0.9, 0.2, 0.4)
        check(bw.0 == bw.1 && bw.1 == bw.2, "black & white: no colour left")
        let warm = VideoLUTLook.warm.apply(0.5, 0.5, 0.5), cool = VideoLUTLook.cool.apply(0.5, 0.5, 0.5)
        check(warm.0 > warm.2 && cool.2 > cool.0, "warm leans red, cool leans blue")
        let to = VideoLUTLook.tealOrange
        let shadow = to.apply(0.1, 0.1, 0.1), light = to.apply(0.8, 0.8, 0.8)
        check(shadow.2 > shadow.0 && light.0 > light.2, "teal & orange: teal shadows, orange highlights")
        let fadedBlack = VideoLUTLook.faded.apply(0, 0, 0)
        check(fadedBlack.0 > 0.05 && fadedBlack.1 > 0.05, "faded: blacks lifted")

        // ---- Resampling ----
        let big = VideoLUTLook.contrast.cube(size: 9)
        let small = big.resampled(to: 5)
        check(small.size == 5 && small.rgb.count == 125 * 3, "resampled to 5³")
        // The grid points shared by 9 and 5 (every other one) keep their value.
        check(near(Double(small.rgb[(4 * 25 + 4 * 5 + 4) * 3]), Double(big.rgb[(8 * 81 + 8 * 9 + 8) * 3]), 1e-6)
              && near(Double(small.rgb[(2 * 25 + 1 * 5 + 3) * 3 + 1]), Double(big.rgb[(4 * 81 + 2 * 9 + 6) * 3 + 1]), 1e-6),
              "shared grid points are exact")

        // ---- The effect ----
        let fresh = VideoEffect.fresh(.lut)
        check(fresh.lut == .look(VideoLUTLook.allCases[0]) && fresh.isActive, "a new LUT opens on a look and draws")
        var zero = fresh; zero.values["amount"] = 0
        check(!zero.isActive, "a LUT at amount 0 draws nothing")
        var curves = VideoEffect.fresh(.curves)
        check(!curves.isActive, "new curves draw nothing (straight lines)")
        var cs = VideoCurveSet(); cs[.blue] = [P(0, 0.2), P(1, 1)]
        curves.curves = cs
        check(curves.isActive, "a bent curve draws")
        let data = try! JSONEncoder().encode([curves, fresh])
        let back = try? JSONDecoder().decode([VideoEffect].self, from: data)
        check(back == [curves, fresh], "curves and LUT survive a JSON round trip")
        let old = #"[{"id":"\#(UUID().uuidString)","kind":"blur","isEnabled":true,"values":{"amount":0.3}}]"#
        check((try? JSONDecoder().decode([VideoEffect].self, from: Data(old.utf8)))?.first?.curves == nil, "an old effect decodes without the new fields")
        check(VideoEffect.Kind.curves.params.map(\.key) == ["amount"] && VideoEffect.Kind.lut.params.map(\.key) == ["amount"],
              "the knob of both is the amount (automatable)")

        print(fails.isEmpty ? "ALL PASS (\(count))" : "\(fails.count) FAIL / \(count)")
        exit(fails.isEmpty ? 0 : 1)
    }
}
