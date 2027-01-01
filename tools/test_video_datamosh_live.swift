// The datamosh in the PREVIEW (@see VideoMoshStore.beginLive), with no window: the display link's loop —
// resolver, `VideoPlayerEngine.prepare`, the composer — at 60 Hz over a simulated clock.
//
//   playing: the memory lives from tick to tick; a jump starts again from the clean picture;
//   stopped: the clean picture, then the worked-out one, the same as `renderMoshedStill`; a knob moved
//   redraws it; nothing is redrawn while nothing changes.
//   Then the cost of a picture, 1280 x 720 and 1920 x 1080.
//
// From the repository root, on the film made by `tools/make_mosh_fixtures.swift`:
//
//     swiftc -O -parse-as-library -swift-version 5 \
//         objekat/Video/Video{PlayerEngine,Composer,EffectsRender,Datamosh,ExportRenderer,LUTStore}.swift objekat/Video/Shader{Language,Script,Render}.swift \
//         objekat/Shared/{TempoMap,VideoTimeMap,VideoExportFormat,VideoTransform,VideoShader,VideoCurves,WaveformShaping,SeriesLocation}.swift \
//         objekat/SoundObject/{FadeCurve,DrawnGain,Automation,AutomationCurveMath,AutomationCurveShape,SpeedWarp}.swift \
//         tools/shim_send_range.swift tools/test_video_datamosh_live.swift -o /tmp/mosh_live && /tmp/mosh_live <folder>/slide.mov
//
// Exit: 0 if every assertion passes, 1 otherwise.
import AVFoundation
import CoreImage
import QuartzCore

// What the app declares elsewhere, with more behind it.
nonisolated struct VideoClockReading: Equatable, Sendable {
    var position: Double
    var hostTime: Double
    var advancing: Bool
    var epoch: UInt64
    func position(atHost host: Double) -> Double { advancing ? position + (host - hostTime) : position }
}
nonisolated func L(_ key: String, _ args: CVarArg...) -> String { key }

private struct Picture {
    var w: Int, h: Int, px: [UInt8]
    init?(_ cg: CGImage?) {
        guard let cg, let data = cg.dataProvider?.data as Data? else { return nil }
        w = cg.width; h = cg.height; px = [UInt8](data)
    }
    /// Centre of the green square (BGRA).
    var green: Double {
        var s = 0.0, n = 0.0
        for y in stride(from: 0, to: h, by: 2) { for x in stride(from: 0, to: w, by: 2) {
            let i = (y * w + x) * 4
            if Int(px[i + 1]) > Int(px[i + 2]) + 25, Int(px[i + 1]) > Int(px[i]) + 25 { s += Double(x); n += 1 }
        } }
        return n > 0 ? s / n : -1
    }
    func diff(_ o: Picture) -> Double {
        guard px.count == o.px.count else { return 999 }
        var s = 0
        for i in stride(from: 0, to: px.count, by: 4) { s += abs(Int(px[i + 1]) - Int(o.px[i + 1])) + abs(Int(px[i + 2]) - Int(o.px[i + 2])) }
        return Double(s) / Double(px.count / 2)
    }
}

nonisolated(unsafe) private var fails = 0
private func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    print((ok ? "ok    " : "FAIL  ") + label + (detail.isEmpty ? "" : "  (\(detail))"))
    if !ok { fails += 1 }
}

private final class Preview {
    let engine = VideoPlayerEngine()
    let composer = VideoComposer()!
    var size = CGSize(width: 640, height: 360)
    var epoch: UInt64 = 1
    var signature: [UInt64] = []
    var shown: Picture?
    var changes = 0
    var costs: [Double] = []

    /// Runs `seconds` of ticks from timeline time `from`.
    func run(_ index: VideoObjectIndex, from: Double, seconds: Double, playing: Bool, read: Bool = true,
             tick: ((Picture) -> Void)? = nil) {
        epoch += 1
        let t0 = CACurrentMediaTime()
        changes = 0; costs = []
        while CACurrentMediaTime() - t0 < seconds {
            let now = CACurrentMediaTime()
            let reading = VideoClockReading(position: from, hostTime: t0, advancing: playing, epoch: epoch)
            let t = reading.position(atHost: now + 0.033)
            let layers = VideoResolver.layers(at: t, in: index)
            autoreleasepool {
                let p = engine.prepare(layers: layers, reading: reading, target: now + 0.033, now: now,
                                       stage: .init(time: t, index: index, size: size, composer: composer))
                if p.signature != signature, !p.inputs.isEmpty {
                    signature = p.signature
                    changes += 1
                    let c0 = CACurrentMediaTime()
                    let image = composer.renderStill(p.inputs, size: size)
                    costs.append((CACurrentMediaTime() - c0) * 1000)
                    if read, let pic = Picture(image) { shown = pic; tick?(pic) }
                }
            }
            usleep(useconds_t(max(1000, 16_667 - (CACurrentMediaTime() - now) * 1e6)))
        }
    }
}

