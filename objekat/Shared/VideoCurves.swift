import Foundation

// MARK: - Colour curves and LUTs of the image effects (data and arithmetic, no CoreImage)
//
// The two effects whose settings are not 0…1 knobs: `curves` carries points, `lut` names a table. Their
// knob (`amount`, the mix with the dry picture) stays an ordinary parameter, automated like any other; the
// points and the table are SETTINGS of the effect, saved with it and undone with it, never automated (an
// EQ's band shape is not automated either, only its gains). PURE: compiled alone by
// `tools/test_video_curves_lut.swift`.

/// One point of a colour curve: input → output, both 0…1 (encoded values, as an eye reads them).
nonisolated struct VideoCurvePoint: Codable, Equatable, Hashable, Sendable {
    var x: Double
    var y: Double
}

/// The four curves of the « Curves » effect: the RGB master, then one per channel. A channel's curve is
/// applied first, the master over it (the same order as every colour grading tool: the master is the
/// overall contrast, the channels the balance under it).
nonisolated struct VideoCurveSet: Codable, Equatable, Hashable, Sendable {
    nonisolated enum Channel: String, CaseIterable, Sendable { case master, red, green, blue }

    static let line: [VideoCurvePoint] = [VideoCurvePoint(x: 0, y: 0), VideoCurvePoint(x: 1, y: 1)]

    var master: [VideoCurvePoint] = VideoCurveSet.line
    var red: [VideoCurvePoint] = VideoCurveSet.line
    var green: [VideoCurvePoint] = VideoCurveSet.line
    var blue: [VideoCurvePoint] = VideoCurveSet.line

    static let identity = VideoCurveSet()

    subscript(_ c: Channel) -> [VideoCurvePoint] {
        get {
            switch c { case .master: return master; case .red: return red
                       case .green: return green; case .blue: return blue }
        }
        set {
            let v = VideoCurveMath.normalized(newValue)
            switch c { case .master: master = v; case .red: red = v
                       case .green: green = v; case .blue: blue = v }
        }
    }

    /// Every curve is the straight line: the effect draws nothing.
    var isIdentity: Bool {
        Channel.allCases.allSatisfy { VideoCurveMath.isLine(self[$0]) }
    }

    /// The per-channel tables, `count` entries each from 0 to 1, master applied over the channel —
    /// what `CIColorCurves` takes, interleaved R G B.
    func table(count: Int = 256) -> [Float] {
        let n = max(2, count)
        var out: [Float] = []
        out.reserveCapacity(n * 3)
        for i in 0..<n {
            let x = Double(i) / Double(n - 1)
            for ch in [red, green, blue] {
                let y = VideoCurveMath.value(at: VideoCurveMath.value(at: x, in: ch), in: master)
                out.append(Float(min(max(y, 0), 1)))
            }
        }
        return out
    }
}

