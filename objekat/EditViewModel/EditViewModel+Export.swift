import AppKit
import AVFoundation
import UniformTypeIdentifiers

// EXPORT — rendering the full mix into a file (File ▸ Export…, ⌘E).
//
// Two regimes, chosen in the window — and they now differ in WHERE the render shows itself as
// much as in how it is made:
//
//   • DIRECT (the default) — the engine renders the live project, with its plugins already loaded: the
//     render starts straight away. Playback is suspended for the length of the render and the project
//     must not be modified during that time. The window STAYS: it grows the waveform as the render
//     makes it, runs the progress along its bottom edge, and lets you listen to the file while it
//     is written. A render one watches is one one can judge.
//   • BACKGROUND — the engine renders a COPY: you can go on playing and editing, but the
//     copy instantiates every AU in the project BEFORE starting, with the main thread blocked (the
//     banner's "Preparing" phase, [PERF] milestones on the engine side). That is what can take time.
//     The window closes and the full-width strip under the transport takes over.
//
// The strip is the fallback and not a second display: it shows whenever a job exists with no
// window to show it in — so closing the window by hand during a direct render hands it over too.
//
// Three output paths — the engine ALWAYS renders a WAV (a WAV in progress is a valid file, rewritten
// every six seconds, so it can be listened to while it grows; a FLAC in progress has no length):
//   • WAV  — the engine writes directly at the depth asked for (16/24 bits, dithering below 32);
//   • FLAC — the engine writes a WAV at the depth asked for (16/24 bits, dithering), which is then
//            converted to a FLAC of the same depth and READ BACK against it (@see FlacConverter);
//   • MP3  — the engine writes a temporary floating-point wave at the final rate, which libmp3lame
//            then converts (@see Mp3Encoder: macOS cannot encode MP3).
//
// In every case the render goes to a TEMPORARY file laid in the destination folder, and
// it is only put in place once the render has succeeded: a cancelled or failed export cannot
// leave a truncated file in place of the one it was overwriting.

/// Where the export window keeps what it remembers ACROSS projects (the preferences). A test never
/// touches — nor reads — the user's real domain: under `--headless` or `--no-recent` the values
/// live in a dictionary that dies with the process, and a read goes there first, then to the
/// command line's own `-key value` arguments, and nowhere else. The behaviour is identical, so a
/// scenario can still assert it. (@see PluginCategoryStore.processIsEphemeral)
enum ExportPreferenceStore {
    private static var memory: [String: Any] = [:]

    static func object(forKey key: String) -> Any? {
        guard PluginCategoryStore.processIsEphemeral else { return UserDefaults.standard.object(forKey: key) }
        return memory[key] ?? UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[key]
    }

    static func double(forKey key: String) -> Double? {
        (object(forKey: key) as? NSNumber)?.doubleValue ?? (object(forKey: key) as? String).flatMap(Double.init)
    }

    static func integer(forKey key: String) -> Int? {
        (object(forKey: key) as? NSNumber)?.intValue ?? (object(forKey: key) as? String).flatMap(Int.init)
    }

    static func set(_ value: Any, forKey key: String) {
        if PluginCategoryStore.processIsEphemeral { memory[key] = value } else { UserDefaults.standard.set(value, forKey: key) }
    }
}

extension EditViewModel {

    // MARK: - Preference keys

    private static let exportFormatKey     = "export.format"
    private static let exportSampleRateKey = "export.sampleRate"
    private static let exportBitDepthKey   = "export.bitDepth"
    private static let exportDitheringKey  = "export.dithering"
    private static let exportVideoCodecKey = "export.videoCodec"
    private static let exportVideoQualityKey = "export.videoQuality"
    private static let exportProResKey     = "export.proRes"
    private static let exportTimeFieldKey  = "export.timeFieldMode"
    private static let exportBackgroundKey = "export.renderInBackground"

    // MARK: - Opening the window

    /// The end of the content: the last instant when something sounds at the top level. The children
    /// of a group that would overrun its window are already silent — this really is the AUDIBLE span.
    /// An infinite bus has no end of its own (M-EXP-14): only the objects an infinite group holds count.
    var projectContentEnd: Double {
        func end(_ o: SoundObject) -> Double {
            guard o.isInfiniteBus else { return o.startTime + o.duration }
            guard case .group(let children, _) = o.kind else { return 0 }
            return children.map(end).max() ?? 0
        }
        return items.map(end).max() ?? 0
    }

    /// A render launched BY HAND from the window is under way (direct, in the background, or a regions
    /// batch): the one the window's settings freeze. A queue element renders from a frozen copy and is
    /// not this — the window opens on fresh settings over it.
    var liveExportIsRendering: Bool {
        if let job = exportJob, job.isRunning, job.queueItemID == nil { return true }
        if let batch = exportBatch, batch.isActive, batch.queueItemID == nil { return true }
        return false
    }

    /// An export reads the live project from end to end (a render "direct", regions included): the project is
    /// locked meanwhile, and the export window stays (M-EXP-04, I-EXP-11).
    var directExportIsRunning: Bool {
        if let job = exportJob, job.isRunning, !job.rendersFromSnapshot, !job.settings.renderInBackground { return true }
        if let batch = exportBatch, batch.isActive, !batch.source.isSnapshot, !batch.settings.renderInBackground { return true }
        return false
    }

    /// Closes the export window, unless a direct export holds it.
    func closeExportPanel() {
        if !directExportIsRunning { exportPanelPresented = false }
    }

    func openExportPanel() {
        // A render of one's own is under way: the window goes back onto IT, there is no new export to
        // start from fresh settings (and no alert: a menu item that answers "already running" when
        // what one wants is to look at it is a wall).
        if liveExportIsRendering {
            reopenExportPanel()
            return
        }
        // An empty project has nothing to export — but a queue that holds elements is worth opening
        // the window for (the strip's "Show" of a paused queue lands here): Export and Add are off.
        guard projectContentEnd > 0 || !exportQueue.items.isEmpty else {
            exportAlert(L("export.error.nothing.title"), L("export.error.noObjects.info"))
            return
        }
        presentExportPanelOnFreshSettings()
    }

    /// Opens the window on the settings of the NEXT export, whatever the queue is doing: a queue element
    /// renders from its own frozen copy and leaves the window free.
    private func presentExportPanelOnFreshSettings() {
        // A finished export left on screen belongs to the one before: the panel opens on the
        // settings, not on yesterday's result. (It also releases the deferred clear, which the
        // panel being open holds back — @see scheduleExportStatusClear. A no-op while a render or
        // the queue is at work: what they show stays.)
        dismissExportStatus()
        var s = makeExportSettings()
        s.clampToFormat()
        exportSettings = s
        exportPanelPresented = true
        revealExportRange(s)
    }

