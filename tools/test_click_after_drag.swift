import Foundation

// The click that comes free with a short drag (@see ClickAfterDrag). From `tools/`:
//
//     swiftc -parse-as-library -o /tmp/t_cad ../objekat/Shared/ClickAfterDrag.swift ../objekat/Shared/ClipEditZone.swift test_click_after_drag.swift && /tmp/t_cad

var failures = 0, total = 0
func check(_ ok: Bool, _ what: String) { total += 1; if !ok { failures += 1; print("FAIL: \(what)") } }
typealias J = ClickAfterDrag.Journal

@main
struct Main {
    static func swallowed(_ held: ClickAfterDrag.Held, travel: Double, _ a: J, _ b: J,
                          clickAt: TimeInterval = 10) -> Bool {
        let g = ClickAfterDrag()
        g.dragMoved(a); g.dragMoved(b)
        g.dragEnded(held: held, travel: travel, journal: b, event: 10)
        return g.swallows(clickAt: clickAt)
    }
    static func main() {
        let j = J(pushes: 7, depth: 3), edit = J(pushes: 8, depth: 4), popped = J(pushes: 8, depth: 3)
        check(swallowed(.grip, travel: 20, j, edit), "a 20 px trim: its click is swallowed")
        check(swallowed(.grip, travel: 20, j, j), "a trim against its stop: swallowed too")
        check(swallowed(.grip, travel: 4, j, edit), "a 4 px trim that changed the model: swallowed")
        check(!swallowed(.grip, travel: 4, j, popped), "a 4 px grip that changed nothing: a shaky click")
        check(!swallowed(.nothing, travel: 20, j, j), "a drag that held nothing: the click stays")
        check(swallowed(.range(traced: true), travel: 4, j, j), "a range traced: swallowed")
        check(!swallowed(.range(traced: false), travel: 12, j, j), "no range: the click lays the cursor")
        check(!swallowed(.grip, travel: 20, j, edit, clickAt: 10.2), "the NEXT click is a real one")
        check(!ClickAfterDrag().swallows(clickAt: 10), "no drag: a click is a click")
        let full = J(pushes: 90, depth: 50)
        check(ClickAfterDrag.edited(before: full, after: J(pushes: 91, depth: 50)), "an edit at the undo cap")
        check(!ClickAfterDrag.edited(before: full, after: J(pushes: 91, depth: 49)), "taken back at the cap")

        // A comment is carved like an object with no fades (@see TimelineView.commentZone).
        func zone(_ x: Double, _ y: Double, w: Double = 200) -> ClipEditZone {
            ClipEditZone.resolve(localX: x, localY: y, blockWidth: w, blockHeight: 60,
                                 handleW: ClipEditZone.handleWidth(blockWidth: w),
                                 fadeInPx: 0, fadeOutPx: 0, hasFades: false)
        }
        check(zone(39, 45) == .trimLeft && zone(161, 45) == .resizeRight, "the ends: an object's 40 px")
        check(zone(41, 45) == .move, "past the handle: the body")
        check(zone(5, 10) == .timeSelect && zone(100, 10) == .timeSelect && zone(195, 10) == .timeSelect,
              "the whole upper half is time")
        check(zone(3, 45, w: 20) == .move, "a narrow one is all body")
        print("\(total - failures)/\(total) click-after-drag checks passed")
        exit(failures == 0 ? 0 : 1)
    }
}
