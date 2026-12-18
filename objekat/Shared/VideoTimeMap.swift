import Foundation

// MARK: - From a timeline instant to the pictures to show (plan-video §4.3)
//
// A PURE function: no view, no engine, no model type. It answers one question — "at timeline time
// `t`, which pictures are visible, and which instant of its file does each one show?" — from an
// index of the picture objects that carries, for each one, the windows of the groups it sits in.
// Being pure it is asserted alone (`tools/test_video_time_map.swift`) and called from three places
// that must agree: the preview's display link, `video.layers`, and `video.render_frame`.
//
// The rules, in the order they are applied to ONE picture:
//
//   for each ancestor group, from the root down to the direct parent:
//     - an INFINITE group has no window (the picture keeps its own extent);
//     - otherwise `t` must lie in [start, start + duration[ — whatever the group's content does
//       beyond it is cut by the container, on the engine side as here;
//     - a LOOPING group (IN/OUT range, local to the group) folds `t` back onto its slice. The fold
//       is the engine's: the container's offset is `max(0, start − IN)`, so the grid of repeats
//       starts at `min(start, start + IN)` and the material at IN lands at the start of each period
//       (`refreshContainerSpanForKey:`, `ContainerClipNode.cpp:224`) — written the same way in
//       `GroupWaveformView.expand` (`origin = min(0, r.start)`), so the picture, the drawn composite
//       and the sound are one definition seen three times.
//   then the picture's own window [start, start + duration[ — negative starts included: `t − start`
//   stays valid, there is no clamp at zero here (a picture may begin before 0, @see the negative
//   start convention) — then its own loop, then speed / offset (`WaveformShaping.sourceTime`).
//
// Fades (Q6): the fades of the picture and of every group above it multiply into its OPACITY, by the
// sound's own curve. A group's fade runs over the group's window at the time the group sees (before
// its loop fold: no new fade-in at each turn), the picture's over its own window before its own loop
// fold. Nothing below 1/255 is drawn or counted in the cap of two.
//
// Silence (Q7): a picture is HIDDEN exactly when a sound at its place would be reduced to silence —
// its own mute, its stem's mute, a solo elsewhere — or when a group above it would be. The resolver
// reads none of those rules: the index builder has already folded them into `isMuted` (@see
// `VideoObjectIndex.init(items:audibility:)`), and `VideoResolver.Presence` is the one place that acts
// on it. Fades (Q6) act at the same place.
//
// Two layers at most, the FRONT-most ones (§2.7), chosen AFTER the window and opacity filtering: after
// `windowOnly` cuts many picture objects overlap in time without being visible.

/// One group between the root and a picture: only what the resolver reads of it.
nonisolated struct VideoGroupWindow: Equatable, Sendable {
    /// The group's object, when the index was built from the model: what lets a fade being dragged be
    /// carried onto the window it belongs to (@see `VideoObjectIndex.previewing`).
    var id: UUID? = nil
    var lane: Int
    var start: Double
    var duration: Double
    /// An infinite bus has no window.
    var isInfinite: Bool
    /// The loop's IN/OUT, in seconds LOCAL to the group (0 = its start); nil when the loop is off.
    var loop: VideoLoopRange?
    /// The group is reduced to silence by the listening composition (its mute, its stem's, a solo
    /// that filters it out): the pictures below it are hidden (@see `VideoResolver.Presence`). The
    /// index builder fills it from `AudibilitySnapshot.isSilenced`, never from the object's flag alone.
    var isMuted: Bool = false
    /// The group's own fades, over ITS window (lengths in seconds, with their shapes): they multiply the
    /// opacity of every picture below it, as `ObjWindowFade` multiplies the sound. An infinite group has
    /// no window, hence no fade.
    var fadeIn: Double = 0
    var fadeOut: Double = 0
    var fadeInCurve: FadeCurve = .linear
    var fadeOutCurve: FadeCurve = .linear
    /// The group's image effects (its synoptic in Image mode), applied to every picture inside it.
    var effects: [VideoEffect] = []
    /// The automation curves of those effects' parameters, in the group's own time (@see VideoEffectCurve).
    var effectCurves: [VideoEffectCurve] = []

    init(id: UUID? = nil, lane: Int, start: Double, duration: Double, isInfinite: Bool = false,
         loop: VideoLoopRange? = nil, isMuted: Bool = false,
         fadeIn: Double = 0, fadeOut: Double = 0,
         fadeInCurve: FadeCurve = .linear, fadeOutCurve: FadeCurve = .linear) {
        self.id = id; self.lane = lane; self.start = start; self.duration = duration
        self.isInfinite = isInfinite; self.loop = loop; self.isMuted = isMuted
        self.fadeIn = fadeIn; self.fadeOut = fadeOut
        self.fadeInCurve = fadeInCurve; self.fadeOutCurve = fadeOutCurve
    }
}