/// Monotone cubic interpolation (Fritsch–Carlson) through the points: smooth like the curves of every
/// grading tool, and never overshooting between two points (a natural spline bulges past 0 and 1, which
/// then has to be clipped — a curve one cannot see).
nonisolated enum VideoCurveMath {

    /// The points sorted by x, clamped to 0…1, two points never sharing an x, at least two points.
    static func normalized(_ pts: [VideoCurvePoint]) -> [VideoCurvePoint] {
        var s = pts.map { VideoCurvePoint(x: min(max($0.x, 0), 1), y: min(max($0.y, 0), 1)) }
            .sorted { $0.x < $1.x }
        var out: [VideoCurvePoint] = []
        for p in s where out.last.map({ p.x - $0.x > 1e-4 }) ?? true { out.append(p) }
        s = out
        if s.isEmpty { return VideoCurveSet.line }
        if s.count == 1 { return [VideoCurvePoint(x: 0, y: s[0].y), VideoCurvePoint(x: 1, y: s[0].y)] }
        return s
    }

    static func isLine(_ pts: [VideoCurvePoint]) -> Bool {
        pts.allSatisfy { abs($0.x - $0.y) < 1e-4 }
            && (pts.first?.x ?? 0) < 1e-4 && (pts.last?.x ?? 1) > 1 - 1e-4
    }

    /// The curve's value at `x` (flat before the first point and after the last).
    static func value(at x: Double, in raw: [VideoCurvePoint]) -> Double {
        let p = raw.count >= 2 && zip(raw, raw.dropFirst()).allSatisfy({ $0.x < $1.x }) ? raw : normalized(raw)
        guard let first = p.first, let last = p.last else { return x }
        if x <= first.x { return first.y }
        if x >= last.x { return last.y }
        let m = tangents(p)
        var k = 0
        while k < p.count - 2 && x > p[k + 1].x { k += 1 }
        let h = p[k + 1].x - p[k].x
        let t = (x - p[k].x) / h
        let t2 = t * t, t3 = t2 * t
        let y = (2 * t3 - 3 * t2 + 1) * p[k].y + (t3 - 2 * t2 + t) * h * m[k]
              + (-2 * t3 + 3 * t2) * p[k + 1].y + (t3 - t2) * h * m[k + 1]
        return min(max(y, 0), 1)
    }

    /// The tangents at the points, limited so that each segment stays monotone.
    private static func tangents(_ p: [VideoCurvePoint]) -> [Double] {
        let n = p.count
        var d = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) { d[i] = (p[i + 1].y - p[i].y) / (p[i + 1].x - p[i].x) }
        var m = [Double](repeating: 0, count: n)
        m[0] = d[0]; m[n - 1] = d[n - 2]
        if n > 2 { for i in 1..<(n - 1) { m[i] = d[i - 1] * d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2 } }
        for i in 0..<(n - 1) {
            if abs(d[i]) < 1e-12 { m[i] = 0; m[i + 1] = 0; continue }
            let a = m[i] / d[i], b = m[i + 1] / d[i]
            let s = a * a + b * b
            if s > 9 {
                let t = 3 / s.squareRoot()
                m[i] = t * a * d[i]; m[i + 1] = t * b * d[i]
            }
        }
        return m
    }
}

// MARK: - LUTs

/// The table a « LUT » effect applies: one of the app's own looks, or a `.cube` file. A file kept in the
/// project folder is stored RELATIVE to it, like a sound (@see ProjectPaths.rewritingClipPaths).
nonisolated struct VideoLUTRef: Codable, Equatable, Hashable, Sendable {
    /// A built-in look (`VideoLUTLook.rawValue`), or nil.
    var builtin: String? = nil
    /// A `.cube` file, or nil.
    var path: String? = nil

    static func look(_ l: VideoLUTLook) -> VideoLUTRef { VideoLUTRef(builtin: l.rawValue) }
    static func file(_ p: String) -> VideoLUTRef { VideoLUTRef(path: p) }

    var isEmpty: Bool { builtin == nil && path == nil }
}

