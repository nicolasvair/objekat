// The Transform image effect (M-VID-09, I-VID-11), pure: what its 0…1 settings mean, the padlock, the affine
// drawn, and what a pull on a handle of the preview gives.
//
// From `tools/`:
//
//     swiftc -parse-as-library -swift-version 5 \
//         ../objekat/Shared/{TempoMap,VideoTimeMap,VideoTransform,VideoShader,VideoCurves,WaveformShaping,SeriesLocation}.swift \
//         ../objekat/SoundObject/{FadeCurve,DrawnGain,Automation,AutomationCurveMath,AutomationCurveShape,SpeedWarp}.swift \
//         shim_send_range.swift test_video_transform.swift -o /tmp/vtransform && /tmp/vtransform
//
// Exit: 0 if every assertion passes, 1 otherwise.

import CoreGraphics
import Foundation

@main struct Main {
    static var failed = 0
    static func check(_ what: String, _ ok: Bool, _ got: Any = "") {
        print(ok ? "ok    \(what)" : "FAIL  \(what)  \(got)")
        if !ok { failed += 1 }
    }
    static func near(_ a: Double, _ b: Double, _ e: Double = 1e-6) -> Bool { abs(a - b) <= e }
    static func near(_ a: CGPoint, _ x: Double, _ y: Double, _ e: Double = 1e-6) -> Bool { near(a.x, x, e) && near(a.y, y, e) }

