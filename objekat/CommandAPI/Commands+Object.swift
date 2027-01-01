import Foundation

// MARK: - Object attributes (fades, speed, direction, pan, mute, name, bounds)

/// These commands round out `object.*` from `Commands+Core`: they neither create nor move
/// anything, they set. All go through the view-model's `update…` methods, which push the value
/// to the engine as well as the model — writing into `items` directly would leave audio behind.
extension CommandRegistry {

    func registerObjectCommands() {

        register("object.get",
                 summary: "Detail of an object: position, bounds, mix, fades, plugins, sends.",
                 params: [ParamSpec("id", "uuid", "Target object.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard let entry = vm.laneEntries.first(where: { $0.item.id == id }) else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            let item = entry.item
            guard var payload = CommandAdapters.objectPayload(entry, in: vm).objectValue else {
                throw CommandError(code: .internal_error, message: "object not serialisable")
            }
            payload["fade_in"] = .number(item.fadeIn)
            payload["fade_out"] = .number(item.fadeOut)
            payload["fade_in_curve"] = .string(item.fadeInCurve.shape.rawValue)
            payload["fade_out_curve"] = .string(item.fadeOutCurve.shape.rawValue)
            payload["fade_in_bend"] = .number(item.fadeInCurve.amount)
            payload["fade_out_bend"] = .number(item.fadeOutCurve.amount)
            payload["infinite"] = .bool(item.isInfiniteBus)
            payload["group_type"] = .stringOrNull(vm.groupType(of: id)?.rawValue)
            // Was absent from this payload entirely — a script has to be able to refuse a
            // looping object on its own account (@see plan_separateur_voix.md, D2 step 5)
            // without going through `object.set_loop`, which WRITES the flag rather than
            // reading it.
            payload["loop"] = .bool(item.loopEnabled)
            // The IN/OUT bounds, LOCAL seconds (null while the loop has never been turned on): what a
            // varispeed has to rescale, so a script can assert it.
            payload["loop_start"] = item.loopRangeStart.map { JSONValue.number($0) } ?? JSONValue.null
            payload["loop_end"] = item.loopRangeEnd.map { JSONValue.number($0) } ?? JSONValue.null
            // A group has no file of its own, so `missing` is false for it whatever its content —
            // this is the separate question: is anything DOWN THERE broken? False for everything
            // that is not a group. The two are kept apart on purpose: only the clips this counts
            // can be relinked, never the group.
            payload["missing_descendant"] = .bool(vm.containsMissingDescendant(item))
            // The channel choice of a stereo clip. `channels` is the SOURCE's count (null for
            // anything that has no file, or a file that cannot be read); `engine_channel_mode` is
            // what the engine is really playing, so a script can assert the model and the engine
            // agree — after an undo above all.
            payload["channel_mode"] = .string(item.channelMode.rawValue)
            if case .clip(let path, _, _, _, _) = item.kind {
                payload["channels"] = ClipChannels.count(atPath: path).map { JSONValue.int($0) } ?? JSONValue.null
                payload["engine_channel_mode"] = .string(
                    ChannelMode.allCases.first { $0.engineCode == vm.engineChannelMode(for: id) }?.rawValue ?? "lr")
                // How the file is STORED (@see ClipSourceFormat): the rate and the depth a script
                // writes back "like the source". null for a file that cannot be read, and for the
                // depth of a compressed format.
                let stored = ClipSourceFormat.info(atPath: path)
                payload["source_sample_rate"] = stored.map { JSONValue.number($0.sampleRate) } ?? JSONValue.null
                payload["source_bit_depth"] = stored?.bitDepth.map { JSONValue.int($0) } ?? JSONValue.null
                payload["source_format"] = stored.map { JSONValue.string($0.kind) } ?? JSONValue.null
            } else {
                payload["channels"] = .null
                payload["source_sample_rate"] = .null
                payload["source_bit_depth"] = .null
                payload["source_format"] = .null
            }
            payload["source_offset"] = .number(item.sourceOffset)
            payload["file_duration"] = .number(item.fileDuration)
            payload["speed"] = .number(item.speedRatio)
            payload["reversed"] = .bool(item.isReversed)
            payload["plugins"] = .array(item.plugins.map { CommandAdapters.pluginPayload($0) })
            payload["instruments"] = .array(item.instruments.map { CommandAdapters.pluginPayload($0) })
            payload["sends"] = .array(item.sends.map { send in
                .object(["aux": .string(send.auxID.uuidString),
                         "level_db": .number(Double(send.levelDb)),
                         "enabled": .bool(send.enabled),
                         "plugins": .array(send.plugins.map { CommandAdapters.pluginPayload($0) })])
            })
            payload["plugins_on_sends"] = .int(item.sends.reduce(0) { $0 + $1.plugins.count })
            if item.isMIDI {
                payload["midi_notes"] = .int(item.midiNotes.count)
                payload["midi_length_beats"] = .number(item.midiLengthBeats)
                // A take of a recording made through a loop: the shared sequence it looks through (format 37) and
                // where its beat 0 is on it. Absent for a classic clip (nearly all of them, and any edited take).
                if let ref = item.liveMidiSequence {
                    payload["midi_sequence"] = .object(["id": .string(ref.id.uuidString),
                                                        "offset_beats": .number(ref.offsetBeats)])
                }
                // Who plays the notes: "own" (a clip with its instrument), "hosted" (an EMPTY clip below a group that
                // carries one: `instrument_host`), "none" (an empty clip with no instrument group above it: muted).
                let host = GroupInstrumentRule.host(of: item, ancestors: vm.ancestorChain(of: item.id))
                payload["instrument_state"] = .string(!item.instruments.isEmpty ? "own" : host != nil ? "hosted" : "none")
                payload["instrument_host"] = .stringOrNull(host?.uuidString)
                if let engine = vm.engine, engine.hasMidiClip(forID: item.id.uuidString) {
                    payload["engine_midi_muted"] = .bool(engine.isMidiClipMuted(forID: item.id.uuidString))
                }
            }
            return .object(payload)
        }

        register("object.rename_many",
                 summary: "Renames several objects at once, the hand's ⌘R on a multiple selection without its "
                        + "alert: all take `name`, numbered in the order they play (« name 1 », « name 2 »…). "
                        + "One undo point. Answers the ids in the order they were numbered.",
                 params: [ParamSpec("ids", "array", "The objects."),
                          ParamSpec("name", "string", "The common name (empty = nothing renamed).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let ids = try p.uuids("ids")
            for id in ids where vm.find(id: id) == nil {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            let done = vm.renameObjectsNumbered(ids, base: try p.string("name"))
            return .object(["ids": .array(done.map { .string($0.uuidString) }),
                            "names": .array(done.map { id in .string(vm.find(id: id).map { vm.displayName(of: $0) } ?? "") })])
        }

        register("object.rename",
                 summary: "Renames an object (its instances follow).",
                 params: [ParamSpec("id", "uuid", "Target object."),
                          ParamSpec("name", "string", "New name; empty = default name.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard vm.find(id: id) != nil else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            vm.renameObject(id: id, label: try p.string("name"))
            return .object(["id": .string(id.uuidString),
                            "name": .string(vm.find(id: id).map { vm.displayName(of: $0) } ?? "")])
        }

        register("object.set_fade",
                 summary: "Sets the fade in and/or fade out (seconds).",
                 params: [ParamSpec("id", "uuid", "Target object."),
                          ParamSpec("in", "number", required: false, "Fade in."),
                          ParamSpec("out", "number", required: false, "Fade out.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard vm.find(id: id) != nil else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            let fadeIn = try p.optionalDouble("in")
            let fadeOut = try p.optionalDouble("out")
            guard fadeIn != nil || fadeOut != nil else {
                throw CommandError(code: .bad_params, message: "'in' or 'out' required")
            }
            // In first, then out: `updateFadeOut` bounds the out by what is left after the in.
            // The other way round would make the result depend on the order of the parameters.
            if let fadeIn { vm.updateFadeIn(id: id, fadeIn: max(0, fadeIn)) }
            if let fadeOut { vm.updateFadeOut(id: id, fadeOut: max(0, fadeOut)) }
            guard let object = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "object lost")
            }
            CommandQuestion.noteLimit("in", asked: fadeIn, kept: object.fadeIn)
            CommandQuestion.noteLimit("out", asked: fadeOut, kept: object.fadeOut)
            return .object(["id": .string(id.uuidString),
                            "fade_in": .number(object.fadeIn),
                            "fade_out": .number(object.fadeOut),
                            "fade_in_curve": .string(object.fadeInCurve.shape.rawValue),
                            "fade_out_curve": .string(object.fadeOutCurve.shape.rawValue),
                            "fade_in_bend": .number(object.fadeInCurve.amount),
                            "fade_out_bend": .number(object.fadeOutCurve.amount)])
        }

        register("object.set_fade_curve",
                 summary: "Sets the SHAPE of the fades: a FAMILY — linear | convex | concave | "
                        + "sCurve | sCurveInverse — and a BEND, 0…1, saying how far the curve "
                        + "leaves the straight line (0 = straight whatever the family, 1 = the "
                        + "full shape). Independent of the fades' length — a shape set on an "
                        + "object with no fade shows up the moment one is pulled.",
                 params: [ParamSpec("id", "uuid", "Target object."),
                          ParamSpec("in", "string", required: false, "Fade-in family."),
                          ParamSpec("out", "string", required: false, "Fade-out family."),
                          ParamSpec("in_bend", "number", required: false,
                                    "Fade-in bend 0…1 (default 1 with a family, else unchanged)."),
                          ParamSpec("out_bend", "number", required: false,
                                    "Fade-out bend 0…1 (default 1 with a family, else unchanged).")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard let current = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            // A family with no bend means the FULL shape — the shorthand the five fixed shapes
            // used to be. A bend with no family bends the family already there, which is what
            // lets a script sweep one curve open without naming it again at every step.
            func curve(_ key: String, _ existing: FadeCurve) throws -> FadeCurve? {
                let bendKey = key + "_bend"
                let hasShape = p.raw[key] != nil, hasBend = p.raw[bendKey] != nil
                guard hasShape || hasBend else { return nil }
                var shape = existing.shape
                if hasShape {
                    let name = try p.string(key)
                    guard let s = FadeShape(rawValue: name) else {
                        throw CommandError(code: .bad_params,
                                           message: "'\(key)': expected one of "
                                                  + FadeShape.allCases.map(\.rawValue).joined(separator: ", "))
                    }
                    shape = s
                }
                let bend = try hasBend ? p.double(bendKey) : (hasShape ? 1 : existing.amount)
                guard bend >= 0, bend <= 1 else {
                    throw CommandError(code: .bad_params, message: "'\(bendKey)': expected 0…1")
                }
                return FadeCurve(shape: shape, amount: bend)
            }
            let cIn = try curve("in", current.fadeInCurve)
            let cOut = try curve("out", current.fadeOutCurve)
            guard cIn != nil || cOut != nil else {
                throw CommandError(code: .bad_params, message: "'in' or 'out' required")
            }
            vm.updateFadeCurve(id: id, fadeIn: cIn, fadeOut: cOut)
            guard let object = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "object lost")
            }
            return .object(["id": .string(id.uuidString),
                            "fade_in_curve": .string(object.fadeInCurve.shape.rawValue),
                            "fade_out_curve": .string(object.fadeOutCurve.shape.rawValue),
                            "fade_in_bend": .number(object.fadeInCurve.amount),
                            "fade_out_bend": .number(object.fadeOutCurve.amount)])
        }

        register("object.set_speed",
                 summary: "Varispeed of an audio clip (0.0625…16). Speeding up shortens the clip.",
                 params: [ParamSpec("id", "uuid", "Target clip."),
                          ParamSpec("ratio", "number", "Speed ratio (1 = normal).")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard let object = vm.find(id: id), object.isClip else {
                throw CommandError(code: .not_found, message: "unknown audio clip: \(id.uuidString)")
            }
            let ratio = try p.double("ratio")
            if let refusal = vm.updateSpeed(id: id, ratio: ratio) {
                throw CommandError(code: .invalid_state, message: refusal.reason,
                                   details: .object(["reason": .string(refusal.rawValue)]))
            }
            guard let after = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "object lost")
            }
            CommandQuestion.noteLimit("ratio", asked: ratio, kept: after.speedRatio)
            return .object(["id": .string(id.uuidString),
                            "speed": .number(after.speedRatio),
                            // The length is trimmed by whatever follows on the lane: returning it saves
                            // the script from reading it back to learn what it actually got.
                            "duration": .number(after.duration)])
        }

        register("object.set_reversed",
                 summary: "Plays an audio clip backwards.",
                 params: [ParamSpec("id", "uuid", "Target clip."),
                          ParamSpec("reversed", "bool", required: false, "Wanted state; absent = toggle.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard let object = vm.find(id: id), object.isClip else {
                throw CommandError(code: .not_found, message: "unknown audio clip: \(id.uuidString)")
            }
            let reversed = try p.bool("reversed", or: !object.isReversed)
            if let refusal = vm.updateReversed(id: id, reversed: reversed) {
                throw CommandError(code: .invalid_state, message: refusal.reason,
                                   details: .object(["reason": .string(refusal.rawValue)]))
            }
            return .object(["id": .string(id.uuidString), "reversed": .bool(reversed)])
        }

        register("object.set_channel_mode",
                 summary: "Which channel(s) of a STEREO audio clip (exactly two channels) are heard, "
                        + "non-destructively: lr (as is, the default) | l (left channel on both "
                        + "sides) | r (right channel on both sides) | c (mono sum (L+R)/2 on both "
                        + "sides). Refuses anything that is not a stereo audio clip (mono, "
                        + "multichannel, group, aux, MIDI, consolidated instance, unreadable file) "
                        + "with invalid_state. One undo point, none if nothing changes.",
                 params: [ParamSpec("id", "uuid", "Target clip."),
                          ParamSpec("mode", "string", "lr | l | r | c.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard let object = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            let name = try p.string("mode")
            guard let mode = ChannelMode(rawValue: name) else {
                throw CommandError(code: .bad_params,
                                   message: "'mode': expected one of "
                                          + ChannelMode.allCases.map(\.rawValue).joined(separator: ", "))
            }
            // LR is a way BACK and is always accepted on a clip (@see setChannelMode); every other
            // mode needs a stereo clip, and the refusal says which condition failed.
            if !(mode == .lr && object.isClip), let why = vm.channelModeRefusal(for: object) {
                throw CommandError(code: .invalid_state, message: why)
            }
            vm.setChannelMode(id: id, mode: mode)
            guard let after = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "object lost")
            }
            return .object(["id": .string(id.uuidString),
                            "channel_mode": .string(after.channelMode.rawValue)])
        }

        register("object.set_loop",
                 summary: "Loops the content of an audio clip, group or MIDI clip beyond its "
                        + "window. On first turning it on, the IN/OUT bounds are set to the "
                        + "current size (see object.set_loop_range to adjust them afterwards).",
                 params: [ParamSpec("id", "uuid", "Target object."),
                          ParamSpec("enabled", "bool", required: false, "Wanted state; absent = toggle.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard let object = vm.find(id: id), object.canLoop else {
                throw CommandError(code: .not_found, message: "unknown loopable object: \(id.uuidString)")
            }
            let enabled = try p.bool("enabled", or: !object.loopEnabled)
            if let refusal = vm.updateLoopEnabled(id: id, enabled: enabled) {
                throw CommandError(code: .invalid_state, message: refusal.reason,
                                   details: .object(["reason": .string(refusal.rawValue)]))
            }
            return .object(["id": .string(id.uuidString), "loop": .bool(enabled)])
        }

        register("object.set_loop_range",
                 summary: "Moves the IN/OUT bounds of the repeating pattern (the loop must "
                        + "already be on, via object.set_loop). Seconds LOCAL to the object (0 = "
                        + "its own start, the same reference as its length); for an audio clip "
                        + "only, they may go beyond [0, duration] (a sampler-style loop point, "
                        + "inside the source file).",
                 params: [ParamSpec("id", "uuid", "Target object (loop already on)."),
                          ParamSpec("start", "number", "IN bound, in seconds local to the object."),
                          ParamSpec("end", "number", "OUT bound, in seconds local to the object.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard let object = vm.find(id: id), object.canLoop else {
                throw CommandError(code: .not_found, message: "unknown loopable object: \(id.uuidString)")
            }
            guard object.loopEnabled else {
                throw CommandError(code: .invalid_state, message: "loop not turned on — object.set_loop first")
            }
            let start = try p.double("start")
            let end = try p.double("end")
            guard end > start else {
                throw CommandError(code: .bad_params, message: "'end' must come after 'start'")
            }
            vm.updateLoopRange(id: id, start: start, end: end)
            return .object(["id": .string(id.uuidString),
                            "loop_start": .number(start), "loop_end": .number(end)])
        }

        register("object.set_pan",
                 summary: "Pan (-1 left … +1 right).",
                 params: [ParamSpec("pan", "number", "Position -1…1, written as given (no detent)."),
                          ParamSpec("ids", "array<uuid>", required: false,
                                    "Target objects; default = current selection.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let asked = try p.double("pan")
            let pan = Float(asked).clamped(to: -1...1)
            CommandQuestion.noteLimit("pan", asked: asked, kept: Double(pan))
            let ids = try CommandAdapters.targetIDs(p, in: vm)
            vm.batchItemsMutation { for id in ids { vm.updatePan(id: id, pan: pan) } }
            return .object(["count": .int(ids.count), "pan": .number(Double(pan))])
        }

        register("object.adjust_pan",
                 summary: "Moves the pan BY a delta rather than setting it — the path the "
                        + "continuous gestures take (the Pan tool, the inspector's box, the ±0.1 "
                        + "arrows, the wheel). Every object's result clicks onto the nearest tenth, "
                        + "however many are held: the detent is unconditional and answers neither "
                        + "to the snap nor to ⌘ — only to ⇧, the fine adjustment (`fine: true`), which "
                        + "lifts it down to the percent. Absolute setting, and exact: object.set_pan.",
                 params: [ParamSpec("by", "number", "Travel, added to the current pan."),
                          ParamSpec("fine", "bool", required: false,
                                    "⇧ held: the detent is a hundredth, not a tenth (default false)."),
                          ParamSpec("ids", "array<uuid>", required: false,
                                    "Target objects; default = current selection.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let delta = Float(try p.double("by"))
            let fine = try p.bool("fine", or: false)
            let ids = try CommandAdapters.targetIDs(p, in: vm)
            // The same id may be listed twice: `uniqueKeysWithValues` would trap.
            let anchors = Dictionary(ids.compactMap { vm.find(id: $0) }.map { ($0.id, $0.pan) }, uniquingKeysWith: { a, _ in a })
            vm.applyPanDelta(delta, from: anchors, fine: fine)
            let pans = ids.compactMap { vm.find(id: $0) }.map { JSONValue.number(Double($0.pan)) }
            return .object(["count": .int(ids.count), "pans": .array(pans)])
        }

        register("object.set_mute",
                 summary: "Mutes or unmutes objects.",
                 params: [ParamSpec("muted", "bool", required: false, "Wanted state; absent = toggle."),
                          ParamSpec("ids", "array<uuid>", required: false,
                                    "Target objects; default = current selection.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let ids = try CommandAdapters.targetIDs(p, in: vm)
            let wanted = try p.optionalBool("muted")
            vm.batchItemsMutation {
                for id in ids {
                    guard let object = vm.find(id: id) else { continue }
                    // `toggleMute` is the only path that also mutes on the engine side: we flip
                    // only what is not already in the requested state.
                    if object.isMuted != (wanted ?? !object.isMuted) { vm.toggleMute(id: id) }
                }
            }
            var states: [String: JSONValue] = [:]
            for id in ids { states[id.uuidString] = .bool(vm.find(id: id)?.isMuted ?? false) }
            return .object(["count": .int(ids.count), "muted": .object(states)])
        }

        register("object.set_color",
                 summary: "Gives objects a custom colour — a FREE colour (`color_hex`, \"#RRGGBB\") or "
                        + "one of the 16 old pastels (`color_index`, independent of the stem) — or "
                        + "takes it away: with neither (or both null) the object goes back to its "
                        + "stem's colour. An object holds ONE of the two: setting either clears the "
                        + "other. `color_hex` wins if both are given. The colour is NOT added to the "
                        + "menu's list of added colours (that is the hand's \"+\"). One undo point for "
                        + "the whole batch, however many ids. The colour of a consolidated object is "
                        + "shared by every placement of its definition, so those follow (`count` is "
                        + "the ids asked, not the placements painted). Note that a coloured clip is "
                        + "drawn as a rich SwiftUI view, not in the batched Canvas "
                        + "(`perf.census.regimes.rich_reasons.color`).",
                 params: [ParamSpec("color_hex", "string", required: false,
                                    "A free colour, \"#RRGGBB\" (the \"#\" is optional). Absent / null = see color_index."),
                          ParamSpec("color_index", "int", required: false,
                                    "A hue from the old pastel palette (0…15). Absent / null (and no color_hex) = no custom colour."),
                          ParamSpec("ids", "array<uuid>", required: false,
                                    "Target objects; default = current selection.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let ids = try CommandAdapters.targetIDs(p, in: vm)
            var value: ObjectColorValue? = nil
            if let raw = p.raw["color_hex"], raw != .null {
                guard let text = raw.stringValue, let rgb = ObjectColorChoice.parse(text) else {
                    throw CommandError(code: .bad_params, message: "'color_hex': \"#RRGGBB\"")
                }
                value = .hex(rgb)
            } else if let raw = p.raw["color_index"], raw != .null {
                let i = try p.int("color_index")
                guard i >= 0, i < ObjectColorPalette.count else {
                    throw CommandError(code: .bad_params,
                                       message: "'color_index': 0…\(ObjectColorPalette.count - 1)")
                }
                value = .index(i)
            }
            vm.setObjectColor(ids: Set(ids), value: value)
            var out: [String: JSONValue] = ["count": .int(ids.count), "color_index": .null, "color_hex": .null]
            switch value {
            case .index(let i)?: out["color_index"] = .int(i)
            case .hex(let h)?:   out["color_hex"] = .string(ObjectColorChoice.format(h))
            case nil: break
            }
            return .object(out)
        }

        register("object.toggle_infinite",
                 summary: "Clicks the synoptic's « Infinite » box of an aux or a group. When it is part of a selection "
                        + "that can all be infinite, the whole of it answers: a mixed one becomes all infinite.",
                 params: [ParamSpec("id", "uuid", "The aux or group whose synoptic it is.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard vm.canMakeInfinite(id) else {
                throw CommandError(code: .invalid_state, message: "only a top-level aux or group can be infinite")
            }
            vm.toggleObjectInfinite(id: id)
            return .object(["id": .string(id.uuidString), "infinite": .bool(vm.find(id: id)?.isInfinite == true)])
        }

        register("object.set_infinite",
                 summary: "Turns the INFINITE on or off for an aux or a group: a bus with no start "
                        + "and no end, running the length of the project. Top level only. Turning "
                        + "it on gives the bus a row of ITS OWN, inserted just below — a "
                        + "full-width band would cover whatever shared its row — so the lane in "
                        + "the answer is not always the one it set off from.",
                 params: [ParamSpec("id", "uuid", "Target object (an aux or a group)."),
                          ParamSpec("on", "bool", required: false, "Wanted state; absent = toggle.")],
                 // `setObjectInfinite` pushes its own undo, and pushes none when nothing changes.
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard let object = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            guard object.canBeInfinite else {
                throw CommandError(code: .invalid_state,
                                   message: "only an aux or a group can be infinite")
            }
            // Asked HERE rather than left to the model: `setObjectInfinite` answers a child of a
            // group with an alert, and an alert is a window — which is precisely what a headless
            // instance must never open (@see the windowless mode).
            guard vm.items.contains(where: { $0.id == id }) else {
                throw CommandError(code: .invalid_state,
                                   message: "an infinite bus is top level only")
            }
            let wanted = try p.optionalBool("on") ?? !object.isInfinite
            guard !wanted || object.ownTempo == nil else {
                throw CommandError(code: .invalid_state, message: "a group with its own tempo cannot be infinite: group.set_own_tempo on=false first")
            }
            vm.setObjectInfinite(id: id, on: wanted)
            guard let after = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "object lost")
            }
            return .object(["id": .string(id.uuidString),
                            "infinite": .bool(after.isInfiniteBus),
                            "lane": .int(after.lane)])
        }

        register("object.set_duration",
                 summary: "Changes an object's length (right-hand edge).",
                 params: [ParamSpec("id", "uuid", "Target object."),
                          ParamSpec("duration", "number", "New length, in seconds.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard vm.find(id: id) != nil else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            let duration = try p.double("duration")
            guard duration > 0 else {
                throw CommandError(code: .bad_params, message: "length is zero or negative")
            }
            // A crop moves an edge, and a crossfade is made of edges: the zone follows, exactly as
            // it does under the hand (@see withCrossfadeRefit).
            vm.withCrossfadeRefit(around: [id]) {
                vm.updateDuration(id: id, duration: duration)
            }
            CommandQuestion.noteLimit("duration", asked: duration, kept: vm.find(id: id)?.duration)
            return .object(["id": .string(id.uuidString),
                            "duration": .number(vm.find(id: id)?.duration ?? duration)])
        }

        register("object.trim",
                 summary: "Trims a clip: a new start AND a new length in one gesture "
                        + "(non-destructive, the source content does not move). The start is "
                        + "floored at 0 at any depth; an object whose start is already before 0 may "
                        + "have that head cropped, never extended further left.",
                 params: [ParamSpec("id", "uuid", "Target object."),
                          ParamSpec("start", "number", "New start, in seconds."),
                          ParamSpec("duration", "number", "New length, in seconds.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard let current = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            // The floor at 0, at any depth (@see ZeroFloor.trimmedStart, R7).
            let askedStart = try p.double("start")
            let start = ZeroFloor.trimmedStart(from: current.startTime, to: askedStart)
            let duration = try p.double("duration")
            guard duration > 0 else {
                throw CommandError(code: .bad_params, message: "length is zero or negative")
            }
            vm.withCrossfadeRefit(around: [id]) {
                vm.updateTrim(id: id, newStart: start, newDuration: duration)
            }
            guard let after = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "object lost")
            }
            CommandQuestion.noteLimit("start", asked: askedStart, kept: after.startTime)
            CommandQuestion.noteLimit("duration", asked: duration, kept: after.duration)
            return .object(["id": .string(id.uuidString),
                            "start": .number(after.startTime),
                            "duration": .number(after.duration)])
        }

        register("debug.waveform_reading",
                 summary: "DEBUG. What the DRAWING of an audio clip reads of its file: the file second shown at each of "
                        + "`times` (seconds local to the block), and where its laps start. With `trim` / `resize`, "
                        + "what it shows while the hand holds an edge that far, before the release. Nothing is changed.",
                 params: [ParamSpec("id", "uuid", "An audio clip."),
                          ParamSpec("times", "array", "Seconds local to the block (to the edge being held, with `trim`)."),
                          ParamSpec("trim", "number", required: false, "The left edge's travel, seconds."),
                          ParamSpec("resize", "number", required: false, "The right edge's travel, seconds.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard let clip = vm.find(id: id), clip.isClip else {
                throw CommandError(code: .not_found, message: "unknown audio clip: \(id.uuidString)")
            }
            let times = try p.array("times").compactMap(\.doubleValue)
            let pps = 1000.0
            let g = BlockPreviewGeometry(object: clip, pixelsPerSecond: pps,
                                         resizeDX: try p.double("resize", or: 0) * pps,
                                         trimDX: try p.double("trim", or: 0) * pps,
                                         previewLoopRange: clip.loopMarkerLocalRange)
            let reader = WaveformDrawing.reader(sourceOffset: g.effectiveSourceOffset, clipDuration: g.effectiveDuration,
                                                fileDuration: clip.fileDuration, speedRatio: clip.speedRatio,
                                                speedWarp: g.effectiveSpeedWarp, isReversed: clip.isReversed,
                                                loopRange: g.effectiveLoopRange)
            return .object(["file": .array(times.map { .number(reader.source(at: $0)) }),
                            "laps": .array(reader.clip.lapStarts(in: 0 ... g.effectiveDuration).map { .number($0) })])
        }

        register("object.set_source_offset",
                 summary: "Slips the content of a clip inside its window.",
                 params: [ParamSpec("id", "uuid", "Target clip."),
                          ParamSpec("offset", "number", "Offset into the source file, in seconds.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard let object = vm.find(id: id), object.isClip else {
                throw CommandError(code: .not_found, message: "unknown audio clip: \(id.uuidString)")
            }
            let offset = try p.double("offset")
            vm.setSourceOffset(id: id, to: offset)
            CommandQuestion.noteLimit("offset", asked: offset, kept: vm.find(id: id)?.sourceOffset)
            return .object(["id": .string(id.uuidString),
                            "source_offset": .number(vm.find(id: id)?.sourceOffset ?? 0)])
        }

        // MARK: relink
        //
        // Repairing a broken link, driven with no screen. The family lives here rather than in a
        // file of its own because it is the same subject as everything above: what a clip reads
        // and where from. Two of the four are named `project.*` all the same, and deliberately —
        // THE UNIT OF A REPAIR IS THE PATH, not the object (mending one path mends the N objects
        // that name it, in one undo point), so a command that took an object id would be lying
        // about what it does. @see EditViewModel+Relink, EditViewModel+MissingFiles.

        register("object.replace_source",
                 summary: "Points one clip at another file: a sound takes an audio file, a PICTURE (the "
                        + "image of an imported video) takes a movie, MP4 or MOV, probed first — a movie "
                        + "OBJEKAT refuses (codec, unreadable picture, not a movie) is invalid_state with "
                        + "the import's own reason, and nothing changes; only the image is replaced, the "
                        + "sound extracted at the import stays. The DELIBERATE gesture — 'I "
                        + "have re-edited that sound outside' — so it never propagates to "
                        + "anything else, and it works whether or not the current file is "
                        + "missing. The clip is rebuilt whole on the new file (an object whose "
                        + "file was missing has no engine clip at all), and its window is fitted "
                        + "to it: the offset slides back if the new file is shorter, and the "
                        + "length is cut only if the file is shorter than the window itself. "
                        + "Refused on an instance of a consolidated object, which reads its "
                        + "definition's wave and would be put back at the next bake.",
                 params: [ParamSpec("id", "uuid", "Target clip (a sound, or a picture)."),
                          ParamSpec("path", "string", "Path to the file to read from now on (a movie for a picture).")],
                 // `replaceSource` / `replacePictureSource` push their own undo, and take it back if nothing moved.
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let path = try p.string("path")
            guard let before = vm.find(id: id), before.isClip else {
                throw CommandError(code: .not_found, message: "unknown audio clip: \(id.uuidString)")
            }
            guard FileManager.default.fileExists(atPath: path) else {
                throw CommandError(code: .not_found, message: "file not found: \(path)")
            }
            // Asked here as well as in the model: the model answers `false` to everything, and a
            // script deserves to know WHICH refusal it met.
            guard before.consolidateID == nil else {
                throw CommandError(code: .invalid_state,
                                   message: "an instance of a consolidated object reads its definition's wave")
            }
            if before.isPicture {
                // A picture takes a MOVIE: probed first (asynchronous), refused with the import's own
                // reason when it is not one OBJEKAT takes — and then nothing has been touched.
                let info: VideoProbe.Info
                switch await VideoProbe.probe(URL(fileURLWithPath: path)) {
                case .video(let i):
                    info = i
                case .audioOnly:
                    let e = VideoImportError.audioOnly
                    throw CommandError(code: .invalid_state, message: "a picture takes a movie: " + e.message,
                                       details: .object(["reason": .string(e.code)]))
                case .refused(let why):
                    let e = VideoImportError.refused(why, fileName: (path as NSString).lastPathComponent)
                    throw CommandError(code: .invalid_state, message: e.message,
                                       details: .object(["reason": .string(e.code)]))
                }
                guard vm.replacePictureSource(of: [id], with: info) else {
                    throw CommandError(code: .invalid_state,
                                       message: "nothing to replace: the picture already reads \(path)")
                }
                guard let after = vm.find(id: id) else {
                    throw CommandError(code: .not_found, message: "object lost")
                }
                return .object(["id": .string(id.uuidString),
                                "picture": .bool(true),
                                "file": .string(after.filePath),
                                "file_duration": .number(after.fileDuration),
                                "duration": .number(after.duration),
                                "source_offset": .number(after.sourceOffset),
                                "pixel_width": .int(info.pixelWidth),
                                "pixel_height": .int(info.pixelHeight),
                                "clamped": .bool(after.duration != before.duration
                                                 || after.sourceOffset != before.sourceOffset),
                                "missing": .bool(vm.isMissing(after))])
            }
            guard vm.replaceSource(of: id, with: URL(fileURLWithPath: path)) else {
                throw CommandError(code: .invalid_state,
                                   message: "nothing to replace: the clip already reads \(path)")
            }
            guard let after = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "object lost")
            }
            return .object(["id": .string(id.uuidString),
                            "file": .string(after.filePath),
                            "file_duration": .number(after.fileDuration),
                            "duration": .number(after.duration),
                            "source_offset": .number(after.sourceOffset),
                            // True when the new file was too short to hold the window as it was.
                            "clamped": .bool(after.duration != before.duration
                                             || after.sourceOffset != before.sourceOffset),
                            "missing": .bool(vm.isMissing(after))])
        }

        register("project.relink_path",
                 summary: "Repairs a missing path: every object naming 'from' is rebuilt on "
                        + "'to', in ONE undo point. With propagate=true, the prefix substitution "
                        + "this pair teaches is applied to the other missing paths as well, and "
                        + "ONLY to those it resolves onto a file that really exists — relinking "
                        + "onto the wrong file is worse than leaving it missing, since a missing "
                        + "file says so and a wrong one simply plays. Answers how many objects "
                        + "and how many paths were mended, the substitution learned (null if the "
                        + "pair teaches nothing generalisable), and what is still missing. See "
                        + "project.relink_preview to read all that before changing anything.",
                 params: [ParamSpec("from", "string", "The path as the session names it."),
                          ParamSpec("to", "string", "The file to read it from now on."),
                          ParamSpec("propagate", "bool", required: false,
                                    "Also apply the learned substitution to the other missing "
                                  + "paths it resolves (default false).")],
                 // `repairPath` pushes ONE undo for the whole gesture, propagation included.
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let from = try p.string("from")
            let to = try p.string("to")
            guard FileManager.default.fileExists(atPath: to) else {
                throw CommandError(code: .not_found, message: "file not found: \(to)")
            }
            let propagate = try p.bool("propagate", or: false)
            let report = vm.repairPath(from, to: URL(fileURLWithPath: to), propagate: propagate)
            guard report.objects > 0 else {
                throw CommandError(code: .not_found, message: "no object reads \(from)")
            }
            var payload: [String: JSONValue] = [
                "objects": .int(report.objects),
                "paths": .int(report.paths),
                "substitution": .null,
                "missing_paths": .int(vm.missingPaths.count),
                "missing_objects": .int(vm.missingFileCount),
            ]
            if let sub = report.substitution {
                payload["substitution"] = .object(["from": .string(sub.from),
                                                   "to": .string(sub.to)])
            }
            return .object(payload)
        }

        register("project.relink_preview",
                 summary: "What repairing 'from' with 'to' would teach, and what else that would "
                        + "mend. Changes NOTHING and touches no undo: it returns the prefix "
                        + "substitution the pair teaches (null when nothing generalisable comes "
                        + "out of it) and the other MISSING paths it resolves onto a file that "
                        + "exists, each with where it would go and how many objects it carries. "
                        + "It is what the propagation prompt shows, and what makes the "
                        + "propagation assertable with no screen.",
                 params: [ParamSpec("from", "string", "The path as the session names it."),
                          ParamSpec("to", "string", "The file it would be read from.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let from = try p.string("from")
            let to = try p.string("to")
            guard FileManager.default.fileExists(atPath: to) else {
                throw CommandError(code: .not_found, message: "file not found: \(to)")
            }
            let empty = JSONValue.object(["substitution": .null, "resolves": .array([]),
                                          "path_count": .int(0), "object_count": .int(0)])
            guard let sub = PathRelink.learnedSubstitution(from: from, to: to) else { return empty }
            // How many objects each missing path carries, read once: the rows below are a view of
            // the same figures project.missing_files reports, and the two must not disagree.
            var carried: [String: Int] = [:]
            for entry in vm.missingPathsSorted { carried[entry.path] = entry.count }
            let targets = vm.propagationTargets(sub, excluding: from)
            let rows: [JSONValue] = targets.map { target in
                .object(["path": .string(target.old),
                         "new_path": .string(target.new),
                         "object_count": .int(carried[target.old] ?? 0)])
            }
            return .object([
                "substitution": .object(["from": .string(sub.from), "to": .string(sub.to)]),
                "resolves": .array(rows),
                "path_count": .int(targets.count),
                "object_count": .int(targets.reduce(0) { $0 + (carried[$1.old] ?? 0) }),
            ])
        }

        register("project.relink_folder",
                 summary: "Sweeps a folder and repairs every missing path whose FILE NAME is "
                        + "found in it, in ONE undo point. Homonyms are settled by the size "
                        + "recorded when the clip was laid down, best candidate first, and a "
                        + "path with no match is simply left missing. The walk is BOUNDED (eight "
                        + "levels below the folder, four thousand directories at most) because "
                        + "it runs on the main thread: pointing it at a whole drive would freeze "
                        + "the app, so it stops instead. Finding nothing is a legitimate answer, "
                        + "not an error.",
                 params: [ParamSpec("folder", "string", "Folder to sweep.")],
                 // `relinkFromFolder` pushes its own undo, and takes it back if nothing moved.
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let folder = try p.string("folder")
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                throw CommandError(code: .not_found, message: "folder not found: \(folder)")
            }
            let pathsBefore = vm.missingPaths.count
            let objects = vm.relinkFromFolder(URL(fileURLWithPath: folder))
            return .object(["objects": .int(objects),
                            // What LEFT the missing list. Read as a difference rather than counted
                            // in the sweep: the scan that follows a repair is the only authority
                            // on what is still broken.
                            "paths": .int(max(0, pathsBefore - vm.missingPaths.count)),
                            "missing_paths": .int(vm.missingPaths.count),
                            "missing_objects": .int(vm.missingFileCount)])
        }
    }
}
