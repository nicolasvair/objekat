import Foundation

/// The `script.*` family — the same door a menu click uses (`ExtensionRegistry`), open to a
/// script or a headless test. Without it, the whole third-party-script mechanism — including an
/// 'object'-context entry's `OBJEKAT_OBJECT_IDS` — could only be exercised by a real click in a
/// real menu, which `--headless` has none of (@see plan_separateur_voix.md, T2.5).
extension CommandRegistry {

    func registerExtensionCommands() {

        // « Scripts » became « extensions » (2026-12-11): the old names keep answering, hidden.
        for old in ["list", "run", "panel.open", "panel.get", "panel.wait", "panel.update", "panel.input", "panel.close",
                    "panel.list", "canvas.open", "canvas.get", "canvas.wait", "canvas.update", "canvas.close", "canvas.input",
                    "canvas.list", "canvas.set_image", "canvas.set_layer", "canvas.set_audio"] {
            registerAlias("script." + old, for: "extension." + old)
        }

        register("extension.list",
                 summary: "Lists the installed third-party scripts (manifests read at launch, "
                        + "or since the last 'Reload the scripts').") { _ in
            let plugins = ExtensionRegistry.shared.plugins
            return .object(["scripts": .array(plugins.map { plugin in
                .object([
                    "name": .string(plugin.folder.lastPathComponent),
                    "display_name": .string(plugin.displayName),
                    "available": .bool(plugin.isAvailable),
                    "unavailable_reason": .stringOrNull(plugin.unavailableReason),
                    "entries": .array(plugin.entries.map { entry in
                        .object(["title": .string(entry.title),
                                "context": .string(plugin.effectiveContext(for: entry))])
                    }),
                    "tool": plugin.manifest.tool.map { .object(["title": .string($0.title), "key": .stringOrNull($0.key)]) } ?? .null,
                    "panel": plugin.manifest.panel.map { .object(["title": .string($0.title)]) } ?? .null,
                    "tuner": .bool(plugin.manifest.tuner == true),
                    "tunings": .array(plugin.tunings.map { t in
                        .object(["id": .string(t.id), "name": .string(t.name.shown(in: Localization.current)),
                                 "degrees": .array(t.degrees.map { .object(["ratio": .string($0.ratio), "cents": .number($0.deviation * 100)]) })])
                    }),
                    "intervals": .array(plugin.intervals.map {
                        .object(["ratio": .string($0.ratio), "name": .string($0.name.shown(in: Localization.current)), "semitones": .number($0.semitones)])
                    }),
                    "image_effect": plugin.manifest.image_effect.map { .object(["language": .string($0.language)]) } ?? .null,
                ])
            })])
        }

        register("extension.run",
                 summary: "Launches an installed script exactly as a menu click would — the "
                        + "script runs as a SEPARATE PROCESS and this command does not wait for "
                        + "it (@see job.wait for that pattern elsewhere; a script has none of "
                        + "its own). A non-zero exit is reported through 'app.dialogs', not by "
                        + "this call, which only reports a FAILURE TO START.",
                 params: [ParamSpec("script", "string",
                                    "The script's folder name, as 'extension.list' names it."),
                          ParamSpec("entry", "string", required: false,
                                    "The menu entry's title; absent = the first entry."),
                          ParamSpec("ids", "array<uuid>", required: false,
                                    "Object ids handed to the script as OBJEKAT_OBJECT_IDS "
                                  + "(an 'object'-context entry only).")],
                 undo: .none) { p in
            let name = try p.string("script")
            guard let plugin = ExtensionRegistry.shared.plugin(named: name) else {
                throw CommandError(code: .not_found, message: "unknown script '\(name)'")
            }
            let entryTitle = try p.optionalString("entry")
            guard let entry = ExtensionRegistry.shared.entry(named: entryTitle, in: plugin) else {
                throw CommandError(code: .not_found, message: "unknown entry '\(entryTitle ?? "")'")
            }
            let ids: [UUID] = p.raw["ids"] != nil ? try p.uuids("ids") : []
            if let error = ExtensionRegistry.shared.run(plugin, entry: entry, objectIDs: ids) {
                throw CommandError(code: .invalid_state, message: error)
            }
            return .object(["started": .bool(true)])
        }

        registerExtensionPartCommands()
    }

    // MARK: - What stays: a tool, a panel, data in the project (@see EditViewModel+ExtensionParts)

