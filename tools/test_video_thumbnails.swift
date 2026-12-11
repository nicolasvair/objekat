// The timeline thumbnails of a picture, with no app and no window: the tile plan (which tiles a
// viewport asks for, which quantised instant each one shows), the memory book (LRU), and the REAL
// cache (`VideoThumbnailCache`, AVAssetImageGenerator) on a generated 720p movie — what one
// thumbnail costs to make, in wall time and in CPU, and what it weighs in memory.
//
//     cd tools && swiftc -parse-as-library $(./perception_flags.sh) \
//         ../objekat/Video/VideoThumbnailPlan.swift ../objekat/Video/VideoThumbnailCache.swift \
//         make_video_fixtures.swift test_video_thumbnails.swift -o /tmp/vthumbs && /tmp/vthumbs
//
// Exit: 0 if every assertion passes, 1 otherwise. The movie lives in a temporary folder, deleted at
// the end. What it does NOT prove: the drawing itself (a Canvas needs a window) nor the frame time
// of a scroll — that is `perf.frames` + `perf.thumbs` on an instance WITH a window.

import Foundation
import AVFoundation

var fails: [String] = []
var total = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if ok { print("ok    " + label) } else { fails.append(label); print("FAIL  \(label)  \(detail)") }
}

func cpuSeconds() -> Double {
    var u = rusage(); getrusage(RUSAGE_SELF, &u)
    return Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6
         + Double(u.ru_stime.tv_sec) + Double(u.ru_stime.tv_usec) / 1e6
}

@main
struct Main {
    static func main() async {
        planTests()
        lruTests()
        await cacheTests()
        print("\(total - fails.count)/\(total) passed")
        exit(fails.isEmpty ? 0 : 1)
    }

    // MARK: A. The tile plan

    static func planTests() {
        typealias P = VideoThumbnailPlan
        check("bucket 40 pt → 96 px", P.heightBucket(forPoints: 40) == 96)
        check("bucket 100 pt → 240 px", P.heightBucket(forPoints: 100) == 240)
        check("bucket past the last → the last", P.heightBucket(forPoints: 500) == 240)
        check("step: 1 s span → 2^0", P.stepExponent(tileSourceSpan: 1) == 0)
        check("step: 0.7 s span → 2^-1", P.stepExponent(tileSourceSpan: 0.7) == -1)
        check("step: floor 1/32 s", P.stepExponent(tileSourceSpan: 0.001) == P.minStepExponent)
        check("step: ceiling", P.stepExponent(tileSourceSpan: 1e9) == P.maxStepExponent)
        check("tile width = band × aspect", abs(P.tileWidth(bandHeight: 90, aspect: 16.0 / 9) - 160) < 1e-9)

        let id: (Double) -> Double? = { $0 }
        let t = P.tiles(originX: 0, clipLo: 0, clipHi: 1000, visibleLo: 300, visibleHi: 700,
                        tileWidth: 100, pixelsPerSecond: 100, speed: 1, sourceTime: id)
        check("viewport 300..700 → tiles 3…6", t.map(\.x) == [300, 400, 500, 600], "\(t.map(\.x))")
        check("tile 3 shows 3.000 s (centre 3.5 s on a 1 s grid)", t.first?.ms == 3000, "\(t.first?.ms ?? -1)")
        check("no tile outside the viewport", t.allSatisfy { $0.x + $0.width > 300 && $0.x < 700 })

        // A scroll does not move the grid: the tiles both passes share keep their key.
        let s = P.tiles(originX: 0, clipLo: 0, clipHi: 1000, visibleLo: 337, visibleHi: 737,
                        tileWidth: 100, pixelsPerSecond: 100, speed: 1, sourceTime: id)
        var tByX: [Double: Int] = [:], sByX: [Double: Int] = [:]
        for tile in t { tByX[tile.x] = tile.ms }
        for tile in s { sByX[tile.x] = tile.ms }
        let common = Set(tByX.keys).intersection(sByX.keys)
        let same = common.allSatisfy { tByX[$0] == sByX[$0] }
        check("scroll keeps the keys", same && common.count == 4, "\(common.count)")

        // Two zooms on the same step level share keys (the cache is reused under a small zoom).
        let z1 = P.tiles(originX: 0, clipLo: 0, clipHi: 20000, visibleLo: 0, visibleHi: 2000,
                         tileWidth: 100, pixelsPerSecond: 110, speed: 1, sourceTime: id)
        let z2 = P.tiles(originX: 0, clipLo: 0, clipHi: 20000, visibleLo: 0, visibleHi: 2000,
                         tileWidth: 100, pixelsPerSecond: 120, speed: 1, sourceTime: id)
        check("zoom 110→120 px/s shares keys", !Set(z1.map(\.ms)).intersection(z2.map(\.ms)).isEmpty)

        // Neighbouring tiles never share a key, whatever the zoom and the speed.
        var distinct = true
        for pps in stride(from: 3.0, through: 3000, by: 37) {
            for speed in [0.25, 1, 2.5] {
                let r = P.tiles(originX: -50, clipLo: -50, clipHi: 1e6, visibleLo: 0, visibleHi: 2500,
                                tileWidth: 87, pixelsPerSecond: pps, speed: speed,
                                sourceTime: { $0 * speed })
                for (a, b) in zip(r, r.dropFirst()) where a.ms == b.ms && a.stepMs > 31 { distinct = false }
            }
        }
        check("neighbouring tiles → distinct instants", distinct)

        // Past the file: no tile (a picture past its file shows nothing, never a frozen frame).
        let e = P.tiles(originX: 0, clipLo: 0, clipHi: 1000, visibleLo: 0, visibleHi: 1000,
                        tileWidth: 100, pixelsPerSecond: 100, speed: 1,
                        sourceTime: { $0 < 4 ? $0 : nil })
        check("past the file end → no tile", e.count == 4, "\(e.count)")
        let cap = P.tiles(originX: 0, clipLo: 0, clipHi: 1e7, visibleLo: 0, visibleHi: 1e7,
                          tileWidth: 16, pixelsPerSecond: 1, speed: 1, sourceTime: id)
        check("ceiling on the tile count", cap.count == 256)
        let off = P.tiles(originX: 0, clipLo: 0, clipHi: 100, visibleLo: 200, visibleHi: 900,
                          tileWidth: 50, pixelsPerSecond: 100, speed: 1, sourceTime: id)
        check("block off screen → nothing asked", off.isEmpty)
    }