    /// Brings the panel back onto a render that already exists — the strip's "Show" button, and
    /// `export.panel` while a job runs. It is NOT `openExportPanel`: that one starts a NEW export
    /// from fresh settings (and clears a finished job on the way), while this one shows the job that
    /// is there. A background render closes the panel by design; without this door the only way
    /// back to its waveform and its listening was to wait for it to end.
    ///
    /// While the job runs the panel reads `job.settings` (greyed, @see ExportPanelView), never the
    /// active tab's: the render may have been launched from another one. Once it has ended the
    /// panel is a place to start again, so it gets the job's settings to edit — and drops the
    /// imposed range, which is the API's, not the panel's.
    ///
    /// A job of the QUEUE is another matter: it renders from a frozen copy and its settings are not
    /// the window's to show — the window opens on fresh settings and shows the element in its queue
    /// column (the render at its head). It does not ask whether the project in front has anything in
    /// it: the element is what is being looked at.
    ///
    /// The flag is state and nothing else: it is ContentView's sheet that puts a window on the
    /// screen, and headless has no ContentView — so the same call is harmless there and readable
    /// through `export.status.panel_open`, exactly as `export.panel` always was.
    func reopenExportPanel() {
        guard let job = exportJob else { return }
        if job.queueItemID != nil {
            presentExportPanelOnFreshSettings()
            return
        }
        if job.launchToken != projectLoadToken {
            // Launched from ANOTHER document (a tab switch since): the job stays on show — greyed while
            // it runs, its result afterwards — but what the window offers to export next is the project
            // in front, never the scope, folder and name of the one the render came from.
            exportSettings = makeExportSettings()
        } else if !job.isRunning {
            var s = job.settings
            s.explicitRange = nil
            exportSettings = s
        }
        exportPanelPresented = true
    }

    /// The settings the window OPENS on — and `export.prefs.get`'s `effective`, which computes them
    /// without opening anything. Field by field: what THIS project last used (`exportProjectPrefs`),
    /// else what the app last used (the preferences), else the defaults. The name templates have no
    /// app-wide equivalent: the project's, else the defaults.
    ///
    /// A project's value that makes no sense here is ignored, field by field, as if it were absent
    /// (a file may come from a later build): an unknown scope or format, a folder that is gone, a
    /// range that has nothing to show.
    func makeExportSettings() -> ExportSettings {
        let stored = exportProjectPrefs
        let d = ExportPreferenceStore.self

        var format = stored?.format.flatMap(ExportSettings.FileFormat.init(rawValue:))
            ?? (d.object(forKey: Self.exportFormatKey) as? String).flatMap(ExportSettings.FileFormat.init(rawValue:))
            ?? .mp3
        // A video remembered from another project: this one has no picture to show.
        if format.isVideo && !canExportVideo { format = .mp3 }
        let rate = positive(stored?.sampleRate) ?? positive(d.double(forKey: Self.exportSampleRateKey)) ?? 44100
        let depth = stored?.bitDepth.flatMap { $0 > 0 ? $0 : nil }
            ?? d.integer(forKey: Self.exportBitDepthKey).flatMap { $0 > 0 ? $0 : nil } ?? 24
        // The unit of the IN/OUT fields: the last choice if there was one, otherwise the timeline's
        // grid mode — the one the user already reads their project in.
        let timeField = stored?.timeFieldUnit.flatMap(GridMode.init(rawValue:))
            ?? (d.object(forKey: Self.exportTimeFieldKey) as? String).flatMap(GridMode.init(rawValue:))
            ?? gridMode
        // An absent key is not "false": dithering follows its default (on) until somebody says otherwise.
        let dithering = stored?.dithering ?? d.object(forKey: Self.exportDitheringKey) as? Bool ?? true
        let background = stored?.renderInBackground ?? d.object(forKey: Self.exportBackgroundKey) as? Bool ?? false

        var settings = ExportSettings(rangeMode: openingRangeMode(stored?.scope),
                              timeFieldMode: timeField,
                              renderInBackground: background,
                              format: format,
                              sampleRate: rate,
                              bitDepth: depth,
                              dithering: dithering,
                              folder: openingFolder(stored?.folder),
                              name: exportProjectNameForTemplate)
        func choice<T: RawRepresentable>(_ value: String?, _ key: String, _ fallback: T) -> T where T.RawValue == String {
            value.flatMap(T.init(rawValue:)) ?? (d.object(forKey: key) as? String).flatMap(T.init(rawValue:)) ?? fallback
        }
        settings.video = VideoEncoding(codec: choice(stored?.videoCodec, Self.exportVideoCodecKey, .h264),
                                       quality: choice(stored?.videoQuality, Self.exportVideoQualityKey, .normal),
                                       proRes: choice(stored?.proRes, Self.exportProResKey, .standard))
        // Tied to the project's pictures: never taken from another project.
        if let w = stored?.videoWidth, let h = stored?.videoHeight {
            settings.videoFrame.width = VideoFrameChoice.side(w)
            settings.videoFrame.height = VideoFrameChoice.side(h)
        }
        settings.videoFrame.fps = positive(stored?.videoFPS).map(VideoFrameChoice.rate)
        if let t = stored?.projectNameTemplate, !t.isEmpty { settings.projectNameTemplate = t }
        if let t = stored?.regionsNameTemplate, !t.isEmpty { settings.regionsNameTemplate = t }
        // The Name field opens on the project template resolved — `{project}`, the project's
        // name, as it always was.
        settings.clampToFormat()        // {rate} and {bits} read the values the panel will show
        settings.name = resolvedExportName(for: settings)
        return settings
    }

    private func positive(_ v: Double?) -> Double? { v.flatMap { $0 > 0 ? $0 : nil } }

    /// The range the window opens on: the whole project, unless THIS project last used something else that
    /// still means something. A stored "regions" with no region, or a stored "in-out" with no zone, opens
    /// on the whole project (no marker is ever laid to honour a memory), and an unknown value is ignored.
    /// A zone alone decides nothing: IN/OUT is also the playback loop, and a loop left on from working on
    /// a passage used to export that passage instead of the piece.
    private func openingRangeMode(_ stored: String?) -> ExportSettings.TimeRangeMode {
        guard let raw = stored, let mode = ExportSettings.TimeRangeMode(rawValue: raw) else { return .wholeProject }
        switch mode {
        case .wholeProject: return .wholeProject
        case .inOut:        return loopRegion != nil ? .inOut : .wholeProject
        case .regions:      return exportRegions.isEmpty ? .wholeProject : .regions
        }
    }

