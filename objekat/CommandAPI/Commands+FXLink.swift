import Foundation

// MARK: - FX links (bins of shared plugins)

/// The `fxlink.*` family. An FX link is a NAMED bin of plugins that several hosts (objects or buses)
/// share: each host keeps its own engine instances, mirrored through the link machinery, and the bin
/// carries their order, on/off and an output section (volume, pan, mute). The model, its rules and
/// the reasons for them are at the head of `SoundObject/FXLink.swift`.
///
/// Two kinds of id, and telling them apart is this family's whole trap:
///  • the DEFINITION plugin's id (`plugins[].id` of a link) — what `add_plugin` returns and
///    `remove_plugin` / `move_plugin` / `set_plugin_enabled` take;
///  • the INSTANCE's id (`members[].instances[].id`) — an ordinary plugin of one host, the id
///    `plugin.set_param`, `plugin.get_params` and the automation address. `instances[].definition`
///    names the definition plugin it mirrors.
///
/// A host's block is named by `block` (its id in the host's chain) or, for convenience, by `link`
/// (the bin it belongs to — a host holds at most one block per bin through this door).
/// Undo policy `.handled` throughout: every mutator pushes its own single point.
extension CommandRegistry {

    // MARK: Payloads

    /// One entry of a definition: a plugin, a cable pick, or (format 50) a parallel block with its branches.
    private func definitionJSON(_ d: ObjectPlugin) -> JSONValue {
        var o: [String: JSONValue] = ["id": .string(d.id.uuidString),
                                      "name": .string(d.name),
                                      "manufacturer": .string(d.manufacturer),
                                      "identifier": .string(d.identifier),
                                      "format": .string(d.formatName),
                                      "enabled": .bool(d.isEnabled),
                                      // A choice of cable inside the bin (not a plugin): its mode, null for a plugin.
                                      "channel_pick": .stringOrNull(d.channelPick?.mode.rawValue)]
        if let rack = d.rack {
            o["is_rack"] = .bool(true)
            o["voices"] = .array(rack.voices.map { .array($0.map { definitionJSON($0) }) })
            o["wet_db"] = .array(ParallelVoices.paddedGains(rack.wetDb, count: rack.voices.count).map { .number(Double($0)) })
            o["voice_mutes"] = .array(ParallelVoices.paddedMutes(rack.voiceMutes, count: rack.voices.count).map { .bool($0) })
        }
        return .object(o)
    }

    /// One instance of a member's block: a plugin, a pick, or (format 50) a parallel block with its branches.
    private func instanceJSON(_ inst: ObjectPlugin) -> JSONValue {
        var o: [String: JSONValue] = ["id": .string(inst.id.uuidString),
                                      "definition": (inst.effectiveLinkGroupID.map { .string($0.uuidString) }) ?? .null,
                                      "name": .string(inst.name),
                                      "enabled": .bool(inst.isEnabled),
                                      "channel_pick": .stringOrNull(inst.channelPick?.mode.rawValue)]
        if let rack = inst.rack {
            o["is_rack"] = .bool(true)
            o["voices"] = .array(rack.voices.map { .array($0.map { instanceJSON($0) }) })
            o["wet_db"] = .array(ParallelVoices.paddedGains(rack.wetDb, count: rack.voices.count).map { .number(Double($0)) })
            o["voice_mutes"] = .array(ParallelVoices.paddedMutes(rack.voiceMutes, count: rack.voices.count).map { .bool($0) })
        }
        return .object(o)
    }

