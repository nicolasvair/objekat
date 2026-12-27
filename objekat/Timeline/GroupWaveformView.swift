import SwiftUI
import Perception

struct GroupWaveformView: View {
    var waveformCache: WaveformCache
    let children: [SoundObject]
    let groupStartTime: Double
    let pixelsPerSecond: Double
    let stemColor: Color
    // The block's absolute position (= the GroupBlockView's .offset) plus the visible window,
    // so as to bound the drawing to the screen: at high zoom the block is millions of px wide.
    let blockXPos: Double
    let scrollOffsetX: CGFloat
    let viewportWidth: CGFloat
    // The (gain/fade) modifier of the group block itself, applied to the WHOLE composite.
    // Subgroups add their own recursively (nesting).
    let rootMod: WaveformShaping.Modifier
    // Is the group block itself muted? → a greyed-out composite (on its own block).
    let rootMuted: Bool
    let waveformDisplayDB: Double
    /// The GROUP's own loop (not a child's): the envelope of its DIRECT children repeats for as
    /// long as the group's window exceeds it — @see SoundObject.canLoop/groupContentSpan,
    /// OBJEngineCore.mm refreshContainerSpanForKey (the same envelope computation). The WHOLE
    /// composite (every descendant flattened, not just markers) is redrawn on each repeat,
    /// bounded by the visible window like the rest of the canvas. @see [[loop-item-plan]]
    /// The loop's IN/OUT bounds, in seconds LOCAL to the block (`nil` = no loop).
    /// @see SoundObject.loopMarkerLocalRange
    var loopRange: (start: Double, end: Double)? = nil
    /// The attached FX links switched off: their gain stages do not count in the descendants' drawn
    /// gain (@see EditViewModel.offFXLinkIDs, GainStageDisplay).
    let offBins: Set<UUID>
    /// Seconds per beat (60 / tempo): a MIDI child's notes are in beats.
    let secPerBeat: Double

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        PerceivedCanvas { ctx, size in
            GroupWaveformDrawing.draw(
                into: ctx, size: size, waveformCache: waveformCache, children: children,
                groupStartTime: groupStartTime, pixelsPerSecond: pixelsPerSecond,
                stemColor: stemColor, blockXPos: blockXPos, scrollOffsetX: scrollOffsetX,
                viewportWidth: viewportWidth, rootMod: rootMod, rootMuted: rootMuted,
                waveformDisplayDB: waveformDisplayDB, loopRange: loopRange, offBins: offBins,
                secPerBeat: secPerBeat)
        }
        .allowsHitTesting(false)
    }
}

/// The group composite's DRAWING, away from any view: `GroupWaveformView` (the rich block) and
/// `TimelineView.plainBlocksCanvas` (the batched Canvas) both call `draw`. @see `draw`.
enum GroupWaveformDrawing {
    /// A ceiling on redrawn repeats: a very short period at high zoom must not generate an
    /// unreasonable number of iterations (the same safeguard as MidiNotesPreview).
    fileprivate static let maxLoopRepeats = 2000

    /// A descendant's own modifier: its fader + its serial gain stages, and its fades (@see
    /// SoundObject.drawnGain(offBins:)). Composed as a product down the nesting. `shift`: the repeats of
    /// the loops ABOVE it, which replay its fades and its curves; its own loop does not (its chain comes after).
    private static func modifier(for o: SoundObject, shift: Double, offBins: Set<UUID>) -> WaveformShaping.Modifier {
        WaveformShaping.Modifier(
            absStart: o.startTime + shift, duration: o.duration,
            fadeIn: o.fadeIn, fadeOut: o.fadeOut,
            curveIn: o.fadeInCurve, curveOut: o.fadeOutCurve,
            gain: o.drawnGain(offBins: offBins))
    }

    /// A ceiling on expanded instances, all depths together: two nested loops multiply their
    /// repeats, and the product has to stay bounded.
    private static let maxInstances = 4000

    /// One occurrence of a descendant clip, placed in the ROOT BLOCK's frame of reference.
    private struct ClipInstance {
        let clip: SoundObject
        let mods: [WaveformShaping.Modifier]
        /// The cumulative offset (s) to add to `clip.startTime - groupStartTime`: the sum of the
        /// loop foldings crossed on the way down. 0 when nothing loops.
        let shift: Double
        /// The window (in s, local to the root block) outside which this occurrence is cut:
        /// the intersection of the windows of every ancestor group and of their repeats.
        let winLo: Double
        let winHi: Double
    }

