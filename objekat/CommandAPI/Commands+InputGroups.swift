import Foundation

// MARK: - The input groups (`input.group.*`)

/// Several inputs taken together at the top of the Inputs tab, each with its own copy of names, pairs and effects
/// (@see EditViewModel+InputGroups). The list's own commands (`input.pair`, `input.monitor`…) never reach inside one.
extension CommandRegistry {

    private static let group = ParamSpec("group", "uuid", "The input group.")
    private static let input = [
        ParamSpec("first", "int", required: false, "First channel of one of its card inputs; with no `first` and no `midi`, the group itself."),
        ParamSpec("count", "int", required: false, "1 (mono, default) or 2 (stereo pair)."),
        ParamSpec("midi", "string", required: false, "The id of one of its MIDI inputs, instead of `first`.")]

    func registerInputGroupCommands() {

        register("input.group.list",
                 summary: "The input groups, top to bottom: `groups` [{id, name, heard, gain_db, fx_count, mounted, inputs}], `inputs` "
                        + "[{kind, first/count or id, name, heard, gain_db, host_id, fx_count, instrument, mounted}]. Read-only.",
                 undo: .none) { _ in
            Self.inputGroupsPayload(try CommandContext.shared.requireViewModel())
        }

        register("input.group.create",
                 summary: """
                 Groups several inputs (at least two) of the Inputs tab, with a copy of their names, pairs and effects; \
                 they stay in the list. From there the group and the list are independent. Nothing is heard until \
                 `input.group.monitor`. `invalid_state` while a recording runs. One undo point. Answers like \
                 `input.group.list`, plus the new `group`.
                 """,
                 params: [ParamSpec("inputs", "array<object>", "The inputs [{first, count?} | {midi}]."),
                          ParamSpec("name", "string", required: false, "Default \"Group n\".")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            try Self.refuseWhileRecording(vm)
            vm.refreshMidiInputs()
            let name = try p.optionalString("name")
            guard let id = vm.groupInputs(try Self.inputSources(p, vm: vm), name: name?.isEmpty == true ? nil : name) else {
                throw CommandError(code: .bad_params, message: "'inputs' needs at least two inputs that do not overlap")
            }
            guard case .object(var o) = Self.inputGroupsPayload(vm) else { return .null }
            o["group"] = .string(id.uuidString)
            return .object(o)
        }

        register("input.group.ungroup",
                 summary: "Takes a group away, with its effects; its inputs are still in the list. `invalid_state` while a recording "
                        + "runs. One undo point. Answers like `input.group.list`.",
                 params: [Self.group], undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            try Self.refuseWhileRecording(vm)
            vm.ungroupInputs(try Self.inputGroup(p, vm: vm).id)
            return Self.inputGroupsPayload(vm)
        }

        register("input.group.rename",
                 summary: "Names a group, or one of its card inputs there only (an empty name goes back to the default). One undo "
                        + "point, none when nothing changes. Answers like `input.group.list`.",
                 params: [Self.group] + Self.input + [ParamSpec("name", "string", "The name.")], undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let slot = try Self.inputSlot(p, vm: vm)
            guard vm.canRenameInput(slot) else {
                throw CommandError(code: .bad_params, message: "a MIDI input goes by the name of its device")
            }
            vm.renameInput(slot, to: try p.string("name"))
            return Self.inputGroupsPayload(vm)
        }

        for (command, verb, pair) in [("input.group.pair", "Makes one stereo input of the channels `first` and `first + 1`", true),
                                      ("input.group.unpair", "Takes apart the stereo pair that starts on channel `first`", false)] {
            register(command,
                     summary: "\(verb) of a group, without a change in the list. `invalid_state` when the group does not allow it, or "
                            + "while a recording runs. One undo point. Answers like `input.group.list`.",
                     params: [Self.group, ParamSpec("first", "int", "First channel of the pair, 0-based.")], undo: .handled) { p in
                let vm = try CommandContext.shared.requireViewModel()
                try Self.refuseWhileRecording(vm)
                let id = try Self.inputGroup(p, vm: vm).id, first = try p.int("first")
                guard pair ? vm.pairInputs(first: first, in: id) : vm.unpairInputs(first: first, in: id) else {
                    throw CommandError(code: .invalid_state, message: pair ? "the group does not hold these two mono inputs" : "the group has no such pair")
                }
                return Self.inputGroupsPayload(vm)
            }
        }

        register("input.group.monitor",
                 summary: "Hears (or not) a group, all its inputs at once, or one of them: through the input's effects, then the "
                        + "group's. Not saved. `invalid_state` for an input that is closed, absent, or MIDI with no instrument. "
                        + "Answers like `input.group.list`.",
                 params: [Self.group] + Self.input + [ParamSpec("on", "bool", "Hear it or not.")], undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            if let why = vm.setGroupInputMonitor(try Self.inputSlot(p, vm: vm), on: try p.bool("on")) {
                throw CommandError(code: .invalid_state, message: why)
            }
            return Self.inputGroupsPayload(vm)
        }

        register("input.group.set_monitor_gain",
                 summary: "The listening level of a group, or of one of its inputs, in dB (held to -24...+24). Not saved, never "
                        + "recorded. Answers like `input.group.list`.",
                 params: [Self.group] + Self.input + [ParamSpec("db", "number", "The level in dB.")], undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            vm.setGroupInputGain(try Self.inputSlot(p, vm: vm), db: try p.double("db"))
            return Self.inputGroupsPayload(vm)
        }

        register("input.group.host",
                 summary: "The HOST of the chain of a group, or of one of its inputs: an id that `plugin.*` (and `instrument.*` for a "
                        + "MIDI input) takes. `open` (default true) keeps it mounted, as `input.host`. Answers `host_id`, `mounted`, `live`.",
                 params: [Self.group] + Self.input + [ParamSpec("open", "bool", required: false, "Keep it mounted (default true).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let engine = try CommandContext.shared.requireEngine()
            guard let host = vm.ensureInputHost(try Self.inputSlot(p, vm: vm)) else {
                throw CommandError(code: .invalid_state, message: "no chain there")
            }
            if try p.bool("open", or: true) { vm.openInputHost(host) } else { vm.closeInputHost(host) }
            return .object(["host_id": .string(host.uuidString), "mounted": .bool(vm.mountedInputHosts.contains(host)),
                            "live": .bool(vm.compiledInputHosts.contains(host) && engine.inputHostIsLive(host.uuidString))])
        }

        register("input.group.selected",
                 summary: "Groups the inputs selected in the list, as ⌘G does while the Inputs tab holds the keyboard. One undo point, "
                        + "none (and a message) with fewer than two. Answers like `input.group.list`.",
                 undo: .handled) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            vm.groupSelectedInputs()
            return Self.inputGroupsPayload(vm)
        }
    }

    // MARK: Shared helpers

    static func inputGroup(_ p: CommandParams, key: String = "group", vm: EditViewModel) throws -> InputGroup {
        let id = try p.uuid(key)
        guard let group = vm.inputChains.group(id) else {
            throw CommandError(code: .not_found, message: "unknown input group: \(id.uuidString)")
        }
        return group
    }

    /// The group, or the one of its inputs that `first` / `midi` name.
    static func inputSlot(_ p: CommandParams, vm: EditViewModel) throws -> InputSlot {
        let group = try inputGroup(p, vm: vm)
        let source: RecordSource?
        if let id = try p.optionalString("midi") {
            source = group.inputs.first { if case .midi(let ref) = $0 { return ref.id == id } else { return false } }
        } else if try p.optionalInt("first") != nil {
            let ref = try inputRef(p)
            source = group.inputs.first { $0 == .audio(ref) }
        } else {
            return InputSlot(group: group.id)
        }
        guard let source else { throw CommandError(code: .not_found, message: "no such input in this group") }
        return InputSlot(group: group.id, source: source)
    }

    /// `inputs`: [{first, count?} | {midi}], in the order given. `group`: a MIDI input is looked for there, not among the
    /// devices of the machine.
    static func inputSources(_ p: CommandParams, group: InputGroup? = nil, vm: EditViewModel) throws -> [RecordSource] {
        try p.array("inputs").enumerated().map { k, e in
            if let id = e["midi"]?.stringValue {
                let held = group?.inputs.first { if case .midi(let ref) = $0 { return ref.id == id } else { return false } }
                return try held ?? .midi(midiRef(id: id, vm: vm))
            }
            guard let first = e["first"]?.intValue, first >= 0, [1, 2].contains(e["count"]?.intValue ?? 1) else {
                throw CommandError(code: .bad_params, message: "inputs[\(k)]: needs 'midi', or 'first' >= 0 and 'count' 1 or 2")
            }
            return .audio(InputRef(first: first, count: e["count"]?.intValue ?? 1))
        }
    }

    static func inputSlotJSON(_ slot: InputSlot, vm: EditViewModel) -> [String: JSONValue] {
        var o: [String: JSONValue] = ["name": .string(vm.inputSlotName(slot))]
        switch slot.source {
        case .audio(let r)?: o["kind"] = .string("audio"); o["first"] = .int(r.first); o["count"] = .int(r.count)
        case .midi(let r)?: o["kind"] = .string("midi"); o["id"] = .string(r.id)
        case nil: o["kind"] = .string("group")
        }
        if let group = slot.group { o["group"] = .string(group.uuidString) }
        return o
    }

    @MainActor
    static func inputGroupsPayload(_ vm: EditViewModel) -> JSONValue {
        @MainActor func describe(_ slot: InputSlot) -> [String: JSONValue] {
            var o = inputSlotJSON(slot, vm: vm)
            let host = vm.inputHostID(slot)
            o["heard"] = .bool(vm.isGroupInputHeard(slot))
            o["gain_db"] = .number(vm.groupInputGains[slot] ?? 0)
            o["host_id"] = .stringOrNull(host?.uuidString)
            o["instrument"] = .stringOrNull(host.flatMap { vm.inputInstrument($0) }?.name)
            o["fx_count"] = .int(EditViewModel.flattenLeaves(host.flatMap { vm.chainPlugins($0) } ?? []).count)
            o["mounted"] = .bool(host.map { vm.mountedInputHosts.contains($0) } ?? false)
            return o
        }
        return .object(["groups": .array(vm.inputChains.groups.map { group in
            var o = describe(InputSlot(group: group.id))
            o["id"] = .string(group.id.uuidString)
            o["inputs"] = .array(group.inputs.map { .object(describe(InputSlot(group: group.id, source: $0))) })
            return .object(o)
        })])
    }
}