nonisolated struct VideoLoopRange: Equatable, Sendable {
    var start: Double
    var end: Double
    var length: Double { end - start }
}

/// One picture object, with its ancestors.
nonisolated struct VideoPictureEntry: Equatable, Sendable {
    var id: UUID
    var filePath: String
    var lane: Int
    var start: Double
    var duration: Double
    /// Seconds of the SOURCE, invariant to speed (@see the offset convention).
    var sourceOffset: Double
    var speedRatio: Double
    var isReversed: Bool
    var fileDuration: Double
    /// The object's own loop (a slice of itself, local to the object); nil when off.
    var loop: VideoLoopRange?
    var nominalFPS: Double
    /// The picture object is reduced to silence by the listening composition, as a sound at its place
    /// would be: hidden (@see `VideoGroupWindow.isMuted`).
    var isMuted: Bool = false
    /// The picture's own fades over its window: its OPACITY goes with them (Q6), by the same curve as
    /// the sound's gain (`WaveformShaping.fadeEnvelope`).
    var fadeIn: Double = 0
    var fadeOut: Double = 0
    var fadeInCurve: FadeCurve = .linear
    var fadeOutCurve: FadeCurve = .linear
    /// The picture's own image effects (its synoptic in Image mode).
    var effects: [VideoEffect] = []
    /// The automation curves of those effects' parameters, in the picture's own time.
    var effectCurves: [VideoEffectCurve] = []
    /// Root → direct parent. Empty for a picture at the root.
    var ancestors: [VideoGroupWindow]

    /// The lanes from the root down to this picture: the order key of §2.7. Compared on THIS path and
    /// not on a display lane, otherwise opening a group above would change which picture is in front.
    var lanePath: [Int] { ancestors.map(\.lane) + [lane] }

    init(id: UUID, filePath: String, lane: Int, start: Double, duration: Double,
         sourceOffset: Double = 0, speedRatio: Double = 1, isReversed: Bool = false,
         fileDuration: Double = 0, loop: VideoLoopRange? = nil, nominalFPS: Double = 0,
         isMuted: Bool = false, fadeIn: Double = 0, fadeOut: Double = 0,
         fadeInCurve: FadeCurve = .linear, fadeOutCurve: FadeCurve = .linear,
         ancestors: [VideoGroupWindow] = []) {
        self.id = id; self.filePath = filePath; self.lane = lane; self.start = start
        self.duration = duration; self.sourceOffset = sourceOffset; self.speedRatio = speedRatio
        self.isReversed = isReversed; self.fileDuration = fileDuration; self.loop = loop
        self.nominalFPS = nominalFPS; self.isMuted = isMuted; self.ancestors = ancestors
        self.fadeIn = fadeIn; self.fadeOut = fadeOut
        self.fadeInCurve = fadeInCurve; self.fadeOutCurve = fadeOutCurve
    }
}