    /// The folder the window opens on: the one this project last exported to if it still exists, is a
    /// folder and can be written to; otherwise the project's folder ("it saves into the folder with
    /// the same name"); with no saved project, the desktop rather than an arbitrary folder.
    private func openingFolder(_ stored: String?) -> URL {
        if let path = stored, !path.isEmpty {
            var isDir: ObjCBool = false
            let fm = FileManager.default
            if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue, fm.isWritableFile(atPath: path) {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return projectFolder
            ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    // MARK: - Name templates

    /// The project's name as a name template sees it: an untitled project is named like an export
    /// with no name, rather than "Untitled".
    var exportProjectNameForTemplate: String {
        (projectName == L("project.untitled") || projectName.isEmpty) ? L("export.defaultName") : projectName
    }

    /// What the template keys are worth for these settings, NOW. A batch asks once and resolves
    /// every file against the same context.
    func exportNameContext(for settings: ExportSettings, now: Date = Date())
        -> ExportNameTemplate.Context {
        ExportNameTemplate.Context(
            project: exportProjectNameForTemplate, date: now, timeZone: .current,
            format: settings.format.label, sampleRate: settings.sampleRate,
            bitDepth: settings.format.isIntegerPCM ? settings.bitDepth : nil)
    }

    /// The single file's name these settings give: `projectNameTemplate` resolved, or the default
    /// export name when the template has nothing to say.
    func resolvedExportName(for settings: ExportSettings) -> String {
        let name = ExportNameTemplate.resolve(settings.projectNameTemplate,
                                              context: exportNameContext(for: settings))
        return name.isEmpty ? L("export.defaultName") : name
    }

    /// Settings that ask for their name to be resolved from the template at the moment of the launch
    /// (the API's `name_template`) get it here, so the file is named by the instant it STARTS at.
    func resolvingLaunchName(_ settings: ExportSettings) -> ExportSettings {
        guard settings.resolvesNameAtLaunch, settings.rangeMode != .regions else { return settings }
        var s = settings
        s.name = resolvedExportName(for: s)
        s.resolvesNameAtLaunch = false
        return s
    }

    /// Remembers these settings as the window's next ones: in the app's preferences (what a project with
    /// no opinion falls back on) AND in the project (`exportProjectPrefs`, saved with it). The second never
    /// marks the project modified — how the window was left is not an edit — so it reaches the file at the
    /// next save, whenever that is. The ticked regions are not copied here: they are live
    /// (`exportRegionsDeselected`) and merged when the document is built.
    func persistExportPreferences(_ s: ExportSettings) {
        let d = ExportPreferenceStore.self
        d.set(s.format.rawValue, forKey: Self.exportFormatKey)
        d.set(s.sampleRate, forKey: Self.exportSampleRateKey)
        d.set(s.bitDepth, forKey: Self.exportBitDepthKey)
        d.set(s.dithering, forKey: Self.exportDitheringKey)
        if s.format.isVideo {
            d.set(s.video.codec.rawValue, forKey: Self.exportVideoCodecKey)
            d.set(s.video.quality.rawValue, forKey: Self.exportVideoQualityKey)
            d.set(s.video.proRes.rawValue, forKey: Self.exportProResKey)
        }
        d.set(s.timeFieldMode.rawValue, forKey: Self.exportTimeFieldKey)
        d.set(s.renderInBackground, forKey: Self.exportBackgroundKey)

        var p = exportProjectPrefs ?? ExportProjectPrefs()
        p.scope = s.rangeMode.rawValue
        p.format = s.format.rawValue
        p.sampleRate = s.sampleRate
        p.bitDepth = s.bitDepth
        p.dithering = s.dithering
        if s.format.isVideo {
            p.videoCodec = s.video.codec.rawValue
            p.videoQuality = s.video.quality.rawValue
            p.proRes = s.video.proRes.rawValue
            p.videoWidth = s.videoFrame.width
            p.videoHeight = s.videoFrame.height
            p.videoFPS = s.videoFrame.fps
        }
        p.projectNameTemplate = ExportNameTemplate.canonicalized(s.projectNameTemplate)
        p.regionsNameTemplate = ExportNameTemplate.canonicalized(s.regionsNameTemplate)
        p.folder = s.folder.path
        p.renderInBackground = s.renderInBackground
        p.timeFieldUnit = s.timeFieldMode.rawValue
        exportProjectPrefs = p
    }

    /// Keeps the unit of the IN/OUT fields as soon as it changes, without waiting for an export: switching
    /// Time ↔ BPM then giving up on exporting is still a choice, and it is found again on reopening.
    func persistExportTimeFieldMode(_ mode: GridMode) {
        ExportPreferenceStore.set(mode.rawValue, forKey: Self.exportTimeFieldKey)
        var p = exportProjectPrefs ?? ExportProjectPrefs()
        p.timeFieldUnit = mode.rawValue
        exportProjectPrefs = p
    }

    // MARK: - The time span

    /// The range to render for these settings, or nil if it is empty (no IN-OUT laid down, an empty project).
    func exportTimeRange(for settings: ExportSettings) -> ClosedRange<Double>? {
        // An imposed span wins over the mode: that is the API's path, which does not touch
        // the I/O markers. @see ExportSettings.explicitRange
        if let forced = settings.explicitRange, forced.upperBound > forced.lowerBound {
            return forced
        }
        switch settings.rangeMode {
        case .wholeProject:
            let end = projectContentEnd
            return end > 0 ? 0...end : nil
        case .inOut:
            guard let r = loopRegion, r.upperBound > r.lowerBound else { return nil }
            return r
        case .regions:
            // No single span: a regions export is a batch of renders, each over its own region's
            // (@see runRegionsExport). Only an imposed span — one region of the batch — lands here.
            return nil
        }
    }

    /// Guarantees an IN-OUT zone when switching to this mode: the time selection if it
    /// exists, otherwise the whole project. The I/O markers then appear on the ruler.
    func ensureExportInOutRange() {
        if loopRegion == nil {
            if let ts = timeSelection, ts.timeRange.upperBound > ts.timeRange.lowerBound {
                loopRegion = ts.timeRange
            } else {
                loopRegion = 0...max(1, projectContentEnd)
            }
        }
        revealExportRange()
    }

    /// Changes the span mode and reframes the view onto it (the window's selector switching).
    func setExportRangeMode(_ mode: ExportSettings.TimeRangeMode) {
        exportSettings.rangeMode = mode
        if mode == .inOut { ensureExportInOutRange() } else { revealExportRange() }
    }

    /// Moves the IN marker. The bound stays before the OUT (a 50 ms guard, as when dragging the
    /// flags on the ruler) and the view realigns to show the whole zone.
    func setExportInPoint(_ t: Double) {
        guard let r = loopRegion else { return }
        let lo = min(max(0, t), r.upperBound - 0.05)
        loopRegion = lo...r.upperBound
        revealExportRange()
    }

    /// Moves the OUT marker (see `setExportInPoint`).
    func setExportOutPoint(_ t: Double) {
        guard let r = loopRegion else { return }
        let hi = max(t, r.lowerBound + 0.05)
        loopRegion = r.lowerBound...hi
        revealExportRange()
    }

    /// Asks the timeline to show the whole IN-OUT zone (zoom + scroll). Called when
    /// the window opens and on every change of bounds or of mode: the view follows the
    /// setting by itself, there is nothing to click for that.
    ///
    /// ONLY in IN-OUT mode: there, bounds that need to be seen are being set. Reframing on
    /// "the whole project" too would lose the user their zoom to show them nothing they
    /// do not already know.
    /// @see TimelineView, which consumes `pendingRangeReveal`.
    func revealExportRange(_ settings: ExportSettings? = nil) {
        let s = settings ?? exportSettings
        guard s.rangeMode == .inOut, let r = exportTimeRange(for: s) else { return }
        pendingRangeReveal = r
    }

    // MARK: - Launching

    /// Validates the settings, confirms any overwrite, then launches the background render.
    /// - Parameter persistingPreferences: keep this format/rate as the WINDOW's next
    ///   default. True for an export launched by hand — that is how the window
    ///   remembers. False for an export driven by the API: a script rendering a check MP3
    ///   has no business changing what the window will offer next. The API already READS no
    ///   preference; it would be inconsistent for it to WRITE one.
    ///   - confirmedOverwrite: the questions (overwrite, sounds not found) have already been asked — a regions
    ///     batch asks ONCE for all its files, not once per region.
    ///   - source: where the render takes the project from. `.live` is the project in front, cloned (or
    ///     rendered) now; `.snapshot` is a copy FROZEN earlier, by the export queue (@see
    ///     EditViewModel+ExportQueue) or at the launch of a regions batch in the background (@see
    ///     runRegionsExport): nothing of the live document is read, the range and the name are imposed,
    ///     no playback is stopped and no automation hold lifted — the project in front may not be the one
    ///     being rendered.
    ///   - queueItemID: the queue element this render is, if any. Only THAT leaves the window alone: a
    ///     batch launched by hand closes it like any other background render.
    func runExport(_ settings: ExportSettings, persistingPreferences: Bool = true,
                   confirmedOverwrite: Bool = false, source: ExportRenderSource = .live,
                   queueItemID: UUID? = nil) {
        let fromSnapshot = source.isSnapshot
        let fromQueue = queueItemID != nil
        let settings = fromSnapshot ? settings : resolvingLaunchName(settings)
        guard engine != nil else { return }
        guard exportJob?.isRunning != true else { return }
        // A refusal before any work: told to the hand (alert), or, for a render of the queue, kept for
        // the element's own message — one modal per element would stack up behind a long queue.
        func refuse(_ title: String, _ info: String) {
            if fromSnapshot { exportQueueRefusal = info } else { exportAlert(title, info) }
        }
        // An export outside the queue while the queue is working: refused, the way to go is to add it
        // to the queue. (A regions batch launched earlier chains its own regions through here: let it.)
        if !fromSnapshot, exportBatch?.isActive != true, exportQueue.isActive {
            exportAlert(L("export.queue.error.active.title"), L("export.queue.error.active.info"))
            return
        }
        // The regions scope is a batch of renders, not one: it has its own launcher, which comes
        // back here once per region with an imposed span (and so not through this branch).
        if !fromSnapshot, settings.rangeMode == .regions && settings.explicitRange == nil {
            runRegionsExport(settings, persistingPreferences: persistingPreferences)
            return
        }
        guard let range = fromSnapshot ? settings.explicitRange : exportTimeRange(for: settings) else {
            refuse(L("export.error.emptyRange.title"),
                   settings.rangeMode == .inOut
                   ? L("export.error.emptyRange.info")
                   : L("export.error.noObjects.info"))
            return
        }

        // A video export reads the PICTURE of the live project, frozen here with the range. A copy frozen
        // earlier has no picture index of its own: the queue and a regions batch froze it beside the copy
        // (`frozenExportPictures`). A project with no picture has nothing to show.
        var videoFrame: VideoExportFrame? = nil
        if settings.format.isVideo {
            guard let pictures = fromSnapshot ? frozenExportPictures : videoExportSource else {
                refuse(L("export.error.noPicture.title"), L("export.error.noPicture.info"))
                return
            }
            videoFrame = pictures.frame(for: range, choice: settings.videoFrame)
        }

        // A whole project goes on past its last object, and is cut afterwards where the tails end.
        let rendered = settings.letsTailsFinish ? range.lowerBound...(range.upperBound + ExportTail.longest) : range

        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: settings.folder.path, isDirectory: &isDir), isDir.boolValue,
              fm.isWritableFile(atPath: settings.folder.path) else {
            refuse(L("export.error.folder.title"), L("export.error.folder.info", settings.folder.lastPathComponent))
            return
        }

        // A paused queue may hold an element for this very file.
        if !fromSnapshot, !exportQueue.collisions(files: [settings.destinationURL]).isEmpty {
            exportAlert(L("export.error.sameFile.title"),
                        L("export.error.sameFile.info", settings.destinationURL.lastPathComponent))
            return
        }
        if !fromSnapshot, !confirmedOverwrite {
            guard confirmExportWithoutMissingSounds(in: [range]),
                  confirmVideoExportWithoutLanguages(settings, in: [range]) else { return }
        }

        let destination = settings.destinationURL
        if !confirmedOverwrite, fm.fileExists(atPath: destination.path), !confirmOverwrite(destination) { return }

        // Working files in the destination folder: the same volume, so the final
        // putting in place is a simple (atomic) rename, with no copying.
        let stem = ".objekat-export-\(UUID().uuidString.prefix(8))"
        // Always a WAV (the MP3 and the FLAC are made from it afterwards): it can be listened to while
        // it is written. @see OBJEngineCore.h, « FORMAT DU FICHIER ».
        let renderTarget = settings.folder.appendingPathComponent(stem + ".wav")

        if persistingPreferences { persistExportPreferences(settings) }
        // The panel stays open for a DIRECT render, and that is the whole point of the setting's
        // two sides: a direct render is one you WATCH — the waveform grows in the panel, the
        // progress runs along its bottom edge and you can listen to what has come out. A
        // background render is one you leave to itself: the panel closes and the strip under the
        // transport takes over. Closing the panel by hand during a direct render falls back to
        // the strip too — the rule is one and the same, the strip shows whenever a job exists
        // with no panel to show it in. @see ExportProgressBar, ContentView
        //
        // It KEEPS the panel, it never opens one: an export driven by the API would otherwise put
        // a window on the screen of whoever was working. The same doctrine as `hasInterface`
        // guarding the plugin editors.
        // A background render launched FROM the panel closes it here, and the sheet then slides
        // away over ~0.25 s — an animation the clone below would freeze half-way, a sheet stuck
        // across the window until the render starts. @see the deferral further down.
        let panelClosingNow = !fromQueue && exportPanelPresented && settings.renderInBackground
        if !fromQueue { exportPanelPresented = exportPanelPresented && !settings.renderInBackground }
        // A direct render: the engine is going to suspend playback (it renders the live project). It is
        // asked of the view BEFORE, so that the interface's transport agrees with what
        // the engine is about to do.
        if !settings.renderInBackground && !fromSnapshot { pendingPlaybackStop = true }
        // An export always renders the automation: every hold a controller had over a curve is lifted HERE, exactly as the next
        // start of rolling would (plan 2.9), and not given back at the end. The controllers are inert for the whole of a direct
        // render, and until a background one has its copy (`isRenderingForControllers`): nothing raises a hold in what is rendered.
        // A direct render reads the LIVE Edit, where the curve's bypass flag would otherwise still be up. (A frozen copy was cleaned of it at the freeze, and the
        // holds of the project in front are none of its business.)
        if !fromSnapshot { releaseControlAutomationOverrides() }
        exportCancelFlag = ExportCancelFlag()
        exportStatusClearWork?.cancel()
        exportStatusClearWork = nil
        exportAudition.forget()
        exportPeaks = []
        exportLoudness.removeAll()
        exportJob = ExportJob(phase: .preparing, progress: 0,
                              destination: destination, previewSource: renderTarget,
                              renderedDuration: rendered.upperBound - rendered.lowerBound,
                              askedDuration: rendered.upperBound - rendered.lowerBound,
                              settings: settings,
                              projectName: fromSnapshot ? source.projectName : projectName,
                              renderedRange: range,
                              queueItemID: queueItemID,
                              rendersFromSnapshot: fromSnapshot,
                              launchToken: exportBatch?.isActive == true ? (exportBatch?.launchToken ?? projectLoadToken)
                                                                         : projectLoadToken)
        logExportStart(source: source, range: range, settings: settings)
        startExportProgressPolling()

        // MP3 goes through a FLOATING-POINT wave (32 bits): it is an intermediate, no reason
        // to quantise it before encoding it.
        let renderBitDepth = settings.format.isIntegerPCM ? (settings.format.bitDepths.contains(settings.bitDepth) ? settings.bitDepth : 24) : 32

        // WHY THIS DEFERRAL: in a render on a copy, `exportMixToFileAsync` only returns
        // after cloning the Edit, which INSTANTIATES every plugin in the project on the main
        // thread — several seconds when there are AUs. Called straight away, that freeze
        // would land BEFORE SwiftUI had drawn the progress bar: the app would look frozen
        // with nothing shown, which was precisely the symptom. So one frame is let
        // through (long enough for the bar to be on screen, in the "Preparing" phase), and then it launches.
        // In a direct render there is nothing to instantiate: the "Preparing" phase lasts only that
        // one frame, and that is exactly the point of the setting.
        // When this launch has just closed the panel (a background render from the window), the
        // wait covers the sheet's own dismissal too: frozen mid-slide it would sit over the
        // strip for the whole clone. @see ExportProgressBar (its insertion is not animated, for
        // the same freeze).
        // The same wait for the FIRST element of the queue under an open window: the column has just
        // made its appearance, and the clone of its frozen copy would catch the sheet half-way.
        let queueColumnJustOpened = fromQueue && exportPanelPresented && exportQueue.items.count == 1
        let launchDelay = (panelClosingNow || queueColumnJustOpened) ? 0.4 : 0.08
        DispatchQueue.main.asyncAfter(deadline: .now() + launchDelay) { [weak self] in
            self?.beginExportRender(source: source, range: rendered, contentEnd: range.upperBound, settings: settings,
                                    renderTarget: renderTarget, destination: destination,
                                    renderBitDepth: renderBitDepth, video: videoFrame)
        }
    }

    /// The deferred half of `runExport`: hands the render to the engine, one frame after the "Preparing"
    /// phase was drawn. Its own method, because a render of the queue may have to wait a little more.
    /// `contentEnd` = where the last object ends; only a whole project renders further than that.
    private func beginExportRender(source: ExportRenderSource, range: ClosedRange<Double>, contentEnd: Double,
                                   settings: ExportSettings, renderTarget: URL, destination: URL,
                                   renderBitDepth: Int, video: VideoExportFrame? = nil) {
        guard let engine = self.engine, self.exportJob?.phase == .preparing else { return }
        // A cancel asked while the job was still `.preparing` (these ~80 ms, or the 0.4 s of a
        // closing sheet) reached nobody: the engine has no job to stop yet, and the flag is only
        // read by the encoders. Without this test the render would start anyway and run to its end.
        if self.exportCancelFlag?.isCancelled == true {
            self.stopExportProgressPolling()
            self.finishExportWithFailure("Cancelled")
            return
        }
        // The clone of a frozen copy is made on the main thread, and loadEditFromState briefly sets the
        // engine's plugin filter: never in the middle of a project load or a tab switch. Try again shortly.
        if source.isSnapshot,
           self.isLoadingProject || CommandContext.shared.workspace?.isSwitching == true {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.beginExportRender(source: source, range: range, contentEnd: contentEnd, settings: settings,
                                        renderTarget: renderTarget, destination: destination,
                                        renderBitDepth: renderBitDepth, video: video)
            }
            return
        }
        // The mix is on the disk, cut where the tails end if it had to be: the format's own work follows.
        let place: (ClosedRange<Double>) -> Void = { [weak self] range in
            guard let self else { return }
            switch settings.format {
            case .wav:
                self.placeExportResult(from: renderTarget, to: destination)
            case .flac:
                self.encodeExportToFlac(renderedWave: renderTarget,
                                        destination: destination,
                                        settings: settings)
            case .mp3:
                self.encodeExportToMp3(renderedWave: renderTarget,
                                       destination: destination,
                                       settings: settings)
            case .mp4, .mov:
                guard let video else {
                    try? FileManager.default.removeItem(at: renderTarget)
                    self.finishExportWithFailure(L("export.error.noPicture.info"))
                    return
                }
                self.encodeExportToVideo(renderedWave: renderTarget, destination: destination,
                                         frame: video, range: range, settings: settings)
            }
        }
        let finish: (Bool, String?) -> Void = { [weak self] ok, errorMessage in
            guard let self else { return }
            self.stopExportProgressPolling()
            // One last reading: the poll runs at 10 Hz and the render's last buckets land
            // between two beats. Without this the waveform would stop a hair short of its end.
            self.readExportPeaks()
            self.readExportLoudness()
            guard ok else {
                try? FileManager.default.removeItem(at: renderTarget)
                self.finishExportWithFailure(errorMessage ?? L("export.error.renderFailed"))
                return
            }
            guard settings.letsTailsFinish else { place(range); return }
            Task { @MainActor [weak self] in
                let content = contentEnd - range.lowerBound
                let cut = await Task.detached(priority: .userInitiated) {
                    Result { try ExportTail.cut(renderTarget, contentEnd: content) }
                }.value
                guard let self else { return }
                switch cut {
                case .success(let length) where self.exportCancelFlag?.isCancelled != true:
                    self.exportJob?.renderedDuration = length
                    self.readExportPeaks()
                    self.exportLoudness.removeAll()
                    self.readExportLoudness()
                    place(range.lowerBound...(range.lowerBound + length))
                case .success:
                    try? FileManager.default.removeItem(at: renderTarget)
                    self.finishExportWithFailure("Cancelled")
                case .failure(let error):
                    try? FileManager.default.removeItem(at: renderTarget)
                    self.finishExportWithFailure(L("export.error.move", error.localizedDescription))
                }
            }
        }
        if case .snapshot(let id, _, let rangeIndex) = source {
            // The frozen copy: the engine clones its own tree and never reads the live Edit.
            engine.exportMix(toFileAsync: renderTarget.path, fromSnapshot: id, rangeIndex: rangeIndex,
                             start: range.lowerBound, end: range.upperBound,
                             sampleRate: settings.sampleRate,
                             bitDepth: renderBitDepth,
                             dithering: settings.format.isIntegerPCM && settings.dithering,
                             completion: finish)
        } else {
            engine.exportMix(toFileAsync: renderTarget.path,
                             start: range.lowerBound, end: range.upperBound,
                             sampleRate: settings.sampleRate,
                             bitDepth: renderBitDepth,
                             dithering: settings.format.isIntegerPCM && settings.dithering,
                             onEditCopy: settings.renderInBackground,
                             completion: finish)
        }
        // The call has returned: the clone is made, the render is running on its own thread.
        // (Except on an immediate failure, which has already set the `failed` phase — hence the guard.)
        if self.exportJob?.phase == .preparing { self.exportJob?.phase = .rendering }
    }

    /// Cancels the export under way: the engine stops at the next block, the MP3 encoder at the next
    /// packet. The cleaning up is done in the common failure path.
    func cancelExport() {
        // A regions batch stops cleanly: the region under way is interrupted and the ones after it
        // are never started. The flag is also read when a region ends BEFORE its render began.
        if exportBatch?.isActive == true { exportBatch?.cancelRequested = true }
        exportCancelFlag?.cancel()
        engine?.cancelExport()
    }

    // MARK: - The MP3 phase

    private func encodeExportToMp3(renderedWave: URL, destination: URL, settings: ExportSettings) {
        exportJob?.phase = .encoding
        exportJob?.progress = Self.renderShareOfMp3Export
        let mp3Target = renderedWave.deletingPathExtension().appendingPathExtension("mp3")
        let flag = exportCancelFlag ?? ExportCancelFlag()
        let bitrate = ExportSettings.mp3BitrateKbps

        DispatchQueue.global(qos: .userInitiated).async {
            var failure: String? = nil
            do {
                try Mp3Encoder.encode(source: renderedWave, destination: mp3Target,
                                      bitrateKbps: bitrate,
                                      progress: { p in
                                          DispatchQueue.main.async { [weak self] in
                                              guard let self, self.exportJob?.phase == .encoding else { return }
                                              self.exportJob?.progress = Self.renderShareOfMp3Export
                                                  + p * (1 - Self.renderShareOfMp3Export)
                                          }
                                      },
                                      isCancelled: { flag.isCancelled })
            } catch {
                failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            let fm = FileManager.default
            try? fm.removeItem(at: renderedWave)   // the intermediate never survives the encoding

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let failure {
                    try? fm.removeItem(at: mp3Target)
                    self.finishExportWithFailure(failure)
                } else {
                    self.placeExportResult(from: mp3Target, to: destination)
                }
            }
        }
    }

    // MARK: - The FLAC phase

    /// WAV → FLAC at the end of the render, the same road as the MP3: the rendered wave is an
    /// integer WAV of the depth asked for (16 or 24 bits), so the FLAC of the same depth is EXACT, and
    /// it is verified so (`FlacConverter.verify`, tolerance 0) before the intermediate is thrown away.
    private func encodeExportToFlac(renderedWave: URL, destination: URL, settings: ExportSettings) {
        exportJob?.phase = .encoding
        exportJob?.progress = Self.renderShareOfEncodedExport
        let flacTarget = renderedWave.deletingPathExtension().appendingPathExtension("flac")
        let flag = exportCancelFlag ?? ExportCancelFlag()
        let bits = settings.bitDepth == 16 ? 16 : 24

        DispatchQueue.global(qos: .userInitiated).async {
            var failure: String? = nil
            do {
                try FlacConverter.convert(source: renderedWave, destination: flacTarget, bits: bits,
                                          progress: { p in
                                              DispatchQueue.main.async { [weak self] in
                                                  guard let self, self.exportJob?.phase == .encoding else { return }
                                                  self.exportJob?.progress = Self.renderShareOfEncodedExport
                                                      + p * 0.9 * (1 - Self.renderShareOfEncodedExport)
                                              }
                                          },
                                          isCancelled: { flag.isCancelled })
                try FlacConverter.verify(source: renderedWave, flac: flacTarget, tolerance: 0,
                                         isCancelled: { flag.isCancelled })
            } catch FlacConverter.Failure.cancelled {
                failure = L("export.error.cancelled")
            } catch {
                failure = L("export.error.flacFailed", "\(error)")
            }
            let fm = FileManager.default
            try? fm.removeItem(at: renderedWave)   // the intermediate never survives the conversion

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let failure {
                    try? fm.removeItem(at: flacTarget)
                    self.finishExportWithFailure(failure)
                } else {
                    self.placeExportResult(from: flacTarget, to: destination)
                }
            }
        }
    }

