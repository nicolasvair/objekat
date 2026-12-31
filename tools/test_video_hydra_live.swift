// The Hydra effect in the PREVIEW (@see VideoMoshStore.drawShader), with no window: the display link's loop —
// resolver, `VideoPlayerEngine.prepare`, the composer — at 60 Hz over a simulated clock. Then its cost.
//
// From the repository root, on a film made by `tools/make_mosh_fixtures.swift`:
//
//     swiftc -O -parse-as-library -swift-version 5 \
//         objekat/Video/Video{PlayerEngine,Composer,EffectsRender,Datamosh,ExportRenderer,LUTStore}.swift objekat/Video/Shader{Language,Script,Render}.swift \
//         objekat/Shared/{TempoMap,VideoTimeMap,VideoExportFormat,VideoTransform,VideoShader,VideoCurves,WaveformShaping,SeriesLocation}.swift \
//         objekat/SoundObject/{FadeCurve,DrawnGain,Automation,AutomationCurveMath,AutomationCurveShape,SpeedWarp}.swift \
//         tools/shim_send_range.swift tools/test_video_hydra_live.swift -o /tmp/hl && /tmp/hl <folder>/slide.mov tools/scripts/hydra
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

@main struct Main {
    static var fails = 0
    static func check(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FAIL  ") + what); if !ok { fails += 1 } }

    static func main() async {
        let film = CommandLine.arguments[1]
        let folder = URL(fileURLWithPath: CommandLine.arguments[2])
        ShaderLanguages.install([try! ShaderLanguage(id: "hydra", name: "Hydra", compiler: folder.appendingPathComponent("hydra.js"),
                                                     models: folder.appendingPathComponent("models.json"))])
        let composer = VideoComposer()!, engine = VideoPlayerEngine()
        var size = CGSize(width: 320, height: 180)
        var card = VideoEffect.fresh(.shader)
        var entry = VideoPictureEntry(id: UUID(), filePath: film, lane: 0, start: 0, duration: 5, fileDuration: 5, nominalFPS: 25)
        func index(_ code: String) -> VideoObjectIndex {
            card.shader = VideoShader(code: code); entry.effects = [card]
            return VideoObjectIndex(entries: [entry])
        }
        var last: [UInt64] = [], drawn = 0, image: CGImage?, isOpen = false
        /// One tick of the display; the picture only when it must be drawn again.
        func tick(_ i: VideoObjectIndex, _ t: Double, playing: Bool, keep: Bool = true) {
            let now = CACurrentMediaTime()
            let r = VideoClockReading(position: t, hostTime: now, advancing: playing, epoch: 1)
            let p = engine.prepare(layers: VideoResolver.layers(at: t, in: i), reading: r, target: now, now: now,
                                   stage: .init(time: t, index: i, size: size, composer: composer))
            guard p.signature != last else { return }
            last = p.signature; drawn += 1; isOpen = !p.inputs.isEmpty
            if keep { image = composer.renderStill(p.inputs, size: size) }
        }
        // Never a blocking wait: the players need the main thread.
        func pause() async { try? await Task.sleep(nanoseconds: 15_000_000) }
        func rest(_ i: VideoObjectIndex, _ t: Double, _ seconds: Double) async {
            for _ in 0..<Int(seconds * 60) { tick(i, t, playing: false); await pause() }
        }
        func bytes(_ g: CGImage?) -> [UInt8] { g?.dataProvider?.data.map { [UInt8]($0 as Data) } ?? [] }
        func gap(_ a: [UInt8], _ b: [UInt8]) -> Int { a.count == b.count && !a.isEmpty ? zip(a, b).map { abs(Int($0) - Int($1)) }.max()! : 999 }
        func still(_ i: VideoObjectIndex, _ t: Double) async -> [UInt8] {
            bytes(await VideoPlayerEngine.renderMoshedStill(index: i, at: t, size: size, composer: composer).image)
        }

        // Stopped, no memory.
        let osc = index("osc(12, .3, 1).out()")
        // The film takes its time to open.
        for _ in 0..<20 where !isOpen { await rest(osc, 1, 0.25) }
        await rest(osc, 1, 1)
        check(gap(bytes(image), await still(osc, 1)) <= 1, "stopped: the preview shows the still")
        drawn = 0; await rest(osc, 1, 0.5)
        check(drawn == 0, "stopped: nothing is drawn again (\(drawn))")
        // A new code while stopped.
        let two = index("noise(5).out()")
        await rest(two, 1, 1)
        check(gap(bytes(image), await still(two, 1)) <= 1, "a new code shows by itself")

        // Two cards one after the other: the code written in one go, once it is compiled.
        let one = index("osc(20, .1, 1).rotate(.8).out()"), whole = await still(one, 1)
        var turn = VideoEffect.fresh(.shader); turn.shader = VideoShader(code: "src(s0).rotate(.8).out()")
        _ = index("osc(20, .1, 1).out()"); entry.effects = [card, turn]
        let pair = VideoObjectIndex(entries: [entry])
        await rest(pair, 1, 1.5)
        check(gap(bytes(image), whole) <= 1, "two cards: the image of the code in one go (\(gap(bytes(image), whole)))")
        var other = turn; other.shader = VideoShader(code: "let k = .8; src(s0).rotate(k).out()"); entry.effects = [card, other]
        await rest(VideoObjectIndex(entries: [entry]), 1, 1.5)
        check(gap(bytes(image), whole) > 20, "... which two drawn apart do not give")

        // With a memory.
        let echo = index("src(o0).rotate(.02).blend(osc(6, .3, 1), .1).out()")
        await rest(echo, 2, 2.5)
        check(gap(bytes(image), await still(echo, 2)) <= 1, "stopped, a memory: worked out as the still's (\(gap(bytes(image), await still(echo, 2))))")
        tick(echo, 0, playing: true)
        for k in 1...90 { tick(echo, Double(k) / 60, playing: true); await pause() }
// Close, not equal: the display draws at its own instants, a still on the grid of the steps.
        let played = gap(bytes(image), await still(echo, 1.5)), control = gap(bytes(image), await still(echo, 1.2))
        check(played <= 8 && control > 5 * played, "played from the start: close to the still (\(played), 0.3 s off \(control))")

        // The cost of one frame, evaluation and drawing, waited for.
        for (w, h) in [(1280, 720), (1920, 1080), (3840, 2160)] {
            size = CGSize(width: w, height: h)
            for (name, code) in [("osc.kaleid", "osc(10).kaleid(5).out()"), ("s0 modulated", "src(s0).modulate(noise(3), .1).out()"),
                                 ("feedback", "src(o0).modulate(noise(3), .01).blend(voronoi(8).diff(src(s0)), .1).out()")] {
                guard let input = CIFilter(name: "CIConstantColorGenerator", parameters: [kCIInputColorKey: CIColor.gray])?.outputImage?.cropped(to: CGRect(origin: .zero, size: size)),
                      case .success(let program) = ShaderLibrary.shared.program(VideoShader(code: code)),
                      let inst = ShaderInstance(program, width: w, height: h, composer: composer) else { check(false, name); continue }
                let n = 60, t0 = CACurrentMediaTime()
                for k in 0..<n { inst.draw(input, composer, time: Double(k) / 60, bpm: 120, values: [:]) }
                let cpu = (CACurrentMediaTime() - t0) / Double(n) * 1000
                let cb = composer.queue.makeCommandBuffer()!; cb.commit(); await cb.completed()
                print(String(format: "      %dx%d %@: %.2f ms a frame (%.2f ms of it on the processor)", w, h, name,
                             (CACurrentMediaTime() - t0) / Double(n) * 1000, cpu))
            }
        }
        exit(fails == 0 ? 0 : 1)
    }
}
