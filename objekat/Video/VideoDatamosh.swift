import CoreImage
import Foundation
import Metal

// MARK: - The datamosh: the one image effect with a memory
//
// A video codec sends a whole picture now and then, and in between only how the previous one MOVED. Lose the
// whole pictures, and the movement of what follows pushes around the pixels of what came before. That is
// done here, on the GPU and on decoded pictures — no file is broken, every knob is live:
//
//   1. the entering picture is drawn into a texture, and its movement since the step before is measured block
//      by block (a two-level search on a reduced luma: `mosh_match`), as a codec would;
//   2. the memory is displaced by that movement (`mosh_step`): `motion` scales it, `trail` lets it run on
//      after the picture has stopped, `blocks` is the grain it is applied in, `noise` makes blocks slip and
//      strikes them with the cosine stripes of a broken block;
//   3. a share of the blocks is renewed from the entering picture at each step: none when `amount` is 1.
//
// The memory moves by STEPS laid on the timeline (@see VideoMosh.rate / .step), never by display ticks, and
// every random draw comes from the step's number: the same history gives the same picture. WHO rebuilds the
// history is `VideoMoshWalker` (export, stills, a stopped preview); a playing preview simply lives it.
//
// The stripes and the idea of a displacement buffer come from Keijiro Takahashi's KinoDatamosh (MIT, @see
// NOTICE). The shader is compiled from the text below at its first use: no `.metal` file, so building the app
// asks for no Metal toolchain.

