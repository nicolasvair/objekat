import Foundation
import CoreGraphics

// MARK: - What a video export writes: its codec, its quality, its frame (M-EXP-01, I-VID-08, I-VID-12)
//
// Pure: no view-model, no AVFoundation. The bit rates below are what the file is asked for AND what the
// window's estimated size is made of, so that the two never disagree.

/// The picture's codec and quality. MP4 reads `codec` and `quality`, MOV reads `proRes`.
nonisolated struct VideoEncoding: Equatable, Sendable {

    enum Codec: String, CaseIterable, Identifiable, Sendable {
        case h264, h265
        var id: String { rawValue }
        var label: String { self == .h264 ? "H.264" : "H.265" }
    }

    enum Quality: String, CaseIterable, Identifiable, Sendable {
        case light, normal, high
        var id: String { rawValue }
        var factor: Double {
            switch self {
            case .light: return 0.5
            case .normal: return 1
            case .high: return 2
            }
        }
    }

    /// The raw values are the API's and the project file's.
    enum ProRes: String, CaseIterable, Identifiable, Sendable {
        case lt, standard = "422", hq
        var id: String { rawValue }
        var label: String {
            switch self {
            case .lt: return "LT"
            case .standard: return "422"
            case .hq: return "HQ"
            }
        }
        /// Bits per pixel, from Apple's target rates at 1920 × 1080, 29.97 fps (102, 147 and 220 Mbit/s).
        var bitsPerPixel: Double {
            let mbits: Double
            switch self {
            case .lt: mbits = 102
            case .standard: mbits = 147
            case .hq: mbits = 220
            }
            return mbits * 1e6 / (1920 * 1080 * 29.97)
        }
    }

    var codec: Codec = .h264
    var quality: Quality = .normal
    var proRes: ProRes = .standard

    /// Bits per second of the picture. H.265 gives the same picture for 60 % of what H.264 takes.
    func pictureBitRate(inMovie: Bool, width: Int, height: Int, fps: Double) -> Double {
        let pixels = Double(width * height) * fps
        if inMovie { return pixels * proRes.bitsPerPixel }
        return max(2_000_000, pixels * 0.12) * quality.factor * (codec == .h265 ? 0.6 : 1)
    }

    /// Bits per second of the sound: 256 kbit/s in AAC, 24 bits uncompressed in a movie. Always stereo.
    static func soundBitRate(inMovie: Bool, sampleRate: Double) -> Double {
        inMovie ? sampleRate * 24 * 2 : 256_000
    }

    func estimatedBytes(inMovie: Bool, width: Int, height: Int, fps: Double, sampleRate: Double, seconds: Double) -> Double {
        (pictureBitRate(inMovie: inMovie, width: width, height: height, fps: fps)
         + Self.soundBitRate(inMovie: inMovie, sampleRate: sampleRate)) * seconds / 8
    }
}

/// The size and rate of the exported picture, as they are chosen: nil = those of the first picture of the range.
nonisolated struct VideoFrameChoice: Equatable, Sendable {
    var width: Int? = nil
    var height: Int? = nil
    var fps: Double? = nil

    static let sides = 16...8192
    static let rates = 1.0...120.0
    /// Both encoders want even sides.
    static func side(_ v: Int) -> Int { min(sides.upperBound, max(sides.lowerBound, v)) & ~1 }
    static func rate(_ v: Double) -> Double { min(rates.upperBound, max(rates.lowerBound, v)) }

    /// What the window's menus offer; any other size is typed.
    struct Size: Equatable, Sendable {
        var width: Int, height: Int
        var tag: String { "\(width)x\(height)" }
        init(_ w: Int, _ h: Int) { width = w; height = h }
    }
    static let sizes = [Size(3840, 2160), Size(2560, 1440), Size(1920, 1080), Size(1280, 720), Size(1080, 1920), Size(1080, 1080)]
    static let commonRates = [23.976, 24, 25, 29.97, 30, 50, 59.94, 60]
}

/// The pictures of a project as a video export takes them, frozen: what is shown, and what each picture is.
nonisolated struct VideoExportSource: Equatable, Sendable {
    struct Picture: Equatable, Sendable {
        var width: Int
        var height: Int
        var fps: Double
    }
    var index: VideoObjectIndex
    var pictures: [UUID: Picture]

    /// Without any picture (an image made by a shader card alone).
    static let defaultPicture = Picture(width: 1920, height: 1080, fps: 30)

    /// The first picture shown in `range`: at its start the front-most one, else the first that comes in. A fade
    /// that hides its first instants does not count; one that is muted or closed does.
    func firstPicture(in range: ClosedRange<Double>) -> Picture? {
        func shows(_ e: VideoPictureEntry, _ t: Double) -> Bool {
            pictures[e.id] != nil && VideoResolver.layer(of: e, at: t) != nil
        }
        let entries = index.entries.filter { !$0.isStage }
        let atStart = entries.enumerated().filter { shows($0.element, range.lowerBound) }
        if let front = atStart.min(by: { a, b in
            a.element.lanePath == b.element.lanePath ? a.offset < b.offset
                : a.element.lanePath.lexicographicallyPrecedes(b.element.lanePath) }) {
            return pictures[front.element.id]
        }
        var best: (t: Double, e: VideoPictureEntry)? = nil
        for e in entries.sorted(by: { $0.start < $1.start }) where range.contains(e.start) {
            if shows(e, e.start) { best = (e.start, e); break }
        }
        // Inside a loop a picture comes back at instants its own start does not say.
        let looping = entries.filter { $0.ancestors.contains { $0.loop != nil } }
        if !looping.isEmpty {
            let end = best?.t ?? range.upperBound
            let step = max(0.05, (end - range.lowerBound) / 20_000)
            var t = range.lowerBound
            search: while t < end {
                for e in looping where shows(e, t) { best = (t, e); break search }
                t += step
            }
        }
        return best.flatMap { pictures[$0.e.id] }
    }

    /// The frame of the file for `range`. The image a group is drawn in keeps its shape, at the file's size.
    func frame(for range: ClosedRange<Double>, choice: VideoFrameChoice) -> VideoExportFrame {
        let first = firstPicture(in: range)
            ?? index.entries.lazy.compactMap { pictures[$0.id] }.first ?? Self.defaultPicture
        let w = VideoFrameChoice.side(choice.width ?? first.width)
        let h = VideoFrameChoice.side(choice.height ?? first.height)
        let fps = VideoFrameChoice.rate(choice.fps ?? (first.fps > 1 ? first.fps : 30))
        var index = index
        let f = index.frame
        if f.width > 0, f.height > 0 {
            let k = min(CGFloat(w) / f.width, CGFloat(h) / f.height)
            index.frame = CGSize(width: max(1, (f.width * k).rounded()), height: max(1, (f.height * k).rounded()))
        }
        return VideoExportFrame(index: index, width: w, height: h, fps: fps)
    }
}

/// What a video export composes: the picture index frozen at the launch, and the frame of the file.
nonisolated struct VideoExportFrame: Sendable {
    var index: VideoObjectIndex
    var width: Int
    var height: Int
    var fps: Double
}
