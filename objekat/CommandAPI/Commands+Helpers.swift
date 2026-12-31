import Foundation

// MARK: - Extra parameter accessors

extension CommandParams {
    /// A TRULY optional boolean: `nil` when the key is absent, which is not the same as a default.
    /// Used by the "wanted state; absent = toggle" commands, where a default would pin the value.
    func optionalBool(_ key: String) throws -> Bool? {
        raw[key] == nil ? nil : try bool(key)
    }
}

// MARK: - Shared helpers (the increment-5 families)

extension CommandAdapters {

    // MARK: Targets

    /// The objects a command with "optional ids" acts on: the given list if there is one (each
    /// identifier checked), the effective selection otherwise. `effectiveSelectedIDs` and not
    /// `selectedIDs`: a child whose group is already selected would be handled twice.
    static func targetIDs(_ p: CommandParams, in vm: EditViewModel) throws -> [UUID] {
        let ids: [UUID]
        if p.raw["ids"] != nil {
            ids = try existingIDs(try p.uuids("ids"), in: vm)
        } else {
            ids = Array(vm.effectiveSelectedIDs)
        }
        guard !ids.isEmpty else {
            throw CommandError(code: .invalid_state, message: "no target object")
        }
        return ids
    }

    static func existingStem(_ id: UUID, in vm: EditViewModel) throws -> UUID {
        guard vm.stems.contains(where: { $0.id == id }) else {
            throw CommandError(code: .not_found, message: "unknown stem: \(id.uuidString)")
        }
        return id
    }

    static func requireMIDI(_ id: UUID, in vm: EditViewModel) throws -> SoundObject {
        guard let object = vm.find(id: id), object.isMIDI else {
            throw CommandError(code: .not_found, message: "unknown MIDI clip: \(id.uuidString)")
        }
        return object
    }

    /// Anchors for a move gesture: the CURRENT positions of the objects. The reparenting methods
    /// are written for a drag (they take the previous state plus a `dt`); a command, on the other
    /// hand, drops without moving — hence these anchors taken now, and `dt = 0`.
    static func currentAnchors(_ ids: Set<UUID>,
                               in vm: EditViewModel) -> [UUID: (start: Double, lane: Int)] {
        var anchors: [UUID: (start: Double, lane: Int)] = [:]
        for id in ids {
            guard let object = vm.find(id: id) else { continue }
            anchors[id] = (start: object.startTime, lane: object.lane)
        }
        return anchors
    }

    // MARK: Sends

    /// Checks that both the sender and the aux exist, and that the second one really is an aux.
    /// SCOPE (`canRouteSend`) is deliberately not an error: laying down an out-of-scope send is
    /// legitimate — the model keeps it, silent, until a change of stem makes it routable. The
    /// commands return `routed` so that it is visible without being in the way.
    static func checkSendPair(_ objectID: UUID, _ auxID: UUID, in vm: EditViewModel) throws {
        guard vm.find(id: objectID) != nil else {
            throw CommandError(code: .not_found, message: "unknown object: \(objectID.uuidString)")
        }
        guard let aux = vm.find(id: auxID), aux.isAux else {
            throw CommandError(code: .not_found, message: "unknown aux: \(auxID.uuidString)")
        }
    }

    // MARK: Sends — position

    /// The position a command asked for: `position` (+ `index`), or `before_plugin` / `after_plugin`
    /// (a top-level plugin id, which means `chain`). `fallback` answers when nothing was asked.
    static func parseSendPosition(_ p: CommandParams, on object: SoundObject,
                                  fallback: SendPosition? = nil) throws -> SendPosition {
        func topLevel(_ key: String) throws -> Int? {
            guard let raw = try p.optionalString(key) else { return nil }
            guard let id = UUID(uuidString: raw) else {
                throw CommandError(code: .bad_params, message: "parameter '\(key)': invalid UUID ('\(raw)')")
            }
            guard let i = ObjectPlugin.chainIndex(ofTopLevelPlugin: id, in: object.plugins) else {
                throw CommandError(code: .not_found,
                                   message: "'\(key)': \(raw) is not a top-level plugin of this object's chain")
            }
            return i
        }
        let before = try topLevel("before_plugin")
        let after = try topLevel("after_plugin")
        if before != nil && after != nil {
            throw CommandError(code: .bad_params, message: "give either before_plugin or after_plugin, not both")
        }
        let named = try p.optionalString("position")
        if let named, named != "chain", before != nil || after != nil {
            throw CommandError(code: .bad_params, message: "before_plugin / after_plugin mean position 'chain'")
        }
        if let i = before { return .chain(i) }
        if let i = after { return .chain(i + 1) }
        guard let named else {
            if let fallback { return fallback }
            throw CommandError(code: .bad_params, message: "parameter 'position' required (input, chain, end)")
        }
        let index = try p.optionalInt("index")
        if named == "chain" && index == nil {
            throw CommandError(code: .bad_params, message: "position 'chain' needs 'index', 'before_plugin' or 'after_plugin'")
        }
        guard let position = SendPosition.named(named, index: index) else {
            throw CommandError(code: .bad_params,
                               message: "unknown position '\(named)' (input, chain, end)")
        }
        return position
    }

