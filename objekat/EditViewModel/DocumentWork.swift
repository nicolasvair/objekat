import Foundation
import Perception

// THE WORK A DOCUMENT HAS UNDER WAY (M-PRJ-17).
//
// A consolidation renders and a video import copies OUTSIDE the document, and only lay their result in it at the
// end. Each document therefore holds its own `DocumentWork`: what runs, and the results waiting to be laid. A tab
// that leaves the front takes it along (@see ParkedProject), and the one that arrives brings its own; a task keeps
// the work it was started in, never "the one in front". A result that comes while its document is away waits
// here, and is laid as soon as the tab is back.

@MainActor @Perceptible
final class DocumentWork {
    // The consolidations (@see the properties of the same names of EditViewModel).
    var bakingIDs: Set<UUID> = []
    var recomputingConsolidateIDs: Set<UUID> = []
    @PerceptionIgnored var launchPrints: [UUID: RenderLaunchPrint] = [:]
    @PerceptionIgnored var bakeLaunchModelPrints: [UUID: RenderLaunchPrint] = [:]
    @PerceptionIgnored var cancelledBakes: [UUID: Bool] = [:]
    @PerceptionIgnored var bakeRenderKeys: [UUID: UUID] = [:]
    @PerceptionIgnored var recomputeRenderKeys: [UUID: UUID] = [:]
    @PerceptionIgnored var pictureBakes: [UUID: PictureBake] = [:]
    @PerceptionIgnored var bakedPictures: [String: VideoFacet] = [:]
    @PerceptionIgnored var isCascadingRebake = false
    @PerceptionIgnored var cascadeFailedDefs: Set<UUID> = []
    @PerceptionIgnored var cascadeRebakeCount = 0
    /// Copies laid in the engine for a render, out of the document: they leave with it.
    @PerceptionIgnored var engineCopies: [UUID: SoundObject] = [:]

    // The video imports.
    var videoImportsInFlight = 0
    var videoImportCancels: [UUID: VideoImportCancel] = [:]
    var videoImportJobs: [VideoImportJob] = []

    // MARK: Laying a result

    enum Place { case front, away, gone }
    @PerceptionIgnored private(set) var place = Place.front
    @PerceptionIgnored private var waiting: [(Bool) -> Void] = []

    /// Runs `body` as soon as the document is in front: now, or when its tab comes back. `false` = it is gone.
    func land(_ body: @escaping (_ stillThere: Bool) -> Void) {
        switch place {
        case .front: body(true)
        case .away:  waiting.append(body)
        case .gone:  body(false)
        }
    }

    /// The same for a task: true once the document is in front, false if it is gone.
    func inFront() async -> Bool {
        await withCheckedContinuation { done in land { done.resume(returning: $0) } }
    }

    func leaveFront() { place = .away }

    func comeBack() {
        place = .front
        // One of them may take the front away again: the rest then waits for the next return.
        while place == .front, !waiting.isEmpty { waiting.removeFirst()(true) }
    }

    /// The document is replaced or closed: nothing will be laid any more.
    func abandon() {
        place = .gone
        bakingIDs = []; recomputingConsolidateIDs = []; isCascadingRebake = false
        let left = waiting
        waiting = []
        left.forEach { $0(false) }
    }

    // MARK: What it holds back

    var isRendering: Bool { !bakingIDs.isEmpty || !recomputingConsolidateIDs.isEmpty || isCascadingRebake }

    /// Why the document cannot be closed, reloaded or moved now: an i18n key, nil when nothing runs.
    var closeBlocker: String? {
        if isRendering { return "tabs.close.refused.render" }
        if videoImportsInFlight > 0 { return "tabs.close.refused.videoImport" }
        return nil
    }
}
