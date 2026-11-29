import Foundation

// MARK: - Control mapping (`mapping.*`) — docs/plan_midi_mapping.md, section 4

/// INCREMENT 1 of the mapping work: the CRUD on the project's mappings and nothing that LISTENS —
/// `mapping.list`, `add`, `update`, `remove`. Writing a mapping here changes the model and the file;
/// no MIDI message reaches it yet (increment 2), nothing is applied to a target (increment 3).
///
/// Mappings are OUTSIDE THE UNDO (`undo: .none`: a mapping is a setting of the session, like the loop) but they
/// mark the project modified.
///
/// Two JSON shapes, on purpose, and worth knowing:
///  - a SOURCE is spelled as the session file spells it (`type`, `device`, `channel`, `number` / `note`,
///    `keyCode`, `modifiers`, `display`) — a source read from the file or from `mapping.list` can be handed to
///    `mapping.add` as it is;
///  - a TARGET is spelled the way the rest of the command API spells things (snake_case ids, a `param` as
///    `"volume"` / `"pan"` / `"send:<aux>"` / `"plugin:<key>:<paramID>"`): `{type: "param", object_id, param}`,
///    `{type: "stemPlugin", stem_id, plugin_key, param_id}` (`stem_id: "main"` is the Main),
///    `{type: "objectSwitch", object_id, kind: "mute"}`, `{type: "action", action}`.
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
        default:
            throw badParams("source: unknown type '\(type)' (midiCC, midiNote, key)")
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
                throw badParams("target: 'kind' must be \"mute\"")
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
    /// must belong to a target that has a travel, inside the travel's limits.
    private static func validate(_ m: ControlMapping) throws {
        if m.mode == .continuous, !ControlMapping.allowsContinuous(source: m.source, target: m.target) {
            throw badParams("mode 'continuous' is only for a CC on a parameter — a note, a key, a switch or an action "
                          + "is a button (toggle or momentary)")
        }
        for (key, value) in [("min", m.minValue), ("max", m.maxValue)] {
            guard let value else { continue }
            guard let limits = ControlTargetLaw.limits(for: m.target) else {
                throw badParams("'\(key)' makes no sense for this target: it has no travel")
            }
            guard limits.contains(value) else {
                throw badParams("'\(key)' \(value) is outside this target's limits \(limits.lowerBound)…\(limits.upperBound)")
            }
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
        return .object(o)
    }

    // MARK: Registration

    func registerMappingCommands() {

        register("mapping.list",
                 summary: """
                 The project's control mappings (which controller key, MIDI CC or note drives which parameter, switch or \
                 action), in the order they were made. Each: `id`, `source` ({type: midiCC|midiNote|key, …} as the session \
                 file spells it), `target` ({type: param|stemPlugin|objectSwitch|action, …}, snake_case ids), `mode` \
                 (continuous|toggle|momentary), `effective_mode` (what a pair that cannot be continuous is read as), \
                 `takeover` (jump|scaled), `invert`, `min` / `max` (the file's, null = the target's default), `range` (the ends \
                 really used, in the target's units; null for a switch or an action), `feedback`, `target_found` (the object, \
                 bus or plugin is in the project — an orphan answers false). Outside the undo. Mappings are saved in the \
                 project (format 40).
                 """,
                 params: [ParamSpec("source", "string", required: false,
                                    "Only the sources of this family: \"midi\", \"key\" or \"all\" (default).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let filter = try p.string("source", or: "all")
            guard ["all", "midi", "key"].contains(filter) else {
                throw Self.badParams("'source' must be midi, key or all")
            }
            let list = vm.controlMappings.filter {
                filter == "all" || (filter == "midi" ? $0.source.isMIDI : $0.source.isKey)
            }
            return .object(["mappings": .array(list.map { Self.controlMappingJSON($0, in: vm) }),
                            "count": .int(list.count),
                            "total": .int(vm.controlMappings.count)])
        }

        register("mapping.add",
                 summary: """
                 Adds a mapping and answers it (`mapping`). `source` — {type: "midiCC", device: {id, name?}, channel 1-16, \
                 number 0-127} | {type: "midiNote", device, channel, note} | {type: "key", keyCode, modifiers?: [alt|cmd|ctrl|\
                 shift], display?}. `target` — {type: "param", object_id, param: "volume"|"pan"|"send:<aux>"|"plugin:<key>:\
                 <paramID>"} | {type: "stemPlugin", stem_id (or "main"), plugin_key, param_id} | {type: "objectSwitch", \
                 object_id, kind: "mute"} | {type: "action", action: <id of the catalogue: transport.playStop, transport.play, \
                 transport.stop, transport.pause, transport.record, transport.loop, transport.toStart, nav.nextMarker, \
                 nav.prevMarker, nav.zoomIn, nav.zoomOut, nav.scrollLeft, nav.scrollRight>}. The target must exist \
                 (`not_found` otherwise). `mode` defaults to continuous for a CC on a parameter and to toggle for anything else; \
                 `continuous` is refused (`bad_params`) for a note, a key, a switch or an action. `min` / `max` in the target's \
                 units (dB for a volume or a send, -1…1 for a pan, 0…1 for a plugin), inside its limits; min > max is the same \
                 as `invert`; a switch or an action has no travel to bound. NOT checked yet: that a key is free of an app \
                 shortcut, that a device is plugged in. Outside the undo; marks the project modified.
                 """,
                 params: [ParamSpec("source", "object", "The control (see the summary)."),
                          ParamSpec("target", "object", "What it drives (see the summary)."),
                          ParamSpec("mode", "string", required: false, "continuous | toggle | momentary."),
                          ParamSpec("takeover", "string", required: false, "scaled (default) | jump."),
                          ParamSpec("invert", "bool", required: false, "Reverse the travel (default false)."),
                          ParamSpec("min", "number", required: false, "Value at the control's low end, in the target's units."),
                          ParamSpec("max", "number", required: false, "Value at the control's high end, in the target's units."),
                          ParamSpec("feedback", "bool", required: false, "Send the value back to the controller (default false; acted on at the output step).")],
                 undo: .none) { p in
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
            try Self.validate(m)
            vm.addControlMapping(m)
            return .object(["mapping": Self.controlMappingJSON(m, in: vm), "count": .int(vm.controlMappings.count)])
        }

        register("mapping.update",
                 summary: """
                 Changes a mapping (`id`) and answers it (`mapping`). Any of `source`, `target`, `mode`, `takeover`, `invert`, \
                 `min`, `max`, `feedback`, spelled as in `mapping.add` (`min` / `max` null = back to the target's default). A \
                 `source` or `target` change that leaves a `continuous` mapping a pair that cannot be continuous, with no `mode` \
                 given, makes it toggle. The same rules as `add` apply to the result (`bad_params`, `not_found`). Outside the \
                 undo; marks the project modified when something changed.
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
                 undo: .none) { p in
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
            try Self.validate(m)
            let stored = m
            vm.updateControlMapping(id: id) { $0 = stored }
            return .object(["mapping": Self.controlMappingJSON(stored, in: vm)])
        }

        register("mapping.remove",
                 summary: "Removes a mapping (`id`). Answers `removed` (the id) and `count` (what is left). Outside the undo; "
                        + "marks the project modified.",
                 params: [ParamSpec("id", "uuid", "The mapping.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard vm.removeControlMapping(id: id) != nil else {
                throw CommandError(code: .not_found, message: "no mapping \(id.uuidString)")
            }
            return .object(["removed": .string(id.uuidString), "count": .int(vm.controlMappings.count)])
        }
    }
}
