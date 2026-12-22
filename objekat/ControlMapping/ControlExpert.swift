import Foundation

// MARK: - The « Expert » settings of a mapping, as the window reads and writes them
// (docs/plan_midi_mapping.md, 1.1, 2.2 and 2.6 — increment 7)
//
// The ROUTER already applies every expert setting (invert, min / max, the three modes): this file adds nothing to what a
// controller does. It is the half of the window that has no view behind it, kept pure so that `tools/test_control_router.swift`
// can assert it with no screen:
//
//  - THE TRAVEL, DISPLAYED. A mapping may store `min > max` (the file, a script); the plan says the window shows it normalised
//    — min below max, and « Invert » ticked instead (2.2). The two spellings are one and the same travel: units = min + c ·
//    (max − min) runs backwards when min > max, and so does `invert` (the controller's 0…1 is mirrored before it is laid on
//    the travel). `travel(of:)` reads the pair that way and `setting…` writes it back in ONE canonical form — min ≤ max,
//    the direction in `invert` — so that editing either field or the box never leaves the two arguing.
//  - NOTHING IS STORED THAT THE LAW ALREADY SAYS. An end equal to the target's default is written as nil, so a mapping the
//    hand never made expert stays as the learning made it (and the file keeps leaving its defaults out).
//  - THE MODES A PAIR OFFERS. `continuous` only for a CC sweeping a parameter (2.6); a switch and a note or a key offer
//    toggle and momentary; an action has no mode worth choosing (it runs on the rising edge, whatever it says).
//  - HOW A BOX SHOWS AN END: the unit (dB for a fader or a send, the plain number for a pan or a plugin parameter), the
//    decimals and the steps — a drag snaps to a whole dB, a 0…1 value glides.
//
// Pure Foundation + the model: compiles alone with `ControlMapping.swift` and `ControlTargetLaw.swift`.

enum ControlExpert {

    /// A mapping's travel as the window shows it: `lo ≤ hi`, and whether it runs from `hi` down to `lo`.
    struct Travel: Equatable {
        var lo: Float
        var hi: Float
        var inverted: Bool
    }

    // MARK: Reading

    /// The travel of a mapping, normalised for display; nil for a target with no travel (a switch, an action).
    static func travel(of m: ControlMapping) -> Travel? {
        guard let b = ControlTargetLaw.bounds(of: m) else { return nil }
        if b.min > b.max { return Travel(lo: b.max, hi: b.min, inverted: !m.invert) }
        return Travel(lo: b.min, hi: b.max, inverted: m.invert)
    }

    /// The modes the Mode column offers for this pair, in the order shown. Empty for an action: it runs on the rising edge
    /// and the choice would change nothing.
    static func offeredModes(for m: ControlMapping) -> [ControlMapping.Mode] {
        if case .action = m.target { return [] }
        return ControlMapping.allowsContinuous(source: m.source, target: m.target)
            ? [.continuous, .toggle, .momentary]
            : [.toggle, .momentary]
    }

    /// Whether the Takeover column has a choice to offer: only a mapping that is read continuously (a button has no
    /// controller position to catch up on).
    static func offersTakeover(_ m: ControlMapping) -> Bool { m.effectiveMode == .continuous }

    // MARK: Writing

    /// Sets the low end. Held inside the target's limits and never above the high end (to run the other way, tick Invert).
    static func settingLo(_ v: Float, on m: ControlMapping) -> ControlMapping {
        guard let t = travel(of: m), let limits = ControlTargetLaw.limits(for: m.target) else { return m }
        var next = t
        next.lo = Swift.min(Swift.max(v, limits.lowerBound), t.hi)
        return store(next, on: m)
    }

    /// Sets the high end. Held inside the target's limits and never below the low end.
    static func settingHi(_ v: Float, on m: ControlMapping) -> ControlMapping {
        guard let t = travel(of: m), let limits = ControlTargetLaw.limits(for: m.target) else { return m }
        var next = t
        next.hi = Swift.max(Swift.min(v, limits.upperBound), t.lo)
        return store(next, on: m)
    }

    /// Ticks or unticks Invert, whichever way the travel was written before.
    static func settingInverted(_ on: Bool, on m: ControlMapping) -> ControlMapping {
        guard var t = travel(of: m) else { return m }
        t.inverted = on
        return store(t, on: m)
    }

    /// Back to the law's default for one end (a double click, ⌫ on the box): the low end, or the high end.
    static func resettingLo(on m: ControlMapping) -> ControlMapping {
        guard let d = ControlTargetLaw.defaultRange(for: m.target) else { return m }
        return settingLo(d.min, on: m)
    }
    static func resettingHi(on m: ControlMapping) -> ControlMapping {
        guard let d = ControlTargetLaw.defaultRange(for: m.target) else { return m }
        return settingHi(d.max, on: m)
    }

    /// Changes the mode — to one the pair can have (`offeredModes`); anything else leaves the mapping as it was.
    static func settingMode(_ mode: ControlMapping.Mode, on m: ControlMapping) -> ControlMapping {
        guard offeredModes(for: m).contains(mode) else { return m }
        var next = m
        next.mode = mode
        return next
    }

    /// Writes a travel in its canonical form: ends below one another, an end equal to the default left out, the direction in
    /// `invert`.
    private static func store(_ t: Travel, on m: ControlMapping) -> ControlMapping {
        guard let d = ControlTargetLaw.defaultRange(for: m.target) else { return m }
        var next = m
        next.minValue = t.lo == d.min ? nil : t.lo
        next.maxValue = t.hi == d.max ? nil : t.hi
        next.invert = t.inverted
        return next
    }

    // MARK: How an end is shown

    /// How a value box shows and drives one end of a travel.
    struct BoxStyle: Equatable {
        /// Appended to the number (" dB"); empty for a unit-less value.
        let unit: String
        let decimals: Int
        /// A drag rounds to a whole step (a whole dB); false = it glides (a 0…1 value).
        let snaps: Bool
        /// Points of drag for one unit of the value (what `DragValueBox` calls `pointsPerStep`).
        let pointsPerStep: Double
        /// ↑ / ↓, with ⇧ (fine) and with ⌘ (big).
        let keyStep: Double
        let fineKeyStep: Double
        let coarseKeyStep: Double
    }

    /// nil for a target with no travel.
    static func boxStyle(for target: ControlTarget) -> BoxStyle? {
        if target.isStageMute { return nil }
        switch target {
        case .param(_, let ref):
            switch ref {
            case .volume, .send:
                return BoxStyle(unit: " dB", decimals: 1, snaps: true, pointsPerStep: 6,
                                keyStep: 1, fineKeyStep: 0.1, coarseKeyStep: 6)
            case .pan, .plugin:
                return unitStyle
            case .chainInGain, .chainOutGain, .speed, .videoEffect:
                return nil
            }
        case .stemPlugin:
            return unitStyle
        case .objectSwitch, .action:
            return nil
        }
    }

    private static let unitStyle = BoxStyle(unit: "", decimals: 2, snaps: false, pointsPerStep: 150,
                                            keyStep: 0.05, fineKeyStep: 0.01, coarseKeyStep: 0.25)

    /// « -24.0 dB », « 0.50 ».
    static func format(_ v: Float, style: BoxStyle) -> String {
        String(format: "%.\(style.decimals)f", Double(v)) + style.unit
    }
}
