import Foundation
import AVFoundation
import CoreVideo
import CoreImage
import QuartzCore

// MARK: - The players behind the picture (plan-video §4.4, §6.2)
//
// ONE muted `AVPlayer` per active layer. The picture is read through an
// `AVPlayerItemVideoOutput` (`suppressesPlayerRendering`, so that the player draws nothing by itself)
// and the display link asks it for the frame of the instant IT computed from the clock — never the
// player's own idea of "now". The player is only kept NEAR that instant: when it runs and strays by
// more than `driftThreshold` it is re-synchronised by a seek, which is the "correction by seek if the
// gap is too large" of the plan. The audio is the master and nothing here ever commands the engine.
//
// What V0 measured, and the shape that follows from it:
//   - to start a player at a given machine instant: exact seek, `preroll(atRate:)`, then
//     `setRate(_:time:atHostTime:)` — the three in this order, the host time taken AFTER the preroll;
//   - on a player that is RUNNING, `preroll(atRate:)` never calls back: it has to be paused first, or
//     the slot waits for ever and the picture freezes at the next loop turn. A preroll that stays
//     silent all the same is given up after `syncTimeout`;
//   - a time given as a Double on a frame boundary can land on the previous frame: every request is
//     moved by `frameEpsilon` into the middle of its frame;
//   - `hasNewPixelBuffer` is false for a frame already copied, so the last buffer is KEPT and shown
//     again (that is also "only the last frame is kept": one buffer per slot, never a queue);
//   - a player that is stopped must be finished with before another takes its place: recycling a slot
//     always invalidates the old one first, on the thread that creates the new one;
//   - the output does not apply the track's `preferredTransform`: the orientation is read from the
//     track and handed to the composer.
//
// THREADS. Every method of `VideoPlayerSlot` and `VideoPlayerEngine` that decides something is called
// from ONE thread at a time (the display link's, or the caller of a still); AVFoundation completion
// handlers come back on its own queues, hence the recursive lock. Nothing here calls the audio engine
// and nothing here runs on the main thread except `flush()`.

