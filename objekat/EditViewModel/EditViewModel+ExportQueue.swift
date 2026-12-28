import AppKit

// THE EXPORT QUEUE — exports prepared now, rendered later, one after the other.
//
// The problem it answers: an export used to need the project in front of the hand for its whole
// preparation, and a batch of exports (one per region, or several formats, or several projects) had to
// be launched one at a time by somebody watching. Here, "add to the queue" FREEZES the project as it is
// at that instant — the settings, the files it will write, and a copy of the engine's state tree (the
// engine side: `OBJEngineCore.freezeExportSnapshotForRanges:`) — and the queue renders the elements one
// after the other from those copies, while the project is edited, closed, or replaced by another tab.
//
// What an element IS: frozen settings (the range imposed, the name resolved, always on a copy) + a frozen
// copy + the identities of the source files the project read. A regions batch is ONE element: one frozen
// copy holding one range per region, each region cloned afresh from it when its turn comes. Elements are
// strictly sequential. The clone (which instantiates the plug-ins, on the main thread) is made at the
// element's turn, never at the add: a queue of thirty elements does not hold thirty instantiated projects.
//
// WHERE IT SITS. The element's render is an ordinary `runExport` / `launchNextBatchRegion` whose source is
// `.snapshot` instead of `.live` (@see ExportRenderSource): the progress, the waveform, the cancel, the
// MP3 / FLAC path and the placing of the file are the existing ones. The queue only decides WHEN the next
// one starts, from the two places where a render ends (`exportQueueRenderDidEnd`).
//
// The decisions that shape the rest (the user's, in order of the plan):
//   • before every freeze the engine is made to follow the model (`addToExportQueue`): a freeze that
//     read a lagging engine would render what the project WAS a debounce ago;
//   • an element aiming at the file of another one is refused (M-EXP-13);
//   • an export launched OUTSIDE the queue while the queue is active is refused ("add it to the queue");
//     with the queue paused it is allowed, and the queue waits for it;
//   • a source file gone at the element's turn fails the element (`sourceMissing`); one that changed
//     since the freeze is rendered with a warning;
//   • the runner waits for a recording to end before starting an element (not for playback);
//   • failures are not alerted one by one: ONE summary when the queue empties;
//   • quitting with exports under way asks ONE question first (`confirmQuitDespiteExports`); the queue is
//     never saved, a relaunch starts empty.

// MARK: - What an element carries

/// The identity of a source file at the moment of the freeze: how the render notices, at the element's
/// turn, that a file has gone away (the element fails) or been rewritten (it renders, with a warning).
struct ExportSourceFingerprint: Equatable {
    var path: String
    var size: Int64
    var modified: Date
}

/// Everything the runner needs to render one element, frozen when it was added.
struct ExportQueuePayload {
    /// `renderInBackground` true, name resolved, and for a single render the range imposed
    /// (`explicitRange`). For a regions batch the targets below are the truth.
    var settings: ExportSettings
    /// Non-nil: the element is a regions batch (one range of the frozen copy per target, in this order).
    var batchTargets: [ExportBatch.Target]?
    /// The engine's frozen copy. Released when the element ends (or is removed).
    var snapshotID: String
    var projectName: String
    var sources: [ExportSourceFingerprint]
    /// A video: what the project shows, frozen with the copy.
    var pictures: VideoExportSource?
    /// What the freeze cost on the main thread, for the journal and the API.
    var snapshotMs: Double
}

/// What `addToExportQueue` answers.
struct ExportQueueAdded {
    var itemID: UUID
    /// 0-based place among the elements waiting (0 = next), at the moment of the add.
    var position: Int
    var project: String
    var files: [URL]
    var snapshotMs: Double
}

