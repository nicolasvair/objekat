import SwiftUI
import CoreGraphics

// MARK: - Timeline thumbnails of a picture: the drawing
//
// ONE function for the three places a picture is drawn on the timeline: the batched Canvas
// (`TimelineView.plainBlocksCanvas`), the rich block (`SoundBlockView`) and a group's composite
// (`GroupWaveformDrawing`). Only the tiles intersecting the viewport are drawn (@see
// `VideoThumbnailPlan.tiles`); a missing image is asked of the cache and the nearest one cached is
// shown meanwhile. The source time is the player's own (`VideoResolver.foldPicture` +
// `WaveformShaping.sourceTime`), the opacity the picture's fades (the same curve as the sound's), a
// muted picture dimmed. The image effects are NOT applied (a CoreImage pass per tile per frame).

@MainActor
enum VideoThumbnailDrawing {

    /// What the drawing reads of a picture: its stored values, or a gesture's preview of them.
    struct Picture {
        var path: String
        var aspect: Double
        var duration: Double
        var sourceOffset: Double
        var speed: Double
        var isReversed: Bool
        var fileDuration: Double
        var loop: VideoLoopRange?
        var fadeIn: Double
        var fadeOut: Double
        var curveIn: FadeCurve
        var curveOut: FadeCurve
        var isMuted: Bool

        /// The picture of an object (nil if it is not one). The optional overrides are a gesture's
        /// preview (`BlockPreviewGeometry`).
        init?(_ o: SoundObject, sourceOffset so: Double? = nil, duration d: Double? = nil,
              fadeIn fi: Double? = nil, fadeOut fo: Double? = nil,
              curveIn ci: FadeCurve? = nil, curveOut co: FadeCurve? = nil,
              loop: (start: Double, end: Double)?? = nil, isMuted: Bool? = nil) {
            guard case .clip(_, let offset, let fileDuration, let speed, let reversed) = o.kind,
                  let facet = o.video else { return nil }
            path = o.pictureFilePath
            aspect = facet.pixelSize.height > 0
                ? Double(facet.pixelSize.width) / Double(facet.pixelSize.height) : 16.0 / 9.0
            duration = d ?? o.duration
            sourceOffset = so ?? offset
            self.speed = speed
            isReversed = reversed
            self.fileDuration = fileDuration
            let l = loop ?? o.loopMarkerLocalRange
            self.loop = l.map { VideoLoopRange(start: $0.start, end: $0.end) }
            fadeIn = fi ?? o.fadeIn
            fadeOut = fo ?? o.fadeOut
            curveIn = ci ?? o.fadeInCurve
            curveOut = co ?? o.fadeOutCurve
            self.isMuted = isMuted ?? o.isMuted
        }

        /// Local time (0 = the picture's start) → source time, nil past the file (no frozen frame).
        func sourceTime(_ u: Double) -> Double? {
            let folded = VideoResolver.foldPicture(localTime: u, loop: loop, isReversed: isReversed)
            let s = WaveformShaping.sourceTime(localTime: folded, sourceOffset: sourceOffset,
                                               duration: duration, speedRatio: speed, isReversed: isReversed)
            guard s >= 0, fileDuration <= 0 || s < fileDuration else { return nil }
            return s
        }
    }

    /// The top of a block left to its name (the thumbnails start below it).
    static let nameBand: Double = 19
    /// The band of thumbnails of a block that has a sound as well, and where its waveform starts.
    static func band(blockHeight h: Double) -> (y: Double, height: Double, waveY: Double) {
        let height = max(0, (h - nameBand) * 0.45)
        return (nameBand, height, nameBand + height + 1)
    }
    /// The opacity a muted picture is drawn at.
    static let mutedOpacity = 0.3

    /// Draws the picture's tiles.
    /// - `originX`: the x of the picture's local time 0, in `ctx`'s frame.
    /// - `bandY` / `bandH`: the strip the tiles fill.
    /// - `clipLo` / `clipHi`: the x span the picture may draw in (its window, cut by its containers').
    /// - `visibleLo` / `visibleHi`: the viewport, in `ctx`'s frame.
    static func draw(into ctx: GraphicsContext, picture p: Picture,
                     originX: Double, bandY: Double, bandH: Double,
                     clipLo: Double, clipHi: Double,
                     visibleLo: Double, visibleHi: Double,
                     pixelsPerSecond pps: Double, opacity: Double = 1,
                     cache explicitCache: VideoThumbnailCache? = nil) {
        guard bandH >= 8, clipHi > clipLo else { return }
        let cache = explicitCache ?? .shared
        // Read so that the Canvas redraws when images arrive.
        _ = cache.revision
        let heightPx = VideoThumbnailPlan.heightBucket(forPoints: bandH)
        let tw = VideoThumbnailPlan.tileWidth(bandHeight: bandH, aspect: p.aspect)
        let tiles = VideoThumbnailPlan.tiles(
            originX: originX, clipLo: clipLo, clipHi: clipHi,
            visibleLo: visibleLo, visibleHi: visibleHi,
            tileWidth: tw, pixelsPerSecond: pps, speed: p.speed,
            sourceTime: p.sourceTime)
        guard !tiles.isEmpty else { return }
        var c = ctx
        c.clip(to: Path(CGRect(x: clipLo, y: bandY, width: clipHi - clipLo, height: bandH)))
        let base = opacity * (p.isMuted ? mutedOpacity : 1)
        for t in tiles {
            let key = VideoThumbKey(path: p.path, heightPx: heightPx, ms: t.ms)
            var img = cache.image(key)
            if img == nil {
                cache.want(key)
                img = cache.nearest(path: p.path, heightPx: heightPx, ms: t.ms, radius: t.stepMs * 4)
            }
            guard let img else { continue }
            let fade = WaveformShaping.fadeEnvelope(localTime: t.localTime, duration: p.duration,
                                                    fadeIn: p.fadeIn, fadeOut: p.fadeOut,
                                                    curveIn: p.curveIn, curveOut: p.curveOut)
            var tc = c
            tc.opacity = base * max(0.15, fade)
            // 1 pt between two frames: the eye reads them as frames, not as one stretched image.
            tc.draw(Image(decorative: img, scale: 1), in: CGRect(x: t.x, y: bandY, width: max(1, t.width - 1), height: bandH))
        }
    }
}