/// Only the picture objects of the document, so that it stays light at 60 Hz. Rebuilt when `items`
/// changes (@see `EditViewModel.videoObjectIndex`).
nonisolated struct VideoObjectIndex: Equatable, Sendable {
    var entries: [VideoPictureEntry] = []
    var isEmpty: Bool { entries.isEmpty }

    /// The index as it would be with the fades of object `id` (a picture, or a group above pictures)
    /// replaced: what the preview shows WHILE a fade is being dragged, before the gesture commits it to
    /// the model. A nil length / curve leaves that side as it is. The fade is bounded by the object's own
    /// duration, as the engine's preview is (a fade longer than its window would open part-way down its
    /// curve). An infinite group has no fade and is left alone.
    func previewing(id: UUID, fadeIn: Double? = nil, fadeOut: Double? = nil,
                    fadeInCurve: FadeCurve? = nil, fadeOutCurve: FadeCurve? = nil) -> VideoObjectIndex {
        previewing(fades: [id: VideoFadePatch(fadeIn: fadeIn, fadeOut: fadeOut,
                                              fadeInCurve: fadeInCurve, fadeOutCurve: fadeOutCurve)])
    }

    /// The same for SEVERAL objects at once, in ONE pass: a fade dragged over a selection of pictures
    /// must show every one of them. (Applied one object at a time through a call per object, each call
    /// started again from the model's index and the last one erased the others.)
    func previewing(fades: [UUID: VideoFadePatch]) -> VideoObjectIndex {
        guard !fades.isEmpty else { return self }
        var out = self
        for i in out.entries.indices {
            if let f = fades[out.entries[i].id] {
                let d = max(0, out.entries[i].duration)
                if let fadeIn = f.fadeIn { out.entries[i].fadeIn = min(max(0, fadeIn), d) }
                if let fadeOut = f.fadeOut { out.entries[i].fadeOut = min(max(0, fadeOut), d) }
                if let c = f.fadeInCurve { out.entries[i].fadeInCurve = c }
                if let c = f.fadeOutCurve { out.entries[i].fadeOutCurve = c }
            }
            for j in out.entries[i].ancestors.indices {
                guard let gid = out.entries[i].ancestors[j].id, let f = fades[gid],
                      !out.entries[i].ancestors[j].isInfinite else { continue }
                let d = max(0, out.entries[i].ancestors[j].duration)
                if let fadeIn = f.fadeIn { out.entries[i].ancestors[j].fadeIn = min(max(0, fadeIn), d) }
                if let fadeOut = f.fadeOut { out.entries[i].ancestors[j].fadeOut = min(max(0, fadeOut), d) }
                if let c = f.fadeInCurve { out.entries[i].ancestors[j].fadeInCurve = c }
                if let c = f.fadeOutCurve { out.entries[i].ancestors[j].fadeOutCurve = c }
            }
        }
        return out
    }
}

/// What a fade drag changes of ONE object, per side: a nil field leaves that side as it is.
nonisolated struct VideoFadePatch: Equatable, Sendable {
    var fadeIn: Double? = nil
    var fadeOut: Double? = nil
    var fadeInCurve: FadeCurve? = nil
    var fadeOutCurve: FadeCurve? = nil
}

/// What the display draws for ONE picture.
nonisolated struct VideoLayer: Equatable, Sendable {
    var objectID: UUID
    var filePath: String
    /// The instant of the FILE (seconds on the movie's timeline) to show.
    var sourceTime: Double
    /// The rate the file advances at while the timeline plays (the object's speed).
    var rate: Double
    var nominalFPS: Double
    /// The product of the fades from the root to the picture (@see `Presence`); 1 without any.
    var opacity: Double
    /// The file is read backwards (the object is reversed): the player cannot run it, so the display
    /// seeks to every instant instead of following a rate.
    var isReversed: Bool = false
    /// The image effects to apply, in order: the picture's own, then each group's from the direct
    /// parent up to the root. Disabled ones included (the composer skips them).
    var effects: [VideoEffect] = []
    /// The timeline instant: what an animated effect (the glitch) is driven by, so that a frozen
    /// frame still moves and a stopped transport shows a still picture.
    var time: Double = 0
}

