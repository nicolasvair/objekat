import Foundation

// MARK: - Groups

/// A group is not a filing folder: it is a CONTAINER with its own window, its own stem and
/// its own engine submix. Hence commands that all go through the view-model's methods rather
/// than rebuilding `kind = .group(...)` by hand — rebuilding the graph (`syncAddGroup`,
/// `resyncAllSends`) is inseparable from the gesture.
extension CommandRegistry {

    func registerGroupCommands() {

        register("group.create",
                 summary: "Groups objects (default: the current selection). A subgroup if every "
                        + "member shares the same parent, a root group if none has one; `invalid_state` "
                        + "for objects of different groups.",
                 params: [ParamSpec("ids", "array<uuid>", required: false,
                                    "Objects to group; default = current selection."),
                          Self.newGroupStemParam],
                 // `createGroupFromSelection` delegates to `createGroup`, which pushes its own undo.
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let ids: Set<UUID>
            if p.raw["ids"] != nil {
                ids = Set(try CommandAdapters.existingIDs(try p.uuids("ids"), in: vm))
            } else {
                ids = vm.effectiveSelectedIDs
            }
            guard !ids.isEmpty else {
                throw CommandError(code: .invalid_state, message: "no object to group")
            }
            if let why = vm.sessionRefusal(.regroup, ids: ids) { throw CommandError(code: .invalid_state, message: why) }
            // Naming the group just created: compare the identifiers before and after. (All the
            // grouping paths now leave the selection on the new group, but a time-selection or
            // no-op path would not say so; the comparison needs no assumption about it.)
            guard Set(ids.map { vm.parentGroup(for: $0)?.id }).count == 1 || ids.contains(where: { id in
                vm.parentGroup(for: id).map { ids.contains($0.id) } ?? false
            }) else { throw CommandError(code: .invalid_state, message: "the objects are not in the same group") }
            let before = Set(vm.laneEntries.map(\.item.id))
            vm.createGroupFromSelection(ids)
            let created = vm.laneEntries.map(\.item.id).filter { !before.contains($0) }
            guard let groupID = created.first(where: { vm.find(id: $0)?.isGroup == true }) else {
                throw CommandError(code: .invalid_state, message: "no group created")
            }
            return .object(["id": .string(groupID.uuidString),
                            "members": .int(ids.count)])
        }

        register("group.disband",
                 summary: "Ungroups: the children move up to the group's own level, cropped to its frame; those "
                        + "wholly outside it are deleted. `released` = the direct children that remain.",
                 params: [ParamSpec("id", "uuid", "Group to ungroup.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard vm.find(id: id)?.isGroup == true else {
                throw CommandError(code: .not_found, message: "unknown group: \(id.uuidString)")
            }
            let siblings = { (vm.parentGroup(for: id).flatMap { p -> [SoundObject]? in
                if case .group(let ch, _) = p.kind { return ch }; return nil
            } ?? vm.items) }
            guard !vm.isBaking(id) else {
                throw CommandError(code: .invalid_state,
                                   message: "a render is running on this group — wait for it (wait_idle)")
            }
            if let why = vm.sessionRefusal(.ungroup, ids: [id]) { throw CommandError(code: .invalid_state, message: why) }
            let before = siblings().count
            vm.disbandGroup(id: id)
            return .object(["released": .int(siblings().count - before + 1)])
        }

        register("group.heal",
                 summary: "Joins objects that follow each other into ONE (\"Réunir\"). `ids`: two or more objects of "
                        + "one kind (groups, MIDI clips, finite auxes, audio clips), same parent and lane. A GAP "
                        + "between them is allowed and stays a silence (refused if another object lies in it); an "
                        + "overlap is refused, except for MIDI clips, whose notes mix; audio clips join only when "
                        + "they are one source, continuous and touching. The result keeps the LEFT one's id, name, "
                        + "settings, instrument, plugins and sends; its window is the union; the fade-in is the "
                        + "left's, the fade-out the last one's, none at a junction. Curves are joined; one only the "
                        + "right one carried is kept, held at the left one's setting until then. Notes masked "
                        + "behind the two outer edges stay masked, a note a cut went through is whole again. Two "
                        + "groups: their children are cropped to their piece at the junction, then what touches "
                        + "there with the same settings is joined too (a window-only cut is restored exactly). "
                        + "Refused with `invalid_state`: fewer than two objects, different parents, lanes or kinds, "
                        + "a looping object, an infinite bus, a consolidated group, an ARA source, a render under "
                        + "way. ONE undo point. Answers `merged` (the surviving ids), `absorbed` (the pieces gone), "
                        + "`removed_children` (children that vanished: glued or cropped away) and `glued` (how many "
                        + "pairs of children became one).",
                 params: [ParamSpec("ids", "array<uuid>", "The objects to join.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let ids = try CommandAdapters.existingIDs(try p.uuids("ids"), in: vm)
            return try CommandRegistry.healResult(vm.healGroups(ids: ids))
        }

        register("group.expand",
                 summary: "Opens or closes a group (showing its content inline).",
                 params: [ParamSpec("id", "uuid", "Target group."),
                          ParamSpec("expanded", "bool", required: false,
                                    "Wanted state; absent = toggle.")],
                 // The interface doesn't make opening undoable (`toggleGroupExpansion` pushes no undo):
                 // driving it from a script must not turn it into an editing gesture either.
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard vm.find(id: id)?.isGroup == true else {
                throw CommandError(code: .not_found, message: "unknown group: \(id.uuidString)")
            }
            let wanted = try p.bool("expanded", or: !vm.isGroupExpanded(id))
            if vm.isGroupExpanded(id) != wanted { vm.toggleGroupExpansion(id: id) }
            return .object(["id": .string(id.uuidString),
                            "expanded": .bool(vm.isGroupExpanded(id))])
        }

        func tempoAnswer(_ vm: EditViewModel, _ id: UUID, _ times: [Double] = []) -> JSONValue {
            let own = vm.find(id: id)?.ownTempo, frame = vm.tempoFrame(inside: id)
            var out = CommandAdapters.json(frame.map, reading: times.map { $0 - frame.origin })
            out["own"] = .bool(own != nil)
            out["origin"] = .number(frame.origin)
            return .object(out)
        }
        func tempoGroup(_ p: CommandParams, _ vm: EditViewModel, changing: Bool = true) throws -> UUID {
            let id = try p.uuid("id")
            guard let g = vm.find(id: id), g.isGroup else { throw CommandError(code: .not_found, message: "unknown group: \(id.uuidString)") }
            if changing, let why = vm.ownTempoRefusal(id) {
                throw CommandError(code: .invalid_state, message: g.isInfiniteBus ? "an infinite group cannot have its own tempo" : why)
            }
            return id
        }

        register("group.tempo",
                 summary: "The tempo map the content of a group follows: like project.tempo_map, plus `own` (false: it is that of the "
                        + "nearest group above that has one, or the project's) and `origin`, the instant of its bar 1 (seconds). "
                        + "`times` are instants of the timeline.",
                 params: [ParamSpec("id", "uuid", "Target group."), ParamSpec("times", "array<number>", required: false, "Instants to read, in seconds.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try tempoGroup(p, vm, changing: false)
            return tempoAnswer(vm, id, p.raw["times"] == nil ? [] : try p.array("times").compactMap(\.doubleValue))
        }

        register("group.set_own_tempo",
                 summary: "Gives a group a tempo of its own (a copy of the map it followed, its bar 1 at its start: nothing moves), or "
                        + "takes it away: in 'bpm' grid mode its content is laid again by the map above, in 'time' mode nothing moves. "
                        + "`invalid_state` on an infinite group or an open consolidated object. Answers like group.tempo.",
                 params: [ParamSpec("id", "uuid", "Target group."), ParamSpec("on", "bool", "Its own tempo, or not.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try tempoGroup(p, vm)
            if try p.bool("on") { vm.giveOwnTempo(id) } else { vm.removeOwnTempo(id) }
            return tempoAnswer(vm, id)
        }

        register("group.set_tempo_map",
                 summary: "Replaces the points, the signatures, or both, of a group that has its own tempo, as project.set_tempo_map does "
                        + "the project's: its content follows, its start does not move. `at` in crotchets from the group's bar 1.",
                 params: [ParamSpec("id", "uuid", "Target group."),
                          ParamSpec("points", "array<object>", required: false, "[{at, bpm}]."),
                          ParamSpec("signatures", "array<object>", required: false, "[{at, numerator, denominator}]."),
                          ParamSpec("continuing", "bool", required: false, "The next value of the same gesture: no new undo step. Default false.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try tempoGroup(p, vm)
            guard let own = vm.find(id: id)?.ownTempo else {
                throw CommandError(code: .invalid_state, message: "the group has no tempo of its own: group.set_own_tempo first")
            }
            vm.applyOwnTempo(id, try CommandAdapters.tempoMap(p, from: own.map), continuing: try p.bool("continuing", or: false))
            return tempoAnswer(vm, id)
        }

        register("group.set_type",
                 summary: "Turns a group to `audio` or `midi`. Its input of the other type is removed, its effects stay. `invalid_state` "
                        + "with `details.reason`: to midi, its content forbids it (a sound, an aux, a consolidated object, another "
                        + "instrument, at any depth); to audio, it still carries an instrument (`instrumentLeft`), several branches of "
                        + "them (`branchesLeft`), or sits in a MIDI group (`insideMIDIGroup`).",
                 params: [ParamSpec("id", "uuid", "Target group."), ParamSpec("type", "string", "'audio' or 'midi'.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard vm.groupType(of: id) != nil else {
                throw CommandError(code: .not_found, message: "unknown group: \(id.uuidString)")
            }
            guard let type = GroupType(rawValue: try p.string("type")) else {
                throw CommandError(code: .bad_params, message: "type: 'audio' or 'midi'")
            }
            guard !vm.isRecording else { throw CommandError(code: .invalid_state, message: "recording") }
            if !vm.setGroupType(type, of: id), let why = vm.takeGroupInstrumentRefusal() { throw CommandRegistry.refusalError(why) }
            return .object(["id": .string(id.uuidString), "type": .string(vm.groupType(of: id)?.rawValue ?? "")])
        }

        register("group.reparent",
                 summary: "Moves objects into a group, at their current position.",
                 params: [ParamSpec("ids", "array<uuid>", "Objects to move in."),
                          ParamSpec("group", "uuid", "Receiving group."),
                          ParamSpec("child_lane", "int", required: false,
                                    "Sub-lane to land on inside the group (default 0).")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let ids = Set(try CommandAdapters.existingIDs(try p.uuids("ids"), in: vm))
            let groupID = try p.uuid("group")
            guard vm.find(id: groupID)?.isGroup == true else {
                throw CommandError(code: .not_found, message: "unknown group: \(groupID.uuidString)")
            }
            guard let grabbed = ids.first else {
                throw CommandError(code: .bad_params, message: "'ids' cannot be empty")
            }
            let childLane = max(0, try p.int("child_lane", or: 0))
            // An open consolidated object keeps its scaffolding: refused, or redirected into the
            // content when the target is its stage (@see sessionMoveDropGate).
            guard let gated = vm.sessionMoveDropGate(ids: ids, sourceGroupID: vm.parentGroup(for: grabbed)?.id,
                                                     isAltCopy: false, dt: 0,
                                                     decision: .reparent(groupID: groupID, lane: childLane)),
                  case .reparent(let groupID, _) = gated else {
                throw CommandError(code: .invalid_state,
                                   message: vm.sessionRefusal(.relocate, ids: ids)
                                       ?? "the stage and the content root of an open consolidated object cannot be taken out of place")
            }
            // `dt = 0` and anchors taken from the CURRENT positions: that is exactly the drag
            // "dropped without moving". The method stays the sole owner of recomputing relative
            // lanes, of re-wiring the engine and of the cycle guard.
            let anchors = CommandAdapters.currentAnchors(ids, in: vm)
            if let sourceGroup = vm.parentGroup(for: grabbed) {
                vm.reparentChildBetweenGroups(childIDs: ids, sourceGroupID: sourceGroup.id,
                                              targetGroupID: groupID, anchors: anchors,
                                              grabbedID: grabbed, grabbedChildLane: childLane, dt: 0)
            } else {
                vm.reparentToGroup(clipIDs: ids, groupID: groupID, anchors: anchors,
                                   grabbedID: grabbed, grabbedChildLane: childLane, dt: 0)
            }
            return .object(["group": .string(groupID.uuidString),
                            "moved": .int(ids.count)])
        }

        register("group.eject",
                 summary: "Moves children out of their group, up to the root level.",
                 params: [ParamSpec("ids", "array<uuid>", "Children to move out."),
                          ParamSpec("lane", "int", required: false,
                                    "Root lane to land on (default: the group's lane).")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let ids = Set(try p.uuids("ids"))
            guard let grabbed = ids.first else {
                throw CommandError(code: .bad_params, message: "'ids' cannot be empty")
            }
            guard let group = vm.parentGroup(for: grabbed) else {
                throw CommandError(code: .invalid_state,
                                   message: "object already at root level: \(grabbed.uuidString)")
            }
            let lane = max(0, try p.int("lane", or: group.lane))
            guard vm.sessionMoveDropGate(ids: ids, sourceGroupID: group.id, isAltCopy: false, dt: 0,
                                         decision: .eject(rootLane: lane)) != nil else {
                throw CommandError(code: .invalid_state,
                                   message: vm.sessionRefusal(.relocate, ids: ids)
                                       ?? "the stage and the content root of an open consolidated object cannot be taken out of place")
            }
            let anchors = CommandAdapters.currentAnchors(ids, in: vm)
            vm.ejectFromGroup(childIDs: ids, groupID: group.id, anchors: anchors,
                              grabbedID: grabbed, dt: 0, baseLane: lane)
            return .object(["from_group": .string(group.id.uuidString),
                            "ejected": .int(ids.count)])
        }

        #if DEBUG
        register("debug.move_infinite_block",
                 summary: "DEBUG. The RELEASE of the drag of an infinite bus, with no mouse: the bus `id` and "
                        + "everything selected at the top level go `dl` DISPLAY rows down, never in time. "
                        + "`moved: false` = refused (an infinite bus would cover matter) or nothing to do: "
                        + "nothing touched, no undo point. `alt: true` = the ⌥ copy. Not present in Release builds.",
                 params: [ParamSpec("id", "uuid", required: true, "The infinite bus held."),
                          ParamSpec("dl", "int", required: true, "Vertical travel, in DISPLAY rows."),
                          ParamSpec("alt", "bool", required: false, "⌥ held: a copy (default false).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard vm.find(id: id)?.isInfiniteBus == true else {
                throw CommandError(code: .invalid_state, message: "not an infinite bus: \(id.uuidString)")
            }
            let ids = vm.infiniteBlockIDs(grabbed: id)
            let travel = vm.infiniteBlockTravel(grabbed: id, ids: ids, dl: try p.int("dl"))
            vm.pushUndo()
            let notes = Set(vm.selectedCommentIDs)
            let moved = try p.bool("alt", or: false)
                ? vm.copyInfiniteBlock(ids: ids, by: travel.base, notes: notes)
                : vm.moveInfiniteBlock(ids: ids, by: travel.base, notes: notes)
            if !moved { vm.dropUndoPoint() }
            return .object(["moved": .bool(moved), "display": .int(travel.display), "base": .int(travel.base)])
        }

        register("debug.move_drop",
                 summary: """
                 DEBUG. The RELEASE of a move, with no mouse: the very function the drag handler \
                 calls when the hand lets go (`EditViewModel.commitMoveDrop`), fed with the grabbed \
                 object's CURRENT display row, a time travel `dt` (seconds, no snap) and a vertical \
                 travel `dl` in DISPLAY rows — what `previewOffset` draws. `alt: true` = the ⌥ copy. \
                 `ids` = the other moved objects (they must share the grabbed one's parent, as in \
                 the gesture). Answers the decision taken: `cancel` (a drop onto the moved objects' \
                 own subtree: nothing touched, no undo), `reparent` (+ `group`, `lane` of ITS frame), \
                 `move_in_source` (+ `lane`), `eject` (+ `lane` of the root), `root` (+ `lane`), and \
                 the `row` the release read. ONE undo point per call (none on `cancel`). \
                 COMMENTS travel by the same gesture: `comment` = the grabbed one (instead of `id`, \
                 for comments alone) and `comments` = every comment carried (`comment` is carried \
                 too); they move by the same `dt` / `dl`, each into the frame its target row belongs \
                 to (`dl == 0` leaves them in their frame), or, with `insert_row`, onto the rows the \
                 block opens. The answer then carries `comment_ids` (the copies' ids under `alt`) and \
                 `decision` is `none` for comments alone. \
                 `insert_row` = release in the GAP before that display row (the insertion between two \
                 lanes: the lanes below go down, the lanes the selection empties close up, nothing is \
                 overwritten); `dl` is then ignored. The answer carries `insert`: \
                 `{group|null, lane, lane_before, count, boundary}`, or null when the insertion does \
                 not apply (nobody below, inside a piano roll, the moved group's own band…) and the \
                 normal drop was done instead. Not present in Release builds.
                 """,
                 params: [ParamSpec("id", "uuid", required: false,
                                    "The grabbed object (required unless `comment` is given)."),
                          ParamSpec("comment", "uuid", required: false,
                                    "The grabbed comment, for a move of comments alone."),
                          ParamSpec("comments", "array<uuid>", required: false,
                                    "The comments carried (with the objects, or alone)."),
                          ParamSpec("dl", "int", required: false, "Vertical travel, in DISPLAY rows (not needed with `insert_row`)."),
                          ParamSpec("dt", "double", required: false, "Time travel in seconds (default 0)."),
                          ParamSpec("ids", "array<uuid>", required: false,
                                    "Other moved objects, same parent as `id`."),
                          ParamSpec("alt", "bool", required: false, "⌥ copy instead of a move."),
                          ParamSpec("insert_row", "int", required: false,
                                    "Insert BEFORE this display row (the gap between two lanes) "
                                  + "instead of dropping on a lane; `dl` is then ignored.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            // The comments the hand carries: absolute start and DISPLAY row, the clipboard's
            // convention — read off what is on screen.
            var carried: [TimelineComment] = []
            var commentIDs: [UUID] = []
            if p.raw["comment"] != nil { commentIDs.append(try p.uuid("comment")) }
            if p.raw["comments"] != nil { commentIDs.append(contentsOf: try p.uuids("comments")) }
            let placed = vm.visibleComments
            for cid in commentIDs where !carried.contains(where: { $0.id == cid }) {
                guard let pc = placed.first(where: { $0.id == cid }) else {
                    throw CommandError(code: .not_found,
                                       message: "unknown comment (or not on screen): \(cid.uuidString)")
                }
                var c = pc.comment; c.lane = pc.displayLane
                carried.append(c)
            }
            guard p.raw["id"] != nil || !carried.isEmpty else {
                throw CommandError(code: .bad_params, message: "give `id` (an object) or `comment`/`comments`")
            }
            let dl = try p.int("dl", or: 0)
            let dt = try p.double("dt", or: 0)
            let isAlt = try p.bool("alt", or: false)
            var insertRow: Int? = nil
            if p.raw["insert_row"] != nil, p.raw["insert_row"] != .null { insertRow = try p.int("insert_row") }

            var grabbed = UUID()
            var ids: Set<UUID> = []
            var rowOfGrabbed = 0
            var sourceID: UUID? = nil
            if p.raw["id"] != nil {
                grabbed = try p.uuid("id")
                guard let entry = vm.laneEntries.first(where: { $0.item.id == grabbed }) else {
                    throw CommandError(code: .not_found,
                                       message: "not on screen (folded ancestor?): \(grabbed.uuidString)")
                }
                rowOfGrabbed = entry.displayLane
                sourceID = vm.parentGroup(for: grabbed)?.id
                ids = [grabbed]
                if p.raw["ids"] != nil {
                    for other in try CommandAdapters.existingIDs(try p.uuids("ids"), in: vm)
                    where vm.parentGroup(for: other)?.id == sourceID { ids.insert(other) }
                }
            } else if let first = carried.first, let pc = placed.first(where: { $0.id == first.id }) {
                // Comments alone: the frame the grabbed one lives in is the SOURCE of the move.
                grabbed = first.id
                rowOfGrabbed = pc.displayLane
                sourceID = pc.parentID
            }
            let anchors = CommandAdapters.currentAnchors(ids, in: vm)
            // The plan is asked BEFORE the commit, for the answer: it is what the commit re-derives.
            let plan = insertRow.flatMap {
                vm.laneInsertionPlan(row: $0, ids: ids, anchors: anchors,
                                     sourceGroupID: sourceID, isAltCopy: isAlt, carried: carried)
            }
            let outcome = vm.commitSelectionMove(
                ids: ids, anchors: anchors, grabbedID: grabbed,
                grabbedDisplayLane: rowOfGrabbed, sourceGroupID: sourceID, carried: carried,
                isAltCopy: isAlt, dt: dt, dl: dl, insertionRow: insertRow)
            var out: [String: JSONValue] = ["row": .int(plan != nil ? (insertRow ?? 0) : rowOfGrabbed + dl)]
            if insertRow != nil {
                if let pl = plan {
                    out["insert"] = .object(["group": pl.parentID.map { .string($0.uuidString) } ?? .null,
                                             "lane": .int(pl.lane), "lane_before": .int(pl.laneBefore),
                                             "count": .int(pl.count), "boundary": .int(pl.boundaryRow)])
                } else {
                    out["insert"] = .null
                }
            }
            if !carried.isEmpty {
                out["comment_ids"] = .array(outcome.laidComments.map { .string($0.uuidString) })
            }
            guard let decision = outcome.decision else {
                out["decision"] = .string("none")
                return .object(out)
            }
            switch decision {
            case .cancel:                       out["decision"] = .string("cancel")
            case .moveInSource(let lane):       out["decision"] = .string("move_in_source"); out["lane"] = .int(lane)
            case .reparent(let g, let lane):    out["decision"] = .string("reparent"); out["group"] = .string(g.uuidString); out["lane"] = .int(lane)
            case .eject(let lane):              out["decision"] = .string("eject"); out["lane"] = .int(lane)
            case .root(let lane):               out["decision"] = .string("root"); out["lane"] = .int(lane)
            }
            return .object(out)
        }

        register("debug.engine_layout",
                 summary: """
                 DEBUG. The tree of clips the engine PLAYS: `entries` = [{id, kind (clip / midi / container), \
                 parent (the group's id, null at the root), start, end (seconds), track}]. Reads only; call it \
                 after `wait_idle`.
                 """,
                 undo: .none) { _ in
            let engine = try CommandContext.shared.requireEngine()
            return .object(["entries": JSONValue.fromFoundation(engine.debugEngineLayout())])
        }

        register("debug.snap_time",
                 summary: "Where the grid brings an instant, marks left aside, and the lines around it, at a zoom. The bars are "
                        + "those `object` follows, or those of the content of display row `lane`, else the project's.",
                 params: [ParamSpec("time", "number", "The instant, in seconds."), ParamSpec("zoom", "number", "Pixels per second."),
                          ParamSpec("object", "uuid", required: false, "Whose bars."), ParamSpec("lane", "int", required: false, "Whose row.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let place: EditViewModel.GridPlace
            if let id = try p.optionalUUID("object") { place = .object(id) }
            else if let lane = try p.optionalInt("lane") { place = .row(lane) } else { place = .project }
            let grid = vm.grid(place, at: try p.double("zoom")), t = try p.double("time"), cell = grid.cell(at: t)
            return .object(["time": .number(grid.nearest(to: t)), "lower": .number(cell.lower), "upper": .number(cell.upper)])
        }

        register("debug.tempo_drag",
                 summary: "One drag on a 'Tempo' band as the hand makes it: from a crotchet and a tempo, to another. The band is 1000 points "
                        + "high for 100 beats per minute, at 100 points a second. Takes the point or the segment there, or the picked points.",
                 params: [ParamSpec("from", "array<number>", "[crotchet, bpm] where the button goes down."),
                          ParamSpec("to", "array<number>", "[crotchet, bpm] where it goes up, on the map as it was."),
                          ParamSpec("pick", "array<int>", required: false, "Ranks of the points selected before."),
                          ParamSpec("steps", "int", required: false, "Frames of the gesture. Default 4."),
                          ParamSpec("fine", "bool", required: false, "Shift held."), ParamSpec("snap", "bool", required: false, "Default false."),
                          ParamSpec("group", "uuid", required: false, "A group that has its own tempo.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let group = try p.optionalUUID("group")
            guard let frame = vm.tempoFrame(carrying: group) else {
                throw CommandError(code: .invalid_state, message: "the group has no tempo of its own")
            }
            let from = try p.array("from").compactMap(\.doubleValue), to = try p.array("to").compactMap(\.doubleValue)
            guard from.count == 2, to.count == 2 else { throw CommandError(code: .bad_params, message: "'from' and 'to' are [crotchet, bpm]") }
            let geo = TempoBandGeometry(frame: frame, pps: 100, top: 0, height: 1000, scale: (from[1] - 50)...(from[1] + 50))
            let picked = Set(p.raw["pick"] == nil ? [] : try p.array("pick").compactMap(\.doubleValue).map { Int($0) })
            let a = CGPoint(x: geo.x(from[0]), y: geo.y(from[1])), b = CGPoint(x: geo.x(to[0]), y: geo.y(to[1]))
            let part: TempoBandGrab.Part
            switch geo.hit(a, picked: picked) {
            case .grip(let h): part = .grip(h, picked)
            case .point(let i): part = picked.contains(i) && picked.count > 1 ? .points(picked, lead: i) : .point(i)
            case .line(let ends): part = .line(ends)
            case .empty: throw CommandError(code: .not_found, message: "nothing of the curve there")
            }
            vm.tempoPick = EditViewModel.TempoPick(carrier: group, points: picked)
            let fine = try p.bool("fine", or: false), snap = try p.bool("snap", or: false), n = max(1, try p.int("steps", or: 4))
            var grab = TempoBandGrab(geo: geo, part: part, start: a, fine: fine), changed = false
            for i in 1...n {
                let k = Double(i) / Double(n)
                vm.dragTempo(&grab, on: group, to: CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k), fine: fine, snap: snap, changed: &changed)
            }
            vm.endTempoGesture(on: group, changed: changed)
            var out = CommandAdapters.json(vm.tempoFrame(carrying: group)?.map ?? frame.map)
            out["held"] = .array((vm.tempoPick?.points.sorted() ?? []).map { .int($0) })
            return .object(out)
        }

        register("debug.tempo_band",
                 summary: "The 'Tempo' band: shows or hides it, selects on it, and acts on the selection as the keyboard does.",
                 params: [ParamSpec("show", "bool", required: false, "Under the ruler."),
                          ParamSpec("group", "uuid", required: false, "Whose band; the project's by default."),
                          ParamSpec("pick", "array<int>", required: false, "Ranks of points."),
                          ParamSpec("signature", "int", required: false, "Rank of a change of signature."),
                          ParamSpec("zone", "array<number>", required: false, "[from, to], in crotchets."),
                          ParamSpec("act", "string", required: false, "'delete', 'copy', 'cut' or 'paste'; 'mark': a marker of signature at 'at'; 'carry': the one selected, there; 'sign': 'choice' on the one selected."),
                          ParamSpec("at", "number", required: false, "With 'mark' and 'carry', in crotchets."),
                          ParamSpec("snap", "bool", required: false, "With them: on the grid of the zoom. Default false."),
                          ParamSpec("pps", "number", required: false, "The zoom, in points per second: view.set needs a window."),
                          ParamSpec("choice", "string", required: false, "With 'sign': '3/4'.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            if let show = try p.optionalBool("show") { vm.showsTempoBand = show }
            if let pps = try p.optionalDouble("pps"), pps > 0 { vm.pixelsPerSecond = pps }
            if p.raw["pick"] != nil || p.raw["signature"] != nil || p.raw["zone"] != nil {
                var pick = EditViewModel.TempoPick(carrier: try p.optionalUUID("group"))
                if p.raw["pick"] != nil { pick.points = Set(try p.array("pick").compactMap(\.doubleValue).map { Int($0) }) }
                pick.signature = try p.optionalInt("signature")
                if p.raw["zone"] != nil {
                    let z = try p.array("zone").compactMap(\.doubleValue)
                    if z.count == 2, z[0] <= z[1] { pick.zone = z[0]...z[1] }
                }
                vm.tempoPick = pick
            }
            switch try p.optionalString("act") {
            case "delete": vm.deleteTempoPick()
            case "copy": vm.performCopyShortcut()
            case "cut": vm.performCutShortcut()
            case "paste": vm.performPasteShortcut()
            case "mark", "carry":
                let carrier = vm.tempoPick?.carrier
                guard let f = vm.tempoFrame(carrying: carrier) else { break }
                let moved = try p.optionalString("act") == "carry" ? vm.tempoPick?.signature : nil
                let q = vm.signatureBeat(at: f.time(at: try p.double("at")), on: f.map, moved: moved, carrier: carrier, snap: try p.bool("snap", or: false))
                if let moved { vm.applyTempoMap(f.map.movingSignature(moved, to: q), to: carrier) } else { vm.addSignatureMarker(at: q, on: carrier) }
            case "sign":
                if let pick = vm.tempoPick, let rank = pick.signature, let s = EditViewModel.timeSignature(from: try p.string("choice")) {
                    vm.setSignature(rank, s.numerator, s.denominator, on: pick.carrier)
                }
            default: break
            }
            // The rows drawn with a group's own bars, and the tempo the snap follows on each.
            let rows: [JSONValue] = vm.ownGridRows.map { g in
                .object(["group": .string(g.id.uuidString), "from": .int(g.rows.lowerBound), "to": .int(g.rows.upperBound), "bpm": .number(g.frame.map.points[0].bpm),
                         "snap_bpm": .array(g.rows.map { .number(vm.gridFrame(atDisplayLane: $0).map.points[0].bpm) })])
            }
            return .object(["shown": .bool(vm.showsTempoBand), "signature": vm.tempoPick?.signature.map { .int($0) } ?? .null, "grid_rows": .array(rows),
                            "picked": .array((vm.tempoPick?.points.sorted() ?? []).map { .int($0) }),
                            "has_pick": .bool(vm.tempoPick != nil)])
        }

        register("debug.move_snap",
                 summary: """
                 DEBUG. The SNAP of a plain move, with no mouse: the very function the drag handler \
                 calls on every frame (`EditViewModel.snapObjectMove`), fed with the grabbed \
                 object's CURRENT start and a raw travel `raw_dt` (seconds, what the hand asks for). \
                 `ids` = the other moved objects (they follow and are not targets). Answers the \
                 snapped travel `dt` (before the floor at 0), `start` = where the grabbed object's \
                 start would land, `use_end` (its END won), `guide` = `{time, on_target}` or null. \
                 Nothing is moved, no undo. Not present in Release builds.
                 """,
                 params: [ParamSpec("id", "uuid", required: false, "The grabbed object."),
                          ParamSpec("comment", "uuid", required: false,
                                    "The grabbed COMMENT instead (its two edges are the references)."),
                          ParamSpec("raw_dt", "double", "Raw time travel in seconds."),
                          ParamSpec("ids", "array<uuid>", required: false, "Other moved objects."),
                          ParamSpec("comments", "array<uuid>", required: false,
                                    "Other moved comments (they follow and are not targets).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            if p.raw["comment"] != nil {
                let cid = try p.uuid("comment")
                guard let pc = vm.visibleComments.first(where: { $0.id == cid }) else {
                    throw CommandError(code: .not_found,
                                       message: "unknown comment (or not on screen): \(cid.uuidString)")
                }
                var moved: Set<UUID> = [cid]
                if p.raw["ids"] != nil { moved.formUnion(try CommandAdapters.existingIDs(try p.uuids("ids"), in: vm)) }
                if p.raw["comments"] != nil { moved.formUnion(try p.uuids("comments")) }
                let r = vm.snapMove(grabbedStart: pc.absStart, grabbedDuration: pc.comment.duration,
                                    moved: moved, rawDt: try p.double("raw_dt"))
                var out: [String: JSONValue] = ["dt": .number(r.dt),
                                                "start": .number(pc.absStart + r.dt),
                                                "use_end": .bool(r.useEnd)]
                if let g = vm.snapGuide {
                    out["guide"] = .object(["time": .number(g.time), "on_target": .bool(g.onTarget)])
                } else {
                    out["guide"] = .null
                }
                vm.snapGuide = nil
                return .object(out)
            }
            let grabbed = try p.uuid("id")
            guard let object = vm.find(id: grabbed) else {
                throw CommandError(code: .not_found, message: "unknown object: \(grabbed.uuidString)")
            }
            var ids: Set<UUID> = [grabbed]
            if p.raw["ids"] != nil {
                for other in try CommandAdapters.existingIDs(try p.uuids("ids"), in: vm) { ids.insert(other) }
            }
            let anchors = CommandAdapters.currentAnchors(ids, in: vm)
            let r = vm.snapObjectMove(grabbedID: grabbed, anchors: anchors, rawDt: try p.double("raw_dt"))
            var out: [String: JSONValue] = ["dt": .number(r.dt),
                                            "start": .number(object.startTime + r.dt),
                                            "use_end": .bool(r.useEnd)]
            if let g = vm.snapGuide {
                out["guide"] = .object(["time": .number(g.time), "on_target": .bool(g.onTarget)])
            } else {
                out["guide"] = .null
            }
            vm.snapGuide = nil
            return .object(out)
        }

        register("debug.trim_drop",
                 summary: """
                 DEBUG. The release of an object's EDGE handle with no mouse: the selection the handler \
                 would take (the object, made the selection if it was not one; the selected comments come \
                 with it — Q-I4), the same limits (content room, floor at 0, minimum lengths, the comments' \
                 own floor: the tightest holds the whole gesture), the same commit (`commitEdgeTrim`: ONE \
                 undo point, the objects AND the selected comments cropped by the same delta). `edge` \
                 `start` (left trim, `dt` = the edge's travel) or `end` (right resize, `dt` = the change of \
                 length). No snap. Answers `dt` (the delta applied), `ids`, `comment_ids`. Not present in \
                 Release builds.
                 """,
                 params: [ParamSpec("id", "uuid", "The object whose handle is held."),
                          ParamSpec("edge", "string", "`start` or `end`."),
                          ParamSpec("dt", "double", "The edge's travel in seconds.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard vm.find(id: id) != nil else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            let left: Bool
            switch try p.string("edge") {
            case "start": left = true
            case "end":   left = false
            default: throw CommandError(code: .bad_params, message: "'edge': 'start' or 'end' was expected")
            }
            if !vm.selectedIDs.contains(id) { vm.select(id, additive: false) }
            let ids = vm.effectiveSelectedIDs.union([id])
            let objs = ids.compactMap { vm.find(id: $0) }
            let comments = vm.commentCropAnchors(vm.selectedCommentIDs)
            let edge: CommentCrop.Edge = left ? .start : .end
            let cl = CommentCrop.limits(comments.map(\.box), edge: edge)
            var d = try p.double("dt")
            if left {
                let lo = max(objs.map { ZeroFloor.trimLimit(start: $0.startTime, room: $0.contentRoomBefore) }.max()
                             ?? -.infinity, cl.lo)
                let hi = min(objs.map { $0.duration - 0.01 }.min() ?? .infinity, cl.hi)
                d = max(lo, min(hi, d))
            } else {
                let lo = max(objs.map { 0.01 - $0.duration }.max() ?? -.infinity, cl.lo)
                let hi = objs.map(\.contentRoomAfter).min() ?? .infinity
                d = max(lo, min(hi, d))
            }
            if left && abs(d) < ZeroFloor.epsilon {
                return .object(["dt": .number(0), "ids": .array(ids.map { .string($0.uuidString) }),
                                "comment_ids": .array(comments.map { .string($0.id.uuidString) })])
            }
            vm.commitEdgeTrim(left: left,
                              objects: Dictionary(objs.map { ($0.id, ($0.startTime, $0.duration)) }, uniquingKeysWith: { a, _ in a }),
                              comments: comments, d: d)
            return .object(["dt": .number(d), "ids": .array(ids.map { .string($0.uuidString) }),
                            "comment_ids": .array(comments.map { .string($0.id.uuidString) })])
        }
        #endif
    }
}

extension CommandRegistry {
    /// The answer of `group.heal` / `timesel.heal`, or the refusal as an `invalid_state`.
    static func healResult(_ result: Result<GroupHealReport, GroupHealRefusal>) throws -> JSONValue {
        switch result {
        case .failure(let why):
            throw CommandError(code: .invalid_state, message: why.message)
        case .success(let r):
            func ids(_ a: [UUID]) -> JSONValue { .array(a.map { .string($0.uuidString) }) }
            return .object(["merged": ids(r.mergedIDs),
                            "absorbed": ids(r.absorbedPieceIDs),
                            "removed_children": ids(r.goneChildIDs),
                            "glued": .int(r.gluedCount)])
        }
    }
}
