import Foundation

// MARK: - The view-model's door onto the picture index (plan-video §4.3)
//
// The walk itself is `VideoObjectIndex.init(items:)` (VideoObjectIndex+Items.swift).

extension EditViewModel {

    /// The picture objects of the document, with their ancestors' windows and what the listening
    /// composition (mute, stem mute, solo) says of each. Cached until `items` or `audibility` changes —
    /// the display link asks for it at the screen's rate, through a copy published by
    /// `VideoPreviewController`, never by reading the view-model from the render thread.
    var videoObjectIndex: VideoObjectIndex {
        if let c = videoObjectIndexCache { return c }
        let built = makeVideoObjectIndex(audibility)
        videoObjectIndexCache = built
        return built
    }

    private func makeVideoObjectIndex(_ audibility: AudibilitySnapshot) -> VideoObjectIndex {
        var built = VideoObjectIndex(items: items, audibility: audibility)
        built.tempo = tempo
        built.beatsPerBar = timeSigNumerator
        if let size = firstPicture(in: built)?.pixelSize { built.frame = CGSize(width: size.width, height: size.height) }
        return built
    }
}

/// What a video export composes: the picture index frozen at the launch, and the frame of the file —
/// the size and rate of the FIRST picture of the project; 1920 × 1080 at 30 when its images are only made by
/// Hydra cards on groups.
struct VideoExportFrame: Sendable {
    var index: VideoObjectIndex
    var width: Int
    var height: Int
    var fps: Double
}

extension EditViewModel {

    private func firstPicture(in index: VideoObjectIndex) -> VideoFacet? {
        index.entries.lazy.filter { !$0.isStage }.compactMap { self.find(id: $0.id)?.video }.first
    }

    /// nil when the project shows nothing: no video export then.
    var videoExportFrame: VideoExportFrame? {
        let index = audibility.soloActive ? makeVideoObjectIndex(audibilityOfFile) : videoObjectIndex   // no solo in a file (S-EXP-04)
        guard !index.isEmpty else { return nil }
        let fps = firstPicture(in: index)?.nominalFPS ?? 0
        return VideoExportFrame(index: index, width: Int(index.frame.width), height: Int(index.frame.height),
                                fps: fps > 1 ? fps : 30)
    }

    /// True when the project shows an image: a picture object, or a group drawn by a Hydra card.
    var canExportVideo: Bool { !videoObjectIndex.isEmpty }
}
