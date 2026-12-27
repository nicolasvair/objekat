import Foundation
import CoreImage
import CoreVideo
import Metal
import ImageIO
import UniformTypeIdentifiers

// MARK: - The picture graph (plan-video §4.5, §6.1): ONE composition for the preview and the stills
//
// The preview's display link and `video.render_frame` draw through THIS object and no other: the
// same CoreImage graph, the same fit, the same orientation, the same colour space. That is what makes
// a still taken headless a proof of what the window shows, and what will make the export (V6) able to
// claim "pixel preview = pixel export".
//
// What V0 measured and this honours: a single `CIContext` on the Metal queue with
// `cacheIntermediates = false`; the layers composed BOTTOM first; CoreImage renders into a texture
// UPSIDE DOWN, so the finished image is flipped once, here, and nowhere else. That holds for a texture
// WE made, and only for one: the preview composes into such a texture and copies it onto the drawable
// (`encode(_:intoDrawable:commandBuffer:)`), never into the drawable itself.
//
// OPACITY (Q6, fades of the picture objects) is honoured here and nowhere else, in the ENCODED space
// (sRGB numbers, what an editor's dissolve does: a mid-grey 128 at 0.5 over black is 64) and not in
// CoreImage's linear working space (which would give ~93): the layers are brought to the encoded
// values (`matchedFromWorkingSpace`), mixed there, and brought back for the context's own output
// conversion — so colours and scale stay as V0 measured, only the weighting of the mix is chosen.
// Two layers whose opacities sum to 1 or less — a CROSSFADE — are ADDED, each weighted by its own
// opacity: the weights sum to 1 over the whole zone and the picture never dips towards black (a plain
// "over" of two partial layers would leave 25 % of black at mid-fade). Past 1 it is the ordinary "over",
// the layer behind weighted so that its share stays what its own opacity says.

