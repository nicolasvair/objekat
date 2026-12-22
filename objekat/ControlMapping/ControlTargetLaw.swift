import Foundation

// MARK: - The law of a target's travel (docs/plan_midi_mapping.md, 2.2 and section 8, N1)
//
// A controller sends a NORMALISED value (a CC's 0…127 over 127, so 0…1); a target lives in its own
// units (dB for a fader, −1…1 for a pan, 0…1 for a plugin parameter). This file is the whole
// conversion, and it is LINEAR EVERYWHERE — in dB for a fader or a send, in the plain unit for the
// rest: one rule a hand can predict, no taper to learn per target. Pure, no model, no engine.
//
//   units = min + normalised × (max − min)
//
// `min > max` is legal and simply runs the travel backwards (it is the same thing as `invert`; the
// window normalises the pair for display). The ends are the mapping's own (`minValue` / `maxValue`,
// in the target's units) or, when it carries none, the target's DEFAULT range below:
//
//   volume   −96 … 0 dB            (the user's call: a fader that starts silent and ends at unity)
//   send     −60 … 0 dB            (N1, revised 2026-11-29: from the send's own floor `sendMinDb` to unity)
//   pan      −1 … 1
//   plugin   0 … 1                 (the normalisation `ParamRef.plugin` already has — an object's
//                                   plugin, a bus's plugin, a gain stage included)
//   switch / action                no law: always a button (a gain stage's mute is a switch, @see `isStageMute`)
//
// What the TARGET can physically take is wider than the default and is the `limits`: an explicit
// min or max outside them is refused by the API. (A send cannot go below its setter's floor `sendMinDb`,
// so neither its default nor its limits do.)

enum ControlTargetLaw {

    /// The travel a mapping has when it states no ends, in the target's units; nil for a target with
    /// no law (a switch, an action, the two decode-only legacy trims).
    static func defaultRange(for target: ControlTarget) -> (min: Float, max: Float)? {
        if target.isStageMute { return nil }
        switch target {
        case .param(_, let ref):
            switch ref {
            case .volume:                     return (-96, 0)
            case .send:                       return (sendMinDb, 0)
            case .pan:                        return (-1, 1)
            case .plugin:                     return (0, 1)
            case .chainInGain, .chainOutGain, .speed, .videoEffect: return nil
            }
        case .stemPlugin:                     return (0, 1)
        case .objectSwitch, .action:          return nil
        }
    }

    /// The widest travel a mapping's ends may be set to, in the target's units; nil where there is no law.
    static func limits(for target: ControlTarget) -> ClosedRange<Float>? {
        if target.isStageMute { return nil }
        switch target {
        case .param(_, let ref):
            switch ref {
            case .volume:                     return ref.valueRange                  // −96 … 40 dB
            case .send:                       return sendMinDb...sendMaxDb           // −60 … +6 dB, the setter's own range
            case .pan:                        return ref.valueRange                  // −1 … 1
            case .plugin:                     return ref.valueRange                  // 0 … 1
            case .chainInGain, .chainOutGain, .speed, .videoEffect: return nil
            }
        case .stemPlugin:                     return 0...1
        case .objectSwitch, .action:          return nil
        }
    }

    /// The ends a mapping really uses: its own where it states them, the law's default for the rest.
    /// nil for a target with no law.
    static func bounds(of mapping: ControlMapping) -> (min: Float, max: Float)? {
        guard let d = defaultRange(for: mapping.target) else { return nil }
        return (mapping.minValue ?? d.min, mapping.maxValue ?? d.max)
    }

    /// Normalised (0…1, clamped) → the target's units, linear between `min` and `max`.
    static func units(forNormalized c: Float, min: Float, max: Float) -> Float {
        let t = Swift.min(Swift.max(c, 0), 1)
        return min + t * (max - min)
    }

    /// The target's units → normalised (0…1, clamped), the inverse of `units`. A travel with equal
    /// ends has no inverse: 0.
    static func normalized(forUnits v: Float, min: Float, max: Float) -> Float {
        let span = max - min
        guard span != 0 else { return 0 }
        return Swift.min(Swift.max((v - min) / span, 0), 1)
    }
}
