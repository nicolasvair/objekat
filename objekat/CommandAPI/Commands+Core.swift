import Foundation
import AVFoundation

// MARK: - First family of commands

/// Every command is a hand-written ADAPTER: a stable verb on the protocol side, wired onto the
/// view-model's existing methods. Swift offers no reflection over methods, so no automatic
/// exposure is possible — and just as well: a command name is a public contract that has to
/// survive internal refactors, which a 1:1 mirror would not.
///
/// RULE: an adapter NEVER holds business logic. If it has to set the selection in order to call
/// a method that works "on the current selection", it sets it and calls — it does not
/// reimplement what the method does.
extension CommandRegistry {

    func registerCoreCommands() {

        // MARK: app

        register("app.info",
                 summary: "App version, current project, state of the audio engine.") { _ in
            let context = CommandContext.shared
            let vm = context.viewModel
            let engine = context.engine
            let bundle = Bundle.main
            var info: [String: JSONValue] = [
                "name": .string(bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "objekat"),
                "version": .string(bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"),
                "build": .string(bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"),
                "api_socket": .stringOrNull(CommandServer.shared.socketPath),
                "has_document": .bool(vm != nil),
                "engine_ready": .bool(engine != nil),
                // false under `--no-recent`: that is how a harness checks, before opening its throwaway
                // projects, that the instance will not pollute "Recent Projects".
                "records_recent_projects": .bool(EditViewModel.recordsRecentProjects),
                // The interface language in force: the system's, or whatever `--language=` imposed.
                // The API's own answers stay in English whatever happens.
                "language": .string(Localization.current),
            ]
            // Tabs (INC1): present whenever a workspace is attached — a windowed launch always has
            // one (a single tab counts), a windowless one only once `Workspace()` has been built.
            if let workspace = context.workspace {
                info["tab_count"] = .int(workspace.tabs.count)
                info["active_tab"] = .string(workspace.activeTabID.uuidString)
            }
            if let vm {
                info["project_name"] = .string(vm.projectName)
                info["project_path"] = .stringOrNull(vm.projectURL?.path)
                info["dirty"] = .bool(vm.isDirty)
                info["object_count"] = .int(vm.laneEntries.count)
            }
            if let engine {
                info["playing"] = .bool(engine.isCurrentlyPlaying())
                // Read from AudioDeviceStatus (the SAME snapshot `audio.status` and the title
                // bar read), never the raw getters directly: under `--no-audio`, THOSE answer a
                // non-nil device name and a real rate although nothing is OPEN (@see
                // plan_titlebar_audio_device.md §1) — closed here by testing `isOpen()`.
                let snap = AudioDeviceStatus.shared.snapshot
                info["sample_rate"] = .number(snap.sampleRate)
                info["buffer_size"] = .int(snap.bufferSize)
                info["output_device"] = .stringOrNull(snap.name)
                info["audio_running"] = .bool(snap.running)
            }
            return .object(info)
        }

        // MARK: dialogues

        register("app.set_dialog_policy",
                 summary: """
                 Chooses what the app does when it has to ask a question or report \
                 something: 'ask' (the default) shows the modal to a HAND; a command never shows \
                 one, it answers invalid_state and says which parameter to pass. 'assume_yes' \
                 answers yes/continue, 'assume_no' answers no/cancel, for every question that \
                 follows.
                 """,
                 params: [ParamSpec("policy", "string",
                                    "ask | assume_yes | assume_no")]) { p in
            let session = try CommandContext.shared.requireSession()
            let raw = try p.string("policy")
            guard let policy = DialogPolicy(rawValue: raw) else {
                throw CommandError(code: .bad_params,
                                   message: "unknown policy: '\(raw)' "
                                          + "(expected ask, assume_yes or assume_no)")
            }
            session.viewModel.dialogPolicy = policy
            return .object(["policy": .string(policy.rawValue)])
        }

        register("app.dialogs",
                 summary: """
                 Returns the dialogues the policy settled without showing them — otherwise \
                 removing the modals would just replace a freeze with a silence.
                 """,
                 params: [ParamSpec("clear", "bool", required: false,
                                    "Empty the journal after reading it (default false).")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let entries = vm.dialogJournal.map { record in
                var entry: [String: JSONValue] = ["title": .string(record.title),
                                                  "info": .string(record.info),
                                                  "answer": .string(record.answer),
                                                  "at": .number(record.at.timeIntervalSince1970)]
                // A question a script is meant to recognise carries its kind and what it was about (@see MappingCutOutcome).
                if let kind = record.kind {
                    entry["kind"] = .string(kind)
                    entry["objects"] = .array(record.objects.map { .string($0) })
                    entry["mappings"] = .array(record.mappings.map { .string($0) })
                }
                return JSONValue.object(entry)
            }
            if try p.bool("clear", or: false) { vm.clearDialogJournal() }
            return .object(["dialogs": .array(entries),
                            "count": .int(entries.count),
                            "policy": .string(vm.dialogPolicy.rawValue)])
        }

        // MARK: project

        register("project.new",
                 summary: "Empties the current project and starts a fresh one (without confirmation).") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            // The variant WITHOUT a dialogue: `newProject()` would raise the "save first?" alert.
            // A caller who wants that guard asks `app.info` (the `dirty` field) first.
            // A DIRECT render reads the live Edit, which this would empty (and so does a render
            // on a copy still being cloned): refused, like a tab switch. @see ExportJob.pinsActiveDocument
            guard !vm.exportPinsActiveDocument else {
                throw CommandError(code: .invalid_state,
                                   message: "a direct export is running (or preparing), a recording, or a consolidated object render: "
                                          + "the project cannot be replaced until it ends")
            }
            vm.newProjectDiscardingChanges()
            return .object(["ok": .bool(true)])
        }

        register("project.open",
                 summary: "Opens a project manifest (`<name>.objekat`, or a legacy `<name>.json`). "
                        + "The contract is unchanged: "
                        + "by default this waits for the whole load (structure, plugins, stems) "
                        + "before answering, exactly as before the progress overlay existed. Pass "
                        + "`async: true` to get an immediate answer instead and follow the load "
                        + "with project.load_status / wait_idle — the only two commands (besides "
                        + "app.info and app.dialogs) that still answer while it runs; every other "
                        + "command answers invalid_state ('project loading'). A file already "
                        + "open in a tab is never opened twice: that tab is brought forward and "
                        + "reloaded from disk without confirmation ('already_open': true, "
                        + "'reloaded': true).",
                 params: [ParamSpec("path", "string", "Path to the project file."),
                          ParamSpec("async", "bool", required: false,
                                    "true = return immediately (default false: wait for completion)."),
                          ParamSpec("repair_plugin_ids", "bool", required: false,
                                    "true = give a fresh id to every plugin id carried by more than "
                                    + "one entry, at load (the project then opens modified). "
                                    + "false: the duplicates are left as they are and reported by "
                                    + "project.load_status. Required for a file that has some.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let path = try p.string("path")
            let pluginIDRepair: PluginIDRepairChoice = try p.bool("repair_plugin_ids", or: false) ? .repair : .keep
            guard FileManager.default.fileExists(atPath: path) else {
                throw CommandError(code: .not_found, message: "file not found: \(path)")
            }
            let url = URL(fileURLWithPath: path)
            try Self.requirePluginIDAnswer(p, url: url, in: vm)
            guard !vm.exportPinsActiveDocument else {
                throw CommandError(code: .invalid_state,
                                   message: "a direct export is running (or preparing), a recording, or a consolidated object render: "
                                          + "the project cannot be replaced until it ends")
            }
            // Tabs: this file may already be open in a tab. Never a second copy: the tab holding it
            // is brought forward, then RELOADED in place from disk below — reopening the active
            // tab's own file always did that, and since a reopen means "back to the last save"
            // (@see ReopenSameFile) another tab's file now does it too. No confirmation, as ever
            // for this command (`tab.open` is the door that asks for `discard`).
            var alreadyOpen: [String: JSONValue] = [:]
            if let workspace = CommandContext.shared.workspace,
               let existing = workspace.tabs.first(where: { tab in
                   guard let existingURL = workspace.url(for: tab),
                         let a = FolderIdentity.identifier(existingURL),
                         let b = FolderIdentity.identifier(url) else { return false }
                   return a.isEqual(b)
               }) {
                if existing.id != workspace.activeTabID {
                    if case .failure(let e) = await workspace.select(existing.id) {
                        throw e.commandError
                    }
                }
                alreadyOpen = ["already_open": .bool(true), "reloaded": .bool(true),
                               "tab": .string(existing.id.uuidString)]
            }
            if try p.bool("async", or: false) {
                // Set synchronously, BEFORE the task is even scheduled: `Task {}` only ENQUEUES,
                // it does not run inline, so a `project.load_status` sent right after this
                // handler returns could otherwise read `loading: false` for one round trip —
                // exactly the non-monotonic reading the plan's tests check against.
                vm.loadState = ProjectLoadState(phase: .teardown, fraction: 0,
                                                projectName: EditViewModel.projectDisplayName(for: url),
                                                startedAt: Date())
                Task { @MainActor in await vm.loadProjectAsync(from: url, pluginIDRepair: pluginIDRepair) }
                return .object(["path": .string(path), "status": .string("loading")]
                                   .merging(alreadyOpen) { a, _ in a })
            }
            // The run loop is confirmed alive here (this handler only runs once the command server
            // is serving, hence `app.run()` has been entered) — the breathing path is used even in
            // the default, awaited case, so a synchronous `project.open` also shows the overlay,
            // answers wait_idle correctly meanwhile, and the whole thing plays through
            // `beginBulkLoad`/`endBulkLoad` exactly once.
            guard await vm.loadProjectAsync(from: url, pluginIDRepair: pluginIDRepair) else {
                throw CommandError(code: .invalid_state, message: "could not read the project: \(path)"
                                          + (vm.lastProjectLoad?.errorMessage.map { " (\($0))" } ?? ""))
            }
            return .object(["path": .string(path), "name": .string(vm.projectName),
                            "object_count": .int(vm.laneEntries.count)]
                               .merging(alreadyOpen) { a, _ in a })
        }

        register("project.load_status",
                 summary: "Progress of a project load — the only command (besides app.info, "
                        + "wait_idle and app.dialogs) that still answers while one runs. "
                        + "'loading' false with no 'last_load' means nothing has been loaded (or "
                        + "attempted) yet this session.",
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            var payload: [String: JSONValue] = ["loading": .bool(vm.isLoadingProject)]
            if let s = vm.loadState {
                payload["phase"] = .string(s.phase.rawValue)
                payload["fraction"] = .number(s.fraction)
                payload["project_name"] = .string(s.projectName)
                payload["elapsed_ms"] = .int(Int(Date().timeIntervalSince(s.startedAt) * 1000))
                if s.phase == .plugins {
                    payload["plugin_index"] = .int(s.pluginIndex)
                    payload["plugin_total"] = .int(s.pluginTotal)
                    payload["current_plugin"] = .stringOrNull(s.currentPluginName)
                }
            }
            // The open project's file is of a newer format: project.save refuses it.
            payload["newer_format"] = vm.newerFormatVersion.map { .int($0) } ?? .null
            if let last = vm.lastProjectLoad {
                var lastPayload: [String: JSONValue] = [
                    "success": .bool(last.success),
                    "cancelled": .bool(last.cancelled),
                    "duration_ms": .int(last.durationMs),
                    "path": .stringOrNull(last.path),
                    "repaired_plugin_ids": .int(last.repairedPluginIDs),
                    "sends_heard_differently": .array(last.sendsHeardDifferently.map { .string($0) }),
                    // What the file held as it was READ, repaired or not.
                    "duplicate_plugin_id_count": .int(last.duplicatePluginIDs.count),
                    // The instructions a language model can follow to fix the file (the alert's
                    // "Copy report"); null for a sound file.
                    "plugin_id_report": last.duplicatePluginIDs.isEmpty ? .null
                        : .string(PluginIDReport.text(filePath: last.path ?? "",
                                                      details: last.duplicatePluginIDs)),
                    "duplicate_plugin_ids": .array(last.duplicatePluginIDs.map { d in
                        .object([
                            "id": .string(d.id.uuidString),
                            "sites": .array(d.sites.enumerated().map { i, s in
                                .object([
                                    "host_id": .string(s.hostID.uuidString),
                                    "host_kind": .string(s.hostKind.rawValue),
                                    "host_name": .string(s.hostName),
                                    "plugin_name": .string(s.pluginName),
                                    "fx_link": .stringOrNull(s.fxLinkName),
                                    "fx_link_id": .stringOrNull(s.fxLinkID?.uuidString),
                                    "json_path": .string(s.jsonPath),
                                    "keeps_id": .bool(i == 0),
                                ])
                            }),
                        ])
                    }),
                ]
                // FX link bins whose members disagree, as the file held them (never repaired by
                // the load; @see fxlink.repair_divergences).
                lastPayload["fx_link_divergence_count"] = .int(last.fxLinkDivergences.count)
                lastPayload["fx_link_divergences"] = .array(last.fxLinkDivergences.map(Self.fxLinkDivergenceJSON))
                lastPayload["fx_link_divergence_report"] = last.fxLinkDivergences.isEmpty ? .null
                    : .string(FXLinkDivergence.report(filePath: last.path ?? "", details: last.fxLinkDivergences))
                if let msg = last.errorMessage { lastPayload["error"] = .string(msg) }
                payload["last_load"] = .object(lastPayload)
            }
            return .object(payload)
        }

        register("project.cancel_load",
                 summary: "Requests that a load in flight stop at its next safe point (between two "
                        + "plugin compiles) and settle on an empty project. No effect if nothing is "
                        + "loading. Added for headless verification of the Annuler button "
                        + "(project_load_progress_plan) — flag if this was not wanted as API surface.",
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            guard vm.isLoadingProject else {
                throw CommandError(code: .invalid_state, message: "no project load in progress")
            }
            vm.requestCancelProjectLoad()
            return .object(["ok": .bool(true)])
        }

        register("project.save",
                 summary: "Saves into the active version. Fails if the project has never been saved.") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            guard let url = vm.projectURL else {
                // `save()` would fall back to `saveAs()` and therefore to an NSSavePanel: unusable
                // from a script. We hand back with an instruction the caller can act on.
                throw CommandError(code: .invalid_state,
                                   message: "project never saved — use project.save_as {path}")
            }
            guard vm.writeSession(to: url) else {
                throw CommandError(code: .invalid_state,
                                   message: "could not write: \(url.path)\(vm.saveFailure?.apiSuffix ?? "")")
            }
            // Where it was really written: the project follows its folder if it moved.
            return .object(["path": .string((vm.currentProjectURL ?? url).path)])
        }

        register("project.save_as",
                 summary: "Saves the project to a given path (creating samples/ and waveforms/).",
                 params: [ParamSpec("path", "string",
                                    "Path of the manifest, written AS GIVEN — `<name>.objekat` is what "
                                  + "the app names a session, but no extension is imposed.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let path = try p.string("path")
            let url = URL(fileURLWithPath: path)
            // Tabs (INC1): writing over a file another tab already has open would silently orphan
            // whatever that tab still holds in memory the next time IT saves.
            if CommandContext.shared.workspace?.isURLOpenElsewhere(url) == true {
                throw CommandError(code: .invalid_state,
                                   message: "already open in another tab: \(path)")
            }
            guard vm.writeSession(to: url, asNew: true) else {
                throw CommandError(code: .invalid_state,
                                   message: "could not write: \(url.path)\(vm.saveFailure?.apiSuffix ?? "")")
            }
            return .object(["path": .string(url.path), "name": .string(vm.projectName)])
        }

        register("project.save_copy",
                 summary: "\"Save a copy with audio files\" without the panel: writes a SELF-CONTAINED "
                        + "capsule into the given folder — the manifest (named after the folder, "
                        + "`<folder>.objekat`), "
                        + "the source files it plays in samples/sources/, and the consolidated "
                        + "objects it actually uses in samples/consolidate/ (wherever they were "
                        + "read from; orphan waves and old revisions are left out). Waits for the "
                        + "last write before answering. The current project is untouched: it stays "
                        + "the open one, with the same path and dirty flag.",
                 params: [ParamSpec("path", "string",
                                    "The capsule's FOLDER (created if absent). Must not be, lie "
                                  + "inside, or contain the current project's folder (bad_params).")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let path = try p.string("path")
            let dest = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            let report: SaveCopyReport = await withCheckedContinuation { cont in
                vm.performSaveCopy(to: dest) { cont.resume(returning: $0) }
            }
            // Copying a project onto itself would have each consolidated wave removed and then
            // copied from… itself: `performSaveCopy` refuses a destination overlapping a folder
            // the copy reads from — the same one, one inside it, or one containing it — by
            // file-system identity (case, symbolic links, /private seen through). The refusal is
            // the MENU's own, alert included: the API goes through it rather than beside it.
            if let problem = report.destinationProblem {
                throw CommandError(code: .bad_params, message: problem.apiMessage,
                                   details: .object(["source": .string(problem.source.path)]))
            }
            let payload: [String: JSONValue] = [
                "path": .string(dest.path),
                "manifest": .string(report.projectFile.path),
                "copied_files": .int(report.copiedFiles),
                "missing": .array(report.missing.map { .string($0) }),
            ]
            guard report.succeeded else {
                var details = payload
                details["errors"] = .array(report.errors.map { .string($0) })
                throw CommandError(code: .invalid_state,
                                   message: "the copy is incomplete: \(report.errors.count) write error(s)",
                                   details: .object(details))
            }
            return .object(payload)
        }

        register("project.get_state",
                 summary: "The current session, serialised (the same document as the project file).") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            // Reuses the persistence layer's serialisation: a single definition of the document,
            // so there is no way for the API and the project file to drift apart.
            let data = try vm.encodedSession()
            return try JSONValue.decode(line: data)
        }

        register("project.set_snap",
                 summary: "Turns the snap on or off. It is the PROJECT's setting: it is saved with "
                        + "the file and restored on opening, so a session built off the grid "
                        + "reopens off the grid (a fresh project starts with it on). Read it back "
                        + "through project.get_state, field 'snapEnabled'.",
                 params: [ParamSpec("enabled", "bool", "true = on the grid.")],
                 // Not undoable: no more than the interface's toggle is.
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            vm.snapEnabled = try p.bool("enabled")
            vm.isDirty = true
            return .object(["snap": .bool(vm.snapEnabled)])
        }

        register("project.set_time_lock",
                 summary: "Locks or frees time (the toolbar's padlock): locked, a move changes rows "
                        + "only (into / out of a group included) and keeps every start — the drag, a "
                        + "carried time selection, debug.move_drop; object.move with a 'start' is "
                        + "refused (invalid_state). Trims, fades, cuts, insert / delete time and paste "
                        + "are untouched. The PROJECT's setting like the snap: saved with the file "
                        + "(field 'timeLocked', written only when on), off in a fresh project.",
                 params: [ParamSpec("locked", "bool", "true = moves are vertical only.")],
                 // Not undoable: no more than the interface's toggle is (the snap's rule).
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            vm.timeLocked = try p.bool("locked")
            vm.isDirty = true
            return .object(["locked": .bool(vm.timeLocked)])
        }

        #if DEBUG
        register("debug.tempo_scrub",
                 summary: "DEBUG. The tempo's figure dragged with no mouse (`EditViewModel.scrubTempo`): one travel "
                        + "(points, upwards, since the press) per frame. One undo step for the whole gesture.",
                 params: [ParamSpec("travel", "array<number>", "The travel of each frame."),
                          ParamSpec("group", "uuid", required: false, "The figure of a group that has its own tempo."),
                          ParamSpec("shift", "bool", required: false, "⇧ held (tenths). Default false.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let fine = try p.bool("shift", or: false)
            let handle = vm.tempoHandle(try p.optionalUUID("group"))
            var scrub = TempoScrub(start: handle.read(), fine: fine)
            for case .number(let t) in try p.array("travel") { handle.scrub(&scrub, t, fine) }
            if scrub.moved { handle.end() }
            return .object(["tempo": .number(handle.read())])
        }
        #endif

        register("project.set_tempo",
                 summary: "Sets the project's tempo (BPM), exactly as the transport's BPM field does: "
                        + "clamped to [20, 300] and rounded as the field rounds it, UNDOABLE (one step, "
                        + "none when the value does not change). In 'bpm' grid mode (@see "
                        + "project.set_grid_mode) the positions are stretched by the ratio; in 'time' "
                        + "mode nothing moves in seconds, the notes included. "
                        + "Answers the tempo that was applied and the grid mode.",
                 params: [ParamSpec("bpm", "number", "The new tempo, in beats per minute.")],
                 // `applyTempo` lays its own undo point, before the write.
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let bpm = try p.double("bpm")
            guard bpm.isFinite, bpm > 0 else {
                throw CommandError(code: .bad_params, message: "bpm must be a positive number")
            }
            guard vm.tempoMap.constantBPM != nil else {
                throw CommandError(code: .invalid_state, message: "the tempo follows a curve: set its points with project.set_tempo_map")
            }
            let before = vm.tempo
            vm.applyTempo(bpm)
            CommandQuestion.noteLimit("bpm", asked: bpm, kept: vm.tempo, tolerance: 0.01)
            return .object(["tempo": .number(vm.tempo),
                            "previous": .number(before),
                            "changed": .bool(vm.tempo != before),
                            "grid_mode": .string(vm.gridMode.rawValue)])
        }

        register("project.set_time_signature",
                 summary: "Sets the project's time signature, that of its first marker. A bar lasts what the fraction says "
                        + "(6/8 = three crotchets, its beats quavers): the grid is redrawn, no object moves. Undoable. "
                        + "Answers the signature and the length of a bar and of a beat, in seconds.",
                 params: [ParamSpec("numerator", "integer", "1 to 64."), ParamSpec("denominator", "integer", "1, 2, 4, 8, 16 or 32.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let n = try p.int("numerator"), d = try p.int("denominator")
            guard (1...64).contains(n), [1, 2, 4, 8, 16, 32].contains(d) else {
                throw CommandError(code: .bad_params, message: "numerator: 1 to 64; denominator: 1, 2, 4, 8, 16 or 32")
            }
            vm.applyTimeSig(numerator: n, denominator: d)
            let beat = 60 / vm.tempo * 4 / Double(vm.timeSigDenominator)
            return .object(["numerator": .number(Double(vm.timeSigNumerator)), "denominator": .number(Double(vm.timeSigDenominator)),
                            "beat_seconds": .number(beat), "bar_seconds": .number(beat * Double(vm.timeSigNumerator)),
                            "grid": .array(vm.grid.steps(at: 0).map { .number($0) })])
        }

        register("project.tempo_map",
                 summary: "Where the beats of the project fall: `points` ({at, bpm}) and `signatures` ({at, numerator, denominator}), "
                        + "`at` in crotchets from the project's start; `varies`; and, for each instant of `times` (seconds), its "
                        + "crotchet, its tempo and its `bar:beat:tick`.",
                 params: [ParamSpec("times", "array<number>", required: false, "Instants to read, in seconds.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let times: [JSONValue] = p.raw["times"] == nil ? [] : try p.array("times")
            return .object(CommandAdapters.json(vm.tempoMap, reading: times.compactMap { if case .number(let t) = $0 { return t } else { return nil } }))
        }

        register("project.set_tempo_map",
                 summary: "Replaces the project's tempo points, its time signatures, or both. Between two points the tempo goes in a "
                        + "straight line in time; two points at one place = a jump. In 'bpm' grid mode everything keeps its musical "
                        + "place, in 'time' mode nothing moves and the notes are counted again; a signature moves nothing. "
                        + "Tempi are clamped to [20, 300]. One undo step, none when nothing changes. Answers like project.tempo_map.",
                 params: [ParamSpec("points", "array<object>", required: false, "[{at, bpm}], `at` in crotchets."),
                          ParamSpec("signatures", "array<object>", required: false, "[{at, numerator, denominator}]."),
                          ParamSpec("continuing", "bool", required: false, "The next value of the same gesture: no new undo step. Default false.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let map = try CommandAdapters.tempoMap(p, from: vm.tempoMap)
            vm.applyTempoMap(map, continuing: try p.bool("continuing", or: false))
            return .object(CommandAdapters.json(vm.tempoMap))
        }

        register("project.set_tempo_passage",
                 summary: "Gives a passage a tempo, a signature, or both; what held before resumes at its end (the menu's "
                        + "'Tempo of passage' and 'Time signature of passage'). One undo step. Answers like project.tempo_map, for the group if one is given.",
                 params: [ParamSpec("from", "number", "Its start, in crotchets."), ParamSpec("to", "number", "Its end, in crotchets."),
                          ParamSpec("bpm", "number", required: false, "Clamped to [20, 300]."),
                          ParamSpec("numerator", "int", required: false, "With 'denominator'."),
                          ParamSpec("denominator", "int", required: false, "With 'numerator'."),
                          ParamSpec("group", "uuid", required: false, "A group that has its own tempo, instead of the project.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let group = try p.optionalUUID("group")
            guard let map = vm.tempoFrame(carrying: group)?.map else {
                throw CommandError(code: .invalid_state, message: "the group has no tempo of its own: group.set_own_tempo first")
            }
            let from = try p.double("from"), to = try p.double("to")
            guard from >= 0, to > from else { throw CommandError(code: .bad_params, message: "'from' must be >= 0 and 'to' after it") }
            var sig: (numerator: Int, denominator: Int)?
            if let n = try p.optionalInt("numerator"), let d = try p.optionalInt("denominator") {
                guard let read = EditViewModel.timeSignature(from: "\(n)/\(d)") else {
                    throw CommandError(code: .bad_params, message: "not a time signature: \(n)/\(d)")
                }
                sig = read
            }
            vm.applyTempoMap(map.passage(from..<to, bpm: try p.optionalDouble("bpm").map { min(max($0, 20), 300) }, signature: sig), to: group)
            return .object(CommandAdapters.json(vm.tempoFrame(carrying: group)?.map ?? map))
        }

        register("project.set_grid_mode",
                 summary: "Sets the grid mode: 'time' (positions in seconds, a tempo change moves "
                        + "nothing) or 'bpm' (positions are musical, a tempo change stretches them). "
                        + "It is the PROJECT's setting, saved with the file (field 'gridMode' of "
                        + "project.get_state). Not undoable, no more than the interface's switch is.",
                 params: [ParamSpec("mode", "string", "'time' or 'bpm' (case-insensitive).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let text = try p.string("mode")
            guard let mode = GridMode.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(text) == .orderedSame })
            else {
                throw CommandError(code: .bad_params, message: "mode must be 'time' or 'bpm', got '\(text)'")
            }
            vm.gridMode = mode
            return .object(["grid_mode": .string(vm.gridMode.rawValue)])
        }

        register("project.missing_files",
                 summary: "The source files the project names and cannot find, each with its "
                        + "reason ('absent', or 'volumeOffline' when the /Volumes drive is not "
                        + "mounted) and the number of objects referencing it. The PATH is the unit "
                        + "of a repair: mending one mends all its objects. Reads what the last "
                        + "scan found — it does NOT touch the disk; use project.rescan_missing "
                        + "to look again.",
                 // A pure read: nothing moves, so nothing to undo.
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            let entries = vm.missingPathsSorted
            let files: [JSONValue] = entries.map { entry in
                .object(["path": .string(entry.path),
                         "reason": .string(entry.reason.rawValue),
                         "object_count": .int(entry.count)])
            }
            // Summed from the rows rather than read off `missingFileCount`: the same figure by
            // construction, one walk of the project instead of two, and no way for the total and
            // the detail to disagree in one answer.
            let objectCount = entries.reduce(0) { $0 + $1.count }
            return .object(["files": .array(files),
                            "path_count": .int(entries.count),
                            "object_count": .int(objectCount)])
        }

        register("project.rescan_missing",
                 summary: "Asks the disk again about every source file the project names, and "
                        + "returns the new totals (paths, and objects touched). This is the one "
                        + "command that reads the file system for this: it is what lets a script "
                        + "rename a wav and then watch the count change. Detail through "
                        + "project.missing_files.",
                 // It only rebuilds a derived reading of the disk: the document is untouched, so
                 // there is nothing to put back and nothing to mark dirty.
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            vm.rescanMissingFiles()
            return .object(["path_count": .int(vm.missingPaths.count),
                            "object_count": .int(vm.missingFileCount)])
        }

        register("files.check_changes",
                 summary: "Asks the disk whether any source file the project names has changed "
                        + "(size or modification time) since it was last seen, and reloads those "
                        + "that did — silently, once per path: the engine re-reads the file, every "
                        + "object on it is rebuilt with its window fitted to the new length, the "
                        + "waveform is redone. Outside the undo history, the project is not made "
                        + "dirty. Answers what it did; when the moment is not good (playback, a "
                        + "load, an export, a bake, a consolidated object open) it answers "
                        + "`deferred_by` and redoes the scan when that clears. FOR TESTS: the app "
                        + "runs this itself on opening, on returning to the foreground and on "
                        + "returning to a tab; counters in perf.waveforms (`file_change_*`).",
                 params: [ParamSpec("reason", "string", required: false,
                                    "`api` (default) or `foreground` — the latter goes through the "
                                  + "2 s anti-bounce like the real trigger.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let reason: FileChangeScanReason = try p.optionalString("reason") == "foreground" ? .foreground : .api
            let report = await vm.checkChangedFiles(reason: reason)
            return report.json
        }

        register("project.schema",
                 summary: "The session format's notice: what each field of a project manifest "
                        + "file stands for.") { _ in
            // The same text as the one written at the head of the files (the `_readme` key): one
            // source, so the API cannot describe a format the files no longer follow.
            .object(["version": .int(SessionSchema.formatVersion),
                     "note": .array(SessionSchema.note.map { .string($0) })])
        }

        // MARK: transport

        register("transport.play",
                 summary: "Starts playback at the playhead (or at `seconds` if given).",
                 params: [ParamSpec("seconds", "number", required: false,
                                    "Starting position; default = current playhead.")]) { p in
            // Through the SESSION, and not through the engine directly: `play()` is exactly what
            // the ▶ button does — pause forgotten, playhead reset. Driving the engine over the
            // session's head left the sound running and the screen frozen.
            let session = try CommandContext.shared.requireSession()
            if let seconds = try p.optionalDouble("seconds") {
                session.seek(to: seconds)
            }
            if let absent = AudioLockKeeper.shared.awaitedOutput {
                throw CommandError(code: .invalid_state,
                                   message: "the output card locked to the project is not there: '\(absent)' (`audio.lock`)")
            }
            session.play()
            return .object(["playing": .bool(true),
                            "position": .number(session.playheadPosition)])
        }

        register("transport.stop", summary: "Stops playback.") { _ in
            let session = try CommandContext.shared.requireSession()
            session.stop()
            return .object(["playing": .bool(false),
                            "position": .number(session.playheadPosition)])
        }

        register("transport.seek",
                 summary: "Moves the cursor and the playhead.",
                 params: [ParamSpec("seconds", "number", "Position, in seconds.")]) { p in
            let session = try CommandContext.shared.requireSession()
            let seconds = try p.double("seconds")
            // The session resets cursor AND playhead in one go. The detour through `seekRequest`
            // has no reason to exist any more: it was there to ask the view to do that work, and
            // the work is no longer the view's.
            session.seek(to: seconds)
            CommandQuestion.noteLimit("seconds", asked: seconds, kept: session.playheadPosition, tolerance: 0.01)
            return .object(["position": .number(session.playheadPosition)])
        }

        register("transport.state", summary: "Current playback state.") { _ in
            let session = try CommandContext.shared.requireSession()
            let vm = session.viewModel
            let engine = session.engine
            var state: [String: JSONValue] = [
                // `playing` comes from the session: it is the state the interface shows. The position,
                // on the other hand, is read from the engine — the only one that is up to date between
                // two playhead ticks.
                "playing": .bool(session.isPlaying),
                "position": .number(engine.currentPlaybackPosition()),
                // `playhead` is the DISPLAYED position — the one the session refreshes on every tick
                // and the timeline draws. It differs from `position` by at most one tick; it is the one
                // to read to know what the user sees.
                "playhead": .number(session.playheadPosition),
                // `displayed` is what the transport's time READOUT says: the playhead while playing
                // or paused, the cursor while stopped (@see ObjekatSession.displayedPosition). Stopped,
                // `playhead` can lag behind a click by a whole gesture — the red line is not drawn
                // then, and nothing moves it — which is exactly why the readout stopped reading it.
                "displayed": .number(session.displayedPosition),
                "paused_at": session.pausedAt.map { JSONValue.number($0) } ?? .null,
                "cursor": .number(vm.cursorPosition),
                "tempo": .number(vm.tempo),
                "loop_enabled": .bool(vm.loopModeEnabled),
            ]
            if let region = vm.loopRegion {
                state["loop_region"] = .array([.number(region.lowerBound), .number(region.upperBound)])
            }
            return .object(state)
        }

        // MARK: selection

        register("selection.all",
                 summary: "Selects everything (contextual: the current group's children if there is one).",
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            vm.selectAll()
            return CommandAdapters.selectionPayload(vm)
        }

        register("selection.clear", summary: "Empties the selection (objects and time selection).") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            vm.clearSelection()
            return CommandAdapters.selectionPayload(vm)
        }

        register("selection.set",
                 summary: "Replaces the selection with the given identifiers.",
                 params: [ParamSpec("ids", "array<uuid>", "Object identifiers.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let ids = try p.uuids("ids")
            for id in ids where vm.find(id: id) == nil {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            vm.selectIDs(Set(ids))
            return CommandAdapters.selectionPayload(vm)
        }

        register("selection.get", summary: "Current selection.") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            return CommandAdapters.selectionPayload(vm)
        }

        // MARK: object

        register("object.list",
                 summary: "Every object, flattened: id, type, lane, position, length, name, parent.") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            // `laneEntries` is the view-model's flattening cache: it already carries the display
            // lane, the absolute position, the depth and the parent.
            return .object(["objects": .array(vm.laneEntries.map {
                CommandAdapters.objectPayload($0, in: vm)
            })])
        }

        register("object.add",
                 summary: "Adds an audio clip from a file.",
                 params: [ParamSpec("path", "string", "Path to the audio file."),
                          ParamSpec("lane", "int", required: false, "Target display lane (default 0)."),
                          ParamSpec("start", "number", required: false, "Start, in seconds (default 0)."),
                          ParamSpec("duration", "number", required: false,
                                    "Length to lay down; default = the file's length."),
                          ParamSpec("group", "uuid", required: false,
                                    "Lay the clip INSIDE this group (any depth, folded or not) "
                                  + "instead of at the root. 'lane' then names the SUB-lane in the "
                                  + "group (the child's own `lane`, not a display row; default = a "
                                  + "new sub-lane after the last one) and 'start' is absolute, "
                                  + "unclamped — a child may start before 0."),
                          ParamSpec("name", "string", required: false,
                                    "The object's name (its label); default = the file's name. "
                                  + "Set before the clip is laid down, so it costs no second undo step "
                                  + "(a script that places a file and wants it named in ONE `batch` "
                                  + "cannot use the id of an earlier sub-command).")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let path = try p.string("path")
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: path) else {
                throw CommandError(code: .not_found, message: "file not found: \(path)")
            }
            let document = vm.projectLoadToken
            // A video is imported through `video.import` (a group: the picture and its sounds). An
            // audio-only MP4/MOV is just a sound and goes on.
            if EditViewModel.isVideoDropCandidate(url) {
                switch await VideoProbe.probe(url) {
                case .audioOnly: break
                default:
                    throw CommandError(code: .bad_params,
                                       message: "\(url.lastPathComponent) is a video: use video.import")
                }
            }
            let fileDuration = await CommandAdapters.audioDuration(url: url)
            guard document == vm.projectLoadToken else {
                throw CommandError(code: .invalid_state, message: "the project changed while the file was being read")
            }
            let duration = try p.double("duration", or: fileDuration)
            guard duration > 0 else {
                throw CommandError(code: .bad_params, message: "length is zero or negative")
            }
            let requestedStart = try p.double("start", or: 0)
            // INSIDE a group: the target is named by the group, not guessed from a display row
            // (a folded group has no rows of its own, and `placeClip` would put the clip at the
            // root). Same entry as a child dropped into a group: `addChild`.
            let groupID = try p.optionalUUID("group")
            var requestedLane = try p.int("lane", or: 0)
            if let groupID {
                guard let group = vm.find(id: groupID), case .group(let children, _) = group.kind else {
                    throw CommandError(code: .not_found, message: "unknown group: \(groupID.uuidString)")
                }
                if p.raw["lane"] == nil { requestedLane = (children.map(\.lane).max() ?? -1) + 1 }
            }
            let start = groupID == nil ? max(0, requestedStart) : requestedStart
            let lane = max(0, requestedLane)
            var object = SoundObject(
                id: UUID(),
                startTime: start,
                duration: duration,
                lane: lane,
                kind: .clip(filePath: path, sourceOffset: 0, fileDuration: fileDuration,
                            speedRatio: 1.0, isReversed: false)
            )
            // The file's size, recorded at the moment it is laid down: it is what settles two
            // homonyms the day this link breaks and a folder is swept for it (@see
            // EditViewModel+Relink, SoundObject.fileSize). Read here and at the timeline's drop,
            // the two doors an EXTERNAL file comes in by — the internal waves of a consolidated object
            // are relinked by their relative path and never go missing.
            object.fileSize = EditViewModel.fileSize(atPath: path)
            // The name goes onto the object BEFORE it is placed: one undo step, not two.
            if let name = try p.optionalString("name"), !name.isEmpty { object.label = name }
            // The same laying-down path as a drop from the Finder: `placeClip` decides whether the
            // target lane falls INSIDE an expanded group, and `resolveOverlaps` settles overlaps.
            // An instrument group takes no audio (E5): the bus answers `invalid_state` with the reason.
            let intoGroup = groupID ?? vm.placementGroupID(forDisplayLane: object.lane, snapshot: vm.laneEntries)
            if vm.refusesAdding([object], toGroup: intoGroup) {
                throw CommandError(code: .invalid_state, message: "refused by an instrument group",
                                   details: .object(["reason": .string(vm.takeGroupInstrumentRefusal()?.rawValue ?? "")]))
            }
            if intoGroup == nil, vm.refusesInfiniteRow([vm.baseLaneForDisplay(object.lane)]) {
                throw CommandRegistry.refusalError(vm.takeGroupInstrumentRefusal() ?? .infiniteRow)
            }
            let placed: SoundObject
            if let groupID {
                vm.addChild(object, toGroupID: groupID)
                placed = object
            } else {
                placed = vm.placeClip(object, snapshot: vm.laneEntries)
            }
            vm.resolveOverlaps(for: placed.id)
            return .object(["id": .string(placed.id.uuidString),
                            "lane": .int(placed.lane),
                            "start": .number(placed.startTime),
                            "duration": .number(placed.duration),
                            "parent": .stringOrNull(vm.parentGroup(for: placed.id)?.id.uuidString)])
        }

        register("object.remove",
                 summary: "Deletes the given objects (default: the current selection).",
                 params: [ParamSpec("ids", "array<uuid>", required: false, "Objects to delete.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            if p.raw["ids"] != nil {
                let ids = try CommandAdapters.existingIDs(try p.uuids("ids"), in: vm)
                vm.selectIDs(Set(ids))
            }
            let removed = vm.effectiveSelectedIDs.count
            guard removed > 0 else {
                throw CommandError(code: .invalid_state, message: "no object to delete")
            }
            if let why = vm.sessionRefusal(.delete, ids: vm.effectiveSelectedIDs) { throw CommandError(code: .invalid_state, message: why) }
            if vm.effectiveSelectedIDs.contains(where: { vm.holdsRecordingZone($0) }) {
                throw CommandError(code: .invalid_state, message: "a zone being recorded (or a group holding one) cannot be deleted")
            }
            vm.removeSelected()
            return .object(["removed": .int(removed)])
        }

        register("object.move",
                 summary: "Moves an object: a new lane and/or a new start. An INFINITE BUS has "
                        + "neither start nor end, so only its lane moves, and it moves by the "
                        + "band's own rule: an empty row takes it, an occupied one refuses it, even by another "
                        + "infinite bus (invalid_state) — the same answer the drag gives. Nor can anything else be "
                        + "set down on the row of an infinite bus. A ROOT object cannot start "
                        + "before 0 (clamped); a CHILD of a group can — the wall at 0 is the group's.",
                 params: [ParamSpec("id", "uuid", "Object to move."),
                          ParamSpec("lane", "int", required: false, "New lane."),
                          ParamSpec("start", "number", required: false, "New start, in seconds."),
                          ParamSpec("snap", "bool", required: false,
                                    "Apply snapping (default false: exact positioning).")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard let current = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            let lane = try p.optionalInt("lane")
            let start = try p.optionalDouble("start")
            guard lane != nil || start != nil else {
                throw CommandError(code: .bad_params, message: "'lane' or 'start' required")
            }
            let snap = try p.bool("snap", or: false)
            // Time locked: a new start is the one thing this command cannot give (@see timeLocked).
            if let start, vm.timeLocked, abs(start - current.startTime) > 1e-9 {
                throw CommandError(code: .invalid_state, message: "time is locked: only the lane can move")
            }
            if start != nil, let why = vm.sessionRefusal(.moveInTime, ids: [id]) {
                throw CommandError(code: .invalid_state, message: why)
            }
            // An infinite bus goes through ONE definition, the same the hand's drag reaches
            // (@see EditViewModel.moveInfiniteBus): a full-width band cannot simply be set down
            // on a row that already holds matter, and the API has no business creating the state
            // the interface refuses to.
            if current.isInfiniteBus, let lane {
                guard let landed = vm.moveInfiniteBus(id: id, toLane: lane) else {
                    if max(0, lane) == current.lane {
                        return .object(["id": .string(id.uuidString),
                                        "lane": .int(current.lane),
                                        "start": .number(current.startTime)])
                    }
                    throw CommandError(code: .invalid_state,
                                       message: "lane \(lane) is not free for an infinite bus")
                }
                return .object(["id": .string(id.uuidString),
                                "lane": .int(landed),
                                "start": .number(vm.find(id: id)?.startTime ?? current.startTime)])
            }
            if let lane, max(0, lane) != current.lane, vm.items.contains(where: { $0.id == id }),
               vm.refusesInfiniteRow([lane]) {
                throw CommandRegistry.refusalError(vm.takeGroupInstrumentRefusal() ?? .infiniteRow)
            }
            // The crossfade FOLLOWS, exactly as it does under the hand: the zone is the span the
            // two share, and moving one of them changes that span and nothing else. This command
            // still does not overwrite — that is the interface's policy, not the API's — so a
            // move that would have one swallow the other simply ends the crossfade.
            vm.withCrossfadeRefit(around: [id]) {
                if let lane { vm.updateLane(id: id, lane: max(0, lane)) }
                // Always go back through `updateStartTime`, even without a change of start: it is
                // what calls `syncPosition`, the only place where the lane reaches the engine.
                CommandAdapters.withSnapping(snap, vm) {
                    vm.updateStartTime(id: id, newStart: start ?? current.startTime)
                }
            }
            vm.isDirty = true
            guard let moved = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "object lost during the move")
            }
            return .object(["id": .string(id.uuidString),
                            "lane": .int(moved.lane),
                            "start": .number(moved.startTime)])
        }

        register("object.set_gain",
                 summary: "Sets the gain (dB) of the given objects, absolute or relative.",
                 params: [ParamSpec("db", "number", "Value, in dB (-96…40), kept to the tenth of a dB."),
                          ParamSpec("ids", "array<uuid>", required: false,
                                    "Target objects; default = current selection."),
                          ParamSpec("relative", "bool", required: false,
                                    "true = adds `db` to the current gain (default false).")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let db = Float(try p.double("db"))
            let relative = try p.bool("relative", or: false)
            let ids: [UUID]
            if p.raw["ids"] != nil {
                let requested = try p.uuids("ids")
                ids = try CommandAdapters.existingIDs(requested, in: vm)
                vm.selectIDs(Set(ids))
            } else {
                ids = Array(vm.selectedIDs)
            }
            guard !ids.isEmpty else {
                throw CommandError(code: .invalid_state, message: "no target object")
            }
            if relative {
                // `adjustVolumeDB` only exists in its "current selection" form: we set the selection
                // (done above) and call it, rather than copying out its logic for propagating to the
                // instances.
                vm.adjustVolumeDB(db)
            } else {
                vm.batchItemsMutation {
                    for id in ids { vm.updateVolume(id: id, volume: db) }
                    vm.isDirty = true
                }
                for id in ids { CommandQuestion.noteLimit("db", asked: Double(db), kept: vm.find(id: id).map { Double($0.volume) }, tolerance: 0.051) }
            }
            // Built in a loop (and not with `Dictionary(uniqueKeysWithValues:)`): a list of ids
            // holding a duplicate would crash the unique-keys initialiser.
            var gains: [String: JSONValue] = [:]
            for id in ids {
                if let object = vm.find(id: id) {
                    gains[id.uuidString] = .number(Double(object.volume))
                }
            }
            return .object(["count": .int(gains.count), "gains": .object(gains)])
        }

        register("object.duplicate",
                 summary: "Duplicates the given objects (default: the current selection, which may "
                        + "hold comments — alone, or together with objects, as ⌘D does). Answers "
                        + "`comment_ids` beside the objects.",
                 params: [ParamSpec("ids", "array<uuid>", required: false, "Objects to duplicate."),
                          CommandRegistry.copiedPluginsSpec],
                 undo: .bus) { p in
            try CommandRegistry.checkCopiedPlugins(p)
            let vm = try CommandContext.shared.requireViewModel()
            if p.raw["ids"] != nil {
                vm.selectIDs(Set(try CommandAdapters.existingIDs(try p.uuids("ids"), in: vm)))
            }
            guard !vm.selectedIDs.isEmpty || !vm.selectedCommentIDs.isEmpty || vm.timeSelection != nil else {
                throw CommandError(code: .invalid_state, message: "no object to duplicate")
            }
            vm.duplicateSelected()
            // `duplicateSelected` leaves the copies selected: that is the useful answer.
            return .object(["ids": .array(vm.selectedIDs.map { .string($0.uuidString) }),
                            "count": .int(vm.selectedIDs.count),
                            "comment_ids": .array(vm.selectedCommentIDs.map { .string($0.uuidString) })])
        }

        register("object.split_at_caret",
                 summary: "The Cut tool's Return (C + ⏎): cuts at the two edges of the time selection when there is "
                        + "one, else at the caret, the selected objects or failing that those of the caret's row. "
                        + "Refused when nothing there can be cut.",
                 params: [CommandRegistry.copiedPluginsSpec],
                 undo: .handled) { p in
            try CommandRegistry.checkCopiedPlugins(p)
            let vm = try CommandContext.shared.requireViewModel()
            guard vm.splitAtCaret() else {
                throw CommandError(code: .invalid_state, message: "no object to cut at the caret or at the edges of the time selection")
            }
            return .object(["selection": .array(vm.selectedIDs.map { .string($0.uuidString) })])
        }

        register("object.split_at",
                 summary: "Cuts the given objects at an instant.",
                 params: [ParamSpec("seconds", "number", "Instant to cut at."),
                          ParamSpec("ids", "array<uuid>", required: false,
                                    "Objects to cut; default = current selection."),
                          ParamSpec("keep", "string", required: false,
                                    "The side KEPT: 'left' or 'right'. Absent = a plain "
                                  + "division, both halves stay."),
                          ParamSpec("window_only", "bool", required: false,
                                    "true = the Cut TOOL's rule for a group: only its window is "
                                  + "cut, its children stay whole in each half (the right half "
                                  + "gets independent copies). Default false = the deep cut that "
                                  + "distributes the children, as before."),
                          CommandRegistry.mappingOnCutSpec, CommandRegistry.copiedPluginsSpec],
                 // `cut` already pushes its undo (and removes it if it cut nothing).
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let t = try p.double("seconds")
            let ids: [UUID]
            if p.raw["ids"] != nil {
                ids = try CommandAdapters.existingIDs(try p.uuids("ids"), in: vm)
            } else {
                ids = Array(vm.effectiveSelectedIDs)
            }
            guard !ids.isEmpty else {
                throw CommandError(code: .invalid_state, message: "no object to cut")
            }
            if let why = vm.sessionRefusal(.split, ids: ids) { throw CommandError(code: .invalid_state, message: why) }
            var keeping: CutKeepSide? = nil
            if p.raw["keep"] != nil {
                switch try p.string("keep") {
                case "left":  keeping = .left
                case "right": keeping = .right
                default:
                    throw CommandError(code: .bad_params, message: "'keep': 'left' or 'right' was expected")
                }
            }
            // `ids` in the answer keeps its long-standing meaning: the PIECES the cut produced —
            // not the selection, which the cut may or may not have touched (@see
            // EditViewModel+Cut, "a cut does not re-aim the selection"). `selection` is the new
            // field, for a caller that wants to verify the rule itself with no screen.
            let windowOnly = try p.bool("window_only", or: false)
            let onCut = try CommandRegistry.mappingOnCut(from: p)
            try CommandRegistry.checkCopiedPlugins(p)
            let pieces = vm.cut(ids: ids, atTime: t, keeping: keeping, windowOnly: windowOnly, mappingOnCut: onCut)
            var answer: [String: JSONValue] = ["ids": .array(pieces.map { .string($0.uuidString) }),
                                               "count": .int(pieces.count),
                                               "selection": .array(vm.selectedIDs.map { .string($0.uuidString) })]
            answer.merge(CommandRegistry.mappingCutJSON(vm)) { a, _ in a }
            return .object(answer)
        }

        register("object.explode",
                 summary: "Cuts a plain audio clip at several instants and gathers the pieces "
                        + "into a fresh group, one sub-lane per piece — ONE undo for the whole "
                        + "thing. Refuses a group, a MIDI clip, a missing file, a looping object, "
                        + "cuts that are not strictly increasing and inside the object, or a "
                        + "piece shorter than 5 ms.",
                 params: [ParamSpec("id", "uuid", "The clip to explode."),
                          ParamSpec("cuts", "array<number>",
                                    "Absolute instants to cut at, strictly increasing, each "
                                  + "strictly inside the object."),
                          ParamSpec("lanes", "array<int>",
                                    "cuts.count + 1 values: the sub-lane (0-based, relative to "
                                  + "the new group) each piece lands on."),
                          ParamSpec("names", "array<string>", required: false,
                                    "One name per SUB-LANE (size = the highest value in "
                                  + "'lanes' + 1) — a piece takes the name of the lane it lands "
                                  + "on."),
                          ParamSpec("group_name", "string", required: false,
                                    "The new group's own label; absent = the composed name."),
                          ParamSpec("group_lanes", "bool", required: false,
                                    "true = each sub-lane's pieces are gathered into a collapsed "
                                  + "group of their own (named by 'names'): the new group then holds "
                                  + "one block per sub-lane. Default false."),
                          ParamSpec("fade_ms", "number", required: false,
                                    "A crossfade of this length (ms) on each internal cut, capped "
                                  + "per cut at a third of the shorter neighbour: the pieces overlap "
                                  + "by that length around the cut and carry a linear fade-out / "
                                  + "fade-in, so the group sums to the original. Default 0 = bare "
                                  + "edges. Ignored for a reversed clip.")],
                 // `explode` pushes its own undo (and pops it on a failed split).
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let cutsRaw = try p.array("cuts")
            let cuts = try cutsRaw.map { v -> Double in
                guard let d = v.doubleValue else {
                    throw CommandError(code: .bad_params, message: "'cuts': a list of numbers was expected")
                }
                return d
            }
            let lanesRaw = try p.array("lanes")
            let lanes = try lanesRaw.map { v -> Int in
                guard let i = v.intValue else {
                    throw CommandError(code: .bad_params, message: "'lanes': a list of ints was expected")
                }
                return i
            }
            var names: [String]? = nil
            if p.raw["names"] != nil {
                names = try p.array("names").map { v -> String in
                    guard let s = v.stringValue else {
                        throw CommandError(code: .bad_params, message: "'names': a list of strings was expected")
                    }
                    return s
                }
            }
            let groupName = try p.optionalString("group_name")
            let groupLanes = try p.optionalBool("group_lanes") ?? false
            var fadeMs = 0.0
            if p.raw["fade_ms"] != nil {
                guard let v = p.raw["fade_ms"]?.doubleValue, v.isFinite, v >= 0 else {
                    throw CommandError(code: .bad_params, message: "'fade_ms': a number >= 0 was expected")
                }
                fadeMs = v
            }
            do {
                let result = try vm.explode(id: id, cuts: cuts, lanes: lanes,
                                            names: names, groupName: groupName,
                                            groupLanes: groupLanes, fadeMs: fadeMs)
                return .object([
                    "group": .string(result.groupID.uuidString),
                    "lane_groups": .array(result.laneGroupIDs.map { .string($0.uuidString) }),
                    "pieces": .array(result.pieces.map { piece in
                        .object(["id": .string(piece.id.uuidString),
                                "start": .number(piece.start),
                                "duration": .number(piece.duration),
                                "child_lane": .int(piece.childLane),
                                "fade_in_ms": .number(piece.fadeInMs),
                                "fade_out_ms": .number(piece.fadeOutMs),
                                "fade_applied_ms": .number(max(piece.fadeInMs, piece.fadeOutMs))])
                    })
                ])
            } catch let e as EditViewModel.ExplodeError {
                switch e {
                case .notFound:
                    throw CommandError(code: .not_found, message: "unknown object")
                case .notAClip:
                    throw CommandError(code: .bad_params, message: "'id' must be a plain audio clip (not a group or a MIDI clip)")
                case .missing:
                    throw CommandError(code: .invalid_state, message: "the object's file is missing")
                case .looping:
                    throw CommandError(code: .invalid_state, message: "a looping object cannot be exploded")
                case .badCuts:
                    throw CommandError(code: .bad_params, message: "'cuts' must be strictly increasing and strictly inside the object")
                case .badLanes:
                    throw CommandError(code: .bad_params, message: "'lanes' (and 'names', if given) must match the number of pieces/sub-lanes")
                case .pieceTooShort:
                    throw CommandError(code: .bad_params, message: "a resulting piece would be shorter than 5 ms")
                }
            }
        }

        register("object.ripple_cut",
                 summary: "Cuts an object at an instant, throws the unwanted half away AND closes "
                        + "the gap it leaves: the ⌥ of the cut by dragging. Acts on the given "
                        + "object's lane only, bounded by the container — inside a group, only "
                        + "objects of that group slide, and only on that lane.",
                 params: [ParamSpec("id", "uuid", "The object grabbed; its half gives the hole its length."),
                          ParamSpec("seconds", "number", "Instant to cut at."),
                          ParamSpec("keep", "string", required: false,
                                    "The side KEPT: 'left' (default) or 'right'."),
                          CommandRegistry.mappingOnCutSpec],
                 // `rippleCut` pushes its undo, and drops it if it changed nothing.
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard vm.find(id: id) != nil else {
                throw CommandError(code: .not_found, message: "unknown object")
            }
            let t = try p.double("seconds")
            let side = try p.string("keep", or: "left")
            let keep: CutKeepSide
            switch side {
            case "left":  keep = .left
            case "right": keep = .right
            default:
                throw CommandError(code: .bad_params, message: "'keep': 'left' or 'right' was expected")
            }
            guard let range = vm.rippleCutRange(grabbedID: id, atTime: t, keeping: keep) else {
                throw CommandError(code: .invalid_state, message: "the cut leaves no half to remove")
            }
            let before = vm.laneEntries.count
            let onCut = try CommandRegistry.mappingOnCut(from: p)
            vm.rippleCut(ids: [id], grabbedID: id, atTime: t, keeping: keep, mappingOnCut: onCut)
            var answer: [String: JSONValue] = ["objects_before": .int(before),
                                               "objects_after": .int(vm.laneEntries.count),
                                               "removed_from": .number(range.lo),
                                               "removed_to": .number(range.hi)]
            answer.merge(CommandRegistry.mappingCutJSON(vm)) { a, _ in a }
            return .object(answer)
        }

        register("object.ripple_delete",
                 summary: "Deletes the given objects (default: the selection) AND closes the time "
                        + "they took: the ⌥⌫ with no time selection. Acts on the lanes of those "
                        + "objects only, bounded by the container — inside a group, only objects of "
                        + "that group slide, and only on those lanes.",
                 params: [ParamSpec("ids", "array<uuid>", required: false, "Objects to ripple away."),
                          CommandRegistry.mappingOnCutSpec],
                 // `rippleDeleteSelectedObjects` pushes its undo, and drops it if it changed nothing.
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            if p.raw["ids"] != nil {
                let ids = try CommandAdapters.existingIDs(try p.uuids("ids"), in: vm)
                vm.selectIDs(Set(ids))
            }
            guard !vm.effectiveSelectedIDs.isEmpty else {
                throw CommandError(code: .invalid_state, message: "no object selected")
            }
            // The VISIBLE ones decide the scope, exactly as the gesture does (@see
            // `rippleVisibleIDs`): an object inside a folded group is refused rather than
            // rippled against the whole session.
            let targets = vm.rippleVisibleIDs(vm.effectiveSelectedIDs)
            guard !targets.isEmpty else {
                throw CommandError(code: .invalid_state,
                                   message: "no selected object is on screen: a ripple acts in the "
                                          + "scope it can see, so unfold the group first")
            }
            let container = vm.rippleContainerID(forObjects: targets)
            let before = vm.laneEntries.count
            let onCut = try CommandRegistry.mappingOnCut(from: p)
            guard vm.rippleDeleteSelectedObjects(mappingOnCut: onCut) else {
                throw CommandError(code: .invalid_state, message: "the ripple would change nothing")
            }
            var answer: [String: JSONValue] = ["objects_before": .int(before),
                                               "objects_after": .int(vm.laneEntries.count),
                                               "container": container.map { .string($0.uuidString) } ?? .null]
            answer.merge(CommandRegistry.mappingCutJSON(vm)) { a, _ in a }
            return .object(answer)
        }

        // MARK: edit

        register("edit.undo", summary: "Undoes the last gesture, through the door of ⌘Z. An open consolidated object stays open; "
                                     + "the step that opened it closes it. While its closing is being rendered: stops that.", undo: .handled) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            // The recording counts on the stack not moving under it (@see EditViewModel+Recording).
            guard !vm.isRecording else {
                throw CommandError(code: .invalid_state, message: "a recording is under way: nothing is undone until it ends")
            }
            vm.settleIdleUndoPoints()
            guard vm.canUndo else {
                throw CommandError(code: .invalid_state, message: "nothing to undo")
            }
            vm.performUndoShortcut(redo: false)
            return .object(["can_undo": .bool(vm.canUndo), "can_redo": .bool(vm.canRedo)])
        }

        register("edit.redo", summary: "Redoes the undone gesture, through the door of ⇧⌘Z.", undo: .handled) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            // The recording counts on the stack not moving under it (@see EditViewModel+Recording).
            guard !vm.isRecording else {
                throw CommandError(code: .invalid_state, message: "a recording is under way: nothing is undone until it ends")
            }
            vm.settleIdleUndoPoints()
            guard vm.canRedo else {
                throw CommandError(code: .invalid_state, message: "nothing to redo")
            }
            vm.performUndoShortcut(redo: true)
            return .object(["can_undo": .bool(vm.canUndo), "can_redo": .bool(vm.canRedo)])
        }

        // The three edit shortcuts, through the SAME door the keyboard and the Edit menu use
        // (@see EditViewModel+EditMenu): which surface takes the key depends on what is selected, and
        // the answer names the branch that was taken, so a script can assert that ⌘V on a caret in a
        // band lands on the band and not on the objects.
        for (name, verb) in [("edit.copy", "⌘C"), ("edit.cut", "⌘X"), ("edit.paste", "⌘V")] {
            register(name,
                     summary: "\(verb), as the keyboard does it: the surface that holds the keyboard "
                            + "(send cards, plugin chain, automation band, piano roll notes, time selection, "
                            + "objects) takes it. Answers `branch`: sends | plugins | automation | "
                            + "automation_caret | midi_notes | time_selection | objects | none.",
                     undo: .handled) { _ in
                let vm = try CommandContext.shared.requireViewModel()
                let branch: EditViewModel.EditShortcutBranch
                switch name {
                case "edit.copy": branch = vm.performCopyShortcut()
                case "edit.cut":  branch = vm.performCutShortcut()
                default:          branch = vm.performPasteShortcut()
                }
                // The caret goes to the end of the notes pasted (`seekRequest`): the window's `.onChange`
                // drains it, and a headless session has no window.
                if branch == .midiNotes { try CommandContext.shared.requireSession().applyPendingSeekRequest() }
                let camel: [EditViewModel.EditShortcutBranch: String] = [
                    .automationCaret: "automation_caret", .midiNotes: "midi_notes",
                    .timeSelection: "time_selection"]
                return .object(["branch": .string(camel[branch] ?? branch.rawValue)])
            }
        }

        // ⌫ on a selection of OBJECTS and/or COMMENTS, through the decision the key handler takes
        // (@see EditViewModel.performDeleteKeyOnAnnotations): what the active tool makes of it (the
        // Volume, Pan and Send tools RESET instead of deleting), ⌥ for the ripple, and a MIXED
        // selection going in one undo step. Without it a script could not tell what ⌫ does to a
        // selection holding both kinds.
        register("selection.delete",
                 summary: "⌫ (⌥⌫ with `option`) on the selection, as the keyboard does it: objects and "
                        + "comments together in ONE undo step; under the Volume / Pan / Send tool the "
                        + "tool's reset on the objects and nothing deleted; with `option` the objects "
                        + "are rippled away and the selected comments go with them. Answers the "
                        + "object and comment counts before and after.",
                 params: [ParamSpec("option", "bool", required: false,
                                    "⌥⌫: ripple the objects (default false).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard !vm.selectedIDs.isEmpty || !vm.selectedAnnotations.isEmpty else {
                throw CommandError(code: .invalid_state, message: "nothing selected")
            }
            let objectsBefore = vm.laneEntries.count
            let commentsBefore = vm.allComments.count
            vm.performDeleteKeyOnAnnotations(option: try p.bool("option", or: false))
            return .object(["objects_before": .int(objectsBefore),
                            "objects_after": .int(vm.laneEntries.count),
                            "comments_before": .int(commentsBefore),
                            "comments_after": .int(vm.allComments.count)])
        }
    }
}

// MARK: - Helpers shared by the adapters

@MainActor
enum CommandAdapters {

    static func selectionPayload(_ vm: EditViewModel) -> JSONValue {
        var payload: [String: JSONValue] = [
            "ids": .array(vm.selectedIDs.map { .string($0.uuidString) }),
            // The COMMENTS selected beside the objects (a rubber band, ⌘A and a ⇧-click take both; a
            // comment never enters `ids`): they live in the annotation slot (@see `marker.selection`).
            "comment_ids": .array(vm.selectedCommentIDs.map { .string($0.uuidString) }),
            // `effectiveSelectedIDs` leaves out objects one of whose ancestors is already selected:
            // that set is what multi-object operations really work on.
            "effective_ids": .array(vm.effectiveSelectedIDs.map { .string($0.uuidString) }),
            "count": .int(vm.selectedIDs.count),
            // How many times a click has asked for the inspector to come forward without the selection
            // changing (a click on an object under a time selection that already selected it).
            "inspector_requests": .int(vm.inspectorRequests),
            // The object the inspector shows on its own while nothing is selected (a click on the time
            // half of its block), null otherwise; and the ids the inspector is about — the selection, or
            // that object: the one door (@see EditViewModel.inspectorTargetIDs).
            "inspected_id": .stringOrNull(vm.inspectedObjectID?.uuidString),
            "inspector_ids": .array(vm.inspectorTargetIDs.map { .string($0.uuidString) }),
        ]
        // The insertion caret: the display row a plain click laid it on, and its instant. Reported
        // beside the range because it is the state the bare ↑ / ↓ move when nothing is selected.
        if let cl = vm.caretLane {
            payload["caret"] = .object(["lane": .int(cl), "time": .number(vm.cursorPosition)])
        }
        // The piano roll's side of the selection: the notes selected (ids, any clip) and the clip whose
        // open piano roll holds the keyboard — where ⌘V pastes notes (@see EditViewModel+MIDINotes).
        payload["selected_note_ids"] = .array(vm.selectedMidiNoteIDs.map { $0.uuidString }.sorted().map { .string($0) })
        payload["focused_midi_clip"] = vm.focusedPianoRollClipID.map { .string($0.uuidString) } ?? .null
        if let ts = vm.timeSelection {
            payload["time_selection"] = .object([
                "start": .number(ts.timeRange.lowerBound),
                "end": .number(ts.timeRange.upperBound),
                "lanes": .array(ts.lanes.sorted().map { .int($0) }),
            ])
        }
        return .object(payload)
    }

    /// The view-model is passed in rather than fetched from `CommandContext`: the missing-file
    /// state lives on it, and an adapter that reached for the global context would hide a
    /// dependency the two call sites already have to hand.
    static func objectPayload(_ entry: LaneEntry, in vm: EditViewModel) -> JSONValue {
        let item = entry.item
        var payload: [String: JSONValue] = [
            "id": .string(item.id.uuidString),
            "kind": .string(kindName(item)),
            "name": .string(vm.displayName(of: item)),   // a recording zone nobody named: its input's name
            "lane": .int(item.lane),
            "display_lane": .int(entry.displayLane),
            "expanded_span": .int(item.expandedSpan),
            "automation_open": .bool(item.automationOpen),
            // The content unfolded in the timeline: a group's children, a MIDI clip's piano roll.
            "content_open": .bool(item.pianoRollOpen || (item.isGroup && vm.isGroupExpanded(item.id))),
            "depth": .int(entry.depth),
            "start": .number(entry.absStart),
            "duration": .number(item.duration),
            "volume_db": .number(Double(item.volume)),
            "pan": .number(Double(item.pan)),
            "muted": .bool(item.isMuted),
            "parent": .stringOrNull(entry.parentID?.uuidString),
        ]
        if let defID = item.consolidateID {
            payload["definition"] = .string(defID.uuidString)
            // Q2: the content moved or shrank so that no material is left under this instance's
            // window — it keeps its place and length and plays silence (the orange "outside the
            // content" badge).
            payload["outside_content"] = .bool(item.isOutsideConsolidateContent)
        }
        if let stemID = item.stemID { payload["stem"] = .string(stemID.uuidString) }
        // The object's own colour: the free one ("#RRGGBB") and/or the old pastel's index; both
        // null = the stem's colour (@see `object.set_color`).
        payload["color_hex"] = .stringOrNull(item.colorHex.map(ObjectColorChoice.format))
        payload["color_index"] = item.colorIndex.map(JSONValue.int) ?? .null
        if case .clip(let filePath, _, _, _, _) = item.kind { payload["file"] = .string(filePath) }
        // Whether this object's source file was found at the last scan. A dictionary lookup, no
        // disk: building this payload for every object of the project must not cost one stat per
        // object (@see EditViewModel+MissingFiles). Always present, `false`/`null` for anything
        // that names no file — a script should not have to know which kinds can be missing.
        let reason = vm.missingReason(for: item)
        payload["missing"] = .bool(reason != nil)
        payload["missing_reason"] = .stringOrNull(reason?.rawValue)
        return .object(payload)
    }

    static func kindName(_ item: SoundObject) -> String {
        switch item.kind {
        case .clip:     return "clip"
        case .group:    return "group"
        case .aux:      return "aux"
        case .midiClip: return "midi"
        }
    }

    /// Checks that each identifier really names a live object, and returns the list unchanged.
    /// Without that filter, a made-up UUID would pass in silence and the command would report
    /// success while having done nothing.
    static func existingIDs(_ ids: [UUID], in vm: EditViewModel) throws -> [UUID] {
        for id in ids where vm.find(id: id) == nil {
            throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
        }
        return ids
    }

    /// Runs `body` with snapping forced to `enabled`, then puts the previous state back.
    /// `cmdKeyHeld` feeds into `effectiveSnapEnabled` (it inverts it): neutralise it too, otherwise
    /// a command issued while ⌘ is held down would give the opposite result.
    static func withSnapping(_ enabled: Bool, _ vm: EditViewModel, _ body: () -> Void) {
        let savedSnap = vm.snapEnabled
        let savedCmd = vm.cmdKeyHeld
        vm.snapEnabled = enabled
        vm.cmdKeyHeld = false
        defer { vm.snapEnabled = savedSnap; vm.cmdKeyHeld = savedCmd }
        body()
    }

    /// Length of an audio file. The same fallback to 5 s as a drop from the Finder when reading
    /// fails — the object is laid down and stays resizable, rather than rejecting the import.
    static func audioDuration(url: URL) async -> Double {
        let asset = AVURLAsset(url: url)
        do {
            let seconds = CMTimeGetSeconds(try await asset.load(.duration))
            return (seconds.isNaN || seconds <= 0) ? 5.0 : seconds
        } catch {
            return 5.0
        }
    }
}