    private func registerExtensionPartCommands() {

        register("extension.reload",
                 summary: "Reads the manifests again, as the menu's entry does. The open panels start again.") { _ in
            ExtensionRegistry.shared.reload()
            return .object(["count": .int(ExtensionRegistry.shared.plugins.count)])
        }

        register("extension.project",
                 summary: "What the extensions have on the project on screen. `tools`: the bar's buttons, {script, title, name, key "
                        + "(the one it has, or null), key_reason (why it has not the one it asks for), reason (null = usable: else "
                        + "greyed, and why), running}. `panels`: the permanent panels open, {script, title, name, state: running | "
                        + "stopped | absent, reason, panel_id (null until its process has declared it)}. `absent`: the folders the "
                        + "project uses and that are not installed. `stored`: what the project's file keeps, by folder.") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            return .object([
                "tools": .array(vm.extensionTools.map { t in
                    .object(["script": .string(t.folder), "title": .string(t.title), "name": .string(t.name),
                             "key": .stringOrNull(t.letter.map { String($0) }), "key_reason": .stringOrNull(t.keyReason),
                             "reason": .stringOrNull(t.reason), "running": .bool(vm.runningExtensionJob(t.folder, .tool) != nil)])
                }),
                "panels": .array(vm.extensionPanelSlots.sorted { $0.key < $1.key }.map { folder, s in
                    .object(["script": .string(folder), "title": .string(s.title), "name": .string(s.name),
                             "state": .string(s.state.rawValue), "reason": .string(s.reason),
                             "panel_id": .stringOrNull(vm.scriptPanels.panels[s.id]?.state == .open ? s.id.uuidString : nil)])
                }),
                "absent": .array(vm.absentExtensions.map { .string($0) }),
                "stored": vm.extensionsForDocument() ?? .object([:]),
            ])
        }

