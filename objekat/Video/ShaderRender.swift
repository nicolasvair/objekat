import CoreImage
import Foundation
import Metal

// MARK: - One shader card at work
//
// The state of one card of one picture: its own JavaScript world (two cards holding the same code share no
// variable) and its four outputs, each a pair of textures drawn in turn — an output read by a shader is
// always the one of the frame before, as in Hydra's output.js. 8 bits per channel like Hydra's: what a
// feedback loop does depends on it.
//
// Every texture is laid TOP row first, Hydra's `st.y = 0`; CoreImage draws bottom first, so the picture is
// flipped on its way in and on its way out.
//
// Used under the lock of its store (@see VideoMoshStore), which decides WHEN a frame is drawn.

nonisolated final class ShaderInstance {
    let program: ShaderProgram
    let width: Int, height: Int
    /// What the store notes of the last frame drawn (@see VideoMoshStore.drawShader).
    var origin = 0.0
    var step = 0

    private let script: ShaderScript
    private let outputs: [[MTLTexture]]
    private var current = [0, 0, 0, 0]
    private let input: MTLTexture
    /// What `s1`…`s3` read: nothing.
    private let blank: MTLTexture
    private var failed = false

    static let format = MTLPixelFormat.rgba8Unorm
    /// No larger than this on its long side.
    static let maxSide: CGFloat = 4096

    static func size(for frame: CGRect) -> (Int, Int) {
        let k = min(1, maxSide / max(frame.width, frame.height))
        return (max(8, Int((frame.width * k).rounded())), max(8, Int((frame.height * k).rounded())))
    }

    init?(_ program: ShaderProgram, width w: Int, height h: Int, composer: VideoComposer) {
        guard let script = try? ShaderScript(program.code, program.language, trial: false) else { return nil }
        self.program = program; self.script = script; width = w; height = h
        func texture(_ w: Int, _ h: Int) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.format, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite, .renderTarget]
            d.storageMode = .private
            return composer.device.makeTexture(descriptor: d)
        }
        // An output the code never writes is a blank one: it costs nothing.
        guard let blank = texture(1, 1), let input = program.readsInput ? texture(w, h) : blank else { return nil }
        var all: [[MTLTexture]] = []
        for i in 0..<4 {
            guard program.pipelines[i] != nil else { all.append([blank, blank]); continue }
            guard let a = texture(w, h), let b = texture(w, h) else { return nil }
            all.append([a, b])
        }
        self.blank = blank; self.input = input; outputs = all
        guard let cb = composer.queue.makeCommandBuffer() else { return nil }
        for t in [blank, input] + all.flatMap({ $0 }) {
            let clear = MTLRenderPassDescriptor()
            clear.colorAttachments[0].texture = t
            clear.colorAttachments[0].loadAction = .clear
            clear.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            clear.colorAttachments[0].storeAction = .store
            cb.makeRenderCommandEncoder(descriptor: clear)?.endEncoding()
        }
        cb.commit()
    }

    private func texture(_ name: String) -> MTLTexture {
        if name == "s0" { return input }
        guard name.hasPrefix("o"), let i = Int(name.dropFirst()), outputs.indices.contains(i) else { return blank }
        return outputs[i][1 - current[i]]
    }

    /// Draws one frame. `image` is the entering picture, its corner at zero, at this size.
    func draw(_ image: CIImage, _ composer: VideoComposer, time: Double, bpm: Double, values: [String: Double]) {
        guard !failed, let cb = composer.queue.makeCommandBuffer() else { return }
        var sliders: [String: Double] = [:]
        for s in program.sliders { sliders[s.name] = s.real(values[s.name] ?? s.normalizedDefault) }
        let request = ShaderScript.Request(time: time, bpm: bpm, step: Int((time * VideoShader.rate).rounded()),
                                          width: width, height: height, sliders: sliders)
        guard let frame = try? script.frame(request) else { failed = true; return }
        if program.readsInput {
            let flipped = image.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(height)))
            composer.context.render(flipped, to: input, commandBuffer: cb,
                                    bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: composer.colorSpace)
            // The decoded buffers behind `image` must outlive the drawing.
            cb.addCompletedHandler { _ in withExtendedLifetime(image) {} }
        }
        for pass in frame.passes {
            guard let p = program.pipelines[pass.output] else { continue }
            current[pass.output] = 1 - current[pass.output]
            let target = MTLRenderPassDescriptor()
            target.colorAttachments[0].texture = outputs[pass.output][current[pass.output]]
            target.colorAttachments[0].loadAction = .dontCare
            target.colorAttachments[0].storeAction = .store
            var numbers: [Float] = [Float(frame.time), Float(width), Float(height)], read: [MTLTexture] = []
            for v in pass.values {
                switch v {
                case .number(let n): numbers.append(Float(n))
                case .texture(let name): read.append(texture(name))
                }
            }
            // A buffer rather than `setFragmentBytes`: a long code may go past its 4 KB.
            guard let b = composer.device.makeBuffer(bytes: numbers, length: numbers.count * 4, options: .storageModeShared),
                  let e = cb.makeRenderCommandEncoder(descriptor: target) else { continue }
            e.setRenderPipelineState(p)
            e.setFragmentBuffer(b, offset: 0, index: 0)
            for (i, t) in read.enumerated() { e.setFragmentTexture(t, index: i) }
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
        cb.commit()
    }

    /// What the card gives for the entering picture `image`. A source lies over the picture it replaces: where
    /// it is transparent, that picture shows. They are laid in ENCODED values, as a browser lays Hydra's canvas:
    /// in CoreImage's linear space a half-transparent colour comes out another one. nil once the code has failed.
    func picture(over image: CIImage, _ composer: VideoComposer) -> CIImage? {
        let frame = image.extent
        guard !failed, let img = CIImage(mtlTexture: outputs[program.shown][current[program.shown]],
                                         options: [.colorSpace: NSNull()]) else { return nil }
        var out = img.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(height)))
            .transformed(by: CGAffineTransform(scaleX: frame.width / CGFloat(width), y: frame.height / CGFloat(height)))
            .transformed(by: CGAffineTransform(translationX: frame.minX, y: frame.minY))
            .cropped(to: frame)
        if !program.readsInput {
            out = out.composited(over: image.matchedFromWorkingSpace(to: composer.colorSpace) ?? image).cropped(to: frame)
        }
        return out.matchedToWorkingSpace(from: composer.colorSpace)
    }
}
