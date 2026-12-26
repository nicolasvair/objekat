// The tempo dragged or wheeled over (`Shared/TempoScrub.swift`, I-AUD-04), asserted with no screen.
//
//     swiftc -parse-as-library ../objekat/Shared/TempoScrub.swift ../objekat/Shared/FineAdjust.swift ../objekat/Shared/TempoText.swift test_tempo_scrub.swift -o /tmp/ts && /tmp/ts

import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FAIL  ") + what); if !ok { failures += 1 } }

@main struct Runner { static func main() {
    let step = TempoScrub.pointsPerBPM
    var s = TempoScrub(start: 120)
    check(s.value(travel: step * 0.4, fine: false) == nil, "a short travel changes nothing")
    check(s.value(travel: step, fine: false) == 121, "one step up")
    check(s.value(travel: step * 1.2, fine: false) == nil, "the same value is not written twice")
    check(s.value(travel: -step * 3, fine: false) == 117, "down through the start")
    check(s.value(travel: 0, fine: false) == 120, "back where it began")
    check(s.value(travel: 1e6, fine: false) == 300, "stops at 300")
    check(s.value(travel: -1e6, fine: false) == 20, "stops at 20")
    var f = TempoScrub(start: 120, fine: true)
    check(f.value(travel: step, fine: true) == 120.1, "⇧: a tenth")
    check(f.value(travel: step * 3, fine: true) == 120.3, "⇧: three tenths")
    var d = TempoScrub(start: 127.5)
    check(d.value(travel: step * 0.3, fine: false) == nil, "a tempo with decimals does not jump at the first point")
    check(d.value(travel: step * 1.6, fine: false) == 129, "then lands on whole numbers")
    exit(failures == 0 ? 0 : 1)
} }
