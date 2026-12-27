import Foundation

// MARK: - Time selection and clipboard

/// A time selection is not a selection of objects: it is a RECTANGLE (range × lanes) that cuts
/// through whatever it crosses. It is the door through which auxes, MIDI clips and groups are
/// created over a range — hence its place here rather than under `selection.*`.
///
/// ⚠️ The lanes are DISPLAY lanes: an open group shifts everything below it.
/// `object.list` returns `display_lane` next to `lane` — the former is the one to aim at.
extension CommandRegistry {

    func registerTimeSelectionCommands() {

        register("timesel.set",
                 summary: "Sets the time selection (range × display lanes).",
                 params: [ParamSpec("start", "number", "Start, in seconds."),
                          ParamSpec("end", "number", "End, in seconds."),
                          ParamSpec("lanes", "array<int>", required: false,
                                    "Display lanes covered (default [0])."),
                          ParamSpec("lane_count", "int", required: false,
                                    "When 'lanes' is absent: how many lanes from 'lane'.") ,
                          ParamSpec("lane", "int", required: false,
                                    "First lane when using 'lane_count' (default 0)."),
                          ParamSpec("all_lanes", "bool", required: false,
                                    "Every OBJECT lane the timeline has (automation rows left out) "
                                  + "— what a drag in the time ruler traces. Wins over 'lanes'."),
                          ParamSpec("from_ruler", "bool", required: false,
                                    "Writes the selection AS the ruler drag does (time or BPM half of "
                                  + "the ruler): every object lane, and the ruler origin set — so a "
                                  + "`timesel.ripple_delete` also carries the marker band's marks — "
                                  + "and the selected marks (markers, regions, comments) are let go "
                                  + "of. Implies 'all_lanes'."),
                          ParamSpec("select_objects", "bool", required: false,
                                    "Also what the hand's RELEASE does — the objects AND the comments "
                                  + "the range encloses are selected (`selection.get` → `ids`, "
                                  + "`comment_ids`); with 'from_ruler' it is the ruler's release, "
                                  + "without it the canvas's rubber band. ('from_ruler' alone "
                                  + "already lets go of the selected marks, as the hand does.)")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let start = max(0, try p.double("start"))
            let end = try p.double("end")
            guard end > start else {
                throw CommandError(code: .bad_params, message: "'end' must come after 'start'")
            }
            let fromRuler = try p.bool("from_ruler", or: false)
            let allLanes = try p.bool("all_lanes", or: false)
            var lanes = Set<Int>()
            if fromRuler || allLanes {
                lanes = vm.allObjectLanes()
            } else if p.raw["lanes"] != nil {
                for value in try p.array("lanes") {
                    guard let lane = value.intValue else {
                        throw CommandError(code: .bad_params, message: "'lanes': a list of integers was expected")
                    }
                    lanes.insert(max(0, lane))
                }
            } else {
                let first = max(0, try p.int("lane", or: 0))
                let count = max(1, try p.int("lane_count", or: 1))
                lanes = Set(first..<(first + count))
            }
            guard !lanes.isEmpty else {
                throw CommandError(code: .bad_params, message: "no lane")
            }
            if fromRuler, try p.bool("select_objects", or: false) {
                vm.commitRulerSelection(TimeSelection(timeRange: start...end, lanes: lanes))
            } else if fromRuler {
                vm.setTimeSelectionFromRuler(TimeSelection(timeRange: start...end, lanes: lanes))
            } else {
                let sel = TimeSelection(timeRange: start...end, lanes: lanes)
                vm.timeSelection = sel
                // The rubber band's release (@see TimelineView+DragHandler): the same rule.
                if try p.bool("select_objects", or: false) { vm.selectObjectsInDisplayLanes(sel) }
            }
            return CommandAdapters.selectionPayload(vm)
        }

        register("timesel.clear", summary: "Clears the time selection (the objects stay selected).") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            vm.timeSelection = nil
            return CommandAdapters.selectionPayload(vm)
        }

        register("timesel.snap_probe",
                 summary: "Asks the SNAP what a time selection carried by the hand would land on, "
                        + "and touches nothing (no move, no undo, no selection change). `dt` is the "
                        + "travel the hand asks for; the answer is the travel the drag would APPLY "
                        + "(`dt`), where the guide line would stand (`guide_time`), whether it landed "
                        + "on a real mark (`on_target`, the yellow guide), which edge decided "
                        + "(`edge`: start | end) and whether the wall at "
                        + "zero stopped it (`clamped`), plus the range's bounds after the travel "
                        + "(`start`, `end`). Precedence: a real mark (an edge, a marker, a region's "
                        + "bound — the grid is NOT one) within 8 px of the range's START, or of its "
                        + "END (nearer wins, a tie goes to the start = the caret); else the grid, on "
                        + "the range's bounds. The edges of the object grabbed are never a reference. "
                        + "The range itself stops at zero, whatever objects lie later. "
                        + "Without `copy` the scraps a cut leaves at the two bounds (and the objects "
                        + "the range crosses) are kept out of the targets, as the drag does; with "
                        + "`copy` (⌥) the originals stay in place and ARE targets.",
                 params: [ParamSpec("dt", "number", "The travel the hand asks for, in seconds."),
                          ParamSpec("copy", "bool", required: false,
                                    "⌥: the range is COPIED, the originals stay and are targets "
                                  + "(default false)."),
                          ParamSpec("snap", "bool", required: false,
                                    "Snap on or off for the probe (default true; ⌘ is neutralised).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard let sel = vm.timeSelection else {
                throw CommandError(code: .invalid_state, message: "no time selection")
            }
            let lo = sel.timeRange.lowerBound
            let hi = sel.timeRange.upperBound
            let rawDt = try p.double("dt")
            let copy = try p.bool("copy", or: false)
            var excluded: Set<UUID> = []
            if !copy {
                // Everything the range crosses is either carried or cut into scraps; both are kept
                // out, which is what the drag's `selectionMoveExcluded` does with the real pieces.
                let crossed = Set(vm.laneEntries.filter { e in
                    sel.lanes.contains(e.displayLane)
                        && e.absStart < hi && e.absStart + e.item.duration > lo
                }.map(\.item.id))
                excluded = vm.selectionMoveExcluded(range: sel.timeRange, lanes: sel.lanes, moved: crossed)
            }
            let snap = try p.bool("snap", or: true)
            var r = SelectionMoveSnap.Result(dt: rawDt, guideTime: lo + rawDt, onTarget: false,
                                             edge: .start, clamped: false)
            CommandAdapters.withSnapping(snap, vm) {
                r = vm.snappedSelectionMove(range: sel.timeRange, rawDt: rawDt, excluding: excluded)
            }
            return .object(["dt": .number(r.dt),
                            "guide_time": .number(r.guideTime),
                            "on_target": .bool(r.onTarget),
                            "edge": .string(r.edge.rawValue),
                            "clamped": .bool(r.clamped),
                            "start": .number(lo + r.dt),
                            "end": .number(hi + r.dt)])
        }

        register("selection.context_click",
                 summary: "Plays the DECISION of a right click, minus the menu itself "
                        + "(`ContextMenuPlan`, the same code the timeline's monitor runs). With `id`: "
                        + "a click on that object — `zone`: `time` (the upper half of the block) or "
                        + "`body` (the lower half, the default); `time` is the instant of the point "
                        + "(default: the middle of the object), and the point's lane is the object's "
                        + "own display lane. Without `id`: a click on an EMPTY lane — `lane` (the "
                        + "display row) and `time` are then required, and the caller states that no "
                        + "object lies under the point. Answers `layout` (`range_annotations_menu` "
                        + "when the point lies inside the time selection on the UPPER half of an "
                        + "object's block — the object marker and the comment alone, as ever — "
                        + "`range_object_menu` when it lies inside the time selection on the LOWER "
                        + "half — the object's own menu applied to the ZONE, no marker and no "
                        + "comment — `range_menu` when it lands on an "
                        + "empty lane while a time selection exists ANYWHERE, inside it or not — "
                        + "today's menu — `group_selection_menu` "
                        + "when it lands on an empty lane with NO time selection while clips (not "
                        + "consolidated instances) are selected: 'Group the selection' alone, "
                        + "`object_time_menu` | "
                        + "`object_body_menu` | `nothing`, i.e. no menu and the event goes on to the "
                        + "views), whether the click `selects_object`, whether the object marker "
                        + "(`offers_object_marker`) and the comment (`offers_comment`) are offered, "
                        + "`applied`, the `scope` the entries apply to (`zone` | `objects` | `none`) and the "
                        + "`entries` the menu would list (`action` machine name, `title`, `enabled`, to "
                        + "feed `selection.context_action`). With `apply` (the default) a click that selects does it "
                        + "now, exactly as the monitor does before building the menu: the time "
                        + "selection is cleared, the object becomes the selection and the cursor "
                        + "goes to its start — unless it is ALREADY selected, in which case nothing "
                        + "at all changes (the multiple selection is kept). The upper half, a click "
                        + "inside the range and a click on an empty lane never select. `apply: false` "
                        + "only asks.",
                 params: [ParamSpec("id", "uuid", required: false,
                                    "The object under the point; omit it for an empty lane."),
                          ParamSpec("zone", "string", required: false,
                                    "time | body (default body); ignored without `id`."),
                          ParamSpec("lane", "int", required: false,
                                    "The point's display row; required without `id`, ignored with it."),
                          ParamSpec("time", "number", required: false,
                                    "The point's instant in seconds (default with `id`: the object's "
                                    + "middle; required without)."),
                          ParamSpec("apply", "bool", required: false,
                                    "Perform the selection the click makes (default true).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let entry: LaneEntry?
            let zone: ContextMenuPlan.BlockZone?
            let lane: Int
            let time: Double
            if let id = try p.optionalUUID("id") {
                guard let e = vm.laneEntries.first(where: { $0.item.id == id }) else {
                    throw CommandError(code: .not_found, message: "unknown or hidden object: \(id.uuidString)")
                }
                entry = e
                switch try p.string("zone", or: "body") {
                case "time": zone = .time
                case "body": zone = .body
                default:
                    throw CommandError(code: .bad_params, message: "'zone': time or body")
                }
                lane = e.displayLane
                time = max(0, try p.optionalDouble("time") ?? (e.absStart + e.item.duration / 2))
            } else {
                entry = nil
                zone = nil
                lane = try p.int("lane")
                time = max(0, try p.double("time"))
            }
            let plan = vm.contextClickPlan(objectID: entry?.item.id, displayLane: lane,
                                           time: time, zone: zone)
            var applied = false
            if try p.bool("apply", or: true), plan.selectsObject, let entry {
                vm.selectForContextClick(entry, isPlaying: vm.isTransportPlaying,
                                         onMoveCursor: { vm.cursorPosition = max(0, $0) })
                applied = true
            }
            let layout: String
            switch plan.layout {
            case .rangeMenu: layout = "range_menu"
            case .rangeAnnotationsMenu: layout = "range_annotations_menu"
            case .rangeObjectMenu: layout = "range_object_menu"
            case .objectTimeMenu: layout = "object_time_menu"
            case .objectBodyMenu: layout = "object_body_menu"
            case .groupSelectionMenu: layout = "group_selection_menu"
            case .nothing: layout = "nothing"
            }
            // What the menu would OFFER, read off the same list the AppKit menu is built from
            // (`objectMenuEntries`), in the scope the layout implies: the ZONE for the range's
            // menus, the selection for the others. The layouts that offer no object entry (the
            // upper half of a block, `nothing`) answer an empty list.
            let scope = CommandRegistry.contextMenuScope(for: plan.layout, vm: vm)
            let entries = scope.map { vm.objectMenuEntries(clicked: entry, scope: $0) } ?? []
            return .object(["layout": .string(layout),
                            "selects_object": .bool(plan.selectsObject),
                            "offers_object_marker": .bool(plan.offersObjectMarker),
                            "offers_comment": .bool(plan.offersComment),
                            "applied": .bool(applied),
                            "scope": .string(scope.map { $0.isZone ? "zone" : "objects" } ?? "none"),
                            "entries": .array(entries.map { CommandRegistry.entryJSON($0) }),
                            "selection": CommandAdapters.selectionPayload(vm)])
        }

        register("selection.context_action",
                 summary: "Performs an entry of the OBJECT menu, by its machine name "
                        + "(`selection.context_click` lists them in `entries`: `disband_group`, "
                        + "`consolidate_group`, `consolidate_clip`, `consolidate_linked`, "
                        + "`consolidate_each`, `deconsolidate`, `group_selection`, `heal_groups`, `create_aux`, "
                        + "`create_midi_clip`, `set_color`, `run_script`). `id` is "
                        + "the object the click lands on (omit it for an empty lane). The scope is "
                        + "the SELECTION by default — the object clicked is selected first when it "
                        + "is not part of it, exactly as the right click does — or, with "
                        + "`apply_to_zone`, the TIME SELECTION: the objects are isolated on its "
                        + "bounds and the action applies to the pieces inside the range and "
                        + "nothing else (then the selection is those pieces). In zone scope "
                        + "dissolve / deconsolidate / colour are ONE undo step; "
                        + "consolidating and scripts isolate with an undo step of their own, then "
                        + "act (two steps). `args`: `color_hex` (\"#RRGGBB\") or `color_index` (int, or null = the stem's) "
                        + "for `set_color`; `plugin` (the script's name) and `entry` (its index, "
                        + "default 0) for `run_script`. `dry_run` checks that the entry is "
                        + "offered and says what it WOULD apply to (`target_ids`: the objects the "
                        + "range crosses, `needs_isolation`) without touching anything. "
                        + "`consolidate_each` answers at once (`async: true`): the renders go on "
                        + "in the background (`consolidate.state`).",
                 params: [ParamSpec("action", "string", "The entry's machine name."),
                          ParamSpec("id", "uuid", required: false,
                                    "The object under the click; omit it for an empty lane."),
                          ParamSpec("args", "object", required: false,
                                    "`color_hex`, `color_index`, or `plugin` / `entry` (see above)."),
                          ParamSpec("apply_to_zone", "bool", required: false,
                                    "Apply to the time selection instead of the selection."),
                          ParamSpec("dry_run", "bool", required: false,
                                    "Only check and describe (default false).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            var entry: LaneEntry? = nil
            if let id = try p.optionalUUID("id") {
                guard let e = vm.laneEntries.first(where: { $0.item.id == id }) else {
                    throw CommandError(code: .not_found, message: "unknown or hidden object: \(id.uuidString)")
                }
                entry = e
            }
            let dry = try p.bool("dry_run", or: false)
            let scope: ObjectActionScope
            if try p.bool("apply_to_zone", or: false) {
                guard let sel = vm.timeSelection else {
                    throw CommandError(code: .invalid_state, message: "no time selection")
                }
                scope = .zone(sel)
            } else if let entry, !vm.selectedIDs.contains(entry.item.id) {
                if !dry {
                    vm.selectForContextClick(entry, isPlaying: vm.isTransportPlaying,
                                             onMoveCursor: { vm.cursorPosition = max(0, $0) })
                }
                scope = .objects(dry ? [entry.item.id] : vm.selectedIDs)
            } else {
                scope = .objects(vm.selectedIDs)
            }

            let name = try p.string("action")
            let args = p.raw["args"]?.objectValue ?? [:]
            let entries = vm.objectMenuEntries(clicked: entry, scope: scope)
            @MainActor func matches(_ e: ObjectMenuEntry) -> Bool {
                guard e.action.apiName == name else { return false }
                if case .runExtension(let pluginID, let index) = e.action {
                    let plugin = ExtensionRegistry.shared.plugins.first { $0.id == pluginID }
                    if let want = args["plugin"]?.stringValue, plugin?.displayName != want { return false }
                    return index == (args["entry"]?.intValue ?? 0)
                }
                return true
            }
            guard let chosen = entries.first(where: matches) else {
                throw CommandError(code: .invalid_state,
                                   message: "action not offered here: \(name)",
                                   details: .object(["offered": .array(entries.map { CommandRegistry.entryJSON($0) })]))
            }
            guard chosen.isEnabled else {
                throw CommandError(code: .invalid_state, message: "action is greyed out: \(name)")
            }
            var action = chosen.action
            if case .setColor = action {
                let raw = args["color_index"]
                let rawHex = args["color_hex"]
                if let hexText = rawHex, hexText != .null {
                    guard let text = hexText.stringValue, let rgb = ObjectColorChoice.parse(text) else {
                        throw CommandError(code: .bad_params, message: "'args.color_hex': \"#RRGGBB\", or null")
                    }
                    action = .setColor(.hex(rgb))
                } else if raw == nil || raw == .null { action = .setColor(nil) }
                else if let i = raw?.intValue, i >= 0, i < ObjectColorPalette.palette.count {
                    action = .setColor(.index(i))
                } else {
                    throw CommandError(code: .bad_params, message: "'args.color_index': an index of the palette, or null")
                }
            }

            var payload: [String: JSONValue] = [
                "action": .string(name),
                "scope": .string(scope.isZone ? "zone" : "objects"),
            ]
            if case .zone(let sel) = scope {
                payload["target_ids"] = .array(vm.timeSelectionTargets(sel).map { .string($0.item.id.uuidString) })
                payload["needs_isolation"] = .bool(vm.timeSelectionNeedsIsolation(sel))
            } else if case .objects(let ids) = scope {
                payload["target_ids"] = .array(ids.map { .string($0.uuidString) })
            }
            if dry {
                payload["dry_run"] = .bool(true)
                return .object(payload)
            }
            if action == .consolidateEach {
                Task { @MainActor in
                    await vm.performObjectMenuAction(action, clickedID: entry?.item.id, scope: scope)
                }
                payload["async"] = .bool(true)
            } else {
                await vm.performObjectMenuAction(action, clickedID: entry?.item.id, scope: scope)
            }
            payload["selection"] = CommandAdapters.selectionPayload(vm)
            return .object(payload)
        }

        register("selection.click",
                 summary: "Plays the LEFT CLICK of the select tool on the lanes — the very code the "
                        + "timeline runs (`EditViewModel.handleLaneClick`), for a top-level object "
                        + "and for a child of an open group alike (there is ONE rule, whatever the "
                        + "depth). With `id`: a click on that object — `zone`: `time` (the upper "
                        + "half of the block) or `body` (the lower half, the default); `time` is the "
                        + "instant of the point (default: the middle of the object) and the point's "
                        + "lane is the object's own display lane. Without `id`: a click on an EMPTY "
                        + "lane — `lane` (the display row) and `time` are then required. `shift`, "
                        + "`cmd` (⌘) and `option` (⌥, with `double`) are the modifiers held. "
                        + "`double` is a double click (open/close a consolidated object, a piano "
                        + "roll, an automation band, unfold a group). On time (the upper half, or an "
                        + "empty lane) a plain click lays the caret and ⇧ / ⌘ trace or grow a time "
                        + "selection; on the BODY ⇧ extends the object selection over the "
                        + "rectangle lanes × time and ⌘ toggles the object (the cursor following "
                        + "the earliest selected start). `time` is taken LITERALLY unless `snap` is "
                        + "true (then the project's snap applies, as under the hand). Answers the "
                        + "selection.",
                 params: [ParamSpec("id", "uuid", required: false,
                                    "The object under the point; omit it for an empty lane."),
                          ParamSpec("zone", "string", required: false,
                                    "time | body (default body); ignored without `id`."),
                          ParamSpec("lane", "int", required: false,
                                    "The point's display row; required without `id`, ignored with it."),
                          ParamSpec("time", "number", required: false,
                                    "The point's instant in seconds (default with `id`: the object's "
                                  + "middle; required without)."),
                          ParamSpec("shift", "bool", required: false, "⇧ held (default false)."),
                          ParamSpec("cmd", "bool", required: false, "⌘ held (default false)."),
                          ParamSpec("option", "bool", required: false,
                                    "⌥ held (default false); only read with `double`."),
                          ParamSpec("double", "bool", required: false,
                                    "A double click (default false)."),
                          ParamSpec("snap", "bool", required: false,
                                    "Snap the instant to the grid as the hand would (default false).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let hit: LaneClickHit
            if let id = try p.optionalUUID("id") {
                guard let e = vm.laneEntries.first(where: { $0.item.id == id }) else {
                    throw CommandError(code: .not_found, message: "unknown or hidden object: \(id.uuidString)")
                }
                let zone: ContextMenuPlan.BlockZone
                switch try p.string("zone", or: "body") {
                case "time": zone = .time
                case "body": zone = .body
                default:
                    throw CommandError(code: .bad_params, message: "'zone': time or body")
                }
                hit = LaneClickHit(entry: e, zone: zone, lane: e.displayLane,
                                   time: max(0, try p.optionalDouble("time")
                                                 ?? (e.absStart + e.item.duration / 2)))
            } else {
                hit = LaneClickHit(entry: nil, zone: nil, lane: max(0, try p.int("lane")),
                                   time: max(0, try p.double("time")))
            }
            let shift = try p.bool("shift", or: false)
            let cmd = try p.bool("cmd", or: false)
            let option = try p.bool("option", or: false)
            let double = try p.bool("double", or: false)
            let snap = try p.bool("snap", or: false)
            CommandAdapters.withSnapping(snap, vm) {
                vm.handleLaneClick(hit, shift: shift, cmd: cmd, option: option,
                                   isDoubleTap: double, isPlaying: vm.isTransportPlaying,
                                   onMoveCursor: { vm.cursorPosition = max(0, $0) })
            }
            return CommandAdapters.selectionPayload(vm)
        }

        register("timesel.step_lane",
                 summary: "Slides the TIME SELECTION one displayed row up or down, keeping its span "
                        + "of time and its height — the traced passage travels, the matter does not: "
                        + "nothing changes lane and nothing sounds different (it is what the bare "
                        + "↑ / ↓ arrows do). With OBJECTS selected and no range traced, the frame "
                        + "they fill is adopted and travels instead, the objects being deselected. "
                        + "An empty row is a row like any other here. At the two ends — row 0, and "
                        + "the last row the timeline draws — nothing moves and the selection is kept.",
                 params: [ParamSpec("by", "int", "-1 = one row up, +1 = one row down.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard vm.timeSelection != nil || vm.selectedObjectsFrame() != nil else {
                throw CommandError(code: .invalid_state, message: "no time selection and no object selected")
            }
            let moved = vm.stepTimeSelectionLanes(by: try p.int("by"))
            guard case .object(var payload) = CommandAdapters.selectionPayload(vm) else {
                return CommandAdapters.selectionPayload(vm)
            }
            // False at an end: the selection stays exactly where it was rather than being clipped.
            payload["moved"] = .bool(moved)
            return .object(payload)
        }

        register("caret.set",
                 summary: "Lays the INSERTION CARET on a display row — what a plain click in an "
                        + "empty part of the timeline does: the selections are let go of, and it is "
                        + "from there that a paste lands and that the bare arrows then walk. "
                        + "'time' moves the cursor with it, the cursor being the caret's instant.",
                 params: [ParamSpec("lane", "int", "Display row."),
                          ParamSpec("time", "number", required: false,
                                    "Instant, in seconds (default: the cursor where it is).")],
                 undo: .none) { p in
            let session = try CommandContext.shared.requireSession()
            let vm = session.viewModel
            let lane = max(0, try p.int("lane"))
            if p.raw["time"] != nil { session.seek(to: max(0, try p.double("time"))) }
            vm.clearSelection()
            // A click in the timeline leaves the piano-roll context, and the notes selected there
            // (@see TimelineView+TapHandler): ⌘V then pastes objects.
            vm.focusedMidiClipID = nil
            vm.selectedMidiNoteIDs = []
            vm.caretLane = lane
            // A plain click lays the ⇧-extension origin at the same point (@see the tap handler).
            vm.timeSelectionOrigin = (lane: lane, time: vm.cursorPosition)
            return CommandAdapters.selectionPayload(vm)
        }

        register("caret.step_lane",
                 summary: "Moves the INSERTION CARET one displayed row up or down — what the bare "
                        + "↑ / ↓ arrows do when NOTHING is selected, a click alone having laid a "
                        + "point of insertion. Nothing is modified and no undo is pushed. An empty "
                        + "row is a row like any other, and at the two ends — row 0, and the last "
                        + "row the timeline draws — the caret stays where it is. With a range "
                        + "traced or objects selected the arrows belong to `timesel.step_lane`, "
                        + "which is the state this command refuses.",
                 params: [ParamSpec("by", "int", "-1 = one row up, +1 = one row down.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard vm.caretLane != nil else {
                throw CommandError(code: .invalid_state, message: "no caret laid")
            }
            guard vm.timeSelection == nil, vm.selectedIDs.isEmpty else {
                throw CommandError(code: .invalid_state,
                                   message: "a selection holds the arrows: see timesel.step_lane")
            }
            let moved = vm.stepCaretLane(by: try p.int("by"))
            guard case .object(var payload) = CommandAdapters.selectionPayload(vm) else {
                return CommandAdapters.selectionPayload(vm)
            }
            // False at an end: the caret stays exactly on the row it was on.
            payload["moved"] = .bool(moved)
            return .object(payload)
        }

        register("timesel.copy",
                 summary: "Copies the content of the time selection to the clipboard: the objects "
                        + "(`copied`) and the free comments that start in the zone (`comments`).") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            guard vm.timeSelection != nil else {
                throw CommandError(code: .invalid_state, message: "no time selection")
            }
            vm.copyTimeSelection()
            return .object(["copied": .int(vm.clipboard?.clips.count ?? 0),
                            "comments": .int(vm.clipboard?.comments.count ?? 0)])
        }

        register("timesel.cut",
                 summary: "Cuts the content of the time selection (copy, then delete). A hole pierced inside an object that mappings are aimed at asks, or takes `mapping_on_cut`.",
                 params: [CommandRegistry.mappingOnCutSpec],
                 // `deleteTimeSelection` pushes its own undo, and `cutTimeSelection` calls it.
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard vm.timeSelection != nil else {
                throw CommandError(code: .invalid_state, message: "no time selection")
            }
            let onCut = try CommandRegistry.mappingOnCut(from: p)
            vm.cutTimeSelection(mappingOnCut: onCut)
            var answer: [String: JSONValue] = ["copied": .int(vm.clipboard?.clips.count ?? 0),
                                               "comments": .int(vm.clipboard?.comments.count ?? 0)]
            answer.merge(CommandRegistry.mappingCutJSON(vm)) { a, _ in a }
            return .object(answer)
        }

        register("timesel.delete",
                 summary: "Deletes the content of the time selection (without going through the clipboard). A hole pierced inside an object that mappings are aimed at asks, or takes `mapping_on_cut`.",
                 params: [CommandRegistry.mappingOnCutSpec],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard vm.timeSelection != nil else {
                throw CommandError(code: .invalid_state, message: "no time selection")
            }
            let before = vm.laneEntries.count
            let commentsBefore = vm.allComments.count
            let onCut = try CommandRegistry.mappingOnCut(from: p)
            vm.deleteTimeSelection(mappingOnCut: onCut)
            var answer: [String: JSONValue] = ["objects_before": .int(before),
                                               "objects_after": .int(vm.laneEntries.count),
                                               "comments_before": .int(commentsBefore),
                                               "comments_after": .int(vm.allComments.count)]
            answer.merge(CommandRegistry.mappingCutJSON(vm)) { a, _ in a }
            return .object(answer)
        }

        register("timesel.ripple_delete",
                 summary: "Deletes the time selection AND closes the gap: what follows slides back, "
                        + "on the SELECTED lanes only, bounded by the container (a group ripples alone, "
                        + "the outside does not move; the container's window shrinks only if every one "
                        + "of its lanes was selected). A selection traced in the RULER "
                        + "(`timesel.set from_ruler`) also ripples the marker band and the playback loop: marks after "
                        + "the range slide back, points inside it go, regions and the loop lose the overlap "
                        + "(`markers_follow`). An object that mappings are aimed at and the passage cuts in two asks, or takes `mapping_on_cut`.",
                 params: [CommandRegistry.mappingOnCutSpec, CommandRegistry.joinGroupsSpec],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard let sel = vm.timeSelection else {
                throw CommandError(code: .invalid_state, message: "no time selection")
            }
            let container = vm.rippleContainerID(forLanes: sel.lanes)
            let marksFollow = vm.timeSelectionFromRuler && container == nil
            let before = vm.laneEntries.count
            let onCut = try CommandRegistry.mappingOnCut(from: p)
            vm.rippleDeleteTimeSelection(mappingOnCut: onCut, joinGroups: try CommandRegistry.joinGroups(from: p))
            var answer: [String: JSONValue] = ["objects_before": .int(before),
                                               "objects_after": .int(vm.laneEntries.count),
                                               "markers_follow": .bool(marksFollow),
                                               "closed": .number(sel.timeRange.upperBound - sel.timeRange.lowerBound),
                                               "container": container.map { .string($0.uuidString) } ?? .null]
            answer.merge(CommandRegistry.mappingCutJSON(vm)) { a, _ in a }
            return .object(answer)
        }

        register("timesel.insert_time",
                 summary: "Opens a blank the length of the time selection at its START: what "
                        + "straddles that instant is cut there (a group in depth), and what stands "
                        + "after it slides forward, on the SELECTED lanes only, bounded by the "
                        + "container (the container's window grows only if every one of its lanes "
                        + "was selected). Infinite buses are neither cut nor moved: their curves take "
                        + "the blank and their finite children slide. A selection traced in the RULER "
                        + "(`timesel.set from_ruler`) also opens the blank in the marker band, the "
                        + "timeline's comments and the playback loop (`markers_follow`). One undo "
                        + "step; afterwards the selection is the blank, the caret at its start and "
                        + "nothing else selected. `invalid_state` if there is no selection, if it "
                        + "is refused (a consolidated object open for editing, a looping container) "
                        + "or if nothing moved.",
                 params: [CommandRegistry.joinGroupsSpec],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard let sel = vm.timeSelection else {
                throw CommandError(code: .invalid_state, message: "no time selection")
            }
            guard let report = vm.insertTimeAtTimeSelection(joinGroups: try CommandRegistry.joinGroups(from: p)) else {
                throw CommandError(code: .invalid_state, message: "nothing to insert time into")
            }
            return .object(["inserted": .number(sel.timeRange.upperBound - sel.timeRange.lowerBound),
                            "cut_count": .int(report.outcome.cut),
                            "shifted_count": .int(report.outcome.shifted),
                            "markers_follow": .bool(report.marksFollow),
                            "joined": .array(report.outcome.joined.map { .string($0.uuidString) }),
                            "container": report.container.map { .string($0.uuidString) } ?? .null])
        }

        register("timesel.duplicate_time",
                 summary: "Duplicate time (⌥⌘D): the zone is copied right after itself and "
                        + "everything after it is pushed further by its length — insert time at the "
                        + "zone's end, then ⌘D into the blank, one undo step. The copy is left "
                        + "selected (the ruler's if the zone was). Without a zone, the selected objects "
                        + "(or `ids`) are duplicated and what follows them on their rows is pushed. "
                        + "`invalid_state` if there is nothing selected, if it is refused or if nothing changed.",
                 params: [ParamSpec("ids", "array<uuid>", required: false, "Objects to duplicate instead of the zone."),
                          CommandRegistry.joinGroupsSpec, CommandRegistry.copiedPluginsSpec],
                 undo: .handled) { p in
            try CommandRegistry.checkCopiedPlugins(p)
            let vm = try CommandContext.shared.requireViewModel()
            if p.raw["ids"] != nil {
                vm.timeSelection = nil
                vm.selectIDs(Set(try CommandAdapters.existingIDs(try p.uuids("ids"), in: vm)))
            }
            guard let sel = vm.timeSelection else {
                guard vm.duplicateSelectedInserting(joinGroups: try CommandRegistry.joinGroups(from: p)) else {
                    throw CommandError(code: .invalid_state, message: "nothing to duplicate")
                }
                return .object(["ids": .array(vm.selectedIDs.map { .string($0.uuidString) })])
            }
            guard vm.duplicateTimeSelectionInserting(joinGroups: try CommandRegistry.joinGroups(from: p)) else {
                throw CommandError(code: .invalid_state, message: "nothing to duplicate")
            }
            return .object(["duplicated": .number(sel.timeRange.upperBound - sel.timeRange.lowerBound)])
        }

        register("timesel.group",
                 summary: "Groups the content of the time selection (objects that straddle it are cut).",
                 params: [Self.newGroupStemParam],
                 undo: .handled) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            guard let selection = vm.timeSelection else {
                throw CommandError(code: .invalid_state, message: "no time selection")
            }
            let before = Set(vm.laneEntries.map(\.item.id))
            vm.createGroupFromTimeSelection(selection)
            // The new group is left alone selected. Read from the selection, not from "the first new
            // group": a group the zone cuts gives new groups too (its right-hand pieces).
            let created = vm.selectedIDs.count == 1 ? vm.selectedIDs.first : nil
            guard let groupID = created.flatMap({ id in
                (!before.contains(id) && vm.find(id: id)?.isGroup == true) ? id : nil
            }) else {
                throw CommandError(code: .invalid_state, message: "no group created")
            }
            return .object(["id": .string(groupID.uuidString)])
        }

        register("timesel.heal",
                 summary: "Joins the objects the time selection straddles: those the range crosses on "
                        + "its lanes whose JUNCTION (the whole gap between two, if there is one) the range "
                        + "covers, by the rules of `group.heal`. What has no partner there is left alone. "
                        + "Refused with `invalid_state` if nothing there can be joined.",
                 undo: .handled) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            guard let sel = vm.timeSelection else {
                throw CommandError(code: .invalid_state, message: "no time selection")
            }
            return try CommandRegistry.healResult(vm.healGroups(inZone: sel))
        }

        #if DEBUG
        register("debug.timesel_translate",
                 summary: """
                 DEBUG. The take and the release of a ZONE carried by the hand, with no mouse: the very \
                 functions the drag handler calls (`beginTimeSelectionTranslate` then \
                 `commitTimeSelectionTranslate`). The zone takes its objects (cut at the bounds, or copied \
                 under `alt`) and the free comments it overlaps (cut at the bounds too) — a zone that holds comments only \
                 is carried like any other; a zone that takes nothing is refused with `invalid_state` \
                 and leaves no undo point. `dt` seconds and `dl` display rows (no snap; the floor at 0 \
                 holds). The zone's range follows. Answers `ids` (the objects now selected) and \
                 `comment_ids` (the comments at the target, the copies' under `alt`). One undo point. \
                 Not present in Release builds.
                 """,
                 params: [ParamSpec("dt", "double", required: false, "Time travel in seconds (default 0)."),
                          ParamSpec("dl", "int", required: false, "Vertical travel in DISPLAY rows (default 0)."),
                          ParamSpec("alt", "bool", required: false, "⌥ copy instead of a move."),
                          ParamSpec("grab_lane", "int", required: false, "Row the hand holds (default: the zone's first)."),
                          ParamSpec("grab_time", "double", required: false, "Instant the hand holds (default: the zone's start).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard let sel = vm.timeSelection else {
                throw CommandError(code: .invalid_state, message: "no time selection")
            }
            let alt = try p.bool("alt", or: false)
            guard let plan = vm.beginTimeSelectionTranslate(
                sel, alt: alt,
                grabDisplayLane: try p.int("grab_lane", or: sel.lanes.min() ?? 0),
                grabTime: try p.double("grab_time", or: sel.timeRange.lowerBound)) else {
                throw CommandError(code: .invalid_state, message: "the zone takes nothing")
            }
            var dl = try p.int("dl", or: 0)
            if let top = (plan.anchors.values.map(\.lane) + plan.carried.map(\.lane)).min() { dl = max(dl, -top) }
            let dt = ZeroFloor.clampedDelta(
                startsAt: plan.anchors.values.map(\.start) + plan.carried.map(\.startTime),
                proposedDelta: try p.double("dt", or: 0))
            let laid = vm.commitTimeSelectionTranslate(plan, dt: dt, dl: dl)
            vm.timeSelection = TimeSelection(
                timeRange: (sel.timeRange.lowerBound + dt)...(sel.timeRange.upperBound + dt),
                lanes: Set(sel.lanes.map { $0 + dl }))
            return .object(["ids": .array(vm.selectedIDs.map { .string($0.uuidString) }),
                            "comment_ids": .array(laid.map { .string($0.uuidString) })])
        }
        #endif

        // MARK: clipboard

        register("clipboard.copy",
                 summary: "Copies the selection (objects and comments) to the clipboard.") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            guard !vm.selectedIDs.isEmpty || !vm.selectedCommentIDs.isEmpty else {
                throw CommandError(code: .invalid_state, message: "nothing selected")
            }
            vm.copySelected()
            return .object(["copied": .int(vm.clipboard?.clips.count ?? 0),
                            "comments": .int(vm.clipboard?.comments.count ?? 0)])
        }

        register("clipboard.cut",
                 summary: "Cuts the selection (objects and comments) to the clipboard.",
                 undo: .bus) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            guard !vm.selectedIDs.isEmpty || !vm.selectedCommentIDs.isEmpty else {
                throw CommandError(code: .invalid_state, message: "nothing selected")
            }
            vm.cutSelected()
            return .object(["cut": .int(vm.clipboard?.clips.count ?? 0),
                            "comments": .int(vm.clipboard?.comments.count ?? 0)])
        }

        register("clipboard.paste",
                 summary: "Pastes the clipboard: at the time selection if there is one, at the playhead otherwise.",
                 params: [CommandRegistry.copiedPluginsSpec],
                 undo: .bus) { p in
            try CommandRegistry.checkCopiedPlugins(p)
            let vm = try CommandContext.shared.requireViewModel()
            guard vm.clipboard != nil || vm.crossProjectPastePendingHook?() == true else {
                throw CommandError(code: .invalid_state, message: "clipboard empty")
            }
            vm.paste()
            return .object(["ids": .array(vm.selectedIDs.map { .string($0.uuidString) }),
                            "count": .int(vm.selectedIDs.count),
                            "comment_ids": .array(vm.selectedCommentIDs.map { .string($0.uuidString) })])
        }
    }
}

// MARK: - The object menu, as the API reads it

extension CommandRegistry {

    /// The scope a layout's object entries apply to: the ZONE for the range's menus, the selection
    /// for the others — and none where no object entry is offered at all (the upper half of a
    /// block, no menu). The same rule as the AppKit menu's.
    @MainActor
    static func contextMenuScope(for layout: ContextMenuPlan.Layout,
                                 vm: EditViewModel) -> ObjectActionScope? {
        switch layout {
        case .rangeMenu, .rangeObjectMenu:
            return vm.timeSelection.map { .zone($0) }
        case .objectBodyMenu, .groupSelectionMenu:
            return .objects(vm.selectedIDs)
        case .objectTimeMenu, .rangeAnnotationsMenu, .nothing:
            return nil
        }
    }

    /// One entry of the object menu, for a script: its machine name, the interface's own words
    /// (in the interface language), and whether it can be chosen now.
    @MainActor
    static func entryJSON(_ e: ObjectMenuEntry) -> JSONValue {
        var o: [String: JSONValue] = [
            "action": .string(e.action.apiName),
            "title": .string(e.title),
            "enabled": .bool(e.isEnabled),
        ]
        if !e.isEnabled, let why = e.toolTip { o["reason"] = .string(why) }
        switch e.action {
        case .setColor:
            o["checked"] = .bool(e.isChecked)
            if case .index(let i)? = e.currentColor { o["color_index"] = .int(i) } else { o["color_index"] = .null }
            if case .hex(let h)? = e.currentColor { o["color_hex"] = .string(ObjectColorChoice.format(h)) } else { o["color_hex"] = .null }
        case .runExtension(let pluginID, let index):
            if let plugin = ExtensionRegistry.shared.plugins.first(where: { $0.id == pluginID }) {
                o["plugin"] = .string(plugin.displayName)
            }
            o["entry"] = .int(index)
        default:
            break
        }
        return .object(o)
    }
}