nonisolated final class VideoPlayerSlot: @unchecked Sendable {

    /// A frame lies in [pts, pts + 1/fps[: asking for the middle-ish of it, 0.5 ms past the boundary,
    /// is robust to the rounding of a Double to a CMTime (V0 trap).
    static let frameEpsilon = 0.0005
    /// A running player further than this from where it should be is re-synchronised.
    static let driftThreshold = 0.06
    /// While scrubbing, a request that follows the previous one within this delay is "fast": its seek
    /// may land on a nearby key frame.
    static let fastScrub = 0.10
    static let fastTolerance = 0.25
    /// Once nothing has moved for this long, a fast seek is refined by an exact one.
    static let refineAfter = 0.12
    /// A re-synchronisation still unanswered after this long is abandoned and started over.
    static let syncTimeout = 1.0

    private static let counter = NSLock()
    nonisolated(unsafe) private static var nextID: UInt64 = 0
    private static func newID() -> UInt64 {
        counter.lock(); defer { counter.unlock() }
        nextID &+= 1
        return nextID
    }

    let id = VideoPlayerSlot.newID()
    let path: String
    /// The picture object this slot was last assigned to (a hint for the matching only).
    var objectID: UUID?
    /// `CACurrentMediaTime()` of the last tick that used it: the recycling order.
    var lastUse = 0.0

    private let asset: AVURLAsset
    private let player = AVPlayer()
    private let item: AVPlayerItem
    private let lock = NSRecursiveLock()

    // Everything below is guarded by `lock`.
    private var output: AVPlayerItemVideoOutput
    private var orientation: CGImagePropertyOrientation = .up
    private var orientationLoaded = false
    private var cover: VideoCover.Source?
    private var lastBuffer: CVPixelBuffer?
    private var bufferSerial: UInt64 = 0
    /// The file's instant of `lastBuffer`.
    private var bufferTime = Double.nan
    private var invalid = false
    /// Bumped by everything that cancels what is in flight (a pause, a scrub, an invalidation).
    private var generation: UInt64 = 0
    // Playback.
    private var running = false
    private var runningRate = 0.0
    private var runningEpoch: UInt64 = 0
    private var syncing = false
    private var syncStartedAt = 0.0
    private var plan = (s0: 0.0, h0: 0.0, rate: 1.0)
    // Scrub.
    private var seeking = false
    private var pendingSeek: (time: Double, tolerant: Bool)?
    private var requestedTime: Double?
    private var lastRequestAt = 0.0
    private var lastSeekWasTolerant = false

    init(path: String) {
        self.path = path
        asset = AVURLAsset(url: URL(fileURLWithPath: path))
        item = AVPlayerItem(asset: asset)
        output = Self.makeOutput(holdsAlpha: false)
        item.add(output)
        player.automaticallyWaitsToMinimizeStalling = false
        player.isMuted = true
        player.replaceCurrentItem(with: item)
        let asset = self.asset
        Task.detached(priority: .userInitiated) { [weak self] in
            var o = CGImagePropertyOrientation.up
            var cover: VideoCover.Source?
            if let track = try? await asset.loadTracks(withMediaType: .video).first {
                if let t = try? await track.load(.preferredTransform) { o = Self.orientation(of: t) }
                cover = await Self.coverSource(of: track)
            }
            if cover?.isOpaque == false { self?.askForAlpha() }
            self?.setOrientation(o, cover)
        }
    }

    /// The player's own format drops the alpha: a file that has some is asked for in BGRA.
    private static func makeOutput(holdsAlpha: Bool) -> AVPlayerItemVideoOutput {
        var attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
                                         kCVPixelBufferMetalCompatibilityKey as String: true]
        if holdsAlpha { attributes[kCVPixelBufferPixelFormatTypeKey as String] = kCVPixelFormatType_32BGRA }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attributes)
        output.suppressesPlayerRendering = true
        return output
    }

    /// Before the slot is ready: nothing has been read from the first output.
    private func askForAlpha() {
        lock.lock(); defer { lock.unlock() }
        guard !invalid else { return }
        item.remove(output)
        output = Self.makeOutput(holdsAlpha: true)
        item.add(output)
    }

    /// The EXIF-style orientation a track's `preferredTransform` asks for. Only the four rotations —
    /// a mirrored track is shown as it is (V1).
    static func orientation(of t: CGAffineTransform) -> CGImagePropertyOrientation {
        let a = Int(t.a.rounded()), b = Int(t.b.rounded()), c = Int(t.c.rounded()), d = Int(t.d.rounded())
        switch (a, b, c, d) {
        case (0, 1, -1, 0): return .right
        case (0, -1, 1, 0): return .left
        case (-1, 0, 0, -1): return .down
        default: return .up
        }
    }

    private func setOrientation(_ o: CGImagePropertyOrientation, _ c: VideoCover.Source?) {
        lock.lock(); orientation = o; cover = c; orientationLoaded = true; lock.unlock()
    }

    /// What the file hides behind it; nil until it is read.
    var coverSource: VideoCover.Source? { lock.lock(); defer { lock.unlock() }; return cover }

    /// The codecs that hold no transparency; any other is taken as one that may.
    private static let opaqueCodecs: Set<FourCharCode> = [
        kCMVideoCodecType_H264, kCMVideoCodecType_HEVC, kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ,
        kCMVideoCodecType_AppleProRes422LT, kCMVideoCodecType_AppleProRes422Proxy, kCMVideoCodecType_JPEG,
        kCMVideoCodecType_JPEG_OpenDML, kCMVideoCodecType_MPEG4Video, kCMVideoCodecType_MPEG2Video,
        kCMVideoCodecType_MPEG1Video, kCMVideoCodecType_DolbyVisionHEVC, kCMVideoCodecType_AV1, kCMVideoCodecType_VP9]

    static func coverSource(of track: AVAssetTrack) async -> VideoCover.Source? {
        guard let size = try? await track.load(.naturalSize), let t = try? await track.load(.preferredTransform),
              let formats = try? await track.load(.formatDescriptions), !formats.isEmpty else { return nil }
        let shown = size.applying(t)
        let isOpaque = formats.allSatisfy {
            let hasAlpha = CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_ContainsAlphaChannel) as? Bool
            return opaqueCodecs.contains(CMFormatDescriptionGetMediaSubType($0)) && hasAlpha != true
        }
        return VideoCover.Source(size: CGSize(width: abs(shown.width), height: abs(shown.height)), isOpaque: isOpaque)
    }

    private func cm(_ t: Double) -> CMTime { CMTime(seconds: t, preferredTimescale: 90_000) }

    /// The item is loaded and the orientation known: frames can be asked for.
    var isReady: Bool {
        lock.lock(); defer { lock.unlock() }
        return !invalid && orientationLoaded && item.status == .readyToPlay
    }
    var hasFailed: Bool { item.status == .failed }

    // MARK: Frames

    /// The frame for the SOURCE instant `s`: a new one if the output has it, otherwise the last one
    /// kept. nil until the first frame has arrived.
    func frame(forSource s: Double) -> (buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, serial: UInt64)? {
        let t = cm(max(0, s) + Self.frameEpsilon)
        lock.lock(); let output = self.output; lock.unlock()
        if output.hasNewPixelBuffer(forItemTime: t) {
            var shown = CMTime.invalid
            if let pb = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: &shown) {
                lock.lock(); lastBuffer = pb; bufferSerial &+= 1; bufferTime = shown.seconds; lock.unlock()
            }
        }
        lock.lock(); defer { lock.unlock() }
        guard let b = lastBuffer else { return nil }
        return (b, orientation, bufferSerial)
    }

    /// False while the frame in hand is still the one from before a jump (the player has not caught up).
    /// `slack`: seconds of the source.
    func isFrame(near s: Double, slack: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !bufferTime.isFinite || abs(bufferTime - max(0, s)) <= slack
    }

    // MARK: Playing

    /// Keeps the player running in step with the timeline. `s` is the source instant at machine time
    /// `target`; `now` is the machine time of this call.
    func follow(source s: Double, rate: Double, target: Double, now: Double, epoch: UInt64) {
        lock.lock(); defer { lock.unlock() }
        guard isReady else { return }
        plan = (s, target, rate)
        pendingSeek = nil
        requestedTime = nil
        if syncing {
            guard now - syncStartedAt > Self.syncTimeout else { return }
            player.cancelPendingPrerolls()
            syncing = false
        }
        var needs = !running || runningRate != rate || runningEpoch != epoch
        if !needs {
            if abs(Double(player.rate)) < 0.001 {
                needs = true                                    // stalled, or ran off the end
            } else {
                let expected = s + rate * (now - target)
                needs = abs(player.currentTime().seconds - expected) > Self.driftThreshold
            }
        }
        guard needs else { return }

        // Re-synchronise: exact seek a little ahead, preroll, then start at a machine instant taken
        // AFTER the preroll (V0).
        generation &+= 1
        let gen = generation
        syncing = true
        syncStartedAt = now
        running = false
        player.pause()
        let ahead = max(0, s + rate * (now - target + 0.10))
        player.seek(to: cm(ahead), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            guard let self else { return }
            self.lock.lock()
            guard !self.invalid, self.generation == gen, finished else {
                if self.generation == gen { self.syncing = false }
                self.lock.unlock()
                return
            }
            self.lock.unlock()
            self.player.preroll(atRate: Float(rate)) { [weak self] ok in
                guard let self else { return }
                self.lock.lock(); defer { self.lock.unlock() }
                guard !self.invalid, self.generation == gen else { return }
                guard ok else { self.syncing = false; return }
                let h2 = CACurrentMediaTime() + 0.02
                let sAt = max(0, self.plan.s0 + self.plan.rate * (h2 - self.plan.h0))
                self.player.setRate(Float(rate), time: self.cm(sAt),
                                    atHostTime: CMTime(seconds: h2, preferredTimescale: 1_000_000_000))
                self.running = true
                self.runningRate = rate
                self.runningEpoch = epoch
                self.syncing = false
            }
        }
    }

    // MARK: Scrubbing (stopped, or an instant the player cannot run)

    /// Shows the source instant `s` while the transport is stopped. The latest request wins: one seek
    /// is in flight at a time and the newest target replaces any that was waiting.
    func scrub(to s: Double, now: Double) {
        lock.lock(); defer { lock.unlock() }
        if running || syncing {
            generation &+= 1
            running = false
            syncing = false
            requestedTime = nil
            player.pause()
        }
        guard isReady else { return }
        if let r = requestedTime, abs(r - s) < 1e-6 {
            // Nothing new: refine a fast seek once the hand has been still for a moment.
            if lastSeekWasTolerant, !seeking, pendingSeek == nil, now - lastRequestAt > Self.refineAfter {
                pendingSeek = (s, false)
                kick()
            }
            return
        }
        let fast = (now - lastRequestAt) < Self.fastScrub
        requestedTime = s
        lastRequestAt = now
        pendingSeek = (s, fast)
        kick()
    }

    private func kick() {
        guard !seeking, let req = pendingSeek else { return }
        pendingSeek = nil
        seeking = true
        lastSeekWasTolerant = req.tolerant
        let tol = req.tolerant ? CMTime(seconds: Self.fastTolerance, preferredTimescale: 600) : CMTime.zero
        player.seek(to: cm(max(0, req.time)), toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.seeking = false
            if !self.invalid { self.kick() }
            self.lock.unlock()
        }
    }

    // MARK: Parking and ending

    /// Stops the player but keeps it for a quick return.
    func park() {
        lock.lock(); defer { lock.unlock() }
        guard running || syncing || seeking || pendingSeek != nil else { return }
        generation &+= 1
        running = false
        syncing = false
        pendingSeek = nil
        requestedTime = nil
        player.pause()
    }

    /// Ends the slot for good. Safe to call twice.
    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        guard !invalid else { return }
        invalid = true
        generation &+= 1
        running = false
        syncing = false
        pendingSeek = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        // A reading left unanswered (the disk pulled out under it) would keep the file open for good.
        item.cancelPendingSeeks()
        asset.cancelLoading()
        lastBuffer = nil
    }

    // MARK: A still

    /// Blocks until the file is open; false if it cannot be, or `timeout` runs out.
    func waitUntilReady(timeout: Double) -> Bool {
        let t0 = CACurrentMediaTime()
        while !isReady {
            if hasFailed || CACurrentMediaTime() - t0 > timeout { return false }
            usleep(2_000)
        }
        return true
    }

    /// Blocks until the exact frame for `s` is in hand, or `timeout` runs out. For `video.render_frame`
    /// — never called from the display thread.
    func exactFrame(forSource s: Double, timeout: Double) -> (buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation)? {
        let t0 = CACurrentMediaTime()
        guard waitUntilReady(timeout: timeout) else { return nil }
        player.pause()
        let done = DispatchSemaphore(value: 0)
        player.seek(to: cm(max(0, s) + Self.frameEpsilon), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            done.signal()
        }
        let remaining = max(0.1, timeout - (CACurrentMediaTime() - t0))
        if done.wait(timeout: .now() + remaining) == .timedOut { return nil }
        while CACurrentMediaTime() - t0 < timeout {
            if let f = frame(forSource: s) { return (f.buffer, f.orientation) }
            usleep(2_000)
        }
        return nil
    }
}

