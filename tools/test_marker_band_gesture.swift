// Which gesture a press in the marker band starts — asserted with no screen.
//
// Point C of the 2026-10-02 Canvas feedback: the band reads like the RULER wherever it is empty
// (a drag traces a time selection, a plain click lays the cursor), and nothing changes on a mark
// or on the pinned controls laid over it.
//
// Since the 2026-12-06 retouches the rows' labels sit at the RIGHT edge, and their geometry
// (`MarkerLaneHeaderGeometry`) is asserted here too.
//
//     swiftc -parse-as-library objekat/Shared/MarkerLaneHeaderGeometry.swift \
//            objekat/Shared/MarkerBandGesture.swift \
//            tools/test_marker_band_gesture.swift -o /tmp/mbg && /tmp/mbg

import Foundation

var fails = 0
func check(_ label: String, _ ok: Bool) {
    if ok { print("ok    " + label) } else { fails += 1; print("FAIL  " + label) }
}

@main
enum MarkerBandGestureTest {
  static func main() {
    typealias G = MarkerBandGesture

    // ── the route of a drag ──
    check("empty stretch -> ruler", G.route(zoneHit: false, inHeader: false, inFlight: nil) == .ruler)
    check("on a mark -> mark", G.route(zoneHit: true, inHeader: false, inFlight: nil) == .mark)
    check("on a pinned control -> nothing", G.route(zoneHit: false, inHeader: true, inFlight: nil) == .none)
    check("a mark under a label is NOT taken: the label wins (order inverted 2026-12-06)",
          G.route(zoneHit: true, inHeader: true, inFlight: nil) == .none)
    // a drag under way is never re-decided, whatever lies under the hand now
    for zone in [false, true] {
        for header in [false, true] {
            check("mark drag in flight stays a mark (zone \(zone), header \(header))",
                  G.route(zoneHit: zone, inHeader: header, inFlight: .mark) == .mark)
            check("ruler drag in flight stays the ruler's (zone \(zone), header \(header))",
                  G.route(zoneHit: zone, inHeader: header, inFlight: .ruler) == .ruler)
        }
    }

    // ── the label's geometry (viewport coordinates, vw = 1000) ──
    typealias H = MarkerLaneHeaderGeometry
    let vw = 1000.0
    func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
    check("pillMaxX = 965", near(H.pillMaxX(vw: vw), 965))
    check("the dot spans [950, 960]", near(H.dotMinX(vw: vw), 950) && near(H.dotMinX(vw: vw) + H.dotSize, 960))
    check("nameMaxX = 946", near(H.nameMaxX(vw: vw), 946))

    check("nameRoom: no mark -> 110", near(H.nameRoom(edgesX: [], vw: vw), 110))
    check("nameRoom: an edge far left (100) -> 110", near(H.nameRoom(edgesX: [100], vw: vw), 110))
    check("nameRoom: an edge at 900 -> 946-900-5-3 = 38", near(H.nameRoom(edgesX: [900], vw: vw), 38))
    check("nameRoom: an edge at 940 -> 0", near(H.nameRoom(edgesX: [940], vw: vw), 0))
    check("nameRoom: an edge under the dot (950) pulls nothing -> 110", near(H.nameRoom(edgesX: [950], vw: vw), 110))
    check("nameRoom: the nearest edge wins (500, 900) -> 38", near(H.nameRoom(edgesX: [500, 900], vw: vw), 38))
    // decision C: a region from 10 to 900 is pulled by its END (900), not by its start
    check("nameRoom: a region 10...900 answers to its END -> 38", near(H.nameRoom(edgesX: [900], vw: vw), 38))
    check("nameRoom: an edge left of the viewport (-50) pulls nothing useful -> 110",
          near(H.nameRoom(edgesX: [-50], vw: vw), 110))

    check("drawnNameWidth: room 8 -> 0", near(H.drawnNameWidth(measured: 40.2, room: 8, renaming: false), 0))
    check("drawnNameWidth: measured 40.2, room 110 -> 41", near(H.drawnNameWidth(measured: 40.2, room: 110, renaming: false), 41))
    check("drawnNameWidth: measured 200, room 60 -> 60", near(H.drawnNameWidth(measured: 200, room: 60, renaming: false), 60))
    check("drawnNameWidth: renaming -> 110 whatever the room", near(H.drawnNameWidth(measured: 40.2, room: 0, renaming: true), 110))

    check("pillMinX with the dot alone = 945", near(H.pillMinX(vw: vw, drawnNameWidth: 0), 945))
    check("pillMinX with a 41 px name = 900", near(H.pillMinX(vw: vw, drawnNameWidth: 41), 900))
    check("labelRange of an unmeasured viewport is nil", H.labelRange(vw: 0, drawnNameWidth: 41) == nil)
    check("labelRange(1000, 41) = 900..<968", H.labelRange(vw: vw, drawnNameWidth: 41) == 900.0..<968.0)

    // ── the pinned controls (viewport coordinates) ──
    let lr = H.labelRange(vw: vw, drawnNameWidth: 41)
    check("the old left zone (x = 8) is free", !G.inPinnedControls(xInViewport: 8, viewportWidth: vw, labelRange: lr))
    check("inside the label (x = 905) is pinned", G.inPinnedControls(xInViewport: 905, viewportWidth: vw, labelRange: lr))
    check("just left of the label (x = 890) is free", !G.inPinnedControls(xInViewport: 890, viewportWidth: vw, labelRange: lr))
    check("the flag button (x = 975) is pinned", G.inPinnedControls(xInViewport: 975, viewportWidth: vw, labelRange: lr))
    check("the middle of the band (x = 600) is free", !G.inPinnedControls(xInViewport: 600, viewportWidth: vw, labelRange: lr))
    check("an unmeasured viewport and no label: nothing is pinned",
          !G.inPinnedControls(xInViewport: 8, viewportWidth: 0, labelRange: nil)
          && !G.inPinnedControls(xInViewport: 600, viewportWidth: 0, labelRange: nil)
          && !G.inPinnedControls(xInViewport: 975, viewportWidth: 0, labelRange: nil))
    check("the label does not depend on the scroll (content x = 5000 + 905 at scroll 5000)",
          G.inPinnedControls(xInViewport: (5000 + 905) - 5000, viewportWidth: vw, labelRange: lr))
    check("route: a mark alone is a mark", G.route(zoneHit: true, inHeader: false, inFlight: nil) == .mark)

    // ── the click ──
    check("click on empty band lays the cursor",
          G.clickMovesCursor(hitMark: false, inHeader: false, shift: false, command: false))
    check("click on a mark does not (it selects, and goes to its own start)",
          !G.clickMovesCursor(hitMark: true, inHeader: false, shift: false, command: false))
    check("click on a pinned control does not",
          !G.clickMovesCursor(hitMark: false, inHeader: true, shift: false, command: false))
    check("⇧ click on empty band keeps the old behaviour",
          !G.clickMovesCursor(hitMark: false, inHeader: false, shift: true, command: false))
    check("⌘ click on empty band keeps the old behaviour",
          !G.clickMovesCursor(hitMark: false, inHeader: false, shift: false, command: true))

    print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
    exit(fails == 0 ? 0 : 1)
  }
}