/// Why an element was not added. The interface reads `title` / `info` (localised, through the keys the
/// panel already uses); the API words its own errors (@see Commands+ExportQueue).
enum ExportQueueRefusal: Error, Equatable {
    case noEngine
    /// A DIRECT render is reading the live project: a freeze now would race it.
    case directRunning
    /// A project is loading or a tab is switching.
    case busy
    case emptyRange(inOut: Bool)
    case noObjects
    case folder(String)
    case noRegions
    /// The overwrite question was answered no.
    case overwriteDeclined
    /// Sounds cannot be found, and the hand chose not to export without them.
    case missingDeclined
    case freezeFailed
    /// Another export is going to write this file.
    case sameFile(String)
    /// Two regions of the element would write this one name.
    case sameRegionName(String)
    /// A video of a project that shows nothing.
    case noPicture

    var title: String {
        switch self {
        case .directRunning: return L("export.queue.error.active.title")
        case .emptyRange, .noObjects: return L("export.error.emptyRange.title")
        case .folder: return L("export.error.folder.title")
        case .noRegions: return L("export.error.noRegions.title")
        case .noPicture: return L("export.error.noPicture.title")
        case .sameFile, .sameRegionName: return L("export.error.sameFile.title")
        default: return L("export.phase.failed")
        }
    }

    var info: String {
        switch self {
        case .noEngine, .freezeFailed: return L("export.error.renderFailed")
        case .directRunning: return L("export.queue.error.directRunning")
        case .busy: return L("tabs.switch.refused.loading")
        case .emptyRange(let inOut): return inOut ? L("export.error.emptyRange.info") : L("export.error.noObjects.info")
        case .noObjects: return L("export.error.noObjects.info")
        case .folder(let name): return L("export.error.folder.info", name)
        case .noRegions: return L("export.error.noRegions.info")
        case .overwriteDeclined, .missingDeclined: return L("common.cancel")
        case .noPicture: return L("export.error.noPicture.info")
        case .sameFile(let name): return L("export.error.sameFile.info", name)
        case .sameRegionName(let name): return L("export.error.sameRegionName.info", name)
        }
    }
}

extension EditViewModel {

    // MARK: - Adding

    /// Freezes the project as it is NOW and queues an export of it. Asynchronous only because the engine is
    /// first brought up to date with the model (a short wait for the debounces that are still pending);
    /// the freeze and the add themselves are one uninterrupted stretch.
    ///
    /// Refused (nothing frozen, nothing added) when a DIRECT render is reading the live project, when a
    /// project is loading, when the range / folder / regions are unusable, or when the overwrite question
    /// is answered no. The overwrite question is asked ONCE, here, for every file of the element — a
    /// queue that stopped to ask at its turn would defeat its purpose.
    func addToExportQueue(_ settings: ExportSettings, persistingPreferences: Bool)
        async -> Result<ExportQueueAdded, ExportQueueRefusal> {
        guard let engine else { return .failure(.noEngine) }
        if let refusal = exportQueueAddRefusal() { return .failure(refusal) }

        // The engine follows the model. A deferred sync or a consolidated-object mirror still pending would
        // leave the engine a step behind what the user sees, and the freeze reads the engine.
        let deadline = Date().addingTimeInterval(3)
        while (liveMirrorWorkItem != nil || bridgeSyncScheduled) && Date() < deadline {
            try? await Task.compatSleep(.milliseconds(20))
        }
        // Whatever happened while we waited (another command, a tab switch): look again.
        if let refusal = exportQueueAddRefusal() { return .failure(refusal) }
        syncBridge(force: true)

        // The settings the element will keep: always on a copy, never the panel's own range markers.
        if settings.format.isVideo, !canExportVideo { return .failure(.noPicture) }
        var s = settings
        s.renderInBackground = true
        let isBatch = s.rangeMode == .regions && s.explicitRange == nil

        // The folder.
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: s.folder.path, isDirectory: &isDir), isDir.boolValue,
              fm.isWritableFile(atPath: s.folder.path) else {
            return .failure(.folder(s.folder.lastPathComponent))
        }

