import CoreGraphics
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
//       — written the same way in
//       `GroupWaveformView.expand` (`origin = min(0, r.start)`), so the picture, the drawn composite
//       and the sound are one definition seen three times.
//   then the picture's own window [start, start + duration[ — negative starts included: `t − start`
//   stays valid, there is no clamp at zero here (a picture may begin before 0, @see the negative
//   start convention) — then its own loop, then speed / offset (`WaveformShaping.sourceTime`).
//
// Fades (Q6): the fades of the picture and of every group above it multiply into its OPACITY, by the
// sound's own curve. A group's fade runs over the group's window at the time the group sees (before
// its loop fold: no new fade-in at each turn), the picture's over its own window before its own loop
// fold. Nothing below 1/255 is drawn.
//
// Silence (Q7): a picture is HIDDEN exactly when a sound at its place would be reduced to silence —
// its own mute, its stem's mute, a solo elsewhere — or when a group above it would be. The resolver
// reads none of those rules: the index builder has already folded them into `isMuted` (@see
// `VideoObjectIndex.init(items:audibility:)`), and `VideoResolver.Presence` is the one place that acts
// on it. Fades (Q6) act at the same place.
//
// Every picture showing at the instant is answered, however many (S-VID-03): what an opaque one hides
// altogether is left out where the frames are read, which is where a file's size is known (@see VideoCover).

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
    /// opacity of every picture below it, as the engine multiplies the sound. An infinite group has
    /// no window, hence no fade.
    var fadeIn: Double = 0
    var fadeOut: Double = 0
    var fadeInCurve: FadeCurve = .linear
    var fadeOutCurve: FadeCurve = .linear
    /// The group's image effects (its synoptic in Image mode), applied to every picture inside it.
    var effects: [VideoEffect] = []
    /// The automation curves of those effects' parameters, in the group's own time (@see VideoEffectCurve).
    var effectCurves: [VideoEffectCurve] = []
    /// Its own tempo, when it has one: what its effects and all it contains count their beats in (S-TMP-07).
    var clock: TempoFrame? = nil
    /// The group holds a picture, at any depth.
    var holdsPicture = false
    /// A shader card at work in the chain makes ONE image of the group: its content is laid together, then the
    /// whole chain is applied once (@see VideoPictureEntry.isStage). So does a Transform, of a group that shows
    /// something: it moves the group, not each of its pictures about its own centre. Otherwise each picture
    /// gets the chain.
    var isStage: Bool {
        !effects.isEmpty && (!VideoShader.cards(effects).isEmpty
            || holdsPicture && VideoEffect.leaves(effects).contains { $0.kind == .transform && $0.isActive })
    }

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
    /// Not a picture but a group that is ONE image (@see VideoGroupWindow.isStage), whatever it holds, nothing
    /// included. Its own window is then the LAST of `ancestors`, and the fields of a file mean nothing: a
    /// preview that replaces a window reaches it like any other.
    var isStage = false

    /// The entry of the group whose windows, its own included, are `path`.
    static func stage(_ id: UUID, path: [VideoGroupWindow]) -> VideoPictureEntry {
        var e = VideoPictureEntry(id: id, filePath: "", lane: path.last?.lane ?? 0, start: 0, duration: 0, ancestors: path)
        e.isStage = true
        return e
    }

    /// How many of the ancestors lie outside the image this entry is laid in: up to the closest group above
    /// that is one, itself included. What they do to the picture is done to that image.
    var scopeDepth: Int {
        let above = isStage ? ancestors.dropLast() : ancestors[...]
        return (above.lastIndex { $0.isStage }).map { $0 + 1 } ?? 0
    }
    /// The group this entry is laid in; nil = the screen.
    var scope: UUID? { let k = scopeDepth; return k == 0 ? nil : ancestors[k - 1].id }

    /// The lanes from the root down to this picture: the order key of §2.7. Compared on THIS path and
    /// not on a display lane, otherwise opening a group above would change which picture is in front.
    var lanePath: [Int] { ancestors.map(\.lane) + (isStage ? [] : [lane]) }
    /// Where it begins, for two entries of one lane.
    var opening: Double { isStage ? ancestors.last?.start ?? 0 : start }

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
    /// The project's tempo map: what a datamosh cleaned « on the beat » or « on the bar » reads, and a shader code's
    /// `bpm`, where no group above has its own (S-TMP-07).
    var clock = TempoFrame(map: TempoMap(bpm: 120))
    /// The size of the exported image: the one a group that is an image is drawn in.
    var frame = VideoObjectIndex.defaultFrame
    /// Without any picture in the project.
    static let defaultFrame = CGSize(width: 1920, height: 1080)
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
    /// For each datamosh of `effects` (by effect id): whose memory it is, and since when (@see VideoMosh).
    /// The shader cards with a memory are there too.
    var mosh: [UUID: VideoMosh.Anchor] = [:]
    /// For each shader card of `effects` (by effect id): its `time`, in seconds since the start of the object
    /// carrying it — of its loop's turn, when it loops.
    var shaderTime: [UUID: Double] = [:]
    /// A shader code's `bpm`, from the map its object follows (@see VideoBeats.bpm).
    var tempo: Double = 120
    /// Non-nil ⇒ not a picture but a GROUP that is one image (@see VideoGroupWindow.isStage): what it shows,
    /// bottom first, laid over nothing in a `frame`; the effects then apply to the whole.
    var children: [VideoLayer]? = nil
    var frame = VideoObjectIndex.defaultFrame
    /// This layer and the one just behind it are the two halves of ONE fade: they are mixed together, then
    /// laid over the rest (@see VideoResolver.mixing).
    var mixesBehind = false

    /// This layer and all it is made of, the content first.
    var all: [VideoLayer] { (children ?? []).flatMap(\.all) + [self] }
    /// The files to read.
    var pictures: [VideoLayer] { children.map { $0.flatMap(\.pictures) } ?? [self] }
    /// The picture whose movement is the layer's: the front-most of a group's.
    var matter: VideoLayer { children?.last?.matter ?? self }
}

