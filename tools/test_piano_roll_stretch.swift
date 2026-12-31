// The frame round several selected notes of a piano roll (`Timeline/PianoRollStretch.swift`), asserted with no screen.
//
//     swiftc -parse-as-library ../objekat/Timeline/PianoRollStretch.swift ../objekat/Timeline/PianoRollResize.swift \
//         ../objekat/Timeline/AutomationSelection.swift ../objekat/Shared/FineAdjust.swift \
//         test_piano_roll_stretch.swift -o /tmp/pianorollstretch && /tmp/pianorollstretch
//
// Exit: 0 if every assertion passes, 1 otherwise.

import CoreGraphics
import Foundation

var fails: [String] = []
var total = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if ok { print("ok    " + label) } else { fails.append(label); print("FAIL  \(label)  \(detail)") }
}
func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

typealias P = PianoRollStretch
typealias S = PianoRollStretch.Span
let a = UUID(), b = UUID(), c = UUID()

func pull(_ origs: [UUID: S], _ handle: AutomationTransform.Handle, to target: Double, fine: Bool = false) -> [UUID: S] {
    var travel = AutomationTransform.FineTravel(fine: fine)
    let r = P.request(handle, extent: P.extent(Array(origs.values))!, target: target, fine: fine, travel: &travel)
    return P.apply(r, to: origs)
}
func at(_ r: [UUID: S], _ id: UUID, _ start: Double, _ length: Double) -> Bool {
    near(r[id]!.start, start) && near(r[id]!.length, length)
}

@main struct Runner { static func main() {
    let three: [UUID: S] = [a: S(start: 1, length: 1), b: S(start: 3, length: 0.5), c: S(start: 4, length: 1)]   // 1 … 5

    // ── The extent and the box ─────────────────────────────────────────────────────────────
    check("one note has no frame", P.extent([S(start: 1, length: 1)]) == nil)
    check("the frame goes from the first start to the last END",
          P.extent(Array(three.values)) == AutomationTransform.TimeSpan(t0: 1, t1: 5))
    let long = P.extent([S(start: 0, length: 8), S(start: 2, length: 1)])!
    check("the last end is not always the last note's", long.t1 == 8)
    let box = P.box(x0: 100, x1: 300, top: 10, bottom: 20, margin: 6, width: 400)!
    check("the box keeps off the notes' own edges", box.minX == 94 && box.maxX == 306)
    check("the box stays where it can be grabbed", P.box(x0: 0, x1: 398, top: 0, bottom: 10, margin: 6, width: 400) ==
          CGRect(x: 0, y: 0, width: 400, height: 10))
    check("a selection wholly past the clip's end has no box", P.box(x0: 500, x1: 600, top: 0, bottom: 10, margin: 6, width: 400) == nil)
    check("only the left and right grips exist", P.grips(of: box, height: 200).map(\.0) == [.left, .right])
    check("a corner grabs nothing", AutomationBoxGrips.hit(at: CGPoint(x: 94, y: 40), among:
          P.grips(of: CGRect(x: 94, y: 40, width: 200, height: 100), height: 200)) == nil)
    check("the middle of the right side grabs right", AutomationBoxGrips.hit(at: CGPoint(x: 304, y: 14), among: P.grips(of: box, height: 200)) == .right)

    // ── Notes out of the view (⌘A) ─────────────────────────────────────────────────────────
    // Ten rows shown, from pitch 69 down to 60.
    check("in the view, the notes' own rows", P.rows(of: [62, 67], top: 69, used: nil) == 2...7)
    check("notes above and below the view count", P.rows(of: [84, 65, 40], top: 69, used: nil) == -15...29)
    check("crop: the rows of the pitches used", P.rows(of: [40, 64, 90], top: 64, used: [40, 50, 64, 70, 90]) == -2...2)
    let tall = CGRect(x: 94, y: -150, width: 200, height: 450)
    check("the frame goes past the view, its grips stay in it", P.grips(of: tall, height: 100).allSatisfy { $0.1.y == 50 })
    check("half out: the grips in the middle of what shows", P.grips(of: CGRect(x: 0, y: 60, width: 50, height: 300), height: 100).allSatisfy { $0.1.y == 80 })
    check("wholly out: nothing to grab", P.grips(of: CGRect(x: 0, y: 120, width: 50, height: 30), height: 100).isEmpty)

    // ── Stretching ─────────────────────────────────────────────────────────────────────────
    check("at rest nothing changes", pull(three, .right, to: 5) == three)
    let r2 = pull(three, .right, to: 9)
    check("right edge ×2: the first start stands", at(r2, a, 1, 2))
    check("right edge ×2: starts and lengths in proportion", at(r2, b, 5, 1) && at(r2, c, 7, 2))
    let l2 = pull(three, .left, to: 3)
    check("left edge ×½: the last end stands", near(l2[c]!.end, 5) && at(l2, c, 4.5, 0.5))
    check("left edge ×½: the first note lands on the hand", at(l2, a, 3, 0.5))

    // ── The bounds ─────────────────────────────────────────────────────────────────────────
    let l0 = pull(three, .left, to: -4)
    check("the left edge stops at the clip's start", near(l0[a]!.start, 0) && near(l0[c]!.end, 5))
    let masked: [UUID: S] = [a: S(start: -2, length: 1), b: S(start: 1, length: 1)]
    check("a note masked behind the clip's edge is not pulled out", near(pull(masked, .left, to: -2)[a]!.start, -2))
    let closed = pull(three, .right, to: -10)
    check("the frame never closes nor mirrors", closed.values.allSatisfy { $0.length > 0 } && closed[a]!.start < closed[c]!.start)
    let tiny: [UUID: S] = [a: S(start: 0, length: 0.005), b: S(start: 4, length: 4)]
    check("a note shorter than the minimum is not inflated", near(pull(tiny, .right, to: 4)[a]!.length, 0.005))

    // ── ⇧ ──────────────────────────────────────────────────────────────────────────────────
    let f = pull(three, .right, to: 9, fine: true)
    check("⇧: a tenth of the stretch", near(f[c]!.end, 1 + 4 * 1.1), "\(f[c]!.end)")

    print("\n\(total - fails.count)/\(total)")
    exit(fails.isEmpty ? 0 : 1)
} }
