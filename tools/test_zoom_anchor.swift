// What a zoom in width keeps still (`Shared/ZoomAnchor.swift`, I-TIM-38), asserted with no screen.
//
//     swiftc -parse-as-library ../objekat/Shared/ZoomAnchor.swift test_zoom_anchor.swift -o /tmp/za && /tmp/za

import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FAIL  ") + what); if !ok { failures += 1 } }

@main struct Runner { static func main() {
    func anchor(_ cursor: Double?) -> (time: Double, viewportX: CGFloat) {
        ZoomAnchor.horizontal(cursor: cursor, pixelsPerSecond: 100, scrollX: 1000, viewportWidth: 800)
    }
    check(anchor(12) == (12, 200), "on screen: the cursor stays where it stands")
    check(anchor(3) == (3, 400), "to the left of the screen: it comes to the middle")
    check(anchor(90) == (90, 400), "to the right: the same")
    check(anchor(nil) == (14, 400), "no insertion point: the middle of the screen")
    exit(failures == 0 ? 0 : 1)
} }
