// The video resolver (plan-video §4.3): "at timeline time t, which pictures, and which instant of
// its file?" — asserted with no screen, no engine and no model. `Shared/VideoTimeMap.swift `Shared/VideoTransform.swift` is a pure
// function over a small index, which is why it can be compiled and run alone.
//
// What it pins: a group's WINDOW (nested ones included), the LOOP fold of a group (IN negative too,
// the right half of a cut looped group), speed and offset, a negative start, an infinite group, the
// picture's own loop, the front-most-lane order on the PATH of lanes (not on a display lane), the
// cap of two layers applied AFTER the window filtering, and the silence (`isMuted`: the picture's own
// or any ancestor's, at any depth) that hides a picture before it counts in the cap. And the CROSSFADE
// between pictures: two siblings (or two groups) adding up to full opacity, the bent curves leaving
// one, the incoming picture (later start) in front on an equal lane path, an overlay above taking one
// of the two places, a muted half leaving the other alone.
//
// From `tools/`:
//
//     swiftc -parse-as-library \
//         ../objekat/Shared/LoopRetrim.swift ../objekat/Shared/ClipReading.swift ../objekat/Shared/VideoShader.swift ../objekat/Shared/VideoCurves.swift ../objekat/Shared/TempoMap.swift ../objekat/Shared/VideoTimeMap.swift ../objekat/Shared/VideoTransform.swift ../objekat/Shared/WaveformShaping.swift ../objekat/SoundObject/DrawnGain.swift \
//         ../objekat/SoundObject/FadeCurve.swift ../objekat/SoundObject/SpeedWarp.swift \
//         ../objekat/SoundObject/Automation.swift ../objekat/SoundObject/AutomationCurveMath.swift \
//         ../objekat/SoundObject/AutomationCurveShape.swift shim_send_range.swift \
//         test_video_time_map.swift -o /tmp/vtm && /tmp/vtm
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails: [String] = []
var total = 0

func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if ok { print("ok    " + label) }
    else { fails.append(label); print("FAIL  \(label)  \(detail)") }
}

func near(_ a: Double?, _ b: Double, _ eps: Double = 1e-9) -> Bool {
    guard let a else { return false }
    return abs(a - b) < eps
}

func pic(_ n: Int, lane: Int = 0, start: Double = 0, duration: Double = 10, offset: Double = 0,
         speed: Double = 1, fileDuration: Double = 100, loop: VideoLoopRange? = nil,
         muted: Bool = false, fadeIn: Double = 0, fadeOut: Double = 0,
         curveIn: FadeCurve = .linear, curveOut: FadeCurve = .linear, reversed: Bool = false,
         ancestors: [VideoGroupWindow] = []) -> VideoPictureEntry {
    VideoPictureEntry(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))!,
                      filePath: "/v\(n).mov", lane: lane, start: start, duration: duration,
                      sourceOffset: offset, speedRatio: speed, isReversed: reversed, fileDuration: fileDuration,
                      loop: loop, nominalFPS: 30, isMuted: muted, fadeIn: fadeIn, fadeOut: fadeOut,
                      fadeInCurve: curveIn, fadeOutCurve: curveOut, ancestors: ancestors)
}

func ids(_ ls: [VideoLayer]) -> [String] { ls.map { $0.filePath } }