    // MARK: B. The memory book

    static func lruTests() {
        var l = VideoThumbLRU<Int>(capacity: 1000)
        var evicted: [Int] = []
        for k in 0..<5 { evicted += l.insert(k, bytes: 150) }
        check("under the ceiling: nothing evicted", evicted.isEmpty && l.bytes == 750)
        l.touch(0)
        for k in 5..<10 { evicted += l.insert(k, bytes: 150) }
        check("never above the ceiling", l.bytes <= 1000, "\(l.bytes)")
        check("oldest first, the touched one kept", evicted.first == 1 && !evicted.contains(0), "\(evicted)")
        check("the one just inserted kept", !evicted.contains(9))
        var one = VideoThumbLRU<Int>(capacity: 100)
        let e = one.insert(1, bytes: 500)
        check("a lone entry over the ceiling stays", e.isEmpty && one.count == 1)
    }

    // MARK: C. The real cache

    @MainActor
    static func cacheTests() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vthumbs-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("movie.mp4")
        do {
            try await VideoFixtures.make(VideoFixtureSpec(url: url, fps: 24, seconds: 20, width: 1280, height: 720))
        } catch { check("fixture", false, "\(error)"); return }

        let cache = VideoThumbnailCache.shared
        let h = 96
        let times = (0..<24).map { $0 * 800 }   // every 0.8 s over 19.2 s
        let cpu0 = cpuSeconds(), wall0 = CFAbsoluteTimeGetCurrent()
        let rev0 = cache.revision
        for ms in times { cache.want(VideoThumbKey(path: url.path, heightPx: h, ms: ms)) }
        // The generation runs on the generator's threads and lands on the main queue.
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            let s = VideoThumbnailMeter.snapshot()
            if s.generated + s.failed >= times.count && s.inFlight == 0 { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        let wall = CFAbsoluteTimeGetCurrent() - wall0, cpu = cpuSeconds() - cpu0
        let s = VideoThumbnailMeter.snapshot()
        check("24 thumbnails generated", s.generated == 24 && s.failed == 0, "gen \(s.generated) fail \(s.failed)")
        check("in batches of \(VideoThumbnailCache.batchSize)", s.batches == 2, "\(s.batches)")
        check("revision bumped (the Canvas redraws)", cache.revision != rev0)
        let img = cache.image(VideoThumbKey(path: url.path, heightPx: h, ms: 4000))
        check("image found at its key", img != nil)
        check("image at the bucket's height", img.map { $0.height <= h && $0.height >= h - 2 } ?? false,
              "\(img?.width ?? 0)×\(img?.height ?? 0)")
        check("aspect kept (16:9)", img.map { abs(Double($0.width) / Double($0.height) - 16.0 / 9) < 0.05 } ?? false)
        check("fallback: nearest within the radius", cache.nearest(path: url.path, heightPx: h, ms: 4300, radius: 400) != nil)
        check("fallback: nothing beyond it", cache.nearest(path: url.path, heightPx: h, ms: 4500, radius: 100) == nil)
        check("memory = Σ images", s.bytesInMemory > 0 && s.entries == 24)
        let per = Double(s.bytesInMemory) / Double(max(1, s.entries))
        print(String(format: "MEASURE  720p H.264 → %d px: %.1f ms wall / thumbnail, %.1f ms CPU / thumbnail, %.0f KB each, %d thumbnails = %.2f MB (ceiling %d MB)",
                     h, wall * 1000 / 24, cpu * 1000 / 24, per / 1024, s.entries,
                     Double(s.bytesInMemory) / 1_048_576, VideoThumbnailCache.byteCapacity / 1_048_576))
        // A hit costs nothing more: asking again generates nothing.
        cache.want(VideoThumbKey(path: url.path, heightPx: h, ms: 4000))
        try? await Task.sleep(nanoseconds: 200_000_000)
        check("an image already held is not generated again", VideoThumbnailMeter.snapshot().generated == 24)
        // A missing movie: no crash, not asked again.
        cache.want(VideoThumbKey(path: dir.appendingPathComponent("none.mp4").path, heightPx: h, ms: 0))
        try? await Task.sleep(nanoseconds: 200_000_000)
        check("missing movie: nothing generated, nothing in flight",
              VideoThumbnailMeter.snapshot().inFlight == 0 && VideoThumbnailMeter.snapshot().generated == 24)
        cache.removeAll()
        check("removeAll empties the memory", VideoThumbnailMeter.snapshot().bytesInMemory == 0)
    }
}
