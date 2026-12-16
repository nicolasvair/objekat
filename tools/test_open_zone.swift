// The thirds of a double click (30 / 40 / 30 of the block's VISIBLE part), asserted with no screen.
//
//     swiftc -parse-as-library ../objekat/Shared/OpenZone.swift test_open_zone.swift \
//         -o /tmp/openzone && /tmp/openzone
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
enum OpenZoneTest {
  static func main() {
    func zone(_ x: Double, _ w: Double) -> OpenZone? { OpenZone.resolve(localX: x, spanWidth: w) }

    check("left edge = content", zone(0, 1000) == .objects)
    check("just under 30 % = content", zone(299, 1000) == .objects)
    check("30 % = the usual double click", zone(300, 1000) == .current)
    check("middle = the usual double click", zone(500, 1000) == .current)
    check("70 % = the usual double click", zone(700, 1000) == .current)
    check("just over 70 % = automation", zone(701, 1000) == .automation)
    check("right edge = automation", zone(1000, 1000) == .automation)
    check("left of the span = content (clamped by the rule)", zone(-5, 1000) == .objects)
    check("past the span = automation", zone(1005, 1000) == .automation)
    check("89 px: no zones", zone(5, 89) == nil)
    check("90 px: zones", zone(5, 90) == .objects && zone(45, 90) == .current && zone(85, 90) == .automation)
    check("zero width: no zones", zone(0, 0) == nil)

    print(fails.isEmpty ? "ALL PASS (\(total))" : "\(fails.count) FAIL(S) of \(total)")
    exit(fails.isEmpty ? 0 : 1)
  }
}
