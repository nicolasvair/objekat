// Which keys a value box keeps (`Shared/ValueBoxKeys.swift`, I-TIM-48), asserted with no screen.
//
//     swiftc -parse-as-library ../objekat/Shared/ValueBoxKeys.swift test_value_box_keys.swift -o /tmp/vbk && /tmp/vbk

import AppKit

var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FAIL  ") + what); if !ok { failures += 1 } }

@main struct Runner { static func main() {
    let arrow: NSEvent.ModifierFlags = [.function, .numericPad]          // what every arrow carries
    func takes(_ key: UInt16, _ mods: NSEvent.ModifierFlags = [], _ ch: String? = nil) -> Bool {
        ValueBoxKeys.takes(keyCode: key, flags: mods, characters: ch)
    }
    for (key, name) in [(UInt16(125), "↓"), (126, "↑")] {
        check(takes(key, arrow), "\(name) alone")
        check(takes(key, arrow.union(.shift)), "⇧\(name): the fine step")
        check(takes(key, arrow.union(.command)), "⌘\(name): the big step")
        check(!takes(key, arrow.union(.option)), "⌥\(name) stays with the timeline")
    }
    check(takes(51), "⌫ alone"); check(!takes(51, .command), "⌘⌫ is not the box's")
    check(takes(19, .shift, "2"), "⇧2 on AZERTY types a 2"); check(!takes(19, [], "é"), "a bare é does not")
    check(!takes(6, .command, "z"), "⌘Z still undoes"); check(!takes(49, [], " "), "space still plays")
    exit(failures == 0 ? 0 : 1)
} }