    /// `follows_mix`, or what the two names of before format 57 meant: `pre_fader` = the end of the chain without following.
    static func parseSendFollow(_ p: CommandParams) throws -> Bool? {
        if p.raw["follows_mix"] != nil { return try p.bool("follows_mix") }
        switch try p.optionalString("position") {
        case "pre_fader"?:  return false
        case "post_fader"?: return true
        default:            return nil
        }
    }

    /// The position fields of a send, as `send.list` / `send.set_position` / `send.create` answer them.
    static func sendPositionFields(of object: SoundObject, send: AuxSend) -> [String: JSONValue] {
        let position = object.sendPosition(auxID: send.auxID) ?? .end
        var out: [String: JSONValue] = ["position": .string(position.name),
                                        "follows_mix": .bool(send.followsMix),
                                        "index": .null, "after_plugin": .null, "before_plugin": .null]
        if case .chain(let i) = position {
            out["index"] = .int(i)
            if let n = ObjectPlugin.neighbours(ofMarkerFor: send.auxID, in: object.plugins) {
                out["after_plugin"] = n.after.map { .string($0.uuidString) } ?? .null
                out["before_plugin"] = n.before.map { .string($0.uuidString) } ?? .null
            }
        }
        return out
    }

    // MARK: Plugins

    /// A plugin can live inside a BRANCH of a parallel block: the search has to flatten the
    /// tree, the way `togglePluginEnabled` does. Looking only at the first level would report
    /// "not found" for a plugin that is perfectly there.
    @discardableResult
    static func requirePlugin(_ pluginID: UUID, on hostID: UUID,
                              in vm: EditViewModel) throws -> ObjectPlugin {
        guard let plugins = vm.chainPlugins(hostID) else {
            throw CommandError(code: .not_found, message: "unknown host: \(hostID.uuidString)")
        }
        try rejectARASource(pluginID, on: hostID, in: vm)
        guard let plugin = EditViewModel.flattenLeaves(plugins).first(where: { $0.id == pluginID }) else {
            throw CommandError(code: .not_found, message: "unknown plugin: \(pluginID.uuidString)")
        }
        return plugin
    }

    /// What can receive a key: a plugin of the host's chain, or one of its instruments.
    static func requireKeyable(_ pluginID: UUID, on hostID: UUID, in vm: EditViewModel) throws -> ObjectPlugin {
        if let instrument = vm.chainInstruments(hostID).first(where: { $0.id == pluginID }) { return instrument }
        return try requirePlugin(pluginID, on: hostID, in: vm)
    }

    /// A SEND's mini-chain as a host (INC 3): plain plugins only, up to its own limit, never linked.
    /// Throws `invalid_state` with the machine's reason (`send_chain_leaves_only`, `chainFull`,
    /// `send_plugins_never_linked`) when `hostID` names a send's mini-chain and the gesture cannot
    /// land there; nothing for an object or a stem.
    static func requireRoomOnSend(adding: Int, to hostID: UUID, instrument: Bool = false,
                                  in vm: EditViewModel) throws {
        guard let why = vm.sendChainRefusal(adding: adding, to: hostID, instrument: instrument) else { return }
        throw CommandError(code: .invalid_state,
                           message: why == .full
                               ? "the send's chain is full (\(SendChain.capacity) plugins)"
                               : "a send takes plain plugins only (no instrument, parallel block, FX link or send)",
                           details: .object(["reason": .string(why.rawValue)]))
    }

    /// A gain stage has no bypass (@see GainStage.swift): every on/off verb aimed at one refuses it.
    static func gainStageNoBypass(_ pluginID: UUID) -> CommandError {
        CommandError(code: .invalid_state,
                     message: "plugin \(pluginID.uuidString) is a gain stage: it has no bypass",
                     details: .object(["reason": .string("gain_stage_no_bypass")]))
    }

    /// An FX link and a send's mini-chain: refused (a send's plugin is never linked, nor held by a bin).
    static func refuseLinkOnSend(_ hosts: [UUID], in vm: EditViewModel) throws {
        guard hosts.contains(where: { vm.isSendChainHost($0) && vm.find(id: $0) == nil }) else { return }
        throw CommandError(code: .invalid_state,
                           message: "a plugin on a send is never linked: use plugin.copy",
                           details: .object(["reason": .string(SendChain.Refusal.neverLinked.rawValue)]))
    }

    /// What `send.list` / `send.get` say of the plugins a send carries: the derived chain host (always
    /// there, so that a script can lay the first plugin) and the plugins in processing order.
    static func sendChainFields(sender: UUID, send: AuxSend) -> [String: JSONValue] {
        ["chain_host": .string(SendChain.hostID(sender: sender, aux: send.auxID).uuidString),
         "plugins": .array(send.plugins.map { p in
             .object(["id": .string(p.id.uuidString), "name": .string(p.name), "enabled": .bool(p.isEnabled)])
         })]
    }

