import CoreGraphics
import Foundation

// Standalone test of the LOCKED editor windows' rules (`Shared/EditorWindowLock.swift`). From `tools/`:
//
//     swiftc -parse-as-library -o /tmp/t_ewl ../objekat/Shared/EditorWindowLock.swift \
//         ../objekat/Shared/EditorFramePlacement.swift ../objekat/Shared/EditorTiling.swift \
//         test_editor_window_lock.swift && /tmp/t_ewl

var failures = 0, total = 0
func check(_ ok: Bool, _ what: String) { total += 1; if !ok { failures += 1; print("FAIL: \(what)") } }

@main
struct Main {
    static func main() throws {
        typealias R = EditorLockRules
        let one = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let two = CGRect(x: 1440, y: -100, width: 1920, height: 1080)
        let size = CGSize(width: 400, height: 300)

        // Esc / f + H / mosaic: the locked ones are left out, the order kept.
        check(R.concerned(["a", "b", "c"], locked: ["b"]) == ["a", "c"], "locked left out, order kept")
        check(R.concerned(["b"], locked: ["b"]).isEmpty, "only locked windows: nothing to close")
        check(R.concerned(["a"], locked: []) == ["a"], "no lock: everything")
        let ids = [UUID(), UUID(), UUID()]
        let tiling = EditorTiling(area: one, order: R.concerned(ids, locked: [ids[1]]))
        check(!tiling.pending.contains(ids[1]) && tiling.order == [ids[0], ids[2]], "a locked editor is not in the mosaic")

        // First opening: the screen one clicked on, not the main one.
        let b = R.birthOrigin(size: size, in: two, taken: [])
        check(b == CGPoint(x: two.midX - 200, y: two.midY - 150), "born centred on the clicked screen")
        let b2 = R.birthOrigin(size: size, in: two, taken: [CGRect(origin: b, size: size)])
        check(b2 == CGPoint(x: b.x + 24, y: b.y - 24), "a second one is shifted down and right")
        let other = CGSize(width: 600, height: 500)
        let b3 = R.birthOrigin(size: other, in: two, taken: [CGRect(origin: b, size: size)])
        check(b3 != CGPoint(x: two.midX - 300, y: two.midY - 250), "same centre, another size: shifted too")
        let big = R.birthOrigin(size: CGSize(width: 4000, height: 2000), in: two, taken: [])
        check(big.x == two.minX && big.y + 2000 == two.maxY, "bigger than the screen: title bar visible")

        // The screen is gone: nearest screen, and the place is kept.
        let stored = CGPoint(x: 2900, y: 900)
        let o = EditorFramePlacement.origin(topLeft: stored, size: size, visibleFrames: [one])
        check(o == CGPoint(x: 1040, y: 575), "screen gone: against the edge of the nearest one")
        let placed = CGPoint(x: o.x, y: o.y + size.height)
        check(!R.acceptsMove(from: stored, to: placed, placed: placed, byHand: false, screens: [one]), "our own placement is not a move")
        check(!R.acceptsMove(from: stored, to: CGPoint(x: 900, y: 500), placed: nil, byHand: false, screens: [one]), "the system's move on unplugging is not the hand's")
        check(R.acceptsMove(from: stored, to: CGPoint(x: 900, y: 500), placed: nil, byHand: true, screens: [one]), "moved by hand meanwhile: the new place")
        check(R.acceptsMove(from: stored, to: CGPoint(x: 100, y: 500), placed: nil, byHand: false, screens: [one, two]), "its screen there: every move counts, onto another screen too")

        // The file.
        let lock = EditorWindowLock(topLeft: stored, open: true)
        let back = try JSONDecoder().decode(EditorWindowLock.self, from: JSONEncoder().encode(lock))
        check(back == lock && back.topLeft == stored, "codable round trip")

        print(failures == 0 ? "ALL PASS (\(total))" : "\(failures)/\(total) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