/// The app's own looks: written here as colour functions, made into a table at first use — no file, no
/// licence. Each is a plain grade on encoded values (0…1), the common looks of a grading tool's shelf.
nonisolated enum VideoLUTLook: String, CaseIterable, Sendable {
    case tealOrange, blackWhite, warm, cool, faded, contrast, bleach, vintage

    var labelKey: String { "video.fx.lut.look.\(rawValue)" }

    /// The look applied to one colour.
    func apply(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        func clamp(_ v: Double) -> Double { min(max(v, 0), 1) }
        func luma(_ r: Double, _ g: Double, _ b: Double) -> Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
        func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
        /// A gentle S around 0.5, `k` = strength.
        func s(_ v: Double, _ k: Double) -> Double {
            let c = v - 0.5
            return clamp(0.5 + c * (1 + k) - 4 * k * c * c * c)
        }
        let y = luma(r, g, b)
        switch self {
        case .tealOrange:
            // Shadows towards teal, skin and highlights towards orange, a little contrast.
            let w = clamp((y - 0.15) / 0.7)            // 0 in the shadows → 1 in the highlights
            let teal = (-0.06, 0.03, 0.09), orange = (0.10, 0.02, -0.10)
            let dr = mix(teal.0, orange.0, w), dg = mix(teal.1, orange.1, w), db = mix(teal.2, orange.2, w)
            return (s(clamp(r + dr), 0.25), s(clamp(g + dg), 0.25), s(clamp(b + db), 0.25))
        case .blackWhite:
            let v = s(clamp(0.30 * r + 0.59 * g + 0.11 * b), 0.2)
            return (v, v, v)
        case .warm:
            return (clamp(r * 1.06 + 0.02), clamp(g * 1.01 + 0.005), clamp(b * 0.88))
        case .cool:
            return (clamp(r * 0.90), clamp(g * 0.99 + 0.005), clamp(b * 1.07 + 0.02))
        case .faded:
            // Lifted blacks, lowered whites, a touch less saturation, a hint of warmth: film stock printed soft.
            func f(_ v: Double) -> Double { 0.08 + v * 0.84 }
            let sat = 0.8
            return (clamp(f(mix(y, r, sat)) + 0.01), clamp(f(mix(y, g, sat))), clamp(f(mix(y, b, sat)) - 0.01))
        case .contrast:
            return (s(r, 0.6), s(g, 0.6), s(b, 0.6))
        case .bleach:
            // Bleach bypass: half the colour gone, the contrast up.
            return (s(mix(y, r, 0.5), 0.5), s(mix(y, g, 0.5), 0.5), s(mix(y, b, 0.5), 0.5))
        case .vintage:
            // Faded greens, yellowed highlights, crushed blue in the shadows.
            return (clamp(0.06 + r * 0.90 + 0.04 * y), clamp(0.04 + g * 0.86), clamp(0.10 + b * 0.70))
        }
    }

    /// The look as a cube of `size`³ entries.
    func cube(size: Int = 33) -> VideoLUTCube {
        var data = [Float]()
        data.reserveCapacity(size * size * size * 3)
        let d = Double(size - 1)
        for bi in 0..<size {
            for gi in 0..<size {
                for ri in 0..<size {
                    let (r, g, b) = apply(Double(ri) / d, Double(gi) / d, Double(bi) / d)
                    data.append(Float(r)); data.append(Float(g)); data.append(Float(b))
                }
            }
        }
        return VideoLUTCube(size: size, rgb: data)
    }
}