    /// The ARA source of an object (Melodyne) is NOT a card of its chain: it is the clip's source, with
    /// one verb of its own — `plugin.remove`. Every other command that names a plugin (toggle, move,
    /// copy, link, drop, parameters, sidechain…) refuses its id with `invalid_state`, rather than
    /// answering "unknown plugin" for something `plugin.list` just showed.
    static func rejectARASource(_ pluginID: UUID, on hostID: UUID, in vm: EditViewModel) throws {
        guard vm.find(id: hostID)?.araSource?.plugin.id == pluginID else { return }
        throw CommandError(code: .invalid_state,
                           message: "plugin \(pluginID.uuidString) is the ARA source of the object: "
                                  + "only plugin.remove and the object.ara.* commands apply to it",
                           details: .object(["slot": .string("ara_source")]))
    }

    /// `slot: "ara_source"` entry of `plugin.list` / answer of `plugin.add`.
    static func araSourcePayload(_ source: ARASource, objectID: UUID, in vm: EditViewModel) -> JSONValue {
        var payload = pluginPayload(source.plugin)
        if case .object(var o) = payload {
            o["slot"] = .string("ara_source")
            o["ara_valid"] = .bool(vm.araSynced.contains(objectID) && vm.araSyncFailures[objectID] == nil)
            payload = .object(o)
        }
        return payload
    }

    /// The cards a transfer command aims at: the list `plugins` when it is given, and the single
    /// `plugin` otherwise — one card or a whole selection taking exactly the same three gestures
    /// (@see EditViewModel.transferPlugins). Every one of them is checked against the source host,
    /// so a command naming a card of some OTHER chain fails instead of silently doing half a job.
    static func transferTargets(_ p: CommandParams, on hostID: UUID,
                                in vm: EditViewModel) throws -> [UUID] {
        let ids = p.raw["plugins"] != nil ? try p.uuids("plugins") : [try p.uuid("plugin")]
        guard !ids.isEmpty else {
            throw CommandError(code: .bad_params, message: "'plugins' is empty")
        }
        for id in ids { try requirePlugin(id, on: hostID, in: vm) }
        return ids
    }

    /// The ENTRIES a drop command aims at: like `transferTargets`, except that an id may also be an FX
    /// link's BLOCK of the source chain (what a hand takes by the bin's header) — a block travels alone.
    static func dropTargets(_ p: CommandParams, on hostID: UUID,
                            in vm: EditViewModel) throws -> [UUID] {
        let ids = p.raw["plugins"] != nil ? try p.uuids("plugins") : [try p.uuid("plugin")]
        guard !ids.isEmpty else {
            throw CommandError(code: .bad_params, message: "'plugins' is empty")
        }
        guard let chain = vm.chainPlugins(hostID) else {
            throw CommandError(code: .not_found, message: "unknown host: \(hostID.uuidString)")
        }
        // (an INSTRUMENT is dragged like a card, from its slot: an object's or a MIDI input's)
        for id in ids where EditViewModel.findBlock(id, in: chain) == nil && !vm.isInstrument(id, of: hostID) {
            try requirePlugin(id, on: hostID, in: vm)
        }
        return ids
    }

    /// The place of a drop command: `series` ("root", {"block": id} or {"voice": id, "index": n}) and `at`.
    /// No `series` = the host as a whole. An id of an FX link's block that is not a series is read as
    /// its series, so that aiming at the bin by its header id works.
    static func dropSite(_ p: CommandParams, chain: [ObjectPlugin]) throws -> PluginDropSite {
        guard let raw = p.raw["series"] else {
            if p.raw["at"] != nil { throw CommandError(code: .bad_params, message: "'at' needs a 'series'") }
            return .hostEnd
        }
        func rackBlock(_ id: UUID, in plugins: [ObjectPlugin]) -> ObjectPlugin? {
            for q in plugins {
                if q.id == id, q.rack != nil { return q }
                for s in q.childSeries { if let f = rackBlock(id, in: s) { return f } }
            }
            return nil
        }
        let location: SeriesLocation
        let count: Int
        if let name = raw.stringValue {
            guard name == "root" else {
                throw CommandError(code: .bad_params, message: "series: \"root\", {\"block\": id} or {\"voice\": id, \"index\": n}")
            }
            location = .root; count = chain.filter { !$0.isChannelPick }.count   // a cable pick is no card
        } else if case .object(let o) = raw, let b = o["block"]?.stringValue {
            guard let id = UUID(uuidString: b) else {
                throw CommandError(code: .bad_params, message: "series.block: invalid UUID")
            }
            guard let block = EditViewModel.findBlock(id, in: chain), let fb = block.fxBlock else {
                throw CommandError(code: .not_found, message: "unknown block: \(id.uuidString)")
            }
            location = .block(blockID: id); count = fb.plugins.filter { !$0.isChannelPick }.count
        } else if case .object(let o) = raw, let v = o["voice"]?.stringValue {
            guard let id = UUID(uuidString: v) else {
                throw CommandError(code: .bad_params, message: "series.voice: invalid UUID")
            }
            guard let index = o["index"]?.intValue else {
                throw CommandError(code: .bad_params, message: "series.index (the branch) required")
            }
            guard let block = rackBlock(id, in: chain), let rack = block.rack,
                  rack.voices.indices.contains(index) else {
                throw CommandError(code: .not_found, message: "unknown branch \(index) of block \(id.uuidString)")
            }
            location = .voice(blockID: id, voiceIndex: index); count = rack.voices[index].filter { !$0.isChannelPick }.count
        } else {
            throw CommandError(code: .bad_params, message: "series: \"root\", {\"block\": id} or {\"voice\": id, \"index\": n}")
        }
        let at = try p.int("at", or: count)
        guard (0...count).contains(at) else {
            throw CommandError(code: .bad_params, message: "'at' out of range 0…\(count)")
        }
        return .series(location, index: at)
    }

