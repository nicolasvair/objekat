import CoreGraphics
import Foundation

// MARK: - The « Transform » image effect (M-VID-09, I-VID-11)
//
// Zoom, position and angle of a picture or of a group. Its settings are 0…1 like those of any image effect,
// so that a slider, a curve and a controller drive them the same way; what they MEAN is here, and nowhere
// else: the drawing, the figures of the window and the handles of the preview all read it.

nonisolated struct VideoTransform: Equatable, Sendable {
    /// 1 = the size it is fitted at.
    var width = 1.0
    var height = 1.0
    /// Shares of the picture's own frame; right and UP are positive.
    var x = 0.0
    var y = 0.0
    /// Degrees, clockwise.
    var angle = 0.0

    static let maxZoom = 8.0, maxOffset = 2.0, maxAngle = 360.0

    // MARK: 0…1 ↔ what it means. The middle does nothing, on every one.

    /// Straight from 0 to 100 %, then by equal ratios up to 800 %.
    static func zoom(_ v: Double) -> Double { v <= 0.5 ? max(0, v) * 2 : pow(maxZoom, min(1, v) * 2 - 1) }
    static func value(zoom z: Double) -> Double {
        z <= 1 ? max(0, z) / 2 : (1 + log(min(z, maxZoom)) / log(maxZoom)) / 2
    }
    static func offset(_ v: Double) -> Double { (min(max(v, 0), 1) * 2 - 1) * maxOffset }
    static func value(offset o: Double) -> Double { min(max((o / maxOffset + 1) / 2, 0), 1) }
    static func degrees(_ v: Double) -> Double { (min(max(v, 0), 1) * 2 - 1) * maxAngle }
    static func value(degrees d: Double) -> Double { min(max((d / maxAngle + 1) / 2, 0), 1) }

    static let keys = ["width", "height", "x", "y", "angle"]

    /// What the setting `key` means, in its own unit; and the way back.
    static func real(_ key: String, _ v: Double) -> Double {
        key == "angle" ? degrees(v) : key == "x" || key == "y" ? offset(v) : zoom(v)
    }
    static func value(_ key: String, real r: Double) -> Double {
        key == "angle" ? value(degrees: r) : key == "x" || key == "y" ? value(offset: r) : value(zoom: r)
    }

    /// The figure of the window.
    static func text(_ key: String, _ v: Double) -> String {
        let r = real(key, v)
        let shown = key == "angle" ? r : r * 100
        let n = abs(shown) < 0.05 ? 0 : shown
        let digits = abs(n - n.rounded()) < 0.05 ? 0 : 1
        return String(format: key == "width" || key == "height" ? "%.*f %%" : key == "angle" ? "%+.*f°" : "%+.*f %%", digits, n)
            .replacingOccurrences(of: "+0 ", with: "0 ").replacingOccurrences(of: "+0°", with: "0°")
    }

    init() {}

    /// The transform of an effect. The padlock closed, the height follows the width.
    init(_ e: VideoEffect) {
        width = Self.zoom(e.value("width"))
        height = e.proportions.map { width * $0 } ?? Self.zoom(e.value("height"))
        x = Self.offset(e.value("x"))
        y = Self.offset(e.value("y"))
        angle = Self.degrees(e.value("angle"))
    }

    var isIdentity: Bool {
        abs(width - 1) < 1e-6 && abs(height - 1) < 1e-6 && abs(x) < 1e-6 && abs(y) < 1e-6
            && abs(angle.remainder(dividingBy: 360)) < 1e-6
    }

    /// About the centre of `frame`, the picture's own, y going UP.
    func affine(in frame: CGRect) -> CGAffineTransform {
        CGAffineTransform(translationX: -frame.midX, y: -frame.midY)
            .concatenating(CGAffineTransform(scaleX: width, y: height))
            .concatenating(CGAffineTransform(rotationAngle: -angle * .pi / 180))
            .concatenating(CGAffineTransform(translationX: frame.midX + x * frame.width, y: frame.midY + y * frame.height))
    }
}

nonisolated extension VideoEffect {
    /// The same with the padlock of a « Transform » closed or open: the picture does not change.
    func transformLocked(_ on: Bool) -> VideoEffect {
        guard kind == .transform, (proportions != nil) != on else { return self }
        let t = VideoTransform(self)
        var e = self
        e.proportions = on ? (t.width > 1e-6 ? t.height / t.width : 1) : nil
        if !on { e.values["height"] = VideoTransform.value(zoom: t.height) }
        return e
    }
}

