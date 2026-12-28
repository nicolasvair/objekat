// The audio button's orange dot (`Shared/AudioNotices.swift`, I-AUD-08), asserted with no screen.
//
//     swiftc -parse-as-library ../objekat/Shared/AudioNotices.swift test_audio_notices.swift -o /tmp/an && /tmp/an

import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FAIL  ") + what); if !ok { failures += 1 } }

@main struct Runner { static func main() {
    var n = AudioNotices()
    check(!n.showsBadge, "nothing to say, no dot")
    n.set(rate: (8000, 48000), input: nil); check(n.showsBadge, "a rate changed by itself lights it")
    n.markRead(); check(!n.showsBadge, "the menu opened puts it out")
    n.set(rate: (8000, 48000), input: nil); check(!n.showsBadge, "the same state read again stays quiet")
    n.set(rate: (8000, 48000), input: "no access"); check(n.showsBadge, "a refused input lights it")
    n.menuClosed(); n.set(rate: nil, input: nil); check(n.current.isEmpty, "all well again, nothing is said")
    n.set(rate: nil, input: "no access"); check(n.showsBadge, "the same refusal later is a news again")
    n.menuClosed(); n.addCuts(3); check(n.showsBadge && n.cuts == 3, "the sound cut lights it")
    n.markRead(); check(!n.showsBadge && n.cuts == 3, "the open menu keeps saying how many times")
    n.addCuts(1); check(n.showsBadge && n.cuts == 4, "cut again while it is open")
    n.menuClosed(); check(!n.showsBadge && n.cuts == 0 && !n.current.contains(.overload), "closed, it has been told")
    exit(failures == 0 ? 0 : 1)
} }
