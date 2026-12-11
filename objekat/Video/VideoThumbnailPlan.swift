import Foundation

// MARK: - Timeline thumbnails of a picture: the pure part
//
// What `VideoThumbnailCache` and `VideoThumbnailDrawing` agree on, with no AVFoundation, no view and
// no model: which tiles a picture shows on screen, which source instant each one asks for (QUANTISED,
// so a small zoom or a scroll lands on the same cache keys), and the memory book (LRU, bytes).
// Compiled and asserted standalone (`tools/test_video_thumbnails.swift`).

/// A cache key: one movie, one pixel height, one quantised source instant (in milliseconds).
nonisolated struct VideoThumbKey: Hashable, Sendable {
    var path: String
    var heightPx: Int
    var ms: Int
}

nonisolated enum VideoThumbnailPlan {

    /// The pixel heights a thumbnail is generated at: a block height maps to the smallest one that
    /// covers it at Retina density, so lanes of close heights share their thumbnails.
    static let heightBuckets: [Int] = [48, 96, 160, 240]

    static func heightBucket(forPoints h: Double, scale: Double = 2) -> Int {
        let want = h * scale
        return heightBuckets.first { Double($0) >= want } ?? heightBuckets.last!
    }

    /// The quantisation step's bounds (s): never finer than 1/32 s (no request per frame at extreme
    /// zoom), never coarser than ~17 min.
    static let minStepExponent = -5
    static let maxStepExponent = 10

    /// The step a tile's source time is quantised to: the largest power of two not above the source
    /// span ONE tile covers, so two neighbouring tiles never share a key and a zoom of less than ×2
    /// keeps the same grid.
    static func stepExponent(tileSourceSpan span: Double) -> Int {
        guard span > 0, span.isFinite else { return minStepExponent }
        let e = Int(floor(log2(span)))
        return min(max(e, minStepExponent), maxStepExponent)
    }

    static func step(exponent e: Int) -> Double { pow(2.0, Double(e)) }

    /// A tile's width (pt) for a band height and the movie's displayed aspect (width / height).
    static func tileWidth(bandHeight: Double, aspect: Double) -> Double {
        let a = (aspect.isFinite && aspect > 0) ? aspect : 16.0 / 9.0
        return min(400, max(16, bandHeight * a))
    }

    /// One tile to draw: its x (in the caller's frame), its width, and the instant it shows.
    struct Tile: Equatable {
        var x: Double
        var width: Double
        /// The picture's LOCAL time at the tile's centre (0 = its start), for the fade's opacity.
        var localTime: Double
        /// The quantised source instant, in ms (the key's `ms`).
        var ms: Int
        /// The quantisation step, in ms: how far a fallback may look around `ms`.
        var stepMs: Int
    }

    /// The tiles of ONE picture occurrence that intersect the visible window.
    /// - `originX`: where the picture's local time 0 lies, in the caller's x frame.
    /// - `clipLo` / `clipHi`: the x span the occurrence may draw in (its window ∩ its containers').
    /// - `visibleLo` / `visibleHi`: the viewport, in the same frame.
    /// - `sourceTime`: local time → source time, nil where the picture shows nothing (past the
    ///   file's end) — the caller passes the SAME mapping the player uses.
    /// - `speed`: the source seconds one local second covers (for the step).
    /// - `maxTiles`: a ceiling (an absurd zoom-out must not ask for thousands).
    static func tiles(originX: Double, clipLo: Double, clipHi: Double,
                      visibleLo: Double, visibleHi: Double,
                      tileWidth tw: Double, pixelsPerSecond pps: Double, speed: Double,
                      maxTiles: Int = 256,
                      sourceTime: (Double) -> Double?) -> [Tile] {
        let lo = max(clipLo, visibleLo), hi = min(clipHi, visibleHi)
        guard hi > lo, tw > 0, pps > 0 else { return [] }
        let e = stepExponent(tileSourceSpan: tw / pps * abs(speed))
        let stepS = step(exponent: e)
        let stepMs = max(1, Int((stepS * 1000).rounded()))
        // The tile grid is anchored on the picture's start: a scroll never moves it.
        let first = Int(floor((lo - originX) / tw))
        let last = Int(ceil((hi - originX) / tw)) - 1
        guard last >= first else { return [] }
        var out: [Tile] = []
        out.reserveCapacity(min(maxTiles, last - first + 1))
        for i in first...last {
            if out.count >= maxTiles { break }
            let x = originX + Double(i) * tw
            let cx = min(max(x + tw * 0.5, clipLo), clipHi)
            let u = (cx - originX) / pps
            guard let s = sourceTime(u), s.isFinite, s >= 0 else { continue }
            let q = floor(s / stepS) * stepS
            out.append(Tile(x: x, width: tw, localTime: u, ms: Int((q * 1000).rounded()), stepMs: stepMs))
        }
        return out
    }
}

// MARK: - The memory book

/// Least-recently-used bookkeeping by bytes. The cache stores the images; this decides what goes.
nonisolated struct VideoThumbLRU<Key: Hashable> {
    private(set) var bytes = 0
    let capacity: Int
    private var entries: [Key: (bytes: Int, tick: UInt64)] = [:]
    private var tick: UInt64 = 0

    init(capacity: Int) { self.capacity = capacity }

    var count: Int { entries.count }

    mutating func touch(_ k: Key) {
        guard entries[k] != nil else { return }
        tick &+= 1
        entries[k]!.tick = tick
    }

    /// Records an entry and returns the keys to drop: oldest first, down to 80 % of the capacity
    /// (so one insert past the ceiling does not evict on every following insert). Never the one
    /// just inserted.
    mutating func insert(_ k: Key, bytes b: Int) -> [Key] {
        tick &+= 1
        if let old = entries[k] { bytes -= old.bytes }
        entries[k] = (b, tick)
        bytes += b
        guard bytes > capacity else { return [] }
        let target = capacity * 8 / 10
        var evicted: [Key] = []
        for (key, v) in entries.sorted(by: { $0.value.tick < $1.value.tick }) {
            if bytes <= target { break }
            if key == k { continue }
            bytes -= v.bytes
            entries[key] = nil
            evicted.append(key)
        }
        return evicted
    }

    mutating func removeAll() { entries = [:]; bytes = 0 }
}
