import AVFoundation

// MARK: - The image of a consolidated object (M-VID-08)
//
// Consolidating a content that shows an image writes, next to its wave, a movie of the same base name: the
// image composed by the export's own renderer (@see VideoExportRenderer) and the wave's sound. The engines
// read the wave, the image is read from the movie, both from the same position 0. Instances carry the
// movie's `VideoFacet`, as they carry their wave's path (@see SoundObject.isPicture / showsPicture).

extension EditViewModel {

    /// The completion of a bake's audio render, with the image step before it when `content` shows an image.
    /// `content` is what is being rendered, at its place in the timeline, over `start…end`; `key` wears the circle.
    func withBakedPicture(of content: SoundObject, key: UUID, wav: URL, start: Double, end: Double,
                          then completion: @escaping (Bool) -> Void) -> (Bool) -> Void {
        // The result is laid in the document it was asked in: at once, or when its tab is back.
        let work = self.work
        let completion: (Bool) -> Void = { ok in
            work.land { stillThere in
                if stillThere { completion(ok) } else { Self.discardBake(wav, of: work) }
            }
        }
        guard let source = pictureSource(of: content) else { return completion }
        let frame = source.frame(for: start...end, choice: VideoFrameChoice())   // the first picture's size and rate
        let proRes = ObjekatPreferences.shared.consolidatedProRes
        let flag = ExportCancelFlag()
        work.pictureBakes[key] = PictureBake(flag: flag)
        return { [weak self] ok in
            guard let self else { return }
            // Pictures alone make no sound, and an engine may answer that there was nothing to render.
            let ok = ok || (work.cancelledBakes[key] == nil && Self.holdsPicturesOnly(content)
                            && Self.writeSilence(to: wav, duration: end - start, rate: self.engine?.currentSampleRate() ?? 0))
            guard ok, work.cancelledBakes[key] == nil else {
                work.pictureBakes[key] = nil
                completion(ok); return
            }
            let sink: @MainActor @Sendable (Double) -> Void = { p in work.pictureBakes[key]?.progress = p }
            let movie = URL(fileURLWithPath: SoundObject.consolidatePicturePath(forWave: wav.path))
            Task { @MainActor in
                let failure: String? = await Task.detached(priority: .userInitiated) {
                    do {
                        var job = VideoExportRenderer.Job(index: frame.index, range: start...end,
                                                          width: frame.width, height: frame.height, fps: frame.fps,
                                                          isMovie: true, audio: wav, destination: movie)
                        job.encoding.proRes = proRes
                        job.keepsFloatSound = true
                        job.keepsTransparency = await !VideoExportRenderer.isOpaque(job)
                        try await VideoExportRenderer.render(job, progress: { p in Task { @MainActor in sink(p) } },
                                                             isCancelled: { flag.isCancelled })
                        return nil
                    } catch {
                        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    }
                }.value
                work.pictureBakes[key] = nil
                if let failure {
                    if !flag.isCancelled { NSLog("[OBJECT] image of a consolidated object not written: \(failure)") }
                    Self.discardBake(wav, of: work)
                } else {
                    work.bakedPictures[wav.lastPathComponent] = VideoFacet(
                        pixelSize: VideoSize(width: frame.width, height: frame.height),
                        nominalFPS: VideoExportRenderer.exactRate(frame.fps))
                }
                completion(failure == nil)
            }
        }
    }

    /// Nothing in `o` can sound: every clip is a picture, and no plugin nor instrument is on a group.
    private static func holdsPicturesOnly(_ o: SoundObject) -> Bool {
        if case .group(let children, _) = o.kind {
            return o.plugins.isEmpty && o.instruments.isEmpty && children.allSatisfy(holdsPicturesOnly)
        }
        return o.isPicture
    }

    private static func writeSilence(to url: URL, duration: Double, rate: Double) -> Bool {
        let rate = rate > 0 ? rate : 48_000
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                       AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true]
        try? FileManager.default.removeItem(at: url)
        guard let file = try? AVAudioFile(forWriting: url, settings: settings),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else { return false }
        var left = Int((duration * rate).rounded())       // the buffer is born zeroed
        while left > 0 {
            buffer.frameLength = AVAudioFrameCount(min(left, 65_536))
            guard (try? file.write(from: buffer)) != nil else { return false }
            left -= Int(buffer.frameLength)
        }
        return true
    }

    /// The image `content` shows by itself: no solo, no stem, nothing of what is around it.
    private func pictureSource(of content: SoundObject) -> VideoExportSource? {
        var index = VideoObjectIndex(items: [content])
        guard !index.isEmpty else { return nil }
        index.tempo = tempo
        index.beatsPerBar = timeSigNumerator
        index.beatUnit = timeSigDenominator
        var pictures: [UUID: VideoExportSource.Picture] = [:]
        func walk(_ o: SoundObject) {
            if o.isClip, let v = o.video {
                pictures[o.id] = .init(width: v.pixelSize.width, height: v.pixelSize.height, fps: v.nominalFPS)
            }
            if case .group(let children, _) = o.kind { children.forEach(walk) }
        }
        walk(content)
        if let first = index.entries.lazy.compactMap({ pictures[$0.id] }).first { index.frame = CGSize(width: first.width, height: first.height) }
        return VideoExportSource(index: index, pictures: pictures)
    }

    /// The image just written beside `wav`, for the definition being recorded. Read once.
    func takeBakedPicture(for wav: URL) -> VideoFacet? { bakedPictures.removeValue(forKey: wav.lastPathComponent) }

    /// Removes what a bake wrote and nothing will read.
    func discardBake(_ wav: URL) { Self.discardBake(wav, of: work) }

    private static func discardBake(_ wav: URL, of work: DocumentWork) {
        try? FileManager.default.removeItem(at: wav)
        if work.bakedPictures.removeValue(forKey: wav.lastPathComponent) != nil {
            try? FileManager.default.removeItem(atPath: SoundObject.consolidatePicturePath(forWave: wav.path))
        }
    }

    /// `o`, a closed instance, with the image of its definition as it is now.
    func withConsolidatePicture(_ o: SoundObject) -> SoundObject {
        guard let defID = o.consolidateID, o.isClip else { return o }
        var n = o
        n.video = consolidateDefinitions[defID]?.picture
        return n
    }
}

/// The image step of a bake under way.
struct PictureBake {
    /// The share of the circle taken by the sound, rendered first.
    static let soundShare = 0.3
    var flag: ExportCancelFlag
    var progress: Double?
}