nonisolated extension [VideoLayer] {
    var everyLayer: [VideoLayer] { flatMap(\.all) }
    var pictures: [VideoLayer] { flatMap(\.pictures) }
}

// MARK: - What an opaque picture hides (S-VID-03: a picture hidden altogether is not computed)

nonisolated enum VideoCover {

    /// What a file says of itself once opened: the size it is shown at, and whether it can hold transparency.
    struct Source: Equatable, Sendable {
        var size: CGSize
        var isOpaque: Bool
    }

    /// The effects that leave every pixel opaque, and where it is.
    private static let harmless: Set<VideoEffect.Kind> = [.color, .curves, .lut, .grain]

    /// `layer` alone fills a `canvas`, with no transparency left.
    static func fills(_ layer: VideoLayer, _ source: Source?, canvas: CGSize) -> Bool {
        guard layer.children == nil, layer.opacity >= 0.999, let source, source.isOpaque,
              source.size.width > 0, source.size.height > 0, canvas.width > 0, canvas.height > 0,
              VideoEffect.leaves(layer.effects).allSatisfy({ !$0.isActive || harmless.contains($0.kind) }),
              !layer.effects.contains(where: \.isContainer) else { return false }
        let k = min(canvas.width / source.size.width, canvas.height / source.size.height)
        return source.size.width * k >= canvas.width - 1 && source.size.height * k >= canvas.height - 1
    }

    /// `layers` (bottom first) without what lies behind an opaque picture filling the canvas, at every depth.
    /// A layer with a memory stays: it must have seen what goes by when it shows again.
    static func seen(_ layers: [VideoLayer], canvas: CGSize, source: (VideoLayer) -> Source?) -> [VideoLayer] {
        var out: [VideoLayer] = []
        var isHidden = false
        for var l in layers.reversed() {
            if isHidden, l.all.allSatisfy(\.mosh.isEmpty) { continue }
            if let children = l.children { l.children = seen(children, canvas: l.frame, source: source) }
            out.append(l)
            if !isHidden { isHidden = fills(l, source(l), canvas: canvas) }
        }
        return out.reversed()
    }
}

// MARK: - The datamosh's memory in time
//
// Every other image effect draws an instant alone; a datamosh draws from what it showed BEFORE. What it must
// remember is decided here, purely: the memory belongs to the OWNER of the effect (a picture, or a group —
// it then runs from one picture of the group to the next), and it is wiped at its `origin`, the latest
// timeline instant at which the clean picture comes back. Same document, same instant → same origin, which
// is what lets the preview, a still and the export rebuild the same history.