    /// One occurrence of a descendant MIDI clip, placed like a `ClipInstance` (same `shift`, same
    /// window), but with no modifier: a MIDI take has no waveform to scale, and the note preview of
    /// a block does not follow the fader either.
    private struct MidiInstance {
        let clip: SoundObject
        let shift: Double
        let winLo: Double
        let winHi: Double
    }

    /// Expands the descendants into instances recursively. Each ancestor group brings two things:
    /// its WINDOW — whatever overflows is cut by the container, on the engine side as here —
    /// and, if it loops, its REPEATS. That second point is what the composite ignored: only the
    /// root block's loop was expanded, so that a looped group NESTED in another never showed
    /// more than its first period, the waveform coming adrift from the sound at the very next
    /// repeat. The folding is the same as at the root and as on the engine side — the material at
    /// the IN point lands at the start of each period (@see refreshContainerSpanForKey:).
    /// A MUTED descendant (a clip, a MIDI clip or a subgroup) is LEFT OUT of the parent's composite:
    /// only what is heard is drawn. The MIDI clips go to their own list (`midi`), the budget of
    /// `maxInstances` being shared by both.
    private static func expand(_ objs: [SoundObject],
                        groupStartTime: Double,
                        shift: Double,
                        win: (lo: Double, hi: Double),
                        mods: [WaveformShaping.Modifier],
                        visible: (lo: Double, hi: Double),
                        offBins: Set<UUID>,
                        into out: inout [ClipInstance],
                        midi: inout [MidiInstance]) {
        guard win.hi > win.lo else { return }
        for o in objs {
            if o.isMuted { continue }   // a muted child → nothing in the parent group
            guard out.count + midi.count < Self.maxInstances else { return }
            let start = o.startTime - groupStartTime + shift
            let lo = max(win.lo, start)
            let hi = min(win.hi, start + o.duration)
            // Outside the parent's window, or off screen: nothing to expand.
            guard hi > lo, hi > visible.lo, lo < visible.hi else { continue }

            switch o.kind {
            case .clip:
                // A picture goes in too: its path is a movie, so it draws no sound, but its THUMBNAILS
                // (the band above the composite, @see `draw`).
                out.append(ClipInstance(clip: o, mods: mods + [modifier(for: o, shift: shift, offBins: offBins)],
                                        shift: shift, winLo: lo, winHi: hi))
            case .midiClip:
                midi.append(MidiInstance(clip: o, shift: shift, winLo: lo, winHi: hi))
            case .aux:
                continue   // an aux (receive only)
            case .group(let sub, _):
                let subMods = mods + [modifier(for: o, shift: shift, offBins: offBins)]
                guard let r = o.loopMarkerLocalRange, r.end - r.start > 0.02 else {
                    expand(sub, groupStartTime: groupStartTime, shift: shift, win: (lo, hi),
                           mods: subMods, visible: visible, offBins: offBins, into: &out, midi: &midi)
                    continue
                }
                let period = r.end - r.start
                let origin = min(0, r.start)   // the origin of the repeats — @see body
                let from   = max(lo, visible.lo)
                let until  = min(hi, visible.hi)
                var k = max(0, Int(((from - start - origin) / period).rounded(.down)))
                while start + origin + Double(k) * period < until, out.count + midi.count < Self.maxInstances {
                    expand(sub, groupStartTime: groupStartTime,
                           shift: shift + origin + Double(k) * period - r.start,
                           win: (max(lo, start + origin + Double(k) * period),
                                 min(hi, start + origin + Double(k + 1) * period)),
                           mods: subMods, visible: visible, offBins: offBins, into: &out, midi: &midi)
                    k += 1
                }
            }
        }
    }