// MARK: - The handles of the preview

/// Where the transform being set shows in the preview, and what a pull on it gives. Pure; y goes up, as in
/// the preview's view.
nonisolated struct VideoTransformHandles: Equatable, Sendable {

    /// The part of the frame taken. `corner` and `side`: the signs of the edge, seen from the centre.
    enum Grip: Equatable, Sendable {
        case body, rotation
        case corner(Double, Double)
        case side(Double, Double)
    }

    /// The picture's frame, before this transform.
    var frame: CGRect
    var transform: VideoTransform
    /// What is done to the picture after this transform, down to the view.
    var after: CGAffineTransform
    var isLocked: Bool

    /// Handles stay this far inside the view: a picture as large as the window, or larger, keeps its own.
    static let inset: CGFloat = 12
    static let reach: CGFloat = 11
    static let stem: CGFloat = 30

    private var toView: CGAffineTransform { transform.affine(in: frame).concatenating(after) }

    private func point(_ sx: Double, _ sy: Double) -> CGPoint {
        CGPoint(x: frame.midX + sx * frame.width / 2, y: frame.midY + sy * frame.height / 2).applying(toView)
    }

    /// The four corners, in the view.
    var outline: [CGPoint] { [point(-1, -1), point(1, -1), point(1, 1), point(-1, 1)] }

    private func clamped(_ p: CGPoint, _ view: CGRect) -> CGPoint {
        let v = view.insetBy(dx: min(Self.inset, view.width / 2), dy: min(Self.inset, view.height / 2))
        return CGPoint(x: min(max(p.x, v.minX), v.maxX), y: min(max(p.y, v.minY), v.maxY))
    }

    /// The knobs, in the view. The sides only with the padlock open: they set one dimension alone.
    func knobs(in view: CGRect) -> [(grip: Grip, at: CGPoint)] {
        var out: [(Grip, CGPoint)] = []
        let top = clamped(point(0, 1), view), centre = CGPoint(x: frame.midX, y: frame.midY).applying(toView)
        let d = hypot(centre.x - top.x, centre.y - top.y)
        let k = d > 1 ? min(Self.stem, d * 0.6) / d : 0
        out.append((.rotation, CGPoint(x: top.x + (centre.x - top.x) * k, y: top.y + (centre.y - top.y) * k)))
        for (sx, sy) in [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)] { out.append((.corner(sx, sy), clamped(point(sx, sy), view))) }
        if !isLocked {
            for (sx, sy) in [(-1.0, 0.0), (1, 0), (0, -1), (0, 1)] { out.append((.side(sx, sy), clamped(point(sx, sy), view))) }
        }
        return out
    }

    func grip(at p: CGPoint, in view: CGRect) -> Grip? {
        let near = knobs(in: view).map { ($0.grip, hypot($0.at.x - p.x, $0.at.y - p.y)) }.filter { $0.1 <= Self.reach }
        if let best = near.min(by: { $0.1 < $1.1 }) { return best.0 }
        guard abs(toView.a * toView.d - toView.b * toView.c) > 1e-9 else { return nil }
        return frame.contains(p.applying(toView.inverted())) ? .body : nil
    }

    /// The transform once the hand has gone from `start` to `end`. A corner pulls from the centre. The hand's
    /// figures are round, and held for a moment at the centre, at 100 % and at every eighth of a turn; `fine`
    /// neither holds nor rounds so much.
    func pulled(_ grip: Grip, from start: CGPoint, to end: CGPoint, fine: Bool) -> VideoTransform {
        guard abs(after.a * after.d - after.b * after.c) > 1e-9, frame.width > 0, frame.height > 0 else { return transform }
        let back = after.inverted()
        var a = start.applying(back), b = end.applying(back)
        if fine { b = CGPoint(x: a.x + (b.x - a.x) / 10, y: a.y + (b.y - a.y) / 10) }
        var t = transform
        let step = fine ? 1000.0 : 100.0
        func round(_ v: Double, hold: Double, at rest: Double) -> Double {
            !fine && abs(v - rest) < hold ? rest : (v * step).rounded() / step
        }
        let centre = CGPoint(x: frame.midX + t.x * frame.width, y: frame.midY + t.y * frame.height)
        switch grip {
        case .body:
            t.x = round(t.x + (b.x - a.x) / frame.width, hold: 0.015, at: 0)
            t.y = round(t.y + (b.y - a.y) / frame.height, hold: 0.015, at: 0)
            t.x = min(max(t.x, -VideoTransform.maxOffset), VideoTransform.maxOffset)
            t.y = min(max(t.y, -VideoTransform.maxOffset), VideoTransform.maxOffset)
        case .rotation:
            // Clockwise seen, y going up.
            let turned = (atan2(a.y - centre.y, a.x - centre.x) - atan2(b.y - centre.y, b.x - centre.x)) * 180 / .pi
            var d = t.angle + turned.remainder(dividingBy: 360)
            let eighth = (d / 45).rounded() * 45
            d = !fine && abs(d - eighth) < 2 ? eighth : fine ? (d * 10).rounded() / 10 : d.rounded()
            while d > VideoTransform.maxAngle { d -= 360 }
            while d < -VideoTransform.maxAngle { d += 360 }
            t.angle = d
        case .corner(let sx, let sy), .side(let sx, let sy):
            // The pull, along the picture's own sides.
            let r = CGAffineTransform(rotationAngle: t.angle * .pi / 180)
            a = a.applying(r); b = b.applying(r)
            let dw = sx * (b.x - a.x) / (frame.width / 2), dh = sy * (b.y - a.y) / (frame.height / 2)
            let top = VideoTransform.maxZoom
            if case .corner = grip, isLocked {
                // Along the diagonal from the centre to the corner.
                let w = t.width * frame.width, h = t.height * frame.height
                let l2 = w * w + h * h
                let gain = l2 > 1e-6 ? (dw * frame.width * w + dh * frame.height * h) / l2 : (dw + dh) / 2
                let ratio = t.width > 1e-6 ? t.height / t.width : 1
                t.width = min(max(round(l2 > 1e-6 ? t.width * (1 + gain) : gain, hold: 0.02, at: 1), 0), top)
                t.height = t.width * ratio
            } else {
                if sx != 0 { t.width = min(max(round(t.width + dw, hold: 0.02, at: 1), 0), top) }
                if sy != 0 { t.height = min(max(round(t.height + dh, hold: 0.02, at: 1), 0), top) }
            }
        }
        return t
    }

    // MARK: Found in the picture shown

    /// The handles of the effect `id` in what shows (`layers`), in a `canvas` whose origin is bottom left. nil:
    /// it does not show, or it is off. `size`: that of a file, as seen.
    static func find(_ id: UUID, in layers: [VideoLayer], canvas: CGSize, size: (VideoLayer) -> CGSize?) -> VideoTransformHandles? {
        search(id, layers, canvas: canvas, outer: .identity, size: size)
    }

    private static func search(_ id: UUID, _ layers: [VideoLayer], canvas: CGSize, outer: CGAffineTransform,
                               size: (VideoLayer) -> CGSize?) -> VideoTransformHandles? {
        for l in layers.reversed() {
            guard let own = l.children != nil ? l.frame : size(l), own.width > 0, own.height > 0,
                  canvas.width > 0, canvas.height > 0 else { continue }
            let k = min(canvas.width / own.width, canvas.height / own.height)
            let w = own.width * k, h = own.height * k
            let frame = CGRect(x: (canvas.width - w) / 2, y: (canvas.height - h) / 2, width: w, height: h)
            func affine(_ all: [VideoEffect]) -> CGAffineTransform {
                all.reduce(.identity) { $0.concatenating(VideoTransform($1).affine(in: frame)) }
            }
            if let (e, following) = path(to: id, in: l.effects) {
                guard e.kind == .transform, e.isActive else { return nil }
                return VideoTransformHandles(frame: frame, transform: VideoTransform(e),
                                             after: affine(following).concatenating(outer), isLocked: e.proportions != nil)
            }
            if let children = l.children {
                let inner = CGAffineTransform(translationX: frame.minX, y: frame.minY)
                    .concatenating(affine(transforms(l.effects))).concatenating(outer)
                if let found = search(id, children, canvas: frame.size, outer: inner, size: size) { return found }
            }
        }
        return nil
    }

    private static func transforms(_ series: some Sequence<VideoEffect>) -> [VideoEffect] {
        series.filter { $0.kind == .transform && $0.isActive }
    }

    /// The effect, and the transforms the picture goes through after it.
    private static func path(to id: UUID, in series: [VideoEffect]) -> (VideoEffect, [VideoEffect])? {
        for (i, e) in series.enumerated() {
            let rest = transforms(series[(i + 1)...])
            if e.rack == nil, e.id == id { return (e, rest) }
            for v in e.rack?.voices ?? [] {
                if let (found, inner) = path(to: id, in: v) { return (found, inner + rest) }
            }
        }
        return nil
    }
}