nonisolated enum VideoMosh {

    /// When the clean picture comes back by itself.
    nonisolated enum Reset: String, Codable, CaseIterable, Sendable {
        case never, cut, beat, bar, bars4
        var labelKey: String { "video.fx.datamosh.reset.\(rawValue)" }
        /// The crotchet of the last return at or before `q`; nil when the musical grid plays no part.
        func line(before q: Double, in map: TempoMap) -> Double? {
            let near = q + 1e-6, n = map.barIndex(atBeat: near)
            switch self {
            case .never, .cut: return nil
            case .beat:
                let bar = map.bar(n).start, beat = map.signature(atBeat: near).beatLength
                return bar + ((near - bar) / beat).rounded(.down) * beat
            case .bar:         return map.bar(n).start
            case .bars4:       return map.bar(Int((Double(n) / 4).rounded(.down)) * 4).start
            }
        }
    }

    nonisolated struct Anchor: Equatable, Hashable, Sendable {
        /// The object carrying the effect.
        var owner: UUID
        /// The timeline instant of the last return to the clean picture (rounded to the microsecond: it is
        /// compared from one instant to the next).
        var origin: Double
    }

    /// The steps per second of a memory: one per frame of the source, never more than 30 or so (a 50 or
    /// 60 fps file moves by one step every other frame).
    static func rate(_ fps: Double) -> Double {
        guard fps > 1, fps.isFinite else { return 30 }
        var r = fps
        while r > 30.5 { r /= 2 }
        return r
    }

    /// The step an instant falls in, on a grid laid from the timeline's zero.
    static func step(_ t: Double, rate: Double) -> Int { Int((t * rate + 1e-4).rounded(.down)) }

    /// `start` = where the owner's memory begins, `cut` = where the picture shown came in.
    static func origin(_ reset: Reset, at t: Double, start: Double, cut: Double, beats: VideoBeats) -> Double {
        var o = start
        if reset == .cut { o = max(o, cut) }
        if let q = reset.line(before: beats.frame.beat(at: beats.time), in: beats.frame.map) {
            o = max(o, beats.turn, t - (beats.time - beats.frame.time(at: q)))
        }
        return (min(o, t) * 1e6).rounded() / 1e6
    }

    static func has(_ chain: [VideoEffect]) -> Bool {
        chain.contains { e in e.rack.map { $0.voices.contains(where: has) } ?? (e.kind == .datamosh && e.isEnabled) || VideoShader.hasMemory(e) }
    }
}

nonisolated extension VideoObjectIndex {
    /// Something in the document asks for a memory.
    var hasMosh: Bool {
        entries.contains { VideoMosh.has($0.effects) || $0.ancestors.contains { VideoMosh.has($0.effects) } }
    }

    /// A shader card draws somewhere: it needs a place to keep its state, memory or not.
    var hasShader: Bool {
        entries.contains { e in
            !VideoShader.cards(e.effects).isEmpty || e.ancestors.contains { !VideoShader.cards($0.effects).isEmpty }
        }
    }

    /// The earliest instant from which a memory still counts at `t`, whether or not a picture shows there: a
    /// group's datamosh remembers across the holes between its pictures. nil = nothing to remember.
    func moshStart(at t: Double) -> Double? {
        var out: Double? = nil
        for e in entries where VideoMosh.has(e.effects) || e.ancestors.contains(where: { VideoMosh.has($0.effects) }) {
            for a in moshAnchors(of: e, at: t).values {
                out = min(out ?? a.origin, a.origin)
            }
        }
        return out
    }

    /// The anchors of an entry's memories. For a group that is one image, a picture coming in inside it is a
    /// cut, as it is for a group whose pictures each get the chain.
    func moshAnchors(of e: VideoPictureEntry, at t: Double) -> [UUID: VideoMosh.Anchor] {
        var cut = -Double.infinity
        if e.isStage, e.ancestors.last.map({ VideoEffect.leaves($0.effects).contains { $0.kind == .datamosh } }) ?? false {
            for p in entries where !p.isStage && p.ancestors.contains(where: { $0.id == e.id }) {
                if let c = VideoResolver.arrival(of: p, at: t) { cut = max(cut, c) }
            }
        }
        return VideoResolver.moshAnchors(of: e, at: t, clock: clock, contentCut: cut)
    }
}