    static func main() {
        // The settings.
        for key in VideoTransform.keys {
            check("\(key): the middle does nothing", near(VideoTransform.real(key, 0.5), key == "width" || key == "height" ? 1 : 0))
            for v in stride(from: 0.0, through: 1, by: 0.05) where !near(VideoTransform.value(key, real: VideoTransform.real(key, v)), v) {
                check("\(key): there and back at \(v)", false)
            }
        }
        check("zoom ends", near(VideoTransform.zoom(0), 0) && near(VideoTransform.zoom(1), 8) && near(VideoTransform.zoom(0.25), 0.5))
        check("figures", ["width", "x", "x", "angle", "angle"].enumerated().map { VideoTransform.text($1, [0.5, 0.5, 0.75, 0.5, 0.375][$0]) }
              == ["100 %", "0 %", "+100 %", "0°", "-90°"], VideoTransform.text("angle", 0.375))

        // The padlock.
        var e = VideoEffect.fresh(.transform)
        check("a new one is locked, and at rest", e.proportions == 1 && VideoTransform(e).isIdentity)
        check("locked: one zoom", e.params.map(\.key) == ["width", "x", "y", "angle"])
        e.values["width"] = VideoTransform.value(zoom: 2)
        check("locked: the height follows", near(VideoTransform(e).height, 2))
        var open = e.transformLocked(false)
        check("opening it moves nothing", VideoTransform(open) == VideoTransform(e) && open.params.count == 5, VideoTransform(open))
        open.values["height"] = VideoTransform.value(zoom: 1)
        let closed = open.transformLocked(true)
        check("closing it keeps the proportions", near(closed.proportions ?? 0, 0.5) && near(VideoTransform(closed).height, 1))

        // The affine: about the centre, y up, clockwise.
        let frame = CGRect(x: 0, y: 100, width: 400, height: 200)
        var t = VideoTransform()
        t.angle = 90
        check("a quarter turn clockwise: the top goes right", near(CGPoint(x: 200, y: 300).applying(t.affine(in: frame)), 300, 200))
        t = VideoTransform(); t.width = 0.5; t.height = 2; t.x = 0.25; t.y = -0.5
        check("zoom then position", near(CGPoint(x: 400, y: 300).applying(t.affine(in: frame)), 400, 300), CGPoint(x: 400, y: 300).applying(t.affine(in: frame)))

        // The handles.
        let view = CGRect(x: 0, y: 0, width: 400, height: 400)
        func H(_ t: VideoTransform, locked: Bool = true, after: CGAffineTransform = .identity) -> VideoTransformHandles {
            VideoTransformHandles(frame: frame, transform: t, after: after, isLocked: locked)
        }
        let rest = H(VideoTransform())
        check("five knobs locked, nine open", rest.knobs(in: view).count == 5 && H(VideoTransform(), locked: false).knobs(in: view).count == 9)
        check("a knob of a picture as wide as the view stays inside", rest.knobs(in: view).allSatisfy { view.insetBy(dx: 11, dy: 11).contains($0.at) })
        check("the middle is the picture", rest.grip(at: CGPoint(x: 100, y: 150), in: view) == .body)
        check("outside is the window's", rest.grip(at: CGPoint(x: 100, y: 50), in: view) == nil)
        check("a corner", rest.grip(at: CGPoint(x: 385, y: 298), in: view) == .corner(1, 1), rest.knobs(in: view))

        let from = CGPoint(x: 200, y: 200)
        var p = rest.pulled(.body, from: from, to: CGPoint(x: 280, y: 170), fine: false)
        check("the picture follows the hand", near(p.x, 0.2) && near(p.y, -0.15), p)
        p = rest.pulled(.body, from: from, to: CGPoint(x: 204, y: 260), fine: false)
        check("held at the centre", p.x == 0 && near(p.y, 0.3), p)
        p = rest.pulled(.body, from: from, to: CGPoint(x: 240, y: 200), fine: true)
        check("⇧ is a tenth", near(p.x, 0.01), p)
        p = rest.pulled(.corner(1, 1), from: CGPoint(x: 400, y: 300), to: CGPoint(x: 300, y: 250), fine: false)
        check("a corner halfway to the centre halves it", near(p.width, 0.5) && near(p.height, 0.5), p)
        p = H(VideoTransform(), locked: false).pulled(.corner(1, 1), from: CGPoint(x: 400, y: 300), to: CGPoint(x: 500, y: 250), fine: false)
        check("padlock open: each its own", near(p.width, 1.5) && near(p.height, 0.5), p)
        p = H(VideoTransform(), locked: false).pulled(.side(-1, 0), from: CGPoint(x: 0, y: 200), to: CGPoint(x: -100, y: 260), fine: false)
        check("a side sets one dimension", near(p.width, 1.5) && p.height == 1, p)
        p = rest.pulled(.rotation, from: CGPoint(x: 200, y: 300), to: CGPoint(x: 299, y: 202), fine: false)
        check("turned to the right, held at a quarter", near(p.angle, 90), p)
        t = VideoTransform(); t.angle = 90
        p = H(t, locked: false).pulled(.side(1, 0), from: CGPoint(x: 200, y: 0), to: CGPoint(x: 200, y: -100), fine: false)
        check("a turned picture's side is pulled along the picture", near(p.width, 1.5) && p.height == 1, p)
        p = H(VideoTransform(), after: CGAffineTransform(scaleX: 0.5, y: 0.5)).pulled(.body, from: .zero, to: CGPoint(x: 40, y: 0), fine: false)
        check("under a group at half size, the hand counts double", near(p.x, 0.2), p)
        t = VideoTransform(); t.width = 0; t.height = 0
        p = H(t).pulled(.corner(1, 1), from: CGPoint(x: 200, y: 200), to: CGPoint(x: 300, y: 250), fine: false)
        check("a picture at nothing can be pulled out again", p.width > 0.3 && near(p.width, p.height), p)

        // Found in what shows.
        var inner = VideoLayer(objectID: UUID(), filePath: "a", sourceTime: 0, rate: 1, nominalFPS: 25, opacity: 1)
        inner.effects = [e]
        let canvas = CGSize(width: 400, height: 400), size = { (_: VideoLayer) -> CGSize? in CGSize(width: 1920, height: 960) }
        let h = VideoTransformHandles.find(e.id, in: [inner], canvas: canvas, size: size)
        check("found, fitted", h?.frame == CGRect(x: 0, y: 100, width: 400, height: 200), h as Any)
        var group = VideoEffect.fresh(.transform)
        group.values["width"] = VideoTransform.value(zoom: 0.5)
        var stage = VideoLayer(objectID: UUID(), filePath: "", sourceTime: 0, rate: 1, nominalFPS: 0, opacity: 1)
        stage.effects = [group]; stage.children = [inner]; stage.frame = CGSize(width: 100, height: 50)
        let deep = VideoTransformHandles.find(e.id, in: [stage], canvas: canvas, size: size)
        // The picture at 200 % in a group at 50 %: as large as the group's frame.
        check("found in a group, under the group's own", deep.map { near($0.outline[0], 0, 100, 1e-3) && near($0.outline[2], 400, 300, 1e-3) } ?? false, deep?.outline as Any)
        var off = e; off.isEnabled = false; inner.effects = [off]
        check("none for one that is off", VideoTransformHandles.find(e.id, in: [inner], canvas: canvas, size: size) == nil)

        // A group: one image once it holds a Transform, and only if it shows something.
        var g = VideoGroupWindow(lane: 0, start: 0, duration: 1)
        g.effects = [group]
        check("an empty group with a Transform shows nothing", !g.isStage)
        g.holdsPicture = true
        check("a group of pictures with a Transform is one image", g.isStage)
        print(failed == 0 ? "ALL PASS" : "FAILED \(failed)")
        exit(failed == 0 ? 0 : 1)
    }
}