        register("extension.tool.click",
                 summary: "A click on the timeline with the tool in hand (`tool.set` extension:<folder>, or its key): its program is "
                        + "launched, this command does not wait for it. Refused while the previous click is still being worked on.",
                 params: [ParamSpec("id", "uuid", required: false,
                                    "The object clicked, handed over with the whole selection when it is part of it; absent = the void."),
                          ParamSpec("time", "number", required: false, "The time clicked, seconds (default 0)."),
                          ParamSpec("lane", "int", required: false, "The lane clicked (default 0).")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard case .toolExtension = vm.activeTool else {
                throw CommandError(code: .invalid_state, message: "the tool in hand is not an extension's")
            }
            let id = try p.optionalUUID("id")
            if let id, vm.find(id: id) == nil { throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)") }
            if let refusal = vm.clickExtensionTool(clicked: id, time: try p.double("time", or: 0), lane: try p.int("lane", or: 0)) {
                throw CommandError(code: .invalid_state, message: refusal)
            }
            return .object(["started": .bool(true)])
        }

        register("extension.panel.show",
                 summary: "Opens or closes the PERMANENT panel of an extension, as the menu's tick and the window's cross do. The "
                        + "project keeps it, and is marked modified; outside the undo. Showing one that stopped: close it first.",
                 params: [ParamSpec("script", "string", "The extension's folder name."),
                          ParamSpec("shown", "bool", required: false, "true (default) = open.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let folder = try p.string("script"), shown = try p.bool("shown", or: true)
            guard ExtensionRegistry.shared.plugin(named: folder)?.manifest.panel != nil || vm.isExtensionPanelOpen(folder) else {
                throw CommandError(code: .not_found, message: "no extension '\(folder)' with a panel")
            }
            vm.showExtensionPanel(folder, shown)
            return .object(["shown": .bool(vm.isExtensionPanelOpen(folder))])
        }

        register("extension.tune",
                 summary: "Tunes the reference, as « Tune… » does: launches the extension that knows how (`tuner` in `extension.list`) on that "
                        + "clip, which opens its panel. Not waited for. `invalid_state` when the clip is not the reference, no "
                        + "extension tunes, or one is already at it.",
                 params: [ParamSpec("id", "uuid", "A clip that is the reference.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id"), clip = try CommandAdapters.requireMIDI(id, in: vm), registry = ExtensionRegistry.shared
            guard clip.tuningRole == .reference, clip.mpe, !vm.isInsideConsolidated(id) else {
                throw CommandError(code: .invalid_state, message: "the clip is not the reference: midi.set_tuning_role")
            }
            guard registry.tuner != nil, !registry.isTuning else {
                throw CommandError(code: .invalid_state, message: registry.isTuning ? "a tuning is under way" : "no extension tunes")
            }
            if let error = registry.tune(clip: id) { throw CommandError(code: .invalid_state, message: error) }
            return .object(["started": .bool(true)])
        }

        register("extension.tuning.set",
                 summary: "The true heights the piano roll draws in the MPE clips, as its selector does: a tuning an extension brings "
                        + "(`extension.list`) and its reference note, for the whole project. Without `tuning`: none. One undo step. "
                        + "Changes no sound. Answers `tuning` and `root` (null = none).",
                 params: [ParamSpec("script", "string", required: false, "The extension's folder name."),
                          ParamSpec("tuning", "string", required: false, "The id of one of its tunings."),
                          ParamSpec("root", "int", required: false, "The reference note, 0 = C … 11 = B (default 0).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let root = try p.int("root", or: 0)
            guard (0...11).contains(root) else { throw CommandError(code: .bad_params, message: "root: 0 to 11") }
            if let id = try p.optionalString("tuning") {
                let folder = try p.string("script")
                guard vm.tunings.contains(where: { $0.folder == folder && $0.tuning.id == id }) else {
                    throw CommandError(code: .not_found, message: "no tuning '\(id)' in '\(folder)'")
                }
                vm.setTuning((folder, id), root: root)
            } else {
                vm.setTuning(nil, root: 0)
            }
            let now = vm.tuningGrid
            return .object(["tuning": .stringOrNull(now?.tuning.id), "root": now.map { .int($0.root) } ?? .null])
        }

        register("midi.pitch_grid",
                 summary: "The pitch grid of the MPE clips in the piano roll, as its selector and its snap button set it, for the "
                        + "project: what is drawn, and what a bend set by hand holds to. Changes no sound; outside the undo. A "
                        + "parameter left out stays as it is. Answers the mode in force, `snap` and `just` (null = none); 'intervals' needs a tuning "
                        + "(`extension.tuning.set`), 'reference' a clip that is one (`midi.set_tuning_role`).",
                 params: [ParamSpec("mode", "string", required: false, "semitones | intervals | reference | frequencies"),
                          ParamSpec("snap", "bool", required: false, "false = the hand is free."),
                          ParamSpec("just", "string", required: false, "The true interval drawn above and below the note selected: the "
                                    + "ratio of one an extension brings (`intervals` of `extension.list`), or 'none'.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let mode = try p.optionalString("mode").map { text in
                guard let mode = PitchGridMode(rawValue: text) else {
                    throw CommandError(code: .bad_params, message: "mode: semitones, intervals, reference or frequencies")
                }
                guard mode != .intervals || vm.tuningGrid != nil else {
                    throw CommandError(code: .invalid_state, message: "no tuning is chosen: extension.tuning.set")
                }
                guard mode != .reference || vm.hasReference else {
                    throw CommandError(code: .invalid_state, message: "no clip is the reference: midi.set_tuning_role")
                }
                return mode
            }
            let just = try p.optionalString("just")
            guard just == nil || just == "none" || vm.justIntervals.contains(where: { $0.ratio == just }) else {
                throw CommandError(code: .not_found, message: "no extension brings the interval '\(just ?? "")'")
            }
            vm.setPitchGrid(mode, snap: try p.bool("snap", or: vm.pitchSnapEnabled))
            if let just { vm.setJustInterval(just == "none" ? nil : just) }
            return .object(["mode": .string(vm.pitchGridMode.rawValue), "snap": .bool(vm.pitchSnapEnabled),
                            "just": .stringOrNull(vm.justInterval?.ratio)])
        }

        register("extension.data.get",
                 summary: "What the calling extension keeps in the project: `data`, and `data_rev`, which moves at every change "
                        + "(its own, its other half's, an undo).",
                 params: [ParamSpec("token", "string", "OBJEKAT_EXTENSION_TOKEN: a tool's click and a permanent panel have one.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let folder = try vm.extensionJob(token: try p.string("token")).folder
            return .object(["data": .object(vm.extensionDataObject(folder)), "data_rev": .int(vm.extensionDataRevs[folder] ?? 0)])
        }

        register("extension.data.set",
                 summary: "Keeps values in the project for the calling extension, and for it alone: saved, undone and redone with the "
                        + "rest, kept when the extension is not installed. Inside a `batch` with the edits they go with, one undo step "
                        + "takes all of it back. At most 1 MB, 32 levels deep.",
                 params: [ParamSpec("token", "string", "OBJEKAT_EXTENSION_TOKEN."),
                          ParamSpec("values", "object", "Key → value; null removes the key; the other keys stay.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let job = try vm.extensionJob(token: try p.string("token"))
            guard let values = p.raw["values"]?.objectValue else {
                throw CommandError(code: .bad_params, message: "'values': an object is expected")
            }
            try vm.setExtensionData(values, by: job)
            return .object(["data_rev": .int(vm.extensionDataRevs[job.folder] ?? 0)])
        }
    }
}
