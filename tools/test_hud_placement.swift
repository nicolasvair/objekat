// The help panels never cover the pointer nor the edited zone.
//
//     swiftc -parse-as-library ../objekat/Shared/HUDPlacement.swift test_hud_placement.swift \
//         -o /tmp/test_hud && /tmp/test_hud

import CoreGraphics
import Foundation

@main
enum HUDPlacementTest {
    static func main() {
        var fails = 0
        func check(_ label: String, _ ok: Bool) {
            print((ok ? "ok    " : "FAIL  ") + label)
            if !ok { fails += 1 }
        }
        let view = CGSize(width: 1000, height: 600)
        let panel = CGSize(width: 400, height: 100)
        func pick(_ pointer: CGPoint?, _ avoid: [CGRect] = [],
                  _ current: HUDPlacement.Slot = .bottom) -> HUDPlacement.Slot {
            HUDPlacement.choose(panel: panel, viewport: view, topInset: 30,
                                pointer: pointer, avoid: avoid, current: current)
        }
        check("nothing in the way: bottom", pick(nil) == .bottom)
        check("pointer elsewhere: bottom", pick(CGPoint(x: 500, y: 100)) == .bottom)
        check("pointer under the panel: top", pick(CGPoint(x: 500, y: 560)) == .top)
        check("pointer just outside, within the clearance: top", pick(CGPoint(x: 500, y: 480)) == .top)
        check("stays up while the pointer has no quarrel with it",
              pick(CGPoint(x: 100, y: 300), [], .top) == .top)
        check("back down when the pointer comes to the top",
              pick(CGPoint(x: 500, y: 60), [], .top) == .bottom)
        check("edited zone at the bottom: top",
              pick(nil, [CGRect(x: 0, y: 450, width: 1000, height: 150)]) == .top)
        let side = pick(CGPoint(x: 500, y: 560), [CGRect(x: 300, y: 30, width: 400, height: 150)])
        check("pointer below, zone above: a side", side != .top && side != .bottom)
        let all = pick(CGPoint(x: 500, y: 560), [CGRect(origin: .zero, size: view)])
        check("zone everywhere: at least the pointer is free", all != .bottom)
        print(fails == 0 ? "ALL PASS" : "\(fails) FAIL(S)")
        exit(fails == 0 ? 0 : 1)
    }
}