    /// The modifiers a drag command's `mode` stands for: move = none, copy = ⌥.
    static func dropModifiers(_ mode: String) throws -> NSEvent.ModifierFlags {
        switch mode {
        case "move": return []
        case "copy": return .option
        // ⌘ means nothing in a plugin drop (since 22 October 2026): these two exist so that a script can
        // ASSERT it — the outcome of "move_command" / "copy_command" must be that of "move" / "copy".
        case "move_command": return .command
        case "copy_command": return [.option, .command]
        default: throw CommandError(code: .bad_params,
                                    message: "mode must be move, copy, move_command or copy_command")
        }
    }

    /// Names a catalogue entry by `identifier` (exact) or, failing that, by `name` (first
    /// match, case-insensitive), with `format` settling ties between namesakes.
    static func resolvePlugin(_ p: CommandParams, in vm: EditViewModel) throws -> AvailablePlugin {
        let format = try p.optionalString("format")
        if let identifier = try p.optionalString("identifier") {
            guard let found = vm.availablePlugins.first(where: {
                $0.identifier == identifier && (format == nil || $0.formatName == format)
            }) else {
                throw CommandError(code: .not_found,
                                   message: "plugin not in the catalogue: '\(identifier)' "
                                          + "(run plugin.scan?)")
            }
            return found
        }
        guard let name = try p.optionalString("name") else {
            throw CommandError(code: .bad_params, message: "'identifier' or 'name' required")
        }
        let needle = name.lowercased()
        guard let found = vm.availablePlugins.first(where: {
            $0.name.lowercased() == needle && (format == nil || $0.formatName == format)
        }) ?? vm.availablePlugins.first(where: {
            $0.name.lowercased().contains(needle) && (format == nil || $0.formatName == format)
        }) else {
            throw CommandError(code: .not_found,
                               message: "no plugin named '\(name)' in the catalogue "
                                      + "(\(vm.availablePlugins.count) entries)")
        }
        return found
    }

    /// `bridgeStatus`: when given (`plugin.list`), a leaf plugin also carries `sidechain` — `null`
    /// (no key) or `{source, active, reason}`, `reason` being the refusal's raw value (null = active).
    /// @see EditViewModel.bridgeStatusNow
    static func pluginPayload(_ plugin: ObjectPlugin,
                              bridgeStatus: [UUID: BridgeScope.Refusal]? = nil) -> JSONValue {
        var payload: [String: JSONValue] = [
            "id": .string(plugin.id.uuidString),
            "name": .string(plugin.name),
            "manufacturer": .string(plugin.manufacturer),
            "identifier": .string(plugin.identifier),
            "format": .string(plugin.formatName),
            "enabled": .bool(plugin.isEnabled),
            "linked": .bool(plugin.isLinked),
            "color_index": .int(plugin.colorIndex),
        ]
        // Not installed on this machine: in the project with all its settings, off (M-PLG-12).
        if CommandContext.shared.viewModel?.absentPluginIDs.contains(plugin.id) == true { payload["absent"] = .bool(true) }
        // A parallel block is not a plugin: saying so keeps a script from trying to read its
        // parameters (it has no engine instance of its own).
        if let rack = plugin.rack {
            payload["is_rack"] = .bool(true)
            // Its branches, in order: each a series of entries (what `plugin.branch` makes and the tests read).
            payload["voices"] = .array(rack.voices.map { voice in
                .array(voice.map { pluginPayload($0, bridgeStatus: bridgeStatus) })
            })
            payload["wet_db"] = .array(ParallelVoices.paddedGains(rack.wetDb, count: rack.voices.count).map { .number(Double($0)) })
            payload["voice_mutes"] = .array(ParallelVoices.paddedMutes(rack.voiceMutes, count: rack.voices.count).map { .bool($0) })
            // Inside a bin (format 50): the definition's parallel block this one follows (null elsewhere).
            payload["definition"] = .stringOrNull(plugin.effectiveLinkGroupID?.uuidString)
        }
        // A send's marker is not a plugin either: it only says where the send towards `send_marker.aux`
        // taps the chain (`send.list` gives the position as a person reads it).
        if let marker = plugin.sendMarker {
            payload["is_send_marker"] = .bool(true)
            payload["send_marker"] = .object(["aux": .string(marker.auxID.uuidString)])
        }
        // A channel pick is not a plugin either: it says which channel of the cable it stands on goes on.
        if let pick = plugin.channelPick {
            payload["is_channel_pick"] = .bool(true)
            // In a bin: the definition's pick this instance follows (null elsewhere).
            payload["channel_pick"] = .object(["mode": .string(pick.mode.rawValue),
                                               "definition": .stringOrNull((plugin.effectiveLinkGroupID)?.uuidString)])
        }
        // An FX link's block is not a plugin either: its instances are listed under `plugins`, and
        // `plugin.set_param` & co. address THEM (they are ordinary instances, mirrors of the bin).
        if let block = plugin.fxBlock {
            payload["is_fx_block"] = .bool(true)
            payload["link"] = .string(block.linkID.uuidString)
            payload["detached"] = .bool(block.isDetached)
            payload["plugins"] = .array(block.plugins.map { pluginPayload($0, bridgeStatus: bridgeStatus) })
        }
        if let bridgeStatus, !plugin.isRack, plugin.fxBlock == nil, plugin.sendMarker == nil, plugin.channelPick == nil {
            if let key = plugin.sidechain {
                let why = bridgeStatus[plugin.id]
                payload["sidechain"] = .object(["source": .string(key.sourceID.uuidString),
                                                "active": .bool(why == nil),
                                                "reason": .stringOrNull(why?.rawValue)])
            } else {
                payload["sidechain"] = .null
            }
        }
        if let group = plugin.linkGroupID { payload["link_group"] = .string(group.uuidString) }
        // A leaf says whether it is a gain stage, and which face (@see GainStage.swift).
        if !plugin.isContainer { payload["gain_stage"] = .stringOrNull(plugin.gainStageFace?.rawValue) }
        // The trims around a leaf (@see EditViewModel+Trims), only when not neutral.
        if !plugin.isContainer, plugin.hasTrims {
            payload["trims"] = .object(["input_db": .number(Double(plugin.trims.input)),
                                        "output_db": .number(Double(plugin.trims.output)),
                                        "compensation_db": .number(Double(plugin.compensation))])
        }
        return .object(payload)
    }