/// A place in the beats an object follows (S-TMP-03, S-TMP-05): the project's, or those of the nearest group above that has
/// its own. The loops a group sits in, and its own, bring its position back; those of a group with no tempo of its own do not.
nonisolated struct VideoBeats {
    var frame: TempoFrame
    /// The instant in the frame's own time.
    var time: Double
    /// The timeline instant of the last time that position jumped back.
    var turn = -Double.infinity

    /// `T`: the time as `g` sees it, `t`: the timeline's.
    mutating func enter(_ g: VideoGroupWindow, at T: Double, seen t: Double) {
        guard let own = g.clock else { return }
        frame = own; time = T; turn = -.infinity
        if !g.isInfinite, let r = g.loop, r.length > VideoResolver.minimumLoopLength {
            time = VideoResolver.foldGroup(T, group: g)
            turn = t - (time - (g.start + r.start))
        }
    }

    /// The tempo a code reads, `elapsed` seconds into its own time: the one that makes `time × bpm / 60` the beats gone by, so
    /// that a list still changes ON the beat after a ramp or a jump. Where the tempo does not vary, the tempo.
    func bpm(since elapsed: Double) -> Double {
        if let one = frame.map.constantBPM { return one }
        return elapsed > 1e-3 ? frame.beats(from: time - elapsed, to: time) * 60 / elapsed : frame.bpm(at: time)
    }
}