    // MARK: - The video phase

    /// The rendered mix + the composed picture → MP4 or MOV (@see VideoExportRenderer). The picture index was
    /// frozen at the launch: what is composed is the project as it was when the export started.
    private func encodeExportToVideo(renderedWave: URL, destination: URL, frame: VideoExportFrame,
                                     range: ClosedRange<Double>, settings: ExportSettings) {
        exportJob?.phase = .video
        exportJob?.progress = Self.renderShareOfVideoExport
        let target = renderedWave.deletingPathExtension().appendingPathExtension(settings.format.fileExtension)
        let flag = exportCancelFlag ?? ExportCancelFlag()
        let job = VideoExportRenderer.Job(index: frame.index, range: range, width: frame.width,
                                          height: frame.height, fps: frame.fps,
                                          encoding: settings.video, isMovie: settings.format == .mov,
                                          audio: renderedWave, destination: target)
        let share = Self.renderShareOfVideoExport
        let sink: @MainActor @Sendable (Double) -> Void = { [weak self] p in
            guard let self, self.exportJob?.phase == .video else { return }
            self.exportJob?.progress = share + p * (1 - share)
        }
        Task { @MainActor [weak self] in
            let failure: String? = await Task.detached(priority: .userInitiated) {
                do {
                    try await VideoExportRenderer.render(job, progress: { p in Task { @MainActor in sink(p) } },
                                                         isCancelled: { flag.isCancelled })
                    return nil
                } catch {
                    return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }.value
            let fm = FileManager.default
            try? fm.removeItem(at: renderedWave)   // the intermediate never survives the encoding
            guard let self else { return }
            if let failure {
                try? fm.removeItem(at: target)
                self.finishExportWithFailure(failure)
            } else {
                self.placeExportResult(from: target, to: destination)
            }
        }
    }

    /// The share of the progress bar taken by the audio render when the picture follows: composing and
    /// encoding the frames is the long part.
    private static let renderShareOfVideoExport = 0.3

    /// The share of the progress bar taken by the audio render, by format.
    static func renderShare(of format: ExportSettings.FileFormat) -> Double {
        switch format {
        case .wav: return 1
        case .mp4, .mov: return renderShareOfVideoExport
        case .mp3, .flac: return renderShareOfEncodedExport
        }
    }

    /// The share of the progress bar taken by the render when an MP3 or FLAC conversion follows.
    private static let renderShareOfEncodedExport = 0.8
    private static let renderShareOfMp3Export = renderShareOfEncodedExport

    // MARK: - The end

    /// Puts the working file in place, replacing the destination if it exists
    /// (the overwrite was confirmed before launching).
    private func placeExportResult(from temp: URL, to destination: URL) {
        let fm = FileManager.default
        // Told before `exportBatchRegionDidEnd` moves the batch on: a render that was a region of a batch
        // is not the end of a queue element — the batch's own end is (@see finishExportBatch).
        let inBatch = exportBatch?.isActive == true
        do {
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: temp, to: destination)
        } catch {
            try? fm.removeItem(at: temp)
            finishExportWithFailure(L("export.error.move", error.localizedDescription))
            return
        }
        logExportEnd(written: destination)
        exportJob?.phase = .finished
        exportJob?.progress = 1
        // The temporary wave has just become the file that was asked for: the listening follows
        // it there rather than being cut off in mid-phrase. For a WAV it is the same bytes; for
        // an MP3 it is the same sound re-encoded, so the instant is kept and not the sample.
        exportJob?.previewSource = destination
        exportAudition.switchSource(to: destination)
        exportAudition.probe(source: destination, force: true)
        exportCancelFlag = nil
        scheduleExportStatusClear(after: 20)
        exportBatchRegionDidEnd(failure: nil, cancelled: false)
        if !inBatch { exportQueueRenderDidEnd(failure: nil, cancelled: false) }
    }