/// A 3D table: `size`³ RGB entries, red varying fastest (the `.cube` order, and CoreImage's).
nonisolated struct VideoLUTCube: Equatable, Sendable {
    var size: Int
    var rgb: [Float]
    var domainMin: [Float] = [0, 0, 0]
    var domainMax: [Float] = [1, 1, 1]

    /// The cube resampled (trilinear) to `n`³ — CoreImage takes at most 64.
    func resampled(to n: Int) -> VideoLUTCube {
        guard n != size, size >= 2, n >= 2 else { return self }
        func at(_ r: Int, _ g: Int, _ b: Int, _ c: Int) -> Float { rgb[((b * size + g) * size + r) * 3 + c] }
        var out = [Float](); out.reserveCapacity(n * n * n * 3)
        let k = Double(size - 1) / Double(n - 1)
        for bi in 0..<n { for gi in 0..<n { for ri in 0..<n {
            let fr = Double(ri) * k, fg = Double(gi) * k, fb = Double(bi) * k
            let r0 = min(Int(fr), size - 2), g0 = min(Int(fg), size - 2), b0 = min(Int(fb), size - 2)
            let tr = Float(fr - Double(r0)), tg = Float(fg - Double(g0)), tb = Float(fb - Double(b0))
            for c in 0..<3 {
                func l(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
                let c00 = l(at(r0, g0, b0, c), at(r0 + 1, g0, b0, c), tr)
                let c10 = l(at(r0, g0 + 1, b0, c), at(r0 + 1, g0 + 1, b0, c), tr)
                let c01 = l(at(r0, g0, b0 + 1, c), at(r0 + 1, g0, b0 + 1, c), tr)
                let c11 = l(at(r0, g0 + 1, b0 + 1, c), at(r0 + 1, g0 + 1, b0 + 1, c), tr)
                out.append(l(l(c00, c10, tg), l(c01, c11, tg), tb))
            }
        } } }
        return VideoLUTCube(size: n, rgb: out, domainMin: domainMin, domainMax: domainMax)
    }

    /// RGBA float32, alpha 1 — `CIColorCube`'s `inputCubeData`.
    var rgbaData: Data {
        var a = [Float](); a.reserveCapacity(size * size * size * 4)
        var i = 0
        while i + 2 < rgb.count {
            a.append(rgb[i]); a.append(rgb[i + 1]); a.append(rgb[i + 2]); a.append(1)
            i += 3
        }
        return a.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}

/// Reads an Adobe / Resolve `.cube` file: 3D (`LUT_3D_SIZE`) or 1D (`LUT_1D_SIZE`, made into a cube),
/// `DOMAIN_MIN` / `DOMAIN_MAX`, comments and `TITLE` skipped.
nonisolated enum VideoCubeParser {
    struct Failure: Error, Equatable { var reason: String }

    static func parse(_ text: String) throws -> VideoLUTCube {
        var size3 = 0, size1 = 0
        var dmin: [Float] = [0, 0, 0], dmax: [Float] = [1, 1, 1]
        var values: [Float] = []
        for raw in text.split(whereSeparator: { $0.isNewline }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let head = parts.first else { continue }
            if let f = Float(head) {
                guard parts.count >= 3, let g = Float(parts[1]), let b = Float(parts[2]) else {
                    throw Failure(reason: "bad data line: \(line)")
                }
                values.append(f); values.append(g); values.append(b)
                continue
            }
            switch head.uppercased() {
            case "LUT_3D_SIZE": size3 = Int(parts.dropFirst().first ?? "") ?? 0
            case "LUT_1D_SIZE": size1 = Int(parts.dropFirst().first ?? "") ?? 0
            case "DOMAIN_MIN": dmin = parts.dropFirst().compactMap { Float($0) }
            case "DOMAIN_MAX": dmax = parts.dropFirst().compactMap { Float($0) }
            default: continue   // TITLE, LUT_3D_INPUT_RANGE and other keywords
            }
        }
        guard dmin.count == 3, dmax.count == 3, zip(dmin, dmax).allSatisfy({ $0 < $1 }) else {
            throw Failure(reason: "bad domain")
        }
        if size3 > 0 {
            guard (2...256).contains(size3) else { throw Failure(reason: "bad LUT_3D_SIZE \(size3)") }
            guard values.count == size3 * size3 * size3 * 3 else {
                throw Failure(reason: "expected \(size3 * size3 * size3) entries, found \(values.count / 3)")
            }
            return VideoLUTCube(size: size3, rgb: values, domainMin: dmin, domainMax: dmax)
        }
        if size1 > 0 {
            guard (2...65536).contains(size1), values.count == size1 * 3 else { throw Failure(reason: "bad 1D table") }
            let n = 33
            func lookup(_ x: Double, _ c: Int) -> Float {
                let f = x * Double(size1 - 1)
                let i = min(Int(f), size1 - 2)
                let t = Float(f - Double(i))
                return values[i * 3 + c] + (values[(i + 1) * 3 + c] - values[i * 3 + c]) * t
            }
            var rgb = [Float](); rgb.reserveCapacity(n * n * n * 3)
            for bi in 0..<n { for gi in 0..<n { for ri in 0..<n {
                rgb.append(lookup(Double(ri) / Double(n - 1), 0))
                rgb.append(lookup(Double(gi) / Double(n - 1), 1))
                rgb.append(lookup(Double(bi) / Double(n - 1), 2))
            } } }
            return VideoLUTCube(size: n, rgb: rgb, domainMin: dmin, domainMax: dmax)
        }
        throw Failure(reason: "no LUT_3D_SIZE nor LUT_1D_SIZE")
    }
}
