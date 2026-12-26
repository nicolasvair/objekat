import Foundation

// MARK: - Export queue

/// The export queue's door (@see EditViewModel+ExportQueue for what it is and why). A queue element is an
/// export whose project was FROZEN when it was added: the commands below add them, watch them, steer them.
///
/// `export.queue.add` takes the parameters of `export.run` (the parsing is the same code), with two
/// refusals that follow from the design: `background: false` (an element is always rendered from its
/// frozen copy) and `set_markers` (the markers of the project in front are not those of the project that
/// was frozen). It answers once the freeze is taken — not once the file exists: `export.queue.wait` is how
/// the end is awaited. It deliberately does NOT go through `JobRegistry`: a job there counts for
/// `wait_idle`, which would then wait for a PAUSED queue, that will not move by itself.
///
/// Like `export.run`, it reads no preference of the interface: the defaults are the API's (MP3, 44.1 kHz).
extension CommandRegistry {

    func registerExportQueueCommands() {

        register("export.queue.add",
                 summary: "Freezes the project AS IT IS NOW and adds an export of it to the queue. The queue "
                        + "renders its elements one after the other from their frozen copies, whatever "
                        + "became of the project since (edited, closed, another tab in front). Takes the "
                        + "parameters of `export.run`, except `background` (an element is always rendered "
                        + "on its frozen copy: `false` is refused) and `set_markers` (refused). Answers "
                        + "when the freeze is taken: `item_id`, `position` (0 = next), `project`, `files` "
                        + "(every file it will write), `renamed` ([{from, to}]: a file aimed at the same "
                        + "name as another element's, or as a render in progress, takes ' (2)', ' (3)'…; "
                        + "never refused for that), `snapshot_ms`. A file that already exists "
                        + "needs `overwrite: true`; without it, "
                        + "nothing is added. Refused while a DIRECT export is running. A regions scope is "
                        + "ONE element with one file per region. Await the end with `export.queue.wait`.",
                 params: [ParamSpec("overwrite", "bool", required: false,
                                    "Required (true) when the file already exists; without it nothing is written."),
                          ParamSpec("allow_missing", "bool", required: false, "As `export.run`."),
                          ParamSpec("path", "string", required: false,
                                    "Destination file. Default: <project folder>/<project name>."),
                          ParamSpec("format", "string", required: false, "mp3 (default), wav or flac."),
                          ParamSpec("sample_rate", "number", required: false, "As `export.run`."),
                          ParamSpec("bit_depth", "int", required: false, "As `export.run`."),
                          ParamSpec("dithering", "bool", required: false, "As `export.run`."),
                          ParamSpec("range", "string", required: false, "project (default), inout or regions."),
                          ParamSpec("scope", "string", required: false, "An alias of `range`."),
                          ParamSpec("regions", "uuid[]", required: false, "regions scope only, as `export.run`."),
                          ParamSpec("folder", "string", required: false, "regions scope only, as `export.run`."),
                          ParamSpec("name_template", "string", required: false, "As `export.run`."),
                          ParamSpec("start", "number|string", required: false, "As `export.run`."),
                          ParamSpec("end", "number|string", required: false, "As `export.run`."),
                          ParamSpec("background", "bool", required: false,
                                    "Only `true` is accepted (and is the default): the queue always renders "
                                    + "on a frozen copy."),
                          ParamSpec("remember", "bool", required: false, "As `export.run`.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            _ = try CommandContext.shared.requireEngine()
            let request = try CommandAdapters.exportRequest(from: p, vm: vm, forQueue: true)
            switch await vm.addToExportQueue(request.settings, persistingPreferences: request.remember) {
            case .failure(let refusal):
                throw CommandAdapters.exportQueueError(refusal)
            case .success(let added):
                var answer: [String: JSONValue] = [
                    "item_id": .string(added.itemID.uuidString),
                    "position": .int(added.position),
                    "project": .string(added.project),
                    "files": .array(added.files.map { .string($0.path) }),
                    "renamed": .array(added.renamed.map { .object(["from": .string($0.from), "to": .string($0.to)]) }),
                    "snapshot_ms": .number(added.snapshotMs),
                ]
                if let t = request.nameTemplate {
                    answer["name_template"] = .string(t)
                    let unknown = ExportNameTemplate.unknownKeys(t)
                    if !unknown.isEmpty { answer["unknown_keys"] = .array(unknown.map { .string($0) }) }
                }
                return .object(answer)
            }
        }

        register("export.queue.list",
                 summary: "The export queue: `paused`, `active` (an element running, or waiting with nothing "
                        + "holding it), `current` (the running element's id), `snapshot_count` (frozen "
                        + "copies the engine holds: 0 when nothing waits or runs), `summary` (the failures "
                        + "told when the queue last emptied, or null) and `items` in order: `id`, "
                        + "`project`, `state` (pending|running|done|failed|cancelled), `message` (the "
                        + "failure), `warnings`, `progress` (0…1), `files` ([{path, state}]), `renamed`, "
                        + "`batch` (a regions element: total, done, failed, cancelled) and the dates "
                        + "`added_at`, `started_at`, `ended_at` (ISO 8601, null until they happen). "
                        + "Read-only.") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            let engine = try CommandContext.shared.requireEngine()
            return CommandAdapters.exportQueuePayload(vm, engine: engine)
        }

        register("export.queue.remove",
                 summary: "Takes a WAITING or FINISHED element out of the queue (its frozen copy is released). "
                        + "A running element is refused (`invalid_state`): cancel it with "
                        + "`export.queue.cancel_current`.",
                 params: [ParamSpec("id", "uuid", required: true, "The element's `item_id`.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            switch vm.removeExportQueueItem(id) {
            case .removed: return .object(["removed": .bool(true)])
            case .notFound: throw CommandError(code: .not_found, message: "no such queue element: \(id.uuidString)")
            case .running:
                throw CommandError(code: .invalid_state,
                                   message: "the element is running: cancel it (export.queue.cancel_current)")
            }
        }

        register("export.queue.clear",
                 summary: "Empties the queue. The running element carries on unless `cancel_current: true`, "
                        + "in which case it is cancelled and leaves the list when its render ends "
                        + "(wait with `export.queue.wait`). Every frozen copy of a waiting element is released.",
                 params: [ParamSpec("cancel_current", "bool", required: false,
                                    "Also cancel the running element (default false).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let cancel = try p.optionalBool("cancel_current") ?? false
            let before = vm.exportQueue.items.count
            let running = vm.exportQueue.hasRunning
            vm.clearExportQueue(cancelCurrent: cancel)
            return .object(["cleared": .int(before - (running ? vm.exportQueue.items.count : 0)),
                            "cancelling": .bool(running && cancel)])
        }

        register("export.queue.cancel_current",
                 summary: "Cancels the running element: it ends `cancelled` (a regions element loses its "
                        + "remaining regions, those already written stay) and the queue goes on with the "
                        + "next one. Its working file is removed. `invalid_state` when nothing runs. "
                        + "`export.cancel` does the same.",
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            guard vm.cancelExportQueueCurrent() else {
                throw CommandError(code: .invalid_state, message: "no queue element is running")
            }
            return .object(["cancelled": .bool(true)])
        }

        register("export.queue.move",
                 summary: "Moves a WAITING element to a place among the waiting ones (0 = next). A running "
                        + "or finished element cannot be moved (`invalid_state`); a place out of bounds "
                        + "is `bad_params`.",
                 params: [ParamSpec("id", "uuid", required: true, "The element's `item_id`."),
                          ParamSpec("to", "int", required: true, "0-based place among the waiting elements.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let to = try p.int("to")
            guard let item = vm.exportQueue.item(id) else {
                throw CommandError(code: .not_found, message: "no such queue element: \(id.uuidString)")
            }
            guard item.state == .pending else {
                throw CommandError(code: .invalid_state, message: "only a waiting element can be moved")
            }
            let waiting = vm.exportQueue.pending.count
            guard to >= 0, to < waiting else {
                throw CommandError(code: .bad_params, message: "'to' must be 0 … \(waiting - 1)")
            }
            _ = vm.moveExportQueueItem(id, toPendingIndex: to)
            return .object(["position": .int(vm.exportQueue.position(of: id) ?? to)])
        }

        register("export.queue.pause",
                 summary: "Stops the queue from starting the next element (the one running carries on). A "
                        + "paused queue with elements waiting is NOT active: `wait_idle` returns, and "
                        + "`export.run` is allowed again (the queue waits for it).",
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            vm.pauseExportQueue()
            return .object(["paused": .bool(true)])
        }

        register("export.queue.resume",
                 summary: "Lets the queue start its waiting elements again.",
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            vm.resumeExportQueue()
            return .object(["paused": .bool(false)])
        }

        register("export.queue.wait",
                 summary: "Waits until the element `id` has ended (done, failed or cancelled), or — with no "
                        + "`id` — until nothing is left to render (no element running or waiting; a "
                        + "PAUSED queue with elements waiting therefore times out). It watches the "
                        + "queue's own state and is not a `job`: `wait_idle` does not wait for it while "
                        + "it is paused. Answers `export.queue.list` plus `waited_ms`; `timeout` "
                        + "(with the same list in `details`) when the budget runs out.",
                 params: [ParamSpec("id", "uuid", required: false, "The element to wait for."),
                          ParamSpec("timeout_ms", "int", required: false, "Budget (default 60000).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let engine = try CommandContext.shared.requireEngine()
            let id = try p.optionalUUID("id")
            let budgetMs = max(0, try p.int("timeout_ms", or: 60_000))
            if let id, vm.exportQueue.item(id) == nil {
                throw CommandError(code: .not_found, message: "no such queue element: \(id.uuidString)")
            }
            let started = Date()
            @MainActor func finished() -> Bool {
                if let id { return vm.exportQueue.item(id)?.state.isFinished ?? true }
                return !vm.exportQueue.hasUnfinished
            }
            while !finished() {
                if Date().timeIntervalSince(started) * 1000 >= Double(budgetMs) {
                    throw CommandError(code: .timeout, message: "the queue is still working after \(budgetMs) ms",
                                       details: CommandAdapters.exportQueuePayload(vm, engine: engine))
                }
                try? await Task.compatSleep(.milliseconds(50))
            }
            guard case .object(var answer) = CommandAdapters.exportQueuePayload(vm, engine: engine) else { return .null }
            answer["waited_ms"] = .int(Int(Date().timeIntervalSince(started) * 1000))
            return .object(answer)
        }
    }
}

extension CommandAdapters {

    /// A refusal to add, in the API's words (English: a machine contract) and codes.
    static func exportQueueError(_ refusal: ExportQueueRefusal) -> CommandError {
        switch refusal {
        case .noEngine:
            return CommandError(code: .invalid_state, message: "audio engine not initialised")
        case .directRunning:
            return CommandError(code: .invalid_state,
                                message: "a direct export is running: it reads the live project, which cannot be frozen "
                                       + "meanwhile — add it once that export has ended")
        case .busy:
            return CommandError(code: .invalid_state, message: "a project is loading or a tab is switching")
        case .emptyRange(let inOut):
            return CommandError(code: .invalid_state,
                                message: inOut ? "no IN/OUT range set" : "the project holds no object")
        case .noObjects:
            return CommandError(code: .invalid_state, message: "the project holds no object")
        case .folder(let name):
            return CommandError(code: .invalid_state, message: "folder missing or not writable: \(name)")
        case .noRegions:
            return CommandError(code: .invalid_state, message: "no region to export")
        case .overwriteDeclined:
            return CommandError(code: .engine_error,
                                message: "not added: the overwrite was declined — see `app.dialogs`")
        case .missingDeclined:
            return CommandError(code: .invalid_state,
                                message: "not added: sounds of the range cannot be found — see `app.dialogs`")
        case .freezeFailed:
            return CommandError(code: .engine_error, message: "the engine could not freeze the project (see the log)")
        case .video:
            return CommandError(code: .bad_params,
                                message: "an mp4 export cannot be queued: it composes the live project's picture "
                                       + "(run it with export.run)")
        }
    }

    private static func isoDate(_ d: Date?) -> JSONValue {
        guard let d else { return .null }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return .string(f.string(from: d))
    }

    private static func stateName(_ s: ExportQueue<ExportQueuePayload>.State) -> String {
        switch s {
        case .pending: return "pending"
        case .running: return "running"
        case .done: return "done"
        case .failed: return "failed"
        case .cancelled: return "cancelled"
        }
    }

    /// The whole queue, as `export.queue.list` and `export.queue.wait` show it.
    static func exportQueuePayload(_ vm: EditViewModel, engine: OBJEngineCore) -> JSONValue {
        let q = vm.exportQueue
        let items: [JSONValue] = q.items.map { item in
            var message: String? = item.failureMessage
            if message == nil, item.state == .cancelled { message = L("export.error.cancelledShort") }
            var progress = 0.0
            var files: [JSONValue] = item.plannedFiles.map { url in
                .object(["path": .string(url.path), "state": .string(stateName(item.state))])
            }
            var batch: JSONValue = .null
            if item.payload.batchTargets != nil {
                var done = 0, failed = 0, cancelled = 0
                var states: [ExportQueue<ExportQueuePayload>.State] = Array(repeating: item.state, count: item.plannedFiles.count)
                if item.state == .running, let b = vm.exportBatch, b.queueItemID == item.id {
                    states = b.outcomes.map { o in
                        switch o {
                        case .pending: return .pending
                        case .running: return .running
                        case .done: return .done
                        case .failed(let m): return .failed(m)
                        case .cancelled: return .cancelled
                        }
                    }
                    progress = b.overallProgress(currentRegion: vm.exportJob?.progress ?? 0)
                } else if !item.regionOutcomes.isEmpty {
                    states = item.regionOutcomes.map(\.state)
                } else if item.state == .pending {
                    states = Array(repeating: .pending, count: item.plannedFiles.count)
                }
                for st in states {
                    switch st {
                    case .done: done += 1
                    case .failed: failed += 1
                    case .cancelled: cancelled += 1
                    default: break
                    }
                }
                files = zip(item.plannedFiles, states).map { url, st in
                    var o: [String: JSONValue] = ["path": .string(url.path), "state": .string(stateName(st))]
                    if case .failed(let m) = st { o["error"] = .string(m) }
                    return .object(o)
                }
                batch = .object(["total": .int(item.plannedFiles.count), "done": .int(done),
                                 "failed": .int(failed), "cancelled": .int(cancelled)])
            } else if item.state == .running, vm.exportJob?.queueItemID == item.id {
                progress = vm.exportJob?.progress ?? 0
            }
            if item.state == .done { progress = 1 }
            return .object([
                "id": .string(item.id.uuidString),
                "project": .string(item.projectName),
                "label": .string(item.label),
                "state": .string(stateName(item.state)),
                "message": .stringOrNull(message),
                "warnings": .array(item.warnings.map { .string($0) }),
                "progress": .number(progress),
                "files": .array(files),
                "renamed": .array(item.renamed.map { .object(["from": .string($0.from), "to": .string($0.to)]) }),
                "batch": batch,
                "added_at": isoDate(item.addedAt),
                "started_at": isoDate(item.startedAt),
                "ended_at": isoDate(item.endedAt),
            ])
        }
        return .object([
            "paused": .bool(q.paused),
            "active": .bool(q.isActive),
            "current": .stringOrNull(q.running?.id.uuidString),
            "snapshot_count": .int(engine.exportSnapshotCount()),
            "summary": .stringOrNull(vm.exportQueueSummary),
            "items": .array(items),
        ])
    }
}