    // MARK: MIDI

    static func notePayload(_ note: MidiNote, follows: Bool = false) -> JSONValue {
        var out: [String: JSONValue] = ["id": .string(note.id.uuidString),
                                        "pitch": .int(note.pitch),
                                        "start_beat": .number(note.startBeat),
                                        "length_beats": .number(note.lengthBeats),
                                        "velocity": .int(note.velocity),
                                        "disabled": .bool(note.disabled)]
        for kind in MidiNoteCurveKind.allCases where !note.curves[kind].isEmpty {
            out[kind.rawValue] = .array(note.curves[kind].map { .array([.number($0.t), .number(Double($0.v)), .number(Double($0.c))]) })
        }
        if follows {
            out["tuning_lift"] = .number(note.curves.lift)
            out["tuning_detached"] = .bool(note.tuningDetached)
        }
        return .object(out)
    }

    static func expressionPayload(_ lane: MidiExpressionLane) -> JSONValue {
        .object(["kind": .string(lane.kind.code),
                 "points": .array(lane.points.map { .array([.number($0.beat), .int($0.value)]) })])
    }

    // MARK: Consolidated object bakes

    /// Follows an asynchronous bake and closes the job when it is done.
    ///
    /// The view-model offers no public completion block: the render announces itself through
    /// `bakingIDs` (a lock taken before the engine call, released in its completion) and through
    /// `recomputingConsolidateIDs` for cascading re-bakes. So we watch those same flags — the ones
    /// `wait_idle` already reads — rather than instrumenting the view-model for the API alone.
    static func followBake(_ jobID: String, in vm: EditViewModel,
                           result: @escaping @MainActor () -> JSONValue) {
        let work = vm.work   // the document it was asked in, even once its tab is away
        Task { @MainActor in
            // Let the lock arm itself first: the render starts on a round trip through the engine,
            // and concluding "nothing in flight" on the first pass would end the job before it began.
            try? await Task.compatSleep(.milliseconds(50))
            while work.isRendering {
                try? await Task.compatSleep(.milliseconds(50))
            }
            JobRegistry.shared.finish(jobID, result: result())
        }
    }
}

// MARK: - Export

extension CommandAdapters {

    /// The requested format, with a message that NAMES the accepted values: a script that writes
    /// "aiff" should learn what exists, not merely that its word is wrong.
    static func exportFormat(_ p: CommandParams) throws -> ExportSettings.FileFormat {
        let raw = try p.string("format", or: "mp3").lowercased()
        guard let format = ExportSettings.FileFormat(rawValue: raw) else {
            throw CommandError(code: .bad_params,
                               message: "unknown format: '\(raw)' (expected: "
                                      + ExportSettings.FileFormat.allCases
                                          .map(\.rawValue).joined(separator: ", ") + ")")
        }
        return format
    }

    /// The encoding parameters shared by every export command: `format`, `sample_rate`,
    /// `bit_depth` (the API's own defaults — MP3, 44.1 kHz, 24 bits), validated against the format.
    static func exportEncoding(_ p: CommandParams, into settings: inout ExportSettings) throws {
        settings.format = try exportFormat(p)
        settings.sampleRate = try p.double("sample_rate", or: 44100)
        guard settings.format.sampleRates.contains(settings.sampleRate) else {
            throw CommandError(code: .bad_params,
                               message: "sample rate not supported in \(settings.format.rawValue): "
                                      + "\(Int(settings.sampleRate)) Hz (expected: "
                                      + settings.format.sampleRates
                                          .map { String(Int($0)) }.joined(separator: ", ") + ")")
        }
        let depth = try p.int("bit_depth", or: 24)
        guard depth == 16 || depth == 24 else {
            throw CommandError(code: .bad_params, message: "expected bit depth: 16 or 24")
        }
        settings.bitDepth = settings.format.isIntegerPCM && !settings.format.bitDepths.contains(depth) ? 24 : depth
        try exportVideo(p, into: &settings)
    }

