import Foundation

// MARK: - Control mapping (`mapping.*`) — docs/plan_midi_mapping.md, section 4

/// INCREMENT 1 of the mapping work: the CRUD on the project's mappings and nothing that LISTENS —
/// `mapping.list`, `add`, `update`, `remove`. Writing a mapping here changes the model and the file;
/// no MIDI message reaches it yet (increment 2), nothing is applied to a target (increment 3).
///
/// Making, changing or removing a mapping is one undo point (`undo: .handled`: the model lays it) and they
/// mark the project modified.
///
/// Two JSON shapes, on purpose, and worth knowing:
///  - a SOURCE is spelled as the session file spells it (`type`, `device`, `channel`, `number` / `note`,
///    `keyCode`, `modifiers`, `display`) — a source read from the file or from `mapping.list` can be handed to
///    `mapping.add` as it is;
///  - a TARGET is spelled the way the rest of the command API spells things (snake_case ids, a `param` as
///    `"volume"` / `"pan"` / `"send:<aux>"` / `"plugin:<key>:<paramID>"`): `{type: "param", object_id, param}`,
///    `{type: "stemPlugin", stem_id, plugin_key, param_id}` (`stem_id: "main"` is the Main),
///    `{type: "objectSwitch", object_id, kind: "mute"|"solo"}`, `{type: "action", action}`.
/// `mapping.list` answers in those same two shapes, so what it returns round-trips through `add`.
extension CommandRegistry {

    // MARK: Parsing — source

    private static func badParams(_ message: String) -> CommandError {
        CommandError(code: .bad_params, message: message)
    }

    private static func objectField(_ raw: JSONValue?, _ name: String) throws -> [String: JSONValue] {
        guard let o = raw?.objectValue else { throw badParams("'\(name)' must be an object") }
        return o
    }

    private static func intField(_ o: [String: JSONValue], _ key: String, in range: ClosedRange<Int>,
                                 _ what: String) throws -> Int {
        guard let v = o[key]?.intValue, range.contains(v) else {
            throw badParams("\(what): '\(key)' must be an integer in \(range.lowerBound)…\(range.upperBound)")
        }
        return v
    }

    static func controlSource(from raw: JSONValue?) throws -> ControlSource {
        let o = try objectField(raw, "source")
        guard let type = o["type"]?.stringValue else { throw badParams("source: 'type' is required") }
        func device() throws -> MidiDeviceRef {
            let d = try objectField(o["device"], "source.device")
            guard let id = d["id"]?.stringValue, !id.isEmpty else {
                throw badParams("source.device: 'id' (the device id of `midi.*` / `input.list`) is required")
            }
            return MidiDeviceRef(id: id, name: d["name"]?.stringValue ?? "")
        }
        switch type {
        case "midiCC":
            return .midiCC(device: try device(),
                           channel: try intField(o, "channel", in: 1...16, "source"),
                           number: try intField(o, "number", in: 0...127, "source"))
        case "midiNote":
            return .midiNote(device: try device(),
                             channel: try intField(o, "channel", in: 1...16, "source"),
                             note: try intField(o, "note", in: 0...127, "source"))
        case "key":
            guard let code = (o["keyCode"] ?? o["key_code"])?.intValue, (0...0xFFFF).contains(code) else {
                throw badParams("source: 'keyCode' (the PHYSICAL key code, 0…65535) is required")
            }
            var modifiers: KeyModifiers = []
            if let m = o["modifiers"] {
                var names: [String]?
                if let single = m.stringValue {
                    names = [single]
                } else if let list = m.arrayValue {
                    let strings = list.compactMap(\.stringValue)
                    names = strings.count == list.count ? strings : nil
                }
                guard let names, let set = KeyModifiers(names: names) else {
                    throw badParams("source: 'modifiers' must be a list of alt, cmd, ctrl, shift")
                }
                modifiers = set
            }
            return .key(KeyChord(keyCode: UInt16(code), modifiers: modifiers,
                                 display: o["display"]?.stringValue ?? ""))
        case "osc":
            guard let a = o["address"]?.stringValue, a.hasPrefix("/"), a.count > 1 else {
                throw badParams("source: 'address' (an OSC address, « /1/fader1 ») is required")
            }
            return .osc(address: a)
        default:
            throw badParams("source: unknown type '\(type)' (midiCC, midiNote, key, osc)")
        }
    }

    // MARK: Parsing — target

    /// A target as the API spells it, CHECKED against the project: an object, a bus or a plugin that is not there
    /// is `not_found` (an orphan can only come to exist later, when its target is deleted).
    static func controlTarget(from raw: JSONValue?, in vm: EditViewModel) throws -> ControlTarget {
        let o = try objectField(raw, "target")
        guard let type = o["type"]?.stringValue else { throw badParams("target: 'type' is required") }
        func uuid(_ key: String) throws -> UUID {
            guard let s = o[key]?.stringValue, let id = UUID(uuidString: s) else {
                throw badParams("target: '\(key)' (a UUID) is required")
            }
            return id
        }
        func notFound(_ message: String) -> CommandError { CommandError(code: .not_found, message: message) }

        let target: ControlTarget
        switch type {
        case "param":
            let id = try uuid("object_id")
            guard let paramRaw = o["param"] else { throw badParams("target: 'param' is required") }
            let ref = try automationParam(CommandParams(["param": paramRaw]))
            switch ref {
            case .chainInGain, .chainOutGain:
                throw badParams("target: '\(automationParamName(ref))' is a legacy trim, nothing can be mapped to it")
            case .speed:
                throw badParams("target: 'speed' is drawn, not mapped — a controller cannot move a clip's length")
            case .videoEffect:
                throw badParams("target: an image effect's parameter cannot be mapped (yet)")
            case .volume, .pan, .send, .plugin: break
            }
            target = .param(objectID: id, ref: ref)
        case "stemPlugin":
            let stemID: UUID
            if o["stem_id"]?.stringValue == "main" {
                guard !vm.stems.isEmpty else { throw notFound("target: the project has no Main bus") }
                stemID = vm.mainStemID
            } else {
                stemID = try uuid("stem_id")
            }
            guard let paramID = o["param_id"]?.stringValue, !paramID.isEmpty else {
                throw badParams("target: 'param_id' is required")
            }
            target = .stemPlugin(stemID: stemID, pluginKey: try uuid("plugin_key"), paramID: paramID)
        case "objectSwitch":
            guard let kind = o["kind"]?.stringValue.flatMap(SwitchKind.init(rawValue:)) else {
                throw badParams("target: 'kind' must be \"mute\" or \"solo\"")
            }
            target = .objectSwitch(objectID: try uuid("object_id"), kind: kind)
        case "action":
            guard let id = o["action"]?.stringValue else { throw badParams("target: 'action' (an action id) is required") }
            guard let action = MappableAction(knownID: id) else {
                throw badParams("target: unknown action '\(id)' (transport.* and nav.* only: "
                              + MappableAction.catalogue.map(\.id).joined(separator: ", ") + ")")
            }
            target = .action(action)
        default:
            throw badParams("target: unknown type '\(type)' (param, stemPlugin, objectSwitch, action)")
        }

        if !vm.controlTargetResolves(target) {
            switch target {
            case .param(let id, let ref):
                throw notFound(vm.find(id: id) == nil ? "target: no object \(id.uuidString)"
                                                      : "target: object \(id.uuidString) has no '\(automationParamName(ref))'")
            case .stemPlugin(let stemID, let key, _):
                throw notFound(vm.stems.contains { $0.id == stemID }
                               ? "target: plugin \(key.uuidString) is not in that bus's chain"
                               : "target: no bus \(stemID.uuidString)")
            case .objectSwitch(let id, _):
                throw notFound("target: no object \(id.uuidString)")
            case .action:
                break
            }
        }
        return target
    }