    /// The diagnostic journal's two lines of a render (@see Diag): what was asked, and how long the file
    /// written REALLY is, re-read from the disk — an export cut short says so by itself.
    private func logExportStart(source: ExportRenderSource, range: ClosedRange<Double>, settings: ExportSettings) {
        let from = exportJob?.queueItemID != nil ? "file"
            : source.isSnapshot ? "copie figée" : settings.renderInBackground ? "copie" : "direct"
        let region = exportBatch.flatMap { $0.isActive ? " région \($0.current + 1)/\($0.total)" : nil } ?? ""
        Diag.log(.export, "export début « \(settings.destinationURL.lastPathComponent) » "
                 + "projet=« \(exportJob?.projectName ?? "") » portée=\(settings.rangeMode.rawValue)\(region) "
                 + String(format: "plage=%.3f–%.3f s (%.3f s) ", range.lowerBound, range.upperBound,
                          range.upperBound - range.lowerBound)
                 // Of the project in front: a frozen copy may come from another one.
                 + (source.isSnapshot ? "" : String(format: "contenu=%.3f s ", projectContentEnd))
                 + "arrière-plan=\(settings.renderInBackground ? "oui" : "non") source=\(from)")
    }

    private func logExportEnd(written url: URL) {
        guard Diag.isEnabled, let expected = exportJob?.renderedDuration else { return }
        DispatchQueue.global(qos: .utility).async {
            let seconds = (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.fileFormat.sampleRate }
            let name = url.lastPathComponent
            guard let seconds else {
                Diag.log(.export, "export fin « \(name) » : ok, durée illisible " + String(format: "(demandée %.3f s)", expected))
                return
            }
            // An MP3 carries its encoder's padding: a tenth of a second is not a hole.
            let off = abs(seconds - expected) > 0.1
            Diag.log(.export, "export fin « \(name) » : ok, "
                     + String(format: "durée=%.3f s (demandée %.3f s)", seconds, expected) + (off ? " ⚠️ ÉCART" : ""))
        }
    }