    /// The parameters of a video's picture: `video_codec` + `video_quality` (mp4), `prores` (mov), `width` +
    /// `height`, `fps`. A size or a rate beyond the limits is brought back, and said (`limited`).
    static func exportVideo(_ p: CommandParams, into settings: inout ExportSettings) throws {
        func choice<T: RawRepresentable & CaseIterable>(_ key: String, _ fallback: T, for format: ExportSettings.FileFormat) throws -> T
        where T.RawValue == String {
            guard let raw = try p.optionalString(key) else { return fallback }
            guard settings.format == format else {
                throw CommandError(code: .bad_params, message: "'\(key)' only applies to \(format.rawValue)")
            }
            guard let v = T(rawValue: raw.lowercased()) else {
                throw CommandError(code: .bad_params, message: "'\(key)' expected: "
                                   + T.allCases.map(\.rawValue).joined(separator: ", "))
            }
            return v
        }
        settings.video.codec = try choice("video_codec", settings.video.codec, for: .mp4)
        settings.video.quality = try choice("video_quality", settings.video.quality, for: .mp4)
        settings.video.proRes = try choice("prores", settings.video.proRes, for: .mov)
        let w = try p.optionalInt("width"), h = try p.optionalInt("height"), fps = try p.optionalDouble("fps")
        if w != nil || h != nil || fps != nil, !settings.format.isVideo {
            throw CommandError(code: .bad_params, message: "'width', 'height' and 'fps' only apply to mp4 and mov")
        }
        guard (w == nil) == (h == nil) else {
            throw CommandError(code: .bad_params, message: "'width' and 'height' come as a pair")
        }
        if let w, let h {
            settings.videoFrame.width = VideoFrameChoice.side(w)
            settings.videoFrame.height = VideoFrameChoice.side(h)
            CommandQuestion.noteLimit("width", asked: Double(w), kept: Double(VideoFrameChoice.side(w)))
            CommandQuestion.noteLimit("height", asked: Double(h), kept: Double(VideoFrameChoice.side(h)))
        }
        if let fps {
            settings.videoFrame.fps = VideoFrameChoice.rate(fps)
            CommandQuestion.noteLimit("fps", asked: fps, kept: VideoFrameChoice.rate(fps))
        }
    }

    /// An `ExportProjectPrefs` as the API shows it (snake_case, only the fields that are set).
    static func exportPrefsJSON(_ p: ExportProjectPrefs) -> JSONValue {
        var o: [String: JSONValue] = [:]
        if let v = p.scope { o["scope"] = .string(v) }
        if let v = p.deselectedRegions { o["deselected_regions"] = .array(v.map { .string($0.uuidString) }) }
        if let v = p.format { o["format"] = .string(v) }
        if let v = p.sampleRate { o["sample_rate"] = .number(v) }
        if let v = p.bitDepth { o["bit_depth"] = .int(v) }
        if let v = p.dithering { o["dithering"] = .bool(v) }
        if let v = p.videoCodec { o["video_codec"] = .string(v) }
        if let v = p.videoQuality { o["video_quality"] = .string(v) }
        if let v = p.proRes { o["prores"] = .string(v) }
        if let v = p.videoWidth { o["width"] = .int(v) }
        if let v = p.videoHeight { o["height"] = .int(v) }
        if let v = p.videoFPS { o["fps"] = .number(v) }
        if let v = p.projectNameTemplate { o["project_name_template"] = .string(v) }
        if let v = p.regionsNameTemplate { o["regions_name_template"] = .string(v) }
        if let v = p.folder { o["folder"] = .string(v) }
        if let v = p.renderInBackground { o["render_in_background"] = .bool(v) }
        if let v = p.timeFieldUnit { o["time_field_unit"] = .string(v) }
        return .object(o)
    }

    /// `export.prefs.get` / `export.prefs.set`: what is stored, and what the window would open on.
    static func exportPrefsPayload(_ vm: EditViewModel) -> JSONValue {
        let e = vm.makeExportSettings()
        let effective = ExportProjectPrefs(
            scope: e.rangeMode.rawValue, deselectedRegions: nil, format: e.format.rawValue,
            sampleRate: e.sampleRate, bitDepth: e.bitDepth, dithering: e.dithering,
            videoCodec: e.video.codec.rawValue, videoQuality: e.video.quality.rawValue, proRes: e.video.proRes.rawValue,
            videoWidth: e.videoFrame.width, videoHeight: e.videoFrame.height, videoFPS: e.videoFrame.fps,
            projectNameTemplate: e.projectNameTemplate, regionsNameTemplate: e.regionsNameTemplate,
            folder: e.folder.path, renderInBackground: e.renderInBackground,
            timeFieldUnit: e.timeFieldMode.rawValue)
        guard case .object(var eff) = exportPrefsJSON(effective) else { return .null }
        eff["name"] = .string(e.name)
        return .object([
            "stored": vm.exportPrefsForDocument().map { exportPrefsJSON($0) } ?? .null,
            "effective": .object(eff),
        ])
    }

