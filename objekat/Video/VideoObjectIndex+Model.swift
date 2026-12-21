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
        var built = VideoObjectIndex(items: items, audibility: audibility)
        built.tempo = tempo
        built.beatsPerBar = timeSigNumerator
        videoObjectIndexCache = built
        return built
    }
}

/// What a video export composes: the picture index frozen at the launch, and the frame of the file —
/// the size and rate of the FIRST picture of the project.
struct VideoExportFrame: Sendable {
    var index: VideoObjectIndex
    var width: Int
    var height: Int
    var fps: Double
}

extension EditViewModel {

    /// nil when the project holds no picture: no video export then.
    var videoExportFrame: VideoExportFrame? {
        let index = videoObjectIndex
        guard let first = index.entries.first(where: { find(id: $0.id)?.video != nil }),
              let facet = find(id: first.id)?.video else { return nil }
        return VideoExportFrame(index: index, width: facet.pixelSize.width, height: facet.pixelSize.height,
                                fps: facet.nominalFPS > 1 ? facet.nominalFPS : first.nominalFPS)
    }

    /// True when the project holds at least one picture object (the MP4 format is offered).
    var canExportVideo: Bool { !videoObjectIndex.isEmpty }
}