    private func finishExportWithFailure(_ message: String) {
        let wasCancelled = exportCancelFlag?.isCancelled == true || message == "Cancelled"
        let inBatch = exportBatch?.isActive == true
        exportCancelFlag = nil
        Diag.log(.export, "export fin « \(exportJob?.destination.lastPathComponent ?? "?") » : "
                 + (wasCancelled ? "annulé" : "ÉCHEC — \(message)"))
        // The partial wave is about to be deleted: nothing left to listen to.
        exportAudition.forget()
        exportJob?.phase = .failed(wasCancelled ? L("export.error.cancelledShort") : message)
        exportJob?.progress = 0
        scheduleExportStatusClear(after: wasCancelled ? 4 : 12)
        // A regions batch reports its failures ONCE, at the end, with the region named: one modal
        // per region would stack up, and the batch goes on with the next one.
        if exportBatch?.isActive == true {
            exportBatchRegionDidEnd(failure: wasCancelled ? L("export.error.cancelledShort") : message,
                                    cancelled: wasCancelled)
            return
        }
        // A cancellation is the user's decision: the banner is enough, no modal. A render of the queue
        // reports through its element and the queue's one summary, not through a modal of its own.
        if !wasCancelled, exportJob?.queueItemID == nil { exportAlert(L("export.phase.failed"), message) }
        if !inBatch {
            exportQueueRenderDidEnd(failure: wasCancelled ? L("export.error.cancelledShort") : message,
                                    cancelled: wasCancelled)
        }
    }

