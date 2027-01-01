// The frame, codec and size of a video export (I-VID-08, I-VID-12, M-EXP-01), with no screen and no file.
//
// From `tools/`:
//
//     swiftc -parse-as-library \
//         ../objekat/Shared/{VideoExportFormat,VideoShader,VideoCurves,TempoMap,VideoTimeMap,VideoTransform,WaveformShaping}.swift \
//         ../objekat/SoundObject/{DrawnGain,FadeCurve,SpeedWarp,Automation,AutomationCurveMath,AutomationCurveShape}.swift \
//         shim_send_range.swift test_video_export_format.swift -o /tmp/vef && /tmp/vef
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

@main struct Main {
    static func main() {
        var fails = 0
        func check(_ label: String, _ ok: Bool, _ detail: String = "") {
            print((ok ? "ok    " : "FAIL  ") + label + (ok || detail.isEmpty ? "" : "  — " + detail)); if !ok { fails += 1 }
        }
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        func entry(_ id: UUID, _ lane: Int, _ start: Double, _ duration: Double, fadeIn: Double = 0, muted: Bool = false,
                   in g: [VideoGroupWindow] = []) -> VideoPictureEntry {
            VideoPictureEntry(id: id, filePath: "/f", lane: lane, start: start, duration: duration, nominalFPS: 25, isMuted: muted,
                              fadeIn: fadeIn, ancestors: g)
        }
        let pictures: [UUID: VideoExportSource.Picture] = [
            a: .init(width: 1280, height: 720, fps: 25), b: .init(width: 1080, height: 1920, fps: 29.97),
            c: .init(width: 641, height: 481, fps: 0), d: .init(width: 3840, height: 2160, fps: 24)]
        func source(_ e: [VideoPictureEntry]) -> VideoExportSource {
            var i = VideoObjectIndex(); i.entries = e; i.frame = CGSize(width: 1280, height: 720)
            return VideoExportSource(index: i, pictures: pictures)
        }
        let s = source([entry(a, 0, 0, 5), entry(b, 1, 3, 10), entry(d, 0, 20, 5, fadeIn: 2)])
        check("at the start of the range, the picture in front", s.firstPicture(in: 3.5...10) == pictures[a])
        check("a range after the first picture takes the next one", s.firstPicture(in: 6...10) == pictures[b])
        check("a range that opens on nothing takes the first that comes, its fade notwithstanding", s.firstPicture(in: 14...30) == pictures[d])
        check("a range with no picture has none", s.firstPicture(in: 14...18) == nil)
        check("... and the file then takes the project's first", s.frame(for: 14...18, choice: .init()).width == 1280)
        check("a muted picture does not count",
              source([entry(a, 0, 0, 5, muted: true), entry(b, 1, 0, 5)]).firstPicture(in: 0...5) == pictures[b])
        let looped = VideoGroupWindow(id: UUID(), lane: 0, start: 0, duration: 40, loop: VideoLoopRange(start: 0, end: 10))
        check("inside a looping group, a later turn is found",
              source([entry(a, 0, 6, 1, in: [looped]), entry(b, 1, 38, 1)]).firstPicture(in: 20...40) == pictures[a])

        var f = s.frame(for: 6...10, choice: .init())
        check("default: size and rate of that picture", f.width == 1080 && f.height == 1920 && f.fps == 29.97)
        f = s.frame(for: 6...10, choice: .init(width: 1921, height: 5, fps: 500))
        check("a choice is made even and brought back into the limits", f.width == 1920 && f.height == 16 && f.fps == 120, "\(f.width) \(f.height) \(f.fps)")
        f = s.frame(for: 0...5, choice: .init(width: 1080, height: 1080))
        check("the image of a group keeps its shape in the file", f.index.frame.width == 1080 && f.index.frame.height == 608, "\(f.index.frame)")
        f = source([entry(c, 0, 0, 5)]).frame(for: 0...5, choice: .init())
        check("an odd size is made even, an unknown rate is 30", f.width == 640 && f.height == 480 && f.fps == 30)
        f = source([]).frame(for: 0...5, choice: .init())
        check("no picture at all: 1920 × 1080 at 30", f.width == 1920 && f.height == 1080 && f.fps == 30)

        func rate(_ e: VideoEncoding, movie: Bool = false) -> Double { e.pictureBitRate(inMovie: movie, width: 1920, height: 1080, fps: 30) }
        let normal = rate(.init())
        check("normal H.264 is what it was: 0.12 bit a pixel", abs(normal - 1920 * 1080 * 30 * 0.12) < 1)
        check("light is half, high is double", rate(.init(quality: .light)) == normal / 2 && rate(.init(quality: .high)) == normal * 2)
        check("H.265 takes 60 %", abs(rate(.init(codec: .h265)) - normal * 0.6) < 1)
        let p = VideoEncoding.ProRes.allCases.map { VideoEncoding(proRes: $0).pictureBitRate(inMovie: true, width: 1920, height: 1080, fps: 29.97) / 1e6 }
        check("ProRes: 102, 147, 220 Mbit/s", zip(p, [102, 147, 220]).allSatisfy { abs($0 - $1) < 0.01 }, "\(p)")
        check("ten seconds of MP4", abs(VideoEncoding().estimatedBytes(inMovie: false, width: 1920, height: 1080, fps: 30, sampleRate: 48000, seconds: 10)
                                         - (normal + 256_000) * 10 / 8) < 1)
        check("the sound of a movie is 24 bits, stereo", VideoEncoding.soundBitRate(inMovie: true, sampleRate: 48000) == 2_304_000)
        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)
    }
}
