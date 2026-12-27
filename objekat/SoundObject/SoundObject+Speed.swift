import Foundation

// The automated speed seen from the object (@see SpeedWarp for the arithmetic, ParamRef.speed
// for the target). Everything that converts TIMELINE time into SOURCE time on an audio clip goes
// through `speedWarp` — without a curve it is the static `× speedRatio`, exactly as before.
extension SoundObject {

    /// The points of the speed curve, nil when the speed is not automated.
    var speedCurvePoints: [AutomationPoint]? {
        guard let lane = automation.first(where: { $0.param == .speed }), !lane.points.isEmpty else { return nil }
        return lane.points
    }

    var hasSpeedCurve: Bool { speedCurvePoints != nil }

    /// W, the source consumed by local time (@see SpeedWarp): the curve if there is one, the
    /// static speed otherwise.
    var speedWarp: SpeedWarp {
        SpeedWarp(points: speedCurvePoints ?? [], staticRate: speedRatio)
    }

    /// The warp to hand a drawing — nil when the static speed rules, so a drawing keeps its
    /// historical, cheaper path.
    var speedCurveWarp: SpeedWarp? { hasSpeedCurve ? speedWarp : nil }

    /// Can this object carry a speed curve at all? An audio clip that does not loop (the two would
    /// have to agree on what a period of source IS — set aside, decision of 10 December 2026), and
    /// that carries no ARA source (Melodyne holds speed 1, @see ARAEligibility).
    var canAutomateSpeed: Bool { isClip && !showsPicture && !loopEnabled && araSource == nil }

    /// Source seconds consumed between two local times — `(b − a) × speedRatio` without a curve.
    /// What every gesture moving the ORIGIN of a clip's window reads (a trim, a cut, a fragment).
    func sourceSpan(fromLocal a: Double, toLocal b: Double) -> Double {
        hasSpeedCurve ? speedWarp.sourceSpan(from: a, to: b) : (b - a) * speedRatio
    }
}

extension WaveformShaping {
    /// `sourceTime` under a speed CURVE: the source heard at local `t`. Played forwards, the
    /// offset plus what has been consumed; in reverse the range is read back from its end,
    /// `W(duration)` being its length.
    static func sourceTime(localTime t: Double, sourceOffset: Double, duration: Double,
                                       warp: SpeedWarp, isReversed: Bool) -> Double {
        isReversed ? sourceOffset + warp.source(at: duration) - warp.source(at: t)
                   : sourceOffset + warp.source(at: t)
    }
}