nonisolated enum VideoResolver {

    /// Never more than this many pictures are decoded and composed (§2.7). The FRONT-most win.
    static let maxLayers = 2

    /// A group whose loop slice is shorter than this is not a loop (the same floor as
    /// `GroupWaveformView.expand`).
    static let minimumLoopLength = 0.02

    // MARK: Q6 / Q7 — the one place

    /// Where a mute (Q7) and a fade (Q6) act on a picture. `nil` hides the picture; the number is a
    /// factor (an OPACITY) multiplied along the way down. The curve is the sound's: the fade's gain IS
    /// the opacity (`WaveformShaping.fadeEnvelope`, `FadeCurve`), so what is drawn, what is heard and
    /// what is seen come from one definition.
    enum Presence {
        /// `time` is the timeline time as seen BY the group (before its own fold, the way the plan's
        /// pseudo-code orders it): a looping group does not replay its fade-in at every turn. An
        /// infinite group has no window, hence no fade.
        static func group(_ g: VideoGroupWindow, at time: Double) -> Double? {
            guard !g.isMuted else { return nil }
            guard !g.isInfinite else { return 1 }
            return WaveformShaping.fadeEnvelope(localTime: time - g.start, duration: g.duration,
                                                fadeIn: g.fadeIn, fadeOut: g.fadeOut,
                                                curveIn: g.fadeInCurve, curveOut: g.fadeOutCurve)
        }
        /// `localTime` is the time inside the picture's window (0 = its start), before its own loop
        /// fold and whatever its direction: a reversed picture still fades in at the entry of its window.
        static func picture(_ p: VideoPictureEntry, at localTime: Double) -> Double? {
            guard !p.isMuted else { return nil }
            return WaveformShaping.fadeEnvelope(localTime: localTime, duration: p.duration,
                                                fadeIn: p.fadeIn, fadeOut: p.fadeOut,
                                                curveIn: p.fadeInCurve, curveOut: p.fadeOutCurve)
        }
    }

    /// Below this opacity (1/255: the least step of an 8-bit alpha) a picture is not drawn, and does
    /// not count among the `maxLayers` — otherwise a picture beginning its fade-in would hide a visible one.
    static let invisibleOpacity = 1.0 / 255.0

    // MARK: The fold of a looping group

    /// The group's folded time: `t` is inside its window, the result lies in `[IN, OUT[` (absolute).
    /// Mirrors `GroupWaveformView.expand` and the engine (@see the header); nil range → unchanged.
    static func foldGroup(_ t: Double, group g: VideoGroupWindow) -> Double {
        guard let r = g.loop, r.length > minimumLoopLength else { return t }
        let inAbs = g.start + r.start
        let origin = min(g.start, inAbs)
        return inAbs + max(0, t - origin).truncatingRemainder(dividingBy: r.length)
    }

    /// The picture's own loop: the local time `u` (0 = its start) read at `IN + (u mod period)`.
    /// Mirrors `WaveformDrawing.LoopFold`.
    static func foldPicture(localTime u: Double, loop: VideoLoopRange?, isReversed: Bool) -> Double {
        guard !isReversed, let r = loop, r.length > 0.0001 else { return u }
        return r.start + max(0, u).truncatingRemainder(dividingBy: r.length)
    }

    // MARK: One picture

    /// The layer a picture shows at `t`, or nil if it shows nothing.
    static func layer(of p: VideoPictureEntry, at t: Double) -> VideoLayer? {
        var T = t
        var opacity = 1.0
        // Each group's effects with its curves read at ITS instant (its local time, before its own fold —
        // an object's automation is laid over its window, as the band draws it).
        var groupEffects: [[VideoEffect]] = []
        for g in p.ancestors {
            guard let o = Presence.group(g, at: T) else { return nil }
            if !g.isInfinite {
                guard T >= g.start, T < g.start + g.duration else { return nil }
            }
            opacity *= o
            // An infinite bus's band starts at the timeline's zero, whatever its stored start says.
            groupEffects.append(VideoEffectCurve.resolving(g.effects, g.effectCurves,
                                                           at: g.isInfinite ? T : T - g.start))
            if !g.isInfinite { T = foldGroup(T, group: g) }
        }
        guard T >= p.start, T < p.start + p.duration else { return nil }
        guard let o = Presence.picture(p, at: T - p.start) else { return nil }
        opacity *= o
        let folded = foldPicture(localTime: T - p.start, loop: p.loop, isReversed: p.isReversed)
        let s = WaveformShaping.sourceTime(localTime: folded, sourceOffset: p.sourceOffset,
                                           duration: p.duration, speedRatio: p.speedRatio,
                                           isReversed: p.isReversed)
        // Past the end of the file there is no picture (a sound would be silent): never the last
        // frame frozen.
        guard s >= 0, p.fileDuration <= 0 || s < p.fileDuration else { return nil }
        return VideoLayer(objectID: p.id, filePath: p.filePath, sourceTime: s,
                          rate: p.speedRatio, nominalFPS: p.nominalFPS, opacity: opacity,
                          isReversed: p.isReversed,
                          effects: VideoEffectCurve.resolving(p.effects, p.effectCurves, at: T - p.start)
                                   + groupEffects.reversed().flatMap { $0 },
                          time: t)
    }

    // MARK: The answer

    /// The pictures visible at `t`, BOTTOM first (the order they are composed in), at most
    /// `maxLayers`. The front-most is the one on the HIGHEST lane — the smallest lane number, the
    /// path compared from the root down (§2.7). On an EQUAL path — which is what two pictures of one
    /// crossfade are, and two groups of one crossfade as well, their pictures sharing the lane path —
    /// the one that STARTS LATER is in front: the incoming one, as a montage has it. The start is the
    /// picture's own, absolute (a child's start is already in the timeline's time). With the fades of
    /// a linear crossfade the choice does not show (the opacities add to one); it shows when a curve
    /// is bent and the sum is no longer one. Last, the index order, so that the answer stays a function
    /// of the document and never of an unstable sort.
    static func layers(at t: Double, in index: VideoObjectIndex) -> [VideoLayer] {
        var visible: [(entry: VideoPictureEntry, layer: VideoLayer, order: Int)] = []
        for (i, e) in index.entries.enumerated() {
            if let l = layer(of: e, at: t), l.opacity > invisibleOpacity { visible.append((e, l, i)) }
        }
        guard !visible.isEmpty else { return [] }
        // Front first: lane path ascending; a prefix before its extension; the later start (the
        // incoming picture of a crossfade); then the index order.
        visible.sort { a, b in
            let pa = a.entry.lanePath, pb = b.entry.lanePath
            for (x, y) in zip(pa, pb) where x != y { return x < y }
            if pa.count != pb.count { return pa.count < pb.count }
            if abs(a.entry.start - b.entry.start) > 1e-9 { return a.entry.start > b.entry.start }
            return a.order < b.order
        }
        return perceptual(visible.prefix(maxLayers).reversed().map(\.layer))
    }

    // MARK: Perceived brightness ≈ perceived loudness

    /// The exponent that turns a sound's gain into the opacity that LOOKS as faded as the sound SOUNDS.
    /// Loudness grows as amplitude^0.6 (Stevens; −10 dB ≈ half as loud), while the picture is mixed in
    /// encoded values, where opacity reads close to linearly. With the gain itself as opacity a linear
    /// fade-out at half-way was half dark for a sound still at −6 dB: the picture seemed to leave first.
    static let perceptualExponent = 0.6

    /// The layers' opacities brought from GAIN to PERCEIVED brightness (user decision 2026-12-10,
    /// option 1). Bottom first, as `layers(at:)` returns them.
    /// - one picture: o → o^0.6;
    /// - a crossfade (two that add up to 1 or less, composed by addition): the TOTAL s goes to s^0.6,
    ///   the share of each kept — a straight crossfade (s = 1) is unchanged, a dip towards black is not;
    /// - two composed one over the other (sum above 1): each on its own, o → o^0.6.
    static func perceptual(_ layers: [VideoLayer]) -> [VideoLayer] {
        let k = perceptualExponent
        var out = layers
        let sum = layers.reduce(0) { $0 + $1.opacity }
        if layers.count == 2, sum <= 1 + 1e-9, sum > 0 {
            let f = pow(sum, k) / sum
            for i in out.indices { out[i].opacity = min(1, out[i].opacity * f) }
        } else {
            for i in out.indices { out[i].opacity = pow(max(0, min(1, out[i].opacity)), k) }
        }
        return out
    }
}

