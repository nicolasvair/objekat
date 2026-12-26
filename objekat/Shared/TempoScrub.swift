import Foundation

/// The tempo's figure dragged or wheeled over (I-AUD-04): slow, whole numbers, tenths under ⇧. Pure: asserted by
/// `tools/test_tempo_scrub.swift`.
struct TempoScrub {
    /// The travel of the hand that is worth one beat per minute, in points. A wheel's notch is worth one.
    static let pointsPerBPM: Double = 8

    let start: Double
    /// Has this gesture written the tempo already? Its undo point is then laid.
    var moved = false
    private var fineAdjust: FineAdjust
    private var last: Double

    init(start: Double, fine: Bool = false) {
        self.start = start
        last = start
        fineAdjust = FineAdjust(fine: fine)
    }

    /// The tempo for a travel (in points, upwards, since the gesture began); nil while it has not changed.
    mutating func value(travel: Double, fine: Bool) -> Double? {
        let moved = fineAdjust.effective(travel / Self.pointsPerBPM, fine: fine)
        // A travel too short to be worth a step leaves a tempo with decimals alone.
        guard abs(moved) >= (fine ? FineAdjust.factor : 1) || last != start else { return nil }
        let v = min(300, max(20, FineAdjust.snapped(start + moved, to: 1, fine: fine)))
        let rounded = TempoText.rounded(v)
        guard rounded != last else { return nil }
        last = rounded
        return rounded
    }
}