    static func exportPayload(_ job: ExportJob) -> JSONValue {
        var phase = "finished"
        var failure: String? = nil
        switch job.phase {
        case .preparing: phase = "preparing"
        case .rendering: phase = "rendering"
        case .encoding:  phase = "encoding"
        case .video:     phase = "video"
        case .finished:  phase = "finished"
        case .failed(let message): phase = "failed"; failure = message
        }
        var payload: [String: JSONValue] = [
            "running": .bool(job.isRunning),
            "phase": .string(phase),
            "progress": .number(job.progress),
            "destination": .string(job.destination.path),
            "format": .string(job.settings.format.rawValue),
            "sample_rate": .number(job.settings.sampleRate),
            // The project the render was LAUNCHED from, frozen: a render on a copy outlives a tab switch.
            "project_name": .string(job.projectName),
            "background": .bool(job.settings.renderInBackground),
        ]
        if let failure { payload["error"] = .string(failure) }
        // The export queue's element this render is (null for an export launched by hand).
        if let item = job.queueItemID { payload["queue_item_id"] = .string(item.uuidString) }
        return .object(payload)
    }

    /// A regions export, for `export.status` and the `job.wait` result: which region of how many is
    /// under way, the progress over the whole batch, and what became of each region.
    static func exportBatchPayload(_ batch: ExportBatch, currentProgress: Double) -> JSONValue {
        let results: [JSONValue] = zip(batch.targets, batch.outcomes).map { t, o -> JSONValue in
            var status = "pending"
            var error: String? = nil
            switch o {
            case .pending:          status = "pending"
            case .running:          status = "running"
            case .done:             status = "done"
            case .failed(let m):    status = "failed"; error = m
            case .cancelled:        status = "cancelled"
            }
            let url = batch.url(for: t)
            var r: [String: JSONValue] = [
                "id": .string(t.id.uuidString),
                "name": .string(t.regionName),
                "file": .string(url.lastPathComponent),
                "path": .string(url.path),
                "start": .number(t.start),
                "end": .number(t.end),
                "status": .string(status),
            ]
            if let error { r["error"] = .string(error) }
            return .object(r)
        }
        let cur = batch.currentTarget
        return .object([
            "active": .bool(batch.isActive),
            "total": .int(batch.total),
            // 1-based index of the region under way; `total` once the batch is over.
            "current": .int(batch.isActive ? batch.current + 1 : batch.total),
            "name": .stringOrNull(cur?.regionName),
            "file": .stringOrNull(cur.map { batch.url(for: $0).lastPathComponent }),
            "progress": .number(batch.overallProgress(currentRegion: currentProgress)),
            "done": .int(batch.doneCount),
            "failed": .int(batch.failedCount),
            "cancelled": .int(batch.cancelledCount),
            "cancel_requested": .bool(batch.cancelRequested),
            "folder": .string(batch.settings.folder.path),
            "results": .array(results),
        ])
    }

    /// The loudness measured so far. A value that does not exist yet (a window that has not filled)
    /// or is silence (−infinity) is `null`: JSON has no infinity, and "nothing yet" and "silence"
    /// deserve the same honest answer.
    static func loudnessPayload(_ a: LoudnessAnalysis) -> JSONValue {
        func number(_ v: Double?) -> JSONValue {
            guard let v, v.isFinite else { return .null }
            return .number(v)
        }
        return .object([
            "integrated": number(a.integrated),
            "lra": number(a.loudnessRange),
            "true_peak": number(a.truePeakDB),
            "momentary": number(a.latestMomentary),
            "short_term": number(a.latestShortTerm),
            "momentary_max": number(a.momentaryMax),
            "short_term_max": number(a.shortTermMax),
            "blocks": .int(a.blockCount),
        ])
    }

    /// Follows an export to its end. We read the phase rather than waiting for quiescence: a
    /// render on a copy leaves the app perfectly available, so `wait_idle` would call it idle while
    /// the file does not exist yet.
    static func followExport(_ jobID: String, in vm: EditViewModel, destination: URL) {
        Task { @MainActor in
            // A regions batch counts as running between two of its regions too.
            while vm.exportJob?.isRunning == true || vm.exportBatch?.isActive == true {
                try? await Task.compatSleep(.milliseconds(100))
            }
            guard let job = vm.exportJob else {
                // The status bar clears itself after a while: if we arrive after it, the file on disk
                // is the only witness left.
                let exists = FileManager.default.fileExists(atPath: destination.path)
                JobRegistry.shared.finish(jobID, result: .object([
                    "phase": .string(exists ? "finished" : "unknown"),
                    "destination": .string(destination.path),
                ]))
                return
            }
            var result = exportPayload(job)
            if let batch = vm.exportBatch, case .object(var o) = result {
                o["batch"] = exportBatchPayload(batch, currentProgress: job.progress)
                result = .object(o)
            }
            JobRegistry.shared.finish(jobID, result: result)
        }
    }
}