// MARK: - Image effects (the synoptic's Image mode)
//
// Carried by a picture object and by any group (`SoundObject.videoEffects`), applied by `VideoComposer`
// (@see VideoEffectsRender). The chain has the SOUND's shape, on purpose: a series whose entries are
// effects or PARALLEL BLOCKS (`rack`, the image's `PluginRack`: branches, a gain and a mute per branch), so
// the synoptic draws it, and the hand edits it, exactly as a plugin chain (@see VideoEffectChain). Pure
// data, here so that the resolver and its tests need no model file.

nonisolated struct VideoEffect: Codable, Equatable, Hashable, Sendable, Identifiable {
    nonisolated enum Kind: String, Codable, CaseIterable, Sendable {
        case glitch, blur, color, pixelate, threshold, mirror, grain, curves, lut, vignette

        /// The localisation key of its name.
        var labelKey: String { "video.fx.\(rawValue)" }

        /// The parameters, in display order. Every value is stored by `key` (0…1); a missing key reads its
        /// default.
        var params: [VideoEffectParam] {
            func p(_ key: String, _ value: Double) -> VideoEffectParam {
                VideoEffectParam(key: key, labelKey: "video.fx.\(rawValue).\(key)", defaultValue: value)
            }
            switch self {
            case .glitch:    return [p("amount", 0.5), p("rgbSplit", 0.4), p("slices", 0.5),
                                     p("scanlines", 0.3), p("rate", 0.4)]
            case .blur:      return [p("amount", 0.3)]
            case .color:     return [p("exposure", 0.5), p("saturation", 0.5), p("hue", 0)]
            case .pixelate:  return [p("amount", 0.3)]
            case .threshold: return [p("amount", 1), p("level", 0.5), p("invert", 0)]
            case .mirror:    return [p("amount", 1), p("segments", 0), p("angle", 0)]
            case .grain:     return [p("amount", 0.4), p("size", 0.3)]
            // The points and the table are settings of their own (@see VideoEffect.curves / .lut): the knob
            // is the mix with the dry picture, automated like any other.
            case .curves:    return [p("amount", 1)]
            case .lut:       return [p("amount", 1)]
            // `light` is centred where it does nothing: below, the corners go black; above, white.
            case .vignette:  return [p("light", 0.2), p("size", 0.4), p("softness", 0.5), p("blur", 0)]
            }
        }

        /// Redrawn at every step of time even on a still picture (its draw depends on the instant).
        var isAnimated: Bool { self == .glitch || self == .grain }
    }

    var id: UUID = UUID()
    var kind: Kind
    var isEnabled: Bool = true
    var values: [String: Double] = [:]
    /// Non-nil ⇒ this entry is NOT an effect but a PARALLEL BLOCK, as `ObjectPlugin.rack` is for a sound:
    /// its `kind` and `values` mean nothing, only its branches do (@see rackCarrier).
    var rack: VideoEffectRack? = nil
    /// The « Curves » effect's points (format 49). nil = the straight lines.
    var curves: VideoCurveSet? = nil
    /// The « LUT » effect's table (format 49). nil = none chosen yet.
    var lut: VideoLUTRef? = nil

    init(id: UUID = UUID(), kind: Kind, isEnabled: Bool = true, values: [String: Double] = [:],
         rack: VideoEffectRack? = nil, curves: VideoCurveSet? = nil, lut: VideoLUTRef? = nil) {
        self.id = id; self.kind = kind; self.isEnabled = isEnabled; self.values = values; self.rack = rack
        self.curves = curves; self.lut = lut
    }

    /// A new effect of `kind`, with what it needs to draw something from the start: a LUT opens on the first
    /// built-in look (an empty LUT card would do nothing and say nothing), curves on the straight lines.
    static func fresh(_ kind: Kind) -> VideoEffect {
        VideoEffect(kind: kind, lut: kind == .lut ? .look(VideoLUTLook.allCases[0]) : nil)
    }

    func value(_ key: String) -> Double {
        if let v = values[key] { return v }
        return kind.params.first { $0.key == key }?.defaultValue ?? 0
    }

    /// A parallel block rather than an effect.
    var isContainer: Bool { rack != nil }

    /// The entry carrying a parallel block (neutral fields, only `rack` counts) — `rackCarrier` of the sound.
    static func rackCarrier(voices: [[VideoEffect]]) -> VideoEffect {
        VideoEffect(kind: .glitch, rack: VideoEffectRack(voices: voices,
                                                         wetDb: Array(repeating: 0, count: voices.count)))
    }

    /// The same entry with `transform` applied to each of its branches (a block); itself otherwise.
    func mappingChildSeries(_ transform: ([VideoEffect]) -> [VideoEffect]) -> VideoEffect {
        guard var r = rack else { return self }
        r.voices = r.voices.map(transform)
        var e = self
        e.rack = r
        return e
    }

    /// Every EFFECT of a chain, depth first (the blocks themselves left out).
    static func leaves(_ chain: [VideoEffect]) -> [VideoEffect] {
        chain.flatMap { e in e.rack.map { $0.voices.flatMap(leaves) } ?? [e] }
    }

    /// The effect changes the picture: on, and its settings away from the point where it does nothing.
    var isActive: Bool {
        guard isEnabled, rack == nil else { return false }
        switch kind {
        case .color:
            let hue = value("hue")
            return abs(value("exposure") - 0.5) > 0.001 || abs(value("saturation") - 0.5) > 0.001
                || (hue > 0.001 && hue < 0.999)
        case .curves:
            return value("amount") > 0.001 && !(curves ?? .identity).isIdentity
        case .lut:
            return value("amount") > 0.001 && !(lut?.isEmpty ?? true)
        case .vignette:
            return value("size") > 0.001 && (abs(value("light") - 0.5) > 0.001 || value("blur") > 0.001)
        default:
            return value("amount") > 0.001
        }
    }
}

