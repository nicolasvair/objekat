import Foundation

// MARK: - Export

/// Renders the mix to a file. The render is ASYNCHRONOUS (the engine works on its own thread):
/// `export.run` therefore returns a `job_id` rather than lying about work that isn't finished.
///
/// DEFAULTS DELIBERATELY DIFFERENT FROM THE PANEL'S. The panel offers 48 kHz 24-bit WAV, which is
/// delivery quality; the API is there first of all to CHECK — a script that renders forty
/// variants wants light files, playable at once. Hence MP3 44.1 kHz over the whole project.
///
/// The API reads NO preference: the panel, for its part, picks up the settings of the last
/// manual export (`makeExportSettings`). If a command inherited them, a script's result would
/// depend on what was ticked in the panel yesterday — a render has to be reproducible.
extension CommandRegistry {

    func registerExportCommands() {

        register("export.run",
                 summary: "Renders the mix to a file (asynchronous). Returns a job_id. "
                        + "Defaults: MP3, 44100 Hz, the whole project, in the project folder.",
                 params: [ParamSpec("overwrite", "bool", required: false,
                                    "Required (true) when the file already exists; without it nothing is written."),
                          ParamSpec("allow_missing", "bool", required: false,
                                    "Required (true) when a sound of the exported range cannot be found (it is "
                                    + "silent in the file), or when a coded image effect of a video has its extension "
                                    + "missing. Without it nothing is written."),
                          ParamSpec("path", "string", required: false,
                                    "Destination file. The extension is imposed by the "
                                    + "format. Default: <project folder>/<project name>."),
                          ParamSpec("format", "string", required: false,
                                    "mp3 (default), wav, flac, mp4 or mov. mp4 = H.264 or H.265 + AAC (44100 or "
                                    + "48000 Hz), mov = ProRes 422 + 24-bit PCM: the mix AND the composed picture "
                                    + "(the preview's graph: fades, mute, image effects); refused (bad_params) "
                                    + "when the project shows no picture."),
                          ParamSpec("video_codec", "string", required: false, "h264 (default) or h265. mp4 only."),
                          ParamSpec("video_quality", "string", required: false,
                                    "light, normal (default) or high: half, once or twice the usual bit rate. mp4 only."),
                          ParamSpec("prores", "string", required: false, "lt, 422 (default) or hq. mov only."),
                          ParamSpec("width", "int", required: false,
                                    "With `height`: the size of the picture, 16 to 8192, made even. Default: that of the "
                                    + "first picture of the range; another shape is fitted, black around. mp4 and mov."),
                          ParamSpec("height", "int", required: false, "See `width`."),
                          ParamSpec("fps", "number", required: false,
                                    "Frames per second, 1 to 120. Default: those of the first picture of the range. mp4 and mov."),
                          ParamSpec("sample_rate", "number", required: false,
                                    "44100 (default) or 48000; WAV and FLAC also take 88200 and 96000."),
                          ParamSpec("bit_depth", "int", required: false,
                                    "16 or 24 (default). WAV and FLAC only (FLAC is integer: no 32-bit float, "
                                    + "anything above 0 dBFS is clipped)."),
                          ParamSpec("dithering", "bool", required: false,
                                    "Dither noise on render (default true). WAV and FLAC only."),
                          ParamSpec("range", "string", required: false,
                                    "project (default) = all the content; inout = the range between "
                                    + "the project's IN/OUT markers; regions = one file PER REGION "
                                    + "of the marker band, named after it, in `folder`."),
                          ParamSpec("scope", "string", required: false,
                                    "An alias of `range` (same values). Giving both with different "
                                    + "values is refused."),
                          ParamSpec("regions", "uuid[]", required: false,
                                    "regions scope only: the regions to render, by marker id. Absent = "
                                    + "the ones currently ticked (`export.regions`, `export.set_regions`). "
                                    + "Given, they are used as they are and the ticks are left alone."),
                          ParamSpec("folder", "string", required: false,
                                    "regions scope only: the destination FOLDER (must exist). Default: "
                                    + "the project folder. `path` is refused in this scope."),
                          ParamSpec("name_template", "string", required: false,
                                    "Names the file(s) from a template: {project} {region} {n:02} {date} "
                                    + "{time} {format} {rate} {bits} (aliases of the three languages "
                                    + "accepted and rewritten to these canonical keys; an unknown {key} "
                                    + "is kept as typed). Regions scope: one name per region (default "
                                    + "`{region}`, the region's own name). Other scopes: the file's name "
                                    + "in the project folder (default: the project's name). Refused "
                                    + "(`bad_params`) with `path`. See `export.name_preview`."),
                          ParamSpec("start", "number|string", required: false,
                                    "Start. A number = seconds; a string = 'm:ss,cc' (1:30,5) or "
                                    + "'bar:beat:tick' (3:1:0), like the panel's own "
                                    + "fields. With `end`, imposes the range and overrides "
                                    + "`range`."),
                          ParamSpec("end", "number|string", required: false, "End. See `start`."),
                          ParamSpec("set_markers", "bool", required: false,
                                    "Move the project's IN/OUT markers onto `start`/`end` too "
                                    + "(default false). The panel always does; a command "
                                    + "must not leave traces unless asked to."),
                          ParamSpec("background", "bool", required: false,
                                    "Render on a COPY of the project (default false). The copy "
                                    + "instantiates every plugin before starting — slower to "
                                    + "get going, but the app stays usable."),
                          ParamSpec("remember", "bool", required: false,
                                    "Launch as the panel does (default false): the settings become the "
                                    + "window's next ones — the app's preferences AND this project's "
                                    + "`exportPrefs` (see `export.prefs.get`). The project is NOT marked "
                                    + "modified: the new prefs reach the file at the next save. "
                                    + "A script's export otherwise writes no preference.")],
                 // An export doesn't change the project: nothing to undo.
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            _ = try CommandContext.shared.requireEngine()

            guard vm.exportJob?.isRunning != true, vm.exportBatch?.isActive != true else {
                throw CommandError(code: .invalid_state, message: "an export is already running")
            }

            // The queue is working: an export launched beside it would race its elements for the engine.
            // Paused (or empty), the queue steps aside and waits for this one.
            guard !vm.exportQueue.isActive else {
                throw CommandError(code: .invalid_state,
                                   message: "the export queue is active: add this export to it "
                                          + "(export.queue.add), or pause the queue (export.queue.pause)")
            }

            let request = try CommandAdapters.exportRequest(from: p, vm: vm)
            let settings = request.settings
            if settings.format.isVideo, !vm.canExportVideo {
                throw CommandError(code: .bad_params,
                                   message: "\(settings.format.rawValue) needs a picture object in the project (import a video first)")
            }
            let remember = request.remember
            let nameTemplate = request.nameTemplate

            if request.isRegions {
                let targets = request.targets
                let jobID = JobRegistry.shared.begin(command: "export.run")
                vm.runExport(settings, persistingPreferences: remember)
                // Refused before any work (unwritable folder, an overwrite turned down by the
                // dialogue policy), or every region refused: no batch under way.
                guard vm.exportBatch?.isActive == true else {
                    JobRegistry.shared.finish(jobID, result: .object(["started": .bool(false)]))
                    throw CommandError(code: .engine_error,
                                       message: "export refused — see `app.dialogs` for the reason")
                }
                CommandAdapters.followExport(jobID, in: vm, destination: settings.folder)
                // The files announced are the batch's own frozen ones (resolved ONCE at the launch),
                // not a second resolution a minute boundary could have made different.
                let launched = vm.exportBatch?.targets ?? targets
                var answer: [String: JSONValue] = [
                    "job_id": .string(jobID),
                    "destination": .string(settings.folder.path),
                    "name_template": .string(settings.regionsNameTemplate),
                    "regions": .array(launched.map { t in
                        .object(["id": .string(t.id.uuidString),
                                 "name": .string(t.regionName),
                                 "file": .string(t.fileBase + "." + settings.format.fileExtension),
                                 "start": .number(t.start), "end": .number(t.end)])
                    }),
                ]
                let unknown = ExportNameTemplate.unknownKeys(settings.regionsNameTemplate)
                if !unknown.isEmpty { answer["unknown_keys"] = .array(unknown.map { .string($0) }) }
                return .object(answer)
            }

            var destination = settings.destinationURL
            let jobID = JobRegistry.shared.begin(command: "export.run")
            vm.runExport(settings, persistingPreferences: remember)

            // `runExport` can refuse BEFORE doing any work (unreadable folder, an overwrite turned
            // down by the dialogue policy): it then leaves a message and creates no job. Letting it
            // through would return a job_id that never came to anything.
            guard vm.exportJob != nil else {
                JobRegistry.shared.finish(jobID, result: .object(["started": .bool(false)]))
                throw CommandError(code: .engine_error,
                                   message: "export refused — see `app.dialogs` for the reason")
            }
            if settings.resolvesNameAtLaunch, let job = vm.exportJob { destination = job.destination }
            CommandAdapters.followExport(jobID, in: vm, destination: destination)
            var answer: [String: JSONValue] = ["job_id": .string(jobID),
                                               "destination": .string(destination.path)]
            if let nameTemplate {
                answer["name_template"] = .string(nameTemplate)
                let unknown = ExportNameTemplate.unknownKeys(nameTemplate)
                if !unknown.isEmpty { answer["unknown_keys"] = .array(unknown.map { .string($0) }) }
            }
            return .object(answer)
        }

        register("export.panel",
                 summary: "Opens or closes the export panel. It is what decides where a render "
                        + "SHOWS itself: with the panel open, a direct render stays in it "
                        + "(waveform, progress, listening); closed, the strip under the "
                        + "transport takes over. `export.run` never OPENS one by itself. "
                        + "While a render runs, `open: true` brings the panel back onto THAT "
                        + "render (its own settings, greyed) — the strip's Show button. "
                        + "With no interface it only sets the state (`panel_open`): no window.",
                 params: [ParamSpec("open", "bool", required: true,
                                    "true = open on the settings, false = close.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            if try p.bool("open") {
                // A render under way: bring the panel back onto IT (the strip's "Show" button),
                // rather than opening on fresh settings and refusing with "already running".
                if vm.exportJob?.isRunning == true { vm.reopenExportPanel() } else { vm.openExportPanel() }
            } else {
                guard !vm.exportPanelPresented || !vm.directExportIsRunning else {
                    throw CommandError(code: .invalid_state,
                                       message: "a direct export is running: its window stays until the end or `export.cancel`")
                }
                vm.closeExportPanel()
            }
            return .object(["open": .bool(vm.exportPanelPresented)])
        }

        register("export.status",
                 summary: "State of the running export, or of the last one to finish. "
                        + "`panel_open` says whether the export panel is showing it: a DIRECT "
                        + "render keeps the panel, a background one closes it. It is a STATE, "
                        + "not a fact about the screen: with no interface (`--headless`) "
                        + "`export.panel` sets it all the same, and no window ever appears. "
                        + "`panel_settings` (panel open): scope, folder and name it offers to export next. "
                        + "`panel_visible` is the reality: `panel_open` AND a window able to "
                        + "show it, so it is always false headless. `loudness` is what "
                        + "the render has measured so far (ITU-R BS.1770-4 / EBU R128): "
                        + "`integrated` (LUFS, gated), `lra` (LU), `true_peak` (dBTP), "
                        + "`momentary` / `short_term` (the latest windows, LUFS), "
                        + "`momentary_max` / `short_term_max`, and `blocks` (the number of 100 ms "
                        + "sub-blocks measured). A value that does not exist yet, or is "
                        + "silence (-infinity), is null. A regions export adds `batch`: "
                        + "`total`, `current` (1-based, the region under way), `name`, `file`, "
                        + "`progress` (0…1 over the whole batch) and `results` (per region: id, name, "
                        + "file, status pending|running|done|failed|cancelled, error). The top-level "
                        + "`progress`/`phase` stay those of the region under way.") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            guard let job = vm.exportJob else {
                return .object(["running": .bool(false),
                                "panel_open": .bool(vm.exportPanelPresented),
                                "panel_visible": .bool(vm.exportPanelPresented && vm.hasInterface),
                                "loudness": .null])
            }
            guard case .object(var payload) = CommandAdapters.exportPayload(job) else {
                return CommandAdapters.exportPayload(job)
            }
            payload["panel_open"] = .bool(vm.exportPanelPresented)
            payload["panel_visible"] = .bool(vm.exportPanelPresented && vm.hasInterface)
            if vm.exportPanelPresented {
                let s = vm.exportSettings
                payload["panel_settings"] = .object(["scope": .string(s.rangeMode.rawValue),
                                                     "folder": .string(s.folder.path),
                                                     "name": .string(s.name)])
            }
            // A regions export: which region of how many, and what became of each.
            if let batch = vm.exportBatch {
                payload["batch"] = CommandAdapters.exportBatchPayload(batch, currentProgress: job.progress)
            }
            // Read from the ENGINE now, not from what the panel's timer last cached.
            vm.readExportLoudness()
            payload["loudness"] = CommandAdapters.loudnessPayload(vm.exportLoudness)
            return .object(payload)
        }

        register("export.loudness",
                 summary: "The loudness CURVES of the render (or of the last one to finish), cut down to "
                        + "at most `points` samples evenly spread over its 100 ms sub-blocks: "
                        + "`times` (s, the instant each window ENDS), `momentary` (400 ms), "
                        + "`short_term` (3 s) and `integrated` (the gated value as it stood at "
                        + "that instant), all in LUFS. A curve is null where its window has not "
                        + "filled yet or where it is silence. `summary` is the same object as "
                        + "`export.status.loudness`.",
                 params: [ParamSpec("points", "int", required: false,
                                    "How many samples at most (default 200, 1 … 5000).")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard vm.exportJob != nil else {
                throw CommandError(code: .invalid_state, message: "no export to measure")
            }
            let points = try p.int("points", or: 200)
            guard (1...5000).contains(points) else {
                throw CommandError(code: .bad_params, message: "points must be 1 … 5000")
            }
            vm.readExportLoudness()
            let a = vm.exportLoudness
            let c = a.curves(points: points)
            func series(_ v: [Double?]) -> JSONValue {
                .array(v.map { $0.map { .number($0) } ?? .null })
            }
            return .object([
                "blocks": .int(a.blockCount),
                "duration": .number(a.duration),
                "times": .array(c.times.map { .number($0) }),
                "momentary": series(c.momentary),
                "short_term": series(c.shortTerm),
                "integrated": series(c.integrated),
                "summary": CommandAdapters.loudnessPayload(a),
            ])
        }

        register("export.preview",
                 summary: "What the panel shows OF a render while it runs: how far the waveform "
                        + "has grown (the engine's tap) and how much of the file can already be "
                        + "listened to (what the writer has flushed to disk). The two are "
                        + "different numbers — the render runs ahead of the flush. "
                        + "`output_device` is the sound card the listening goes out on, read "
                        + "back from the listening engine's own AudioUnit. `listen` (optional) "
                        + "starts (true, from the beginning) or stops (false) the listening — "
                        + "the machine's door onto the listen button, and it really plays.",
                 params: [ParamSpec("listen", "bool", required: false,
                                    "true = start listening from 0, false = stop.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard let job = vm.exportJob else {
                throw CommandError(code: .invalid_state, message: "no export to show")
            }
            if let listen = try p.optionalBool("listen") {
                if listen {
                    vm.exportAudition.start(source: job.previewSource, from: 0)
                } else {
                    vm.exportAudition.stop()
                }
            }
            // Read from the ENGINE and from the FILE, not from what the panel's timer last
            // cached: a command that only echoed the display could not prove the display right.
            vm.readExportPeaks()
            vm.exportAudition.probe(source: job.previewSource, force: true)
            let peaks = vm.exportPeaks
            let filled = peaks.count / 2
            let loudest = peaks.map { abs($0) }.max() ?? 0
            return .object([
                "peaks_filled": .number(Double(filled)),
                "peaks_total": .number(Double(EditViewModel.exportPeakResolution)),
                "peak_amplitude": .number(Double(loudest)),
                "audible_seconds": .number(vm.exportAudition.availableDuration),
                "rendered_duration": .number(job.renderedDuration),
                "source": .string(job.previewSource.path),
                "listening": .bool(vm.exportAudition.isPlaying),
                "output_device": .stringOrNull(vm.exportAudition.outputDeviceName()),
            ])
        }

        // MARK: Regions scope — the picker's two doors

        register("export.regions",
                 summary: "The regions the `regions` export scope works on: every region of the "
                        + "marker band (hidden rows included, flagged `lane_visible`; marks carried by "
                        + "objects are not regions), in start-time order, with whether it is ticked "
                        + "and the file it would write. `file_name` (with its extension) is null for "
                        + "an unticked region; names are made unique among the TICKED ones only. "
                        + "`warnings` may hold empty_name, duplicate_name, file_exists. Read-only.",
                 params: [ParamSpec("format", "string", required: false,
                                    "mp3 (default), wav or flac — decides the extension of `file_name`."),
                          ParamSpec("folder", "string", required: false,
                                    "The destination folder `file_exists` is checked against. Default: "
                                    + "the project folder; without one, file_exists is never reported."),
                          ParamSpec("name_template", "string", required: false,
                                    "The template the files are named by (default `{region}`, as "
                                    + "`export.run` writes them). `sample_rate` and `bit_depth` (as in "
                                    + "`export.run`) feed {rate} and {bits}."),
                          ParamSpec("sample_rate", "number", required: false, "As `export.run`."),
                          ParamSpec("bit_depth", "int", required: false, "As `export.run`.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            var settings = ExportSettings()
            try CommandAdapters.exportEncoding(p, into: &settings)
            let template = try p.optionalString("name_template")
                .map { ExportNameTemplate.canonicalized($0) } ?? "{region}"
            let folder: URL? = try p.optionalString("folder").map {
                URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
            } ?? vm.projectFolder
            if let folder { settings.folder = folder }

            let names = vm.exportRegionFileNames(template: template, settings: settings)
            let warnings: [UUID: [ExportRegionWarning]] = folder == nil
                ? [:] : vm.exportRegionWarnings(names: names, settings: settings)
            let entries = vm.exportRegions
            return .object([
                "count": .int(entries.count),
                "selected_count": .int(entries.filter { vm.isExportRegionSelected($0.id) }.count),
                "folder": .stringOrNull(folder?.path),
                "name_template": .string(template),
                "regions": .array(entries.map { e -> JSONValue in
                    let selected = vm.isExportRegionSelected(e.id)
                    var o: [String: JSONValue] = [
                        "id": .string(e.id.uuidString),
                        "lane": .string(e.laneID.uuidString),
                        "lane_name": .string(e.laneName),
                        "lane_visible": .bool(e.laneVisible),
                        "name": .string(e.name),
                        "start": .number(e.start),
                        "end": .number(e.end),
                        "duration": .number(e.duration),
                        "number": .int(e.number),
                        "selected": .bool(selected),
                        "file_name": .null,
                        "warnings": .array((warnings[e.id] ?? []).map { .string($0.rawValue) }),
                    ]
                    if selected, let a = names[e.id] {
                        o["file_name"] = .string(a.base + "." + settings.format.fileExtension)
                    }
                    return .object(o)
                }),
            ])
        }

        register("export.name_preview",
                 summary: "Resolves a NAME TEMPLATE without exporting anything (read-only): the keys "
                        + "are {project} {region} {n:02} {date} (yyyy-MM-dd) {time} (HH-mm) {format} "
                        + "(WAV, MP3, FLAC) {rate} (44.1k, 48k, 88.2k, 96k) {bits} (16 or 24; empty in "
                        + "MP3). Aliases of the three interface languages ({projet}, {région}, "
                        + "{fréq}, {fecha}…) are accepted and rewritten: `canonical` is what would be "
                        + "stored. An unknown {key} is not an error: it is kept as typed and listed in "
                        + "`unknown_keys`. Separators an empty key leaves behind are cleaned up. "
                        + "scope `project` answers `name` (the file's name, extension excluded, and "
                        + "`file_name` with it; `fell_back` when the template resolved to nothing and "
                        + "the default export name was taken); scope `regions` answers `names`: one "
                        + "entry per TICKED region (id, name, file_name, warnings — as in "
                        + "`export.regions`), names made unique among them.",
                 params: [ParamSpec("template", "string", "The template to resolve."),
                          ParamSpec("scope", "string", required: false,
                                    "project (default) or regions."),
                          ParamSpec("format", "string", required: false,
                                    "mp3 (default), wav or flac."),
                          ParamSpec("sample_rate", "number", required: false, "As `export.run`."),
                          ParamSpec("bit_depth", "int", required: false, "As `export.run`."),
                          ParamSpec("folder", "string", required: false,
                                    "regions scope: the folder `file_exists` is checked against "
                                    + "(default: the project folder).")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let raw = try p.string("template")
            let canonical = ExportNameTemplate.canonicalized(raw)
            var settings = ExportSettings()
            try CommandAdapters.exportEncoding(p, into: &settings)
            var answer: [String: JSONValue] = [
                "template": .string(raw),
                "canonical": .string(canonical),
                "unknown_keys": .array(ExportNameTemplate.unknownKeys(raw).map { .string($0) }),
            ]
            switch try p.string("scope", or: "project").lowercased() {
            case "project":
                settings.projectNameTemplate = canonical
                let resolved = ExportNameTemplate.resolve(
                    canonical, context: vm.exportNameContext(for: settings))
                let name = resolved.isEmpty ? L("export.defaultName") : resolved
                answer["name"] = .string(name)
                answer["file_name"] = .string(name + "." + settings.format.fileExtension)
                answer["fell_back"] = .bool(resolved.isEmpty)
            case "regions":
                let folder: URL? = try p.optionalString("folder").map {
                    URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
                } ?? vm.projectFolder
                if let folder { settings.folder = folder }
                let names = vm.exportRegionFileNames(template: canonical, settings: settings)
                let warnings: [UUID: [ExportRegionWarning]] = folder == nil
                    ? [:] : vm.exportRegionWarnings(names: names, settings: settings)
                answer["names"] = .array(vm.selectedExportRegions.compactMap { e -> JSONValue? in
                    guard let a = names[e.id] else { return nil }
                    return .object([
                        "id": .string(e.id.uuidString),
                        "name": .string(a.base),
                        "file_name": .string(a.base + "." + settings.format.fileExtension),
                        "warnings": .array((warnings[e.id] ?? []).map { .string($0.rawValue) }),
                    ])
                })
            default:
                throw CommandError(code: .bad_params, message: "'scope' expected: project or regions")
            }
            return .object(answer)
        }

        // MARK: The window's memory — per project

        register("export.prefs.get",
                 summary: "What the export window remembers FOR THIS PROJECT (read-only). `stored` is the "
                        + "project's own `exportPrefs` as they stand in memory (null when it has none; "
                        + "`folder` absolute; `deselected_regions` the ids of the regions unticked in the "
                        + "picker, only those that still exist) — saved with the project at the next save. "
                        + "`effective` is what the window WOULD open on, computed without opening anything: "
                        + "field by field the project's value, else the app's last export, else the "
                        + "defaults; a stored scope that means nothing here (regions with no region, in-out "
                        + "with no zone) opens on the whole project, a stored folder that is gone or not "
                        + "writable on the project folder. `name` is the file name the window would "
                        + "propose.") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            return CommandAdapters.exportPrefsPayload(vm)
        }

        register("export.prefs.set",
                 summary: "Writes the export window's memory for THIS project, the way a manual export "
                        + "does — without exporting (`export.run remember:true` is the other way). Only "
                        + "the fields given are changed; `clear` forgets every stored field first. "
                        + "Templates are stored in canonical keys. Outside the undo history, and the "
                        + "project is NOT marked modified (the prefs reach the file at the next save). "
                        + "Answers like `export.prefs.get`. The ticked regions are set with "
                        + "`export.set_regions`.",
                 params: [ParamSpec("clear", "bool", required: false,
                                    "true = drop every stored field before applying the others."),
                          ParamSpec("scope", "string", required: false, "project | inout | regions."),
                          ParamSpec("format", "string", required: false, "mp3, wav, flac, mp4 or mov."),
                          ParamSpec("sample_rate", "number", required: false, "44100, 48000, 88200 or 96000."),
                          ParamSpec("bit_depth", "int", required: false, "16 or 24."),
                          ParamSpec("dithering", "bool", required: false, ""),
                          ParamSpec("video_codec", "string", required: false, "h264 or h265."),
                          ParamSpec("video_quality", "string", required: false, "light, normal or high."),
                          ParamSpec("prores", "string", required: false, "lt, 422 or hq."),
                          ParamSpec("width", "int", required: false,
                                    "With `height`: the size of a video; 0 and 0 = that of the first picture."),
                          ParamSpec("height", "int", required: false, "See `width`."),
                          ParamSpec("fps", "number", required: false, "The rate of a video; 0 = that of the first picture."),
                          ParamSpec("project_name_template", "string", required: false,
                                    "The template of the single file (project and in-out scopes)."),
                          ParamSpec("regions_name_template", "string", required: false,
                                    "The template of the regions scope's files."),
                          ParamSpec("folder", "string", required: false,
                                    "The destination folder (stored as given, absolute; it is not "
                                    + "required to exist: the window falls back on the project folder)."),
                          ParamSpec("render_in_background", "bool", required: false, ""),
                          ParamSpec("time_field_unit", "string", required: false,
                                    "Time or BPM: the unit of the IN/OUT fields.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            var prefs = vm.exportProjectPrefs ?? ExportProjectPrefs()
            if try p.optionalBool("clear") ?? false { prefs = ExportProjectPrefs() }
            if let v = try p.optionalString("scope") {
                switch v.lowercased() {
                case "project", "wholeproject": prefs.scope = ExportSettings.TimeRangeMode.wholeProject.rawValue
                case "inout":                   prefs.scope = ExportSettings.TimeRangeMode.inOut.rawValue
                case "regions":                 prefs.scope = ExportSettings.TimeRangeMode.regions.rawValue
                default:
                    throw CommandError(code: .bad_params, message: "'scope' expected: project, inout or regions")
                }
            }
            if let v = try p.optionalString("format") {
                guard ExportSettings.FileFormat(rawValue: v.lowercased()) != nil else {
                    throw CommandError(code: .bad_params, message: "'format' expected: mp3, wav, flac, mp4 or mov")
                }
                prefs.format = v.lowercased()
            }
            if let v = try p.optionalDouble("sample_rate") {
                guard [44100, 48000, 88200, 96000].contains(v) else {
                    throw CommandError(code: .bad_params, message: "'sample_rate' expected: 44100, 48000, 88200 or 96000")
                }
                prefs.sampleRate = v
            }
            if let v = try p.optionalInt("bit_depth") {
                guard v == 16 || v == 24 else {
                    throw CommandError(code: .bad_params, message: "'bit_depth' expected: 16 or 24")
                }
                prefs.bitDepth = v
            }
            if let v = try p.optionalBool("dithering") { prefs.dithering = v }
            func choice<T: RawRepresentable & CaseIterable>(_ key: String, _ type: T.Type) throws -> String?
            where T.RawValue == String {
                guard let v = try p.optionalString(key)?.lowercased() else { return nil }
                guard T(rawValue: v) != nil else {
                    throw CommandError(code: .bad_params, message: "'\(key)' expected: "
                                       + T.allCases.map(\.rawValue).joined(separator: ", "))
                }
                return v
            }
            if let v = try choice("video_codec", VideoEncoding.Codec.self) { prefs.videoCodec = v }
            if let v = try choice("video_quality", VideoEncoding.Quality.self) { prefs.videoQuality = v }
            if let v = try choice("prores", VideoEncoding.ProRes.self) { prefs.proRes = v }
            let w = try p.optionalInt("width"), h = try p.optionalInt("height")
            guard (w == nil) == (h == nil) else {
                throw CommandError(code: .bad_params, message: "'width' and 'height' come as a pair")
            }
            if let w, let h {
                let auto = w == 0 && h == 0
                prefs.videoWidth = auto ? nil : VideoFrameChoice.side(w)
                prefs.videoHeight = auto ? nil : VideoFrameChoice.side(h)
            }
            if let v = try p.optionalDouble("fps") { prefs.videoFPS = v == 0 ? nil : VideoFrameChoice.rate(v) }
            if let v = try p.optionalString("project_name_template") {
                prefs.projectNameTemplate = ExportNameTemplate.canonicalized(v)
            }
            if let v = try p.optionalString("regions_name_template") {
                prefs.regionsNameTemplate = ExportNameTemplate.canonicalized(v)
            }
            if let v = try p.optionalString("folder") {
                prefs.folder = URL(fileURLWithPath: (v as NSString).expandingTildeInPath, isDirectory: true)
                    .standardizedFileURL.path
            }
            if let v = try p.optionalBool("render_in_background") { prefs.renderInBackground = v }
            if let v = try p.optionalString("time_field_unit") {
                guard let unit = GridMode.allCases.first(where: { $0.rawValue.lowercased() == v.lowercased() }) else {
                    throw CommandError(code: .bad_params, message: "'time_field_unit' expected: Time or BPM")
                }
                prefs.timeFieldUnit = unit.rawValue
            }
            vm.exportProjectPrefs = prefs
            return CommandAdapters.exportPrefsPayload(vm)
        }

        register("export.set_regions",
                 summary: "Ticks or unticks regions for the `regions` export scope — what the picker's "
                        + "checkboxes and its Select all / Select none / Invert buttons do. The ticks "
                        + "belong to the PROJECT: the unticked ones are saved with it "
                        + "(`exportPrefs`, session format 41) and come back when it is reopened; "
                        + "changing them does not mark it modified. `action`: select, "
                        + "deselect (both take `regions`), only (ticks exactly `regions`), all, none, "
                        + "invert. Answers with the ticked ids.",
                 params: [ParamSpec("action", "string", "select | deselect | only | all | none | invert."),
                          ParamSpec("regions", "uuid[]", required: false,
                                    "The regions concerned (select, deselect, only).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let action = try p.string("action").lowercased()
            switch action {
            case "all":    vm.selectAllExportRegions()
            case "none":   vm.selectNoExportRegions()
            case "invert": vm.invertExportRegions()
            case "select", "deselect", "only":
                let ids = try p.uuids("regions")
                let known = Set(vm.exportRegions.map(\.id))
                if let bad = ids.first(where: { !known.contains($0) }) {
                    throw CommandError(code: .not_found, message: "unknown region: \(bad.uuidString)")
                }
                if action == "only" { vm.selectNoExportRegions() }
                for id in ids { vm.setExportRegion(id, selected: action != "deselect") }
            default:
                throw CommandError(code: .bad_params,
                                   message: "'action' expected: select, deselect, only, all, none or invert")
            }
            let ticked = vm.selectedExportRegions
            return .object(["selected_count": .int(ticked.count),
                            "selected": .array(ticked.map { .string($0.id.uuidString) })])
        }

        register("object.render_isolated",
                 summary: "Renders ONE object, just the object, to a wav file — or a flac file when `path` "
                        + "ends in .flac (integer, see `bit_depth`; the result then reports the peak). "
                        + "Asynchronous. Returns a "
                        + "job_id. The file holds everything that belongs to the object — its own plugins, "
                        + "gain and pan, fades, window, speed, and its content for a group or MIDI object — "
                        + "and nothing around it: no parent group's chain, no stem, no master, no aux or "
                        + "sends. Laid back at the same start, the file is iso with the object as it "
                        + "sounded alone. Unlike `export.run`, it does not render the mix.",
                 params: [ParamSpec("id", "uuid", "Object to render (clip, group or MIDI; not an aux "
                                    + "nor an infinite bus)."),
                          ParamSpec("path", "string", "Destination wav or flac (written as is, overwritten). "
                                    + "The extension picks the format."),
                          ParamSpec("start", "number", required: false,
                                    "Start in seconds (default: the object's start)."),
                          ParamSpec("end", "number", required: false,
                                    "End in seconds (default: start + duration). The range is written "
                                    + "to the sample, with no tail margin."),
                          ParamSpec("sample_rate", "number", required: false, "Default 48000."),
                          ParamSpec("bit_depth", "int", required: false,
                                    "16 or 24 (default; written as an integer wav or flac).")],
                 // A render reads the project, never writes it.
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let engine = try CommandContext.shared.requireEngine()
            let id = try p.uuid("id")
            guard let object = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            guard !object.isAux, !object.isInfiniteBus else {
                throw CommandError(code: .invalid_state,
                                   message: "a bus (aux or infinite group) has no span to render")
            }
            let path = try p.string("path")
            guard !path.isEmpty else {
                throw CommandError(code: .bad_params, message: "'path' must not be empty")
            }
            let start = try p.optionalDouble("start") ?? object.startTime
            let end = try p.optionalDouble("end") ?? (object.startTime + object.duration)
            guard end > start else {
                throw CommandError(code: .bad_params, message: "'end' must be after 'start'")
            }
            let sampleRate = try p.double("sample_rate", or: 48000)
            guard sampleRate >= 8000, sampleRate <= 192000 else {
                throw CommandError(code: .bad_params, message: "'sample_rate' out of range")
            }
            let depth = try p.int("bit_depth", or: 24)
            guard depth == 16 || depth == 24 else {
                throw CommandError(code: .bad_params, message: "expected bit depth: 16 or 24")
            }
            let jobID = JobRegistry.shared.begin(command: "object.render_isolated")
            engine.renderObjectAlone(toFileAsync: id.uuidString, filePath: path,
                                     start: start, end: end,
                                     sampleRate: sampleRate, bitDepth: depth) { ok in
                Task { @MainActor in
                    if ok {
                        var result: [String: JSONValue] = [
                            "path": .string(path), "start": .number(start), "end": .number(end),
                            "sample_rate": .number(sampleRate), "bit_depth": .int(depth)]
                        // FLAC is integer: the engine measured what it handed the writer, so a script
                        // learns that the file was clipped instead of finding out by ear. (The engine is
                        // fetched here, on the main actor: it is not Sendable, so the completion cannot
                        // capture it.) Only a FLAC render is measured; any other answers nil.
                        if let peak = try? CommandContext.shared.requireEngine()
                            .takeRenderPeak(forFilePath: path)?.doubleValue {
                            result["peak_linear"] = .number(peak)
                            result["clipped"] = .bool(peak > 1.0 + 1e-6)
                        }
                        JobRegistry.shared.finish(jobID, result: .object(result))
                    } else {
                        JobRegistry.shared.fail(jobID, error: CommandError(
                            code: .engine_error, message: "the isolated render failed (see the log)"))
                    }
                }
            }
            return .object(["job_id": .string(jobID)])
        }

        register("export.cancel",
                 summary: "Cancels the running export (the engine stops at the next block). A regions "
                        + "export stops cleanly: the region under way is interrupted, the following "
                        + "ones are never started (status `cancelled`), those already written stay. On an export "
                        + "queue element it cancels that element (the queue goes on): same as "
                        + "`export.queue.cancel_current`.",
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            guard vm.exportJob?.isRunning == true || vm.exportBatch?.isActive == true else {
                throw CommandError(code: .invalid_state, message: "no export running")
            }
            vm.cancelExport()
            return .object(["cancelled": .bool(true)])
        }
    }
}

/// What `export.run` and `export.queue.add` read out of their parameters.
struct ExportRequest {
    var settings: ExportSettings
    /// `remember`: the settings become the window's next ones.
    var remember: Bool
    /// The canonical name template, if one was given.
    var nameTemplate: String?
    /// The regions scope: a batch, `targets` being its renders (one per region, names resolved).
    var isRegions: Bool
    var targets: [ExportBatch.Target]
}

extension CommandAdapters {

    /// Reads the parameters shared by `export.run` and `export.queue.add` — format, rate, depth,
    /// dithering, scope, regions, folder, name template, range, path — and checks them against the project.
    /// `forQueue`: the element is rendered from a frozen copy, so `background: false` and `set_markers`
    /// (which would move the markers of the project in front) are refused. Nothing is launched here.
    static func exportRequest(from p: CommandParams, vm: EditViewModel, forQueue: Bool = false) throws -> ExportRequest {
        var settings = ExportSettings()
        try CommandAdapters.exportEncoding(p, into: &settings)
        let remember = try p.optionalBool("remember") ?? false
        settings.dithering = try p.optionalBool("dithering") ?? true
        if forQueue {
            // A queue element is always rendered from its frozen copy: "background" has no other value.
            if let background = try p.optionalBool("background"), !background {
                throw CommandError(code: .bad_params,
                                   message: "the queue always renders on a frozen copy: 'background: false' does not apply")
            }
            settings.renderInBackground = true
        } else {
            settings.renderInBackground = try p.optionalBool("background") ?? false
        }

        // The span scope. `scope` is the name the regions feature introduced; `range` is the
        // historical one. Both name the same thing.
        let scopeParam = try p.optionalString("scope")?.lowercased()
        let rangeParam = try p.optionalString("range")?.lowercased()
        if let a = scopeParam, let b = rangeParam, a != b {
            throw CommandError(code: .bad_params,
                               message: "'scope' and 'range' name the same thing and disagree")
        }
        let scope = scopeParam ?? rangeParam ?? "project"

        // The NAME TEMPLATE, in its canonical form (the aliases of the three languages are
        // rewritten, an unknown key is kept as typed). A template names a file the command
        // chooses the folder of: `path` already names the file, so the two are exclusive.
        let nameTemplate = try p.optionalString("name_template")
            .map { ExportNameTemplate.canonicalized($0) }
        if nameTemplate != nil, p.raw["path"] != nil {
            throw CommandError(code: .bad_params,
                               message: "'name_template' and 'path' both name the file: give one")
        }

        // The range: both bounds or neither. Giving only one would leave the other to be
        // guessed, and a command does not guess.
        let hasStart = p.raw["start"] != nil, hasEnd = p.raw["end"] != nil

        // REGIONS: a batch of renders, one per region, into a FOLDER. It has nothing to do with
        // a single span or a single file name, so those are refused rather than ignored.
        if scope == "regions" {
            if hasStart || hasEnd {
                throw CommandError(code: .bad_params,
                                   message: "'start'/'end' do not apply to the regions scope "
                                          + "(each region brings its own span)")
            }
            if p.raw["path"] != nil {
                throw CommandError(code: .bad_params,
                                   message: "the regions scope writes into a folder: use 'folder', "
                                          + "not 'path'")
            }
            settings.rangeMode = .regions
            // The files are named after the regions, nothing more — what the API has always
            // written. (The panel's own default also carries the project's name.)
            settings.regionsNameTemplate = nameTemplate ?? "{region}"
            if p.raw["regions"] != nil {
                let ids = try p.uuids("regions")
                let known = Set(vm.exportRegions.map(\.id))
                if let bad = ids.first(where: { !known.contains($0) }) {
                    throw CommandError(code: .not_found,
                                       message: "unknown region: \(bad.uuidString) "
                                              + "(see export.regions)")
                }
                settings.regionIDs = ids
            }
            if let raw = try p.optionalString("folder") {
                settings.folder = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath,
                                      isDirectory: true)
            } else {
                guard let folder = vm.projectFolder else {
                    throw CommandError(code: .invalid_state,
                                       message: "project not saved: give 'folder'")
                }
                settings.folder = folder
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: settings.folder.path, isDirectory: &isDir),
                  isDir.boolValue else {
                throw CommandError(code: .invalid_state,
                                   message: "folder not found: \(settings.folder.path)")
            }
            let targets = vm.exportRegionTargets(ids: settings.regionIDs,
                                                 template: settings.regionsNameTemplate,
                                                 settings: settings)
            guard !targets.isEmpty else {
                throw CommandError(code: .invalid_state,
                                   message: "no region selected (see export.regions / "
                                          + "export.set_regions)")
            }

            if let name = vm.exportRegionNameClash(targets) {
                throw CommandError(code: .invalid_state,
                                   message: "two regions would write the same file: \(name) (see `warnings` in export.regions)")
            }

            return ExportRequest(settings: settings, remember: remember, nameTemplate: nameTemplate,
                                 isRegions: true, targets: targets)
        }

        if hasStart != hasEnd {
            throw CommandError(code: .bad_params,
                               message: "'start' and 'end' come as a pair")
        }
        if hasStart {
            let start = try CommandAdapters.exportTime(p, "start", in: vm)
            let end = try CommandAdapters.exportTime(p, "end", in: vm)
            guard end > start else {
                throw CommandError(code: .bad_params, message: "'end' must be beyond 'start'")
            }
            settings.explicitRange = start...end
            // The panel moves the markers as soon as you type in its fields. Here it is an
            // explicit choice: we go through its own methods to inherit their guards
            // (minimum bounds, re-framing of the view).
            if try p.optionalBool("set_markers") ?? false {
                if forQueue {
                    throw CommandError(code: .bad_params,
                                       message: "'set_markers' does not apply to the queue (it would move "
                                              + "the markers of the project in front, not of the one frozen)")
                }
                vm.ensureExportInOutRange()
                vm.setExportOutPoint(end)
                vm.setExportInPoint(start)
            }
        } else {
            switch scope {
            case "project":
                settings.rangeMode = .wholeProject
                guard vm.projectContentEnd > 0 else {
                    throw CommandError(code: .invalid_state,
                                       message: "the project holds no object")
                }
            case "inout":
                settings.rangeMode = .inOut
                guard let r = vm.loopRegion, r.upperBound > r.lowerBound else {
                    throw CommandError(code: .invalid_state,
                                       message: "no IN/OUT range set — give 'start' and "
                                              + "'end' (with set_markers to place them)")
                }
            default:
                throw CommandError(code: .bad_params,
                                   message: "'range' expected: project, inout or regions")
            }
        }

        // Destination. `ExportSettings` assembles folder + name + extension: we take a full path
        // apart to stay on that single definition of the final file.
        if let raw = try p.optionalString("path") {
            let url = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
            settings.folder = url.deletingLastPathComponent()
            settings.name = url.deletingPathExtension().lastPathComponent
        } else {
            guard let folder = vm.projectFolder else {
                throw CommandError(code: .invalid_state,
                                   message: "project not saved: give 'path'")
            }
            settings.folder = folder
            settings.name = vm.projectName == L("project.untitled") ? L("export.defaultName") : vm.projectName
            if let nameTemplate {
                // Resolved by `runExport` at the moment it starts; the destination announced
                // below is read back from the job it made.
                settings.projectNameTemplate = nameTemplate
                settings.resolvesNameAtLaunch = true
            }
        }

        return ExportRequest(settings: settings, remember: remember, nameTemplate: nameTemplate,
                             isRegions: false, targets: [])
    }
}
