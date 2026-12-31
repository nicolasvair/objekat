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
        built.beatUnit = timeSigDenominator
        if let size = firstPicture(in: built)?.pixelSize { built.frame = CGSize(width: size.width, height: size.height) }
        return built
    }
}

extension EditViewModel {

    private func firstPicture(in index: VideoObjectIndex) -> VideoFacet? {
        index.entries.lazy.filter { !$0.isStage }.compactMap { self.find(id: $0.id)?.video }.first
    }

    /// The pictures as a file shows them; nil when the project shows nothing: no video export then.
    var videoExportSource: VideoExportSource? {
        let index = audibility.soloActive ? makeVideoObjectIndex(audibilityOfFile) : videoObjectIndex   // no solo in a file (S-EXP-04)
        guard !index.isEmpty else { return nil }
        var pictures: [UUID: VideoExportSource.Picture] = [:]
        for e in index.entries where !e.isStage {
            guard let v = find(id: e.id)?.video else { continue }
            pictures[e.id] = .init(width: v.pixelSize.width, height: v.pixelSize.height, fps: v.nominalFPS)
        }
        return VideoExportSource(index: index, pictures: pictures)
    }

    /// True when the project shows an image: a picture object, or a group drawn by a shader card.
    var canExportVideo: Bool { !videoObjectIndex.isEmpty }
}