        // What it will render, and the files it will write.
        var targets: [ExportBatch.Target]? = nil
        var ranges: [[NSNumber]] = []
        var files: [URL] = []
        if isBatch {
            if let ids = s.regionIDs, !Set(ids).isSubset(of: Set(exportRegions.map(\.id))) {
                return .failure(.noRegions)
            }
            let found = exportRegionTargets(ids: s.regionIDs, template: s.regionsNameTemplate, settings: s)
            guard !found.isEmpty else { return .failure(.noRegions) }
            targets = found
            ranges = found.map { [NSNumber(value: $0.start), NSNumber(value: $0.end)] }
            files = found.map { t in
                s.folder.appendingPathComponent(t.fileBase).appendingPathExtension(s.format.fileExtension)
            }
        } else {
            s = resolvingLaunchName(s)
            guard let range = exportTimeRange(for: s) else {
                return .failure(s.rangeMode == .inOut ? .emptyRange(inOut: true) : .noObjects)
            }
            s.spanIsWholeProject = s.letsTailsFinish
            s.explicitRange = range
            s.resolvesNameAtLaunch = false
            ranges = [[NSNumber(value: range.lowerBound),
                       NSNumber(value: range.upperBound + (s.spanIsWholeProject ? ExportTail.longest : 0))]]
            files = [s.destinationURL]
        }
        s.regionIDs = nil

        // Two exports never write the same file.
        if let targets, let name = exportRegionNameClash(targets) { return .failure(.sameRegionName(name)) }
        if let taken = exportQueue.collisions(files: files, alsoAgainst: exportDestinationsOutsideQueue()).first {
            return .failure(.sameFile(taken.lastPathComponent))
        }

        let spans = ranges.map { $0[0].doubleValue...$0[1].doubleValue }
        guard confirmExportWithoutMissingSounds(in: spans), confirmVideoExportWithoutLanguages(s, in: spans) else {
            return .failure(.missingDeclined)
        }

        // One question for the whole element, about what is on the disk NOW.
        let existing = files.filter { fm.fileExists(atPath: $0.path) }
        if !existing.isEmpty {
            let ok: Bool
            if isBatch {
                ok = confirm(Ln("export.regions.overwrite.title", existing.count, existing.count),
                             L("export.regions.overwrite.info", s.folder.lastPathComponent),
                             yes: L("export.overwrite.replace"), no: L("common.cancel"), api: "overwrite")
            } else {
                ok = confirmOverwrite(files[0])
            }
            if !ok { return .failure(.overwriteDeclined) }
        }

        if persistingPreferences { persistExportPreferences(s) }

        // The freeze: the one moment the live project is read.
        let t0 = CFAbsoluteTimeGetCurrent()
        guard let snapshotID = engine.freezeExportSnapshot(forRanges: ranges) else {
            return .failure(.freezeFailed)
        }
        let pictures = s.format.isVideo ? videoExportSource : nil
        let sources = exportSourceFingerprints()
        let snapshotMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        NSLog("[PERF] export queue : gel pris en %.0f ms (%d plage(s), %d source(s))", snapshotMs, ranges.count, sources.count)