/// A parallel block of image effects — the image's `PluginRack`: N series side by side, each fed the same
/// picture, their results mixed back (@see VideoEffectsRender.mix). Same fields, same defaults.
nonisolated struct VideoEffectRack: Codable, Equatable, Hashable, Sendable {
    var voices: [[VideoEffect]]
    /// The weight of each branch in dB (0 = unity). nil or short ⇒ 0 dB.
    var wetDb: [Float]? = nil
    /// The mute of each branch. nil or short ⇒ not muted.
    var voiceMutes: [Bool]? = nil
}

/// One knob of an effect: a 0…1 value (the effect maps it to its own range).
nonisolated struct VideoEffectParam: Equatable, Sendable {
    var key: String
    /// The localisation key of its label.
    var labelKey: String
    var defaultValue: Double
}

/// One automated parameter of an image effect — the model's `AutomationLane` of `.videoEffect`, its points
/// sorted, in the owner's time (0 = the object's start). The picture is drawn in Swift: the curve is read
/// HERE, by the same math the band draws with (@see AutomationCurveMath), never by the engine.
nonisolated struct VideoEffectCurve: Equatable, Hashable, Sendable {
    var effectID: UUID
    var key: String
    var points: [AutomationPoint]

    /// The chain with every automated value read at local time `u` (a curve with no point changes nothing).
    static func resolving(_ chain: [VideoEffect], _ curves: [VideoEffectCurve], at u: Double) -> [VideoEffect] {
        guard !curves.isEmpty else { return chain }
        var byEffect: [UUID: [VideoEffectCurve]] = [:]
        for c in curves where !c.points.isEmpty { byEffect[c.effectID, default: []].append(c) }
        guard !byEffect.isEmpty else { return chain }
        func walk(_ s: [VideoEffect]) -> [VideoEffect] {
            s.map { e in
                var n = e
                if var r = n.rack { r.voices = r.voices.map(walk); n.rack = r; return n }
                for c in byEffect[e.id] ?? [] {
                    let def = Float(e.value(c.key))
                    n.values[c.key] = Double(min(max(AutomationCurveMath.value(at: u, in: c.points, default: def), 0), 1))
                }
                return n
            }
        }
        return walk(chain)
    }
}