@main
enum VideoTimeMapTest {
  static func main() {

    // MARK: - A picture at the root

    let a = pic(1, start: 5, duration: 10, offset: 2)
    check("before the window: nothing", VideoResolver.layer(of: a, at: 4.999) == nil)
    check("the first instant of the window shows the offset",
          near(VideoResolver.layer(of: a, at: 5)?.sourceTime, 2))
    check("inside: offset + local time", near(VideoResolver.layer(of: a, at: 8)?.sourceTime, 5))
    check("the end is EXCLUDED", VideoResolver.layer(of: a, at: 15) == nil)
    check("opacity is 1 without any fade", VideoResolver.layer(of: a, at: 8)?.opacity == 1)

    // MARK: - Speed, offset in SOURCE seconds

    let fast = pic(2, start: 0, duration: 5, offset: 10, speed: 2)
    check("speed 2: one timeline second reads two source seconds",
          near(VideoResolver.layer(of: fast, at: 3)?.sourceTime, 16))
    check("speed 2: the layer carries the rate", VideoResolver.layer(of: fast, at: 3)?.rate == 2)
    let slow = pic(3, start: 4, duration: 10, offset: 1, speed: 0.5)
    check("speed 0.5", near(VideoResolver.layer(of: slow, at: 8)?.sourceTime, 3))

    // MARK: - Negative start (an object may begin before 0)

    let neg = pic(4, start: -2, duration: 6, offset: 7)
    check("negative start: t = 0 is 2 s into the picture",
          near(VideoResolver.layer(of: neg, at: 0)?.sourceTime, 9))
    check("negative start: still the end exclusive", VideoResolver.layer(of: neg, at: 4) == nil)

    // MARK: - Past the end of the file there is no picture

    let short = pic(5, start: 0, duration: 20, fileDuration: 8)
    check("inside the file", near(VideoResolver.layer(of: short, at: 7.5)?.sourceTime, 7.5))
    check("past the file's end: nothing, never a frozen last frame",
          VideoResolver.layer(of: short, at: 8) == nil)

    // MARK: - A group's window

    let g = VideoGroupWindow(lane: 0, start: 10, duration: 5)
    let inG = pic(6, start: 8, duration: 20, ancestors: [g])
    check("child before the group's window: nothing", VideoResolver.layer(of: inG, at: 9) == nil)
    check("child inside the group's window: shown", VideoResolver.layer(of: inG, at: 12) != nil)
    check("the child overflows the window: cut at the window's end",
          VideoResolver.layer(of: inG, at: 15) == nil)

    // Two nested windows intersect.
    let outer = VideoGroupWindow(lane: 0, start: 0, duration: 20)
    let inner = VideoGroupWindow(lane: 1, start: 5, duration: 20)   // ends at 25, the outer at 20
    let nested = pic(7, start: 0, duration: 100, ancestors: [outer, inner])
    check("nested windows: before the inner one", VideoResolver.layer(of: nested, at: 4) == nil)
    check("nested windows: inside both", VideoResolver.layer(of: nested, at: 10) != nil)
    check("nested windows: past the OUTER one although inside the inner",
          VideoResolver.layer(of: nested, at: 22) == nil)

    // MARK: - A looping group

    // Group at 10, 30 s long, loop [0, 5[: the first 5 s of the group repeat.
    let loopG = VideoGroupWindow(lane: 0, start: 10, duration: 30, loop: VideoLoopRange(start: 0, end: 5))
    let inLoop = pic(8, start: 10, duration: 5, ancestors: [loopG])
    check("looping group: first period unchanged", near(VideoResolver.layer(of: inLoop, at: 12)?.sourceTime, 2))
    check("looping group: second period folds back",
          near(VideoResolver.layer(of: inLoop, at: 17)?.sourceTime, 2))
    check("looping group: the third period", near(VideoResolver.layer(of: inLoop, at: 31)?.sourceTime, 1))
    check("looping group: the window still ends the loop", VideoResolver.layer(of: inLoop, at: 40) == nil)

    // IN positive: the material at IN lands at the start of each period (group at 0, slice [2, 5[).
    let g2 = VideoGroupWindow(lane: 0, start: 0, duration: 30, loop: VideoLoopRange(start: 2, end: 5))
    let p2 = pic(9, start: 0, duration: 30, ancestors: [g2])
    check("IN positive: the left edge plays the part of the IN point",
          near(VideoResolver.layer(of: p2, at: 0)?.sourceTime, 2))
    check("IN positive: t = 1 reads IN + 1", near(VideoResolver.layer(of: p2, at: 1)?.sourceTime, 3))
    check("IN positive: next period starts on IN again", near(VideoResolver.layer(of: p2, at: 3)?.sourceTime, 2))

    // IN NEGATIVE (the right half of a cut looped group): the grid of repeats starts at start + IN,
    // which preserves the phase across the cut. Group at 20, slice [-3, 4[ (7 s).
    let g3 = VideoGroupWindow(lane: 0, start: 20, duration: 30, loop: VideoLoopRange(start: -3, end: 4))
    let p3 = pic(10, start: 0, duration: 100, ancestors: [g3])
    check("IN negative: t = start reads (start + IN) + (start - origin) = start",
          near(VideoResolver.layer(of: p3, at: 20)?.sourceTime, 20))
    check("IN negative: one period after the grid origin comes back to IN",
          near(VideoResolver.layer(of: p3, at: 24)?.sourceTime, 17))
    check("IN negative: the phase carries on", near(VideoResolver.layer(of: p3, at: 26)?.sourceTime, 19))

    // A slice shorter than the floor is not a loop.
    let tiny = VideoGroupWindow(lane: 0, start: 0, duration: 10, loop: VideoLoopRange(start: 0, end: 0.01))
    check("a degenerate slice does not fold",
          near(VideoResolver.layer(of: pic(11, start: 0, duration: 10, ancestors: [tiny]), at: 4)?.sourceTime, 4))

    // A looping group inside a windowed one: the inner folds, the outer cuts.
    let nl = pic(12, start: 0, duration: 100,
                 ancestors: [VideoGroupWindow(lane: 0, start: 0, duration: 12),
                             VideoGroupWindow(lane: 0, start: 0, duration: 100, loop: VideoLoopRange(start: 0, end: 5))])
    check("loop inside a window: folds", near(VideoResolver.layer(of: nl, at: 7)?.sourceTime, 2))
    check("loop inside a window: and the window cuts", VideoResolver.layer(of: nl, at: 12) == nil)

    // MARK: - An infinite group has no window

    let inf = VideoGroupWindow(lane: 0, start: 100, duration: 1, isInfinite: true)
    let pi = pic(13, start: 0, duration: 50, ancestors: [inf])
    check("infinite group: no window, the picture keeps its own extent",
          near(VideoResolver.layer(of: pi, at: 20)?.sourceTime, 20))
    check("infinite group: the picture's own window still applies", VideoResolver.layer(of: pi, at: 50) == nil)

    // MARK: - The picture's own loop

    let ownLoop = pic(14, start: 0, duration: 30, offset: 10, loop: VideoLoopRange(start: 1, end: 4))
    check("own loop: first read at IN", near(VideoResolver.layer(of: ownLoop, at: 0)?.sourceTime, 11))
    check("own loop: folds", near(VideoResolver.layer(of: ownLoop, at: 4)?.sourceTime, 12))
    // Trimmed at the left (IN behind the edge), then played backwards: the laps of the sound that goes with it (@see ClipReading).
    for reversed in [false, true] {
        let start = reversed ? 20 - 30.0 : 10.0                      // entered at 10 s of file, or at 20 backwards
        var looped = pic(15, start: 0, duration: 30, offset: start, loop: VideoLoopRange(start: -1, end: 2))
        looped.isReversed = reversed
        let sound = ClipReading(sourceOffset: start, duration: 30, fileDuration: 100, warp: SpeedWarp(staticRate: 1),
                                isReversed: reversed, loopStart: -1, loopEnd: 2)
        check("own loop trimmed\(reversed ? ", reversed" : ""): the picture reads what the sound does",
              stride(from: 0.05, to: 29, by: 0.31).allSatisfy {
                  near(VideoResolver.layer(of: looped, at: $0)?.sourceTime, sound.source(at: $0))
              })
    }
    let ownLoopFast = pic(15, start: 0, duration: 30, offset: 0, speed: 2, loop: VideoLoopRange(start: 0, end: 3))
    check("own loop at speed 2 folds the LOCAL time, then reads at speed",
          near(VideoResolver.layer(of: ownLoopFast, at: 4)?.sourceTime, 2))

    // MARK: - Silence hides the picture (Q7): the object's own, any ancestor's, at any depth

    let okG = VideoGroupWindow(lane: 0, start: 0, duration: 10)
    let mutedG = VideoGroupWindow(lane: 0, start: 0, duration: 10, isMuted: true)
    check("a picture with nothing muted is shown", VideoResolver.layer(of: pic(16, ancestors: [okG]), at: 5) != nil)
    check("a muted picture shows nothing", VideoResolver.layer(of: pic(16, muted: true), at: 5) == nil)
    check("a muted picture at the root shows nothing, whatever the instant",
          VideoResolver.layer(of: pic(16, start: 0, duration: 10, muted: true), at: 0) == nil)
    check("a picture under a muted parent shows nothing",
          VideoResolver.layer(of: pic(17, ancestors: [mutedG]), at: 5) == nil)
    check("a muted ROOT group hides a picture two levels down",
          VideoResolver.layer(of: pic(18, ancestors: [mutedG, okG]), at: 5) == nil)
    check("a muted MIDDLE group hides it too",
          VideoResolver.layer(of: pic(18, ancestors: [okG, mutedG, okG]), at: 5) == nil)
    let mutedInf = VideoGroupWindow(lane: 0, start: 0, duration: 0, isInfinite: true, isMuted: true)
    check("a muted INFINITE group hides its picture", VideoResolver.layer(of: pic(19, ancestors: [mutedInf]), at: 5) == nil)
    check("the same infinite group, not muted, shows it",
          VideoResolver.layer(of: pic(19, ancestors: [VideoGroupWindow(lane: 0, start: 0, duration: 0, isInfinite: true)]), at: 5) != nil)
    check("a muted picture in a muted group shows nothing",
          VideoResolver.layer(of: pic(16, muted: true, ancestors: [mutedG]), at: 5) == nil)

    // A silenced picture is not a layer; the others all are (S-VID-03).
    let front = pic(50, lane: 0, muted: true)
    let secondP = pic(51, lane: 1)
    let thirdP = pic(52, lane: 2)
    let capped = VideoResolver.layers(at: 5, in: VideoObjectIndex(entries: [front, secondP, thirdP]))
    check("a silenced front picture is left out: the two others are kept",
          ids(capped) == ["/v52.mov", "/v51.mov"], "\(ids(capped))")

    // MARK: - Fades are opacity (Q6): the sound's own curve, the gain IS the opacity

    func op(_ e: VideoPictureEntry, _ t: Double) -> Double? { VideoResolver.layer(of: e, at: t)?.opacity }
    let fin = pic(60, start: 10, duration: 10, fadeIn: 1)
    check("fade-in: 0 at the very start", near(op(fin, 10), 0))
    check("fade-in 1 s linear, half-way: 0.5", near(op(fin, 10.5), 0.5))
    check("fade-in: 1 once over", near(op(fin, 11), 1) && near(op(fin, 15), 1))
    let fout = pic(61, start: 10, duration: 10, fadeOut: 2)
    check("fade-out 2 s linear, 1 s before the end: 0.5", near(op(fout, 19), 0.5))
    check("fade-out: untouched before it begins", near(op(fout, 17.9), 1))
    let convex = FadeCurve(shape: .convex, amount: 1)
    let sCurve = FadeCurve(shape: .sCurve, amount: 1)
    let shaped = pic(62, start: 0, duration: 10, fadeIn: 2, fadeOut: 2, curveIn: convex, curveOut: sCurve)
    check("a convex fade-in is FadeCurve.gain, to the digit", near(op(shaped, 0.5), convex.gain(0.25), 1e-12))
    check("an S fade-out reads the PROGRESS of the edge, as the sound does", near(op(shaped, 9), sCurve.gain(0.5), 1e-12))
    check("the picture's curve equals WaveformShaping.fadeEnvelope (one definition)",
          near(op(shaped, 1.3), WaveformShaping.fadeEnvelope(localTime: 1.3, duration: 10, fadeIn: 2, fadeOut: 2,
                                                              curveIn: convex, curveOut: sCurve), 1e-12))
    let rev = pic(63, start: 0, duration: 10, offset: 0, fileDuration: 100, fadeIn: 2, reversed: true)
    check("a reversed picture still fades in at the entry of its window", near(op(rev, 1), 0.5))
    let loopedPic = pic(64, start: 0, duration: 30, loop: VideoLoopRange(start: 1, end: 4), fadeIn: 2)
    check("an own loop does not replay the fade-in at each turn", near(op(loopedPic, 4.5), 1) && near(op(loopedPic, 7.2), 1))
    let negFade = pic(65, start: -2, duration: 6, fadeIn: 2)
    check("a negative start: the fade runs from the object's own start", near(op(negFade, -1), 0.5) && near(op(negFade, 0), 1))

    // The groups' fades multiply into the opacity, root to object.
    let gHalf = VideoGroupWindow(lane: 0, start: 0, duration: 20, fadeIn: 2)
    let pHalf = pic(66, start: 0, duration: 20, fadeIn: 2, ancestors: [gHalf])
    check("group fade 0.5 x object fade 0.5 = 0.25", near(op(pHalf, 1), 0.25))
    let gOnly = pic(67, start: 0, duration: 20, ancestors: [gHalf])
    check("a group fade alone dims the picture below it", near(op(gOnly, 1), 0.5))
    let gOut = VideoGroupWindow(lane: 0, start: 0, duration: 20, fadeOut: 4)
    check("a group fade-out reads the group's end", near(op(pic(68, start: 0, duration: 20, ancestors: [gOut]), 18), 0.5))
    let gLoop = VideoGroupWindow(lane: 0, start: 0, duration: 30, loop: VideoLoopRange(start: 0, end: 5), fadeIn: 4)
    let pLoop = pic(69, start: 0, duration: 5, ancestors: [gLoop])
    check("a looping group fades in once (first turn)", near(op(pLoop, 2), 0.5))
    check("...and does not replay it at the second turn", near(op(pLoop, 7), 1))
    let gInf = VideoGroupWindow(lane: 0, start: 0, duration: 0, isInfinite: true, fadeIn: 4, fadeOut: 4)
    check("an infinite group has no window: its fades are ignored",
          near(op(pic(70, start: 0, duration: 20, ancestors: [gInf]), 1), 1))
    let gMid = VideoGroupWindow(lane: 0, start: 0, duration: 20, fadeIn: 2)
    let gTop = VideoGroupWindow(lane: 0, start: 0, duration: 20, fadeIn: 4)
    check("nested groups multiply: 0.25 x 0.5 = 0.125",
          near(op(pic(71, start: 0, duration: 20, ancestors: [gTop, gMid]), 1), 0.125))

    // A transparent picture is not drawn.
    let invisibleFront = pic(72, lane: 0, start: 0, duration: 10, fadeIn: 5)
    let vis1 = pic(73, lane: 1, start: 0, duration: 10), vis2 = pic(74, lane: 2, start: 0, duration: 10)
    let atZero = VideoResolver.layers(at: 0, in: VideoObjectIndex(entries: [invisibleFront, vis1, vis2]))
    check("a picture at opacity 0 is left out: the two others are drawn",
          ids(atZero) == ["/v74.mov", "/v73.mov"], "\(ids(atZero))")
    let atTick = VideoResolver.layers(at: 0.5 / 255 * 5, in: VideoObjectIndex(entries: [invisibleFront, vis1, vis2]))
    check("below 1/255 still counts as invisible", ids(atTick) == ["/v74.mov", "/v73.mov"], "\(ids(atTick))")
    let atOne = VideoResolver.layers(at: 1, in: VideoObjectIndex(entries: [invisibleFront, vis1, vis2]))
    check("once visible it takes its place in front, over the two others",
          ids(atOne) == ["/v74.mov", "/v73.mov", "/v72.mov"], "\(ids(atOne))")

    // A crossfade: two pictures of one lane overlapping, linear fades over the overlap.
    let cfA = pic(80, lane: 0, start: 0, duration: 10, fadeOut: 2)
    let cfB = pic(81, lane: 0, start: 8, duration: 10, fadeIn: 2)
    var allSum = true
    var seen = 0
    var t = 8.0
    while t < 9.95 {
        let ls = VideoResolver.layers(at: t, in: VideoObjectIndex(entries: [cfA, cfB]))
        if ls.count == 2 { seen += 1; if abs(ls.map(\.opacity).reduce(0, +) - 1) > 1e-9 { allSum = false } }
        else if t > 8.0 + 1e-9 { allSum = false }
        t += 0.1
    }
    check("a crossfade: the opacities of the two pictures sum to 1 over the whole overlap", allSum && seen > 15, "seen \(seen)")

    // MARK: - Order: front-most first on the PATH of lanes, bottom-first in the answer

    let low = pic(20, lane: 3, start: 0, duration: 10)
    let high = pic(21, lane: 1, start: 0, duration: 10)
    let mid = pic(22, lane: 2, start: 0, duration: 10)
    var idx = VideoObjectIndex(entries: [low, high, mid])
    let got = VideoResolver.layers(at: 5, in: idx)
    check("every picture is there, the front one LAST",
          ids(got) == ["/v20.mov", "/v22.mov", "/v21.mov"], "\(ids(got))")

    // The path, not the display lane: a group on lane 3 holding a picture on lane 0, against a root
    // picture on lane 2 — the root picture is in front, however the groups are opened.
    let grp = VideoGroupWindow(lane: 3, start: 0, duration: 10)
    let child = pic(23, lane: 0, start: 0, duration: 10, ancestors: [grp])
    let rootPic = pic(24, lane: 2, start: 0, duration: 10)
    idx = VideoObjectIndex(entries: [child, rootPic])
    check("path comparison: [2] is in front of [3, 0]", ids(VideoResolver.layers(at: 1, in: idx)) == ["/v23.mov", "/v24.mov"])
    // And inside a group, the child lane decides: two children of one group.
    let c0 = pic(25, lane: 0, start: 0, duration: 10, ancestors: [grp])
    let c1 = pic(26, lane: 1, start: 0, duration: 10, ancestors: [grp])
    idx = VideoObjectIndex(entries: [c1, c0])
    check("inside a group the child lane decides", ids(VideoResolver.layers(at: 1, in: idx)) == ["/v26.mov", "/v25.mov"])

    // Three pictures on lanes 0, 1, 2; the FRONT one (lane 0) lives in a group whose window is elsewhere.
    let farG = VideoGroupWindow(lane: 0, start: 100, duration: 5)
    let hidden = pic(30, lane: 0, start: 0, duration: 200, ancestors: [farG])
    let p1 = pic(31, lane: 1, start: 0, duration: 10)
    let p2b = pic(32, lane: 2, start: 0, duration: 10)
    idx = VideoObjectIndex(entries: [hidden, p1, p2b])
    check("a picture outside its group's window is left out: the two others are kept",
          ids(VideoResolver.layers(at: 5, in: idx)) == ["/v32.mov", "/v31.mov"])

    // MARK: - Same path, deterministic

    let t1 = pic(40, lane: 0, start: 0, duration: 10)
    let t2 = pic(41, lane: 0, start: 0, duration: 10)
    let t3 = pic(42, lane: 0, start: 0, duration: 10)
    idx = VideoObjectIndex(entries: [t1, t2, t3])
    check("a tie falls back on the index order", ids(VideoResolver.layers(at: 1, in: idx)) == ["/v42.mov", "/v41.mov", "/v40.mov"])

    check("an empty index answers nothing", VideoResolver.layers(at: 1, in: VideoObjectIndex()).isEmpty)

    // MARK: - A crossfade between PICTURES (two siblings of one lane, linear or bent)

    // A lives 0..10 and fades out over 8..10, B lives 8..18 and fades in over 8..10: the zone is 8..10.
    let xa = pic(90, lane: 0, start: 0, duration: 10, fadeOut: 2)
    let xb = pic(91, lane: 0, start: 8, duration: 10, fadeIn: 2)
    var sums: [Double] = []
    var twoLayers = true
    for k in 0..<20 {
        let tk = 8.05 + 0.1 * Double(k)
        let ls = VideoResolver.layers(at: tk, in: VideoObjectIndex(entries: [xa, xb]))
        if ls.count != 2 { twoLayers = false }
        sums.append(ls.map(\.opacity).reduce(0, +))
    }
    check("two sibling pictures, linear: two layers on the 20 points of the zone", twoLayers)
    check("two sibling pictures, linear: the opacities add up to 1 on the 20 points",
          sums.allSatisfy { abs($0 - 1) < 1e-9 }, "\(sums)")
    let xMid = VideoResolver.layers(at: 9, in: VideoObjectIndex(entries: [xa, xb]))
    check("... half and half in the middle of the zone", xMid.count == 2 && xMid.allSatisfy { near($0.opacity, 0.5) })

    // The sound's own rule for bent curves: the facing side is the MIRROR (FadeCurve.mirrored), which is
    // not the complement to one — the sum leaves one, nothing crashes, the opacities stay in [0, 1].
    let bent = FadeCurve(shape: .convex, amount: 1)
    let ba = pic(92, lane: 0, start: 0, duration: 10, fadeOut: 2, curveOut: bent)
    let bb = pic(93, lane: 0, start: 8, duration: 10, fadeIn: 2, curveIn: bent.mirrored)
    var offOne = false, boundsOK = true
    for k in 0..<20 {
        let tk = 8.05 + 0.1 * Double(k)
        let ls = VideoResolver.layers(at: tk, in: VideoObjectIndex(entries: [ba, bb]))
        if ls.count > 2 || ls.contains(where: { $0.opacity < 0 || $0.opacity > 1 }) { boundsOK = false }
        if abs(ls.map(\.opacity).reduce(0, +) - 1) > 1e-3 { offOne = true }
    }
    check("a bent crossfade: the opacities stay in [0, 1], at most two layers", boundsOK)
    check("a bent crossfade: the sum leaves 1 somewhere (the mirror is not the complement)", offOne)

    // The ORDER on an equal lane path (Q4): the picture that starts later is in front, whatever the
    // order of the index.
    let xFront1 = VideoResolver.layers(at: 9, in: VideoObjectIndex(entries: [xa, xb]))
    let xFront2 = VideoResolver.layers(at: 9, in: VideoObjectIndex(entries: [xb, xa]))
    check("the incoming picture (later start) is in front: the LAST layer is B",
          ids(xFront1).last == "/v91.mov" && ids(xFront2).last == "/v91.mov", "\(ids(xFront1)) \(ids(xFront2))")
    // An equal start keeps the index order (the tie rule above).
    check("equal path and equal start: the index order still decides",
          ids(VideoResolver.layers(at: 1, in: VideoObjectIndex(entries: [t1, t2]))) == ["/v41.mov", "/v40.mov"])
    // A lane above still wins over the start: the order of lanes comes first.
    let lateLow = pic(94, lane: 1, start: 8, duration: 10)
    let earlyHigh = pic(95, lane: 0, start: 0, duration: 10)
    check("the lane path still comes before the start: the picture on the higher lane stays in front",
          ids(VideoResolver.layers(at: 9, in: VideoObjectIndex(entries: [earlyHigh, lateLow]))) == ["/v94.mov", "/v95.mov"])

    // Two GROUPS cross-faded: their pictures share the lane path, and the later group is in front.
    let gA = VideoGroupWindow(lane: 0, start: 0, duration: 10, fadeOut: 2)
    let gB = VideoGroupWindow(lane: 0, start: 8, duration: 10, fadeIn: 2)
    let pgA = pic(96, lane: 0, start: 0, duration: 10, ancestors: [gA])
    let pgB = pic(97, lane: 0, start: 8, duration: 10, ancestors: [gB])
    let gl = VideoResolver.layers(at: 9, in: VideoObjectIndex(entries: [pgA, pgB]))
    check("two cross-faded groups: both pictures, the later group's in front, opacities adding up to 1",
          ids(gl) == ["/v96.mov", "/v97.mov"] && near(gl.map(\.opacity).reduce(0, +), 1), "\(ids(gl))")

    // An overlay above a crossfade: the three are there, and the two halves stay ONE fade under it.
    let overlay = pic(98, lane: 0, start: 0, duration: 20)
    let xa1 = pic(90, lane: 1, start: 0, duration: 10, fadeOut: 2)
    let xb1 = pic(91, lane: 1, start: 8, duration: 10, fadeIn: 2)
    let withOverlay = VideoResolver.layers(at: 9, in: VideoObjectIndex(entries: [xa1, xb1, overlay]))
    check("an overlay above a crossfade: the two halves, then the overlay",
          ids(withOverlay) == ["/v90.mov", "/v91.mov", "/v98.mov"], "\(ids(withOverlay))")
    check("... the halves still add up to 1", near(withOverlay[0].opacity + withOverlay[1].opacity, 1))
    check("... and are mixed together, not with it", withOverlay.map(\.mixesBehind) == [false, true, false])
    var fading = overlay; fading.fadeIn = 18
    let faded1 = VideoResolver.layers(at: 9, in: VideoObjectIndex(entries: [xa1, xb1, fading]))
    check("... even while the overlay fades itself", faded1.map(\.mixesBehind) == [false, true, false]
          && near(faded1[2].opacity, pow(0.5, 0.6)), "\(faded1.map(\.opacity))")

    // What an opaque picture hides altogether is not computed (S-VID-03).
    let canvas = CGSize(width: 1920, height: 1080)
    func covered(_ e: [VideoPictureEntry], _ size: CGSize = CGSize(width: 1280, height: 720), opaque: Bool = true, at t: Double = 5) -> [String] {
        ids(VideoCover.seen(VideoResolver.layers(at: t, in: VideoObjectIndex(entries: e)), canvas: canvas) { _ in .init(size: size, isOpaque: opaque) })
    }
    let three = (0..<3).map { pic(60 + $0, lane: $0) }
    check("a full opaque picture hides the others", covered(three) == ["/v60.mov"], "\(covered(three))")
    check("... not one of another shape", covered(three, CGSize(width: 640, height: 480)).count == 3)
    check("... nor a file that may be transparent", covered(three, opaque: false).count == 3)
    var half = three; half[0].fadeIn = 10
    check("... nor one still fading in: it hides only what the next one hides", covered(half) == ["/v61.mov", "/v60.mov"], "\(covered(half))")
    var tinted = three; tinted[0].effects = [VideoEffect(kind: .color, values: ["saturation": 0])]
    var mirrored = three; mirrored[0].effects = [VideoEffect(kind: .blur)]
    check("an effect of colour changes nothing to that", covered(tinted) == ["/v60.mov"])
    check("an effect that may open the edges does", covered(mirrored) == ["/v61.mov", "/v60.mov"], "\(covered(mirrored))")
    var moshed = three; moshed[2].effects = [VideoEffect(kind: .datamosh)]
    check("a hidden picture with a memory goes on being drawn", covered(moshed) == ["/v62.mov", "/v60.mov"], "\(covered(moshed))")
    check("... outside the zone the overlay does not hide anything of the crossfade's sides",
          ids(VideoResolver.layers(at: 5, in: VideoObjectIndex(entries: [xa1, xb1, overlay]))) == ["/v90.mov", "/v98.mov"])

    // Q8 — one half silenced: the other one stays ALONE at its own opacity (a dip, as with the sound),
    // brought to perceived brightness like any picture alone (gain^0.6, decision of 2026-12-10).
    let mutedA = pic(90, lane: 0, start: 0, duration: 10, muted: true, fadeOut: 2)
    let aloneB = VideoResolver.layers(at: 9, in: VideoObjectIndex(entries: [mutedA, xb]))
    check("a muted half: the other picture alone, at its fade's opacity",
          ids(aloneB) == ["/v91.mov"] && near(aloneB.first?.opacity, pow(0.5, 0.6)), "\(aloneB.map { ($0.filePath, $0.opacity) })")
    let mutedB = pic(91, lane: 0, start: 8, duration: 10, muted: true, fadeIn: 2)
    let aloneA = VideoResolver.layers(at: 9.5, in: VideoObjectIndex(entries: [xa, mutedB]))
    check("... and the other way round", ids(aloneA) == ["/v90.mov"] && near(aloneA.first?.opacity, pow(0.25, 0.6)), "\(aloneA.map { ($0.filePath, $0.opacity) })")

    // MARK: - Perceived brightness (option 1, 2026-12-10): the opacity follows loudness, not amplitude
    let k = VideoResolver.perceptualExponent
    let lone = pic(92, lane: 0, start: 0, duration: 10, fadeOut: 4)          // gain 0.5 at t = 8
    check("one picture fading: its opacity is gain^0.6 (0.5 → 0.66)",
          near(VideoResolver.layers(at: 8, in: VideoObjectIndex(entries: [lone])).first?.opacity, pow(0.5, k)))
    check("... while layer(of:) still gives the raw GAIN (the sound's own value)",
          near(VideoResolver.layer(of: lone, at: 8)?.opacity, 0.5))
    check("... full stays full, silence stays below what is drawn",
          near(VideoResolver.layers(at: 1, in: VideoObjectIndex(entries: [lone])).first?.opacity, 1)
          && VideoResolver.layers(at: 9.9999, in: VideoObjectIndex(entries: [lone])).count <= 1)
    let mixed = VideoResolver.perceptual([
        VideoLayer(objectID: UUID(), filePath: "/a", sourceTime: 0, rate: 1, nominalFPS: 25, opacity: 0.3,
                   isReversed: false, effects: [], time: 0),
        VideoLayer(objectID: UUID(), filePath: "/b", sourceTime: 0, rate: 1, nominalFPS: 25, opacity: 0.7,
                   isReversed: false, effects: [], time: 0)])
    check("a straight crossfade (sum 1) is left as it is: still a mix",
          near(mixed[0].opacity, 0.3) && near(mixed[1].opacity, 0.7))
    let dip = VideoResolver.perceptual([
        VideoLayer(objectID: UUID(), filePath: "/a", sourceTime: 0, rate: 1, nominalFPS: 25, opacity: 0.1,
                   isReversed: false, effects: [], time: 0),
        VideoLayer(objectID: UUID(), filePath: "/b", sourceTime: 0, rate: 1, nominalFPS: 25, opacity: 0.3,
                   isReversed: false, effects: [], time: 0)])
    check("a dip: the TOTAL goes to total^0.6, the shares kept (1:3)",
          near(dip[0].opacity + dip[1].opacity, pow(0.4, k)) && near(dip[1].opacity / dip[0].opacity, 3))
    let over = VideoResolver.perceptual([
        VideoLayer(objectID: UUID(), filePath: "/a", sourceTime: 0, rate: 1, nominalFPS: 25, opacity: 1,
                   isReversed: false, effects: [], time: 0),
        VideoLayer(objectID: UUID(), filePath: "/b", sourceTime: 0, rate: 1, nominalFPS: 25, opacity: 0.5,
                   isReversed: false, effects: [], time: 0)])
    check("one over another (sum above 1): each on its own",
          near(over[0].opacity, 1) && near(over[1].opacity, pow(0.5, k)))

    // MARK: - A group that is ONE image (a shader card in its chain)

    final class Words: ShaderReader, @unchecked Sendable {
        let id = "hydra", name = "Hydra", emptyCode = "src(s0).out()"
        func reading(_ code: String) -> ShaderReading { ShaderReading(memory: code.contains("o0)"), chain: false, follows: false) }
        func joined(_ codes: [String]) -> String? { nil }
        func mixed(_ code: String, _ mix: VideoShader.Mix, knob: String) -> String? { nil }
    }
    let away = VideoObjectIndex(entries: [.stage(UUID(), path: [stage(9, start: 0, duration: 4)])])
    check("its language away, the card does nothing", VideoResolver.layers(at: 1, in: away).allSatisfy { $0.effects.allSatisfy { !$0.isActive } })
    ShaderLanguages.install([Words()])

    func card(_ code: String) -> VideoEffect { var e = VideoEffect.fresh(.shader); e.shader = VideoShader(code: code); return e }
    func stage(_ n: Int, lane: Int = 0, start: Double, duration: Double, loop: VideoLoopRange? = nil, fadeIn: Double = 0,
               infinite: Bool = false, code: String = "osc().out()") -> VideoGroupWindow {
        var g = VideoGroupWindow(id: UUID(uuidString: String(format: "00000000-0000-0000-0001-%012d", n))!, lane: lane,
                                 start: start, duration: duration, isInfinite: infinite, loop: loop, fadeIn: fadeIn)
        g.effects = [card(code)]
        return g
    }
    func at(_ t: Double, _ e: [VideoPictureEntry]) -> [VideoLayer] { VideoResolver.layers(at: t, in: VideoObjectIndex(entries: e)) }
    let bare = stage(1, start: 10, duration: 4)
    let empty = VideoPictureEntry.stage(bare.id!, path: [bare])
    check("an empty group shows inside its window only",
          at(9.9, [empty]).isEmpty && at(14, [empty]).isEmpty && at(12, [empty]).first?.children == [])
    check("its time is counted from its start", near(at(12, [empty])[0].shaderTime.values.first, 2))
    let turning = stage(2, start: 10, duration: 6, loop: VideoLoopRange(start: 0, end: 1.5))
    check("... and starts again at each turn of its loop",
          near(at(12, [.stage(turning.id!, path: [turning])])[0].shaderTime.values.first, 0.5))
    let endless = stage(3, start: 7, duration: 1, infinite: true)
    check("an infinite group counts from the timeline's zero",
          near(at(30, [.stage(endless.id!, path: [endless])])[0].shaderTime.values.first, 30))
    let faded = stage(4, start: 0, duration: 10, fadeIn: 2)
    let inside = [VideoPictureEntry.stage(faded.id!, path: [faded])] + (0..<3).map { pic(80 + $0, lane: $0, ancestors: [faded]) }
    let one = at(1, inside)
    check("its pictures are laid inside it, all of them",
          one.count == 1 && ids(one[0].children ?? []) == ["/v82.mov", "/v81.mov", "/v80.mov"], "\(one)")
    check("the group's fade and chain are the image's, not its pictures'",
          near(one[0].opacity, pow(0.5, VideoResolver.perceptualExponent)) && one[0].effects.count == 1
          && one[0].children!.allSatisfy { near($0.opacity, 1) && $0.effects.isEmpty && $0.shaderTime.isEmpty })
    let shown = at(1, inside + [pic(90, lane: 1), pic(91, lane: 2)])
    check("it counts for one among the layers", ids(shown) == ["/v91.mov", "/v90.mov", ""], "\(ids(shown))")
    let around = stage(5, start: 0, duration: 10), within = stage(6, start: 2, duration: 4)
    let deep = at(3, [.stage(around.id!, path: [around]), .stage(within.id!, path: [around, within]),
                        pic(95, ancestors: [around, within]), pic(96, lane: 1, ancestors: [around])])
    check("one inside another", deep.count == 1 && ids(deep[0].children ?? []) == ["/v96.mov", ""]
          && ids(deep[0].children?.last?.children ?? []) == ["/v95.mov"], "\(deep)")
    check("every file to read is found, however deep", Set(ids(deep.pictures)) == ["/v95.mov", "/v96.mov"])
    let loopedOut = stage(7, start: 0, duration: 10, loop: VideoLoopRange(start: 0, end: 2))
    let folded = at(5, [.stage(loopedOut.id!, path: [loopedOut]), pic(97, duration: 2, ancestors: [loopedOut])])
    check("the group's loop folds the time of what it holds", near(folded.first?.children?.first?.sourceTime, 1))
    let keeps = stage(8, start: 1, duration: 8, code: "src(o0).out()")
    let anchors = at(6, [.stage(keeps.id!, path: [keeps]), pic(98, start: 5, ancestors: [keeps])])
    check("its memory is the group's, from its opening, whatever comes in",
          anchors.first?.mosh.values.first == VideoMosh.Anchor(owner: keeps.id!, origin: 1), "\(anchors.first?.mosh ?? [:])")
    let moved = VideoObjectIndex(entries: inside).previewing(id: faded.id!, fadeIn: 1)
    check("a fade being dragged reaches it", near(VideoResolver.layers(at: 1, in: moved)[0].opacity, 1))
    let plain = VideoGroupWindow(id: UUID(), lane: 0, start: 0, duration: 10)
    check("without a card nothing changes: each picture on its own",
          at(1, [pic(99, ancestors: [plain])]).first?.children == nil && at(1, [pic(99, ancestors: [plain])]).count == 1)

    // MARK: - The beats of the map the object follows (S-TMP-07)

    func mosh(_ r: VideoMosh.Reset) -> VideoEffect { var e = VideoEffect(kind: .datamosh); e.moshReset = r; return e }
    func back(_ t: Double, _ e: VideoPictureEntry, _ clock: TempoFrame) -> Double? {
        VideoResolver.moshAnchors(of: e, at: t, clock: clock).values.first?.origin
    }
    func wearing(_ r: VideoMosh.Reset, start: Double = 0, duration: Double = 40, in groups: [VideoGroupWindow] = []) -> VideoPictureEntry {
        var p = pic(200, start: start, duration: duration, ancestors: groups); p.effects = [mosh(r)]; return p
    }
    let flat = TempoFrame(map: TempoMap(bpm: 120))
    check("one tempo: the beat, the bar, four bars", near(back(9.3, wearing(.beat), flat), 9, 1e-6) && near(back(9.3, wearing(.bar), flat), 8, 1e-6)
          && near(back(17.3, wearing(.bars4), flat), 16, 1e-6))
    let six = TempoFrame(map: TempoMap(bpm: 120, numerator: 6, denominator: 8))
    check("6/8: its beat is a quaver, its bar three crotchets", near(back(2.3, wearing(.beat), six), 2.25, 1e-6) && near(back(2.3, wearing(.bar), six), 1.5, 1e-6))
    // 120 for 4 crotchets (2 s), then 60; 3/4 from crotchet 8 (6 s) on.
    let uneven = TempoFrame(map: TempoMap(points: [.init(at: 0, bpm: 120), .init(at: 4, bpm: 120), .init(at: 4, bpm: 60)],
                                          signatures: [.init(at: 0, numerator: 4, denominator: 4), .init(at: 8, numerator: 3, denominator: 4)]))
    check("a jump and a change of signature", near(back(1.7, wearing(.beat), uneven), 1.5, 1e-6) && near(back(4.7, wearing(.beat), uneven), 4, 1e-6)
          && near(back(5.5, wearing(.bar), uneven), 2, 1e-6) && near(back(10, wearing(.bar), uneven), 9, 1e-6))
    var slow60 = VideoGroupWindow(id: UUID(), lane: 0, start: 1.3, duration: 20)
    slow60.clock = TempoFrame(map: TempoMap(bpm: 60), origin: 1.3)
    check("a group's own tempo, from its bar 1", near(back(3.9, wearing(.beat, start: 1.3, in: [slow60]), flat), 3.3, 1e-6))
    var under = VideoGroupWindow(id: UUID(), lane: 0, start: 1.3, duration: 20); under.effects = []
    check("... a group inside follows it, one outside it the project",
          near(back(3.9, wearing(.beat, start: 1.3, in: [slow60, under]), flat), 3.3, 1e-6) && near(back(3.9, wearing(.beat, in: [under]), flat), 3.5, 1e-6))
    var looping = slow60; looping.loop = VideoLoopRange(start: 0, end: 2.5)
    check("... a looping one comes back to it at each turn: 4.6 s is 0.8 s into the second",
          near(back(4.6, wearing(.beat, in: [looping]), flat), 3.8, 1e-6) && near(back(5.9, wearing(.beat, in: [looping]), flat), 5.8, 1e-6))
    var plainLoop = looping; plainLoop.clock = nil
    check("... one with no tempo of its own goes on with the project", near(back(4.9, wearing(.beat, in: [plainLoop]), flat), 4.5, 1e-6))

    func told(_ t: Double, _ clock: TempoFrame, _ groups: [VideoGroupWindow] = [], start: Double = 0) -> Double? {
        var p = pic(201, start: start, duration: 40, ancestors: groups); p.effects = [card("osc().out()")]
        var ix = VideoObjectIndex(entries: [p]); ix.clock = clock
        return VideoResolver.layers(at: t, in: ix).first?.tempo
    }
    check("a code's bpm: the tempo, where it does not vary", told(7, flat) == 120 && told(7, flat, [slow60], start: 1.3) == 60)
    check("... time × bpm / 60 is the beats gone by where it does", near(told(5, uneven).map { $0 * 5 / 60 }, 7, 1e-9)
          && near(told(5, uneven, start: 3).map { $0 * 2 / 60 }, 2, 1e-9), "\(told(5, uneven) ?? -1)")

    print("\n\(total - fails.count)/\(total) passed")
    if !fails.isEmpty {
        print("FAILURES:")
        for f in fails { print(" - \(f)") }
        exit(1)
    }
  }
}