    // MARK: Parsing — options

    private static func parseMode(_ raw: JSONValue) throws -> ControlMapping.Mode {
        guard let s = raw.stringValue, let m = ControlMapping.Mode(rawValue: s) else {
            throw badParams("'mode' must be continuous, toggle or momentary")
        }
        return m
    }

    private static func parseTakeover(_ raw: JSONValue) throws -> ControlMapping.Takeover {
        guard let s = raw.stringValue, let t = ControlMapping.Takeover(rawValue: s) else {
            throw badParams("'takeover' must be jump or scaled")
        }
        return t
    }

    private static func parseBound(_ raw: JSONValue, _ key: String) throws -> Float? {
        if case .null = raw { return nil }
        guard let d = raw.doubleValue, d.isFinite else { throw badParams("'\(key)' must be a number (or null)") }
        return Float(d)
    }

    /// The rules a stored mapping obeys, whoever wrote it: the mode must be one the pair can have, and the ends
    /// must belong to a target that has a travel; beyond its limits they are brought back to them, and the answer says so.
    private static func validate(_ m: inout ControlMapping) throws {
        if m.mode == .continuous, !ControlMapping.allowsContinuous(source: m.source, target: m.target) {
            throw badParams("mode 'continuous' is only for a CC on a parameter — a note, a key, a switch or an action "
                          + "is a button (toggle or momentary)")
        }
        for (key, end) in [("min", \ControlMapping.minValue), ("max", \ControlMapping.maxValue)] {
            guard let value = m[keyPath: end] else { continue }
            guard let limits = ControlTargetLaw.limits(for: m.target) else {
                throw badParams("'\(key)' makes no sense for this target: it has no travel")
            }
            m[keyPath: end] = value.clamped(to: limits)
            CommandQuestion.noteLimit(key, asked: Double(value), kept: Double(value.clamped(to: limits)))
        }
    }

    // MARK: Writing JSON

    private static func number(_ v: Float) -> JSONValue {
        // The decimal the Float prints as (-47.6, not -47.599998…).
        .number(Double(String(describing: v)) ?? Double(v))
    }

    static func controlSourceJSON(_ s: ControlSource) -> JSONValue {
        func device(_ d: MidiDeviceRef) -> JSONValue { .object(["id": .string(d.id), "name": .string(d.name)]) }
        switch s {
        case .midiCC(let d, let channel, let n):
            return .object(["type": "midiCC", "device": device(d), "channel": .int(channel), "number": .int(n)])
        case .midiNote(let d, let channel, let n):
            return .object(["type": "midiNote", "device": device(d), "channel": .int(channel), "note": .int(n)])
        case .key(let chord):
            return .object(["type": "key", "keyCode": .int(Int(chord.keyCode)),
                            "modifiers": .array(chord.modifiers.names.map { .string($0) }),
                            "display": .string(chord.display)])
        case .osc(let address):
            return .object(["type": "osc", "address": .string(address)])
        }
    }

    static func controlTargetJSON(_ t: ControlTarget) -> JSONValue {
        switch t {
        case .param(let id, let ref):
            return .object(["type": "param", "object_id": .string(id.uuidString),
                            "param": .string(automationParamName(ref))])
        case .stemPlugin(let stemID, let key, let paramID):
            return .object(["type": "stemPlugin", "stem_id": .string(stemID.uuidString),
                            "plugin_key": .string(key.uuidString), "param_id": .string(paramID)])
        case .objectSwitch(let id, let kind):
            return .object(["type": "objectSwitch", "object_id": .string(id.uuidString), "kind": .string(kind.rawValue)])
        case .action(let a):
            return .object(["type": "action", "action": .string(a.id), "known": .bool(a.isKnown)])
        }
    }

    /// One mapping, as `mapping.list` shows it. `min` / `max` are what the file stores (null = the law's default);
    /// `range` is what the mapping really uses (null for a target with no travel). `target_found` is a MODEL
    /// question (the object, the bus, the plugin are there) — whether it is also ACTIVE at the head is increment 3's.
    static func controlMappingJSON(_ m: ControlMapping, in vm: EditViewModel) -> JSONValue {
        var o: [String: JSONValue] = [
            "id": .string(m.id.uuidString),
            "source": controlSourceJSON(m.source),
            "target": controlTargetJSON(m.target),
            "mode": .string(m.mode.rawValue),
            "effective_mode": .string(m.effectiveMode.rawValue),
            "takeover": .string(m.takeover.rawValue),
            "invert": .bool(m.invert),
            "min": m.minValue.map { number($0) } ?? .null,
            "max": m.maxValue.map { number($0) } ?? .null,
            "feedback": .bool(m.feedback),
            "target_found": .bool(vm.controlTargetResolves(m.target)),
        ]
        if let b = ControlTargetLaw.bounds(of: m) {
            o["range"] = .object(["min": number(b.min), "max": number(b.max)])
        } else {
            o["range"] = .null
        }
        // What the window's Expert columns show: the same travel, normalised (min ≤ max, the direction in `invert`) —
        // `min > max` and a ticked `invert` are one and the same thing (@see `ControlExpert`).
        if let t = ControlExpert.travel(of: m) {
            o["display"] = .object(["min": number(t.lo), "max": number(t.hi), "invert": .bool(t.inverted)])
        } else {
            o["display"] = .null
        }
        o["modes"] = .array(ControlExpert.offeredModes(for: m).map { .string($0.rawValue) })
        return .object(o)
    }

    static func controlOutcomeJSON(_ o: ControlEventBus.Outcome) -> JSONValue {
        .object(["mapping_id": .string(o.mappingID.uuidString),
                 "kind": .string(o.kind.rawValue),
                 "ran": .bool(o.ran),
                 "reason": o.reason.map { JSONValue.string($0) } ?? .null,
                 "value": o.value.map { number($0) } ?? .null,
                 "action": o.action.map { JSONValue.string($0) } ?? .null])
    }

    /// Whether an action needs the timeline on screen: zoom and scroll answer `no_interface` headless.
    static func controlActionNeedsInterface(_ a: MappableAction) -> Bool {
        switch a {
        case .navZoomIn, .navZoomOut, .navScrollLeft, .navScrollRight: return true
        default: return false
        }
    }

    // MARK: What a cut does to the mappings (increment 3b — docs/plan_midi_mapping.md 2.17)

    /// The parameter every command that can cut an object in two takes: the answer to the question a cut puts to the
    /// mappings aimed at that object, given in advance. Absent = the session's policy (`mapping.set_cut_policy`).
    static let mappingOnCutSpec = ParamSpec(
        "mapping_on_cut", "string", required: false,
        "What becomes of the MAPPINGS aimed at an object this cut leaves in two pieces: 'left' (they stay on the left piece), "
      + "'right' (they move to the right one), 'both' (they stay AND an independent copy aims at the right piece) or 'remove'. "
      + "Absent = the session's policy (`mapping.set_cut_policy`, default 'left' — the interface would ask). A cut that keeps "
      + "one side asks nothing: the mappings follow the survivor. The answer says what was done (`mapping_*`).")

    /// What becomes of the plugins of the copies a command makes (@see EditViewModel+CopiedPlugins, which reads it).
    static let copiedPluginsSpec = ParamSpec(
        "copied_plugins", "string", required: false,
        "What the copies do with the PLUGINS: 'link' (an FX link shared with the original), 'copy' (their own, with the "
      + "same settings; an FX link already there stays shared) or 'none' (no plugin, no FX link; the gain stages stay). "
      + "Absent = 'link' — the interface would ask.")