@main struct MoshLiveTest {
    nonisolated static func main() async throws {
        guard CommandLine.arguments.count > 1 else { print("usage: mosh_live <folder>/slide.mov"); exit(2) }
        let path = CommandLine.arguments[1]
        let owner = UUID(), effect = UUID()
        @Sendable func index(_ values: [String: Double]?) -> VideoObjectIndex {
            var e = VideoPictureEntry(id: owner, filePath: path, lane: 0, start: 0, duration: 3, fileDuration: 3, nominalFPS: 30)
            if let values { e.effects = [VideoEffect(id: effect, kind: .datamosh, values: values)] }
            return VideoObjectIndex(entries: [e])
        }
        let keep: [String: Double] = ["amount": 1, "motion": 0.5, "trail": 0, "blocks": 0, "noise": 0]
        var frozen = keep; frozen["motion"] = 0
        let composer = VideoComposer()!
        func still(_ v: [String: Double]?, _ t: Double) async -> Picture {
            Picture(await VideoPlayerEngine.renderMoshedStill(index: index(v), at: t, size: CGSize(width: 640, height: 360), composer: composer).image)!
        }
        let zero = keep.merging(["amount": 0]) { $1 }
        let dry = await still(zero, 1.0), dryStart = await still(zero, 0.0), exact = await still(keep, 1.0), exactFrozen = await still(frozen, 1.0)
        check("still: motion 0 = the first frame", exactFrozen.diff(dryStart) < 1, "\(exactFrozen.diff(dryStart))")

        let done = DispatchSemaphore(value: 0)
        let th = Thread {
            let p = Preview()
            // Playing.
            p.run(index(nil), from: 0, seconds: 0.4, playing: false)             // the player opens
            var first: Picture?
            p.run(index(frozen), from: 0, seconds: 1.5, playing: true) { if first == nil { first = $0 } }
            check("playing, motion 0: the picture is held", p.shown!.diff(first!) < 1, "\(p.shown!.diff(first!))")
            p.run(index(keep), from: 0, seconds: 1.0, playing: true)
            let moved = p.shown!.green - dryStart.green
            check("playing: the movement is followed", moved > 80 && moved < 140, String(format: "%.1f px in about 1 s, 120 a second", moved))
            // Seen again at a jump: held from the new place, not from the old one.
            p.run(index(frozen), from: 1.0, seconds: 0.8, playing: true)
            check("a jump starts from the clean picture there", abs(p.shown!.green - dry.green) < 25, String(format: "%.1f for %.1f", p.shown!.green, dry.green))
            // Stopping keeps what was playing.
            let before = p.shown!
            let epochEnd = 1.8 + 0.033
            p.run(index(frozen), from: epochEnd, seconds: 0.5, playing: false)
            check("stopping keeps the picture", p.shown!.diff(before) < 1, "\(p.shown!.diff(before))")
            // Stopped elsewhere.
            var seen: [Double] = []
            p.run(index(frozen), from: 1.0, seconds: 2.0, playing: false) { seen.append($0.diff(dryStart)) }
            check("stopped: worked out as the still", p.shown!.diff(exactFrozen) < 1, "\(p.shown!.diff(exactFrozen)), \(p.changes) pictures")
            p.run(index(frozen), from: 1.0, seconds: 0.5, playing: false)
            check("stopped: nothing is redrawn for nothing", p.changes == 0, "\(p.changes)")
            p.run(index(keep), from: 1.0, seconds: 1.5, playing: false)
            check("stopped, a knob moved: redrawn", p.shown!.diff(exact) < 1, "\(p.shown!.diff(exact))")
            p.run(index(keep), from: 1.0, seconds: 0.5, playing: true)
            check("playing from there goes on from it", p.shown!.green > exact.green + 20, String(format: "%.1f after %.1f", p.shown!.green, exact.green))
            // The cost, drawing and waiting for the GPU, picture read back.
            var full = keep; full["noise"] = 0.3; full["trail"] = 0.3; full["amount"] = 0.8
            for (w, h) in [(1280, 720), (1920, 1080)] {
                p.size = CGSize(width: w, height: h)
                func median(_ v: [String: Double]?) -> Double {
                    p.run(index(v), from: 0.1, seconds: 2.0, playing: true, read: false)
                    let c = p.costs.dropFirst(10).sorted()
                    return c.isEmpty ? -1 : c[c.count / 2]
                }
                let bare = median(nil), with = median(full)
                print(String(format: "cost  %d x %d: %.1f ms a picture, %.1f with the datamosh (%d drawn in 2 s)", w, h, bare, with, p.changes))
            }
            p.engine.flush()
            done.signal()
        }
        th.stackSize = 8 << 20
        th.start()
        while done.wait(timeout: .now()) == .timedOut { try await Task.sleep(nanoseconds: 20_000_000) }
        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }
}