// MARK: - The set of slots

/// One slot per picture of the tick, and never fewer than two. Called by one thread at a time (the display link's); `flush()` takes the same lock from the main thread.
nonisolated final class VideoPlayerEngine: @unchecked Sendable {

    /// The players kept when fewer pictures are shown.
    private static let keptSlots = 2

    private let lock = NSLock()
    private var slots: [VideoPlayerSlot] = []

    /// What a tick yields: the inputs to compose (bottom first) and a signature of them, equal from one
    /// tick to the next when nothing visible has changed.
    struct Prepared {
        var inputs: [VideoComposer.Input] = []
        var signature: [UInt64] = []
    }

    /// The memories of the datamoshes the preview is showing.
    private var mosh: VideoMoshStore?

    struct Stage {
        var time: Double
        var index: VideoObjectIndex
        var size: CGSize
        var composer: VideoComposer
    }

    /// Positions the players for the layers of the tick and collects their frames.
    /// - Parameters:
    ///   - reading: the clock's anchor; `advancing` says playing or stopped.
    ///   - target: machine time at which the picture will be on screen.
    ///   - stage: where the picture goes, for the effects with a memory (nil: they let the picture through).
    func prepare(layers: [VideoLayer], reading: VideoClockReading, target: Double, now: Double,
                 stage: Stage? = nil) -> Prepared {
        lock.lock(); defer { lock.unlock() }
        var pass: VideoMoshStore.Pass? = nil
        if let stage, mosh?.isEmpty == false || layers.everyLayer.contains(where: { !$0.mosh.isEmpty || !$0.shaderTime.isEmpty }) {
            let store = mosh ?? VideoMoshStore(composer: stage.composer)
            mosh = store
            pass = store.beginLive(layers, at: stage.time, index: stage.index, advancing: reading.advancing,
                                   size: stage.size)
        }
        // A hidden picture keeps its player, parked: it is ready when what hides it goes away.
        let all = layers.pictures
        let slotOf = Dictionary(zip(all.map(\.objectID), assign(all, now: now)), uniquingKeysWith: { a, _ in a })
        for s in slotOf.values { s.lastUse = now }
        let layers = stage.map { stage in
            VideoCover.seen(layers, canvas: stage.size) { slotOf[$0.objectID]?.coverSource }
        } ?? layers
        let pictures = layers.pictures
        let assigned = pictures.compactMap { slotOf[$0.objectID] }
        var out = Prepared()
        var frames: [UUID: VideoComposer.Source] = [:]
        for (layer, slot) in zip(pictures, assigned) {
            slot.objectID = layer.objectID
            if reading.advancing && !layer.isReversed && layer.rate > 0 {
                slot.follow(source: layer.sourceTime, rate: layer.rate, target: target, now: now,
                            epoch: reading.epoch)
            } else {
                slot.scrub(to: layer.sourceTime, now: now)
            }
            if let f = slot.frame(forSource: layer.sourceTime) {
                // A memory must not begin on the frame of the place just left.
                let caughtUp = pass == nil || slot.isFrame(near: layer.sourceTime, slack: 0.1 * max(1, abs(layer.rate)))
                frames[layer.objectID] = (f.buffer, f.orientation, !caughtUp)
                out.signature.append(slot.id)
                out.signature.append(f.serial)
                out.signature.append(layer.opacity.bitPattern)
                out.signature.append(VideoEffectsRender.signature(layer))
            }
        }
        for layer in layers.everyLayer where layer.children != nil {
            out.signature.append(UInt64(bitPattern: Int64(layer.objectID.hashValue)))
            out.signature.append(layer.opacity.bitPattern)
            out.signature.append(VideoEffectsRender.signature(layer))
        }
        out.inputs = VideoComposer.inputs(layers, mosh: pass) { frames[$0.objectID] }
        if pass != nil, let mosh { out.signature.append(mosh.revision) }
        let used = Set(assigned.map(\.id))
        for s in slots where !used.contains(s.id) { s.park() }
        return out
    }

    /// One slot per layer: the one already on this object, else on this file, else a free one, else
    /// the least recently used (recycled — the old player is ended before the new one begins).
    private func assign(_ layers: [VideoLayer], now: Double) -> [VideoPlayerSlot] {
        var result: [VideoPlayerSlot?] = Array(repeating: nil, count: layers.count)
        var taken = Set<UInt64>()
        for (i, l) in layers.enumerated() {
            if let s = slots.first(where: { !taken.contains($0.id) && $0.path == l.filePath && $0.objectID == l.objectID }) {
                result[i] = s; taken.insert(s.id)
            }
        }
        for (i, l) in layers.enumerated() where result[i] == nil {
            if let s = slots.first(where: { !taken.contains($0.id) && $0.path == l.filePath }) {
                result[i] = s; taken.insert(s.id)
            }
        }
        for (i, l) in layers.enumerated() where result[i] == nil {
            if slots.count < max(Self.keptSlots, layers.count) {
                let s = VideoPlayerSlot(path: l.filePath)
                slots.append(s)
                result[i] = s; taken.insert(s.id)
            } else if let victim = slots.filter({ !taken.contains($0.id) }).min(by: { $0.lastUse < $1.lastUse }),
                      let at = slots.firstIndex(where: { $0.id == victim.id }) {
                victim.invalidate()
                let s = VideoPlayerSlot(path: l.filePath)
                slots[at] = s
                result[i] = s; taken.insert(s.id)
            }
        }
        // Those needed for a moment do not stay.
        while slots.count > max(Self.keptSlots, layers.count),
              let i = slots.indices.filter({ !taken.contains(slots[$0].id) }).min(by: { slots[$0].lastUse < slots[$1].lastUse }) {
            slots.remove(at: i).invalidate()
        }
        return result.compactMap { $0 }
    }

    /// Ends every player (a project load, a window closing). Main thread or any.
    func flush() {
        lock.lock(); defer { lock.unlock() }
        for s in slots { s.invalidate() }
        slots.removeAll()
        mosh = nil
    }

    /// Ends the players of some movies (their disk leaves, or it is back with other files).
    func flush(where leaves: (String) -> Bool) {
        lock.lock(); defer { lock.unlock() }
        slots.removeAll { s in
            guard leaves(s.path) else { return false }
            s.invalidate()
            return true
        }
    }

    var activeSlotCount: Int {
        lock.lock(); defer { lock.unlock() }
        return slots.count
    }

    // MARK: A still, through the same composition

    /// The picture at the layers' instants, off screen, through THE composer the display link uses.
    /// Blocks (decoding an exact frame takes tens of milliseconds): call it away from the main thread.
    /// Each call uses its own short-lived players, so it never disturbs the preview's.
    static func renderStill(layers: [VideoLayer], size: CGSize, composer: VideoComposer,
                            index: VideoObjectIndex? = nil,
                            timeout: Double = 8) -> (image: CGImage?, shown: Int)? {
        // A shader card needs a place for its state, even with no history to walk.
        let pass = index.flatMap { i in
            i.hasShader ? VideoMoshStore(composer: composer).begin(layers, at: layers.first?.time ?? 0, index: i) : nil
        }
        let (seen, read) = exactFrames(layers, canvas: size, timeout: timeout)
        let inputs = VideoComposer.inputs(seen, mosh: pass, read: read)
        let image = composer.renderStill(inputs, size: size)
        return (image, inputs.count)
    }

    /// The layers of `layers` that are seen in `canvas` (all of them without one), and the exact frame of
    /// each of their pictures, read by a player of its own, ended at once.
    private static func exactFrames(_ layers: [VideoLayer], canvas: CGSize? = nil, timeout: Double)
        -> (seen: [VideoLayer], read: (VideoLayer) -> VideoComposer.Source?) {
        var frames: [UUID: VideoComposer.Source] = [:]
        let slots = Dictionary(layers.pictures.map { ($0.objectID, VideoPlayerSlot(path: $0.filePath)) },
                               uniquingKeysWith: { a, _ in a })
        defer { slots.values.forEach { $0.invalidate() } }
        let seen = canvas.map { canvas in
            VideoCover.seen(layers, canvas: canvas) { l in
                slots[l.objectID].flatMap { $0.waitUntilReady(timeout: timeout) ? $0.coverSource : nil }
            }
        } ?? layers
        for l in seen.pictures {
            if let f = slots[l.objectID]?.exactFrame(forSource: l.sourceTime, timeout: timeout) {
                frames[l.objectID] = (f.buffer, f.orientation, false)
            }
        }
        return (seen, { frames[$0.objectID] })
    }

    /// The same for a document holding a datamosh: its picture is the end of a history, walked from its
    /// beginning (@see VideoMoshWalker) — as long as that history is.
    static func renderMoshedStill(index: VideoObjectIndex, at t: Double, size: CGSize,
                                  composer: VideoComposer) async -> (image: CGImage?, shown: Int) {
        let walker = VideoMoshWalker(index: index, size: size, composer: composer)
        await walker.advance(to: t)
        let inputs = await walker.inputs(at: t)
        return (composer.renderStill(inputs, size: size), inputs.count)
    }

    // MARK: The histogram an effect's editor shows

    /// The intensity histogram of the picture ENTERING the effect `effectID` (@see
    /// VideoEffectsRender.input(to:in:from:at:)), summed over every layer of the instant whose chain holds
    /// it: `bins` counts of the encoded luma (Rec. 709 weights, sRGB values, what an eye reads and what
    /// the curves bend), as fractions of the pixels. nil when no layer at that instant holds the effect.
    /// Blocks like `renderStill`: away from the main thread.
    static func histogram(layers: [VideoLayer], effectID: UUID, composer: VideoComposer, bins: Int = 256,
                          maxSide: CGFloat = 256, timeout: Double = 8) -> [Double]? {
        let n = max(2, bins)
        var counts = [Double](repeating: 0, count: n)
        var total = 0.0
        var found = false
        guard let encoded = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        for l in layers.everyLayer where VideoEffect.leaves(l.effects).contains(where: { $0.id == effectID }) {
            guard let made = VideoComposer.inputs([l], mosh: nil, read: exactFrames([l], timeout: timeout).read).first else { continue }
            var img: CIImage
            // Small is enough for a histogram; the same orientation and origin as the composer's fit.
            if let buffer = made.buffer {
                img = CIImage(cvPixelBuffer: buffer).oriented(made.orientation)
                let e = img.extent
                guard e.width > 0, e.height > 0 else { continue }
                let k = min(1, maxSide / max(e.width, e.height))
                img = img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
                         .transformed(by: CGAffineTransform(scaleX: k, y: k))
            } else {
                let k = min(1, maxSide / max(1, l.frame.width, l.frame.height))
                let size = CGSize(width: (l.frame.width * k).rounded(), height: (l.frame.height * k).rounded())
                guard let content = composer.content(of: made, size: size) else { continue }
                img = content
            }
            guard let input = VideoEffectsRender.input(to: effectID, in: l.effects, from: img, at: l.time) else { continue }
            found = true
            let r = img.extent.integral
            let w = Int(r.width), h = Int(r.height)
            guard w > 0, h > 0 else { continue }
            var px = [UInt8](repeating: 0, count: w * h * 4)
            composer.context.render(input.cropped(to: r), toBitmap: &px, rowBytes: w * 4, bounds: r,
                                    format: .RGBA8, colorSpace: encoded)
            for i in stride(from: 0, to: px.count, by: 4) where px[i + 3] > 0 {
                let a = Double(px[i + 3]) / 255
                // Premultiplied out: the colour of the pixel, not its share of black.
                let y = (0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])) / (255 * a)
                counts[min(n - 1, max(0, Int((y * Double(n - 1)).rounded())))] += 1
                total += 1
            }
        }
        guard found else { return nil }
        return total > 0 ? counts.map { $0 / total } : counts
    }
}