    static func checkCopiedPlugins(_ p: CommandParams) throws {
        guard p.raw["copied_plugins"] != nil else { return }
        guard CopiedPluginsChoice(rawValue: try p.string("copied_plugins")) != nil else {
            throw badParams("'copied_plugins': link, copy or none was expected")
        }
    }

    /// "Réunir" (@see EditViewModel+TimeJoin): join the groups a zone gesture would cut, or keep them cut.
    static let joinGroupsSpec = ParamSpec(
        "join_groups", "bool", required: false,
        "true = the groups the zone would cut are JOINED (not cut: the gesture happens inside them, their window "
      + "grows or shrinks, no FX link); false = cut as before. Absent = the interface asks; headless, journalled and "
      + "answered false.")

    static func joinGroups(from p: CommandParams) throws -> Bool? {
        guard p.raw["join_groups"] != nil else { return nil }
        return try p.bool("join_groups")
    }

    static func mappingOnCut(from p: CommandParams) throws -> MappingCutChoice? {
        guard p.raw["mapping_on_cut"] != nil else { return nil }
        let name = try p.string("mapping_on_cut")
        guard let c = MappingCutChoice(rawValue: name) else {
            throw badParams("'mapping_on_cut': left, right, both or remove was expected")
        }
        return c
    }

    /// What the last gesture did to the mappings, as the commands that cut append it to their answer: the answer used, the
    /// ids re-aimed, copied (`mapping_added`, the NEW ids), removed, and those that could not follow (a plugin with no
    /// counterpart on the right piece). `mapping_cancelled` only when a question was cancelled (never over the API).
    static func mappingCutJSON(_ vm: EditViewModel) -> [String: JSONValue] {
        let o = vm.controlRuntime.lastCutOutcome
        func ids(_ list: [UUID]) -> JSONValue { .array(list.map { .string($0.uuidString) }) }
        return ["mapping_cut_choice": o.choice.map { JSONValue.string($0.rawValue) } ?? .null,
                "mapping_retargeted": ids(o.effect.retargeted.map(\.mapping)),
                "mapping_added": ids(o.effect.added.map(\.mapping.id)),
                "mapping_removed": ids(o.effect.removed.map(\.mapping.id)),
                "mapping_unresolved": ids(o.effect.unresolved)]
    }

    // MARK: Registration

