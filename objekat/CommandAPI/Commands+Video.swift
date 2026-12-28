import Foundation
import QuartzCore

// MARK: - Video (plan-video §8 V1)

/// `video.import` — the scriptable twin of dropping an MP4/MOV on the timeline. The rules (what is
/// taken, what each audio track becomes on disk, the group it lays down) are those of
/// `EditViewModel.importVideo`, the very function the drop calls.
extension CommandRegistry {

    func registerVideoCommands() {

        register("video.import",
                 summary: "Imports an MP4 or MOV video as a GROUP: the picture object (no sound of its own) "
                        + "plus one audio clip per audio track of the file (an alternate or disabled track "
                        + "comes in MUTED). A file with no sound lands as the picture alone. The original "
                        + "is referenced, never copied; the audio is extracted into samples/video/ of the "
                        + "project (which must have been saved). Anything else than MP4/MOV, or a picture "
                        + "codec that cannot be decoded, is refused by name and leaves nothing behind. One undo.",
                 params: [ParamSpec("path", "string", "Path of the video file."),
                          ParamSpec("lane", "int", required: false, "Target display lane (default 0)."),
                          ParamSpec("start", "number", required: false, "Start, in seconds (default 0).")],
                 // The method pushes its OWN undo point, once, when the model is finally touched: the
                 // extraction runs before it and must leave no empty point behind when it fails.
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let path = try p.string("path")
            guard FileManager.default.fileExists(atPath: path) else {
                throw CommandError(code: .not_found, message: "file not found: \(path)")
            }
            let lane = max(0, try p.int("lane", or: 0))
            let start = max(0, try p.double("start", or: 0))
            do {
                let r = try await vm.importVideo(url: URL(fileURLWithPath: path), baseLane: lane, start: start)
                let tracks: [JSONValue] = r.tracks.map { t in
                    .object(["track": .int(t.number), "codec": .string(t.codec), "written": .string(t.written),
                             "file": .string(t.fileName), "muted": .bool(t.muted),
                             "duration": .number(t.duration),
                             "fallback_reason": .stringOrNull(t.fallbackReason)])
                }
                return .object(["id": .string(r.rootID.uuidString),
                                "picture_id": .string(r.pictureID.uuidString),
                                "audio_ids": .array(r.audioIDs.map { .string($0.uuidString) }),
                                "group": .bool(r.hasGroup),
                                "duration": .number(r.duration),
                                "width": .int(r.pixelWidth), "height": .int(r.pixelHeight),
                                "video_codec": .string(r.videoCodec),
                                "audio_tracks": .array(tracks),
                                "parent": .stringOrNull(vm.parentGroup(for: r.rootID)?.id.uuidString)])
            } catch let e as VideoImportError {
                let code: CommandError.Code
                switch e {
                case .cancelled, .projectChanged, .needsSave, .instrumentGroup, .infiniteRow: code = .invalid_state
                case .refused, .audioOnly: code = .bad_params
                case .extractionFailed: code = .engine_error
                }
                // The hand's alert would be the wrong place to say it: a script gets the answer.
                throw CommandError(code: code, message: e.message,
                                   details: .object(["reason": .string(e.code)]))
            }
        }

        // MARK: V1 — the picture: probe, layers, still, clock

        register("video.probe",
                 summary: "Reads a video file WITHOUT importing it: container, picture size and codec, "
                        + "frame rate, durations, audio tracks. A file OBJEKAT would refuse answers "
                        + "'refused' with the reason (the one video.import gives); an audio file answers "
                        + "'audio_only'.",
                 params: [ParamSpec("path", "string", "Path of the file.")]) { p in
            let path = try p.string("path")
            guard FileManager.default.fileExists(atPath: path) else {
                throw CommandError(code: .not_found, message: "file not found: \(path)")
            }
            switch await VideoProbe.probe(URL(fileURLWithPath: path)) {
            case .audioOnly:
                return .object(["kind": .string("audio_only")])
            case .refused(let why):
                let (code, detail): (String, String)
                switch why {
                case .unsupportedContainer(let e): (code, detail) = ("unsupported_container", e)
                case .unreadable(let d): (code, detail) = ("unreadable", d)
                case .undecodableCodec(let c): (code, detail) = ("undecodable_codec", c)
                case .emptyPicture: (code, detail) = ("empty_picture", "")
                }
                return .object(["kind": .string("refused"), "reason": .string(code), "detail": .string(detail)])
            case .video(let i):
                let tracks: [JSONValue] = i.audioTracks.map { t in
                    .object(["track": .int(t.number), "codec": .string(String(describing: t.codec)),
                             "sample_rate": .number(t.sampleRate), "channels": .int(t.channels),
                             "start": .number(t.start), "duration": .number(t.duration),
                             "default": .bool(t.isDefault), "language": .stringOrNull(t.language)])
                }
                return .object(["kind": .string("video"),
                                "movie_duration": .number(i.movieDuration),
                                "picture_start": .number(i.pictureStart),
                                "picture_duration": .number(i.pictureDuration),
                                "width": .int(i.pixelWidth), "height": .int(i.pixelHeight),
                                "fps": .number(i.nominalFPS), "video_codec": .string(i.videoCodec),
                                "file_size": i.fileSize.map { .number(Double($0)) } ?? .null,
                                "audio_tracks": .array(tracks)])
            }
        }

        register("video.layers",
                 summary: "The pictures visible at a timeline instant, BOTTOM first (the order they are composed in), "
                        + "the front-most last, however many. Each carries the object, its file, the instant of the "
                        + "FILE it shows and the rate it advances at. A group drawn by a Hydra card is ONE layer "
                        + "(group: true, its own 'layers' inside). The very resolver the preview and "
                        + "video.render_frame use. No window, no player: usable headless.",
                 params: [ParamSpec("t", "number", required: false,
                                    "Timeline seconds (default: the displayed position, i.e. the cursor when stopped).")]) { p in
            let session = try CommandContext.shared.requireSession()
            let vm = session.viewModel
            let t = try p.optionalDouble("t") ?? session.displayedPosition
            let index = vm.videoObjectIndex
            let layers = VideoResolver.layers(at: t, in: index)
            func answer(_ l: VideoLayer) -> JSONValue {
                if let children = l.children {
                    return .object(["object_id": .string(l.objectID.uuidString), "group": .bool(true),
                                    "opacity": .number(l.opacity), "layers": .array(children.map(answer))])
                }
                return .object(["object_id": .string(l.objectID.uuidString),
                                "file": .string(l.filePath),
                                "source_time": .number(l.sourceTime),
                                "rate": .number(l.rate),
                                "reversed": .bool(l.isReversed),
                                "fps": .number(l.nominalFPS),
                                "opacity": .number(l.opacity)])
            }
            return .object(["t": .number(t),
                            "pictures": .int(index.entries.filter { !$0.isStage }.count),
                            "layers": .array(layers.map(answer))])
        }

        register("video.render_frame",
                 summary: "Renders the picture at a timeline instant into a PNG, through the SAME graph as the preview "
                        + "(resolver, exact frames, CoreImage composer): black background, each layer fitted and "
                        + "centred, bottom to top. Usable headless — it opens no window and touches neither the "
                        + "preview's players nor the clock. With no picture at that instant the frame is black "
                        + "(layers: 0). 'decoded' leaves out what an opaque picture hides altogether. The size defaults to that of the front-most picture's file.",
                 params: [ParamSpec("time", "number", "Timeline seconds."),
                          ParamSpec("path", "string", "Where to write the PNG."),
                          ParamSpec("width", "int", required: false, "Pixels (default: the picture's)."),
                          ParamSpec("height", "int", required: false, "Pixels (default: the picture's).")]) { p in
            let session = try CommandContext.shared.requireSession()
            let vm = session.viewModel
            let t = try p.double("time")
            let path = try p.string("path")
            guard let composer = session.videoPreview.composer else {
                throw CommandError(code: .engine_error, message: "no Metal device")
            }
            let index = vm.videoObjectIndex
            let layers = VideoResolver.layers(at: t, in: index)
            var width = 1280, height = 720
            if let front = layers.last, let size = vm.find(id: front.objectID)?.video?.pixelSize {
                width = size.width; height = size.height
            } else if layers.last?.children != nil {
                width = Int(index.frame.width); height = Int(index.frame.height)
            }
            width = try p.optionalInt("width") ?? width
            height = try p.optionalInt("height") ?? height
            guard width >= 16, height >= 16, width <= 8192, height <= 8192 else {
                throw CommandError(code: .bad_params, message: "width and height must be between 16 and 8192")
            }
            let url = URL(fileURLWithPath: path)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            // Decoding exact frames takes tens of milliseconds each: away from the main actor.
            let size = CGSize(width: width, height: height)
            let outcome: (written: Bool, shown: Int, seconds: Double) = await Task.detached(priority: .userInitiated) {
                let t0 = CACurrentMediaTime()
                let still = index.moshStart(at: t) != nil
                    ? await VideoPlayerEngine.renderMoshedStill(index: index, at: t, size: size, composer: composer)
                    : VideoPlayerEngine.renderStill(layers: layers, size: size, composer: composer, index: index)
                guard let r = still, let image = r.image else { return (false, 0, CACurrentMediaTime() - t0) }
                let ok = VideoComposer.writePNG(image, to: url)
                return (ok, r.shown, CACurrentMediaTime() - t0)
            }.value
            guard outcome.written else {
                throw CommandError(code: .engine_error, message: "could not render or write \(path)")
            }
            return .object(["path": .string(path), "width": .int(width), "height": .int(height),
                            "time": .number(t),
                            "layers": .int(layers.count), "decoded": .int(outcome.shown),
                            "seconds": .number(outcome.seconds)])
        }

        register("video.effect.histogram",
                 summary: "The intensity histogram the curve editor draws under the curve: the encoded luma of the "
                        + "picture ENTERING the effect (the effects before it applied, not it nor those after), "
                        + "summed over the layers of that instant whose chain holds it. 'bins' fractions of the pixels "
                        + "(sum 1). layers: 0 and no bins when nothing holds the effect at that instant. Headless.",
                 params: [ParamSpec("id", "string", "The picture or group carrying the effect."),
                          ParamSpec("effect", "string", "The effect."),
                          ParamSpec("time", "number", required: false, "Timeline seconds (default: the displayed position)."),
                          ParamSpec("bins", "int", required: false, "Number of bins (default 256, 2…1024).")]) { p in
            let session = try CommandContext.shared.requireSession()
            let vm = session.viewModel
            let id = try p.uuid("id")
            let fx = try p.uuid("effect")
            guard vm.videoEffect(fx, of: id) != nil else {
                throw CommandError(code: .not_found, message: "no effect \(fx) on \(id)")
            }
            let bins = try p.optionalInt("bins") ?? 256
            guard (2...1024).contains(bins) else { throw CommandError(code: .bad_params, message: "bins must be 2…1024") }
            guard let composer = session.videoPreview.composer else {
                throw CommandError(code: .engine_error, message: "no Metal device")
            }
            let t = try p.optionalDouble("time") ?? session.displayedPosition
            let layers = VideoResolver.layers(at: t, in: vm.videoObjectIndex)
            let holders = layers.everyLayer.filter { VideoEffect.leaves($0.effects).contains { $0.id == fx } }.count
            let h = await Task.detached(priority: .userInitiated) {
                VideoPlayerEngine.histogram(layers: layers, effectID: fx, composer: composer, bins: bins)
            }.value
            var out: [String: JSONValue] = ["time": .number(t), "layers": .int(h == nil ? 0 : holders)]
            if let h { out["bins"] = .array(h.map { .number($0) }) }
            return .object(out)
        }

        register("video.clock",
                 summary: "The picture's clock: what the audio engine says is audible, the output latency taken off, "
                        + "the anchor the display extrapolates from, and the preview's counters. One sample is taken "
                        + "at the call. 'av_offset' (seconds; positive = the picture shown is moved FORWARD) sets the "
                        + "project's A/V offset for this run (not saved in V1).",
                 params: [ParamSpec("av_offset", "number", required: false, "Sets the A/V offset, seconds.")]) { p in
            let session = try CommandContext.shared.requireSession()
            let preview = session.videoPreview
            let clock = preview.clock
            if let o = try p.optionalDouble("av_offset") { clock.avOffsetSeconds = o }
            clock.tick()
            let r = clock.snapshot()
            let now = CACurrentMediaTime()
            let stats = preview.displayStats
            return .object(["playing": .bool(clock.lastPlaying),
                            "audible": .number(clock.lastAudible),
                            "output_latency": .number(clock.lastLatency),
                            "av_offset": .number(clock.avOffsetSeconds),
                            "anchor_position": .number(r.position),
                            "anchor_advancing": .bool(r.advancing),
                            "epoch": .int(Int(truncatingIfNeeded: r.epoch)),
                            "position_now": .number(r.position(atHost: now)),
                            "clock_running": .bool(clock.isRunning),
                            "preview_open": .bool(preview.isOpen),
                            "players": .int(preview.engine.activeSlotCount),
                            "ticks": .int(stats?.ticks ?? 0),
                            "presented": .int(stats?.presented ?? 0),
                            "skipped": .int(stats?.skipped ?? 0),
                            "display_mode": .string(preview.displayMode)])
        }

        register("video.preview",
                 summary: "Shows, hides or toggles the preview window. Under --headless there is no window: it "
                        + "answers open: false and does nothing.",
                 params: [ParamSpec("action", "string", required: false, "show | hide | toggle (default toggle).")]) { p in
            let session = try CommandContext.shared.requireSession()
            let preview = session.videoPreview
            let window = VideoPreviewWindow.shared
            switch try p.string("action", or: "toggle") {
            case "show": window.show(preview)
            case "hide": window.close()
            case "toggle": window.toggle(preview)
            default: throw CommandError(code: .bad_params, message: "action must be show, hide or toggle")
            }
            return .object(["open": .bool(preview.isOpen)])
        }

        register("video.import_status",
                 summary: "Whether a video import is running, and how far its audio extraction has got.") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            return .object(["running": .bool(vm.isImportingVideo),
                            "count": .int(vm.videoImportsInFlight),
                            "file": .stringOrNull(vm.videoImportJobs.last?.fileName),
                            "fraction": .number(vm.videoImportFraction),
                            // One per import, as the timeline shows it (`shown`: its block is drawn).
                            "jobs": .array(vm.videoImportJobs.map { job in
                                .object(["file": .string(job.fileName),
                                         "lane": .int(job.lane), "start": .number(job.start),
                                         "shown": .bool(job.duration != nil),
                                         "fraction": .number(vm.videoImportProgress.fraction(for: job.id) ?? 0)])
                            })])
        }

