import Foundation

// MARK: - Auxes and sends

/// An aux is a timeline object like any other: it has a window, a lane, a stem. A send is
/// only wired up if the sender sits upstream of the level where the engine brings the aux
/// return back in (`canRouteSend`) — which is why these commands always return `routed`
/// next to `enabled`: a send can be asked for and stay silent, and the script must see it.
extension CommandRegistry {

    func registerAuxCommands() {

        register("aux.create",
                 summary: "Creates an aux over a time window and a lane.",
                 params: [ParamSpec("start", "number", "Start, in seconds."),
                          ParamSpec("end", "number", "End, in seconds."),
                          ParamSpec("lane", "int", required: false, "Display lane (default 0).")],
                 // `createAuxFromTimeSelection` pushes its own undo.
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let start = max(0, try p.double("start"))
            let end = try p.double("end")
            guard end > start else {
                throw CommandError(code: .bad_params, message: "'end' must come after 'start'")
            }
            let lane = max(0, try p.int("lane", or: 0))
            // We go through the SAME door as the interface: a time selection. It is what decides
            // whether the target lane falls inside an open group (the aux is then born in it).
            let selection = TimeSelection(timeRange: start...end, lanes: [lane])
            let before = Set(vm.laneEntries.map(\.item.id))
            vm.createAuxFromTimeSelection(selection)
            guard let auxID = vm.laneEntries.map(\.item.id)
                .first(where: { !before.contains($0) && vm.find(id: $0)?.isAux == true }) else {
                throw CommandError(code: .invalid_state, message: "no aux created")
            }
            return .object(["id": .string(auxID.uuidString),
                            "start": .number(start), "end": .number(end)])
        }

        register("aux.list",
                 summary: "Every aux in the project, with its active senders.") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            let auxes = vm.allAuxes.map { aux -> JSONValue in
                .object(["id": .string(aux.id.uuidString),
                         "name": .string(aux.displayName),
                         "start": .number(aux.startTime),
                         "duration": .number(aux.duration),
                         "lane": .int(aux.lane),
                         "senders": .array(vm.activeSenders(toAux: aux.id).map { .string($0.uuidString) })])
            }
            return .object(["auxes": .array(auxes), "count": .int(auxes.count)])
        }