    func registerMappingCommands() {

        register("mapping.set_cut_policy",
                 summary: """
                 What the session answers by itself when a cut leaves in two an object that mappings are aimed at (plan 2.17): \
                 'ask' (the default — the interface asks Left / Right / Both / Remove / Cancel; a headless session, or a \
                 dialogue policy other than 'ask', cannot be asked and answers 'left' after writing the question in \
                 `app.dialogs` with kind `mapping_cut`), or 'left' | 'right' | 'both' | 'remove' to always answer the same \
                 and never ask. A command's own `mapping_on_cut` wins over it. Session only (not saved in the project, not \
                 in the undo). Answers `policy`.
                 """,
                 params: [ParamSpec("policy", "string", "ask | left | right | both | remove")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let name = try p.string("policy")
            guard let policy = MappingCutPolicy(name: name) else {
                throw Self.badParams("'policy': ask, left, right, both or remove was expected")
            }
            vm.controlRuntime.cutPolicy = policy
            return .object(["policy": .string(policy.name)])
        }

        register("mapping.cut_policy",
                 summary: "The session's answer to the question a cut puts to the mappings (`mapping.set_cut_policy`), and what the last gesture that met mappings did: `last` = {choice, asked, cancelled, retargeted, added, removed, unresolved}.",
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            let rt = vm.controlRuntime
            let o = rt.lastCutOutcome
            func ids(_ list: [UUID]) -> JSONValue { .array(list.map { .string($0.uuidString) }) }
            return .object(["policy": .string(rt.cutPolicy.name),
                            "last": .object(["choice": o.choice.map { JSONValue.string($0.rawValue) } ?? .null,
                                             "asked": .bool(o.asked), "cancelled": .bool(o.cancelled),
                                             "retargeted": ids(o.effect.retargeted.map(\.mapping)),
                                             "added": ids(o.effect.added.map(\.mapping.id)),
                                             "removed": ids(o.effect.removed.map(\.mapping.id)),
                                             "unresolved": ids(o.effect.unresolved)])])
        }

        register("mapping.list",
                 summary: """
                 The project's control mappings (which controller key, MIDI CC or note drives which parameter, switch or \
                 action), in the order they were made. Each: `id`, `source` ({type: midiCC|midiNote|key, …} as the session \
                 file spells it), `target` ({type: param|stemPlugin|objectSwitch|action, …}, snake_case ids), `mode` \
                 (continuous|toggle|momentary), `effective_mode` (what a pair that cannot be continuous is read as), \
                 `takeover` (jump|scaled), `invert`, `min` / `max` (the file's, null = the target's default), `range` (the ends \
                 really used, in the target's units; null for a switch or an action), `feedback`, `target_found` (the object, \
                 bus or plugin is in the project — an orphan answers false), `active_now` (the target is under the head — or at `t` — \
                 and found, and the source live), `device_present` (the device is plugged in; a key is always there), \
                 `source_label` / `target_label` (what the MIDI mapping window shows), `conflict` (a KEY the app, the system or the \
                 computer keyboard already uses: `{kind: app|system|reserved, label, shortcut_id}` — the mapping is kept, flagged and \
                 inert, and `active_now` is false; null = none). `active_only` keeps the active ones. \
                 Outside the undo. Mappings are saved in the project (format 40).
                 """,
                 params: [ParamSpec("source", "string", required: false,
                                    "Only the sources of this family: \"midi\", \"key\" or \"all\" (default)."),
                          ParamSpec("active_only", "bool", required: false,
                                    "Only the mappings whose target is active at the head (or at `t`) — the window's « active objects » filter (default false)."),
                          ParamSpec("t", "number", required: false,
                                    "Read the activity at this instant (seconds) instead of at the head.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let filter = try p.string("source", or: "all")
            guard let sources = ControlLearn.Sources(rawValue: filter) else {
                throw Self.badParams("'source' must be midi, key or all")
            }
            let activeOnly = try p.bool("active_only", or: false)
            var at: Double? = nil
            if p.raw["t"] != nil {
                guard let d = p.raw["t"]?.doubleValue, d.isFinite else { throw Self.badParams("'t' must be a number of seconds") }
                at = d
            }
            let rows = vm.controlMappingRows(activeOnly: activeOnly, sources: sources, at: at)
            let list = rows.map { row -> JSONValue in
                var o = Self.controlMappingJSON(row.mapping, in: vm).objectValue ?? [:]
                o["active_now"] = .bool(row.activeNow)
                o["device_present"] = .bool(row.sourceLive)
                o["source_label"] = .string(row.sourceLabel)
                o["target_label"] = .string(row.targetLabel)
                o["conflict"] = row.conflict.map { c in
                    JSONValue.object(["kind": .string(c.kind), "label": .string(c.label), "shortcut_id": .string(c.shortcutID)])
                } ?? .null
                return .object(o)
            }
            return .object(["mappings": .array(list), "count": .int(list.count),
                            "total": .int(vm.controlMappings.count)])
        }

        register("mapping.add",
                 summary: """
                 Adds a mapping and answers it (`mapping`). `source` — {type: "midiCC", device: {id, name?}, channel 1-16, \
                 number 0-127} | {type: "midiNote", device, channel, note} | {type: "key", keyCode, modifiers?: [alt|cmd|ctrl|\
                 shift], display?}. `target` — {type: "param", object_id, param: "volume"|"pan"|"send:<aux>"|"plugin:<key>:\
                 <paramID>"} | {type: "stemPlugin", stem_id (or "main"), plugin_key, param_id} | {type: "objectSwitch", \
                 object_id, kind: "mute"|"solo"} | {type: "action", action: <id of the catalogue: transport.playStop, transport.play, \
                 transport.stop, transport.pause, transport.record, transport.loop, transport.toStart, nav.nextMarker, \
                 nav.prevMarker, nav.zoomIn, nav.zoomOut, nav.scrollLeft, nav.scrollRight>}. The target must exist \
                 (`not_found` otherwise). `mode` defaults to continuous for a CC on a parameter and to toggle for anything else; \
                 `continuous` is refused (`bad_params`) for a note, a key, a switch or an action — a gain stage's mute is a switch, like an object's. `min` / `max` in the target's \
                 units (dB for a volume or a send, -1…1 for a pan, 0…1 for a plugin), inside its limits; min > max is the same \
                 as `invert`; a switch or an action has no travel to bound. A KEY the app, its menu or the system already uses is \
                 refused (`invalid_state`, `details.taken_by` {id, label, kind} — `mapping.shortcuts` lists them), and so is a bare \
                 letter of the Computer Keyboard input (`details.reserved`; the same letter with ⌘ ⌥ ⌃ or ⇧ is accepted if the app \
                 does not use that combination). NOT checked: that a device is plugged in. One undo point; marks the project modified.
                 """,
                 params: [ParamSpec("source", "object", "The control (see the summary)."),
                          ParamSpec("target", "object", "What it drives (see the summary)."),
                          ParamSpec("mode", "string", required: false, "continuous | toggle | momentary."),
                          ParamSpec("takeover", "string", required: false, "scaled (default) | jump."),
                          ParamSpec("invert", "bool", required: false, "Reverse the travel (default false)."),
                          ParamSpec("min", "number", required: false, "Value at the control's low end, in the target's units."),
                          ParamSpec("max", "number", required: false, "Value at the control's high end, in the target's units."),
                          ParamSpec("feedback", "bool", required: false, "Send the target's value back to the controller's LEDs, on the output of the device's name (default false; @see mapping.feedback).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let source = try Self.controlSource(from: p.raw["source"])
            let target = try Self.controlTarget(from: p.raw["target"], in: vm)
            var m = ControlMapping(source: source, target: target,
                                   mode: ControlMapping.defaultMode(source: source, target: target))
            if let v = p.raw["mode"] { m.mode = try Self.parseMode(v) }
            if let v = p.raw["takeover"] { m.takeover = try Self.parseTakeover(v) }
            if p.raw["invert"] != nil { m.invert = try p.bool("invert") }
            if let v = p.raw["min"] { m.minValue = try Self.parseBound(v, "min") }
            if let v = p.raw["max"] { m.maxValue = try Self.parseBound(v, "max") }
            if p.raw["feedback"] != nil { m.feedback = try p.bool("feedback") }
            try Self.validate(&m)
            if case .key(let chord) = m.source { try Self.refuseTakenKey(chord, in: vm) }
            vm.addControlMapping(m)
            return .object(["mapping": Self.controlMappingJSON(m, in: vm), "count": .int(vm.controlMappings.count)])
        }

        register("mapping.update",
                 summary: """
                 Changes a mapping (`id`) and answers it (`mapping`). Any of `source`, `target`, `mode`, `takeover`, `invert`, \
                 `min`, `max`, `feedback`, spelled as in `mapping.add` (`min` / `max` null = back to the target's default). A new `min` / \
                 `max` moves an active target at once to where the controller stands on the new travel (nothing if it never moved). A \
                 `source` or `target` change that leaves a `continuous` mapping a pair that cannot be continuous, with no `mode` \
                 given, makes it toggle. The same rules as `add` apply to the result (`bad_params`, `not_found`, and `invalid_state` for a key that is \
                 taken — checked only when `source` is given). One undo point, and the project marked modified, when something changed.
                 """,
                 params: [ParamSpec("id", "uuid", "The mapping."),
                          ParamSpec("source", "object", required: false, "A new control."),
                          ParamSpec("target", "object", required: false, "A new target."),
                          ParamSpec("mode", "string", required: false, "continuous | toggle | momentary."),
                          ParamSpec("takeover", "string", required: false, "scaled | jump."),
                          ParamSpec("invert", "bool", required: false, "Reverse the travel."),
                          ParamSpec("min", "number", required: false, "In the target's units; null = default."),
                          ParamSpec("max", "number", required: false, "In the target's units; null = default."),
                          ParamSpec("feedback", "bool", required: false, "Send the value back to the controller.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard var m = vm.controlMapping(id: id) else {
                throw CommandError(code: .not_found, message: "no mapping \(id.uuidString)")
            }
            var pairChanged = false
            if p.raw["source"] != nil { m.source = try Self.controlSource(from: p.raw["source"]); pairChanged = true }
            if p.raw["target"] != nil { m.target = try Self.controlTarget(from: p.raw["target"], in: vm); pairChanged = true }
            if let v = p.raw["mode"] {
                m.mode = try Self.parseMode(v)
            } else if pairChanged, m.mode == .continuous,
                      !ControlMapping.allowsContinuous(source: m.source, target: m.target) {
                m.mode = .toggle
            }
            if let v = p.raw["takeover"] { m.takeover = try Self.parseTakeover(v) }
            if p.raw["invert"] != nil { m.invert = try p.bool("invert") }
            if let v = p.raw["min"] { m.minValue = try Self.parseBound(v, "min") }
            if let v = p.raw["max"] { m.maxValue = try Self.parseBound(v, "max") }
            if p.raw["feedback"] != nil { m.feedback = try p.bool("feedback") }
            // A gain stage's mute stored with a travel (a project from before it was read as a switch) stays updatable.
            if m.target.isStageMute {
                if p.raw["mode"] == nil { m.mode = m.effectiveMode }
                if p.raw["min"] == nil { m.minValue = nil }
                if p.raw["max"] == nil { m.maxValue = nil }
            }
            try Self.validate(&m)
            // Only a source the caller wrote is checked: a mapping already in conflict (a file edited by hand, a key the app
            // took since) stays updatable for its other fields.
            if p.raw["source"] != nil, case .key(let chord) = m.source { try Self.refuseTakenKey(chord, in: vm) }
            let stored = m
            vm.updateControlMapping(id: id) { $0 = stored }
            return .object(["mapping": Self.controlMappingJSON(stored, in: vm)])
        }

        register("mapping.remove",
                 summary: "Removes a mapping (`id`). Answers `removed` (the id) and `count` (what is left). One undo point; "
                        + "marks the project modified.",
                 params: [ParamSpec("id", "uuid", "The mapping.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard vm.removeControlMapping(id: id) != nil else {
                throw CommandError(code: .not_found, message: "no mapping \(id.uuidString)")
            }
            return .object(["removed": .string(id.uuidString), "count": .int(vm.controlMappings.count)])
        }

        // MARK: Listening (increment 2)

        register("mapping.midi_filter",
                 summary: """
                 The state of the engine's MIDI filter (engine patch 0052), which sits in front of every incoming MIDI \
                 message and CONSUMES the ones a mapping owns — whether or not the target is active — so that they reach \
                 no instrument, no recording, no « All MIDI Ins ». Answers `installed`, `learning` (while true, EVERY \
                 message of a device is consumed), `devices` (what the engine was last told, per device id: how many CC \
                 and note sources are mapped), `held_notes` (note-ons the filter let through whose note-off has not come: \
                 their note-off will pass too, whatever a mapping says meanwhile — no stuck notes), the counters \
                 `consumed`, `passed`, `ignored` (« All MIDI Ins » and the computer keyboard, never a source), `dropped` \
                 (consumed but lost: the queue to the main thread is bounded), `coalesced` (CCs merged at the drain: of a \
                 run from one source only the last stays, a 0 or a 127 never goes), `delivered` (events handed to the \
                 bus), `queued`, `bus_published`. `learning` sets the \
                 consume-everything state (session-only, never saved, dropped when a project loads; the learning \
                 commands of a later increment will own it); `reset_counters` zeroes the counters. A project loading \
                 consumes nothing. Outside the undo.
                 """,
                 params: [ParamSpec("learning", "bool", required: false, "Consume everything that comes from a device (true) or only what is mapped (false)."),
                          ParamSpec("reset_counters", "bool", required: false, "Zero the counters before answering.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let engine = try CommandContext.shared.requireEngine()
            if let on = try p.optionalBool("learning") { vm.setControlMidiLearning(on) }
            if try p.bool("reset_counters", or: false) { engine.resetControlMidiCounters() }
            vm.recompileControlMidiSnapshot()
            var out = JSONValue.fromFoundation(engine.controlMidiFilterStatus())
            if case .object(var o) = out {
                o["bus_published"] = .int(vm.controlBus.published)
                o["bus_subscribers"] = .int(vm.controlBus.subscriberCount)
                out = .object(o)
            }
            return out
        }

        register("mapping.events.tail",
                 summary: """
                 The last control events the bus received, OLDEST FIRST (up to 512 are kept): `events`, each `{source} \
                 (as `mapping.list` spells one), `payload` ({type: "value", value 0…1} for a CC, {type: "press", velocity \
                 0…1} or {type: "release"} for a note or a key), `raw` (the 0…127 the controller sent, or null), \
                 `origin` ("midi" | "inject" | "key"), `timestamp` (the monotonic clock of the machine, taken when a MIDI message \
                 arrived), `age_ms` (since the main thread published it), `outcomes` (what the router made of it, mapping by \
                 mapping: `{mapping_id, kind: "write"|"action", ran, reason (why not: "unchanged", "target_not_ready", \
                 "no_interface", "already_playing"…), value (a write: what was laid, in the target's units; a switch 1 on / \
                 0 off), action (the catalogue id)}` — empty when nothing is mapped to the source or nothing mapped is active)}, \
                 and `total` (published since the session began). `clear` empties the tail first (a test's start). Outside the undo.
                 """,
                 params: [ParamSpec("n", "int", required: false, "How many (default 50, at most 512)."),
                          ParamSpec("clear", "bool", required: false, "Empty the tail before answering (default false).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            if try p.bool("clear", or: false) { vm.controlBus.clearTail() }
            let n = try p.int("n", or: 50)
            guard (0...ControlEventBus.tailCapacity).contains(n) else {
                throw Self.badParams("'n' must be in 0…\(ControlEventBus.tailCapacity)")
            }
            let now = ProcessInfo.processInfo.systemUptime
            let events = vm.controlBus.tail(n).map { r -> JSONValue in
                let payload: JSONValue
                switch r.event.payload {
                case .value(let v): payload = .object(["type": "value", "value": Self.number(v)])
                case .press(let v): payload = .object(["type": "press", "velocity": Self.number(v)])
                case .release:      payload = .object(["type": "release"])
                }
                return .object(["source": Self.controlSourceJSON(r.event.source),
                                "payload": payload,
                                "raw": r.event.raw.map { JSONValue.int($0) } ?? .null,
                                "origin": .string(r.origin.rawValue),
                                "timestamp": .number(r.event.timestamp),
                                "age_ms": .number(max(0, (now - r.publishedAt) * 1000)),
                                "outcomes": .array(r.outcomes.map(Self.controlOutcomeJSON))])
            }
            return .object(["events": .array(events), "count": .int(events.count),
                            "total": .int(vm.controlBus.published)])
        }

        register("mapping.inject",
                 summary: """
                 Publishes a control event on the bus as if a device had sent it — for tests and, later, for the \
                 sources that live in another process. NOTHING is consumed (the engine's filter is not involved), but the event is routed exactly like a \
                 device's: it is applied to the active targets of the mappings that listen to its source (its device must be one \
                 that is plugged in, like a mapping's), shows in `mapping.events.tail` with its `outcomes`, and reaches the \
                 bus's subscribers. `source` as in `mapping.add`; exactly one of `value` (0…1, for a `midiCC`), `press` \
                 (true, or a velocity 0…1, for a `midiNote` or a `key`) or `release` (true, for a `midiNote` or a `key`) — \
                 a payload that does not fit the source is `bad_params`. Answers the published event, as `mapping.events.tail` \
                 spells it. What it writes lays its own coalesced undo point, the same door as a device.
                 """,
                 params: [ParamSpec("source", "object", "The control (see `mapping.add`)."),
                          ParamSpec("value", "number", required: false, "0…1, for a CC."),
                          ParamSpec("press", "number", required: false, "true or a velocity 0…1, for a note or a key."),
                          ParamSpec("release", "bool", required: false, "true, for a note or a key.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let source = try Self.controlSource(from: p.raw["source"])
            let given = ["value", "press", "release"].filter { p.raw[$0] != nil }
            guard given.count == 1 else { throw Self.badParams("give exactly one of 'value', 'press', 'release'") }
            let payload: ControlEvent.Payload
            var raw: Int?
            switch given[0] {
            case "value":
                guard case .midiCC = source else { throw Self.badParams("'value' is for a midiCC source; a note or a key is pressed and released") }
                guard let v = p.raw["value"]?.doubleValue, (0...1).contains(v) else { throw Self.badParams("'value' must be a number in 0…1") }
                payload = .value(Float(v)); raw = Int((v * 127).rounded())
            case "press":
                if case .midiCC = source { throw Self.badParams("'press' is for a note or a key; a CC carries a 'value'") }
                var velocity = 1.0
                if let v = p.raw["press"]?.doubleValue {
                    guard (0...1).contains(v) else { throw Self.badParams("'press' as a velocity must be in 0…1") }
                    velocity = v
                } else if p.raw["press"]?.boolValue != true {
                    throw Self.badParams("'press' must be true or a velocity 0…1")
                }
                payload = .press(velocity: Float(velocity)); raw = Int((velocity * 127).rounded())
            default:
                if case .midiCC = source { throw Self.badParams("'release' is for a note or a key; a CC carries a 'value'") }
                guard p.raw["release"]?.boolValue == true else { throw Self.badParams("'release' must be true") }
                payload = .release; raw = 0
            }
            let event = ControlEvent(source: source, payload: payload,
                                     timestamp: ProcessInfo.processInfo.systemUptime, raw: raw)
            vm.injectControlEvent(event)
            return .object(["published": .bool(true), "total": .int(vm.controlBus.published)])
        }

        // MARK: Routing, activity, application (increment 3)

        register("mapping.state",
                 summary: """
                 What each mapping is doing now. `position` (seconds) and `position_source` say where the head is read: \
                 "cursor" (stopped), "playhead" (playing), "paused", or "given" when `t` is passed (the activity is asked \
                 at that instant instead). `mappings`, in the project's order: `id`, `target_found` (the object, bus or \
                 plugin is in the project), `source_live` (the device is plugged in; a key is always there), `active_now` \
                 (the target is under the head — an infinite bus, a bus plugin and an action always are — and found, and \
                 the source live), `is_button` (the button rule: a note, a key, a switch, an action or a non-continuous \
                 mode), `last_controller_value` (the last 0…1 its source sent, as sent — null before the first message), \
                 `synced` (its last write put the target on the controller's position; null before one), `engaged` (a \
                 momentary press whose release is still to come). `router`: counters of the session — `events_routed`, \
                 `writes_applied`, `undo_points_opened`, `activity_builds` (O(N) walks of the tree), `activity_adopted` \
                 (the router's own writes that kept the index valid instead of costing a walk), `sources_tracked`. `keys`: the user's \
                 keys — `held` (taken on their press, release still to come), `presses`, `repeats_swallowed`, `releases`, \
                 `forced_releases` (a lost keyUp, or the focus lost), `conflicts` (mappings on a key the app uses: inert). \
                 `reset: true` forgets what the router knows of the controllers (the knobs' positions, the buttons' edges, \
                 the toggles, the undo gesture) and zeroes the counters — a test's start: the next CC of every source is \
                 « the first », so it is absorbed. Outside the undo.
                 """,
                 params: [ParamSpec("t", "number", required: false, "Read the activity at this instant (seconds) instead of at the head."),
                          ParamSpec("reset", "bool", required: false, "Forget the router's memory and zero the counters first (default false).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            if try p.bool("reset", or: false) {
                let rt = vm.controlRuntime
                rt.router.reset()
                rt.undo.reset()
                rt.eventsRouted = 0; rt.writesApplied = 0; rt.undoPointsOpened = 0
                rt.keyPresses = 0; rt.keyRepeatsSwallowed = 0; rt.keyReleases = 0; rt.keyForcedReleases = 0
                rt.activityBuilds = 0; rt.activityAdopted = 0
            }
            var at: Double? = nil
            if p.raw["t"] != nil {
                guard let d = p.raw["t"]?.doubleValue, d.isFinite else { throw Self.badParams("'t' must be a number of seconds") }
                at = d
            }
            let r = vm.controlMappingStates(at: at)
            let rt = vm.controlRuntime
            let list = r.states.map { st -> JSONValue in
                .object(["id": .string(st.mapping.id.uuidString),
                         "target_found": .bool(st.targetFound),
                         "source_live": .bool(st.sourceLive),
                         "active_now": .bool(st.activeNow),
                         "is_button": .bool(ControlRouter.isButton(st.mapping)),
                         "last_controller_value": st.lastControllerValue.map { Self.number($0) } ?? .null,
                         "synced": st.synced.map { JSONValue.bool($0) } ?? .null,
                         "engaged": .bool(st.engaged)])
            }
            return .object(["position": .number(r.position), "position_source": .string(r.source),
                            "mappings": .array(list), "count": .int(list.count),
                            "router": .object(["events_routed": .int(rt.eventsRouted),
                                               "writes_applied": .int(rt.writesApplied),
                                               "undo_points_opened": .int(rt.undoPointsOpened),
                                               "activity_builds": .int(rt.activityBuilds),
                                               "activity_adopted": .int(rt.activityAdopted),
                                               "sources_tracked": .int(rt.router.lastValue.count)]),
                            "keys": .object(["held": .int(rt.heldKeys.chords.count),
                                             "presses": .int(rt.keyPresses),
                                             "repeats_swallowed": .int(rt.keyRepeatsSwallowed),
                                             "releases": .int(rt.keyReleases),
                                             "forced_releases": .int(rt.keyForcedReleases),
                                             "conflicts": .int(rt.keyConflicts.count)])])
        }

        register("mapping.activity",
                 summary: """
                 Which mapped targets a controller would drive at instant `t` (default: where the head is). `active`: the \
                 mappings whose target is active — `{mapping_id, target}`; `inactive`: the ids of those that are not \
                 (the object is elsewhere on the timeline, or the source is absent); `orphans`: the ids whose target is no \
                 longer in the project. An object is active when `t` falls in its window as seen from the root — through the \
                 windows of every group above it, and through the fold of a LOOPING group (active on every lap); an infinite \
                 bus, a bus plugin and an action always are; a muted object is active all the same. Answers `position` and \
                 `position_source` as `mapping.state` does. Outside the undo.
                 """,
                 params: [ParamSpec("t", "number", required: false, "The instant to ask about, in seconds (default: the head).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            var at: Double? = nil
            if p.raw["t"] != nil {
                guard let d = p.raw["t"]?.doubleValue, d.isFinite else { throw Self.badParams("'t' must be a number of seconds") }
                at = d
            }
            let r = vm.controlMappingStates(at: at)
            var active: [JSONValue] = [], inactive: [JSONValue] = [], orphans: [JSONValue] = []
            for st in r.states {
                let id = JSONValue.string(st.mapping.id.uuidString)
                if !st.targetFound { orphans.append(id) }
                else if st.activeNow { active.append(.object(["mapping_id": id, "target": Self.controlTargetJSON(st.mapping.target)])) }
                else { inactive.append(id) }
            }
            return .object(["position": .number(r.position), "position_source": .string(r.source),
                            "active": .array(active), "inactive": .array(inactive), "orphans": .array(orphans),
                            "active_count": .int(active.count)])
        }

        // MARK: Controller over automation (increment 4)

        register("mapping.overrides",
                 summary: """
                 The automated parameters a controller holds over right now (docs/plan_midi_mapping.md 2.9). When a \
                 controller writes a parameter that carries an automation curve, it wins over the curve until the transport \
                 next STARTS rolling from stop or pause (a play, a resume after a pause, a recording begun from either) — \
                 not at every lap of a loop. `overrides`: `{object_id, param, automated, engine_bypassed}` in the order they \
                 were taken (`automated`: the object still carries points on it; `engine_bypassed`: the curve's flag on the \
                 engine's side — it can be false for a parameter the engine does not carry right now). `count`; \
                 `engine_count` (what the engine remembers: the two agree outside a load); `raised` / `lifted`: counters of \
                 the session; `rendering` (a render of the live project — direct export, bake, consolidation — is under way: the controllers are inert; an export in the background never makes them so) and `ignored_render` (messages heard and not obeyed, session counter). The hold is a state of play: outside the undo, outside the file, and a render on a copy (background export, bake, \
                 consolidation) plays the automation: an export lifts every hold at its start. `clear: true` lets go of everything, as a start of rolling does. \
                 The controller never writes automation. Outside the undo.
                 """,
                 params: [ParamSpec("clear", "bool", required: false, "Let go of every hold first (default false).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            if try p.bool("clear", or: false) { vm.releaseControlAutomationOverrides() }
            let rt = vm.controlRuntime
            let list = rt.automationOverrides.map { o -> JSONValue in
                var bypassed: JSONValue = .null
                if let t = EditViewModel.engineTarget(for: o.ref),
                   let probe = vm.engine?.automationParamProbe(forObject: o.objectID.uuidString, target: t.target,
                                                               targetKey: t.key, paramID: t.paramID) {
                    bypassed = .bool(probe["bypassed"]?.boolValue ?? false)
                }
                return .object(["object_id": .string(o.objectID.uuidString),
                                "param": .string(Self.automationParamName(o.ref)),
                                "automated": .bool(vm.isAutomated(o.ref, on: o.objectID)),
                                "engine_bypassed": bypassed])
            }
            return .object(["overrides": .array(list), "count": .int(list.count),
                            "engine_count": .int(vm.engine?.automationOverrideCount() ?? 0),
                            "raised": .int(rt.overridesRaised), "lifted": .int(rt.overridesLifted),
                            "rendering": .bool(vm.isRenderingForControllers), "ignored_render": .int(rt.eventsIgnoredDuringRender)])
        }

        register("mapping.debug.param_value",
                 summary: """
                 What the ENGINE holds for one parameter of an object — a debug reading, never the model's: `value` (its \
                 value now, in the parameter's own unit: dB for a volume or a send, −1…1 for a pan, the plugin's own range \
                 for a plugin parameter — while the transport rolls it follows the curve unless a controller holds over it), \
                 `bypassed` (the curve's flag a controller raised), `points` (what the engine's curve carries). \
                 `param`: "volume", "pan", "send:<aux uuid>" or "plugin:<plugin uuid>:<paramID>". `not_found` when the \
                 object, or its engine parameter, is not there. Outside the undo.
                 """,
                 params: [ParamSpec("object_id", "uuid", "The object."),
                          ParamSpec("param", "string|object", "The parameter.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("object_id")
            guard vm.find(id: id) != nil else {
                throw CommandError(code: .not_found, message: "no object \(id.uuidString)")
            }
            let ref = try Self.automationParam(p)
            guard let t = EditViewModel.engineTarget(for: ref) else {
                throw Self.badParams("'param': a legacy trim has no engine parameter")
            }
            guard let probe = vm.engine?.automationParamProbe(forObject: id.uuidString, target: t.target,
                                                              targetKey: t.key, paramID: t.paramID) else {
                throw CommandError(code: .not_found, message: "the engine has no parameter \(Self.automationParamName(ref)) for \(id.uuidString)")
            }
            return .object(["object_id": .string(id.uuidString),
                            "param": .string(Self.automationParamName(ref)),
                            "value": .number(probe["value"]?.doubleValue ?? 0),
                            "bypassed": .bool(probe["bypassed"]?.boolValue ?? false),
                            "points": .int(probe["points"]?.intValue ?? 0),
                            "held_by_controller": .bool(vm.controlRuntime.automationOverrides
                                .contains(ControlAutomationOverride(objectID: id, ref: ref)))])
        }

        register("mapping.actions",
                 summary: """
                 The closed catalogue of actions a control can be mapped to (transport and navigation, never editing): \
                 `actions`, each `{id, needs_interface}` — `needs_interface` actions (zoom, scroll) answer \
                 `ran: false, reason: "no_interface"` in `mapping.events.tail` when the app runs headless. An action runs on \
                 the rising edge of its source, whatever the mode, and pushes no undo point. Outside the undo.
                 """,
                 undo: .none) { _ in
            .object(["actions": .array(MappableAction.catalogue.map {
                .object(["id": .string($0.id), "needs_interface": .bool(Self.controlActionNeedsInterface($0))])
            }), "count": .int(MappableAction.catalogue.count)])
        }

        // MARK: Learning (increment 5)

        register("mapping.learn.start",
                 summary: """
                 Enters mapping mode (the top « MIDI mapping » button): the engine's filter consumes EVERYTHING a device \
                 sends (so nothing plays or records and no mapping moves its target — the router is not fed), and what comes \
                 in is learned. Designate a function (`mapping.learn.pick`, or touch a fader, a pan, a send, a plugin \
                 parameter, a mute in the app), then move a controller: the mapping is made; moving ANOTHER controller while \
                 the function is still pending replaces the source. `sources`: "midi", "key" or "all" (default: the last \
                 choice, « all » at first) — with « key » or « all », a KEY of the computer keyboard is learned too, once a function is \
                 pending: a free key becomes the mapping, a key the app already uses is refused (the app does not act on it; \
                 `key_refusal` says why), a bare Esc forgets the function. Answers what \
                 `mapping.learn.status` does. `invalid_state` while a project loads. Session only, never saved, never in the \
                 undo; dropped when a project loads, a tab changes or `mapping.learn.stop`.
                 """,
                 params: [ParamSpec("sources", "string", required: false, "midi | key | osc | all.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            var sources: ControlLearn.Sources? = nil
            if let s = try p.optionalString("sources") {
                guard let v = ControlLearn.Sources(rawValue: s) else { throw Self.badParams("'sources' must be midi, key or all") }
                sources = v
            }
            guard vm.startControlLearning(sources: sources) else {
                throw CommandError(code: .invalid_state, message: "a project is loading")
            }
            return Self.controlLearnStatusJSON(vm)
        }

        register("mapping.learn.pick",
                 summary: """
                 Designates the function the next controller will drive, as touching it in the app does (`target` is spelled \
                 as in `mapping.add`). Picking the function already pending changes nothing; picking another forgets the \
                 controller that was just bound to the previous one. `clear: true` forgets the pending function instead. \
                 `invalid_state` outside mapping mode; `not_found` for a target that is not in the project; `bad_params` \
                 for one nothing can be mapped to (a legacy trim, the volume, pan, send or mute of a picture).
                 """,
                 params: [ParamSpec("target", "object", required: false, "The function (see `mapping.add`)."),
                          ParamSpec("clear", "bool", required: false, "Forget the pending function.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard vm.controlLearn.active else {
                throw CommandError(code: .invalid_state, message: "not in mapping mode (mapping.learn.start)")
            }
            if try p.bool("clear", or: false) {
                vm.clearControlPending()
                return Self.controlLearnStatusJSON(vm)
            }
            let target = try Self.controlTarget(from: p.raw["target"], in: vm)
            guard vm.pickControlTarget(target) else {
                throw Self.badParams("target: nothing can be mapped to that function")
            }
            return Self.controlLearnStatusJSON(vm)
        }

        register("mapping.learn.status",
                 summary: """
                 Mapping mode now. `active`; `source_filter` (midi | key | osc | all); `pending` (the target waiting for a \
                 controller, in `mapping.list`'s spelling, null = none) and `pending_label` (what the window names it); \
                 `bound_mapping` (the mapping a controller made for it since it was designated, null = none yet); `last` = \
                 {kind: created | replaced | existing, mapping_id} for the last controller that was learned; `picks` and \
                 `bindings` (counters of the session); `key_refusal` ({key, kind: app|system|reserved, label, shortcut_id} — the last \
                 key refused because the app, the system or the computer keyboard already has it; null = none) and `key_refusals` \
                 (their count); `filter_learning` (the engine's consume-everything state).
                 """,
                 undo: .none) { _ in
            Self.controlLearnStatusJSON(try CommandContext.shared.requireViewModel())
        }

        register("mapping.learn.stop",
                 summary: "Leaves mapping mode: the pending function is forgotten, the engine's filter consumes only what is mapped again. Mappings made stay. Answers `mapping.learn.status` (inactive).",
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            vm.stopControlLearning()
            return Self.controlLearnStatusJSON(vm)
        }

        // MARK: The window (increment 6)

        register("mapping.window.open",
                 summary: "Opens the « MIDI mapping » list like the Window menu does: at the bottom of the timeline or in its window, whichever was last (`docked`). `invalid_state` when there is no interface (--headless): no window is ever created then. Answers `mapping.window.status`.",
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            guard MidiMappingWindow.shared.open(vm) else {
                throw CommandError(code: .invalid_state, message: "no interface (--headless): the MIDI mapping window cannot open")
            }
            return Self.controlWindowStatusJSON(vm)
        }

        register("mapping.window.close",
                 summary: "Closes the « MIDI mapping » list, panel or window (which also leaves mapping mode). Nothing to close is not an error. Answers `mapping.window.status`.",
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            MidiMappingWindow.shared.closeList(vm)
            return Self.controlWindowStatusJSON(vm)
        }

        register("mapping.feedback",
                 summary: """
                 Step 2: the values SENT BACK to the controllers (their LED rings). Every mapping with `feedback` on sends its \
                 target's value to the control it listens to, on the device's output of the SAME NAME — a CC as the same CC \
                 (0…127, the inverse of the mapping's law), a note as a note-on 127 / 0, a button 127 when its target is on \
                 (a mute, a toggle at its max, playing / loop / recording). Several mappings on one control: the first ACTIVE one \
                 speaks, none active → 0. Checked 20 times a second, sent only when the 7-bit value changes (a load, a tab \
                 switch, a device plugged in send everything again). A key never sends. A CC told where to stand moves the \
                 router's memory of the knob with it (the next message moves on from there). Answers `mappings` (how many have \
                 feedback), `outputs` ([{identifier, name}], the system's destinations), `pairs` ([{device, output}]: the \
                 output each device is answered on, null = none of that name), `sent`, `undelivered`, `ticks`, `test_sink`, \
                 and `log` (the last `n` messages, oldest first: {mapping_id, device, output, status, data1, data2, \
                 delivered}). `tick: true` runs one pass now (after `reset` it sends everything again); `reset: true` forgets \
                 what was sent; `clear_log`; `take: true` answers the whole log and empties it in the same step (no message slips \
                 between the reading and the emptying); `test_sink: true` (session, tests) counts a device without an output as delivered.
                 """,
                 params: [ParamSpec("tick", "bool", required: false, "Run one pass now."),
                          ParamSpec("reset", "bool", required: false, "Forget what was sent (everything goes again)."),
                          ParamSpec("clear_log", "bool", required: false, "Empty the log first."),
                          ParamSpec("test_sink", "bool", required: false, "A device with no output counts as delivered."),
                          ParamSpec("take", "bool", required: false, "Answer the whole log and empty it."),
                          ParamSpec("n", "int", required: false, "How many log entries to answer (default 64).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let rt = vm.controlRuntime
            if p.raw["test_sink"] != nil { rt.feedback.testSink = try p.bool("test_sink", or: false) }
            if try p.bool("clear_log", or: false) { rt.feedback.log.removeAll() }
            if try p.bool("reset", or: false) { rt.feedback.lastSent = [:]; rt.feedback.outputsReadAt = -.infinity }
            if try p.bool("tick", or: false) { vm.controlFeedbackTick() }
            let take = try p.bool("take", or: false)
            let n = take ? Int.max : max(0, try p.int("n", or: 64))
            let fb = rt.feedback
            if take { rt.feedback.log.removeAll() }
            var devices: [String] = []
            for m in vm.controlMappings where m.feedback {
                if let d = ControlFeedbackMath.device(of: m.source), !devices.contains(d.name) { devices.append(d.name) }
            }
            let pairs: [JSONValue] = devices.map { d in
                .object(["device": .string(d),
                         "output": .stringOrNull(ControlFeedbackMath.outputIdentifier(forDeviceNamed: d, in: fb.outputs))])
            }
            let log: [JSONValue] = fb.log.suffix(n).map { r in
                .object(["mapping_id": .stringOrNull(r.mappingID?.uuidString), "device": .string(r.device),
                         "output": .stringOrNull(r.output), "status": .int(r.status), "data1": .int(r.data1),
                         "data2": .int(r.data2), "delivered": .bool(r.delivered)])
            }
            return .object([
                "mappings": .int(vm.controlMappings.filter(\.feedback).count),
                "outputs": .array(fb.outputs.map { .object(["identifier": .string($0.identifier), "name": .string($0.name)]) }),
                "pairs": .array(pairs), "sent": .int(fb.sent), "undelivered": .int(fb.undelivered),
                "ticks": .int(fb.ticks), "test_sink": .bool(fb.testSink), "log": .array(log)])
        }

        register("mapping.window.status",
                 summary: """
                 The « MIDI mapping » window. `has_interface` (false = --headless: it can never open), `open` (panel or window), `docked` (where it opens: \
                 true = at the bottom of the timeline, the default; the app remembers it), `active_only` \
                 (the window's « active objects » filter), `source_filter` (midi | key | osc | all), `expert` (the window's Expert \
                 switch: Invert, Min, Max, Mode and « Send back » columns), `learning` (mapping mode), \
                 `hint` (the sentence under the top bar), `rows` (how many mappings the list shows with those filters), \
                 `total`. Passing `active_only`, `source_filter` or `expert` sets that setting first (without opening the window).
                 """,
                 params: [ParamSpec("active_only", "bool", required: false, "Set the « active objects » filter."),
                          ParamSpec("source_filter", "string", required: false, "Set the source filter: midi | key | osc | all."),
                          ParamSpec("expert", "bool", required: false, "Set the window's Expert switch.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            if let s = try p.optionalString("source_filter") {
                guard let v = ControlLearn.Sources(rawValue: s) else { throw Self.badParams("'source_filter' must be midi, key or all") }
                vm.controlLearn.sourceFilter = v
            }
            if p.raw["active_only"] != nil { vm.controlLearn.activeOnly = try p.bool("active_only", or: false) }
            if p.raw["expert"] != nil { vm.controlLearn.expert = try p.bool("expert", or: false) }
            return Self.controlWindowStatusJSON(vm)
        }
    }

    static func controlWindowStatusJSON(_ vm: EditViewModel) -> JSONValue {
        let l = vm.controlLearn
        let rows = vm.controlMappingRows(activeOnly: l.activeOnly, sources: l.sourceFilter)
        return .object([
            "has_interface": .bool(!LaunchArguments.process.headless),
            "open": .bool(MidiMappingWindow.shared.isOpen(vm)),
            "docked": .bool(ObjekatPreferences.shared.mappingDocked),
            "active_only": .bool(l.activeOnly),
            "source_filter": .string(l.sourceFilter.rawValue),
            "expert": .bool(l.expert),
            "learning": .bool(l.active),
            "hint": .string(vm.controlLearnHint()),
            "rows": .int(rows.count),
            "total": .int(vm.controlMappings.count),
        ])
    }

    static func controlLearnStatusJSON(_ vm: EditViewModel) -> JSONValue {
        let l = vm.controlLearn
        var o: [String: JSONValue] = [
            "active": .bool(l.active),
            "source_filter": .string(l.sourceFilter.rawValue),
            "pending": l.pending.map { controlTargetJSON($0) } ?? .null,
            "pending_label": l.pending.map { JSONValue.string(vm.controlTargetLabel($0)) } ?? .null,
            "bound_mapping": l.boundMappingID.map { JSONValue.string($0.uuidString) } ?? .null,
            "picks": .int(l.picks),
            "bindings": .int(l.bindings),
            "key_refusals": .int(l.keyRefusals),
            "key_refusal": l.keyRefusal.map { r in
                JSONValue.object(["key": .string(r.key), "kind": .string(r.kind), "label": .string(r.label),
                                  "shortcut_id": .string(r.shortcutID)])
            } ?? .null,
            "filter_learning": .bool(vm.controlMidiLearning),
        ]
        if let r = l.lastResult {
            o["last"] = .object(["kind": .string(r.kind.rawValue), "mapping_id": .string(r.mappingID.uuidString)])
        } else {
            o["last"] = .null
        }
        return .object(o)
    }
}