nonisolated enum VideoResolver {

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

    /// Below this opacity (1/255: the least step of an 8-bit alpha) a picture is not drawn.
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

    /// The picture's own loop: the local time `u` (0 = its start) read at `IN + (u − origin) mod period`, the origin
    /// being the left edge, or IN when it lies before it. The sound's own fold (@see ClipReading), played backwards or
    /// not: a reversed picture reads the folded time back from its entry (@see WaveformShaping.sourceTime).
    static func foldPicture(localTime u: Double, loop: VideoLoopRange?) -> Double {
        guard let r = loop, r.length > 0.0001 else { return u }
        return r.start + max(0, max(0, u) - min(0, r.start)).truncatingRemainder(dividingBy: r.length)
    }

    // MARK: One picture

    /// The layer a picture shows at `t`, or nil if it shows nothing. Every group above it opens and folds the
    /// time; only those inside the image it is laid in give it their fades and their effects.
    static func layer(of p: VideoPictureEntry, at t: Double) -> VideoLayer? {
        var T = t
        var opacity = 1.0
        // Each group's effects with its curves read at ITS instant (its local time, before its own fold —
        // an object's automation is laid over its window, as the band draws it).
        var groupEffects: [[VideoEffect]] = []
        var shaderTime: [UUID: Double] = [:]
        let depth = p.scopeDepth
        for (i, g) in p.ancestors.enumerated() {
            guard let o = Presence.group(g, at: T) else { return nil }
            if !g.isInfinite {
                guard T >= g.start, T < g.start + g.duration else { return nil }
            }
            guard i >= depth else {
                if !g.isInfinite { T = foldGroup(T, group: g) }
                continue
            }
            opacity *= o
            // An infinite bus's band starts at the timeline's zero, whatever its stored start says.
            groupEffects.append(VideoEffectCurve.resolving(g.effects, g.effectCurves,
                                                           at: g.isInfinite ? T : T - g.start))
            if !g.isInfinite { T = foldGroup(T, group: g) }
            for e in VideoShader.cards(g.effects) { shaderTime[e.id] = g.isInfinite ? T : T - g.start }
        }
        if p.isStage {
            return VideoLayer(objectID: p.id, filePath: "", sourceTime: T, rate: 1, nominalFPS: 0, opacity: opacity,
                              effects: groupEffects.reversed().flatMap { $0 }, time: t, shaderTime: shaderTime, children: [])
        }
        guard T >= p.start, T < p.start + p.duration else { return nil }
        guard let o = Presence.picture(p, at: T - p.start) else { return nil }
        opacity *= o
        let folded = foldPicture(localTime: T - p.start, loop: p.loop)
        let s = WaveformShaping.sourceTime(localTime: folded, sourceOffset: p.sourceOffset,
                                           duration: p.duration, speedRatio: p.speedRatio,
                                           isReversed: p.isReversed)
        // Past the end of the file there is no picture (a sound would be silent): never the last
        // frame frozen.
        guard s >= 0, p.fileDuration <= 0 || s < p.fileDuration else { return nil }
        for e in VideoShader.cards(p.effects) {
            // Counted on the MATTER, not on the window: trimming or cutting the picture leaves it as it was.
            let speed = max(1e-6, p.speedRatio)
            shaderTime[e.id] = p.isReversed ? max(0, (p.fileDuration - s) / speed) : s / speed
        }
        return VideoLayer(objectID: p.id, filePath: p.filePath, sourceTime: s,
                          rate: p.speedRatio, nominalFPS: p.nominalFPS, opacity: opacity,
                          isReversed: p.isReversed,
                          effects: VideoEffectCurve.resolving(p.effects, p.effectCurves, at: T - p.start)
                                   + groupEffects.reversed().flatMap { $0 },
                          time: t, shaderTime: shaderTime)
    }

    // MARK: The memories of the datamoshes

    /// The anchor of every datamosh this picture goes through at `t` — its own and its groups'. A group
    /// outside its window stops the walk; the picture's own window is not asked for (a group's memory
    /// outlives each of its pictures).
    static func moshAnchors(of p: VideoPictureEntry, at t: Double, clock: TempoFrame,
                            contentCut: Double = -.infinity) -> [UUID: VideoMosh.Anchor] {
        let depth = p.scopeDepth
        // `floor`: the last instant at which the time seen from here jumped (a window opening, a loop turn).
        var T = t
        var floor = -Double.infinity
        var beats = VideoBeats(frame: clock, time: t)
        var owners: [(id: UUID, start: Double, effects: [VideoEffect], beats: VideoBeats)] = []
        var isOpen = true
        for (i, g) in p.ancestors.enumerated() {
            if !g.isInfinite {
                guard T >= g.start, T < g.start + g.duration else { isOpen = false; break }
                floor = max(floor, t - (T - g.start))
            }
            beats.enter(g, at: T, seen: t)
            // An infinite bus has no start: its memory begins at the timeline's zero.
            if i >= depth, let id = g.id, VideoMosh.has(g.effects) {
                owners.append((id, floor.isFinite ? floor : min(0, t), g.effects, beats))
            }
            if !g.isInfinite, let r = g.loop, r.length > minimumLoopLength {
                T = foldGroup(T, group: g)
                floor = max(floor, t - (T - (g.start + r.start)))
            }
        }
        let shows = p.isStage ? isOpen : T >= p.start && T < p.start + p.duration
        let cut = p.isStage ? max(floor.isFinite ? floor : min(0, t), contentCut) : max(floor, t - (T - p.start))
        if shows, VideoMosh.has(p.effects) { owners.append((p.id, cut, p.effects, beats)) }
        var out: [UUID: VideoMosh.Anchor] = [:]
        for o in owners {
            for e in VideoEffect.leaves(o.effects) where e.kind == .datamosh && e.isEnabled {
                out[e.id] = VideoMosh.Anchor(owner: o.id, origin: VideoMosh.origin(
                    e.moshReset ?? .never, at: t, start: o.start, cut: shows ? cut : o.start, beats: o.beats))
            }
        }
        // A shader card remembers one picture, from the moment it comes in (its loop's turn included).
        if shows {
            let folded = foldPicture(localTime: T - p.start, loop: p.loop)
            let turn = p.loop.map { t - (folded - $0.start) } ?? cut
            // A group that is one image remembers from its own opening, whatever comes and goes inside.
            let origin = p.isStage ? (floor.isFinite ? floor : min(0, t)) : max(cut, turn)
            for e in VideoEffect.leaves(p.effects) + p.ancestors[depth...].flatMap({ VideoEffect.leaves($0.effects) })
            where VideoShader.hasMemory(e) {
                out[e.id] = VideoMosh.Anchor(owner: p.id, origin: (min(origin, t) * 1e6).rounded() / 1e6)
            }
        }
        return out
    }

    /// Where `p` stands at `t` in the beats of the map it follows.
    static func beats(of p: VideoPictureEntry, at t: Double, clock: TempoFrame) -> VideoBeats {
        var T = t, out = VideoBeats(frame: clock, time: t)
        for g in p.ancestors {
            out.enter(g, at: T, seen: t)
            if !g.isInfinite { T = foldGroup(T, group: g) }
        }
        return out
    }

    /// When a picture showing at `t` came in; nil when it does not show.
    static func arrival(of p: VideoPictureEntry, at t: Double) -> Double? {
        var T = t
        var floor = -Double.infinity
        for g in p.ancestors where !g.isInfinite {
            guard T >= g.start, T < g.start + g.duration else { return nil }
            floor = max(floor, t - (T - g.start))
            guard let r = g.loop, r.length > minimumLoopLength else { continue }
            T = foldGroup(T, group: g)
            floor = max(floor, t - (T - (g.start + r.start)))
        }
        guard T >= p.start, T < p.start + p.duration else { return nil }
        return max(floor, t - (T - p.start))
    }

    // MARK: The answer

    /// The pictures visible at `t`, BOTTOM first (the order they are composed in). The front-most is the one on the HIGHEST lane — the smallest lane number, the
    /// path compared from the root down (§2.7). On an EQUAL path — which is what two pictures of one
    /// crossfade are, and two groups of one crossfade as well, their pictures sharing the lane path —
    /// the one that STARTS LATER is in front: the incoming one, as a montage has it. The start is the
    /// picture's own, absolute (a child's start is already in the timeline's time). With the fades of
    /// a linear crossfade the choice does not show (the opacities add to one); it shows when a curve
    /// is bent and the sum is no longer one. Last, the index order, so that the answer stays a function
    /// of the document and never of an unstable sort.
    ///
    /// A group that is one image counts for ONE, and holds its own answer, by the same rules.
    static func layers(at t: Double, in index: VideoObjectIndex) -> [VideoLayer] {
        var scopes: [UUID?: [(entry: VideoPictureEntry, layer: VideoLayer, order: Int)]] = [:]
        for (i, e) in index.entries.enumerated() {
            if var l = layer(of: e, at: t), l.opacity > invisibleOpacity {
                if let since = l.shaderTime.values.first { l.tempo = beats(of: e, at: t, clock: index.clock).bpm(since: since) }
                if VideoMosh.has(l.effects) { l.mosh = index.moshAnchors(of: e, at: t) }
                if e.isStage { l.frame = index.frame }
                scopes[e.scope, default: []].append((e, l, i))
            }
        }
        return front(nil, scopes)
    }

    /// What is seen in one image: the screen, or a group's.
    private static func front(_ scope: UUID?,
                              _ scopes: [UUID?: [(entry: VideoPictureEntry, layer: VideoLayer, order: Int)]]) -> [VideoLayer] {
        guard var visible = scopes[scope] else { return [] }
        // Front first: lane path ascending; a prefix before its extension; the later start (the
        // incoming picture of a crossfade); then the index order.
        visible.sort { a, b in
            let pa = a.entry.lanePath, pb = b.entry.lanePath
            for (x, y) in zip(pa, pb) where x != y { return x < y }
            if pa.count != pb.count { return pa.count < pb.count }
            if abs(a.entry.opening - b.entry.opening) > 1e-9 { return a.entry.opening > b.entry.opening }
            return a.order < b.order
        }
        visible.reverse()
        let mixed = mixing(visible.map(\.layer.opacity)) { visible[$0].entry.lanePath == visible[$0 - 1].entry.lanePath }
        return perceptual(visible.enumerated().map { i, v in
            var l = v.layer
            if v.entry.isStage { l.children = front(v.entry.id, scopes) }
            l.mixesBehind = mixed.contains(i)
            return l
        })
    }

    /// Which layers, bottom first, form a fade with the one just behind them. Two partial neighbours do: the two
    /// halves of a crossfade — those of ONE lane before any other, so that a title fading above a crossfade
    /// does not take one of its halves. A layer is in one fade at most.
    static func mixing(_ opacities: [Double], sameLane: (Int) -> Bool) -> Set<Int> {
        var out = Set<Int>(), taken = Set<Int>()
        for wantsLane in [true, false] {
            for i in stride(from: opacities.count - 1, to: 0, by: -1)
            where !taken.contains(i) && !taken.contains(i - 1) && opacities[i] < 1 && opacities[i - 1] < 1
                && (!wantsLane || sameLane(i)) {
                out.insert(i); taken.insert(i); taken.insert(i - 1)
            }
        }
        return out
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
    /// Among more than two, each fade (`mixesBehind`) is counted by itself.
    static func perceptual(_ layers: [VideoLayer]) -> [VideoLayer] {
        let k = perceptualExponent
        var out = layers
        var i = 0
        while i < layers.count {
            let isFade = i + 1 < layers.count && (layers[i + 1].mixesBehind || layers.count == 2)
            let sum = isFade ? layers[i].opacity + layers[i + 1].opacity : 0
            if isFade, sum <= 1 + 1e-9, sum > 0 {
                let f = pow(sum, k) / sum
                for j in i...(i + 1) { out[j].opacity = min(1, out[j].opacity * f) }
            } else {
                for j in i...(isFade ? i + 1 : i) { out[j].opacity = pow(max(0, min(1, out[j].opacity)), k) }
            }
            i += isFade ? 2 : 1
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
        case glitch, blur, color, pixelate, threshold, mirror, grain, curves, lut, vignette, transform, datamosh
        /// A coded effect, whatever its language (@see VideoShader). The documents keep the name of the first one.
        case shader = "hydra"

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
            // Every middle does nothing (@see VideoTransform, which says what they mean).
            case .transform: return VideoTransform.keys.map { p($0, 0.5) }
            // `amount` is what the picture KEEPS (1 = never renewed), `motion` is neutral at its centre.
            case .datamosh:  return [p("amount", 0.7), p("motion", 0.5), p("trail", 0.2), p("blocks", 0.3),
                                     p("noise", 0.15)]
            // Its knobs are declared by its code (@see VideoEffect.params).
            case .shader:     return []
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
    /// The « Datamosh » effect's return to the clean picture (format 55). nil = never.
    var moshReset: VideoMosh.Reset? = nil
    /// A coded effect's code and knobs (format 56), « hydra » in the documents.
    var shader: VideoShader? = nil
    /// The « Transform » effect's padlock (format 57). Non-nil = closed: the height is the width times this.
    var proportions: Double? = nil

    private enum CodingKeys: String, CodingKey {
        case id, kind, isEnabled, values, rack, curves, lut, moshReset, shader = "hydra", proportions
    }

    init(id: UUID = UUID(), kind: Kind, isEnabled: Bool = true, values: [String: Double] = [:],
         rack: VideoEffectRack? = nil, curves: VideoCurveSet? = nil, lut: VideoLUTRef? = nil) {
        self.id = id; self.kind = kind; self.isEnabled = isEnabled; self.values = values; self.rack = rack
        self.curves = curves; self.lut = lut
    }

    /// A new effect of `kind`, with what it needs to draw something from the start: a LUT opens on the first
    /// built-in look (an empty LUT card would do nothing and say nothing), curves on the straight lines.
    static func fresh(_ kind: Kind) -> VideoEffect {
        VideoEffect(kind: kind, lut: kind == .lut ? .look(VideoLUTLook.allCases[0]) : nil)
            .with {
                if kind == .shader { $0.shader = VideoShader.fresh() ?? VideoShader(code: "") }
                if kind == .transform { $0.proportions = 1 }
            }
    }

    private func with(_ change: (inout VideoEffect) -> Void) -> VideoEffect { var e = self; change(&e); return e }

    /// The knobs of THIS effect: those of its kind, or those its shader code declares (their key is then their name).
    var params: [VideoEffectParam] {
        if kind == .transform, proportions != nil {
            // One zoom for both dimensions.
            return kind.params.filter { $0.key != "height" }.map {
                $0.key == "width" ? VideoEffectParam(key: $0.key, labelKey: "video.fx.transform.zoom", defaultValue: $0.defaultValue) : $0
            }
        }
        guard let shader, kind == .shader else { return kind.params }
        return shader.sliders.map { VideoEffectParam(key: $0.name, labelKey: $0.name, defaultValue: $0.normalizedDefault, isNamed: true) }
            // Its language away, the amount still shows if it was ever set.
            + (shader.canMix || shader.reader == nil && (shader.mix != nil || values[VideoShader.mixKey] != nil) ? [VideoEffectParam(key: VideoShader.mixKey, labelKey: "video.fx.shader.mix", defaultValue: 1)] : [])
    }

    func value(_ key: String) -> Double {
        if let v = values[key] { return v }
        if kind == .transform { return 0.5 }
        return params.first { $0.key == key }?.defaultValue ?? 0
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
        // Even where it does nothing: a curve passing there must not change the frame the next effects work in.
        case .transform:
            return true
        case .shader:
            return shader.map { !$0.drawn.isEmpty && $0.reader != nil } ?? false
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
    /// `labelKey` is the name itself (a knob of a shader code), not a key to translate.
    var isNamed = false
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