/// The compiled kernels, one set per device.
nonisolated final class VideoMoshKernels: @unchecked Sendable {
    let device: MTLDevice
    let luma, shrink, match, step, resize: MTLComputePipelineState

    private static let lock = NSLock()
    private static var cache: [UInt64: VideoMoshKernels] = [:]

    /// nil when the device refuses the shader (the effect then lets the picture through).
    static func shared(_ device: MTLDevice) -> VideoMoshKernels? {
        lock.lock(); defer { lock.unlock() }
        if let k = cache[device.registryID] { return k }
        do {
            let k = try VideoMoshKernels(device)
            cache[device.registryID] = k
            return k
        } catch {
            NSLog("OBJEKAT datamosh: %@", String(describing: error))
            return nil
        }
    }

    private init(_ device: MTLDevice) throws {
        self.device = device
        let library = try device.makeLibrary(source: Self.source, options: nil)
        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let f = library.makeFunction(name: name) else { throw CocoaError(.featureUnsupported) }
            return try device.makeComputePipelineState(function: f)
        }
        luma = try pipeline("mosh_luma")
        shrink = try pipeline("mosh_shrink")
        match = try pipeline("mosh_match")
        step = try pipeline("mosh_step")
        resize = try pipeline("mosh_resize")
    }

    /// Mirrors `Params` of the shader.
    struct Params {
        var scale: Float = 1        // pixels of the memory per pixel of the analysis
        var gain: Float = 1
        var decay: Float = 0
        var renew: Float = 0
        var noise: Float = 0
        var dither: SIMD2<Float> = .zero
        var block: UInt32 = 16
        var seed: UInt32 = 0
        var step: UInt32 = 0
        var still: UInt32 = 0
    }

    /// Side of a cell of the movement field, in pixels of the analysis.
    static let cell = 8

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Params {
        float scale, gain, decay, renew, noise;
        float2 dither;
        uint block, seed, step, still;
    };

    constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear);

    static uint3 pcg(uint3 v) {
        v = v * 1664525u + 1013904223u;
        v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
        v ^= v >> 16u;
        v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
        return v;
    }
    static float3 draw(uint2 block, uint salt, constant Params &p) {
        uint3 r = pcg(uint3(block.x + salt * 7919u, block.y ^ p.seed, p.step * 4u + salt));
        return float3(r >> 8u) / 16777216.0;
    }

    kernel void mosh_resize(texture2d<float> src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]],
                            uint2 g [[thread_position_in_grid]]) {
        float2 uv = (float2(g) + 0.5) / float2(dst.get_width(), dst.get_height());
        dst.write(src.sample(smooth, uv), g);
    }

    // The encoded luma, reduced: 4 x 4 taps over the pixel's footprint.
    kernel void mosh_luma(texture2d<float> src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]],
                          uint2 g [[thread_position_in_grid]]) {
        float2 size = float2(dst.get_width(), dst.get_height());
        float y = 0;
        for (int j = 0; j < 4; j++) for (int i = 0; i < 4; i++)
            y += dot(src.sample(smooth, (float2(g) + (float2(i, j) + 0.5) / 4) / size).rgb, float3(0.2126, 0.7152, 0.0722));
        dst.write(float4(y / 16), g);
    }

    kernel void mosh_shrink(texture2d<float> src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]],
                            uint2 g [[thread_position_in_grid]]) {
        int2 last = int2(src.get_width(), src.get_height()) - 1;
        float y = 0;
        for (int j = 0; j < 4; j++) for (int i = 0; i < 4; i++)
            y += src.read(uint2(min(int2(g) * 4 + int2(i, j), last))).r;
        dst.write(float4(y / 16), g);
    }

    // The mean difference between the window around `c` now and the one it would come from.
    static float sad(texture2d<float> now, texture2d<float> was, int2 c, int2 d, int r) {
        int2 last = int2(now.get_width(), now.get_height()) - 1;
        float s = 0;
        for (int y = -r; y < r; y++) for (int x = -r; x < r; x++) {
            int2 q = clamp(c + int2(x, y), int2(0), last);
            s += abs(now.read(uint2(q)).r - was.read(uint2(clamp(q - d, int2(0), last))).r);
        }
        return s / float(4 * r * r);
    }

    // The movement of each cell since the step before, with what is left of the previous one.
    kernel void mosh_match(texture2d<float> now [[texture(0)]], texture2d<float> was [[texture(1)]],
                           texture2d<float> nowS [[texture(2)]], texture2d<float> wasS [[texture(3)]],
                           texture2d<float> fieldIn [[texture(4)]], texture2d<float, access::write> fieldOut [[texture(5)]],
                           constant Params &p [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
        float2 m = 0;
        if (p.still == 0 && p.gain > 0) {
            int2 c = int2(g) * 8 + 4;
            float zero = sad(now, was, c, int2(0), 6);
            if (zero > 0.004) {
                int2 coarse = 0; float best = 1e9;
                for (int y = -8; y <= 8; y++) for (int x = -8; x <= 8; x++) {
                    float s = sad(nowS, wasS, c / 4, int2(x, y), 3) + 0.0008 * length(float2(x, y));
                    if (s < best) { best = s; coarse = int2(x, y); }
                }
                int2 d = 0; best = zero;
                for (int y = -5; y <= 5; y++) for (int x = -5; x <= 5; x++) {
                    int2 t = coarse * 4 + int2(x, y);
                    float s = sad(now, was, c, t, 6) + 0.0002 * length(float2(t));
                    if (s < best) { best = s; d = t; }
                }
                // A match too poor to be a movement is a new thing, not a moved one.
                float here = sad(now, was, c, d, 6);
                if (zero - here > 0.002 && here < 0.15) {
                    float l = sad(now, was, c, d - int2(1, 0), 6), r = sad(now, was, c, d + int2(1, 0), 6);
                    float u = sad(now, was, c, d - int2(0, 1), 6), b = sad(now, was, c, d + int2(0, 1), 6);
                    // The cost falls as a V: the tip lies where its two slopes meet.
                    float hx = max(l, r) - here, hy = max(u, b) - here;
                    float2 sub = float2(hx > 1e-5 ? 0.5 * (l - r) / hx : 0, hy > 1e-5 ? 0.5 * (u - b) / hy : 0);
                    m = (float2(d) + clamp(sub, -0.5, 0.5)) * p.scale * p.gain;
                }
            }
        }
        float2 kept = fieldIn.read(g).xy * p.decay;
        if (length(kept) > length(m)) m = kept;
        fieldOut.write(float4(m, 0, 0), g);
    }

    kernel void mosh_step(texture2d<float> work [[texture(0)]], texture2d<float> input [[texture(1)]],
                          texture2d<float> field [[texture(2)]], texture2d<float, access::write> out [[texture(3)]],
                          constant Params &p [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
        uint2 block = g / p.block;
        float2 centre = (float2(block) + 0.5) * float(p.block);
        float2 cells = float2(field.get_width(), field.get_height());
        float2 v = field.sample(smooth, centre / (p.scale * 8.0) / cells).xy;
        float3 slip = draw(block, 1, p), fate = draw(block, 2, p), wave = draw(block, 3, p);
        float2 d = v;
        if (slip.x < p.noise * 0.3) d += (slip.yz - 0.5) * 2.0 * p.noise * float(p.block);
        // Whole pixels, so that the picture never blurs; the dither gives slow movements their due over time.
        int2 whole = int2(floor(d + 0.5 + p.dither));
        int2 last = int2(work.get_width(), work.get_height()) - 1;
        float3 c = work.read(uint2(clamp(int2(g) - whole, int2(0), last))).rgb;
        float3 fresh = input.read(g).rgb;
        if (fate.x < p.renew) {
            c = fresh;
        } else if (length(v) > 0.5 && fate.y < p.noise * 0.06) {
            float2 uv = (float2(g % p.block) + 0.5) / float(p.block);
            float stripes = cos((wave.y < 0.5 ? uv.x : uv.y) * (1.0 + wave.x * 7.0) * M_PI_F);
            c = saturate(mix(c, fresh, stripes * (0.3 + 0.7 * wave.z) * (1.0 - 0.5 * wave.x)));
        }
        out.write(float4(c, 1), g);
    }
    """
}

// MARK: - One memory

/// The textures of one datamosh of one owner. Used by one thread at a time (@see VideoMoshStore).
nonisolated private final class VideoMoshMemory {
    let width: Int, height: Int
    /// What is shown, and what the next step displaces. Its identity never changes: a picture built on it
    /// reads whatever the last committed step left there (two layers of a crossfade show ONE memory).
    let work: MTLTexture
    private let next: MTLTexture, input: MTLTexture
    private var luma: [MTLTexture], small: [MTLTexture], field: [MTLTexture]
    private let scale: Float
    private let kernels: VideoMoshKernels

    var origin = 0.0
    var time = 0.0
    // The picture of the last step: another one, or a jump inside the same file, has no movement to give.
    var objectID = UUID()
    var sourceTime = 0.0

    /// No larger than this on its long side.
    static let maxSide: CGFloat = 1920

    init?(kernels: VideoMoshKernels, width w: Int, height h: Int) {
        self.kernels = kernels; width = w; height = h
        func texture(_ w: Int, _ h: Int, _ f: MTLPixelFormat) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: max(1, w), height: max(1, h), mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite, .renderTarget]
            d.storageMode = .private
            return kernels.device.makeTexture(descriptor: d)
        }
        // Analysed at 640 on the long side at most, then at a quarter of that.
        let k = max(1, Double(max(w, h)) / 640)
        scale = Float(k)
        let lw = Int((Double(w) / k).rounded(.up)), lh = Int((Double(h) / k).rounded(.up))
        let c = VideoMoshKernels.cell
        guard let a = texture(w, h, .rgba16Float), let b = texture(w, h, .rgba16Float), let i = texture(w, h, .rgba16Float),
              let l0 = texture(lw, lh, .r16Float), let l1 = texture(lw, lh, .r16Float),
              let s0 = texture((lw + 3) / 4, (lh + 3) / 4, .r16Float), let s1 = texture((lw + 3) / 4, (lh + 3) / 4, .r16Float),
              let f0 = texture((lw + c - 1) / c, (lh + c - 1) / c, .rgba16Float),
              let f1 = texture((lw + c - 1) / c, (lh + c - 1) / c, .rgba16Float) else { return nil }
        work = a; next = b; input = i; luma = [l0, l1]; small = [s0, s1]; field = [f0, f1]
    }

    private func run(_ e: MTLComputeCommandEncoder, _ p: MTLComputePipelineState, _ textures: [MTLTexture], over t: MTLTexture) {
        e.setComputePipelineState(p)
        for (i, x) in textures.enumerated() { e.setTexture(x, index: i) }
        let w = p.threadExecutionWidth, h = max(1, p.maxTotalThreadsPerThreadgroup / w)
        // Whole groups rather than `dispatchThreads`, which older Intel GPUs lack; what falls outside is not written.
        let size = MTLSize(width: min(w, 16), height: min(h, 8), depth: 1)
        e.dispatchThreadgroups(MTLSize(width: (t.width + size.width - 1) / size.width,
                                       height: (t.height + size.height - 1) / size.height, depth: 1),
                               threadsPerThreadgroup: size)
    }

    private func copy(_ a: MTLTexture, to b: MTLTexture, _ cb: MTLCommandBuffer) {
        guard let blit = cb.makeBlitCommandEncoder() else { return }
        blit.copy(from: a, to: b)
        blit.endEncoding()
    }

    private func enter(_ image: CIImage, _ composer: VideoComposer, _ cb: MTLCommandBuffer) {
        composer.context.render(image, to: input, commandBuffer: cb,
                                bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: composer.colorSpace)
        // The decoded buffers behind `image` must outlive the drawing.
        cb.addCompletedHandler { _ in withExtendedLifetime(image) {} }
        guard let e = cb.makeComputeCommandEncoder() else { return }
        run(e, kernels.luma, [input, luma[0]], over: luma[0])
        run(e, kernels.shrink, [luma[0], small[0]], over: small[0])
        e.endEncoding()
    }

    /// `luma[0]` is the entering picture during a step; it becomes the previous one, `luma[1]`, after it.
    private func swap() { luma.swapAt(0, 1); small.swapAt(0, 1); field.swapAt(0, 1) }

    /// The clean picture, no movement.
    func seed(_ image: CIImage, _ composer: VideoComposer) {
        guard let cb = composer.queue.makeCommandBuffer() else { return }
        enter(image, composer, cb)
        copy(input, to: work, cb)
        let clear = MTLRenderPassDescriptor()
        clear.colorAttachments[0].texture = field[0]
        clear.colorAttachments[0].loadAction = .clear
        clear.colorAttachments[0].storeAction = .store
        cb.makeRenderCommandEncoder(descriptor: clear)?.endEncoding()
        cb.commit()
        swap()
    }

    func advance(_ image: CIImage, _ composer: VideoComposer, _ params: VideoMoshKernels.Params) {
        guard let cb = composer.queue.makeCommandBuffer() else { return }
        enter(image, composer, cb)
        var p = params
        p.scale = scale
        if let e = cb.makeComputeCommandEncoder() {
            e.setBytes(&p, length: MemoryLayout<VideoMoshKernels.Params>.stride, index: 0)
            run(e, kernels.match, [luma[0], luma[1], small[0], small[1], field[1], field[0]], over: field[0])
            run(e, kernels.step, [work, input, field[0], next], over: next)
            e.endEncoding()
        }
        copy(next, to: work, cb)
        cb.commit()
        swap()
    }

    /// The same memory at another size (the preview's window was resized, the next picture has another shape).
    func resized(to w: Int, _ h: Int, _ composer: VideoComposer) -> VideoMoshMemory? {
        guard let m = VideoMoshMemory(kernels: kernels, width: w, height: h),
              let cb = composer.queue.makeCommandBuffer(), let e = cb.makeComputeCommandEncoder() else { return nil }
        for (a, b) in [(work, m.work), (luma[1], m.luma[1]), (small[1], m.small[1]), (field[1], m.field[1])] {
            run(e, kernels.resize, [a, b], over: b)
        }
        e.endEncoding()
        cb.commit()
        m.origin = origin; m.time = time; m.objectID = objectID; m.sourceTime = sourceTime
        return m
    }
}

// MARK: - The memories of one renderer

/// The memories of one place that draws: the preview has one store, each export and each still its own.
nonisolated final class VideoMoshStore: @unchecked Sendable {

    fileprivate struct Key: Hashable { var owner: UUID; var effect: UUID }

    private let composer: VideoComposer
    private let kernels: VideoMoshKernels?
    private let lock = NSLock()
    private var memories: [Key: VideoMoshMemory] = [:]
    /// The shader cards at work, with a memory or not (@see ShaderInstance). Their owner is the layer: a picture,
    /// or a group that is one image.
    private var shaders: [Key: ShaderInstance] = [:]

    // The live preview's side (@see beginLive).
    private var lastTime: Double?
    private var wasAdvancing = false
    private var settled: Scene?
    private var replaying = false
    private var delivered: (scene: Scene, memories: [Key: VideoMoshMemory], shaders: [Key: ShaderInstance])?
    private var revisionCount: UInt64 = 0

    init(composer: VideoComposer) {
        self.composer = composer
        kernels = VideoMoshKernels.shared(composer.device)
    }

    /// Bumped when what is shown changed with no step of time (a replay arrived, the memories were dropped).
    var revision: UInt64 { lock.lock(); defer { lock.unlock() }; return revisionCount }
    var isEmpty: Bool { lock.lock(); defer { lock.unlock() }; return memories.isEmpty && shaders.isEmpty }

    /// One picture being drawn: which layer drives each memory, and whether time runs.
    struct Pass: @unchecked Sendable {
        fileprivate let store: VideoMoshStore
        fileprivate let time: Double
        fileprivate var frozen: Bool
        /// Frozen only because the player has not caught up after a jump: time does run.
        fileprivate var isHeld = false
        fileprivate let drivers: [Key: UUID]
        /// The display's thread: a shader code is compiled apart, never waited for.
        fileprivate let isLive: Bool

        fileprivate init(store: VideoMoshStore, time: Double, frozen: Bool, layers: [VideoLayer], isLive: Bool = false) {
            self.store = store; self.time = time; self.frozen = frozen; self.isLive = isLive
            // The front-most (the incoming picture of a crossfade) gives its movement; the others show the
            // same memory.
            var d: [Key: UUID] = [:]
            for l in layers.everyLayer { for (fx, a) in l.mosh { d[Key(owner: a.owner, effect: fx)] = l.objectID } }
            drivers = d
        }

        /// The same, with the memories shown and left as they are.
        var holding: Pass { var p = self; p.isHeld = !frozen; p.frozen = true; return p }

        /// Whether a code works. The display's thread does not wait to know: no, until it is compiled.
        func canDraw(_ shader: VideoShader) -> Bool {
            if isLive { return ShaderLibrary.shared.ready(shader) != nil }
            if case .success = ShaderLibrary.shared.program(shader) { return true }
            return false
        }

        func draw(_ e: VideoEffect, _ image: CIImage, layer: VideoLayer) -> CIImage {
            e.kind == .shader ? store.drawShader(e, image, layer: layer, pass: self)
                             : store.draw(e, image, layer: layer, pass: self)
        }
    }

    // MARK: Beginning a picture

    /// For a walk through time (export, still, replay): every instant is drawn, in order.
    func begin(_ layers: [VideoLayer], at t: Double, index: VideoObjectIndex) -> Pass {
        lock.lock(); defer { lock.unlock() }
        prune(layers, at: t, index: index)
        return Pass(store: self, time: t, frozen: false, layers: layers)
    }

    /// What a stopped preview shows: the picture is worked out again whenever this changes.
    private struct Scene: Equatable {
        var time: Double
        var layers: [VideoLayer]
        var index: VideoObjectIndex
        var size: CGSize
    }

    /// A pause between two ticks longer than this is a jump, not a slow machine.
    private static let jump = 0.25
    /// How far back a stopped preview goes to work its picture out.
    private static let replayLimit = 4.0

    /// For the preview. While it plays, the memories live from tick to tick, and a jump (a click elsewhere, the
    /// transport's loop turning) starts them again from the clean picture. Stopped, nothing moves by itself:
    /// the last seconds are replayed apart, and the clean picture shows until that is ready.
    func beginLive(_ layers: [VideoLayer], at t: Double, index: VideoObjectIndex, advancing: Bool, size: CGSize) -> Pass {
        lock.lock(); defer { lock.unlock() }
        let jumped = lastTime.map { t < $0 - 0.1 || t - $0 > Self.jump } ?? true
        lastTime = t
        if jumped, !memories.isEmpty || !shaders.isEmpty { memories.removeAll(); shaders.removeAll(); revisionCount &+= 1 }
        prune(layers, at: t, index: index)
        if advancing {
            settled = nil
            delivered = nil
        } else {
            let scene = Scene(time: t, layers: layers, index: index, size: size)
            if wasAdvancing, !jumped {
                settled = scene            // just stopped: what was playing is what shows
            } else if settled != scene {
                settled = scene
                if layers.everyLayer.contains(where: { !$0.mosh.isEmpty }) { replay() }
            }
            if let d = delivered {
                delivered = nil
                if d.scene == scene { memories = d.memories; shaders = d.shaders; revisionCount &+= 1 }
            }
        }
        wasAdvancing = advancing
        return Pass(store: self, time: t, frozen: !advancing, layers: layers, isLive: true)
    }

    /// Works out the settled scene apart. One at a time: the newest scene is taken when the running one ends.
    /// Called with the lock held.
    private func replay() {
        guard !replaying, let scene = settled else { return }
        replaying = true
        let composer = composer
        Task.detached(priority: .userInitiated) { [weak self] in
            let walker = VideoMoshWalker(index: scene.index, size: scene.size, composer: composer, limit: Self.replayLimit)
            await walker.advance(to: scene.time)
            self?.deliver(walker.store, scene)
        }
    }

    private func deliver(_ other: VideoMoshStore, _ scene: Scene) {
        other.lock.lock(); let found = other.memories, drawn = other.shaders; other.lock.unlock()
        lock.lock(); defer { lock.unlock() }
        replaying = false
        guard let settled else { return }          // playing again
        // Shown even when a newer scene waits, if only a setting moved: a knob being dragged shows its way.
        if settled == scene { delivered = (scene, found, drawn) } else {
            if settled.time == scene.time, settled.size == scene.size { memories = found; shaders = drawn; revisionCount &+= 1 }
            replay()
        }
    }

    /// Drops the memories that no longer count: an effect at rest (its curve at 0), an owner left behind.
    private func prune(_ shownLayers: [VideoLayer], at t: Double, index: VideoObjectIndex) {
        let layers = shownLayers.everyLayer
        if !shaders.isEmpty {
            let shown = Set(layers.flatMap { l in l.shaderTime.keys.map { Key(owner: l.objectID, effect: $0) } })
            shaders = shaders.filter { shown.contains($0.key) }
        }
        guard !memories.isEmpty else { return }
        var live = Set<Key>()
        for l in layers {
            for e in VideoEffect.leaves(l.effects) where e.isActive {
                if let a = l.mosh[e.id] { live.insert(Key(owner: a.owner, effect: e.id)) }
            }
        }
        guard memories.keys.contains(where: { !live.contains($0) }) else { return }
        let shown = Set(layers.flatMap { l in l.mosh.map { Key(owner: $0.value.owner, effect: $0.key) } })
        var waiting = Set<Key>()          // a group between two of its pictures
        for e in index.entries {
            for (fx, a) in index.moshAnchors(of: e, at: t) {
                waiting.insert(Key(owner: a.owner, effect: fx))
            }
        }
        memories = memories.filter { live.contains($0.key) || (waiting.contains($0.key) && !shown.contains($0.key)) }
    }

    // MARK: Drawing

    private func draw(_ e: VideoEffect, _ image: CIImage, layer: VideoLayer, pass: Pass) -> CIImage {
        guard let kernels, let anchor = layer.mosh[e.id] else { return image }
        let frame = image.extent
        guard !frame.isInfinite, frame.width >= 8, frame.height >= 8 else { return image }
        lock.lock(); defer { lock.unlock() }
        let key = Key(owner: anchor.owner, effect: e.id)
        var memory = memories[key]
        if pass.drivers[key] == layer.objectID, !pass.frozen || memory != nil {
            let k = min(1, VideoMoshMemory.maxSide / max(frame.width, frame.height))
            let w = max(8, Int((frame.width * k).rounded())), h = max(8, Int((frame.height * k).rounded()))
            if let m = memory, m.width != w || m.height != h { memory = m.resized(to: w, h, composer) }
            if !pass.frozen {
                let entering = image.transformed(by: CGAffineTransform(translationX: -frame.minX, y: -frame.minY))
                    .transformed(by: CGAffineTransform(scaleX: CGFloat(w) / frame.width, y: CGFloat(h) / frame.height))
                let rate = VideoMosh.rate(layer.matter.nominalFPS)
                if let m = memory, abs(m.origin - anchor.origin) < 1e-5 {
                    let n = VideoMosh.step(pass.time, rate: rate)
                    if pass.time > m.time, n != VideoMosh.step(m.time, rate: rate) {
                        let dt = pass.time - m.time
                        let matter = layer.matter
                        let expected = (matter.isReversed ? -1 : 1) * matter.rate * dt
                        let follows = m.objectID == matter.objectID
                            && abs(matter.sourceTime - m.sourceTime - expected) < 0.1
                        m.advance(entering, composer, Self.params(e, step: n, dt: dt, height: h, still: !follows))
                        note(m, layer, pass)
                    }
                } else if let m = memory ?? VideoMoshMemory(kernels: kernels, width: w, height: h) {
                    m.seed(entering, composer)
                    m.origin = anchor.origin
                    note(m, layer, pass)
                    memory = m
                }
            }
            memories[key] = memory
        }
        guard let m = memory, let shown = CIImage(mtlTexture: m.work, options: [.colorSpace: composer.colorSpace]) else { return image }
        return shown.transformed(by: CGAffineTransform(scaleX: frame.width / CGFloat(m.width), y: frame.height / CGFloat(m.height)))
            .transformed(by: CGAffineTransform(translationX: frame.minX, y: frame.minY))
            .cropped(to: frame)
    }

    /// A shader card. Without a memory it draws the instant asked for, whatever came before; with one it moves
    /// by steps, 60 a second on the timeline's grid, as a datamosh does.
    private func drawShader(_ e: VideoEffect, _ image: CIImage, layer: VideoLayer, pass: Pass) -> CIImage {
        guard let shader = e.shader, let time = layer.shaderTime[e.id] else { return image }
        let frame = image.extent
        guard !frame.isInfinite, frame.width >= 8, frame.height >= 8 else { return image }
        let program = pass.isLive ? ShaderLibrary.shared.ready(shader) : try? ShaderLibrary.shared.program(shader).get()
        lock.lock(); defer { lock.unlock() }
        let key = Key(owner: layer.objectID, effect: e.id)
        let (w, h) = ShaderInstance.size(for: frame)
        let anchor = layer.mosh[e.id]
        let step = VideoMosh.step(pass.time, rate: VideoShader.rate)
        var instance = shaders[key]
        var isNew = false
        // While a new code compiles, the one before keeps drawing.
        if let program, instance == nil || instance!.program !== program || instance!.width != w || instance!.height != h
            || anchor.map({ abs($0.origin - instance!.origin) > 1e-5 }) ?? false {
            instance = ShaderInstance(program, width: w, height: h, composer: composer)
            instance?.origin = anchor?.origin ?? 0
            shaders[key] = instance
            isNew = true
        }
        guard let instance else { return image }
        // A long pause between two ticks is caught up in part: the memory then runs a little late.
        // A source does not wait for the player: it takes nothing from the film.
        let frozen = pass.frozen && !(pass.isHeld && !instance.program.readsInput)
        let frames = isNew || anchor == nil ? 1 : frozen ? 0 : min(8, max(0, step - instance.step))
        if frames > 0 {
            let entering = image.transformed(by: CGAffineTransform(translationX: -frame.minX, y: -frame.minY))
                .transformed(by: CGAffineTransform(scaleX: CGFloat(instance.width) / frame.width, y: CGFloat(instance.height) / frame.height))
            for i in 0..<frames {
                instance.draw(entering, composer, time: time - Double(frames - 1 - i) / VideoShader.rate,
                              bpm: layer.tempo, values: e.values)
            }
            instance.step = step
        }
        return instance.picture(over: image, composer) ?? image
    }

    private func note(_ m: VideoMoshMemory, _ layer: VideoLayer, _ pass: Pass) {
        m.time = pass.time; m.objectID = layer.matter.objectID; m.sourceTime = layer.matter.sourceTime
    }

    /// The knobs, in the units of the shader. The renewal and the trail are set in SECONDS, so that a file at
    /// 24 or 30 fps, or a preview that loses frames, moshes at the same pace.
    private static func params(_ e: VideoEffect, step: Int, dt: Double, height: Int, still: Bool) -> VideoMoshKernels.Params {
        func v(_ key: String) -> Double { min(max(e.value(key), 0), 1) }
        var p = VideoMoshKernels.Params()
        let motion = v("motion"), trail = v("trail"), amount = v("amount")
        p.gain = Float(motion < 0.5 ? 2 * motion : pow(4, 2 * motion - 1))
        p.decay = trail < 0.001 ? 0 : Float(pow(0.5, dt / (4 * trail * trail)))     // half gone in 4 s at most
        p.renew = amount > 0.999 ? 0 : Float(1 - exp(-4 * (1 - amount) / (amount * amount) * dt))
        p.noise = Float(v("noise"))
        p.block = UInt32(max(2, ((4 + 60 * v("blocks")) * Double(height) / 720).rounded()))
        let id = e.id.uuidString.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        p.seed = id
        p.step = UInt32(truncatingIfNeeded: step)
        p.still = still ? 1 : 0
        func spread(_ k: Double) -> Float { let x = Double(step) * k; return Float(x - x.rounded(.down) - 0.5) }
        p.dither = SIMD2(spread(0.754_877_666), spread(0.569_840_291))
        return p
    }
}

// MARK: - Rebuilding a history

/// Walks the timeline and draws every step of the memories on the way, from where they begin: what makes a
/// still, an export (of the whole project or of ten seconds of it) and a stopped preview show the SAME
/// picture at the same instant. Reads the sources forward (@see VideoExportRenderer.SourceReader). Used by one
/// task at a time. With no datamosh in the document it only reads frames.
nonisolated final class VideoMoshWalker: @unchecked Sendable {
    let store: VideoMoshStore
    private let index: VideoObjectIndex
    private let size: CGSize
    private let composer: VideoComposer
    private let limit: Double?
    private let isNeeded: Bool
    private let needsStore: Bool
    private var clock: Double?
    private var readers: [UUID: VideoExportRenderer.SourceReader] = [:]

    /// `limit`: never go back further than this many seconds (nil = to the memories' own beginning).
    init(index: VideoObjectIndex, size: CGSize, composer: VideoComposer, limit: Double? = nil) {
        self.index = index; self.size = size; self.composer = composer; self.limit = limit
        store = VideoMoshStore(composer: composer)
        isNeeded = index.hasMosh
        needsStore = isNeeded || index.hasShader
    }

    /// Windows and origins are compared to the microsecond: an instant is read just after itself.
    private static let hair = 2e-6

    /// Draws every step up to `t`.
    func advance(to t: Double, isCancelled: () -> Bool = { false }) async {
        guard isNeeded else { return }
        var now: Double
        if let clock { now = clock } else {
            guard let start = index.moshStart(at: t) else { clock = t; return }
            now = max(start, limit.map { t - $0 } ?? start)
            await visit(now)
        }
        while !isCancelled() {
            // The next step of whichever memory moves first: a shader code has its own pace.
            let rates = VideoResolver.layers(at: now, in: index).everyLayer.flatMap { l -> [Double] in
                VideoEffect.leaves(l.effects).filter { l.mosh[$0.id] != nil }
                    .map { $0.kind == .shader ? VideoShader.rate : VideoMosh.rate(l.matter.nominalFPS) }
            }
            let step = Set(rates).map { Double(VideoMosh.step(now, rate: $0) + 1) / $0 }.min()
                ?? Double(VideoMosh.step(now, rate: 30) + 1) / 30
            let next = min(step, t)
            // A memory that begins between two steps begins THERE, whoever is walking.
            let origins = VideoResolver.layers(at: next + Self.hair, in: index).everyLayer.flatMap { $0.mosh.values.map(\.origin) }
            if let o = origins.filter({ $0 > now + 1e-5 && $0 < next - 1e-5 }).min() {
                await visit(o); now = o
                continue
            }
            guard step <= t + 1e-9 else { break }
            await visit(step); now = step
        }
        clock = now
    }

    private func visit(_ t: Double) async {
        let inputs = await inputs(at: t + Self.hair)
        // Building the graph is what takes the step (@see VideoMoshStore.draw); the picture itself is not needed.
        autoreleasepool { _ = composer.image(for: inputs, size: size) }
    }

    /// The layers of the instant with their decoded frames, ready to compose.
    func inputs(at t: Double) async -> [VideoComposer.Input] {
        let layers = VideoResolver.layers(at: t, in: index)
        let pass = needsStore ? store.begin(layers, at: t, index: index) : nil
        var frames: [UUID: VideoComposer.Source] = [:]
        var used = Set<UUID>()
        for l in layers.pictures {
            used.insert(l.objectID)
            if readers[l.objectID]?.path != l.filePath {
                readers[l.objectID] = await VideoExportRenderer.SourceReader.make(path: l.filePath)
            }
        }
        // Opened, not read: a hidden picture costs no decoding.
        let seen = VideoCover.seen(layers, canvas: size) { readers[$0.objectID]?.cover }
        for l in seen.pictures {
            guard let reader = readers[l.objectID], let buffer = reader.frame(at: l.sourceTime) else { continue }
            frames[l.objectID] = (buffer, reader.orientation, false)
        }
        for id in readers.keys where !used.contains(id) { readers[id] = nil }
        return VideoComposer.inputs(seen, mosh: pass) { frames[$0.objectID] }
    }
}