    private func fxLinkJSON(_ link: FXLink, in vm: EditViewModel) -> JSONValue {
        let members = vm.fxLinkMembers(link.id)
        return .object([
            "id": .string(link.id.uuidString),
            "name": .string(link.name),
            // B.9: true once the user named the bin (explicit `name`, `fxlink.rename`, the inline
            // field) — it then never follows an object again; `name_source` is the object / stem it
            // follows while it is not.
            "user_named": .bool(link.userNamed),
            "name_source": link.nameSourceID.map { .string($0.uuidString) } ?? .null,
            "color_index": .int(link.colorIndex),
            "enabled": .bool(link.isEnabled),
            "plugins": .array(link.plugins.map { definitionJSON($0) }),
            "members": .array(members.map { m in
                let fb = m.block.fxBlock
                var o: [String: JSONValue] = [
                    "host": .string(m.hostID.uuidString),
                    "is_stem": .bool(vm.isStemHost(m.hostID)),
                    "block": .string(m.block.id.uuidString),
                    "detached": .bool(fb?.isDetached ?? false),
                    "instances": .array((fb?.plugins ?? []).map { instanceJSON($0) }),
                ]
                if fb?.isDetached == true, let l = fb?.local {
                    o["local"] = .object(["enabled": .bool(l.isEnabled)])
                }
                return .object(o)
            }),
        ])
    }

    /// One definition plugin of a bin whose attached members disagree (@see `FXLinkDivergence`).
    static func fxLinkDivergenceJSON(_ d: FXLinkDivergence.Detail) -> JSONValue {
        .object([
            "link": .string(d.linkID.uuidString),
            "link_name": .string(d.linkName),
            "definition": .string(d.definitionID.uuidString),
            "plugin_name": .string(d.pluginName),
            "definition_in_majority": .bool(d.definitionInMajority),
            "divergent_count": .int(d.divergentFromDefinition.count),
            "members": .array(d.members.map { m in
                .object(["host": .string(m.hostID.uuidString),
                         "host_name": .string(m.hostName),
                         "block": .string(m.blockID.uuidString),
                         "instance": .string(m.instanceID.uuidString),
                         "matches_definition": .bool(m.matchesDefinition),
                         "state_class": .int(m.stateClass)])
            }),
        ])
    }

    private func requireFXLink(_ p: CommandParams, _ key: String = "link",
                               in vm: EditViewModel) throws -> FXLink {
        let id = try p.uuid(key)
        guard let link = vm.fxLink(id) else {
            throw CommandError(code: .not_found, message: "unknown FX link: \(id.uuidString)")
        }
        return link
    }

    /// The host's block, named by `block` or by `link`.
    private func requireBlock(_ p: CommandParams, on hostID: UUID,
                              in vm: EditViewModel) throws -> ObjectPlugin {
        guard let chain = vm.chainPlugins(hostID) else {
            throw CommandError(code: .not_found, message: "unknown host: \(hostID.uuidString)")
        }
        let blocks = EditViewModel.fxBlocks(in: chain)
        if let blockID = try p.optionalUUID("block") {
            guard let b = blocks.first(where: { $0.id == blockID }) else {
                throw CommandError(code: .not_found, message: "unknown block: \(blockID.uuidString)")
            }
            return b
        }
        let linkID = try p.uuid("link")
        guard let b = blocks.first(where: { $0.fxBlock?.linkID == linkID }) else {
            throw CommandError(code: .not_found,
                               message: "host \(hostID.uuidString) holds no block of link \(linkID.uuidString)")
        }
        return b
    }

    private func refused(_ what: String) -> CommandError {
        CommandError(code: .invalid_state, message: what)
    }

    func registerFXLinkCommands() {

        register("fxlink.list",
                 summary: "Every FX link of the project: definition, output section and members.") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            // Only the bins some block still refers to: an orphan (what a deleted object leaves
            // behind, kept in memory for the undo) is not part of the project.
            let live = vm.fxLinks.filter { !vm.fxLinkMembers($0.id).isEmpty }
            return .object(["links": .array(live.map { self.fxLinkJSON($0, in: vm) }),
                            "count": .int(live.count)])
        }