        register("video.import_cancel",
                 summary: "Stops every running video import; each answers 'cancelled' and leaves nothing behind.") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            let n = vm.videoImportCancels.count
            vm.cancelVideoImports()
            return .object(["cancelled": .int(n)])
        }

        // MARK: Image effects (the synoptic's Image mode)

        /// The chain as a tree: an effect `{id, kind, enabled, values}`, a parallel block
        /// `{id, kind: "parallel", voices: [{gain_db, muted, effects: […]}]}`.
        func effectsJSON(_ list: [VideoEffect]) -> JSONValue {
            .array(list.map { e in
                if let r = e.rack {
                    let g = ParallelVoices.paddedGains(r.wetDb, count: r.voices.count)
                    let m = ParallelVoices.paddedMutes(r.voiceMutes, count: r.voices.count)
                    return .object(["id": .string(e.id.uuidString), "kind": .string("parallel"),
                                    "voices": .array(r.voices.enumerated().map { i, v in
                                        .object(["gain_db": .number(Double(g[i])), "muted": .bool(m[i]),
                                                 "effects": effectsJSON(v)]) })])
                }
                var o: [String: JSONValue] = ["id": .string(e.id.uuidString), "kind": .string(e.kind.rawValue),
                                "enabled": .bool(e.isEnabled),
                                "values": .object(Dictionary(uniqueKeysWithValues:
                                    e.params.map { ($0.key, JSONValue.number(e.value($0.key))) }))]
                if e.kind == .curves {
                    let set = e.curves ?? .identity
                    o["curves"] = .object(Dictionary(uniqueKeysWithValues: VideoCurveSet.Channel.allCases.map { ch in
                        (ch.rawValue, JSONValue.array(set[ch].map { .array([.number($0.x), .number($0.y)]) }))
                    }))
                }
                if e.kind == .lut {
                    o["lut"] = .object(["builtin": .stringOrNull(e.lut?.builtin), "path": .stringOrNull(e.lut?.path),
                                        "error": .stringOrNull(VideoLUTStore.shared.failure(e.lut))])
                }
                if e.kind == .shader, let shader = e.shader {
                    o["code"] = .string(shader.code)
                    o["name"] = .stringOrNull(shader.name)
                    o["mix"] = shader.canMix || shader.reader == nil && shader.mix != nil ? .string((shader.mix ?? .blend).rawValue) : .null
                    o["sliders"] = .array(shader.sliders.map {
                        .object(["name": .string($0.name), "min": .number($0.min), "max": .number($0.max),
                                 "step": $0.step.map { .number($0) } ?? .null,
                                 "value": .number($0.real(e.value($0.name)))]) })
                    o["language"] = .string(shader.languageID)
                    o["available"] = .bool(shader.reader != nil)
                    let program = ShaderLibrary.shared.program(shader)
                    if case .success(let p) = program { o["role"] = .string(p.readsInput ? "effect" : "source") }
                    o["memory"] = .bool(shader.reader?.reading(shader.drawn).memory ?? false)
                    if case .failure(let f) = ShaderLibrary.shared.program(shader.code, shader.languageID) {
                        o["error"] = .object(["message": .string(f.message), "line": f.line.map { .int($0) } ?? .null])
                    }
                }
                if e.kind == .transform {
                    let t = VideoTransform(e)
                    o["transform"] = .object(["width": .number(t.width), "height": .number(t.height), "x": .number(t.x),
                                              "y": .number(t.y), "angle": .number(t.angle), "locked": .bool(e.proportions != nil)])
                }
                if e.kind == .datamosh { o["reset"] = .string((e.moshReset ?? .never).rawValue) }
                return .object(o)
            })
        }

        /// A series of the chain named by a script: none = the trunk, `block` + `voice` = a branch.
        func seriesParam(_ p: CommandParams) throws -> SeriesLocation {
            guard let b = p.raw["block"]?.stringValue else { return .root }
            guard let block = UUID(uuidString: b) else { throw CommandError(code: .bad_params, message: "bad block id") }
            return .voice(blockID: block, voiceIndex: try p.int("voice", or: 0))
        }

        /// The writing session `debug.hydra_typing` keeps between two calls.
        var typing: ShaderWriting?

        func requireEffect(_ vm: EditViewModel, _ id: UUID, _ fx: UUID) throws -> VideoEffect {
            guard let e = vm.videoEffect(fx, of: id) else {
                throw CommandError(code: .not_found, message: "no effect \(fx) on \(id)")
            }
            return e
        }

        /// `curves` of a script: { master|red|green|blue: [[x, y], …] } (or [{x, y}, …]).
        func applyCurves(_ vm: EditViewModel, _ id: UUID, _ fx: UUID, _ raw: JSONValue?) throws {
            guard let obj = raw?.objectValue else { return }
            for (name, list) in obj {
                guard let ch = VideoCurveSet.Channel(rawValue: name), let pts = list.arrayValue else {
                    throw CommandError(code: .bad_params, message: "curves: unknown channel '\(name)'")
                }
                let points: [VideoCurvePoint] = try pts.map { p in
                    if let a = p.arrayValue, a.count == 2, let x = a[0].doubleValue, let y = a[1].doubleValue {
                        return VideoCurvePoint(x: x, y: y)
                    }
                    if let o = p.objectValue, let x = o["x"]?.doubleValue, let y = o["y"]?.doubleValue {
                        return VideoCurvePoint(x: x, y: y)
                    }
                    throw CommandError(code: .bad_params, message: "curves: a point is [x, y] or {x, y}")
                }
                vm.setVideoEffectCurve(fx, of: id, channel: ch, points: points)
            }
        }

        /// `lut` of a script: a built-in look's name, or a `.cube` path (imported as the editor does).
        func applyLUT(_ vm: EditViewModel, _ id: UUID, _ fx: UUID, _ raw: JSONValue?) throws {
            guard let name = raw?.stringValue else { return }
            let ref: VideoLUTRef
            if let look = VideoLUTLook(rawValue: name) {
                ref = .look(look)
            } else if name.hasPrefix("/") {
                switch vm.importLUTFile(URL(fileURLWithPath: name)) {
                case .success(let path): ref = .file(path)
                case .failure(let f): throw CommandError(code: .bad_params, message: "lut: \(f.reason)")
                }
            } else {
                throw CommandError(code: .bad_params, message: "lut: '\(name)' is neither a look nor an absolute .cube path")
            }
            // No undo point of its own: the command's bus pushes the one point (`undo: .bus`).
            vm.updateVideoEffects(id) { $0 = VideoEffectChain.mappingEntry(fx, in: $0) { var n = $0; n.lut = ref; return n } }
        }

        /// `reset` of a script: when a datamosh returns to the clean picture.
        func applyMoshReset(_ vm: EditViewModel, _ id: UUID, _ fx: UUID, _ raw: JSONValue?) throws {
            guard let name = raw?.stringValue else { return }
            guard let r = VideoMosh.Reset(rawValue: name) else {
                throw CommandError(code: .bad_params, message: "reset: never, cut, beat, bar or bars4, not '\(name)'")
            }
            vm.updateVideoEffects(id) {
                $0 = VideoEffectChain.mappingEntry(fx, in: $0) { var n = $0; n.moshReset = r == .never ? nil : r; return n }
            }
        }

        /// `transform` of a script, in real units (@see VideoTransform). A height given by itself, here or in
        /// `values`, opens the padlock.
        func applyTransform(_ vm: EditViewModel, _ id: UUID, _ fx: UUID, _ raw: JSONValue?) throws {
            guard let o = raw?.objectValue else { return }
            guard vm.videoEffect(fx, of: id)?.kind == .transform else {
                throw CommandError(code: .bad_params, message: "transform: only a transform effect has one")
            }
            if let odd = o.keys.sorted().first(where: { !(VideoTransform.keys + ["zoom", "locked"]).contains($0) }) {
                throw CommandError(code: .bad_params, message: "transform: no '\(odd)'")
            }
            func lock(_ on: Bool?) {
                guard let on else { return }
                vm.updateVideoEffects(id) { $0 = VideoEffectChain.mappingEntry(fx, in: $0) { $0.transformLocked(on) } }
            }
            var given = o
            if let z = given.removeValue(forKey: "zoom") {
                guard o["width"] == nil, o["height"] == nil else {
                    throw CommandError(code: .bad_params, message: "transform: zoom, or width and height")
                }
                given["width"] = z
                given["height"] = z
            }
            let locked = given["locked"]?.boolValue ?? (o["zoom"] != nil ? true : nil)
            if given["height"] != nil { openPadlock(vm, id, fx) } else { lock(locked) }
            for key in VideoTransform.keys {
                guard let v = given[key] else { continue }
                guard let real = v.doubleValue, real.isFinite else {
                    throw CommandError(code: .bad_params, message: "transform.\(key): a number")
                }
                let value = VideoTransform.value(key, real: real)
                CommandQuestion.noteLimit(key, asked: real, kept: VideoTransform.real(key, value), tolerance: 1e-6)
                vm.setVideoEffectValue(fx, of: id, key: key, value: value)
            }
            lock(locked)
        }
        func openPadlock(_ vm: EditViewModel, _ id: UUID, _ fx: UUID) {
            vm.updateVideoEffects(id) { $0 = VideoEffectChain.mappingEntry(fx, in: $0) { $0.transformLocked(false) } }
        }

        /// `code` of a script: a shader card's code. A code that does not work is kept, and answered with its
        /// error; the last one that worked goes on being drawn.
        func applyCode(_ vm: EditViewModel, _ id: UUID, _ fx: UUID, _ raw: JSONValue?) throws {
            guard let code = raw?.stringValue else { return }
            guard vm.videoEffect(fx, of: id)?.kind == .shader else {
                throw CommandError(code: .bad_params, message: "code: only a hydra effect has one")
            }
            if let e = vm.setVideoEffectCode(fx, of: id, code), e.reason == .absent {
                throw CommandError(code: .invalid_state, message: e.message)
            }
        }

        register("video.effect.list",
                 summary: "The image effects of a picture or of a group holding one, in series order, with every "
                        + "parameter's value (0…1, defaults filled in).",
                 params: [ParamSpec("id", "string", "The picture or group.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard vm.find(id: id) != nil else { throw CommandError(code: .not_found, message: "no object \(id)") }
            return .object(["id": .string(id.uuidString), "can_have": .bool(vm.canHaveVideoEffects(id)),
                            "mixed": .bool(vm.isMixedVideoObject(id)),
                            "shown_name": .string(vm.find(id: id).map { vm.displayName(of: $0) } ?? ""),
                            "effects": effectsJSON(vm.videoEffects(of: id))])
        }

        register("video.effect.add",
                 summary: "Adds an image effect to a picture or to a group holding one (the '+' of the synoptic in "
                        + "Image mode). One undo, values included.",
                 params: [ParamSpec("id", "string", "The picture or group."),
                          ParamSpec("kind", "string", required: false, "The effect (default \"glitch\")."),
                          ParamSpec("index", "int", required: false, "Place in the series (default: the end)."),
                          ParamSpec("block", "string", required: false, "A parallel block: the series is its branch `voice`."),
                          ParamSpec("voice", "int", required: false, "The branch of `block` (default 0)."),
                          ParamSpec("values", "object", required: false, "{ key: 0…1 } to set at once."),
                          ParamSpec("curves", "object", required: false, "Curves effect: as video.effect.set."),
                          ParamSpec("lut", "string", required: false, "LUT effect: as video.effect.set."),
                          ParamSpec("reset", "string", required: false, "Datamosh: as video.effect.set."),
                          ParamSpec("code", "string", required: false, "Hydra effect: as video.effect.set."),
                          ParamSpec("transform", "object", required: false, "Transform effect: as video.effect.set."),
                          ParamSpec("model", "string", required: false,
                                    "Lays a model (an id of video.hydra.models): `kind` is then its language.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            var model: ShaderModel? = nil
            if let wanted = try p.optionalString("model") {
                model = ShaderModelStore.all.first { $0.id == wanted }
                guard model != nil else { throw CommandError(code: .not_found, message: "no model '\(wanted)'") }
            }
            let kindName = try p.string("kind", or: model?.language ?? "glitch")
            guard model == nil || kindName == model?.language else {
                throw CommandError(code: .bad_params, message: "model: only a \(model?.language ?? "hydra") effect has it")
            }
            // A coded effect goes by the name of its language.
            guard let kind = VideoEffect.Kind(rawValue: kindName) ?? (ShaderLanguages.reader(kindName) == nil ? nil : .shader) else {
                throw CommandError(code: .bad_params, message: "unknown effect '\(kindName)'")
            }
            guard vm.canHaveVideoEffects(id) else {
                throw CommandError(code: .invalid_state, message: "\(id) is neither a picture nor a group")
            }
            if kind != .shader, p.raw["code"]?.stringValue != nil {
                throw CommandError(code: .bad_params, message: "code: only a hydra effect has one")
            }
            if kind == .shader, ShaderLanguages.reader(kindName) == nil {
                throw CommandError(code: .invalid_state, message: "the extension '\(kindName)' is not installed")
            }
            let place = try seriesParam(p), index = try p.optionalInt("index")
            guard let fx = model.map({ vm.addShaderModel($0, to: id, into: place, at: index) })
                    ?? vm.addVideoEffect(kind, language: kindName, to: id, into: place, at: index) else {
                throw CommandError(code: .invalid_state, message: "effect not added")
            }
            // The code first: the values are those of the parameters it declares.
            try applyCode(vm, id, fx, p.raw["code"])
            if p.raw["values"]?.objectValue?["height"] != nil { openPadlock(vm, id, fx) }
            for (k, v) in p.raw["values"]?.objectValue ?? [:] {
                guard let d = v.doubleValue else { continue }
                vm.setVideoEffectValue(fx, of: id, key: k, value: d)
            }
            try applyCurves(vm, id, fx, p.raw["curves"])
            try applyLUT(vm, id, fx, p.raw["lut"])
            try applyMoshReset(vm, id, fx, p.raw["reset"])
            try applyTransform(vm, id, fx, p.raw["transform"])
            return .object(["effect": .string(fx.uuidString), "effects": effectsJSON(vm.videoEffects(of: id))])
        }

        register("video.effect.luts",
                 summary: "The built-in looks of the LUT image effect (the names `video.effect.set` takes as `lut`).") { _ in
            .object(["looks": .array(VideoLUTLook.allCases.map { .string($0.rawValue) })])
        }

        register("video.hydra.models",
                 summary: "The models of coded effects video.effect.add takes as `model`: those of the installed languages (extensions), in the "
                        + "interface's language, and the user's (`mine`), common to all projects.") { _ in
            .object(["models": .array(ShaderModelStore.all.map { m in
                .object(["id": .string(m.id), "language": .string(m.language), "name": .string(m.name), "role": .string(m.isSource ? "source" : "effect"),
                         "mine": .bool(m.isMine), "group": .string(m.group), "knobs": .array(m.knobs.map { .string($0) }), "code": .string(m.code)])
            })])
        }

        register("video.hydra.save_model",
                 summary: "Keeps a Hydra card as a model of the user's, its knobs where they are (over the one of that "
                        + "name), and gives the card its name.",
                 params: [ParamSpec("id", "string", "The picture or group."),
                          ParamSpec("effect", "string", "The Hydra effect."),
                          ParamSpec("name", "string", "The model's name.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id"), fx = try p.uuid("effect")
            _ = try requireEffect(vm, id, fx)
            do {
                guard let m = try vm.saveShaderModel(fx, of: id, name: try p.string("name")) else {
                    throw CommandError(code: .bad_params, message: "only a hydra effect makes a model")
                }
                return .object(["model": .string(m.id)])
            } catch PluginPresetLibrary.LibraryError.emptyName {
                throw CommandError(code: .bad_params, message: "the name is empty")
            }
        }

        register("video.hydra.delete_model",
                 summary: "Deletes a model of the user's. The cards laid from it keep their code.",
                 params: [ParamSpec("name", "string", "The model's name."),
                          ParamSpec("language", "string", required: false, "Its language (default hydra).")]) { p in
            let name = try p.string("name"), store = ShaderModelStore.of(try p.string("language", or: VideoShader.firstLanguage))
            guard store.exists(name) else { throw CommandError(code: .not_found, message: "no model '\(name)'") }
            try store.delete(name)
            return .object([:])
        }

        register("video.effect.set",
                 summary: "Sets parameters, the on/off or removes one image effect. One undo.",
                 params: [ParamSpec("id", "string", "The picture or group."),
                          ParamSpec("effect", "string", "The effect's id."),
                          ParamSpec("values", "object", required: false, "{ key: 0…1 }."),
                          ParamSpec("curves", "object", required: false,
                                    "Curves effect: { master|red|green|blue: [[x, y], …] }, 0…1 each."),
                          ParamSpec("lut", "string", required: false,
                                    "LUT effect: a built-in look (video.effect.luts) or an absolute .cube path."),
                          ParamSpec("reset", "string", required: false,
                                    "Datamosh: when the clean picture comes back — never, cut, beat, bar, bars4."),
                          ParamSpec("transform", "object", required: false,
                                    "Transform effect, in real units: { zoom | width, height (1 = 100 %, 0…8), x, y (frames of the "
                                    + "picture, right and up, −2…2), angle (degrees, clockwise, −360…360), locked (the padlock: "
                                    + "height follows width) }. Beyond: brought back, and said in `limited`."),
                          ParamSpec("code", "string", required: false,
                                    "Hydra effect: its code (hydra.ojack.xyz). s0 is the entering picture; slider(name, value, "
                                    + "min, max) declares a parameter, set by `values` under its name (0…1 of its range). "
                                    + "The effect answers `sliders`, `role` (effect or source) and, for a code that does "
                                    + "not work, `error` { message, line }."),
                          ParamSpec("name", "string", required: false, "Hydra effect: the card's name (empty: none)."),
                          ParamSpec("mix", "string", required: false,
                                    "Hydra source: how it meets the picture before it — blend, add, mult, diff, modulate; "
                                    + "the amount is the value `hydra.mix`."),
                          ParamSpec("enabled", "bool", required: false, "On / off."),
                          ParamSpec("remove", "bool", required: false, "Removes the effect.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let fx = try p.uuid("effect")
            let e = try requireEffect(vm, id, fx)
            // The code first: the values are those of the parameters it declares.
            try applyCode(vm, id, fx, p.raw["code"])
            if p.raw["values"]?.objectValue?["height"] != nil { openPadlock(vm, id, fx) }
            for (k, v) in p.raw["values"]?.objectValue ?? [:] {
                guard let d = v.doubleValue else { continue }
                vm.setVideoEffectValue(fx, of: id, key: k, value: d)
            }
            try applyCurves(vm, id, fx, p.raw["curves"])
            try applyLUT(vm, id, fx, p.raw["lut"])
            try applyMoshReset(vm, id, fx, p.raw["reset"])
            try applyTransform(vm, id, fx, p.raw["transform"])
            if let m = p.raw["mix"]?.stringValue {
                guard let mix = VideoShader.Mix(rawValue: m), vm.videoEffect(fx, of: id)?.shader?.canMix == true else {
                    throw CommandError(code: .bad_params, message: "mix: blend, add, mult, diff or modulate, on a Hydra source")
                }
                vm.updateVideoEffects(id) { $0 = VideoEffectChain.mappingEntry(fx, in: $0) {
                    var n = $0; n.shader?.mix = mix == .blend ? nil : mix; return n
                } }
            }
            if let name = p.raw["name"]?.stringValue {
                vm.updateVideoEffects(id) { $0 = VideoEffectChain.mappingEntry(fx, in: $0) {
                    var n = $0; n.shader?.name = PluginPresetLibrary.normalisedName(name); return n
                } }
            }
            if let on = p.raw["enabled"]?.boolValue, on != e.isEnabled {
                vm.updateVideoEffects(id) { $0 = VideoEffectChain.mappingEntry(fx, in: $0) { var n = $0; n.isEnabled = on; return n } }
            }
            if try p.bool("remove", or: false) {
                vm.updateVideoEffects(id) { $0 = VideoEffectChain.simplified(VideoEffectChain.removing([fx], from: $0)) }
                vm.removeVideoEffectAutomation(Set(VideoEffect.leaves([e]).map(\.id) + [fx]), of: id)
            }
            return .object(["effects": effectsJSON(vm.videoEffects(of: id))])
        }

        register("debug.hydra_typing",
                 summary: "What the window of a Hydra card does with the typing, with no window: each text laid in "
                        + "turn, one writing session until `end`. Answers the depth of the undo stack.",
                 params: [ParamSpec("id", "string", "The picture or group."),
                          ParamSpec("effect", "string", "The effect's id."),
                          ParamSpec("texts", "array", "The successive texts."),
                          ParamSpec("lay", "bool", required: false, "false = typed and not laid yet (default true)."),
                          ParamSpec("end", "bool", required: false, "The text loses the keyboard after them (default true).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id"), fx = try p.uuid("effect")
            _ = try requireEffect(vm, id, fx)
            let w = typing?.effectID == fx ? typing! : ShaderWriting(viewModel: vm, objectID: id, effectID: fx)
            typing = w
            for t in (p.raw["texts"]?.arrayValue ?? []).compactMap(\.stringValue) {
                w.typed(t)
                if try p.bool("lay", or: true) { w.flush() }
            }
            if try p.bool("end", or: true) { w.end(); typing = nil }
            return .object(["undo_depth": .int(vm.undoStack.count)])
        }

        register("video.effect.move",
                 summary: "Moves image effects (one or several, in reading order) to a place of the chain — the "
                        + "synoptic's drag; `copy` = the ⌥ drag (independent copies). One undo.",
                 params: [ParamSpec("id", "string", "The picture or group."),
                          ParamSpec("effects", "array", "The effects' (or blocks') ids."),
                          ParamSpec("index", "int", "The place, counted on the series as it is drawn."),
                          ParamSpec("block", "string", required: false, "A parallel block: the series is its branch `voice`."),
                          ParamSpec("voice", "int", required: false, "The branch of `block` (default 0)."),
                          ParamSpec("copy", "bool", required: false, "Copies instead of moving.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let ids = (p.raw["effects"]?.arrayValue ?? []).compactMap { $0.stringValue.flatMap(UUID.init) }
            for fx in ids { _ = try requireEffect(vm, id, fx) }
            let loc = try seriesParam(p)
            let index = try p.int("index")
            if try p.bool("copy", or: false) {
                guard let copies = vm.copyVideoEffects(ids, of: id, to: loc, at: index) else {
                    throw CommandError(code: .invalid_state, message: "nothing copied")
                }
                return .object(["copies": .array(copies.map { .string($0.uuidString) }),
                                "effects": effectsJSON(vm.videoEffects(of: id))])
            }
            let moved = vm.moveVideoEffects(ids, of: id, to: loc, at: index)
            return .object(["moved": .bool(moved), "effects": effectsJSON(vm.videoEffects(of: id))])
        }

        register("video.effect.branch",
                 summary: "A parallel branch, as the synoptic makes it: out of the '+' at `index` of a series "
                        + "(`selection` deciding the run), or around the effect `effect`. One undo.",
                 params: [ParamSpec("id", "string", "The picture or group."),
                          ParamSpec("effect", "string", required: false, "Around this effect (a card's menu)."),
                          ParamSpec("index", "int", required: false, "The '+' (when no `effect`)."),
                          ParamSpec("block", "string", required: false, "A parallel block: the series is its branch `voice`."),
                          ParamSpec("voice", "int", required: false, "The branch of `block` (default 0)."),
                          ParamSpec("selection", "array", required: false, "Selected effects' ids.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let sel = Set((p.raw["selection"]?.arrayValue ?? []).compactMap { $0.stringValue.flatMap(UUID.init) })
            let run: [UUID]?
            if let fx = p.raw["effect"]?.stringValue.flatMap(UUID.init) {
                run = vm.branchVideoEffects(id, around: fx, selection: sel)
            } else {
                run = vm.branchVideoEffects(id, location: try seriesParam(p), at: try p.int("index", or: 0), selection: sel)
            }
            guard let run else { throw CommandError(code: .invalid_state, message: "no branch made") }
            return .object(["run": .array(run.map { .string($0.uuidString) }),
                            "effects": effectsJSON(vm.videoEffects(of: id))])
        }

        register("video.effect.voice",
                 summary: "A branch of a parallel block: its weight in dB, its mute, or its removal (a block left "
                        + "with one branch is folded back). One undo.",
                 params: [ParamSpec("id", "string", "The picture or group."),
                          ParamSpec("block", "string", "The parallel block."),
                          ParamSpec("voice", "int", "The branch."),
                          ParamSpec("gain_db", "number", required: false, "Its weight."),
                          ParamSpec("muted", "bool", required: false, "Its mute."),
                          ParamSpec("remove", "bool", required: false, "Removes it.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let block = try p.uuid("block")
            let vi = try p.int("voice")
            guard vm.videoEffect(block, of: id)?.rack?.voices.indices.contains(vi) == true else {
                throw CommandError(code: .not_found, message: "no branch \(vi) on block \(block)")
            }
            if let g = p.raw["gain_db"]?.doubleValue { vm.setVideoVoiceGain(id, blockID: block, voiceIndex: vi, dB: Float(g)) }
            if let m = p.raw["muted"]?.boolValue { vm.setVideoVoiceMute(id, blockID: block, voiceIndex: vi, muted: m) }
            if try p.bool("remove", or: false) {
                let voice = VideoEffectChain.seriesEntries(.voice(blockID: block, voiceIndex: vi), in: vm.videoEffects(of: id)) ?? []
                vm.updateVideoEffects(id) { $0 = VideoEffectChain.removingVoice(block, vi, in: $0) }
                vm.removeVideoEffectAutomation(Set(VideoEffect.leaves(voice).map(\.id)), of: id)
            }
            return .object(["effects": effectsJSON(vm.videoEffects(of: id))])
        }
    }
}
