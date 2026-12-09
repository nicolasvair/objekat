import CoreImage
import Foundation

// MARK: - The image effects, drawn (the synoptic's Image mode)
//
// Turns a layer's `VideoEffect`s into the function `VideoComposer` applies to the fitted picture, and
// into the part of the tick signature that says when the picture must be redrawn. Built-in CoreImage
// filters only: no kernel to compile, the same on macOS 12 and Intel.

nonisolated enum VideoEffectsRender {

    /// The effects of `layer` that do something, or nil.
    private static func active(_ layer: VideoLayer) -> [VideoEffect] {
        layer.effects.filter { $0.isEnabled && $0.value("amount") > 0.001 }
    }

    /// The function to apply, nil when no effect is active.
    static func processor(_ layer: VideoLayer) -> (@Sendable (CIImage) -> CIImage)? {
        let effects = active(layer)
        guard !effects.isEmpty else { return nil }
        let t = layer.time
        return { image in
            effects.reduce(image) { img, e in
                switch e.kind {
                case .glitch: return glitch(img, e, tick: tick(e, at: t))
                }
            }
        }
    }

    /// Equal from one tick to the next while the drawn effects do not change (their settings, and the
    /// glitch's step in time).
    static func signature(_ layer: VideoLayer) -> UInt64 {
        var h = Hasher()
        for e in active(layer) {
            h.combine(e)
            h.combine(tick(e, at: layer.time))
        }
        return UInt64(bitPattern: Int64(h.finalize()))
    }

    // MARK: Glitch

    /// The glitch redraws `2…30` times a second (`rate`), a step of time held between two draws.
    private static func tick(_ e: VideoEffect, at t: Double) -> Int64 {
        let perSecond = 2 + 28 * min(max(e.value("rate"), 0), 1)
        return Int64((t * perSecond).rounded(.down))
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
        let idSeed = e.id.uuidString.utf8.reduce(UInt64(0xCBF2_9CE4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
        var rng = Rng(UInt64(bitPattern: tick) ^ idSeed)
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
