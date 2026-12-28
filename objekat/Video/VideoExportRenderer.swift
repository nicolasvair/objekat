import Foundation
import AVFoundation
import CoreImage
import CoreVideo

// MARK: - The video export (plan-video §7, V6): the rendered mix + the composed picture → MP4 or MOV
//
// Runs AFTER the audio render of an export (`EditViewModel.runExport`): the mix is already a wave on
// disk, and this step walks the range frame by frame, composes each frame through THE picture graph of
// the preview and of `video.render_frame` — `VideoResolver.layers(at:)` for what is visible (windows,
// loops, fades, mute / solo), `VideoComposer` for the composition, `VideoEffectsRender.processor` for
// the image effects — and writes it with `AVAssetWriter`: H.264 or H.265 + AAC, or ProRes 422 + 24-bit PCM. AVFoundation only.
//
// Frame `n` shows the timeline instant `start + n / fps` (the frame index of an instant `t` is
// `round((t − start) × fps)`), and is stamped `n / fps` in the file. The frame size and rate are
// the export window's (@see `VideoExportSource.frame`); a picture of another shape is fitted, black around.
//
// The sources are read with one `AVAssetReader` per picture object, forward: a request ahead of the
// reader decodes up to it, a request behind it (a loop turning, a reversed picture) starts a new reader
// a little before it. Simple and exact; a reversed picture is slow (one restart per frame).

