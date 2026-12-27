import Foundation

/// The gain the drawn waveform follows: a number, and the curves that move it.
///
/// `at(t)` is LINEAR, `t` in seconds from the drawing's left edge. A fader at -96 dB (silence) stays silence whatever the
/// stages add — a muted-by-fader object does not come back on the screen because of a +12.
nonisolated struct DrawnGain: Equatable, Sendable {
    struct Curve: Equatable, Sendable {
        /// Sorted, in the object's own time.
        var points: [AutomationPoint]
        /// A stage's `gain` parameter, stored 0…1 over its range; the fader's curve is in dB.
        var ofStage: Bool

        func dB(at t: Double) -> Float {
            // The first point at or after `t`, by halves: the drawing asks once per pixel.
            var lo = 0, hi = points.count
            while lo < hi { let m = (lo + hi) / 2; if points[m].t < t { lo = m + 1 } else { hi = m } }
            let v = AutomationCurveMath.value(at: t, in: Array(points[max(0, lo - 1)..<min(points.count, lo + 1)]), default: 0)
            guard ofStage else { return v }
            let r = DrawnGain.stageRange
            return r.lowerBound + v * (r.upperBound - r.lowerBound)
        }
    }

    /// The dB a gain stage goes through (@see GainStageValues.gainRange): here so that this file compiles without the plugins.
    static let stageRange: ClosedRange<Float> = -24...24

    /// What does not move, linear.
    var base: Double
    var curves: [Curve] = []
    /// The object's time at the drawing's left edge: a crop from the left, previewed, slides the block under its curves.
    var origin: Double = 0

    static func linear(_ dB: Float) -> Double { dB <= -96 ? 0 : pow(10.0, Double(dB) / 20.0) }

    func at(_ t: Double) -> Double {
        curves.reduce(base) { $0 * Self.linear($1.dB(at: t + origin)) }
    }

    func from(_ origin: Double) -> DrawnGain { var g = self; g.origin = origin; return g }
}