extension CommandAdapters {

    /// An export bound. A number is in SECONDS; a string follows one of the two notations used by
    /// the panel's fields, told apart by how many ':' it holds:
    ///   '90', '1:30', '1:30,5'  → clock time (ExportTimecode);
    ///   '3:1:0'                 → bar:beat:tick (MusicalTimecode).
    /// Refusing the string would force every musical script to redo the conversion on its own,
    /// with the project tempo — that is, to get it wrong one day.
    static func exportTime(_ p: CommandParams, _ key: String, in vm: EditViewModel) throws -> Double {
        // Read the raw JSON, NOT `optionalDouble`: that one throws on a string instead of
        // returning nil, and here a string is a perfectly valid form.
        guard let raw = p.raw[key] else {
            throw CommandError(code: .bad_params, message: "parameter '\(key)' required")
        }
        if let seconds = raw.doubleValue { return seconds }
        guard let text = raw.stringValue else {
            throw CommandError(code: .bad_params,
                               message: "parameter '\(key)': a number of seconds or a time "
                                      + "string was expected")
        }
        let musical = text.filter { $0 == ":" }.count == 2
        let parsed = musical
            ? MusicalTimecode.seconds(text, map: vm.tempoMap)
            : ExportTimecode.seconds(text)
        guard let value = parsed, value >= 0 else {
            throw CommandError(code: .bad_params,
                               message: "parameter '\(key)': unreadable time ('\(text)'). "
                                      + "Expected: seconds, 'm:ss,cc' or 'bar:beat:tick'")
        }
        return value
    }
}

extension CommandRegistry {
    /// The stem of a group made of objects that are on several stems (M-APP-10): the interface asks, a command is told.
    static let newGroupStemParam = ParamSpec("stem", "uuid", required: false,
        "The new group's stem. Required when the objects are on several stems; the error lists them.")

    /// A file with plugin ids carried twice asks whether to repair them: a command must be told (M-APP-10).
    @MainActor static func requirePluginIDAnswer(_ p: CommandParams, url: URL, in vm: EditViewModel) throws {
        guard p.raw["repair_plugin_ids"] == nil, vm.dialogPolicy == .ask,
              let doc = try? vm.decodeProjectDocument(at: url) else { return }
        let count = PluginIDUniqueness.duplicateDetails(items: doc.items, stems: doc.stems ?? [],
                                                        fxLinks: doc.fxLinks ?? []).count
        guard count > 0 else { return }
        throw CommandError(code: .invalid_state,
                           message: "\(count) plugin id(s) of this file are carried twice: "
                                  + "pass repair_plugin_ids: true (repair) or false (open it as it is)")
    }
}

extension CommandAdapters {

    /// A tempo map as the API writes it (@see project.tempo_map).
    static func json(_ map: TempoMap, reading times: [Double] = []) -> [String: JSONValue] {
        var out: [String: JSONValue] = [
            "points": .array(map.points.map { .object(["at": .number($0.at), "bpm": .number($0.bpm)]) }),
            "signatures": .array(map.signatures.map {
                .object(["at": .number($0.at), "numerator": .int($0.numerator), "denominator": .int($0.denominator)])
            }),
            "varies": .bool(!map.isSimple)]
        if !times.isEmpty {
            out["times"] = .array(times.map {
                .object(["time": .number($0), "crotchet": .number(map.beat(at: $0)), "bpm": .number(map.bpm(atTime: $0)),
                         "bar": .string(MusicalTimecode.string($0, map: map))])
            })
        }
        return out
    }

    /// `points` and `signatures`, each kept from `now` when it is not given.
    static func tempoMap(_ p: CommandParams, from now: TempoMap) throws -> TempoMap {
        func list(_ key: String) throws -> [[String: JSONValue]]? {
            guard p.raw[key] != nil else { return nil }
            return try p.array(key).map {
                guard case .object(let o) = $0 else { throw CommandError(code: .bad_params, message: "\(key): a list of objects") }
                return o
            }
        }
        func number(_ o: [String: JSONValue], _ key: String) throws -> Double {
            guard case .number(let v)? = o[key], v.isFinite else { throw CommandError(code: .bad_params, message: "\(key) must be a number") }
            return v
        }
        let points = try list("points")?.map { TempoPoint(at: try number($0, "at"), bpm: try number($0, "bpm")) }
        let signatures = try list("signatures")?.map { o -> TimeSignatureChange in
            let n = try number(o, "numerator"), d = try number(o, "denominator")
            guard (1...64).contains(n), n == n.rounded(), [1, 2, 4, 8, 16, 32].contains(d) else {
                throw CommandError(code: .bad_params, message: "numerator: 1 to 64; denominator: 1, 2, 4, 8, 16 or 32")
            }
            return TimeSignatureChange(at: try number(o, "at"), numerator: Int(n), denominator: Int(d))
        }
        if let points, points.isEmpty { throw CommandError(code: .bad_params, message: "points: at least one") }
        return TempoMap(points: points ?? now.points, signatures: signatures ?? now.signatures)
    }
}