        let label: String
        if isBatch {
            let names = files.prefix(3).map(\.lastPathComponent).joined(separator: ", ")
            label = files.count > 3 ? names + ", …" : names
        } else {
            label = files[0].lastPathComponent
        }
        let payload = ExportQueuePayload(settings: s, batchTargets: targets, snapshotID: snapshotID,
                                         projectName: projectName, sources: sources,
                                         pictures: pictures, snapshotMs: snapshotMs)
        let id = exportQueue.append(projectName: projectName, label: label, plannedFiles: files,
                                    payload: payload)
        exportQueueSummary = nil
        let position = exportQueue.position(of: id) ?? 0
        schedulePumpExportQueue()
        return .success(ExportQueueAdded(itemID: id, position: position, project: projectName, files: files,
                                         snapshotMs: snapshotMs))
    }

    /// What forbids a freeze right now. A DIRECT render (by hand, or a batch of direct renders) reads the live
    /// Edit from end to end, and the freeze would flush and copy it under its feet; a render on a copy owns
    /// its own Edit and is no obstacle.
    private func exportQueueAddRefusal() -> ExportQueueRefusal? {
        if directExportIsRunning { return .directRunning }
        if isLoadingProject || CommandContext.shared.workspace?.isSwitching == true { return .busy }
        return nil
    }

    /// The files an export launched OUTSIDE the queue is writing (allowed while the queue is paused): an
    /// element must not aim at them either.
    private func exportDestinationsOutsideQueue() -> [URL] {
        var out: [URL] = []
        if let job = exportJob, job.isRunning, job.queueItemID == nil { out.append(job.destination) }
        if let batch = exportBatch, batch.isActive, batch.queueItemID == nil {
            out += batch.targets.map { batch.url(for: $0) }
        }
        return out
    }

    // MARK: - Source files

    /// The identity (size, date) of every audio file the project reads, as of now.
    private func exportSourceFingerprints() -> [ExportSourceFingerprint] {
        var paths = Set<String>()
        func walk(_ list: [SoundObject]) {
            for o in list {
                switch o.kind {
                case .clip(let path, _, _, _, _):
                    if !path.isEmpty { paths.insert(path) }
                case .group(let children, _):
                    walk(children)
                case .aux, .midiClip:
                    break
                }
            }
        }
        walk(items)
        let fm = FileManager.default
        var out: [ExportSourceFingerprint] = []
        for path in paths.sorted() {
            let resolved = path.hasPrefix("/") ? path : (projectFolder?.appendingPathComponent(path).path ?? path)
            guard let attrs = try? fm.attributesOfItem(atPath: resolved),
                  let size = (attrs[.size] as? NSNumber)?.int64Value,
                  let date = attrs[.modificationDate] as? Date else { continue }
            out.append(ExportSourceFingerprint(path: resolved, size: size, modified: date))
        }
        return out
    }

    /// At the element's turn: the first file that is gone, and the names of the ones that changed.
    private func checkExportSources(_ sources: [ExportSourceFingerprint]) -> (missing: String?, changed: [String]) {
        let fm = FileManager.default
        var changed: [String] = []
        for src in sources {
            guard let attrs = try? fm.attributesOfItem(atPath: src.path) else {
                return (URL(fileURLWithPath: src.path).lastPathComponent, changed)
            }
            let size = (attrs[.size] as? NSNumber)?.int64Value
            let date = attrs[.modificationDate] as? Date
            if size != src.size || date != src.modified {
                changed.append(URL(fileURLWithPath: src.path).lastPathComponent)
            }
        }
        return (nil, changed)
    }

    // MARK: - Running

    /// Asks for one pass of the runner at the next turn of the main loop. Always deferred: the render that
    /// just ended is still finishing its own bookkeeping, and a job made under its feet would be taken for
    /// it (the same trap as the regions batch's).
    func schedulePumpExportQueue() {
        guard !exportQueuePumpScheduled else { return }
        exportQueuePumpScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.exportQueuePumpScheduled = false
            self.pumpExportQueue()
        }
    }

    /// Starts the next waiting element, if everything allows it. Called whenever something may have changed
    /// (an add, a resume, the end of any render); each early return is a reason to wait, and whoever lifts
    /// it calls again.
    func pumpExportQueue() {
        guard let engine, let id = exportQueue.nextRunnable(), let item = exportQueue.item(id) else { return }
        // A render outside the queue (allowed while the queue is paused) is under way: its end pumps again.
        if exportJob?.isRunning == true || exportBatch?.isActive == true || engine.isExporting() { return }
        // Never in the middle of a project load, a tab switch or a recording (a take being written is not a
        // thing to compete with); nothing announces their end, so look again soon. Playback is no obstacle.
        if isLoadingProject || CommandContext.shared.workspace?.isSwitching == true || isRecording {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.pumpExportQueue() }
            return
        }
        guard exportQueue.start(id) else { return }
        exportQueueRefusal = nil

        // The files the project read, as they were at the freeze.
        let check = checkExportSources(item.payload.sources)
        if let missing = check.missing {
            finishExportQueueItem(id, outcome: .failed(L("export.queue.error.sourceMissing", missing)),
                                  written: [], regionOutcomes: nil)
            return
        }
        if !check.changed.isEmpty {
            let shown = check.changed.prefix(3).joined(separator: ", ") + (check.changed.count > 3 ? ", …" : "")
            exportQueue.addWarning(L("export.queue.warning.sourceModified", shown), to: id)
        }

        // What an earlier element left on screen (a finished batch, a finished job) gives way to this one.
        exportStatusClearWork?.cancel()
        exportStatusClearWork = nil
        let payload = item.payload
        frozenExportPictures = payload.pictures
        let source = ExportRenderSource.snapshot(id: payload.snapshotID, projectName: payload.projectName, rangeIndex: 0)
        if let targets = payload.batchTargets {
            var batch = ExportBatch(targets: targets, settings: payload.settings)
            batch.source = source
            batch.queueItemID = id
            exportBatch = batch
            launchNextBatchRegion()
            // Every region may have been refused: the batch has then ended by itself (and told the queue).
        } else {
            exportBatch = nil
            runExport(payload.settings, persistingPreferences: false, confirmedOverwrite: true,
                      source: source, queueItemID: id)
            // Refused before any work (the folder went away, say): no job was made, and nothing else would
            // tell the queue.
            if exportJob?.queueItemID != id || exportJob?.isRunning != true,
               exportQueue.running?.id == id {
                finishExportQueueItem(id, outcome: .failed(exportQueueRefusal ?? L("export.error.renderFailed")),
                                      written: [], regionOutcomes: nil)
            }
        }
    }

    /// Called where a render ENDS (the file placed, a failure, a cancel, or the last region of a batch).
    /// If it was the running element's, the element ends; either way the runner gets another turn — a
    /// render outside the queue ending is what lets a waiting queue go on.
    func exportQueueRenderDidEnd(failure: String?, cancelled: Bool) {
        defer { schedulePumpExportQueue() }
        guard let item = exportQueue.running else { return }
        if let batch = exportBatch, batch.queueItemID == item.id {
            guard !batch.isActive else { return }
            var lines: [ExportQueue<ExportQueuePayload>.RegionOutcome] = []
            var failures: [String] = []
            for (t, o) in zip(batch.targets, batch.outcomes) {
                let name = t.regionName.trimmingCharacters(in: .whitespacesAndNewlines)
                let state: ExportQueue<ExportQueuePayload>.State
                switch o {
                case .done: state = .done
                case .failed(let m): state = .failed(m); failures.append("\(name.isEmpty ? t.fileBase : name): \(m)")
                case .cancelled: state = .cancelled
                case .pending, .running: state = .cancelled
                }
                lines.append(.init(name: name.isEmpty ? t.fileBase : name, file: batch.url(for: t), state: state))
            }
            let outcome: ExportQueue<ExportQueuePayload>.Outcome
            if batch.cancelRequested || batch.cancelledCount > 0 { outcome = .cancelled }
            else if !failures.isEmpty { outcome = .failed(failures.joined(separator: "; ")) }
            else { outcome = .done }
            finishExportQueueItem(item.id, outcome: outcome, written: batch.writtenURLs, regionOutcomes: lines)
        } else if let job = exportJob, job.queueItemID == item.id {
            if cancelled {
                finishExportQueueItem(item.id, outcome: .cancelled, written: [], regionOutcomes: nil)
            } else if let failure {
                finishExportQueueItem(item.id, outcome: .failed(failure), written: [], regionOutcomes: nil)
            } else {
                finishExportQueueItem(item.id, outcome: .done, written: [job.destination], regionOutcomes: nil)
            }
        }
    }

    private func finishExportQueueItem(_ id: UUID, outcome: ExportQueue<ExportQueuePayload>.Outcome,
                                       written: [URL],
                                       regionOutcomes: [ExportQueue<ExportQueuePayload>.RegionOutcome]?) {
        // The frozen copy has done its work: its memory goes back.
        frozenExportPictures = nil
        if let ended = exportQueue.finish(id, outcome: outcome, written: written, regionOutcomes: regionOutcomes) {
            engine?.releaseExportSnapshot(ended.payload.snapshotID)
        }
        reportExportQueueIfFinished()
        // An element that ends WITHOUT a render ending (its source is gone, its folder is gone, the launch was
        // refused) tells nobody else: the runner must look at the next one itself.
        schedulePumpExportQueue()
    }

    /// When the last element has ended: ONE summary of what failed, instead of one modal each.
    private func reportExportQueueIfFinished() {
        guard !exportQueue.hasUnfinished else { return }
        let text = exportQueue.summary(localize: .init(
            failed: { Ln("export.queue.summary.failed", $0, $0) },
            cancelled: { L("export.queue.summary.cancelled", $0) }))
        exportQueue.markSummarized()
        exportQueueSummary = text
        if let text { exportAlert(L("export.queue.summary.title"), text) }
    }

    // MARK: - Steering

    /// Cancels the element under way; the queue goes on with the next one (a batch loses its remaining
    /// regions). False when nothing is running.
    @discardableResult
    func cancelExportQueueCurrent() -> Bool {
        guard exportQueue.hasRunning else { return false }
        cancelExport()
        return true
    }

    /// Empties the queue; the running element stays unless `cancelCurrent`, in which case it is cancelled
    /// and leaves the list when its render ends.
    func clearExportQueue(cancelCurrent: Bool) {
        let result = exportQueue.clear(cancelRunning: cancelCurrent)
        for payload in result.released { engine?.releaseExportSnapshot(payload.snapshotID) }
        if result.cancelRunning { cancelExport() }
        if !exportQueue.hasUnfinished { exportQueueSummary = nil }
    }

    /// Takes a waiting or finished element out. A running one is refused (it is cancelled instead).
    @discardableResult
    func removeExportQueueItem(_ id: UUID) -> ExportQueue<ExportQueuePayload>.RemoveResult {
        let result = exportQueue.remove(id)
        if case .removed(let item) = result { engine?.releaseExportSnapshot(item.payload.snapshotID) }
        return result
    }

    @discardableResult
    func moveExportQueueItem(_ id: UUID, toPendingIndex index: Int) -> Bool {
        exportQueue.move(id, toPendingIndex: index)
    }

    func pauseExportQueue() { exportQueue.paused = true }

    func resumeExportQueue() {
        exportQueue.paused = false
        schedulePumpExportQueue()
    }

    /// Selects an element's written files in the Finder.
    func revealExportQueueItemInFinder(_ id: UUID) {
        guard let item = exportQueue.item(id) else { return }
        let written = item.writtenURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !written.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(written) }
    }

    // MARK: - Quitting

    /// The one question asked when the application is about to quit with exports under way (a render, or
    /// elements waiting). Asked BEFORE the recording and the unsaved-project questions: there is no point
    /// in saving a project in order to quit, then finding that the user wanted to keep rendering.
    /// Confirmed: everything is cancelled, the working file of the render is removed (it would otherwise be
    /// left behind in the destination folder), the frozen copies are released. Nothing resumes at the next
    /// launch — the queue is never saved. Returns false when the user keeps the app open.
    func confirmQuitDespiteExports() -> Bool {
        let rendering = exportJob?.isRunning == true || exportBatch?.isActive == true
        guard rendering || exportQueue.hasUnfinished else { return true }
        let count = max(1, (exportQueue.hasRunning ? 1 : 0) + exportQueue.pending.count)
        let ok = confirm(L("export.queue.quit.title"), Ln("export.queue.quit.info", count, count),
                         yes: L("export.queue.quit.confirm"), no: L("common.cancel"))
        guard ok else { return false }

        let working = exportJob?.isRunning == true ? exportJob?.previewSource : nil
        _ = exportQueue.clear(cancelRunning: true)
        if rendering { cancelExport() }
        // The render's working files: `.objekat-export-<id>.wav`, and what is made from it.
        if let working, working.lastPathComponent.hasPrefix(".objekat-export-") {
            let fm = FileManager.default
            for ext in ["wav", "mp3", "flac", "mp4", "mov"] {
                try? fm.removeItem(at: working.deletingPathExtension().appendingPathExtension(ext))
            }
        }
        engine?.releaseAllExportSnapshots()
        return true
    }
}
