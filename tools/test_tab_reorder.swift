// Reordering the project tabs by drag — the arithmetic behind it, asserted with no screen.
// `TabReorder` (`objekat/Shared/TabReorder.swift`) has no model behind it at all, which is why
// it can be compiled and run alone, exactly like `StemReorder` before it.
//
//     swiftc -parse-as-library \
//         ../objekat/Shared/TabReorder.swift test_tab_reorder.swift \
//         -o /tmp/tabreorder && /tmp/tabreorder
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails: [String] = []
var total = 0

func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if ok { print("ok    " + label) }
    else { fails.append(label); print("FAIL  \(label)  \(detail)") }
}

@main
enum TabReorderTest {
  static func main() {

    // Three tabs of VARYING width — 100, 40, 60 px — with the strip's 4 px spacing.
    // A: 0..100 (mid 50), B: 104..144 (mid 124), C: 148..208 (mid 178)
    let spacing: CGFloat = 4
    let frames: [CGRect] = [
        CGRect(x: 0,   y: 0, width: 100, height: 20),
        CGRect(x: 104, y: 0, width: 40,  height: 20),
        CGRect(x: 148, y: 0, width: 60,  height: 20),
    ]

    // MARK: - targetIndex: the dragged tab's CENTRE against the others' midpoints

    check("no travel: stays put (first)", TabReorder.targetIndex(frames: frames, dragged: 0, dx: 0) == 0)
    check("no travel: stays put (middle)", TabReorder.targetIndex(frames: frames, dragged: 1, dx: 0) == 1)
    check("no travel: stays put (last)", TabReorder.targetIndex(frames: frames, dragged: 2, dx: 0) == 2)

    // A's centre is 50; it passes B's midpoint (124) past dx = 74, C's (178) past dx = 128.
    check("A short of B's midpoint: stays",
          TabReorder.targetIndex(frames: frames, dragged: 0, dx: 73) == 0)
    check("A past B's midpoint: second",
          TabReorder.targetIndex(frames: frames, dragged: 0, dx: 75) == 1)
    check("A past C's midpoint: last",
          TabReorder.targetIndex(frames: frames, dragged: 0, dx: 129) == 2)
    check("A far beyond the strip: still last, never out of range",
          TabReorder.targetIndex(frames: frames, dragged: 0, dx: 10_000) == 2)

    // C's centre is 178; it passes B's midpoint (124) below dx = -54, A's (50) below dx = -128.
    check("C short of B's midpoint: stays",
          TabReorder.targetIndex(frames: frames, dragged: 2, dx: -53) == 2)
    check("C past B's midpoint: second",
          TabReorder.targetIndex(frames: frames, dragged: 2, dx: -55) == 1)
    check("C past A's midpoint: first",
          TabReorder.targetIndex(frames: frames, dragged: 2, dx: -129) == 0)
    check("C far before the strip: still first, never negative",
          TabReorder.targetIndex(frames: frames, dragged: 2, dx: -10_000) == 0)

    // The threshold is on FROZEN midpoints, so going back is symmetric: no flicker at the line.
    check("A back just short of B's midpoint: first again",
          TabReorder.targetIndex(frames: frames, dragged: 0, dx: 73.9) == 0)

    check("an out-of-range dragged index answers itself",
          TabReorder.targetIndex(frames: frames, dragged: 7, dx: 50) == 7)

    // MARK: - shift: the neighbours make room by the DRAGGED tab's width + spacing

    // A (100 wide) aimed at the end: B and C each slide LEFT by 104.
    check("A → last: B slides left by A's width + spacing",
          TabReorder.shift(of: 1, dragged: 0, target: 2, frames: frames, spacing: spacing) == -104)
    check("A → last: C slides left too",
          TabReorder.shift(of: 2, dragged: 0, target: 2, frames: frames, spacing: spacing) == -104)
    check("A → second: only B slides, C stays",
          TabReorder.shift(of: 1, dragged: 0, target: 1, frames: frames, spacing: spacing) == -104
          && TabReorder.shift(of: 2, dragged: 0, target: 1, frames: frames, spacing: spacing) == 0)

    // C (60 wide) aimed at the front: A and B each slide RIGHT by 64.
    check("C → first: A and B slide right by C's width + spacing",
          TabReorder.shift(of: 0, dragged: 2, target: 0, frames: frames, spacing: spacing) == 64
          && TabReorder.shift(of: 1, dragged: 2, target: 0, frames: frames, spacing: spacing) == 64)
    check("C → second: only B slides",
          TabReorder.shift(of: 0, dragged: 2, target: 1, frames: frames, spacing: spacing) == 0
          && TabReorder.shift(of: 1, dragged: 2, target: 1, frames: frames, spacing: spacing) == 64)

    check("no move: nobody slides",
          (0..<3).allSatisfy {
              TabReorder.shift(of: $0, dragged: 1, target: 1, frames: frames, spacing: spacing) == 0
          })
    check("the dragged tab itself never shifts (its offset is the hand's)",
          TabReorder.shift(of: 0, dragged: 0, target: 2, frames: frames, spacing: spacing) == 0)

    // MARK: - The preview and the drop agree

    // Where the preview puts each tab (layout x + shift) must be where the reordered strip lays
    // it out — otherwise the neighbours would jump at the drop. Sweep every drag and every target.
    for dragged in 0..<3 {
        for target in 0..<3 {
            var order = Array(0..<3)
            let moved = order.remove(at: dragged)
            order.insert(moved, at: target)
            // The reordered strip's layout, from the widths alone.
            var x: CGFloat = 0
            var laidOut: [Int: CGFloat] = [:]
            for i in order { laidOut[i] = x; x += frames[i].width + spacing }
            for i in 0..<3 where i != dragged {
                let preview = frames[i].minX
                    + TabReorder.shift(of: i, dragged: dragged, target: target,
                                       frames: frames, spacing: spacing)
                check("drag \(dragged) → \(target): tab \(i) previewed where it lands",
                      abs(preview - laidOut[i]!) < 1e-9, "\(preview) vs \(laidOut[i]!)")
            }
        }
    }

    // MARK: - The plugin browser's colour tabs: a dot tab is narrow, a NAMED one is as wide as its name

    // Four tabs: a dot (29), a named chip (96), a dot (29), a named chip (150). Measured, not assumed equal.
    let colourSpacing: CGFloat = 4
    let widths: [CGFloat] = [29, 96, 29, 150]
    var colourFrames: [CGRect] = []
    var cx: CGFloat = 0
    for w in widths { colourFrames.append(CGRect(x: cx, y: 0, width: w, height: 22)); cx += w + colourSpacing }
    // Midpoints: 14.5, 33+48 = 81, 133+14.5 = 147.5, 166+75 = 241.

    // Forward: the first dot passes the 96-wide chip's midpoint (81) once its centre (14.5 + dx) does: dx > 66.5.
    check("colour: dot short of the wide chip's midpoint stays",
          TabReorder.targetIndex(frames: colourFrames, dragged: 0, dx: 66) == 0)
    check("colour: dot past the wide chip's midpoint goes second",
          TabReorder.targetIndex(frames: colourFrames, dragged: 0, dx: 67) == 1)
    check("colour: dot past the second dot's midpoint (147.5) goes third",
          TabReorder.targetIndex(frames: colourFrames, dragged: 0, dx: 134) == 2)
    check("colour: dot past the last wide chip's midpoint (241) goes last",
          TabReorder.targetIndex(frames: colourFrames, dragged: 0, dx: 227) == 3)
    // Backward: the last, wide chip (centre 241) passes 147.5 below dx = -93.5, 81 below -160, 14.5 below -226.5.
    check("colour: wide chip short of the dot's midpoint stays",
          TabReorder.targetIndex(frames: colourFrames, dragged: 3, dx: -93) == 3)
    check("colour: wide chip past the dot's midpoint goes third",
          TabReorder.targetIndex(frames: colourFrames, dragged: 3, dx: -94) == 2)
    check("colour: wide chip past the other chip's midpoint goes second",
          TabReorder.targetIndex(frames: colourFrames, dragged: 3, dx: -161) == 1)
    check("colour: wide chip past the first dot's midpoint goes first",
          TabReorder.targetIndex(frames: colourFrames, dragged: 3, dx: -227) == 0)
    // The room a neighbour gives is the DRAGGED tab's own width: 150 + 4 for the wide chip, 29 + 4 for a dot.
    check("colour: a dot moved ahead of the wide chip slides it by the DOT's width",
          TabReorder.shift(of: 1, dragged: 0, target: 1, frames: colourFrames, spacing: colourSpacing) == -33)
    check("colour: the wide chip moved to the front slides every other by ITS width",
          (0..<3).allSatisfy {
              TabReorder.shift(of: $0, dragged: 3, target: 0, frames: colourFrames, spacing: colourSpacing) == 154
          })
    // The preview lands every tab where the reordered row lays it out, whatever the widths.
    for dragged in 0..<4 {
        for target in 0..<4 {
            var order = Array(0..<4)
            let moved = order.remove(at: dragged)
            order.insert(moved, at: target)
            var x: CGFloat = 0
            var laidOut: [Int: CGFloat] = [:]
            for i in order { laidOut[i] = x; x += colourFrames[i].width + colourSpacing }
            for i in 0..<4 where i != dragged {
                let preview = colourFrames[i].minX
                    + TabReorder.shift(of: i, dragged: dragged, target: target,
                                       frames: colourFrames, spacing: colourSpacing)
                check("colour: drag \(dragged) → \(target): tab \(i) previewed where it lands",
                      abs(preview - laidOut[i]!) < 1e-9, "\(preview) vs \(laidOut[i]!)")
            }
        }
    }

    print("\n\(total) assertion(s), " + (fails.isEmpty ? "ALL PASS" : "\(fails.count) FAILED: \(fails)"))
    exit(fails.isEmpty ? 0 : 1)
  }
}
