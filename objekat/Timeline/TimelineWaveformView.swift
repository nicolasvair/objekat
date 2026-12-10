import SwiftUI
import Perception

struct TimelineWaveformView: View {
    var waveformCache: WaveformCache
    let filePath: String
    let sourceOffset: Double
    let pixelsPerSecond: Double
    let scrollOffsetX: CGFloat
    let viewportWidth: CGFloat
    let xPos: Double
    let stemColor: Color
    let isSelected: Bool
    // Shaping at render time (the effective values, a drag preview included).
    let clipDuration: Double
    let speedRatio: Double
    let isReversed: Bool
    /// The speed CURVE, nil when the static speed rules (@see SoundObject.speedCurveWarp).
    var speedWarp: SpeedWarp? = nil
    let volumeDb: Float
    let fadeIn: Double
    let fadeOut: Double
    var curveIn:  FadeCurve = .linear
    var curveOut: FadeCurve = .linear
    let isMuted: Bool
    let waveformDisplayDB: Double
    /// The loop's IN/OUT bounds in seconds LOCAL to the block (`nil` = no loop).
    /// @see SoundObject.loopMarkerLocalRange
    var loopRange: (start: Double, end: Double)? = nil
    /// The clip's channel choice — how a STEREO file's two lanes are drawn (@see `ChannelMode`).
    var channelMode: ChannelMode = .lr

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        if let fileDuration = waveformCache.duration(for: filePath), fileDuration > 0 {
            let _ = fileDuration   // an explicit guard: no drawing without a loaded length.
            PerceivedCanvas { ctx, size in
                WaveformDrawing.draw(
                    into: ctx, size: size,
                    waveformCache: waveformCache, filePath: filePath,
                    sourceOffset: sourceOffset, pixelsPerSecond: pixelsPerSecond,
                    scrollOffsetX: scrollOffsetX, viewportWidth: viewportWidth, xPos: xPos,
                    stemColor: stemColor, isSelected: isSelected,
                    clipDuration: clipDuration, speedRatio: speedRatio, isReversed: isReversed,
                    speedWarp: speedWarp,
                    volumeDb: volumeDb, fadeIn: fadeIn, fadeOut: fadeOut,
                    curveIn: curveIn, curveOut: curveOut,
                    isMuted: isMuted, waveformDisplayDB: waveformDisplayDB, loopRange: loopRange,
                    channelMode: channelMode)
            }
            .allowsHitTesting(false)
        }
    }
}
