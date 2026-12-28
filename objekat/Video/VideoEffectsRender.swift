import CoreImage
import Foundation

// MARK: - The image effects, drawn (the synoptic's Image mode)
//
// Turns a layer's effect chain into the function `VideoComposer` applies to the fitted picture, and into the
// part of the tick signature that says when the picture must be redrawn. The chain is a TREE, the sound's
// shape (@see VideoEffect.rack): a series applies its entries in order; a parallel block feeds the same
// picture to each branch and MIXES the results by their weights — the image's sum is a weighted AVERAGE,
// since adding pictures would only burn them white. An empty branch is the dry picture (an empty branch of
// a sound is the dry sound); a muted branch weighs nothing; a block whose branches are all muted lets the
// picture through untouched. Built-in CoreImage filters only: no kernel to compile, the same on macOS 12
// and Intel — but for the datamosh, which remembers, and is drawn apart (@see VideoDatamosh.swift).

nonisolated enum VideoEffectsRender {

    /// True when something in the chain changes the picture.
    private static func isActive(_ chain: [VideoEffect]) -> Bool {
        VideoEffect.leaves(chain).contains { $0.isActive }
    }

    /// The function to apply, nil when no effect is active.
    static func processor(_ layer: VideoLayer, mosh: VideoMoshStore.Pass? = nil) -> (@Sendable (CIImage, CGRect) -> CIImage)? {
        let chain = layer.effects
        guard isActive(chain) else { return nil }
        let t = layer.time
        let memory = mosh.map { Memory(pass: $0, layer: layer) }
        let isGroup = layer.children != nil
        return { image, canvas in
            let place = Place(picture: image, canvas: canvas, isGroup: isGroup)
            let out = apply(chain, to: Flow(image: image), at: t, in: place, mosh: memory)
            return out.isPlaced ? out.image.cropped(to: canvas) : place.kept(out.image)
        }
    }

    /// Where a layer stands. Its effects draw in its own frame, until a Transform puts the picture somewhere in
    /// the canvas: those after it draw in the whole canvas, around it included.
    struct Place {
        var picture: CIImage
        var canvas: CGRect
        var isGroup: Bool

        /// Kept INSIDE the picture by its own alpha (source-in), not by a crop alone: CoreImage folds a crop
        /// into the colour kernels it follows, and a table that maps black to white (an inverted curve, an
        /// inverting LUT) then painted the whole canvas — the letterbox around the picture came out white.
        /// A group that is one image has no such edge: what its cards draw covers the whole frame.
        func kept(_ image: CIImage) -> CIImage {
            let inside = image.cropped(to: picture.extent)
            return isGroup ? inside
                : inside.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: picture])
        }
    }

    /// The picture on its way through the chain.
    struct Flow {
        var image: CIImage
        /// A Transform has put it in the canvas.
        var isPlaced = false
    }

    /// Those that recolour what is there, and never what is around it.
    private static let recolours: Set<VideoEffect.Kind> = [.color, .curves, .lut, .threshold, .grain]

    /// Where a datamosh finds its memory (@see VideoMoshStore). Without one it lets the picture through: the
    /// histogram of an effect placed after it reads the clean picture.
    struct Memory: Sendable {
        var pass: VideoMoshStore.Pass
        var layer: VideoLayer
    }

    /// Equal from one tick to the next while the drawn effects do not change (their settings, the blocks'
    /// weights, and the step in time of an animated effect).
    static func signature(_ layer: VideoLayer) -> UInt64 {
        var h = Hasher()
        hash(layer.effects, at: layer.time, into: &h)
        if !layer.mosh.isEmpty {
            h.combine(layer.mosh)
            h.combine(VideoMosh.step(layer.time, rate: VideoMosh.rate(layer.matter.nominalFPS)))
        }
        if !layer.shaderTime.isEmpty {
            h.combine(layer.shaderTime)
            h.combine(layer.tempo)
            h.combine(ShaderLibrary.shared.revision)
        }
        return UInt64(bitPattern: Int64(h.finalize()))
    }

    private static func hash(_ chain: [VideoEffect], at t: Double, into h: inout Hasher) {
        for e in chain {
            if let r = e.rack {
                h.combine(r.wetDb); h.combine(r.voiceMutes)
                for v in r.voices { h.combine(v.count); hash(v, at: t, into: &h) }
            } else if e.isActive {
                h.combine(e)
                if e.kind.isAnimated { h.combine(tick(e, at: t)) }
            }
        }
    }

    // MARK: The tree

    /// A series: its entries in order.
    static func apply(_ chain: [VideoEffect], to flow: Flow, at t: Double, in place: Place, mosh: Memory? = nil) -> Flow {
        let cards = mosh.map { m in VideoShader.joined(chain) { m.pass.canDraw($0) } } ?? chain
        return cards.reduce(flow) { step($1, $0, at: t, in: place, mosh: mosh) }
    }

    private static func step(_ e: VideoEffect, _ flow: Flow, at t: Double, in place: Place, mosh: Memory?) -> Flow {
        if let r = e.rack { return mix(r, input: flow, at: t, in: place, mosh: mosh) }
        guard e.isActive else { return flow }
        if e.kind == .transform { return transform(e, flow, in: place) }
        var out = flow
        out.image = draw(e, flow.image, at: t, mosh: mosh)
        if flow.isPlaced, recolours.contains(e.kind) {
            out.image = out.image.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: flow.image])
                .cropped(to: place.canvas)
        }
        return out
    }

    /// Moved, turned and resized about the centre of the picture's own frame, wherever an earlier one put it.
    private static func transform(_ e: VideoEffect, _ flow: Flow, in place: Place) -> Flow {
        let t = VideoTransform(e)
        let image = flow.isPlaced ? flow.image : place.kept(flow.image)
        let moved = t.isIdentity ? image : t.width < 1e-4 || t.height < 1e-4 ? nil
            : image.transformed(by: t.affine(in: place.picture.extent))
        // Laid on a clear canvas: what follows works in the canvas whatever the picture covers of it.
        let clear = CIImage(color: .clear).cropped(to: place.canvas)
        return Flow(image: (moved?.composited(over: clear) ?? clear).cropped(to: place.canvas), isPlaced: true)
    }

    /// The picture that ENTERS the effect `id` (what the curve editor draws its histogram from): the entries
    /// before it in its series, and in every series that leads to it. nil when the chain does not hold it.
    static func input(to id: UUID, in chain: [VideoEffect], from image: CIImage, at t: Double) -> CIImage? {
        entering(id, chain, Flow(image: image), at: t,
                 in: Place(picture: image, canvas: image.extent, isGroup: true))?.cropped(to: image.extent)
    }

    private static func entering(_ id: UUID, _ chain: [VideoEffect], _ flow: Flow, at t: Double, in place: Place) -> CIImage? {
        var flow = flow
        for e in chain {
            if e.id == id { return flow.image }
            for v in e.rack?.voices ?? [] {
                if let found = entering(id, v, flow, at: t, in: place) { return found }
            }
            flow = step(e, flow, at: t, in: place, mosh: nil)
        }
        return nil
    }

    /// A parallel block: every branch from the same picture, then their weighted average.
    private static func mix(_ r: VideoEffectRack, input: Flow, at t: Double, in place: Place, mosh: Memory?) -> Flow {
        let gains = ParallelVoices.paddedGains(r.wetDb, count: r.voices.count)
        let mutes = ParallelVoices.paddedMutes(r.voiceMutes, count: r.voices.count)
        let weights = r.voices.indices.map { i in mutes[i] ? 0 : pow(10, Double(gains[i]) / 20) }
        let total = weights.reduce(0, +)
        guard total > 0 else { return input }
        let parts = r.voices.indices.filter { weights[$0] > 0 }
            .map { ($0, apply(r.voices[$0], to: input, at: t, in: place, mosh: mosh)) }
        // One branch in the canvas, and the block is.
        let isPlaced = parts.contains { $0.1.isPlaced }
        var acc: CIImage? = nil
        for (i, flow) in parts {
            let image = isPlaced && !flow.isPlaced ? place.kept(flow.image) : flow.image
            let part = scaled(image, by: weights[i] / total)
            acc = acc.map { part.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: $0]) }
                ?? part
        }
        return Flow(image: (acc ?? input.image).cropped(to: isPlaced ? place.canvas : input.image.extent), isPlaced: isPlaced)
    }

    /// The picture at a share `k` of itself: its premultiplied values, alpha included, times `k`.
    /// `CIColorMatrix` works on UNPREMULTIPLIED colours: the alpha alone is scaled, the colours follow it.
    /// Scaling them too counted the share twice, and every mix came out darker than what it mixes.
    private static func scaled(_ image: CIImage, by k: Double) -> CIImage {
        guard abs(k - 1) > 1e-9 else { return image }
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: k)])
    }

    /// `processed` laid over `input` at `amount` (0 = the input, 1 = the processed picture).
    private static func blend(_ processed: CIImage, over input: CIImage, amount: Double) -> CIImage {
        let a = min(max(amount, 0), 1)
        if a >= 0.999 { return processed }
        return scaled(processed, by: a).composited(over: input)
    }

    private static func draw(_ e: VideoEffect, _ img: CIImage, at t: Double, mosh: Memory?) -> CIImage {
        let frame = img.extent
        guard frame.width > 0, frame.height > 0 else { return img }
        switch e.kind {
        case .glitch:    return glitch(img, e, tick: tick(e, at: t))
        case .blur:      return blur(img, e)
        case .color:     return color(img, e)
        case .pixelate:  return pixelate(img, e)
        case .threshold: return threshold(img, e)
        case .mirror:    return mirror(img, e)
        case .grain:     return grain(img, e, tick: tick(e, at: t))
        case .curves:    return curves(img, e)
        case .lut:       return lut(img, e)
        case .vignette:  return vignette(img, e)
        case .transform: return img       // @see step
        case .datamosh, .shader: return mosh.map { $0.pass.draw(e, img, layer: $0.layer) } ?? img
        }
    }

    /// A value of `e`, clamped to 0…1.
    private static func v(_ e: VideoEffect, _ key: String) -> Double { min(max(e.value(key), 0), 1) }

    // MARK: Blur, colour, pixelate, threshold, mirror, grain

    /// Gaussian blur, up to 6 % of the picture's shorter side (the edges held, never darkened).
    private static func blur(_ input: CIImage, _ e: VideoEffect) -> CIImage {
        let f = input.extent
        let radius = v(e, "amount") * 0.06 * min(f.width, f.height)
        return input.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: f)
    }

    /// Exposure ±2 EV, saturation 0…2, hue rotated by a full turn — each centred where it does nothing.
    private static func color(_ input: CIImage, _ e: VideoEffect) -> CIImage {
        var out = input
        let ev = (v(e, "exposure") - 0.5) * 4
        if abs(ev) > 1e-3 { out = out.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: ev]) }
        let sat = v(e, "saturation") * 2
        if abs(sat - 1) > 1e-3 { out = out.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: sat]) }
        let hue = v(e, "hue")
        if hue > 1e-3, hue < 0.999 { out = out.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: hue * 2 * .pi]) }
        return out
    }

    /// Square cells, up to 8 % of the picture's longer side.
    private static func pixelate(_ input: CIImage, _ e: VideoEffect) -> CIImage {
        let f = input.extent
        let scale = max(1, v(e, "amount") * 0.08 * max(f.width, f.height))
        return input.clampedToExtent()
            .applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: scale,
                                                         kCIInputCenterKey: CIVector(x: f.midX, y: f.midY)])
            .cropped(to: f)
    }

    /// Black and white at `level`, `invert` mixing the negative in, the whole laid over the picture at `amount`.
    private static func threshold(_ input: CIImage, _ e: VideoEffect) -> CIImage {
        var out = input.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": v(e, "level")])
        let inv = v(e, "invert")
        if inv > 1e-3 { out = blend(out.applyingFilter("CIColorInvert"), over: out, amount: inv) }
        return blend(out.cropped(to: input.extent), over: input, amount: v(e, "amount"))
    }

    /// `segments` at zero: the left half mirrored onto the right; above, a kaleidoscope of 2…12 segments
    /// turned by `angle`. Laid over the picture at `amount`.
    private static func mirror(_ input: CIImage, _ e: VideoEffect) -> CIImage {
        let f = input.extent
        let seg = v(e, "segments")
        let out: CIImage
        if seg < 0.05 {
            let left = input.cropped(to: CGRect(x: f.minX, y: f.minY, width: f.width / 2, height: f.height))
            let flipped = left.transformed(by: CGAffineTransform(translationX: 2 * f.midX, y: 0).scaledBy(x: -1, y: 1))
            out = flipped.composited(over: left)
        } else {
            let count = 2 + Int((seg * 10).rounded())
            out = input.clampedToExtent()
                .applyingFilter("CIKaleidoscope", parameters: ["inputCount": count,
                                                               kCIInputCenterKey: CIVector(x: f.midX, y: f.midY),
                                                               kCIInputAngleKey: v(e, "angle") * 2 * .pi])
        }
        return blend(out.cropped(to: f), over: input, amount: v(e, "amount"))
    }

    /// Film grain: grey noise laid in overlay, redrawn 24 times a second, its grain 1…5 px (`size`).
    private static func grain(_ input: CIImage, _ e: VideoEffect, tick: Int64) -> CIImage {
        let f = input.extent
        var rng = Rng(UInt64(bitPattern: tick) ^ seed(e))
        let k = 1 + 4 * v(e, "size")
        guard let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { return input }
        let grey = noise
            .transformed(by: CGAffineTransform(translationX: rng.next() * 4096, y: rng.next() * 4096))
            .transformed(by: CGAffineTransform(scaleX: k, y: k))
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
            .cropped(to: f)
        let laid = grey.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: input])
        return blend(laid.cropped(to: f), over: input, amount: v(e, "amount") * 0.6)
    }

    // MARK: Vignette

    /// The corners darkened (`light` under 0.5) or whitened (over), and blurred (`blur`) — one mask for both.
    private static func vignette(_ input: CIImage, _ e: VideoEffect) -> CIImage {
        let f = input.extent
        guard v(e, "size") > 0.001, let mask = cornerMask(f, size: v(e, "size"), softness: v(e, "softness"))
        else { return input }
        var out = input
        // Up to 6 % of the shorter side, as the blur effect.
        let radius = v(e, "blur") * 0.06 * min(f.width, f.height)
        if radius >= 0.5 {
            out = out.clampedToExtent()
                .applyingFilter("CIMaskedVariableBlur", parameters: ["inputMask": mask.clampedToExtent(),
                                                                     kCIInputRadiusKey: radius])
                .cropped(to: f)
        }
        let light = (v(e, "light") - 0.5) * 2
        if abs(light) > 0.002 {
            let c: CGFloat = light > 0 ? 1 : 0
            // A mask, not a picture: its grey and its alpha both carry the strength.
            let k = abs(light)
            let veil = mask.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: k)])
            out = CIImage(color: CIColor(red: c, green: c, blue: c)).cropped(to: f)
                .applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: out,
                                                                "inputMaskImage": veil])
        }
        return out.cropped(to: f)
    }

    /// Grey mask, 0 in the middle, 1 in the corners. An ellipse of the picture's own shape: at distance 1 it
    /// touches the middle of the edges, at √2 the corners. `size` brings its start in from the corners,
    /// `softness` widens the ramp that leads to full strength there.
    private static func cornerMask(_ f: CGRect, size: Double, softness: Double) -> CIImage? {
        let corner = 2.0.squareRoot()
        let start = corner - 1.1 * size
        let end = start + 0.02 + (corner - start) * softness
        // Drawn as a circle on a square of side 2000, then stretched onto the picture.
        let unit = 1000.0
        guard let gradient = CIFilter(name: "CIRadialGradient", parameters: [
            kCIInputCenterKey: CIVector(x: 0, y: 0),
            "inputRadius0": start * unit, "inputRadius1": end * unit,
            "inputColor0": CIColor(red: 0, green: 0, blue: 0),
            "inputColor1": CIColor(red: 1, green: 1, blue: 1)])?.outputImage else { return nil }
        let toFrame = CGAffineTransform(translationX: f.midX, y: f.midY)
            .scaledBy(x: f.width / (2 * unit), y: f.height / (2 * unit))
        return gradient.transformed(by: toFrame).cropped(to: f)
    }

    // MARK: Curves, LUT

    /// The sRGB space the grading is done in: curves and LUTs are written for ENCODED values (what an eye
    /// reads), never for the linear working space.
    private static let encoded = CGColorSpace(name: CGColorSpace.sRGB)!

    /// `grade` applied to the picture's encoded values, laid over it at `amount`.
    private static func graded(_ input: CIImage, amount: Double, _ grade: (CIImage) -> CIImage) -> CIImage {
        let f = input.extent
        guard let enc = input.matchedFromWorkingSpace(to: encoded) else { return input }
        let out = grade(enc).matchedToWorkingSpace(from: encoded) ?? input
        return blend(out.cropped(to: f), over: input, amount: amount)
    }

    /// The four curves (each channel, then the master over it), as one per-channel table of 256 entries.
    private static func curves(_ input: CIImage, _ e: VideoEffect) -> CIImage {
        let table = (e.curves ?? .identity).table(count: 256)
        let data = table.withUnsafeBufferPointer { Data(buffer: $0) }
        return graded(input, amount: v(e, "amount")) { img in
            img.applyingFilter("CIColorCurves", parameters: ["inputCurvesData": data,
                                                             "inputCurvesDomain": CIVector(x: 0, y: 1)])
        }
    }

    /// The chosen table, as a colour cube; the dry picture when none can be had.
    private static func lut(_ input: CIImage, _ e: VideoEffect) -> CIImage {
        guard let p = VideoLUTStore.shared.prepared(e.lut) else { return input }
        return graded(input, amount: v(e, "amount")) { img in
            var src = img
            if p.domainMin != [0, 0, 0] || p.domainMax != [1, 1, 1] {
                // The file's domain brought onto 0…1: x → (x − min) / (max − min), per channel.
                let k = (0..<3).map { CGFloat(1 / (p.domainMax[$0] - p.domainMin[$0])) }
                let b = (0..<3).map { -CGFloat(p.domainMin[$0]) * k[$0] }
                src = src.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: k[0], y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: k[1], z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: k[2], w: 0),
                    "inputBiasVector": CIVector(x: b[0], y: b[1], z: b[2], w: 0)])
            }
            return src.applyingFilter("CIColorCube", parameters: ["inputCubeDimension": p.size,
                                                                  "inputCubeData": p.data])
        }
    }

    // MARK: Glitch

    /// The step of time an animated effect draws at: the glitch `2…30` times a second (`rate`), the grain 24.
    private static func tick(_ e: VideoEffect, at t: Double) -> Int64 {
        let perSecond = e.kind == .grain ? 24 : 2 + 28 * min(max(e.value("rate"), 0), 1)
        return Int64((t * perSecond).rounded(.down))
    }

    /// The effect's own seed: two glitches of one chain do not draw the same bands.
    private static func seed(_ e: VideoEffect) -> UInt64 {
        e.id.uuidString.utf8.reduce(UInt64(0xCBF2_9CE4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
    }

    /// A small deterministic generator: the same instant gives the same picture (preview, still, export).
    private struct Rng {
        var state: UInt64
        init(_ seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
        mutating func next() -> Double {
            state = state &+ 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            return Double(z >> 11) / Double(1 << 53)
        }
    }

    private static func glitch(_ input: CIImage, _ e: VideoEffect, tick: Int64) -> CIImage {
        let frame = input.extent
        guard frame.width > 0, frame.height > 0 else { return input }
        let amount = min(max(e.value("amount"), 0), 1)
        let split = min(max(e.value("rgbSplit"), 0), 1)
        let slices = min(max(e.value("slices"), 0), 1)
        let lines = min(max(e.value("scanlines"), 0), 1)
        var rng = Rng(UInt64(bitPattern: tick) ^ seed(e))
        // Bursts: most steps are calm, some are strong — more of them as the amount rises.
        let burst = rng.next() < 0.25 + 0.6 * amount ? 1.0 : 0.2
        let k = amount * burst
        var out = input

        // RGB split: red and blue pulled apart horizontally, recombined by a per-channel maximum.
        let dx = (rng.next() * 2 - 1) * split * k * 0.04 * frame.width
        if abs(dx) >= 0.5 {
            func channel(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, shift: CGFloat) -> CIImage {
                input.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
                .transformed(by: CGAffineTransform(translationX: shift, y: 0))
                .cropped(to: frame)
            }
            let red = channel(1, 0, 0, shift: dx)
            let green = channel(0, 1, 0, shift: 0)
            let blue = channel(0, 0, 1, shift: -dx)
            out = red.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: green])
                     .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: blue])
        }

        // Slices: horizontal bands of the picture shifted sideways.
        let bands = Int((slices * k * 10).rounded())
        if bands > 0 {
            let source = out
            for _ in 0..<bands {
                let h = max(2, (0.01 + rng.next() * 0.1) * frame.height)
                let y = frame.minY + rng.next() * (frame.height - h)
                let shift = (rng.next() * 2 - 1) * slices * 0.2 * frame.width
                let band = CGRect(x: frame.minX, y: y, width: frame.width, height: h)
                out = source.cropped(to: band)
                    .transformed(by: CGAffineTransform(translationX: shift, y: 0))
                    .cropped(to: band)
                    .composited(over: out)
            }
        }

        // Scanlines: one dark line every 3 pixels.
        if lines > 0.001 {
            let alpha = lines * (0.25 + 0.5 * amount)
            let stripes = CIFilter(name: "CIStripesGenerator", parameters: [
                "inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: alpha),
                "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0),
                "inputWidth": 1.5,
                "inputSharpness": 1])?.outputImage?
                .transformed(by: CGAffineTransform(rotationAngle: .pi / 2))
                .cropped(to: frame)
            if let stripes { out = stripes.composited(over: out) }
        }
        return out.cropped(to: frame)
    }
}