        register("fxlink.get",
                 summary: "One FX link: definition, output section and members.",
                 params: [ParamSpec("link", "uuid", "The link.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            return self.fxLinkJSON(try self.requireFXLink(p, in: vm), in: vm)
        }

        register("fxlink.create",
                 summary: "Creates an FX link. With `host` + `plugins`: those plugins of one host's "
                        + "chain become the bin's definition and the host's own instances its block. "
                        + "With `objects`: the first of them (timeline order) that has plugins gives "
                        + "the definition (the first run of plain plugins of its chain) and the "
                        + "others receive a block of it at the end of their chain.",
                 params: [ParamSpec("host", "uuid", required: false, "Carrying object or stem."),
                          ParamSpec("plugins", "array<uuid>", required: false,
                                    "Plain plugins of that chain, in ONE series."),
                          ParamSpec("objects", "array<uuid>", required: false,
                                    "Alternative to host+plugins: several timeline objects."),
                          ParamSpec("name", "string", required: false,
                                    "Name, kept as typed and never followed again (default: the "
                                  + "host's name, made unique, which follows its renaming).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let name = try p.optionalString("name")
            let linkID: UUID?
            if p.raw["objects"] != nil {
                linkID = vm.createFXLinkFromObjects(try p.uuids("objects"), name: name)
            } else {
                let host = try p.uuid("host")
                guard vm.chainPlugins(host) != nil else {
                    throw CommandError(code: .not_found, message: "unknown host: \(host.uuidString)")
                }
                try CommandAdapters.refuseLinkOnSend([host], in: vm)
                linkID = vm.createFXLink(from: host, pluginIDs: try p.uuids("plugins"), name: name)
            }
            guard let linkID, let link = vm.fxLink(linkID) else {
                throw self.refused("no FX link could be made of that (plugins must be plain, in one "
                                 + "series, and not already in a bin)")
            }
            return self.fxLinkJSON(link, in: vm)
        }

        register("fxlink.delete",
                 summary: "Dissolves an FX link: every member keeps its plugins, inline and independent "
                        + "(the bin's volume/pan/mute are not carried over; a bypass is).",
                 params: [ParamSpec("link", "uuid", "The link.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let link = try self.requireFXLink(p, in: vm)
            vm.deleteFXLink(link.id)
            return .object(["deleted": .string(link.id.uuidString)])
        }

        register("fxlink.remove_everywhere",
                 summary: "Removes an FX link from every member: each block goes WITH its plugins, and the "
                        + "link is gone (the ✕ menu's « Remove everywhere », without its confirmation).",
                 params: [ParamSpec("link", "uuid", "The link.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let link = try self.requireFXLink(p, in: vm)
            vm.removeFXLinkEverywhere(link.id)
            return .object(["removed": .string(link.id.uuidString)])
        }

        register("fxlink.rename",
                 summary: "Renames an FX link (by hand: it stops following its object's name).",
                 params: [ParamSpec("link", "uuid", "The link."), ParamSpec("name", "string", "New name.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let link = try self.requireFXLink(p, in: vm)
            vm.renameFXLink(link.id, to: try p.string("name"))
            return self.fxLinkJSON(vm.fxLink(link.id) ?? link, in: vm)
        }

        register("debug.rename_shortcut",
                 summary: "Presses ⌘R as the timeline would (B.9): while the signal view holds the "
                        + "keyboard and its selection designates ONE FX link bin, the bin's inline rename "
                        + "opens (`SynopticUIState.renamingFXLinkID`); with a stem's popover open the stem is "
                        + "put in rename (the Main: nothing); while the Inputs list holds the keyboard the ONE "
                        + "selected row is put in rename (none or several: nothing, the object is left alone); "
                        + "otherwise the one selected object / marker is put in rename. The headless run has no "
                        + "focus, so the situation is given: `claim: \"inputs\"` makes the Inputs list hold the "
                        + "keyboard, `stem_popover` opens that stem's popover (the model's state; absent = no "
                        + "claim, no popover). Answers what it did: `target` = fxlink · stem · input · object · "
                        + "objects · annotation · marker_lane · none, with the `id` (input: `first`, `count`; objects: `ids`), "
                        + "and `renaming_fxlink` / `renaming_stem` / `renaming_input` / `renaming_id` / `renaming_list` "
                        + "after the press.",
                 params: [ParamSpec("claim", "string", required: false,
                                    "\"inputs\" = the Inputs list holds the keyboard, \"sound_list\" = the sound list "
                                    + "does. Absent = nobody does."),
                          ParamSpec("stem_popover", "uuid", required: false,
                                    "A stem (or the Main) whose popover is open. Absent = none.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let claim = try p.optionalString("claim")
            guard claim == nil || claim == "inputs" || claim == "sound_list" else {
                throw CommandError(code: .bad_params, message: "'claim' can only be \"inputs\" or \"sound_list\"")
            }
            let popover = try p.optionalUUID("stem_popover")
            if let popover, !vm.stems.contains(where: { $0.id == popover }) {
                throw CommandError(code: .not_found, message: "no stem \(popover)")
            }
            SynopticUIState.shared.renamingFXLinkID = nil
            vm.renamingStemID = nil
            vm.renamingInput = nil
            vm.renamingID = nil
            vm.openStemPopoverID = popover
            KeyboardClaim.shared.revoke()
            if claim == "inputs" { KeyboardClaim.shared.claim(.inputs) }
            if claim == "sound_list" { KeyboardClaim.shared.claim(.soundList) }
            vm.renamingListID = nil
            // The situation was a simulation: nothing on screen would carry it on (the popover's field, the
            // list's focus), so it is taken down again once answered. The row in rename stays, as an object's does.
            defer { KeyboardClaim.shared.revoke(); vm.openStemPopoverID = nil; vm.renamingStemID = nil }
            let target = vm.performRenameShortcut()
            var o: [String: JSONValue] = [:]
            switch target {
            case .fxLink(let id):     o["target"] = .string("fxlink");     o["id"] = .string(id.uuidString)
            case .stem(let id):       o["target"] = .string("stem");       o["id"] = .string(id.uuidString)
            case .input(let slot):    o["target"] = .string("input");      o["id"] = .stringOrNull(slot.group?.uuidString)
                                      o.merge(Self.inputSlotJSON(slot, vm: vm)) { a, _ in a }
            case .object(let id):     o["target"] = .string("object");     o["id"] = .string(id.uuidString)
            case .objects(let ids):   o["target"] = .string("objects");    o["id"] = .null
                                      o["ids"] = .array(ids.map { .string($0.uuidString) })
            case .annotation(let id): o["target"] = .string("annotation"); o["id"] = .string(id.uuidString)
            case .markerLane(let id): o["target"] = .string("marker_lane"); o["id"] = .string(id.uuidString)
            case .none:               o["target"] = .string("none");       o["id"] = .null
            }
            o["renaming_fxlink"] = SynopticUIState.shared.renamingFXLinkID.map { .string($0.uuidString) } ?? .null
            o["renaming_stem"] = vm.renamingStemID.map { .string($0.uuidString) } ?? .null
            o["renaming_input"] = vm.renamingInput.map { .object(Self.inputSlotJSON($0, vm: vm)) } ?? .null
            o["renaming_id"] = vm.renamingID.map { .string($0.uuidString) } ?? .null
            o["renaming_list"] = vm.renamingListID.map { .string($0.uuidString) } ?? .null
            return .object(o)
        }

        register("debug.escape",
                 summary: "Presses a BARE Esc as the timeline would once the chords and the modes in progress "
                        + "have had their say: deselects, back to the arrow tool, every solo off, recording "
                        + "zones disarmed — and, only when NO solo was on and a plugin window is open, closes every plugin "
                        + "editor INSTEAD of deselecting (the next Esc deselects). Answers "
                        + "`had_solo` (before the press) and `closed_editors`.",
                 params: [ParamSpec("windows_open", "bool", required: false,
                                    "Pretend a plugin window is open or not (headless opens none); absent = the real state."),
                          ParamSpec("open_editors", "array", required: false,
                                    "Pretend the editors of these plugins (uuids) are the ones open: the locked ones do not count. Ignored with `windows_open`.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let hadSolo = vm.hasAnySolo
            var windowsOpen = try p.optionalBool("windows_open")
            if windowsOpen == nil, p.raw["open_editors"] != nil {
                windowsOpen = !EditorLockRules.concerned(try p.uuids("open_editors"),
                                                         locked: Set(vm.editorLocks.keys)).isEmpty
            }
            let closed = vm.performBareEscape(windowsOpen: windowsOpen)
            return .object(["had_solo": .bool(hadSolo), "closed_editors": .bool(closed)])
        }

        register("fxlink.set_color",
                 summary: "Sets the colour of an FX link (an index into the plugin palette).",
                 params: [ParamSpec("link", "uuid", "The link."),
                          ParamSpec("color_index", "int", "Palette index.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let link = try self.requireFXLink(p, in: vm)
            let i = try p.int("color_index")
            guard i >= 0 && i < ObjekatPalette.plugins.count else {
                throw CommandError(code: .bad_params, message: "color_index out of range")
            }
            vm.setFXLinkColor(link.id, colorIndex: i)
            return self.fxLinkJSON(vm.fxLink(link.id) ?? link, in: vm)
        }

        register("fxlink.add_plugin",
                 summary: "Adds a plugin to the bin's definition: every attached member gets an "
                        + "instance. Either from the catalogue (identifier/name/format, like plugin.add) "
                        + "or as a COPY of a plugin of some host (`from_host` + `from_plugin`, its live "
                        + "state included; the source is left as it is). Answers the DEFINITION id.",
                 params: [ParamSpec("link", "uuid", "The link."),
                          ParamSpec("identifier", "string", required: false, "Exact catalogue identifier."),
                          ParamSpec("name", "string", required: false, "Failing an identifier: a name."),
                          ParamSpec("format", "string", required: false, "Format to settle ties."),
                          ParamSpec("from_host", "uuid", required: false, "Host of the plugin to copy."),
                          ParamSpec("from_plugin", "uuid", required: false, "The plugin to copy."),
                          ParamSpec("index", "int", required: false, "Place in the definition (default: end).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let link = try self.requireFXLink(p, in: vm)
            let index = try p.optionalInt("index")
            let defID: UUID?
            if p.raw["from_plugin"] != nil {
                let host = try p.uuid("from_host")
                let source = try CommandAdapters.requirePlugin(try p.uuid("from_plugin"), on: host, in: vm)
                defID = vm.fxAddPlugin(linkID: link.id, template: source,
                                       state: vm.fxLiveState(of: source), at: index)
            } else {
                let available = try CommandAdapters.resolvePlugin(p, in: vm)
                let template = vm.freshPlugin(available)   // its type's default preset, if one is set
                defID = vm.fxAddPlugin(linkID: link.id, template: template, state: template.stateXML, at: index)
            }
            guard let defID else {
                throw CommandError(code: .engine_error, message: "the engine could not instantiate that plugin")
            }
            return .object(["link": self.fxLinkJSON(vm.fxLink(link.id) ?? link, in: vm),
                            "definition": .string(defID.uuidString)])
        }

        register("fxlink.remove_plugin",
                 summary: "Removes a plugin (by DEFINITION id) from the bin: every member loses it.",
                 params: [ParamSpec("link", "uuid", "The link."),
                          ParamSpec("plugin", "uuid", "The definition plugin.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let link = try self.requireFXLink(p, in: vm)
            guard vm.fxRemovePlugin(linkID: link.id, definitionID: try p.uuid("plugin")) else {
                throw CommandError(code: .not_found, message: "unknown definition plugin")
            }
            return self.fxLinkJSON(vm.fxLink(link.id) ?? link, in: vm)
        }

        register("fxlink.move_plugin",
                 summary: "Reorders the bin's definition: every member follows.",
                 params: [ParamSpec("link", "uuid", "The link."),
                          ParamSpec("plugin", "uuid", "The definition plugin."),
                          ParamSpec("index", "int", "Its place once taken out of the list.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let link = try self.requireFXLink(p, in: vm)
            let id = try p.uuid("plugin")
            guard link.plugins.contains(where: { $0.id == id }) else {
                throw CommandError(code: .not_found, message: "unknown definition plugin (or one inside a parallel block)")
            }
            vm.fxMovePlugin(linkID: link.id, definitionID: id, to: try p.int("index"))
            return self.fxLinkJSON(vm.fxLink(link.id) ?? link, in: vm)
        }

        register("fxlink.set_plugin_enabled",
                 summary: "Enables or bypasses ONE plugin of the bin (by definition id), for every member.",
                 params: [ParamSpec("link", "uuid", "The link."),
                          ParamSpec("plugin", "uuid", "The definition plugin."),
                          ParamSpec("enabled", "bool", "On or off.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let link = try self.requireFXLink(p, in: vm)
            let id = try p.uuid("plugin")
            guard let def = link.definitionLeaves.first(where: { $0.id == id }) else {
                throw CommandError(code: .not_found, message: "unknown definition plugin")
            }
            if def.isGainStage { throw CommandAdapters.gainStageNoBypass(id) }
            vm.fxSetPluginEnabled(linkID: link.id, definitionID: id, enabled: try p.bool("enabled"))
            return self.fxLinkJSON(vm.fxLink(link.id) ?? link, in: vm)
        }

        register("fxlink.set_enabled",
                 summary: "The bin's COMMON on/off: off bypasses every attached member's block.",
                 params: [ParamSpec("link", "uuid", "The link."), ParamSpec("enabled", "bool", "On or off.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let link = try self.requireFXLink(p, in: vm)
            vm.fxSetEnabled(linkID: link.id, enabled: try p.bool("enabled"))
            return self.fxLinkJSON(vm.fxLink(link.id) ?? link, in: vm)
        }

        register("fxlink.attach",
                 summary: "Gives a host (object or bus) a block of the bin, at the end of its chain "
                        + "(or at `index`). A host holding a DETACHED block of it gets it reattached.",
                 params: [ParamSpec("link", "uuid", "The link."),
                          ParamSpec("host", "uuid", "Receiving object or stem."),
                          ParamSpec("index", "int", required: false, "Place in the host's chain (default: end).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let link = try self.requireFXLink(p, in: vm)
            let host = try p.uuid("host")
            guard vm.chainPlugins(host) != nil else {
                throw CommandError(code: .not_found, message: "unknown host: \(host.uuidString)")
            }
            try CommandAdapters.refuseLinkOnSend([host], in: vm)
            let place = try p.optionalInt("index").map { (SeriesLocation.root, $0) }
            guard let block = vm.attachFXLink(link.id, to: host, at: place) else {
                throw self.refused("the host could not be attached to that link")
            }
            return .object(["block": .string(block.uuidString),
                            "link": self.fxLinkJSON(vm.fxLink(link.id) ?? link, in: vm)])
        }

        register("fxlink.detach",
                 summary: "Takes a host's block out of the bin, in place: the host keeps an INDEPENDENT "
                        + "copy of the chain as it is now, with its own output section.",
                 params: [ParamSpec("host", "uuid", "The host."),
                          ParamSpec("block", "uuid", required: false, "The host's block."),
                          ParamSpec("link", "uuid", required: false, "Or the bin it belongs to.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let host = try p.uuid("host")
            let block = try self.requireBlock(p, on: host, in: vm)
            guard vm.detachFXBlock(hostID: host, blockID: block.id) else {
                throw self.refused("that block is already detached")
            }
            return .object(["block": .string(block.id.uuidString)])
        }

        register("fxlink.reattach",
                 summary: "Puts a detached block back on its bin: the host realigns on the definition "
                        + "(order, membership, output) and adopts the group's settings.",
                 params: [ParamSpec("host", "uuid", "The host."),
                          ParamSpec("block", "uuid", required: false, "The host's block."),
                          ParamSpec("link", "uuid", required: false, "Or the bin it belongs to.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let host = try p.uuid("host")
            let block = try self.requireBlock(p, on: host, in: vm)
            guard vm.reattachFXBlock(hostID: host, blockID: block.id) else {
                throw self.refused("that block is not detached")
            }
            return .object(["block": .string(block.id.uuidString)])
        }

        register("fxlink.release",
                 summary: "The host leaves the bin for good and KEEPS its plugins, inline and independent.",
                 params: [ParamSpec("host", "uuid", "The host."),
                          ParamSpec("block", "uuid", required: false, "The host's block."),
                          ParamSpec("link", "uuid", required: false, "Or the bin it belongs to.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let host = try p.uuid("host")
            let block = try self.requireBlock(p, on: host, in: vm)
            vm.releaseFXBlock(hostID: host, blockID: block.id)
            return .object(["host": .string(host.uuidString),
                            "plugins": .array((vm.chainPlugins(host) ?? []).map { CommandAdapters.pluginPayload($0) })])
        }

        register("fxlink.remove_block",
                 summary: "The host drops the block AND its instances (the bin and the other members stay).",
                 params: [ParamSpec("host", "uuid", "The host."),
                          ParamSpec("block", "uuid", required: false, "The host's block."),
                          ParamSpec("link", "uuid", required: false, "Or the bin it belongs to.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let host = try p.uuid("host")
            let block = try self.requireBlock(p, on: host, in: vm)
            vm.removeFXBlock(hostID: host, blockID: block.id)
            return .object(["host": .string(host.uuidString)])
        }

        register("fxlink.move_block",
                 summary: "Moves a host's block within its chain (root series): `index` is its place "
                        + "counted BEFORE the move, like the synoptic's drop position.",
                 params: [ParamSpec("host", "uuid", "The host."),
                          ParamSpec("block", "uuid", required: false, "The host's block."),
                          ParamSpec("link", "uuid", required: false, "Or the bin it belongs to."),
                          ParamSpec("index", "int", "Target place in the root chain.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let host = try p.uuid("host")
            let block = try self.requireBlock(p, on: host, in: vm)
            vm.moveFXBlock(hostID: host, blockID: block.id, to: .root, at: try p.int("index"))
            return .object(["host": .string(host.uuidString),
                            "plugins": .array((vm.chainPlugins(host) ?? []).map { CommandAdapters.pluginPayload($0) })])
        }

        register("fxlink.set_local_output",
                 summary: "The common on/off of a DETACHED block (its own copy of the bin's rules). A bin "
                        + "has no output section since format 25: `gain_db` / `pan` / `muted` are refused "
                        + "(a level on a bin is a gain stage among its plugins, `plugin.add_gain_stage`).",
                 params: [ParamSpec("host", "uuid", "The host."),
                          ParamSpec("block", "uuid", required: false, "The host's block."),
                          ParamSpec("link", "uuid", required: false, "Or the bin it belongs to."),
                          ParamSpec("enabled", "bool", "Common on/off of the copy.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            if p.raw["gain_db"] != nil || p.raw["pan"] != nil || p.raw["muted"] != nil {
                throw CommandError(code: .bad_params,
                                   message: "a bin has no output section since format 25: use a gain stage")
            }
            let host = try p.uuid("host")
            let block = try self.requireBlock(p, on: host, in: vm)
            guard vm.fxSetLocalEnabled(hostID: host, blockID: block.id, enabled: try p.bool("enabled"))
            else { throw self.refused("only a detached block has an on/off of its own") }
            return .object(["block": .string(block.id.uuidString)])
        }

        register("synoptic.cards",
                 summary: "How the signal view draws each plugin card of a host, in reading order: "
                        + "own on/off, whether it sits in an FX link's block, and whether it is drawn "
                        + "greyed (its bin is off).",
                 params: [ParamSpec("host", "uuid", "The object or bus.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let host = try p.uuid("host")
            guard let cards = vm.synopticCards(host: host) else {
                throw CommandError(code: .not_found, message: "unknown host: \(host.uuidString)")
            }
            return .object(["host": .string(host.uuidString),
                            "cards": .array(cards.map { c in
                                .object(["id": .string(c.id.uuidString),
                                         "name": .string(c.name),
                                         "enabled": .bool(c.isEnabled),
                                         "in_fx_block": .bool(c.inFXBlock),
                                         "greyed": .bool(c.greyedByBlock)])
                            })])
        }

        register("fxlink.sync",
                 summary: """
                 Repairs a bin whose members have drifted apart (a session saved before the engine \
                 kept linked instances in agreement at rest, chunk included): the state of this \
                 instance stands, and is laid on the other members of its group whatever the \
                 engine believed it had already synchronised. `pushed` lists the instances \
                 overwritten (empty if they already agreed). Not undoable, like any change of a \
                 plugin's state made outside the model; the project is marked modified.
                 """,
                 params: [ParamSpec("plugin", "uuid", "The instance whose state is to prevail.")],
                 undo: .none) { p in
            let engine = try CommandContext.shared.requireEngine()
            let id = try p.uuid("plugin")
            let pushed = engine.resyncLinkedState(from: id.uuidString)
            return .object(["plugin": .string(id.uuidString),
                            "pushed": .array(pushed.map { .string($0) })])
        }

        register("fxlink.divergences",
                 summary: """
                 The FX link bins whose ATTACHED members do not decode to one state, read off the \
                 LIVE instances (F4). States are compared on what the plugin plays — Pro-Q 4's \
                 576 floats, PHA-979's records, an Audio Unit's \"data\" parameters — never on raw \
                 chunks (instance names make sound members differ); a plugin none of these reads \
                 is not compared. One entry per definition plugin with members off the definition: \
                 each member says whether it `matches_definition` and its `state_class` (0 = the \
                 state most members share). What the FILE held at the last load is in \
                 `project.load_status`'s `last_load.fx_link_divergences`.
                 """,
                 params: [ParamSpec("live", "bool", required: false,
                                    "false = read the model's stored states instead of the live instances (default true).")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let details = vm.fxLinkDivergences(live: try p.bool("live", or: true))
            return .object(["count": .int(details.count),
                            "divergences": .array(details.map(Self.fxLinkDivergenceJSON))])
        }

        register("fxlink.repair_divergences",
                 summary: """
                 Repairs the bins `fxlink.divergences` reports (all of them, or one `link`): every \
                 member that differs receives the reference state on its live instance and in the \
                 model. `reference` "definition" (default) lays the definition's state; "majority" \
                 lays the state most attached members share, and the definition takes it too when \
                 it was outside it. ONE undo step (`edit.undo` gives the members their former \
                 states back); nothing at all — no undo point — when everything already agrees. \
                 Never done by a load on its own: the alert asks a hand, a script calls this.
                 """,
                 params: [ParamSpec("reference", "string", required: false, "\"definition\" (default) or \"majority\"."),
                          ParamSpec("link", "uuid", required: false, "Only this bin.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard let reference = FXLinkDivergence.Reference(rawValue: try p.string("reference", or: "definition")) else {
                throw CommandError(code: .bad_params, message: "reference must be \"definition\" or \"majority\"")
            }
            let only = try p.optionalUUID("link")
            let details = vm.fxLinkDivergences(live: true).filter { only == nil || $0.linkID == only }
            let fixes = vm.repairFXLinkDivergences(details, reference: reference, live: true)
            var instances: [JSONValue] = []
            var definitions: [JSONValue] = []
            for f in fixes {
                switch f.target {
                case .instance(_, _, let id): instances.append(.string(id.uuidString))
                case .definition(_, let id): definitions.append(.string(id.uuidString))
                }
            }
            return .object(["reference": .string(reference.rawValue),
                            "bins": .int(details.count),
                            "instances": .array(instances),
                            "definitions": .array(definitions)])
        }

        register("plugin.link_overlay",
                 summary: "What the timeline's link overlay (halo + star) would show while this plugin's "
                        + "editor is open: the source object, the objects joined to it and the colour "
                        + "(palette index) of the link — the BIN's for a plugin in an FX link's block, "
                        + "the plugin's own (and the object alone) for any other plugin.",
                 params: [ParamSpec("plugin", "uuid", "Any plugin instance of an object.")]) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("plugin")
            guard let info = vm.linkOverlayInfo(forPlugin: id) else {
                throw CommandError(code: .not_found, message: "no object holds plugin \(id.uuidString)")
            }
            return .object(["plugin": .string(id.uuidString),
                            "source": .string(info.sourceObjectID.uuidString),
                            "members": .array(info.memberObjectIDs.map { .string($0.uuidString) }),
                            "color_index": .int(info.colorIndex),
                            "fx_link": info.fxLinkID.map { .string($0.uuidString) } ?? .null])
        }
    }
}