nonisolated final class VideoComposer: @unchecked Sendable {

    /// One layer to draw: the decoded frame of a file, the orientation its track asks for, its opacity.
    struct Input {
        /// nil for a group that is one image: `content` then.
        var buffer: CVPixelBuffer?
        var orientation: CGImagePropertyOrientation
        var opacity: Double
        /// The image effects, applied to the layer once fitted in the canvas (given with it), before its
        /// opacity (@see VideoEffectsRender). nil = shown dry.
        var process: (@Sendable (CIImage, CGRect) -> CIImage)? = nil
        /// What a group that is one image holds, BOTTOM first, laid over nothing in a `frame` (@see VideoLayer).
        var content: [Input] = []
        var frame = VideoObjectIndex.defaultFrame
        /// Mixed with the input just behind it before both are laid (@see VideoLayer.mixesBehind).
        var mixesBehind = false
    }

    /// A frame read for a layer. `isBehind`: the player has not caught up after a jump.
    typealias Source = (buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, isBehind: Bool)

    /// The inputs of `layers`, their frames given by `read`: the ONE way from the resolver's answer to a
    /// composition. A picture whose frame is missing is left out; a group stays, drawn with what it has.
    static func inputs(_ layers: [VideoLayer], mosh: VideoMoshStore.Pass?, read: (VideoLayer) -> Source?) -> [Input] {
        func input(_ l: VideoLayer) -> (Input, isBehind: Bool)? {
            if let children = l.children {
                let made = children.compactMap(input)
                let isBehind = made.contains { $0.isBehind }
                return (Input(buffer: nil, orientation: .up, opacity: l.opacity,
                              process: VideoEffectsRender.processor(l, mosh: isBehind ? mosh?.holding : mosh),
                              content: made.map(\.0), frame: l.frame, mixesBehind: l.mixesBehind), isBehind)
            }
            guard let s = read(l) else { return nil }
            return (Input(buffer: s.buffer, orientation: s.orientation, opacity: l.opacity,
                          process: VideoEffectsRender.processor(l, mosh: s.isBehind ? mosh?.holding : mosh),
                          mixesBehind: l.mixesBehind), s.isBehind)
        }
        return layers.compactMap { input($0)?.0 }
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    let context: CIContext
    /// Tagged sRGB on the way out, as V0 measured it (the error against a CPU LUT stayed under 0.6/255).
    let colorSpace: CGColorSpace

    init?() {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue(),
              let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        device = d
        queue = q
        colorSpace = cs
        context = CIContext(mtlCommandQueue: q, options: [.cacheIntermediates: false])
    }

    /// A layer fitted (aspect kept) and centred in the canvas, then brought to the ENCODED values the
    /// mix is done in, its alpha scaled by `opacity`.
    private func fitted(_ input: Input, size: CGSize, opacity: Double) -> CIImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        var img: CIImage
        if let buffer = input.buffer {
            img = CIImage(cvPixelBuffer: buffer).oriented(input.orientation)
            let e = img.extent
            guard e.width > 0, e.height > 0 else { return nil }
            let s = min(size.width / e.width, size.height / e.height)
            let w = e.width * s, h = e.height * s
            img = img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
                     .transformed(by: CGAffineTransform(scaleX: s, y: s))
                     .transformed(by: CGAffineTransform(translationX: (size.width - w) / 2,
                                                        y: (size.height - h) / 2))
        } else {
            guard let content = content(of: input, size: size) else { return nil }
            img = content
        }
        if let process = input.process {
            img = process(img, CGRect(origin: .zero, size: size))
        }
        img = img.matchedFromWorkingSpace(to: colorSpace) ?? img
        if opacity < 0.999 {
            img = img.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(max(0, opacity)))])
        }
        return img
    }

    /// What a group holds, in the export's frame fitted in the canvas: transparent where it holds nothing.
    /// The picture its effects receive. In the working space, like a decoded frame.
    func content(of input: Input, size: CGSize) -> CIImage? {
        guard input.frame.width > 0, input.frame.height > 0 else { return nil }
        let s = min(size.width / input.frame.width, size.height / input.frame.height)
        let w = max(1, (input.frame.width * s).rounded()), h = max(1, (input.frame.height * s).rounded())
        let clear = CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        let laid = input.content.isEmpty ? clear : lay(input.content, over: clear, size: CGSize(width: w, height: h))
        return (laid.matchedToWorkingSpace(from: colorSpace) ?? laid).cropped(to: clear.extent)
            .transformed(by: CGAffineTransform(translationX: ((size.width - w) / 2).rounded(), y: ((size.height - h) / 2).rounded()))
    }

    /// The finished image in a `size` canvas, black behind (nothing when `isTransparent`), layers fitted (aspect kept) and centred,
    /// already flipped for a texture. `inputs` are BOTTOM first.
    func image(for inputs: [Input], size: CGSize, isTransparent: Bool = false) -> CIImage {
        let canvas = CGRect(origin: .zero, size: size)
        let ground = CIImage(color: isTransparent ? .clear : CIColor(red: 0, green: 0, blue: 0, alpha: 1)).cropped(to: canvas)
        let out = lay(inputs, over: ground, size: size)
        // Back to the working space (the context's output conversion re-encodes it), and CoreImage draws
        // into a texture upside down (V0, measured): one flip, here.
        return (out.cropped(to: canvas).matchedToWorkingSpace(from: colorSpace) ?? out.cropped(to: canvas))
            .transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height))
    }

    /// The layers over `ground`, in ENCODED values.
    private func lay(_ inputs: [Input], over ground: CIImage, size: CGSize) -> CIImage {
        var out = ground
        var i = 0
        while i < inputs.count {
            // Two alone are always one fade.
            let next = i + 1 < inputs.count && (inputs[i + 1].mixesBehind || inputs.count == 2) ? inputs[i + 1] : nil
            guard let front = next else {
                if let img = fitted(inputs[i], size: size, opacity: inputs[i].opacity) { out = img.composited(over: out) }
                i += 1
                continue
            }
            let back = inputs[i]
            if back.opacity + front.opacity <= 1 + 1e-9 {
                // A crossfade: add the two weighted layers (premultiplied), over what lies below.
                let images = [back, front].compactMap { fitted($0, size: size, opacity: $0.opacity) }
                if images.count == 2 {
                    out = images[1].applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: images[0]])
                        .composited(over: out)
                } else if let one = images.first {
                    out = one.composited(over: out)
                }
            } else {
                // Behind a partial front layer, the share of the back one must still be its own opacity.
                let share = front.opacity < 1 ? min(1, back.opacity / max(1e-6, 1 - front.opacity)) : back.opacity
                if let img = fitted(back, size: size, opacity: share) { out = img.composited(over: out) }
                if let img = fitted(front, size: size, opacity: front.opacity) { out = img.composited(over: out) }
            }
            i += 2
        }
        return out
    }

    /// Encodes the graph on `commandBuffer` (not committed) into `texture`. `texture` must be one of
    /// OURS (made by `device.makeTexture`): see `encode(_:intoDrawable:commandBuffer:)` for a drawable.
    func encode(_ inputs: [Input], into texture: MTLTexture, commandBuffer: MTLCommandBuffer) {
        let size = CGSize(width: texture.width, height: texture.height)
        context.render(image(for: inputs, size: size), to: texture, commandBuffer: commandBuffer,
                       bounds: CGRect(origin: .zero, size: size), colorSpace: colorSpace)
    }

    // MARK: Into a drawable

    /// The texture the preview composes into before the copy onto the drawable (display thread only).
    private var stage: MTLTexture?
    private let stageLock = NSLock()

    /// Encodes the graph into a `CAMetalLayer` drawable's texture: composed into a texture of our own
    /// (`encode(_:into:)`, the very path of `renderStill`), then COPIED onto the drawable.
    ///
    /// Never `context.render` straight into the drawable: CoreImage does not orient a drawable's texture
    /// the way it orients one of ours. Measured (2026-11-26, M1 Pro, macOS 15): the same graph rendered
    /// into a drawable of a `framebufferOnly = false` layer came out UPSIDE DOWN, where it is upright in
    /// a texture made by `makeTexture` — so the one flip `image(for:size:)` applies was right for the
    /// stills and wrong for the window (and a `framebufferOnly` drawable is not even written: magenta).
    /// A blit is a plain copy, row 0 onto row 0: the window shows exactly what `video.render_frame`
    /// writes. Cost: one copy of the drawable per presented frame, on the GPU.
    func encode(_ inputs: [Input], intoDrawable target: MTLTexture, commandBuffer: MTLCommandBuffer) {
        stageLock.lock()
        if stage == nil || stage!.width != target.width || stage!.height != target.height
            || stage!.pixelFormat != target.pixelFormat {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: target.pixelFormat,
                                                                width: target.width, height: target.height,
                                                                mipmapped: false)
            desc.usage = [.renderTarget, .shaderWrite, .shaderRead]
            desc.storageMode = .private
            stage = device.makeTexture(descriptor: desc)
        }
        let staged = stage
        stageLock.unlock()
        // One queue, encoded in order: the next frame's composition cannot start before this copy has
        // read the stage, so a single stage is enough.
        guard let staged else { return }   // no texture to stage into: keep the previous picture
        encode(inputs, into: staged, commandBuffer: commandBuffer)
        guard let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.copy(from: staged, to: target)
        blit.endEncoding()
    }

    /// Compiles the CoreImage graph once, off the render path: the first composition of a session costs
    /// 40–100 ms (V0) and would otherwise be paid by the first frame of the first play.
    func prewarm() {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
                                    kCVPixelBufferMetalCompatibilityKey as String: true]
        guard CVPixelBufferCreate(nil, 64, 36, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb) == kCVReturnSuccess,
              let buffer = pb else { return }
        _ = renderStill([Input(buffer: buffer, orientation: .up, opacity: 1),
                         Input(buffer: buffer, orientation: .right, opacity: 0.5)],
                        size: CGSize(width: 64, height: 36))
    }

    // MARK: A still, off screen

    /// Renders the layers into an offscreen BGRA texture, waits for the GPU, and returns the pixels as a
    /// `CGImage` (top row first).
    func renderStill(_ inputs: [Input], size: CGSize) -> CGImage? {
        let w = Int(size.width), h = Int(size.height)
        guard w > 0, h > 0 else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h,
                                                            mipmapped: false)
        desc.usage = [.renderTarget, .shaderWrite, .shaderRead]
        // `.managed`, never `.shared`: on macOS a shared-storage TEXTURE is only accepted by Apple-silicon
        // GPUs (an Intel one fails `makeTexture` or the Metal validation). Managed is valid on both; the
        // CPU copy is brought up to date by the blit below, before `getBytes` reads it.
        desc.storageMode = .managed
        guard let tex = device.makeTexture(descriptor: desc), let cb = queue.makeCommandBuffer() else { return nil }
        encode(inputs, into: tex, commandBuffer: cb)
        if let blit = cb.makeBlitCommandEncoder() {
            blit.synchronize(resource: tex)
            blit.endEncoding()
        }
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Writes a PNG. False if the destination cannot be written.
    static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }
}