    /// Clears the banner afterwards (it stays a while so the result can be read and the
    /// file revealed).
    func scheduleExportStatusClear(after seconds: Double) {
        exportStatusClearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.exportJob?.isRunning != true,
                  self.exportBatch?.isActive != true, !self.exportQueue.isActive else { return }
            // The panel is a place one STAYS: the result, its waveform and the file one is
            // listening to must not vanish from under the eyes after a delay. The strip is the
            // transient one — it is there that a few seconds is the right lifetime.
            guard !self.exportPanelPresented else { return }
            self.exportAudition.forget()
            self.exportJob = nil
            self.exportBatch = nil
            self.exportPeaks = []
            self.exportLoudness.removeAll()
        }
        exportStatusClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Closes the banner at once (the ✕ button after an export has finished or failed).
    func dismissExportStatus() {
        guard exportJob?.isRunning != true, exportBatch?.isActive != true, !exportQueue.isActive else { return }
        exportStatusClearWork?.cancel()
        exportStatusClearWork = nil
        exportAudition.forget()
        exportJob = nil
        exportBatch = nil
        exportPeaks = []
        exportLoudness.removeAll()
    }

    func revealExportedFileInFinder() {
        // A regions batch: select ALL the files it wrote, not just the last one.
        if let written = exportBatch?.writtenURLs.filter({ FileManager.default.fileExists(atPath: $0.path) }),
           !written.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(written)
            return
        }
        guard let url = exportJob?.destination,
              FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Progress