nonisolated enum VideoExportRenderer {

    struct Job: Sendable {
        var index: VideoObjectIndex
        var range: ClosedRange<Double>
        var width: Int
        var height: Int
        var fps: Double
        var encoding = VideoEncoding()
        /// A MOV, in ProRes; else an MP4.
        var isMovie = false
        /// A MOV whose empty places stay transparent (ProRes 4444), instead of black.
        var keepsTransparency = false
        /// A MOV whose sound is written in 32-bit float, as the wave holds it, instead of 24 bits.
        var keepsFloatSound = false
        /// The rendered mix (a wave): becomes the sound of the file.
        var audio: URL
        /// Where the file is written (a working file: the caller puts it in place).
        var destination: URL
    }

    enum Failure: LocalizedError {
        case noMetal
        case writer(String)
        case cancelled

        var errorDescription: String? {
            switch self {
            case .noMetal: return L("export.error.videoFailed", "Metal")
            case .writer(let s): return L("export.error.videoFailed", s)
            case .cancelled: return L("export.error.cancelled")
            }
        }
    }

    /// The frame duration for a nominal rate: NTSC rates (23.976, 29.97, 59.94) as 1001/…, the others
    /// rounded to a whole number of frames per second. 30 when the rate is unknown.
    /// BT.709 primaries and D65 with the 1.961 display gamma macOS applies to a BT.709 file.
    static let bt709DisplaySpace: CGColorSpace? = {
        let white: [CGFloat] = [0.9505, 1.0, 1.089]
        let gamma: [CGFloat] = [1.961, 1.961, 1.961]
        let matrix: [CGFloat] = [0.4124, 0.2126, 0.0193, 0.3576, 0.7152, 0.1192, 0.1805, 0.0722, 0.9505]
        return CGColorSpace(calibratedRGBWhitePoint: white, blackPoint: nil, gamma: gamma, matrix: matrix)
    }()

    static func frameDuration(_ fps: Double) -> CMTime {
        let f = fps > 1 ? min(fps, 240) : 30
        let ntsc = f * 1001 / 1000
        if abs(f - f.rounded()) > 0.01, abs(ntsc - ntsc.rounded()) < 0.02 {
            return CMTime(value: 1001, timescale: CMTimeScale(ntsc.rounded()) * 1000)
        }
        return CMTime(value: 1, timescale: CMTimeScale(max(1, f.rounded())))
    }

    /// The rate a file asked for `fps` really has.
    static func exactRate(_ fps: Double) -> Double {
        let d = frameDuration(fps)
        return Double(d.timescale) / Double(d.value)
    }

    /// True when at every frame of `job` an opaque picture fills the canvas: no hole, no fade, nothing to see through.
    static func isOpaque(_ job: Job) async -> Bool {
        let canvas = CGSize(width: max(16, job.width & ~1), height: max(16, job.height & ~1))
        let fps = exactRate(job.fps)
        let count = max(1, Int(((job.range.upperBound - job.range.lowerBound) * fps - 1e-6).rounded(.up)))
        var covers: [String: VideoCover.Source?] = [:]
        for n in 0..<count {
            let layers = VideoResolver.layers(at: job.range.lowerBound + Double(n) / fps, in: job.index)
            for l in layers.pictures where covers[l.filePath] == nil {
                covers[l.filePath] = .some(await SourceReader.make(path: l.filePath)?.cover)
            }
            guard layers.contains(where: { VideoCover.fills($0, covers[$0.filePath] ?? nil, canvas: canvas) }) else { return false }
        }
        return true
    }

    /// Writes the file. Blocking work inside: call it from a detached task. `progress` gets 0…1 (the
    /// frames written), `isCancelled` is read every frame; a cancelled or failed export leaves no file.
    static func render(_ job: Job, progress: @escaping @Sendable (Double) -> Void,
                       isCancelled: @escaping @Sendable () -> Bool) async throws {
        let fm = FileManager.default
        try? fm.removeItem(at: job.destination)
        do {
            try await write(job, progress: progress, isCancelled: isCancelled)
        } catch {
            try? fm.removeItem(at: job.destination)
            throw error
        }
    }

    private static func write(_ job: Job, progress: @escaping @Sendable (Double) -> Void,
                              isCancelled: @escaping @Sendable () -> Bool) async throws {
        guard let composer = VideoComposer() else { throw Failure.noMetal }
        let w = max(16, job.width & ~1), h = max(16, job.height & ~1)   // the encoders want even sides
        let size = CGSize(width: w, height: h)
        let frameDur = frameDuration(job.fps)
        let fps = Double(frameDur.timescale) / Double(frameDur.value)
        let duration = max(0, job.range.upperBound - job.range.lowerBound)
        let frameCount = max(1, Int((duration * fps - 1e-6).rounded(.up)))

        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: job.destination, fileType: job.isMovie ? .mov : .mp4) }
        catch { throw Failure.writer(error.localizedDescription) }
        writer.shouldOptimizeForNetworkUse = true

        // Picture: BT.709. ProRes sets its own rate; the others are given one (≈ 7.5 Mbit/s in H.264 at 1080p30).
        let codec: AVVideoCodecType
        if job.isMovie {
            switch job.encoding.proRes {
            case _ where job.keepsTransparency: codec = .proRes4444
            case .lt: codec = .proRes422LT
            case .standard: codec = .proRes422
            case .hq: codec = .proRes422HQ
            }
        } else {
            codec = job.encoding.codec == .h265 ? .hevc : .h264
        }
        var pictureSettings: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]]
        if !job.isMovie {
            var compression: [String: Any] = [
                AVVideoAverageBitRateKey: Int(job.encoding.pictureBitRate(inMovie: false, width: w, height: h, fps: fps)),
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: max(1, Int((fps * 2).rounded()))]
            if codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
            pictureSettings[AVVideoCompressionPropertiesKey] = compression
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: pictureSettings)
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey as String: true])
        guard writer.canAdd(videoInput) else { throw Failure.writer("video input") }
        writer.add(videoInput)

        // Sound: the rendered wave. AAC is encoded from float; a movie takes the 24 bits as they were rendered.
        let audioAsset = AVURLAsset(url: job.audio)
        guard let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first else {
            throw Failure.writer("no audio in the render")
        }
        var channels = 2, sampleRate = 48000.0
        if let desc = try await audioTrack.load(.formatDescriptions).first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
            channels = max(1, min(2, Int(asbd.mChannelsPerFrame)))
            sampleRate = asbd.mSampleRate
        }
        let audioReader: AVAssetReader
        do { audioReader = try AVAssetReader(asset: audioAsset) }
        catch { throw Failure.writer(error.localizedDescription) }
        let pcm: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: job.keepsFloatSound ? 32 : 24,
            AVLinearPCMIsFloatKey: job.keepsFloatSound,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false]
        let audioOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: job.isMovie ? pcm : [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false])
        audioOutput.alwaysCopiesSampleData = false
        guard audioReader.canAdd(audioOutput) else { throw Failure.writer("audio reader") }
        audioReader.add(audioOutput)
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: job.isMovie
            ? pcm.merging([AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels]) { a, _ in a } : [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: channels == 1 ? 128_000 : 256_000])
        audioInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(audioInput) else { throw Failure.writer("audio input") }
        writer.add(audioInput)

        guard audioReader.startReading() else {
            throw Failure.writer(audioReader.error?.localizedDescription ?? "audio reader")
        }
        guard writer.startWriting() else {
            throw Failure.writer(writer.error?.localizedDescription ?? "writer")
        }
        writer.startSession(atSourceTime: .zero)

        // Reads the sources and, for a datamosh, walks its history first — from before the range if it must.
        let walker = VideoMoshWalker(index: job.index, size: size, composer: composer)
        var n = 0
        var videoDone = false, audioDone = false
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
        let bounds = CGRect(origin: .zero, size: size)
        // The file is tagged BT.709, and macOS decodes such a file with a pure 1.961 gamma (what
        // QuickTime and our own reader show). The pixels are encoded with that same curve, so the file
        // reads back as the preview shows it (sRGB-encoded pixels came back ~10/255 brighter, measured).
        let fileSpace = VideoExportRenderer.bt709DisplaySpace ?? composer.colorSpace

        while !(videoDone && audioDone) {
            if isCancelled() {
                writer.cancelWriting()
                audioReader.cancelReading()
                throw Failure.cancelled
            }
            if writer.status == .failed {
                throw Failure.writer(writer.error?.localizedDescription ?? "writer")
            }
            var worked = false
            if !videoDone, videoInput.isReadyForMoreMediaData {
                worked = true
                if n < frameCount {
                    let t = job.range.lowerBound + Double(n) / fps
                    await walker.advance(to: t, isCancelled: isCancelled)
                    if isCancelled() { continue }
                    let inputs = await walker.inputs(at: t)
                    // The composer flips its image once for a Metal texture; a pixel buffer is drawn
                    // upright, so the flip is undone here.
                    let image = composer.image(for: inputs, size: size, isTransparent: job.keepsTransparency).transformed(by: flip)
                    guard let pool = adaptor.pixelBufferPool else { throw Failure.writer("pixel buffer pool") }
                    var pb: CVPixelBuffer?
                    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let pb else {
                        throw Failure.writer("pixel buffer")
                    }
                    if job.keepsTransparency {
                        CVBufferSetAttachment(pb, kCVImageBufferAlphaChannelModeKey, kCVImageBufferAlphaChannelMode_PremultipliedAlpha, .shouldPropagate)
                    }
                    composer.context.render(image, to: pb, bounds: bounds, colorSpace: fileSpace)
                    guard adaptor.append(pb, withPresentationTime: CMTimeMultiply(frameDur, multiplier: Int32(n))) else {
                        throw Failure.writer(writer.error?.localizedDescription ?? "append frame")
                    }
                    n += 1
                    progress(Double(n) / Double(frameCount))
                } else {
                    videoInput.markAsFinished()
                    videoDone = true
                }
            }
            if !audioDone, audioInput.isReadyForMoreMediaData {
                worked = true
                if let sample = audioOutput.copyNextSampleBuffer() {
                    guard audioInput.append(sample) else {
                        throw Failure.writer(writer.error?.localizedDescription ?? "append audio")
                    }
                } else {
                    audioInput.markAsFinished()
                    audioDone = true
                }
            }
            if !worked { try? await Task.sleep(nanoseconds: 1_000_000) }
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw Failure.writer(writer.error?.localizedDescription ?? "finish")
        }
    }

    // MARK: One picture's source, read forward

    final class SourceReader {
        let path: String
        let orientation: CGImagePropertyOrientation
        /// What the file hides behind it.
        let cover: VideoCover.Source?
        private let asset: AVURLAsset
        private let track: AVAssetTrack
        private var reader: AVAssetReader?
        private var output: AVAssetReaderTrackOutput?
        private var current: (buffer: CVPixelBuffer, pts: Double)?
        private var next: (buffer: CVPixelBuffer, pts: Double)?

        private init(path: String, asset: AVURLAsset, track: AVAssetTrack, orientation: CGImagePropertyOrientation,
                     cover: VideoCover.Source?) {
            self.cover = cover
            self.path = path; self.asset = asset; self.track = track; self.orientation = orientation
        }

        /// nil when the file cannot be read (it is then left black, as the preview leaves it).
        static func make(path: String) async -> SourceReader? {
            let asset = AVURLAsset(url: URL(fileURLWithPath: path))
            guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return nil }
            var o = CGImagePropertyOrientation.up
            if let t = try? await track.load(.preferredTransform) { o = VideoPlayerSlot.orientation(of: t) }
            return SourceReader(path: path, asset: asset, track: track, orientation: o,
                                cover: await VideoPlayerSlot.coverSource(of: track))
        }

        /// The frame shown at source instant `s`: the last one whose timestamp is ≤ `s` (the first one
        /// before the start of the file).
        func frame(at s: Double) -> CVPixelBuffer? {
            let target = max(0, s) + VideoPlayerSlot.frameEpsilon
            if reader == nil || current == nil || target < current!.pts || target - current!.pts > 4 {
                restart(at: target)
            }
            while let n = next, n.pts <= target {
                current = n
                next = read()
            }
            return current?.buffer
        }

        private func restart(at target: Double) {
            reader?.cancelReading()
            reader = nil; output = nil; current = nil; next = nil
            guard let r = try? AVAssetReader(asset: asset) else { return }
            let o = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
                kCVPixelBufferMetalCompatibilityKey as String: true])
            o.alwaysCopiesSampleData = false
            guard r.canAdd(o) else { return }
            r.add(o)
            r.timeRange = CMTimeRange(start: CMTime(seconds: max(0, target - 0.25), preferredTimescale: 90_000),
                                      duration: .positiveInfinity)
            guard r.startReading() else { return }
            reader = r; output = o
            current = read()
            next = read()
        }

        private func read() -> (buffer: CVPixelBuffer, pts: Double)? {
            guard let output else { return nil }
            while let sample = output.copyNextSampleBuffer() {
                if let image = CMSampleBufferGetImageBuffer(sample) {
                    return (image, CMSampleBufferGetPresentationTimeStamp(sample).seconds)
                }
            }
            return nil
        }
    }
}