        register("send.list",
                 summary: "Sends leaving an object: level, on/off, and what the bridge actually lays.",
                 params: [ParamSpec("id", "uuid", "Sending object.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard let object = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            // Computed NOW from the model: an answer must not depend on whether the coalesced bridge
            // sync has run yet (a scheduling loop is only known to the plan).
            let live = vm.sendStatusNow()
            let sends = object.sends.map { send -> JSONValue in
                let status = vm.sendStatus(from: id, to: send.auxID, using: live)
                var refusal: JSONValue = .null
                var statusName = "off"
                switch status {
                case .off:              statusName = "off"
                case .active:           statusName = "active"
                case .refused(let why): statusName = "refused"; refusal = .string(why.rawValue)
                }
                return .object(["aux": .string(send.auxID.uuidString),
                         "level_db": .number(Double(send.levelDb)),
                         "enabled": .bool(send.enabled),
                         // `routed` = what the plan ACTUALLY lays: alive AND accepted. Different from
                         // `enabled`: a send that is refused (another stem, a scheduling loop) stays in
                         // the model and makes no sound — `status` and `refusal` say which and why.
                         "routed": .bool(status == .active),
                         "status": .string(statusName),
                         "refusal": refusal,
                         // A CURVE drives the level: `level_db` is still what is written, but it is
                         // no longer what is heard, and no gesture of the hand may change it
                         // (@see EditViewModel.selectedSendersWithFreeLevel). Here so that the lock
                         // can be asserted with no screen.
                         "automated": .bool(vm.isAutomated(.send(auxID: send.auxID), on: id))]
                         .merging(CommandAdapters.sendPositionFields(of: object, send: send)) { _, new in new }
                         // The plugins the send CARRIES (INC 3) and the host id to address them by.
                         .merging(CommandAdapters.sendChainFields(sender: id, send: send)) { _, new in new })
            }
            return .object(["id": .string(id.uuidString),
                            "sends": .array(sends),
                            // What this object CAN send to by the static rule (any time, any depth)...
                            "reachable_auxes": .array(vm.allAuxes.filter { vm.canRouteSend(from: id, to: $0.id) }
                                                        .map { .string($0.id.uuidString) }),
                            // ...and what the tools OFFER: the reachable ones that overlap it in time.
                            "available_auxes": .array(vm.sendOfferAuxes(for: id).map {
                                .string($0.id.uuidString)
                            })])
        }

        register("send.candidates",
                 summary: "Every aux in the project as seen from a sender: the plan's verdict "
                        + "(`refusal` null = a send would be accepted; else why: outOfStem, hostNotAux, "
                        + "ancestorSource, auxDescends (an aux sender into a group of its own level), cycle…; "
                        + "`send.list` can also say chainFull: the sender's plugin list is full), whether it "
                        + "overlaps the sender in time, its group path and stem.",
                 params: [ParamSpec("id", "uuid", "Sending object.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard let sender = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            let auxes = vm.allAuxes
            let refusals = vm.sendRefusals(from: id, among: Set(auxes.map(\.id)))
            let rows = auxes.map { aux -> JSONValue in
                var path: [JSONValue] = []
                var cursor = aux.id
                while let g = vm.parentGroup(for: cursor) { path.insert(.string(g.displayName), at: 0); cursor = g.id }
                let stemID = aux.stemID ?? vm.mainStemID
                let stemName = vm.stems.first { $0.id == stemID }.map { $0.id == vm.mainStemID ? "Main" : $0.name } ?? "Main"
                return .object(["aux": .string(aux.id.uuidString),
                                "name": .string(aux.displayName),
                                "group_path": .array(path),
                                "stem": .string(stemName),
                                "overlaps": .bool(aux.isInfiniteBus || sender.isInfiniteBus
                                                  || (aux.startTime < sender.startTime + sender.duration
                                                      && aux.startTime + aux.duration > sender.startTime)),
                                "refusal": refusals[aux.id].map { .string($0.rawValue) } ?? .null])
            }
            return .object(["id": .string(id.uuidString), "candidates": .array(rows)])
        }

        register("send.remove",
                 summary: "Deletes a send entry (and the automation lane aimed at it). There was no "
                        + "other way to take an entry out of the model.",
                 params: [ParamSpec("id", "uuid", "Sending object."),
                          ParamSpec("aux", "uuid", "Receiving aux.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let auxID = try p.uuid("aux")
            guard let object = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            guard object.sends.contains(where: { $0.auxID == auxID }) else {
                throw CommandError(code: .not_found, message: "no send from \(id.uuidString) to \(auxID.uuidString)")
            }
            vm.removeSend(from: id, to: auxID)
            return .object(["id": .string(id.uuidString), "aux": .string(auxID.uuidString), "removed": .bool(true)])
        }

        register("send.set_position",
                 summary: "Moves a send to another place on its sender's signal path: `input` (before the "
                        + "chain), `chain` (between two plugins of the trunk: `index` = before the i-th "
                        + "top-level plugin, or `before_plugin` / `after_plugin` = a top-level plugin id), "
                        + "or `end` (the end of the chain, the default). `follows_mix`: the volume and the pan of "
                        + "the object and of the groups above it act on the send, or not. "
                        + "The send must exist (`send.create` makes one). `index` past the chain is clamped.",
                 params: [ParamSpec("id", "uuid", "Sending object."),
                          ParamSpec("aux", "uuid", "Receiving aux."),
                          ParamSpec("position", "string", required: false,
                                    "input | chain | end. Omit with before_plugin / after_plugin, or with follows_mix alone."),
                          ParamSpec("follows_mix", "bool", required: false, "The send follows the volume and the pan (default true on a new send)."),
                          ParamSpec("index", "int", required: false, "chain: before the top-level plugin i (count = at the end)."),
                          ParamSpec("before_plugin", "uuid", required: false, "chain: just before this top-level plugin."),
                          ParamSpec("after_plugin", "uuid", required: false, "chain: just after this top-level plugin.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let auxID = try p.uuid("aux")
            try CommandAdapters.checkSendPair(id, auxID, in: vm)
            let object = vm.find(id: id)!
            guard object.sends.contains(where: { $0.auxID == auxID }) else {
                throw CommandError(code: .not_found, message: "no send from \(id.uuidString) to \(auxID.uuidString)")
            }
            let follows = try CommandAdapters.parseSendFollow(p)
            let position = try CommandAdapters.parseSendPosition(p, on: object,
                                                                 fallback: follows == nil ? nil : object.sendPosition(auxID: auxID))
            guard vm.setSendPosition(from: id, to: auxID, position) else {
                throw CommandError(code: .invalid_state, message: "this object cannot hold a send")
            }
            if let follows { vm.setSendFollowsMix(from: id, to: auxID, follows) }
            let now = vm.find(id: id)!
            var out: [String: JSONValue] = ["id": .string(id.uuidString), "aux": .string(auxID.uuidString)]
            for (k, v) in CommandAdapters.sendPositionFields(of: now, send: now.sends.first { $0.auxID == auxID }!) { out[k] = v }
            return .object(out)
        }

        register("send.retarget",
                 summary: "Re-aims an existing send at another aux (the card's \"Change target...\"): same level, "
                        + "switch, position (marker included), automation lane and touch order. Refused, with the "
                        + "reason, when the sender has no send to `aux`, when `to` is not an aux, when `to` already "
                        + "has a send from this object (one per pair) or when the scope / the plan refuses it.",
                 params: [ParamSpec("id", "uuid", "Sending object."),
                          ParamSpec("aux", "uuid", "The aux the send goes to now."),
                          ParamSpec("to", "uuid", "The aux it must go to instead.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let auxID = try p.uuid("aux")
            let to = try p.uuid("to")
            guard vm.find(id: id) != nil else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            if let why = vm.retargetSend(from: id, aux: auxID, to: to) {
                let code: CommandError.Code = (why == .noSuchSend) ? .not_found : .invalid_state
                throw CommandError(code: code, message: "send retarget refused: \(why.text)")
            }
            let now = vm.find(id: id)!
            var out: [String: JSONValue] = ["id": .string(id.uuidString), "aux": .string(to.uuidString),
                                            "was": .string(auxID.uuidString),
                                            "level_db": .number(Double(vm.sendLevel(from: id, to: to)))]
            for (k, v) in CommandAdapters.sendPositionFields(of: now, send: now.sends.first { $0.auxID == to }!) { out[k] = v }
            return .object(out)
        }

        register("send.create",
                 summary: "Creates a send towards an aux at -inf (silent; raise it with `send.set_level`), "
                        + "already at the requested position (default end). Refused like the hand "
                        + "refuses it (scope, loops, stem): the answer carries the reason. One send per "
                        + "(object, aux): an existing one is moved, not duplicated.",
                 params: [ParamSpec("id", "uuid", "Sending object."),
                          ParamSpec("aux", "uuid", "Receiving aux."),
                          ParamSpec("position", "string", required: false,
                                    "input | chain | end (default end)."),
                          ParamSpec("follows_mix", "bool", required: false, "The send follows the volume and the pan (default true on a new send)."),
                          ParamSpec("index", "int", required: false, "chain: before the top-level plugin i."),
                          ParamSpec("before_plugin", "uuid", required: false, "chain: just before this top-level plugin."),
                          ParamSpec("after_plugin", "uuid", required: false, "chain: just after this top-level plugin.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let auxID = try p.uuid("aux")
            try CommandAdapters.checkSendPair(id, auxID, in: vm)
            let object = vm.find(id: id)!
            let position = try CommandAdapters.parseSendPosition(p, on: object, fallback: .end)
            let follows = try CommandAdapters.parseSendFollow(p)
            if let why = vm.sendCreationRefusal(from: id, to: auxID) {
                throw CommandError(code: .invalid_state, message: "send refused: \(why.rawValue)")
            }
            if !object.sends.contains(where: { $0.auxID == auxID }) {
                vm.setSendEnabled(from: id, to: auxID, enabled: true)     // a silent entry, -inf
            }
            guard vm.setSendPosition(from: id, to: auxID, position) else {
                throw CommandError(code: .invalid_state, message: "this object cannot hold a send")
            }
            if let follows { vm.setSendFollowsMix(from: id, to: auxID, follows) }
            let now = vm.find(id: id)!
            var out: [String: JSONValue] = ["id": .string(id.uuidString), "aux": .string(auxID.uuidString),
                                            "level_db": .number(Double(vm.sendLevel(from: id, to: auxID)))]
            for (k, v) in CommandAdapters.sendPositionFields(of: now, send: now.sends.first { $0.auxID == auxID }!) { out[k] = v }
            return .object(out)
        }

        register("send.set_level",
                 summary: "Sets (or creates) the level of a send towards an aux.",
                 params: [ParamSpec("id", "uuid", "Sending object."),
                          ParamSpec("aux", "uuid", "Receiving aux."),
                          ParamSpec("db", "number", "Level, in dB.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let auxID = try p.uuid("aux")
            try CommandAdapters.checkSendPair(id, auxID, in: vm)
            let db = try p.double("db")
            vm.setSendLevel(from: id, to: auxID, levelDb: Float(db))
            CommandQuestion.noteLimit("db", asked: db, kept: Double(vm.sendLevel(from: id, to: auxID)))
            return .object(["id": .string(id.uuidString),
                            "aux": .string(auxID.uuidString),
                            "level_db": .number(Double(vm.sendLevel(from: id, to: auxID))),
                            "routed": .bool(vm.sendStatus(from: id, to: auxID, using: vm.sendStatusNow()) == .active)])
        }

        register("send.adjust_level",
                 summary: "Moves the send level BY a delta over the SELECTION — the path the "
                        + "hand's gestures take (the Send tool's knob, the wheel, the inspector's "
                        + "box). A send whose level carries an automation CURVE is left alone: "
                        + "the curve is what is heard, and a knob that answered would be changing "
                        + "nothing (see `automated` in send.list). Absolute setting, and exact "
                        + "even under a curve, since it is the machine's door: send.set_level.",
                 params: [ParamSpec("aux", "uuid", "Receiving aux."),
                          ParamSpec("db", "number", "Travel in dB, added to each current level."),
                          ParamSpec("ids", "array<uuid>", required: false,
                                    "Sending objects; default = current selection.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let auxID = try p.uuid("aux")
            guard let aux = vm.find(id: auxID), aux.isAux else {
                throw CommandError(code: .bad_params,
                                   message: "not an aux: \(auxID.uuidString)")
            }
            // The selection is what the selection-level setter reads, exactly as the hand leaves
            // it: `ids` merely lays it down first.
            if p.raw["ids"] != nil {
                vm.selectIDs(Set(try CommandAdapters.existingIDs(try p.uuids("ids"), in: vm)))
            }
            let touched = vm.selectedSendersWithFreeLevel(toAux: auxID)
            vm.adjustSendLevelSelected(toAux: auxID, deltaDb: Float(try p.double("db")))
            return .object(["aux": .string(auxID.uuidString),
                            "count": .int(touched.count),
                            "moved": .array(touched.map { .string($0.uuidString) }),
                            // Those the curve holds: named rather than merely absent, so a script
                            // can tell 'out of scope' from 'locked by an automation'.
                            "locked": .array(vm.selectedSenders(toAux: auxID)
                                               .filter { !touched.contains($0) }
                                               .map { .string($0.uuidString) })])
        }

        register("send.enable",
                 summary: "Turns a send on or off (without losing its level). One that cannot run is not turned on.",
                 params: [ParamSpec("id", "uuid", "Sending object."),
                          ParamSpec("aux", "uuid", "Receiving aux."),
                          ParamSpec("enabled", "bool", "true = send active.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let auxID = try p.uuid("aux")
            try CommandAdapters.checkSendPair(id, auxID, in: vm)
            let on = try p.bool("enabled")
            if on, !vm.isSendEnabled(from: id, to: auxID), let why = vm.sendCreationRefusal(from: id, to: auxID) {
                throw CommandError(code: .invalid_state, message: "send refused: \(why.rawValue)")
            }
            vm.setSendEnabled(from: id, to: auxID, enabled: on)
            return .object(["id": .string(id.uuidString),
                            "aux": .string(auxID.uuidString),
                            "enabled": .bool(vm.isSendEnabled(from: id, to: auxID)),
                            "routed": .bool(vm.sendStatus(from: id, to: auxID, using: vm.sendStatusNow()) == .active)])
        }

        // MARK: Selecting, copying and pasting the send cards (the signal view's gestures)

        register("send.select",
                 summary: "Selects send cards of an object (and gives the cards the keyboard: ⌫ ⌘C ⌘V). "
                        + "Exclusive with the plugin cards' selection. `mode`: replace (default) | add | "
                        + "toggle | range (from the cards already held to the first of `auxes`, in the "
                        + "sender's order of sends). Absent or empty `auxes`: selects nothing but the cards "
                        + "still take the keyboard.",
                 params: [ParamSpec("id", "uuid", "Sending object."),
                          ParamSpec("auxes", "uuid[]", required: false, "The sends to select, by aux."),
                          ParamSpec("mode", "string", required: false, "replace | add | toggle | range.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard let object = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            let auxes = p.raw["auxes"] == nil ? [] : try p.uuids("auxes")
            for a in auxes where !object.sends.contains(where: { $0.auxID == a }) {
                throw CommandError(code: .not_found, message: "no send from \(id.uuidString) to \(a.uuidString)")
            }
            let held = vm.selectedSendSenderID == id ? vm.selectedSendAuxIDs : []
            switch try p.string("mode", or: "replace") {
            case "replace": vm.setSendSelection(Set(auxes), sender: id)
            case "add":     vm.setSendSelection(held.union(auxes), sender: id)
            case "toggle":  vm.setSendSelection(held.symmetricDifference(auxes), sender: id)
            case "range":
                guard let first = auxes.first else {
                    throw CommandError(code: .bad_params, message: "'range' needs the aux clicked in `auxes`")
                }
                vm.clickSendCard(first, sender: id, flags: .shift, order: object.sends.map(\.auxID))
            default:
                throw CommandError(code: .bad_params, message: "unknown mode (replace · add · toggle · range)")
            }
            return .object(["id": .string(id.uuidString),
                            "auxes": .array(vm.orderedSelectedSendAuxIDs().map { .string($0.uuidString) }),
                            "count": .int(vm.orderedSelectedSendAuxIDs().count)])
        }

        register("send.selection",
                 summary: "The send cards selected (in their sender's order of sends), whether they hold the "
                        + "keyboard, and what the send clipboard holds.",
                 params: []) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            var out: [String: JSONValue] = [
                "auxes": .array(vm.orderedSelectedSendAuxIDs().map { .string($0.uuidString) }),
                "count": .int(vm.orderedSelectedSendAuxIDs().count),
                "has_keyboard": .bool(vm.sendSurfaceHasKeyboard),
                "clipboard": .int(vm.sendClipboard?.entries.count ?? 0),
                "clipboard_live": .bool(vm.sendClipboardIsLive)]
            out["id"] = vm.selectedSendSenderID.map { .string($0.uuidString) } ?? .null
            return .object(out)
        }

        register("send.deselect",
                 summary: "Clears the send card selection and gives the keyboard back to the timeline.",
                 params: [], undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            vm.clearSendSelection()
            return .object(["id": .null, "count": .int(0)])
        }

        register("send.remove_selected",
                 summary: "⌫ on the selected send cards: deletes them in ONE undo step (entry, marker, level "
                        + "curve, plugins) and gives the keyboard back. `invalid_state` when none is selected.",
                 params: [], undo: .handled) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            let n = vm.removeSelectedSends()
            guard n > 0 else {
                throw CommandError(code: .invalid_state, message: "no send card selected")
            }
            return .object(["removed": .int(n)])
        }

        register("send.reset_level",
                 summary: "The Send tool's DOUBLE CLICK on a knob column: the send of `id` towards `aux` goes back "
                        + "to -inf (`sendResetDb`), and so does that send of every other selected object (the "
                        + "drag's reach; `id` joins the selection if it was not in it). A send under a curve "
                        + "resets nothing. ONE undo step. `changed` = whether anything moved.",
                 params: [ParamSpec("id", "uuid", "The object grabbed."),
                          ParamSpec("aux", "uuid", "Receiving aux.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            let auxID = try p.uuid("aux")
            try CommandAdapters.checkSendPair(id, auxID, in: vm)
            return .object(["changed": .bool(vm.resetSendLevelFromHand(grabbed: id, toAux: auxID))])
        }

        register("send.reset_selected",
                 summary: "⌫ with the Send tool: EVERY send of the selected objects goes back to -inf (the objects "
                        + "stay; a send under a curve is left alone). ONE undo step, none when nothing moved. "
                        + "`reset` = how many sends moved.",
                 params: [], undo: .handled) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            return .object(["reset": .int(vm.resetSelectedObjectsSends())])
        }

        register("send.copy",
                 summary: "⌘C on the selected send cards: level, switch, position, the mini-chain's plugins "
                        + "(deep copy, live states) and the level's curve go on the send clipboard.",
                 params: [], undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            let n = vm.copySelectedSends()
            guard n > 0 else {
                throw CommandError(code: .invalid_state, message: "no send card selected")
            }
            return .object(["copied": .int(n), "clipboard": .int(vm.sendClipboard?.entries.count ?? 0)])
        }

        register("send.paste",
                 summary: "⌘V of the send clipboard onto `ids` (default: the objects selected). Each send is laid "
                        + "towards its aux; one that already goes there is OVERWRITTEN (level, switch, position, "
                        + "plugins with fresh ids, level curve). A target the plan refuses, an aux the project "
                        + "does not hold and an aux or picture target are ignored. ONE undo step. `laid` = how many "
                        + "sends were laid over all the targets; 0 is a no-op (no undo point).",
                 params: [ParamSpec("ids", "uuid[]", required: false, "Objects to paste onto (default: the selection.)")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard vm.sendClipboard != nil else {
                throw CommandError(code: .invalid_state, message: "the send clipboard is empty")
            }
            let laid: Int
            if p.raw["ids"] != nil {
                let ids = try p.uuids("ids")
                for id in ids where vm.find(id: id) == nil {
                    throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
                }
                laid = vm.pasteSends(onto: ids)
            } else {
                laid = vm.pasteSendsOntoSelection()
            }
            return .object(["laid": .int(laid)])
        }

        #if DEBUG
        register("debug.selection_send_scope",
                 summary: """
                 DEBUG. The ORACLE of the multiple selection's caches: for the LIVE selection, \
                 puts the cached path (`parentIDMap`, `allAuxes`, `sendScope(forSenders:)`, \
                 `multiSelectionSnapshot`: what the inspector reads) next to the reference it \
                 replaced (a plain tree walk, no cache — `_reference…`), and answers every \
                 disagreement in `mismatches` (empty = agreement, `ok: true`). Call it after any \
                 mutation that has to invalidate a cache; it changes nothing. `parent_sample` \
                 bounds how many objects have their `parentGroup(for:)` compared with the walk \
                 (default 400; the selected ones are always compared). `new_ms` / `reference_ms` \
                 are the two costs. Not present in Release builds.
                 """,
                 params: [ParamSpec("parent_sample", "int", required: false,
                                    "How many objects to compare parent lookups on (default 400).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let r = vm._selectionSendScopeAudit(parentSample: max(1, try p.int("parent_sample", or: 400)))
            var out: [String: JSONValue] = ["ok": .bool(r.mismatches.isEmpty),
                                            "mismatches": .array(r.mismatches.prefix(20).map { .string($0) }),
                                            "mismatch_count": .int(r.mismatches.count),
                                            "new_ms": .number(r.newMs),
                                            "reference_ms": .number(r.referenceMs)]
            for (k, v) in r.info { out[k] = .int(v) }
            return .object(out)
        }
        #endif
    }
}
