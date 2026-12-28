import Foundation
import AVFoundation
import CoreGraphics
import Perception

// MARK: - Timeline thumbnails of a picture: the cache
//
// Small `CGImage`s, generated on demand by `AVAssetImageGenerator` for the tiles the timeline DRAWS
// (viewport only, @see `VideoThumbnailPlan.tiles`), kept in memory under a byte ceiling (LRU). Never
// on disk. The drawing asks (`image`), a miss is queued (`want`) and generated after the pass, in
// batches per movie, one batch in flight per movie — a fast scroll leaves at most one stale batch
// behind it. `revision` is the only observed property: bumped when images arrive, it redraws the
// Canvas that read it.

/// Process-wide counters (read by `perf.thumbs`), like `WaveformCacheMeter`.
nonisolated enum VideoThumbnailMeter {
    struct Stats: Sendable {
        var generated = 0
        var failed = 0
        var generateSeconds = 0.0
        var batches = 0
        var hits = 0
        var fallbacks = 0
        var misses = 0
        var evictions = 0
        var bytesInMemory = 0
        var peakBytesInMemory = 0
        var entries = 0
        var inFlight = 0
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stats = Stats()

    static func update(_ f: (inout Stats) -> Void) {
        lock.lock(); f(&stats); lock.unlock()
    }
    static func snapshot() -> Stats { lock.lock(); defer { lock.unlock() }; return stats }
    static func reset() {
        update { s in
            let keep = (s.bytesInMemory, s.entries, s.inFlight)
            s = Stats()
            (s.bytesInMemory, s.entries, s.inFlight) = keep
            s.peakBytesInMemory = keep.0
        }
    }
}

@MainActor
@Perceptible
final class VideoThumbnailCache {

    static let shared = VideoThumbnailCache()

    /// The memory ceiling, in bytes.
    nonisolated static let byteCapacity = 64 * 1024 * 1024
    /// Times asked of the generator in one batch.
    nonisolated static let batchSize = 12

    /// Bumped when images arrive (or are evicted): the Canvas that read it redraws.
    private(set) var revision = 0

    /// One movie at one height: its images by quantised ms, and the sorted keys (for the fallback).
    private struct Shelf {
        var images: [Int: CGImage] = [:]
        var sorted: [Int] = []
    }
    private struct ShelfKey: Hashable { var path: String; var heightPx: Int }

    @PerceptionIgnored private var shelves: [ShelfKey: Shelf] = [:]
    @PerceptionIgnored private var lru = VideoThumbLRU<VideoThumbKey>(capacity: VideoThumbnailCache.byteCapacity)
    /// Asked by the last drawing pass(es), not yet generated nor in flight.
    @PerceptionIgnored private var wanted: [ShelfKey: Set<Int>] = [:]
    /// The times of the batch in flight, per shelf.
    @PerceptionIgnored private var inFlight: [ShelfKey: Set<Int>] = [:]
    @PerceptionIgnored private var generators: [ShelfKey: AVAssetImageGenerator] = [:]
    @PerceptionIgnored private var flushScheduled = false
    /// Movies that failed to open: not asked again in this process.
    @PerceptionIgnored private var broken: Set<String> = []

    // MARK: Reading (from a drawing pass)

    /// The image at exactly this key, or nil (the caller then asks for it with `want` and may draw
    /// `nearest`). Touches the LRU.
    func image(_ k: VideoThumbKey) -> CGImage? {
        let sk = ShelfKey(path: k.path, heightPx: k.heightPx)
        guard let img = shelves[sk]?.images[k.ms] else { return nil }
        lru.touch(k)
        VideoThumbnailMeter.update { $0.hits += 1 }
        return img
    }

    /// The cached image nearest to `ms` on the same movie and height, within `radius` ms: a coarser or
    /// neighbouring level shown while the exact one is generated (a blur rather than a hole).
    func nearest(path: String, heightPx: Int, ms: Int, radius: Int) -> CGImage? {
        let sk = ShelfKey(path: path, heightPx: heightPx)
        guard let shelf = shelves[sk], !shelf.sorted.isEmpty else { return nil }
        let a = shelf.sorted
        var lo = 0, hi = a.count
        while lo < hi { let m = (lo + hi) / 2; if a[m] < ms { lo = m + 1 } else { hi = m } }
        var best: Int? = nil
        for i in [lo - 1, lo] where i >= 0 && i < a.count {
            let d = abs(a[i] - ms)
            if d <= radius, best.map({ d < abs($0 - ms) }) ?? true { best = a[i] }
        }
        guard let b = best else { return nil }
        VideoThumbnailMeter.update { $0.fallbacks += 1 }
        return shelf.images[b]
    }

    /// Queues a miss. Safe from a drawing pass: nothing observed changes here, the generation is
    /// started after the pass.
    func want(_ k: VideoThumbKey) {
        guard !broken.contains(k.path) else { return }
        let sk = ShelfKey(path: k.path, heightPx: k.heightPx)
        if inFlight[sk]?.contains(k.ms) == true { return }
        wanted[sk, default: []].insert(k.ms)
        VideoThumbnailMeter.update { $0.misses += 1 }
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async { [weak self] in self?.flush() }
    }

    // MARK: Generation

    private func flush() {
        flushScheduled = false
        for (sk, times) in wanted where inFlight[sk] == nil {
            wanted[sk] = nil
            let missing = times.filter { shelves[sk]?.images[$0] == nil }
            guard !missing.isEmpty else { continue }
            launch(sk, Array(missing.sorted().prefix(Self.batchSize)), rest: Set(missing.sorted().dropFirst(Self.batchSize)))
        }
    }

    private func generator(for sk: ShelfKey) -> AVAssetImageGenerator {
        if let g = generators[sk] { return g }
        let asset = AVURLAsset(url: URL(fileURLWithPath: sk.path))
        let g = AVAssetImageGenerator(asset: asset)
        g.appliesPreferredTrackTransform = true
        // Aspect-fit inside this box: the height is the bucket, the width generous enough for 21:9.
        g.maximumSize = CGSize(width: sk.heightPx * 3, height: sk.heightPx)
        generators[sk] = g
        return g
    }

    private func launch(_ sk: ShelfKey, _ times: [Int], rest: Set<Int>) {
        guard FileManager.default.fileExists(atPath: sk.path) else { broken.insert(sk.path); return }
        let g = generator(for: sk)
        // A tolerance of half the smallest gap between the asked times (≥ 1/64 s): the generator may
        // then return the nearest decodable frame instead of decoding up to the exact one.
        var gap = 0.5
        for (a, b) in zip(times, times.dropFirst()) { gap = min(gap, Double(b - a) / 1000) }
        let tol = CMTime(seconds: max(1.0 / 64, gap / 2), preferredTimescale: 600)
        g.requestedTimeToleranceBefore = tol
        g.requestedTimeToleranceAfter = tol
        inFlight[sk] = Set(times)
        if !rest.isEmpty { wanted[sk, default: []].formUnion(rest) }
        VideoThumbnailMeter.update { $0.inFlight += times.count; $0.batches += 1 }
        let values = times.map { NSValue(time: CMTime(value: CMTimeValue($0), timescale: 1000)) }
        let started = CFAbsoluteTimeGetCurrent()
        let box = BatchBox(remaining: times.count)
        g.generateCGImagesAsynchronously(forTimes: values) { [weak self] requested, image, _, result, _ in
            let ms = Int(requested.value * 1000 / Int64(max(1, requested.timescale)))
            let img = (result == .succeeded) ? image : nil
            let done = box.decrement()
            let elapsed = done ? CFAbsoluteTimeGetCurrent() - started : 0
            DispatchQueue.main.async {
                self?.receive(sk, ms: ms, image: img, batchDone: done, elapsed: elapsed)
            }
        }
    }

    /// Counts the callbacks of one batch (the generator calls back on its own threads).
    private final class BatchBox: @unchecked Sendable {
        private let lock = NSLock()
        private var remaining: Int
        init(remaining: Int) { self.remaining = remaining }
        func decrement() -> Bool { lock.lock(); defer { lock.unlock() }; remaining -= 1; return remaining == 0 }
    }

    private func receive(_ sk: ShelfKey, ms: Int, image: CGImage?, batchDone: Bool, elapsed: Double) {
        VideoThumbnailMeter.update {
            $0.inFlight = max(0, $0.inFlight - 1)
            if image != nil { $0.generated += 1 } else { $0.failed += 1 }
            if batchDone { $0.generateSeconds += elapsed }
        }
        if let image { store(sk, ms: ms, image: image) }
        if batchDone {
            inFlight[sk] = nil
            revision &+= 1
            if wanted[sk] != nil, !flushScheduled {
                flushScheduled = true
                DispatchQueue.main.async { [weak self] in self?.flush() }
            }
        }
    }

    private func store(_ sk: ShelfKey, ms: Int, image: CGImage) {
        var shelf = shelves[sk] ?? Shelf()
        if shelf.images[ms] == nil {
            let i = shelf.sorted.firstIndex { $0 > ms } ?? shelf.sorted.count
            shelf.sorted.insert(ms, at: i)
        }
        shelf.images[ms] = image
        shelves[sk] = shelf
        let evicted = lru.insert(VideoThumbKey(path: sk.path, heightPx: sk.heightPx, ms: ms),
                                 bytes: image.bytesPerRow * image.height)
        for k in evicted {
            let ek = ShelfKey(path: k.path, heightPx: k.heightPx)
            shelves[ek]?.images[k.ms] = nil
            shelves[ek]?.sorted.removeAll { $0 == k.ms }
        }
        let bytes = lru.bytes, count = lru.count
        VideoThumbnailMeter.update {
            $0.evictions += evicted.count
            $0.bytesInMemory = bytes
            $0.entries = count
            $0.peakBytesInMemory = max($0.peakBytesInMemory, bytes)
        }
    }

    /// Ends the readers of some movies; the images already made stay. A movie that could not be opened
    /// while its disk was away is asked for again.
    func letGo(where leaves: (String) -> Bool) {
        for (sk, g) in generators where leaves(sk.path) {
            g.cancelAllCGImageGeneration()
            generators[sk] = nil
            wanted[sk] = nil
            inFlight[sk] = nil
        }
        broken = broken.filter { !leaves($0) }
        revision &+= 1
    }

    /// Drops everything (a relinked or replaced movie, or the perf door's `clear`).
    func removeAll() {
        for g in generators.values { g.cancelAllCGImageGeneration() }
        generators = [:]; shelves = [:]; wanted = [:]; inFlight = [:]; broken = []
        lru.removeAll()
        VideoThumbnailMeter.update { $0.bytesInMemory = 0; $0.entries = 0; $0.inFlight = 0 }
        revision &+= 1
    }
}
