import Foundation

// MARK: - The stems of a session written before format 57
//
//  • A stem and the Main carried a GAIN of their own (`gainDb`, laid after the bus's plugins). A stem is an export
//    channel and has no level (M-MIX-11): a non-neutral one becomes a gain stage at the end of the bus's chain, where it
//    was heard. Beyond the stage's ±24 dB, several; silence (-96 dB and under), a muted stage.
//  • The stem palette had TEN colours. The emerald (index 7) left it: the stem that wears it keeps it as a FREE colour
//    (`colorHex`), and the two after it move up by one.
//
// The gain is presence-driven (a second run finds nothing); the colours need the file's format number, an index saying
// nothing about the palette it was written with. Pure. The load is not marked modified: nothing changed to the ear.

enum StemFormat57 {

    static let emerald = 0x009873

    static func migrate(_ stems: inout [Stem], from version: Int) {
        for i in stems.indices {
            if let dB = stems[i].legacyGainDb {
                stems[i].plugins += stages(dB)
                stems[i].legacyGainDb = nil
            }
            guard version < 57 else { continue }
            let old = ((stems[i].colorIndex % 10) + 10) % 10
            if old == 7 { stems[i].colorHex = emerald; stems[i].colorIndex = 0 }
            else { stems[i].colorIndex = old > 7 ? old - 1 : old }
        }
    }

    static func stages(_ dB: Float) -> [ObjectPlugin] {
        guard dB.isFinite, dB > -96 else { return [.makeGainStage(face: .gainPanMute, values: GainStageValues(muted: true))] }
        var left = dB, out: [ObjectPlugin] = []
        while abs(left) > 0.0001 {
            let step = GainStageValues(gainDb: left).clamped
            out.append(.makeGainStage(face: .gain, values: step))
            left -= step.gainDb
        }
        return out
    }
}