    private func startExportProgressPolling() {
        exportProgressTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, let engine = self.engine, self.exportJob?.phase == .rendering else { return }
                let p = Double(engine.exportProgress())
                let share = Self.renderShare(of: self.exportJob?.settings.format ?? .wav)
                self.exportJob?.progress = min(1, max(0, p)) * share
                self.readExportPeaks()
                self.readExportLoudness()
                // What could be heard right now. Not the same number as the progress: the render
                // runs ahead of the writer's flush, and only what has been flushed can be opened.
                if let source = self.exportJob?.previewSource {
                    self.exportAudition.probe(source: source)
                }
            }
        }
        exportProgressTimer = timer
        RunLoop.main.add(timer, forMode: .common)   // goes on beating while a menu is open
    }

    private func stopExportProgressPolling() {
        exportProgressTimer?.invalidate()
        exportProgressTimer = nil
    }

    /// How many buckets the engine's tap cuts a render into — the waveform's full width, whatever
    /// the length of what is being rendered. @see OBJEngineCore `exportPeakResolution`.
    static let exportPeakResolution = Int(OBJEngineCore.exportPeakResolution())

    /// Reads the tap. The data's LENGTH is the progress of the drawing: the engine only hands
    /// over the buckets it has filled, so nothing here has to be kept in step with a second
    /// number. @see ExportWaveformView
    func readExportPeaks() {
        // WHILE PREPARING, THE TAP IS STILL THE PREVIOUS EXPORT'S. The engine makes a fresh one
        // when the render is actually launched — which is one deferred frame later, plus however
        // long the graph takes to build — and the tap is only zeroed by its `reset`, at the end of
        // that construction. Read in between, it answers the LAST render's shape, whole and
        // complete: a second export would flash the first one's waveform before its own began.
        // The phase is what knows there is nothing of this render yet, so it is what says so.
        guard exportJob?.phase != .preparing else { exportPeaks = []; return }
        guard let engine, let data = engine.exportPeaks() else { return }
        let count = data.count / MemoryLayout<Float>.size
        guard count > 0 else { return }
        var values = [Float](repeating: 0, count: count)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        // The tap's buckets divide what was ASKED; the drawing stands for the file, shorter once its tail is cut.
        if let job = exportJob, job.renderedDuration < job.askedDuration {
            let kept = max(1, min(count / 2, Int((Double(count / 2) * job.renderedDuration / job.askedDuration).rounded(.up))))
            values = (0..<count).map { values[($0 / 2) * kept / (count / 2) * 2 + $0 % 2] }
        }
        exportPeaks = values
    }

    /// Reads what the tap has measured of the LOUDNESS since the last call: only the new 100 ms
    /// sub-blocks come across (the engine takes the count already held), and they are appended to
    /// `exportLoudness`, whose windows, gates and curves are computed there. Called by the same
    /// 10 Hz timer as the peaks, and once more when the render ends — its last sub-blocks land
    /// between two beats.
    func readExportLoudness() {
        // Same rule as the peaks, for the same reason: while preparing, the tap is not this
        // render's yet, and nothing of the PREVIOUS one must show.
        guard exportJob?.phase != .preparing else {
            if exportLoudness.blockCount > 0 { exportLoudness.removeAll() }
            return
        }
        guard let engine,
              let data = engine.exportLoudnessBlocks(from: exportLoudness.blockCount),
              data.count >= 2 * MemoryLayout<Double>.size else { return }
        var count = data.count / (2 * MemoryLayout<Double>.size)
        var values = [Double](repeating: 0, count: count * 2)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0, count: count * 2 * MemoryLayout<Double>.size) }
        // Nothing of a tail that was cut off is measured.
        if let job = exportJob, job.renderedDuration < job.askedDuration {
            let kept = Int((job.renderedDuration / LoudnessAnalysis.subblockSeconds + 1e-6).rounded(.down))
            count = min(count, kept - exportLoudness.blockCount)
            guard count > 0 else { return }
        }
        // Built aside and stored once: one change notification per poll, not one per sub-block.
        var analysis = exportLoudness
        for i in 0..<count { analysis.append(energy: values[i * 2], truePeak: Float(values[i * 2 + 1])) }
        exportLoudness = analysis
    }

    // MARK: - Listening while it renders

    /// Play / stop the listening. It reads the file BEING WRITTEN — valid the whole way through,
    /// the writer brings its header up to date every six seconds of audio. @see ExportAudition
    func toggleExportAudition() {
        if exportAudition.isPlaying { exportAudition.stop(); return }
        guard let job = exportJob else { return }
        if let why = playBlocker { refuse(why); return }
        let from = exportAudition.position < exportAuditionDuration - 0.05 ? exportAudition.position : 0
        exportAudition.start(source: job.previewSource, from: from)
    }

    /// Seeks the listening, in 0…1 of the rendered range (a click in the waveform).
    func seekExportAudition(toFraction f: Double) {
        guard let job = exportJob else { return }
        exportAudition.start(source: job.previewSource,
                             from: min(max(0, f), 1) * exportAuditionDuration)
    }

    /// The length the waveform's width stands for: the range asked for. The audition can only
    /// reach what has been flushed — that is `exportAudition.availableDuration`, and the two are
    /// deliberately different numbers.
    var exportAuditionDuration: Double { exportJob?.renderedDuration ?? 0 }

    // MARK: - Dialogues

    /// Overwrite an existing file? Goes through `confirm`: from the interface the modal
    /// shows as before, but an export driven by the API decides according to `dialogPolicy` instead
    /// of freezing the process on an invisible alert. See EditViewModel+Dialogs.
    func confirmOverwrite(_ url: URL) -> Bool {
        confirm(L("export.overwrite.title", url.lastPathComponent),
                L("export.overwrite.info", url.deletingLastPathComponent().lastPathComponent),
                yes: L("export.overwrite.replace"), no: L("common.cancel"), api: "overwrite")
    }

    /// Sounds of the exported ranges cannot be found: said before starting, and the hand decides (I-EXP-10).
    func confirmExportWithoutMissingSounds(in ranges: [ClosedRange<Double>]) -> Bool {
        let names = missingSoundNames(in: ranges)
        guard !names.isEmpty else { return true }
        let shown = names.prefix(8).joined(separator: "\n") + (names.count > 8 ? "\n…" : "")
        return confirm(Ln("export.missing.title", names.count, names.count), L("export.missing.info", shown),
                       yes: L("export.missing.anyway"), no: L("common.cancel"), api: "allow_missing")
    }

    /// The same reason as `confirmOverwrite`: the message must survive the absence of a window.
    func exportAlert(_ title: String, _ info: String) {
        notify(title, info)
    }

    /// The destination folder picker (the name itself is typed in the export window).
    func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.title = L("export.chooseFolder.title")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = exportSettings.folder
        if panel.runModal() == .OK, let url = panel.url {
            exportSettings.folder = url
        }
    }
}

// MARK: - Typable time

/// The seconds ↔ "m:ss,cc" conversion for the export window's IN/OUT fields. The input is
/// tolerant: "90", "1:30", "1:30,5" and "1:30.50" all mean 90 s.
enum ExportTimecode {

    static func string(_ seconds: Double) -> String {
        let t = max(0, seconds)
        let m = Int(t) / 60
        let s = Int(t) % 60
        let cs = Int((t - t.rounded(.down)) * 100 + 0.5) % 100
        return String(format: "%d:%02d,%02d", m, s, cs)
    }

    static func seconds(_ text: String) -> Double? {
        let cleaned = text.replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return nil }
        let parts = cleaned.split(separator: ":", omittingEmptySubsequences: false)
        switch parts.count {
        case 1:
            return Double(parts[0])
        case 2:
            guard let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
            return m * 60 + s
        case 3:   // h:m:s, in case a long session is shown that way elsewhere
            guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2])
            else { return nil }
            return h * 3600 + m * 60 + s
        default:
            return nil
        }
    }
}

// MARK: - Musical time

/// The seconds ↔ "bar:beat:tick" conversion for the IN/OUT fields when the export is set
/// to musical units. Bars and beats are numbered from 1 (like the ruler, which
/// labels its first bar "1") and ticks from 0.
///
/// A bar and its beats are the time signature's (M-TMP-04): 6/8 has six beats, quavers, and lasts three crotchets.
/// The tempo is always in crotchets.
enum MusicalTimecode {

    /// Ticks per beat. 960 is the resolution of the sequencers that show this format (Pro Tools,
    /// Logic): beyond it the tick is no longer legible; below it, a triplet semiquaver can no
    /// longer be pointed at without rounding.
    static let ticksPerBeat = 960

    static func string(_ seconds: Double, map: TempoMap) -> String {
        let q = map.beat(at: max(0, seconds))
        var bar = map.barIndex(atBeat: q)
        let (start, end) = map.bar(bar), unit = map.signature(atBeat: start).beatLength
        let beats = max(0, (q - start) / unit)
        var beat = Int(beats)
        var tick = Int(((beats - beats.rounded(.down)) * Double(ticksPerBeat)).rounded())
        // The tick's rounding can carry over into the beat, and the beat's into the bar: without these carries
        // "3:4:960" would be shown instead of "4:1:000".
        if tick >= ticksPerBeat { tick = 0; beat += 1 }
        if Double(beat) * unit >= end - start - 1e-9 { beat = 0; bar += 1 }
        return String(format: "%d:%d:%03d", bar + 1, beat + 1, tick)
    }

    /// Tolerant input: "5" = bar 5 on its first beat, "5:3" = bar 5 beat 3,
    /// "5:3:480" = plus half a beat. Values out of bounds are accepted and carried over
    /// ("1:9" in 4/4 means "3:1") — that is more useful than refusing the keystroke.
    static func seconds(_ text: String, map: TempoMap) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces)
            .split(separator: ":", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        let numbers = parts.map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard let first = numbers[0], numbers.allSatisfy({ $0 != nil }) else { return nil }

        guard abs(first) < 1e6 else { return nil }
        let start = map.bar(Int(first.rounded(.down)) - 1).start, sig = map.signature(atBeat: start)
        let beat = (first - first.rounded(.down)) * Double(sig.numerator) + (parts.count > 1 ? (numbers[1] ?? 1) - 1 : 0)
        let tick = parts.count > 2 ? (numbers[2] ?? 0) : 0
        return map.time(at: max(0, start + (beat + tick / Double(ticksPerBeat)) * sig.beatLength))
    }
}
