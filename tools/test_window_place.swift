// The place a script's window comes back to (I-SYS-30, `Shared/WindowPlace.swift`).
//
//   swiftc -parse-as-library -o /tmp/twp tools/test_window_place.swift objekat/Shared/WindowPlace.swift && /tmp/twp

import CoreGraphics
import Foundation

@main
struct Test {
    static func main() {
        var failed = 0
        func check(_ label: String, _ ok: Bool) { print(ok ? "OK   \(label)" : "FAIL \(label)"); if !ok { failed += 1 } }
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 875), second = CGRect(x: 1440, y: 0, width: 1920, height: 1050)
        let size = CGSize(width: 460, height: 300)
        func back(_ saved: CGRect?, _ resizable: Bool = false, _ screens: [CGRect]? = nil) -> CGRect? {
            WindowPlace.restored(saved: saved, size: size, minimum: CGSize(width: 720, height: 420), resizable: resizable, screens: screens ?? [screen, second])
        }
        check("never placed: the default place", back(nil) == nil)
        let left = CGRect(x: 200, y: 300, width: 460, height: 200)
        check("same place", back(CGRect(x: 200, y: 300, width: 460, height: 300)) == CGRect(x: 200, y: 300, width: 460, height: 300))
        check("a panel hangs from its top left corner, whatever its height", back(left) == CGRect(x: 200, y: 200, width: 460, height: 300))
        check("a canvas keeps its size", back(CGRect(x: 50, y: 60, width: 900, height: 500), true) == CGRect(x: 50, y: 60, width: 900, height: 500))
        check("…never under its minimum", back(CGRect(x: 50, y: 300, width: 100, height: 100), true)?.size == CGSize(width: 720, height: 420))
        let far = CGRect(x: 2000, y: 500, width: 460, height: 300)
        check("on the second screen", back(far) == far)
        check("the second screen is gone: the default place", back(far, false, [screen]) == nil)
        check("too low for its content: it goes up", back(CGRect(x: 10, y: 0, width: 460, height: 100))?.minY == 0)
        check("larger than the screen: held to it", back(CGRect(x: 0, y: 0, width: 5000, height: 800), true, [screen])?.width == 1440)
        let store = UserDefaults(suiteName: "objekat.test.window-place")!
        defer { store.removePersistentDomain(forName: "objekat.test.window-place") }
        WindowPlace.remember(far, "panel", "Gate", in: store)
        check("kept by kind and by name", WindowPlace.remembered("panel", "Gate", in: store) == far
              && WindowPlace.remembered("canvas", "Gate", in: store) == nil && WindowPlace.remembered("panel", "Other", in: store) == nil)
        print(failed == 0 ? "all green" : "FAILED(\(failed))"); exit(failed == 0 ? 0 : 1)
    }
}