    /// Draws the group's composite into `ctx`, in the block's LOCAL coordinates (x = 0 is the
    /// block's left edge, `size` is the block's size). The whole body of what used to be
    /// `GroupWaveformView`'s `Canvas`, lifted out so that the rich view and the batched Canvas of
    /// `TimelineView` (`plainBlocksCanvas`, for the groups it draws) run the SAME code — one
    /// drawing, two regimes, and no way for them to drift apart.
    ///
    /// `blockXPos` is the block's ABSOLUTE x (with the window's `scrollOffsetX` / `viewportWidth`
    /// it bounds the drawing to the screen: at high zoom the block is millions of px wide), and
    /// `groupStartTime` the instant of the block's left edge. The caller clips to the block's
    /// outline (the corners are rounded at 20).
    static func draw(into ctx: GraphicsContext, size: CGSize,
                     waveformCache: WaveformCache,
                     children: [SoundObject],
                     groupStartTime: Double,
                     pixelsPerSecond: Double,
                     stemColor: Color,
                     blockXPos: Double,
                     scrollOffsetX: CGFloat,
                     viewportWidth: CGFloat,
                     rootMod: WaveformShaping.Modifier,
                     rootMuted: Bool,
                     waveformDisplayDB: Double,
                     loopRange: (start: Double, end: Double)?,
                     offBins: Set<UUID>,
                     secPerBeat: Double) {
        let h = size.height
        // A muted group (on its own block) = a greyed-out composite.
        let fillColor = rootMuted ? Color.gray.opacity(0.4) : stemColor.opacity(0.55)

        // The visible window in the block's local coordinates (x=0 = the block's left edge).
        let margin: CGFloat = 2
        let visStart = Int(max(0, scrollOffsetX - CGFloat(blockXPos) - margin))
        let visEnd   = Int(min(size.width, scrollOffsetX + viewportWidth - CGFloat(blockXPos) + margin))
        guard visEnd > visStart else { return }

        // The GROUP's loop: how many times to redraw the whole composite, and at what pitch.
        // The period = the [IN,OUT] slice the model set; it repeats FROM THE BLOCK'S LEFT EDGE
        // (the left edge plays the part of the IN point), exactly like the engine's folding —
        // @see refreshContainerSpanForKey:, WaveformDrawing.LoopFold.
        var groupPeriod = 0.0
        var loopStart = 0.0
        var loopOrigin = 0.0
        var repeats: [Int] = [0]
        if let r = loopRange, r.end - r.start > 0.02, !children.isEmpty {
            groupPeriod = r.end - r.start
            loopStart   = r.start
            // The ORIGIN of the repeats, local to the block. The engine sets the container's offset
            // to max(0, start − IN): as long as the IN point lives INSIDE the block — the ordinary
            // case — that offset is zero and the first period starts at the LEFT edge.
            // When the IN PRECEDES the block (the right half of a cut looped group, @see
            // EditViewModel.loopedGroupRightHalf), it is what sets the origin: the grid of repeats
            // is offset by as much, and that is exactly what preserves the phase across the cut.
            // @see refreshContainerSpanForKey:
            loopOrigin  = min(0, r.start)
            let tStart = Double(visStart) / pixelsPerSecond
            let tEnd   = Double(visEnd) / pixelsPerSecond
            let kMin = max(0, Int(((tStart - loopOrigin) / groupPeriod).rounded(.down)))
            let kMax = max(kMin, Int(((tEnd - loopOrigin) / groupPeriod).rounded(.down)))
            repeats = Array(kMin...min(kMax, kMin + Self.maxLoopRepeats))
        }
        let looping = groupPeriod > 0

        // The full expansion: the root block's repeats, AND those of every looped group met
        // on the way down. Each instance knows where it is laid (`shift`) and how far it is
        // allowed to extend (`winLo`/`winHi`) — the windows of the containers crossed, their
        // repeats included.
        let blockDuration = Double(size.width) / pixelsPerSecond
        let visible = (lo: Double(visStart) / pixelsPerSecond,
                       hi: Double(visEnd)   / pixelsPerSecond)
        var instances: [ClipInstance] = []
        var midiInstances: [MidiInstance] = []
        for k in repeats {
            // The composite's offset for this repeat: the material at `loopStart` lands at the
            // start of period k.
            let shift = loopOrigin + Double(k) * groupPeriod - (looping ? loopStart : 0)
            // Each repeat shows ONLY its period: whatever goes past the OUT point is cut by the
            // folding on the engine side, and must not bleed onto the next repeat.
            let repLo = looping ? loopOrigin + Double(k) * groupPeriod : 0
            let repHi = looping ? min(blockDuration, loopOrigin + Double(k + 1) * groupPeriod)
                                : blockDuration
            expand(children, groupStartTime: groupStartTime, shift: shift, win: (repLo, repHi), mods: [rootMod],
                   visible: visible, offBins: offBins, into: &instances, midi: &midiInstances)
        }

        // The PICTURES the group holds: their thumbnails in a band under the name, the sound's
        // composite squeezed below it (@see VideoThumbnailDrawing). Only what is on screen.
        var waveY0 = 0.0, waveH = h
        // The band is decided by what the group HOLDS (not by what is on screen), so the composite
        // does not jump as one scrolls a picture in and out of view.
        let pictureInstances = instances.filter { $0.clip.showsPicture }
        if Self.holdsPicture(children) {
            let band = VideoThumbnailDrawing.band(blockHeight: h)
            let bandY = band.y, bandH = band.height
            for inst in pictureInstances {
                guard let pic = VideoThumbnailDrawing.Picture(inst.clip) else { continue }
                let relStart = inst.clip.startTime - groupStartTime + inst.shift
                VideoThumbnailDrawing.draw(
                    into: ctx, picture: pic, originX: relStart * pixelsPerSecond,
                    bandY: bandY, bandH: bandH,
                    clipLo: max(inst.winLo, relStart) * pixelsPerSecond,
                    clipHi: min(inst.winHi, relStart + inst.clip.duration) * pixelsPerSecond,
                    visibleLo: Double(visStart), visibleHi: Double(visEnd),
                    pixelsPerSecond: pixelsPerSecond, opacity: rootMuted ? 0.5 : 1)
            }
            waveY0 = band.waveY
            waveH = max(0, h - waveY0)
        }
        // the band's edge = 0 dBFS; waveform zoom (display dB, without touching the sound).
        let waveMid = waveH * 0.5
        let waveVScale = waveMid * WaveformShaping.linearGain(dB: Float(waveformDisplayDB))

        for inst in instances where !inst.clip.isPicture {
            let child = inst.clip
            let mods  = inst.mods
            let shift = inst.shift
            guard case .clip(let filePath, let sourceOffset, _, let speedRatio, let isReversed) = child.kind,
                  let fileDuration = waveformCache.duration(for: filePath),
                  fileDuration > 0
            else { continue }

            let relStart = child.startTime - groupStartTime + shift
            // The instance's bounds ∩ the containers' windows ∩ the visible window.
            let xStart = max(max(0, Int(inst.winLo * pixelsPerSecond)), visStart)
            let xEnd   = min(min(Int(size.width), Int(inst.winHi * pixelsPerSecond)), visEnd)
            guard xEnd > xStart else { continue }

            // The child's OWN loop (independent of the group's): the same rule as
            // WaveformDrawing (@see [[loop-item-plan]]).
            let loopPeriod = (child.loopEnabled && !isReversed && fileDuration > sourceOffset)
                ? fileDuration - sourceOffset : nil

            // A speed CURVE on the child (@see SpeedWarp): built once per child per frame.
            let childWarp = child.speedCurveWarp
            // The file time at a local pixel's left edge (the child's own loop folded in).
            func fileTime(_ i: Int) -> Double {
                let timeInChild = Double(i) / pixelsPerSecond - relStart
                var t = childWarp.map {
                    WaveformShaping.sourceTime(localTime: timeInChild, sourceOffset: sourceOffset,
                                               duration: child.duration, warp: $0, isReversed: isReversed)
                } ?? WaveformShaping.sourceTime(
                    localTime: timeInChild, sourceOffset: sourceOffset,
                    duration: child.duration, speedRatio: speedRatio, isReversed: isReversed)
                if let period = loopPeriod, period > 0, t >= fileDuration {
                    t = sourceOffset + (t - sourceOffset).truncatingRemainder(dividingBy: period)
                }
                return t
            }
            // A column's file span, unfolded — @see WaveformDrawing.appendPeaksFill.
            let srcStep = (isReversed ? -speedRatio : speedRatio) / pixelsPerSecond

            // The file window on screen, for the samples region past the threshold — the SAME
            // path a top-level clip takes, which is the whole point: the composite used to read
            // peaks only, capped at 1 000/s, and showed steps where the clip was smooth. Under
            // the child's own loop the folded times are not monotonic, so the window is the
            // span actually visited, measured rather than taken from the two ends.
            var window: (lo: Double, hi: Double)? = nil
            if pixelsPerSecond >= WaveformCache.sampleModeThreshold {
                var lo = Double.infinity, hi = -Double.infinity
                if loopPeriod != nil {
                    for i in xStart...xEnd {
                        let a = fileTime(i)
                        lo = min(lo, a, a + srcStep); hi = max(hi, a, a + srcStep)
                    }
                } else {
                    let a = fileTime(xStart), b = fileTime(xEnd) + srcStep
                    lo = min(a, b); hi = max(a, b)
                }
                window = (lo, hi)
            }
            guard let source = WaveformDrawing.envelopeSource(
                waveformCache: waveformCache, filePath: filePath,
                pixelsPerSecond: pixelsPerSecond, window: window) else { continue }

            var path = Path()
            WaveformDrawing.appendEnvelopeFill(
                to: &path, from: xStart, through: xEnd,
                x: { Double($0) }, y0: waveY0, h: waveH, mid: waveMid, vScale: waveVScale) { i in
                let a = fileTime(i)
                // MERGED, even for a stereo child: the composite stays ONE silhouette. It is
                // many clips laid over each other at half opacity, and its band is the group's
                // — a left/right split there would stack every child's left over every other
                // child's, a picture of no channel anybody hears. The clip's own block is where
                // its two lanes are read (@see WaveformDrawing.appendLanesFill).
                let e = source.mergedEnvelope(fileA: a, fileB: childWarp != nil ? fileTime(i + 1) : a + srcStep)
                let t = groupStartTime + Double(i) / pixelsPerSecond
                let m = WaveformShaping.combinedMultiplier(mods, atAbsTime: t)
                return (Double(e.lo) * m, Double(e.hi) * m)
            }
            ctx.fill(path, with: .color(fillColor))
            // Under one sample per pixel the envelope degenerates to a line (lo == hi, @see
            // WaveformPeaks.sampleEnvelope): a fill with no area draws nothing, so the outline
            // carries it — what the clip's own stroke does in WaveformDrawing.draw.
            if let r = source.region, r.sampleRate * abs(srcStep) < 2 {   // the same rule as WaveformDrawing.draw
                ctx.stroke(path, with: .color(fillColor), lineWidth: 1)
            }
        }

        // The MIDI children's notes, over the waveforms, in the stem's colour (grey when the group
        // itself is muted, as the waveform is).
        drawMidiNotes(into: ctx, size: size, children: children, instances: midiInstances,
                      groupStartTime: groupStartTime, pixelsPerSecond: pixelsPerSecond,
                      secPerBeat: secPerBeat, visStart: visStart, visEnd: visEnd,
                      color: rootMuted ? Color.gray : stemColor, muted: rootMuted)

        if looping {
            var markers = Path()
            for k in repeats {
                let t = loopOrigin + Double(k) * groupPeriod
                guard t > 0.02 else { continue }
                let x = t * pixelsPerSecond
                markers.move(to: CGPoint(x: x, y: 0))
                markers.addLine(to: CGPoint(x: x, y: h))
            }
            ctx.stroke(markers, with: .color(stemColor.opacity(0.5)),
                      style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        }
    
    }

    /// A picture at any depth (muted ones included: the band must not come and go with a mute).
    private static func holdsPicture(_ objs: [SoundObject]) -> Bool {
        objs.contains { o in
            if o.showsPicture { return true }
            if case .group(let sub, _) = o.kind { return holdsPicture(sub) }
            return false
        }
    }

    /// The pitch range of every MIDI clip the group's composite can show: the audible ones (a muted
    /// clip or subgroup is left out, as `expand` leaves it out), at ANY distance from the screen. ONE
    /// scale for the whole group — two takes of one zone read against the same rows — and measured
    /// over what the group HOLDS and not over what is on screen, or the notes would breathe as one
    /// scrolls (the rule `MidiNotesDrawing` states for a single clip's range).
    /// A note MASKED behind its clip's edge weighs nothing, like a note its loop does not repeat.
    private static func midiPitchRange(_ objs: [SoundObject], secPerBeat: Double) -> ClosedRange<Int>? {
        var lo = Int.max, hi = Int.min
        func walk(_ list: [SoundObject]) {
            for o in list where !o.isMuted {
                switch o.kind {
                case .midiClip(let notes, _):
                    let loop = o.loopMarkerLocalRange
                    let lo0 = (loop?.start ?? 0) / secPerBeat - 1e-6
                    let hi0 = (loop?.end ?? o.duration) / secPerBeat - 1e-6
                    for n in notes where n.startBeat >= lo0 && n.startBeat < hi0 {
                        if n.pitch < lo { lo = n.pitch }
                        if n.pitch > hi { hi = n.pitch }
                    }
                case .group(let sub, _): walk(sub)
                case .clip, .aux: break
                }
            }
        }
        walk(objs)
        return lo <= hi ? lo...hi : nil
    }

    /// Draws the MIDI instances' notes into `ctx` (the block's local coordinates). A note is drawn
    /// where the engine would play it: its attack must fall in the instance's window (the clip's
    /// bounds ∩ the containers' windows, repeats included), and its length is cut at the window's
    /// end. The clip's own loop folds its pattern from the clip's left edge, as in its own block.
    private static func drawMidiNotes(into ctx: GraphicsContext, size: CGSize, children: [SoundObject],
                                      instances: [MidiInstance], groupStartTime: Double,
                                      pixelsPerSecond: Double, secPerBeat: Double,
                                      visStart: Int, visEnd: Int, color: Color, muted: Bool) {
        guard !instances.isEmpty, secPerBeat > 0, pixelsPerSecond > 0,
              let range = midiPitchRange(children, secPerBeat: secPerBeat) else { return }
        let lay = MidiNotesDrawing.layout(pitchRange: range, size: size)
        var batches: [MidiNotesDrawing.FillKey: Path] = [:]
        for inst in instances {
            let clip = inst.clip
            // A group's composite draws what PLAYS: a disabled note is left out (its own block greys it).
            let notes = clip.midiNotes.filter { !$0.disabled }
            guard !notes.isEmpty else { continue }
            let originX = (clip.startTime - groupStartTime + inst.shift) * pixelsPerSecond
            let winLo = inst.winLo * pixelsPerSecond
            let winHi = inst.winHi * pixelsPerSecond
            var local: [Int: Path] = [:]
            MidiNotesDrawing.forEachNote(
                notes: notes, layout: lay, secPerBeat: secPerBeat, pixelsPerSecond: pixelsPerSecond,
                originX: originX, size: size, loopRange: clip.loopMarkerLocalRange,
                visibleX: Double(visStart)...Double(visEnd)) { rect, velocity in
                // The attack must fall inside the window (a note whose attack is cut away is not
                // played), and the body stops at the window's end.
                guard rect.minX >= winLo - 0.001, rect.minX < winHi else { return }
                let r = CGRect(x: rect.minX, y: rect.minY,
                               width: min(rect.width, winHi - rect.minX), height: rect.height)
                local[velocity, default: Path()].addRoundedRect(
                    in: r, cornerSize: CGSize(width: min(2, r.height / 2), height: min(2, r.height / 2)))
            }
            for (velocity, path) in local {
                batches[MidiNotesDrawing.FillKey(color: color, velocity: velocity, muted: muted, dim: false),
                        default: Path()].addPath(path)
            }
        }
        MidiNotesDrawing.fill(batches, into: ctx)
    }

    /// The group's own amplitude modifier (gain / fades), applied to the WHOLE composite. Built
    /// from EFFECTIVE values — the caller hands the previewed ones during a drag, the model's own
    /// otherwise — `trimmed` seconds being what a crop under way takes off its left — and shared by the rich view and the Canvas (@see `GroupBlockView.rootMod`).
    static func rootModifier(for group: SoundObject, absStart: Double, duration: Double,
                             fadeIn: Double, fadeOut: Double,
                             curveIn: FadeCurve, curveOut: FadeCurve, trimmed: Double,
                             offBins: Set<UUID>) -> WaveformShaping.Modifier {
        WaveformShaping.Modifier(
            absStart: absStart, duration: duration,
            fadeIn: fadeIn, fadeOut: fadeOut,
            curveIn: curveIn, curveOut: curveOut,
            gain: group.drawnGain(offBins: offBins).from(trimmed))
    }
}
