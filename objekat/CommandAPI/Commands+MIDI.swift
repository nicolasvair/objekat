import Foundation

// MARK: - MIDI

/// Notes are counted in BEATS from the start of the clip, never in seconds: it is the only unit
/// that survives a tempo change. The conversion, should a script need it, is done with the
/// `tempo` returned by `transport.state`.
extension CommandRegistry {

    func registerMIDICommands() {

        register("midi.create_clip",
                 summary: "Creates an empty MIDI clip over a time window and a lane.",
                 params: [ParamSpec("start", "number", "Start, in seconds."),
                          ParamSpec("end", "number", "End, in seconds."),
                          ParamSpec("lane", "int", required: false, "Display lane (default 0).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let start = max(0, try p.double("start"))
            let end = try p.double("end")
            guard end > start else {
                throw CommandError(code: .bad_params, message: "'end' must come after 'start'")
            }
            let lane = max(0, try p.int("lane", or: 0))
            let selection = TimeSelection(timeRange: start...end, lanes: [lane])
            vm.createMidiClipFromTimeSelection(selection)
            // `createMidiClip` leaves the selection on the clip it created: that is its only output.
            guard let id = vm.selectedIDs.first, vm.find(id: id)?.isMIDI == true else {
                throw CommandError(code: .invalid_state, message: "no MIDI clip created")
            }
            return .object(["id": .string(id.uuidString),
                            "length_beats": .number(vm.find(id: id)?.midiLengthBeats ?? 0)])
        }

        register("midi.list_notes",
                 summary: "The notes of a MIDI clip, and its MPE box. A note's own curves are given when it has some: `bend`, "
                        + "`pressure`, `timbre`, as `midi.set_note_curve` takes them. `tuning_role`: free, reference or follows; in a clip "
                        + "that follows, `tuning_lift` is what the reference adds to the note's bend (semitones, the first time it plays) "
                        + "and `tuning_detached` whether its height was set by hand.",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let clip = try CommandAdapters.requireMIDI(id, in: vm)
            return .object(["id": .string(id.uuidString),
                            "length_beats": .number(clip.midiLengthBeats),
                            "mpe": .bool(clip.mpe),
                            "tuning_role": .string(clip.tuningRole?.rawValue ?? "free"),
                            "notes": .array(vm.heard(clip).midiNotes.map { CommandAdapters.notePayload($0, follows: clip.tuningRole == .follows) }),
                            "count": .int(clip.midiNotes.count)])
        }

        register("midi.add_note",
                 summary: "Adds a note to a MIDI clip.",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip."),
                          ParamSpec("pitch", "int", "Pitch 0…127 (60 = middle C)."),
                          ParamSpec("start_beat", "number", "Start, in beats from the clip."),
                          ParamSpec("length_beats", "number", "Length, in beats."),
                          ParamSpec("velocity", "int", required: false, "Velocity 0…127 (default 100).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let before = Set(try CommandAdapters.requireMIDI(id, in: vm).midiNotes.map(\.id))
            vm.addMidiNote(toObject: id,
                           pitch: try p.int("pitch"),
                           startBeat: try p.double("start_beat"),
                           lengthBeats: try p.double("length_beats"),
                           velocity: try p.int("velocity", or: 100))
            guard let added = vm.find(id: id)?.midiNotes.first(where: { !before.contains($0.id) }) else {
                throw CommandError(code: .invalid_state, message: "note not added")
            }
            CommandQuestion.noteLimit("pitch", asked: try p.optionalInt("pitch").map(Double.init), kept: Double(added.pitch))
            CommandQuestion.noteLimit("start_beat", asked: try p.optionalDouble("start_beat"), kept: added.startBeat)
            CommandQuestion.noteLimit("length_beats", asked: try p.optionalDouble("length_beats"), kept: added.lengthBeats)
            CommandQuestion.noteLimit("velocity", asked: try p.optionalInt("velocity").map(Double.init), kept: Double(added.velocity))
            return .object(["id": .string(id.uuidString), "note": CommandAdapters.notePayload(added)])
        }

        register("midi.delete_notes",
                 summary: "Deletes notes from a MIDI clip (a single undo).",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip."),
                          ParamSpec("note_ids", "array<uuid>", "Notes to delete.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let clip = try CommandAdapters.requireMIDI(id, in: vm)
            let wanted = Set(try p.uuids("note_ids"))
            let existing = Set(clip.midiNotes.map(\.id))
            let unknown = wanted.subtracting(existing)
            guard unknown.isEmpty else {
                throw CommandError(code: .not_found,
                                   message: "unknown note: \(unknown.first!.uuidString)")
            }
            vm.deleteMidiNotes(fromObject: id, noteIDs: wanted)
            return .object(["id": .string(id.uuidString), "removed": .int(wanted.count)])
        }

        register("midi.update_note",
                 summary: "Changes a note: pitch, start, length and/or velocity.",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip."),
                          ParamSpec("note_id", "uuid", "Target note."),
                          ParamSpec("pitch", "int", required: false, "New pitch 0…127."),
                          ParamSpec("start_beat", "number", required: false, "New start, in beats."),
                          ParamSpec("length_beats", "number", required: false, "New length, in beats."),
                          ParamSpec("velocity", "int", required: false, "New velocity 0…127.")],
                 // `updateMidiNote` pushes no undo: it is the drag path, whose state
                 // `beginMidiNoteEdit` has already captured. Here the bus plays that part.
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let clip = try CommandAdapters.requireMIDI(id, in: vm)
            let noteID = try p.uuid("note_id")
            guard clip.midiNotes.contains(where: { $0.id == noteID }) else {
                throw CommandError(code: .not_found, message: "unknown note: \(noteID.uuidString)")
            }
            let pitch = try p.optionalInt("pitch")
            let startBeat = try p.optionalDouble("start_beat")
            let lengthBeats = try p.optionalDouble("length_beats")
            let velocity = try p.optionalInt("velocity")
            guard pitch != nil || startBeat != nil || lengthBeats != nil || velocity != nil else {
                throw CommandError(code: .bad_params,
                                   message: "at least one of pitch / start_beat / length_beats / velocity")
            }
            vm.updateMidiNote(inObject: id, noteID: noteID) { note in
                if let pitch { note.pitch = pitch.clamped(to: 0...127) }
                if let startBeat { note.startBeat = startBeat }
                if let lengthBeats { note.lengthBeats = max(0.01, lengthBeats) }
                if let velocity { note.velocity = velocity.clamped(to: 0...127) }
            }
            guard let after = vm.find(id: id)?.midiNotes.first(where: { $0.id == noteID }) else {
                throw CommandError(code: .not_found, message: "note lost")
            }
            CommandQuestion.noteLimit("pitch", asked: pitch.map(Double.init), kept: Double(after.pitch))
            CommandQuestion.noteLimit("start_beat", asked: startBeat, kept: after.startBeat)
            CommandQuestion.noteLimit("length_beats", asked: lengthBeats, kept: after.lengthBeats)
            CommandQuestion.noteLimit("velocity", asked: velocity.map(Double.init), kept: Double(after.velocity))
            return .object(["id": .string(id.uuidString), "note": CommandAdapters.notePayload(after)])
        }

        register("midi.stretch_notes",
                 summary: "Stretches the times of several notes of a MIDI clip, as pulling an edge of the frame round them does: "
                        + "the edge goes to `to`, the other one stands still, starts and lengths follow in proportion. The left "
                        + "edge stops at the clip's start. Answers `notes` and `factor`. One undo.",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip."),
                          ParamSpec("note_ids", "array<uuid>", "Two notes or more."),
                          ParamSpec("edge", "string", "left | right: the edge pulled."),
                          ParamSpec("to", "number", "Where it goes, in beats from the clip's start.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let clip = try CommandAdapters.requireMIDI(id, in: vm)
            let wanted = Set(try p.uuids("note_ids"))
            let held = clip.midiNotes.filter { wanted.contains($0.id) }
            if let unknown = wanted.subtracting(held.map(\.id)).first {
                throw CommandError(code: .not_found, message: "unknown note: \(unknown.uuidString)")
            }
            let edge = try p.string("edge")
            guard let handle: AutomationTransform.Handle = ["left": .left, "right": .right][edge] else {
                throw CommandError(code: .bad_params, message: "'edge' must be left or right")
            }
            let to = try p.double("to")
            let origs = Dictionary(uniqueKeysWithValues: held.map { ($0.id, PianoRollResize.Span(start: $0.startBeat, length: $0.lengthBeats)) })
            guard to.isFinite, let extent = PianoRollStretch.extent(Array(origs.values)) else {
                throw CommandError(code: .bad_params, message: "at least two notes, and a finite 'to'")
            }
            var travel = AutomationTransform.FineTravel()
            let request = PianoRollStretch.request(handle, extent: extent, target: to, fine: false, travel: &travel)
            vm.setMidiNoteSpans(PianoRollStretch.apply(request, to: origs), stretching: true, inObject: id)
            let edgeNow = AutomationTransform.movedT(request, handle == .left ? extent.t0 : extent.t1)
            CommandQuestion.noteLimit("to", asked: to, kept: edgeNow)
            var factor = 1.0
            if case .scale(_, let k) = request.time { factor = k }
            let after = vm.find(id: id)?.midiNotes.filter { wanted.contains($0.id) } ?? []
            return .object(["id": .string(id.uuidString), "factor": .number(factor),
                            "notes": .array(after.map { CommandAdapters.notePayload($0) })])
        }

        register("midi.set_notes_enabled",
                 summary: "Disables or re-enables notes (kept, drawn greyed, never played nor rendered). One undo.",
                 params: [ParamSpec("enabled", "bool", "false = disable, true = re-enable."),
                          ParamSpec("note_ids", "array<uuid>", required: false,
                                    "Target notes, any clip; default = current note selection.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let enabled = try p.bool("enabled")
            let ids = p.raw["note_ids"] != nil ? Set(try p.uuids("note_ids")) : vm.selectedMidiNoteIDs
            guard !ids.isEmpty else {
                throw CommandError(code: .bad_params, message: "no note: note_ids empty and no note selection")
            }
            let changed = vm.setMidiNotesDisabled(ids, disabled: !enabled)
            return .object(["changed": .int(changed), "enabled": .bool(enabled)])
        }

        register("midi.transpose",
                 summary: "Transposes notes (default: the current note selection).",
                 params: [ParamSpec("semitones", "int", "Offset, in semitones."),
                          ParamSpec("note_ids", "array<uuid>", required: false,
                                    "Target notes; default = current note selection."),
                          ParamSpec("follow_window", "bool", required: false,
                                    "Make the piano-roll window follow (default false).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let delta = try p.int("semitones")
            guard delta != 0 else {
                throw CommandError(code: .bad_params, message: "'semitones' cannot be zero")
            }
            if p.raw["note_ids"] != nil {
                // `transposeSelectedMidiNotes` works on the note selection: we set it, exactly as the
                // piano roll would before calling the same method.
                vm.selectedMidiNoteIDs = Set(try p.uuids("note_ids"))
            }
            let count = vm.selectedMidiNoteIDs.count
            guard count > 0 else {
                throw CommandError(code: .invalid_state, message: "no target note")
            }
            vm.transposeSelectedMidiNotes(bySemitones: delta,
                                          followWindow: try p.bool("follow_window", or: false))
            return .object(["transposed": .int(count), "semitones": .int(delta)])
        }

        // MARK: MPE (a note's own curves, @see MidiNoteCurves)

        register("midi.set_mpe",
                 summary: "The MPE box of a MIDI clip: on, each note plays on a channel of its own with its curves; off, "
                        + "everything is on channel 1 and the curves are kept, silent. One undo.",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip."),
                          ParamSpec("enabled", "bool", "true = MPE.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            _ = try CommandAdapters.requireMIDI(id, in: vm)
            let changed = vm.setMPE(try p.bool("enabled"), clip: id)
            return .object(["id": .string(id.uuidString), "mpe": .bool(vm.find(id: id)?.mpe ?? false), "changed": .bool(changed)])
        }

        register("midi.set_tuning_role",
                 summary: "What an MPE clip is to the tuning of the project: `reference` (it dictates the heights), `follows` (its notes "
                        + "take theirs from the chord the reference plays where they start; nothing is written), or `free` (its notes "
                        + "come back to their own). `invalid_state` without MPE or inside a consolidated object. One undo.",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip."),
                          ParamSpec("role", "string", "free | reference | follows.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id"), asked = try p.string("role"), role = TuningRole(rawValue: asked)
            guard asked == "free" || role != nil else { throw CommandError(code: .bad_params, message: "role: free, reference or follows") }
            guard try CommandAdapters.requireMIDI(id, in: vm).mpe else { throw CommandError(code: .invalid_state, message: "the clip is not MPE: midi.set_mpe") }
            guard !vm.isInsideConsolidated(id) else { throw CommandError(code: .invalid_state, message: "a clip of a consolidated object has no role") }
            let changed = vm.setTuningRole(role, clip: id)
            return .object(["id": .string(id.uuidString), "role": .string(asked), "changed": .bool(changed)])
        }

        register("midi.freeze_tuning",
                 summary: "Writes what the reference adds in the curves of a clip that follows it, and frees the clip. A loop whose "
                        + "turns play different chords is written out. `invalid_state` when the clip does not follow, or sits in a "
                        + "group that loops over different chords. One undo.",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard vm.isFollowing(try CommandAdapters.requireMIDI(id, in: vm)) else { throw CommandError(code: .invalid_state, message: "the clip follows no reference") }
            guard vm.freezeTuning(clip: id) else { throw CommandError(code: .invalid_state, message: "its group loops over different chords") }
            return .object(["id": .string(id.uuidString), "notes": .int(vm.find(id: id)?.midiNotes.count ?? 0)])
        }

        register("midi.reference_notes",
                 summary: "The notes of the clips that are the reference, as they play along the timeline: {clip, id, start, end (seconds), "
                        + "height (semitones, where it starts)}. A note that loops comes back at each turn; a disabled one is not there.",
                 params: []) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            return .object(["notes": .array(vm.referenceNotes.map { n in
                .object(["clip": .string(n.clip.uuidString), "id": .string(n.id.uuidString), "start": .number(n.note.start),
                         "end": .number(n.note.end), "height": .number(n.note.height)])
            })])
        }

        register("midi.tune_notes",
                 summary: "Moves notes of an MPE clip to a starting height, the shape of their pitch curve kept (the note takes the number "
                        + "nearest to it). One undo. With `panel_id`, for all that panel lays while it is open: validated, it stays; "
                        + "cancelled, closed, or its program gone, everything goes back.",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip."),
                          ParamSpec("heights", "object", "Note id → height in semitones (69 = A4)."),
                          ParamSpec("panel_id", "uuid", required: false, "The panel it is done from (`extension.panel.open`).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id"), clip = try CommandAdapters.requireMIDI(id, in: vm)
            guard clip.mpe else { throw CommandError(code: .invalid_state, message: "the clip is not MPE: midi.set_mpe") }
            let own = Set(clip.midiNotes.map(\.id))
            var heights: [UUID: Double] = [:]
            guard let asked = p.raw["heights"]?.objectValue else { throw CommandError(code: .bad_params, message: "'heights': an object is expected") }
            for (key, value) in asked {
                guard let note = UUID(uuidString: key), own.contains(note) else { throw CommandError(code: .not_found, message: "no note \(key)") }
                guard let h = value.doubleValue, (0...127).contains(h) else { throw CommandError(code: .bad_params, message: "height of \(key): 0 to 127") }
                heights[note] = h
            }
            let panel = try p.optionalUUID("panel_id")
            if let panel {
                guard let state = vm.scriptPanels.panels[panel]?.state, state == .open || state == .validated && vm.midiTunings[panel] != nil else {
                    throw CommandError(code: .invalid_state, message: "the panel is no longer open")
                }
            }
            vm.tuneMidiNotes(heights, clip: id, panel: panel)
            return .object(["id": .string(id.uuidString), "notes": .int(heights.count)])
        }

        register("midi.set_notes_following",
                 summary: "In clips that follow the reference: detaches notes (they keep the height they have now) or puts them back. One undo.",
                 params: [ParamSpec("following", "bool", "false = detach, true = follow again."),
                          ParamSpec("note_ids", "array<uuid>", required: false, "Target notes, any clip; default = current note selection.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let following = try p.bool("following")
            let ids = p.raw["note_ids"] != nil ? Set(try p.uuids("note_ids")) : vm.selectedMidiNoteIDs
            guard !ids.isEmpty else { throw CommandError(code: .bad_params, message: "no note: note_ids empty and no note selection") }
            return .object(["changed": .int(vm.setMidiNotesDetached(ids, !following)), "following": .bool(following)])
        }

        register("midi.set_note_curve",
                 summary: "Replaces one curve of one note (empty = removes it). `bend` in semitones (-48…48), `pressure` and "
                        + "`timbre` 0…1. Heard when the clip is MPE (`midi.set_mpe`). Answers the note. One undo.",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip."),
                          ParamSpec("note_id", "uuid", "Target note."),
                          ParamSpec("kind", "string", "bend | pressure | timbre."),
                          ParamSpec("points", "array<array>", "[[beat, value, curvature?], …]: beats from the start of the NOTE, "
                                  + "curvature -1…1 of the segment that leaves the point (default 0).")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id"), noteID = try p.uuid("note_id")
            guard try CommandAdapters.requireMIDI(id, in: vm).midiNotes.contains(where: { $0.id == noteID }) else {
                throw CommandError(code: .not_found, message: "unknown note: \(noteID.uuidString)")
            }
            guard let kind = MidiNoteCurveKind(rawValue: try p.string("kind")) else {
                throw CommandError(code: .bad_params, message: "'kind' is bend, pressure or timbre")
            }
            guard let raw = p.raw["points"]?.arrayValue else {
                throw CommandError(code: .bad_params, message: "'points' is an array")
            }
            var brought = 0
            let points = try raw.map { e -> AutomationPoint in
                let a = (e.arrayValue ?? []).compactMap(\.doubleValue)
                guard a.count == e.arrayValue?.count, a.count == 2 || a.count == 3, a.allSatisfy(\.isFinite) else {
                    throw CommandError(code: .bad_params, message: "each point is [beat, value] or [beat, value, curvature]")
                }
                if !kind.range.contains(Float(a[1])) { brought += 1 }
                return AutomationPoint(t: a[0], v: Float(a[1]), c: a.count == 3 ? Float(a[2]) : 0)
            }
            CommandQuestion.noteLimited("points", count: brought)
            vm.setMidiNoteCurve(points, kind: kind, noteID: noteID, inObject: id)
            guard let after = vm.find(id: id)?.midiNotes.first(where: { $0.id == noteID }) else {
                throw CommandError(code: .not_found, message: "note lost")
            }
            return .object(["id": .string(id.uuidString), "note": CommandAdapters.notePayload(after)])
        }

        // MARK: expressions (controllers, pitch bend, pressures, @see MidiExpressions)

        func expressionKind(_ p: CommandParams) throws -> MidiExpressionKind {
            let code = try p.string("kind")
            guard let k = MidiExpressionKind(code: code) else {
                throw CommandError(code: .bad_params, message: "'kind' is bend, pressure, cc0…cc127 or poly0…poly127, not \(code)")
            }
            return k
        }

        register("midi.expressions",
                 summary: "The expressions of a MIDI clip: `[{kind, points: [[beat, value], …]}]` — beats from the clip's "
                        + "start (negative = behind a trimmed edge), a value holds until the next point. `kind`: bend "
                        + "(0…16383, 8192 = centre), pressure, cc<n>, poly<pitch> (0…127). `shown` = the one the piano roll "
                        + "shows under its notes (`velocity` = the notes' velocities, `note.bend` / `note.pressure` / `note.timbre` = the notes' own curves), null = none.",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let clip = try CommandAdapters.requireMIDI(try p.uuid("id"), in: vm)
            return .object(["id": .string(clip.id.uuidString),
                            "shown": .stringOrNull(vm.showsMidiVelocities(of: clip) ? EditViewModel.velocityBandCode
                                : vm.shownMidiCurve(of: clip).map(EditViewModel.midiCurveCode) ?? vm.shownMidiExpression(of: clip)?.code),
                            "expressions": .array(clip.midiExpressions.map(CommandAdapters.expressionPayload))])
        }

        register("midi.set_expression",
                 summary: "Replaces the points of one expression of a MIDI clip (empty = removes it). A take of a recording "
                        + "through a loop becomes a classic clip, as an edit of its notes does. Answers like `midi.expressions`.",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip."),
                          ParamSpec("kind", "string", "bend, pressure, cc<n> or poly<pitch>."),
                          ParamSpec("points", "array<array>", "[[beat, value], …]; values are clamped to the kind's range.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            _ = try CommandAdapters.requireMIDI(id, in: vm)
            let kind = try expressionKind(p)
            var brought = 0
            let points = try (p.raw["points"]?.arrayValue ?? []).map { e -> MidiExpressionPoint in
                guard let a = e.arrayValue, a.count == 2, let b = a[0].doubleValue, let v = a[1].doubleValue, b.isFinite, v.isFinite else {
                    throw CommandError(code: .bad_params, message: "each point is [beat, value]")
                }
                if !(Double(kind.range.lowerBound)...Double(kind.range.upperBound)).contains(v) { brought += 1 }
                return .init(beat: b, value: Int(v.clamped(to: 0...16383)))
            }
            CommandQuestion.noteLimited("points", count: brought)
            vm.pushUndo()
            vm.setMidiExpressionPoints(points, kind: kind, inClip: id)
            return .object(["id": .string(id.uuidString),
                            "expressions": .array((vm.find(id: id)?.midiExpressions ?? []).map(CommandAdapters.expressionPayload))])
        }

        register("midi.select_expression",
                 summary: "Selects a passage of an expression in a MIDI clip's OPEN piano roll, as tracing it does: the band "
                        + "shows that kind, the notes are let go of, and `edit.copy` / `edit.cut` / `edit.delete` / `edit.paste` "
                        + "act on it. `from` = `to` selects the point there.",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip."),
                          ParamSpec("kind", "string", "bend, pressure, cc<n> or poly<pitch>."),
                          ParamSpec("from", "number", "Start, in beats from the clip."),
                          ParamSpec("to", "number", "End, in beats from the clip.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            _ = try CommandAdapters.requireMIDI(id, in: vm)
            let kind = try expressionKind(p)
            let a = try p.double("from"), b = try p.double("to")
            vm.select(id, additive: false)
            vm.showMidiExpression(kind, inClip: id)
            vm.selectMidiExpression(.init(clipID: id, kind: kind, from: min(a, b), to: max(a, b)))
            guard vm.liveMidiExpressionRange != nil else {
                vm.selectMidiExpression(nil)
                throw CommandError(code: .invalid_state, message: "the piano roll of \(id.uuidString) is not open on screen")
            }
            return CommandAdapters.selectionPayload(vm)
        }

        register("midi.select_curve_points",
                 summary: "Selects points of the notes' own curves (MPE) in a MIDI clip's OPEN piano roll, as the hand does: the "
                        + "piano roll shows that curve and `edit.copy` / `edit.cut` / `edit.paste` act on the points — a paste lays "
                        + "them on the notes selected. Without `points`, all those shown, of the notes selected or of every note. "
                        + "The notes selected stay. Answers `points`.",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip, its MPE on."),
                          ParamSpec("kind", "string", "bend | pressure | timbre."),
                          ParamSpec("points", "array<array>", required: false, "[[note_id, index], …]; empty = none.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let clip = try CommandAdapters.requireMIDI(id, in: vm)
            guard let kind = MidiNoteCurveKind(rawValue: try p.string("kind")) else {
                throw CommandError(code: .bad_params, message: "kind: bend, pressure or timbre")
            }
            let asked = try p.raw["points"]?.arrayValue.map { try $0.map { e -> MidiCurvePointRef in
                guard let a = e.arrayValue, a.count == 2, let n = a[0].stringValue.flatMap(UUID.init(uuidString:)), let i = a[1].doubleValue,
                      let count = clip.midiNotes.first(where: { $0.id == n })?.curves[kind].count, i >= 0, i < Double(count) else {
                    throw CommandError(code: .bad_params, message: "each point is [note_id, index] of a point there is")
                }
                return .init(noteID: n, index: Int(i))
            } }
            vm.select(id, additive: false)
            if vm.shownMidiCurve(of: clip) != kind { vm.showMidiCurve(kind, inClip: id) }
            vm.selectMidiCurvePoints(Set(asked ?? []), kind: kind, inClip: id)
            if asked == nil { vm.selectAllMidiCurvePoints() }
            guard let live = vm.liveMidiCurveSelection else {
                vm.midiCurveSelection = nil
                throw CommandError(code: .invalid_state, message: "MPE is off, or the piano roll of \(id.uuidString) is not open on screen")
            }
            return .object(["id": .string(id.uuidString),
                            "points": .array(live.points.sorted { ($0.noteID.uuidString, $0.index) < ($1.noteID.uuidString, $1.index) }
                                .map { .array([.string($0.noteID.uuidString), .int($0.index)]) })])
        }

        // MARK: the piano roll as a surface of the keyboard (notes' clipboard, @see EditViewModel+MIDINotes)

        register("midi.piano_roll",
                 summary: "Opens or closes a MIDI clip's editor (pure view state, no undo). `place` says where: `clip` = the "
                        + "band under the clip, `dock` = the zone at the bottom of the timeline (it closes the MIDI mapping "
                        + "list there), `window` = its own window (`invalid_state` under --headless). Without it, an editor "
                        + "already open stays where it is and a closed one opens under its clip. One editor at a time in "
                        + "`dock` or `window`. Under the clip, the band is given back to the notes if the automation band "
                        + "held it. Opening another clip's and closing let go of the notes selected; a closed editor is no "
                        + "piano-roll context. Answers `piano_roll_open`, `place` (null when closed) and `focused` (it is "
                        + "the keyboard's context).",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip."),
                          ParamSpec("open", "bool", "true = open, false = close."),
                          ParamSpec("place", "string", required: false, "clip | dock | window.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let clip = try CommandAdapters.requireMIDI(id, in: vm)
            let asked = try p.optionalString("place")
            let place = asked.flatMap(MidiEditorPlace.init)
            guard asked == nil || place != nil else {
                throw CommandError(code: .bad_params, message: "place: clip, dock or window")
            }
            if try p.bool("open") {
                guard vm.showMidiEditor(id, at: place ?? vm.midiEditorPlace(of: clip) ?? .clip) else {
                    throw CommandError(code: .invalid_state, message: "no interface (--headless): the MIDI editor's window cannot open")
                }
            } else {
                // Under the automation band the roll is open but hidden: the content comes back first.
                if clip.pianoRollOpen, clip.automationOpen { vm.setAutomationOpen(id: id, false) }
                vm.closeMidiEditor(id)
            }
            let shown = vm.find(id: id).flatMap { vm.midiEditorPlace(of: $0) }
            return .object(["id": .string(id.uuidString),
                            "piano_roll_open": .bool(shown != nil),
                            "place": shown.map { .string($0.rawValue) } ?? .null,
                            "focused": .bool(vm.focusedPianoRollClipID == id)])
        }

        register("midi.select_notes",
                 summary: "Selects notes of a MIDI clip, as a click on them does: the note selection is "
                        + "REPLACED (empty = none), the clip itself is selected, and when its piano roll "
                        + "is open it becomes the piano-roll context — where ⌘V (`edit.paste`) lands. "
                        + "Answers like `selection.get` (`selected_note_ids`, `focused_midi_clip`).",
                 params: [ParamSpec("id", "uuid", "The MIDI clip that owns the notes."),
                          ParamSpec("note_ids", "array<uuid>", "Notes to select (may be empty).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let clip = try CommandAdapters.requireMIDI(id, in: vm)
            let wanted = Set(try p.uuids("note_ids"))
            let unknown = wanted.subtracting(Set(clip.midiNotes.map(\.id)))
            guard unknown.isEmpty else {
                throw CommandError(code: .not_found, message: "unknown note: \(unknown.first!.uuidString)")
            }
            vm.select(id, additive: false)
            vm.selectedMidiNoteIDs = wanted
            if vm.midiEditorPlace(of: clip) != nil { vm.focusedMidiClipID = id }
            return CommandAdapters.selectionPayload(vm)
        }

        register("midi.focus",
                 summary: "A click on the BACKGROUND of a MIDI clip's open piano roll: the notes selected "
                        + "are let go of, the clip is selected and becomes the piano-roll context (where "
                        + "⌘V pastes notes), the time selection is dropped and, with `time`, the cursor "
                        + "(the caret) goes there. Refused when the piano roll is not open and on screen "
                        + "(see `midi.piano_roll`). Answers like `selection.get`.",
                 params: [ParamSpec("id", "uuid", "Target MIDI clip."),
                          ParamSpec("time", "number", required: false,
                                    "Caret instant, in seconds (default: the cursor where it is).")],
                 undo: .none) { p in
            let session = try CommandContext.shared.requireSession()
            let vm = session.viewModel
            let id = try p.uuid("id")
            let place = vm.midiEditorPlace(of: try CommandAdapters.requireMIDI(id, in: vm))
            guard let place, place != .clip || vm.laneEntries.contains(where: { $0.item.id == id }) else {
                throw CommandError(code: .invalid_state,
                                   message: "the piano roll of \(id.uuidString) is not open on screen")
            }
            vm.selectedMidiNoteIDs = []
            vm.select(id, additive: false)
            vm.focusedMidiClipID = id
            vm.timeSelection = nil
            if let time = try p.optionalDouble("time") { session.seek(to: max(0, time)) }
            return CommandAdapters.selectionPayload(vm)
        }

        #if DEBUG
        // MARK: debug (E0 of plan_groupes_midi.md: engine proof, no production code)

        register("debug.mount_instrument",
                 summary: """
                 DEBUG. Mounts a virtual instrument on the ENGINE side of ANY object (a group included),                  straight through `OBJEngineCore.setInstrument` — the model is NOT touched (no `instruments`                  entry, no undo point, nothing in the project file) and the view-model's guard that keeps an                  instrument off a group's container is bypassed on purpose. It is the experiment of                  `tools/scenario_group_midi_proof.py`: does a MIDI clip placed in a group play through the                  instrument mounted on the group's container? Plugin by `identifier` or `name` (+ `format`),                  as `instrument.set`. Answers `plugin_key` (the engine's key for the instance). Not present                  in Release builds.
                 """,
                 params: [ParamSpec("id", "uuid", "Object whose container receives the instrument."),
                          ParamSpec("identifier", "string", required: false, "Exact identifier."),
                          ParamSpec("name", "string", required: false, "Name, failing an identifier."),
                          ParamSpec("format", "string", required: false, "Format to settle ties.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let engine = try CommandContext.shared.requireEngine()
            let id = try p.uuid("id")
            guard vm.find(id: id) != nil else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            let available = try CommandAdapters.resolvePlugin(p, in: vm)
            let info: [String: Any] = ["pluginKey": UUID().uuidString,
                                       "identifier": available.identifier,
                                       "format": available.formatName,
                                       "name": available.name]
            guard let key = engine.setInstrument(info, forObjectID: id.uuidString, stateXML: nil) else {
                throw CommandError(code: .engine_error,
                                   message: "the engine could not mount '\(available.name)' on \(id.uuidString)")
            }
            return .object(["id": .string(id.uuidString), "plugin_key": .string(key)])
        }

        register("debug.unmount_instrument",
                 summary: "DEBUG. Takes off the instrument `debug.mount_instrument` (or the engine) holds on an object, engine side only. Answers `removed`.",
                 params: [ParamSpec("id", "uuid", "Object whose container loses its instrument.")],
                 undo: .none) { p in
            let engine = try CommandContext.shared.requireEngine()
            let id = try p.uuid("id")
            engine.removeInstrument(forObjectID: id.uuidString)
            return .object(["id": .string(id.uuidString)])
        }

        register("debug.midi_mute",
                 summary: """
                 DEBUG. Whether the engine silences a MIDI object: `engine_muted`, read back from what it plays, and \
                 `found` (false: no MIDI clip under that id). Not present in Release builds.
                 """,
                 params: [ParamSpec("id", "uuid", "MIDI object.")],
                 undo: .none) { p in
            let engine = try CommandContext.shared.requireEngine()
            let id = try p.uuid("id")
            let found = engine.hasMidiClip(forID: id.uuidString)
            return .object(["id": .string(id.uuidString),
                            "found": .bool(found),
                            "engine_muted": .bool(found && engine.isMidiClipMuted(forID: id.uuidString))])
        }

        register("debug.input_host",
                 summary: """
                 DEBUG. Drives the ENGINE's input chains (E8 of plan_groupes_midi.md) directly — the model, the \
                 undo stack and the project file are not touched. `op`: `register_audio` (`host`, `first`, \
                 `count`), `register_midi` (`host`, `device`), `unregister` (`host`), `live` (`host`), \
                 `add_plugin` (`host`, plugin by `identifier`/`name` + `format`: compiles ONE plugin as the whole \
                 FX chain of an audio host; answers `plugin`), `set_instrument` (`host`, plugin as above: mounts \
                 the instrument of a MIDI host; answers `plugin_key`), `midi_monitor` (`device`, `on`; answers \
                 `error` when refused), `monitors` (the MIDI devices heard through a chain). Answers `live` and \
                 `monitors` throughout. Not present in Release builds.
                 """,
                 params: [ParamSpec("op", "string", "See the summary."),
                          ParamSpec("host", "string", required: false, "Host id (any uuid)."),
                          ParamSpec("first", "int", required: false, "First channel of an audio input."),
                          ParamSpec("count", "int", required: false, "1 (mono) or 2 (stereo)."),
                          ParamSpec("device", "string", required: false, "MIDI input id."),
                          ParamSpec("on", "bool", required: false, "midi_monitor."),
                          ParamSpec("identifier", "string", required: false, "Plugin identifier."),
                          ParamSpec("name", "string", required: false, "Plugin name."),
                          ParamSpec("format", "string", required: false, "Plugin format.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let engine = try CommandContext.shared.requireEngine()
            let op = try p.string("op")
            let host = try p.optionalString("host") ?? ""
            var extra: [String: JSONValue] = [:]
            switch op {
            case "register_audio":
                let ok = engine.registerAudioInputHost(host, first: try p.int("first"), count: try p.int("count", or: 1))
                extra["registered"] = .bool(ok)
            case "register_midi":
                extra["registered"] = .bool(engine.registerMidiInputHost(host, device: try p.string("device")))
            case "unregister":
                engine.unregisterInputHost(host)
            case "add_plugin", "set_instrument":
                let available = try CommandAdapters.resolvePlugin(p, in: vm)
                let key = UUID().uuidString
                if op == "set_instrument" {
                    let info: [String: Any] = ["pluginKey": key, "identifier": available.identifier,
                                               "format": available.formatName, "name": available.name]
                    guard let k = engine.setInstrument(info, forObjectID: host, stateXML: nil) else {
                        throw CommandError(code: .engine_error, message: "the engine could not mount the instrument on host \(host)")
                    }
                    extra["plugin_key"] = .string(k)
                } else {
                    let spec: [[String: Any]] = [["id": key, "kind": "plugin", "identifier": available.identifier,
                                                  "format": available.formatName, "name": available.name, "enabled": true]]
                    let failed = engine.compileUserRack(forObjectID: host, tree: spec, sendChains: []) as? [String] ?? []
                    extra["plugin"] = .string(key)
                    extra["failed"] = .array(failed.map { .string($0) })
                }
            case "midi_monitor":
                let why = engine.setMidiInputMonitor(try p.bool("on"), device: try p.string("device"))
                extra["error"] = why.map { .string($0) } ?? .null
            case "live", "monitors":
                break
            default:
                throw CommandError(code: .bad_params, message: "unknown op '\(op)'")
            }
            extra["live"] = .bool(!host.isEmpty && engine.inputHostIsLive(host))
            extra["monitors"] = .array(engine.midiInputMonitors().map { .string($0) })
            return .object(extra)
        }

        register("debug.transport_loop",
                 summary: """
                 DEBUG. Sets the TRANSPORT's loop region and its mode on the view-model — what ⌘L and the \
                 transport bar's button do — since the public API has no door onto it (`transport.state` only \
                 reads it). Playing (outside a recording), the engine follows AT ONCE and the head never moves: \
                 before the region it rolls in, inside it loops at the end, at its end or after it plays straight on. \
                 Under a recording the loop is armed by the playhead tick when playback ENTERS the region. \
                 `enabled: false` switches the mode off. `dragging`: true = a ruler marker is being dragged (the \
                 region is applied all the same, playing); false = the drag ends. Answers `engine_loop` (the engine's \
                 own state of the loop, @see debug.engine_loop). Not present in Release builds.
                 """,
                 params: [ParamSpec("start", "number", required: false, "Region start, seconds."),
                          ParamSpec("end", "number", required: false, "Region end, seconds."),
                          ParamSpec("enabled", "bool", required: false, "Loop mode (default true)."),
                          ParamSpec("dragging", "bool", required: false,
                                    "true: the region moves as a marker being dragged; false: the drag ends after this call.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let session = try CommandContext.shared.requireSession()
            let dragging = try p.optionalBool("dragging")
            if dragging == true { vm.loopRegionDragging = true }
            if p.raw["start"] != nil || p.raw["end"] != nil {
                let a = try p.double("start"), b = try p.double("end")
                guard b > a else { throw CommandError(code: .bad_params, message: "'end' must come after 'start'") }
                vm.loopRegion = a...b
            }
            vm.loopModeEnabled = try p.bool("enabled", or: true)
            if dragging == false { vm.endLoopRegionDrag() }
            return .object(["enabled": .bool(vm.loopModeEnabled),
                            "region": vm.loopRegion.map { .array([.number($0.lowerBound), .number($0.upperBound)]) } ?? .null,
                            "engine_loop": Self.engineLoopJSON(session)])
        }

        register("debug.loop_from_selection",
                 summary: """
                 DEBUG. The real ⌘L: the loop region becomes the time selection (or the selected objects' span) and the \
                 loop mode goes on (`EditViewModel.setLoopRegionFromSelection`). Nothing selected = nothing happens. \
                 Answers like debug.transport_loop. Not present in Release builds.
                 """,
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            let session = try CommandContext.shared.requireSession()
            vm.setLoopRegionFromSelection()
            return .object(["enabled": .bool(vm.loopModeEnabled),
                            "region": vm.loopRegion.map { .array([.number($0.lowerBound), .number($0.upperBound)]) } ?? .null,
                            "engine_loop": Self.engineLoopJSON(session)])
        }

        register("debug.engine_loop",
                 summary: """
                 DEBUG, read-only. The ENGINE's own state of the loop: `transportLooping` (the transport's flag), \
                 `isLooping` / `isRollingIntoLoop` (the play head's), `loopStartSamples` / `loopEndSamples`, \
                 `headSamples` / `headSeconds` (the play head's own position, not the audible one), `sampleRate`, \
                 `transportPlaying`, `hasPlayHead`. Not present in Release builds.
                 """,
                 undo: .none) { _ in
            let session = try CommandContext.shared.requireSession()
            return Self.engineLoopJSON(session)
        }

        register("debug.transport_pause",
                 summary: "DEBUG. ⌥space: pauses playback where it is, or resumes it exactly there. Not present in Release builds.",
                 undo: .none) { _ in
            let session = try CommandContext.shared.requireSession()
            session.togglePause()
            return .object(["playing": .bool(session.isPlaying),
                            "paused_at": session.pausedAt.map { .number($0) } ?? .null])
        }

        register("debug.jump_playhead",
                 summary: "DEBUG. The ⌥-click in the ruler: the cursor AND the playhead go to `seconds`; playing, playback carries on from there. Not present in Release builds.",
                 params: [ParamSpec("seconds", "number", "Target position, seconds.")],
                 undo: .none) { p in
            let session = try CommandContext.shared.requireSession()
            session.jumpPlayhead(to: try p.double("seconds"))
            return .object(["playing": .bool(session.isPlaying)])
        }
        #endif
    }

    #if DEBUG
    /// The engine's own state of the loop, as the debug doors answer it (@see `OBJEngineCore.loopState`).
    @MainActor
    static func engineLoopJSON(_ session: ObjekatSession) -> JSONValue {
        .object(session.engineLoopState().mapValues { JSONValue.number($0) })
    }
    #endif
}
