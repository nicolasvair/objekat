import AppKit

/// The keys the last value box touched keeps for itself (I-TIM-48), ahead of the timeline's shortcuts. Pure:
/// asserted by `tools/test_value_box_keys.swift`.
enum ValueBoxKeys {
    static func takes(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) -> Bool {
        // Never `flags.isEmpty`: an arrow always carries .function + .numericPad.
        let held = flags.intersection([.command, .shift, .option, .control])
        switch keyCode {
        case 125, 126:      // ↓ / ↑, ⇧ (fine) and ⌘ (big step) included: they are the box's own steps
            return held.isSubset(of: [.shift, .command])
        case 51, 117:       // ⌫ / forward delete: back to the neutral value
            return held.isEmpty
        default:
            // The CHARACTER, not the keyCode: exactly what the box tests, which keeps an AZERTY keyboard
            // coherent (⇧2 = "2" goes to the box, a bare 2 = "é" stays with the stem tool). So ⇧ is allowed.
            guard held.isSubset(of: .shift), let ch = characters?.first else { return false }
            return ch.isNumber || ch == "-" || ch == "." || ch == ","
        }
    }
}
