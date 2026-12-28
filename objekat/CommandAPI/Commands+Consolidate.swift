import Foundation

// MARK: - Consolidated objects (reusable definitions)

/// A consolidated object is a subtree BAKED once (wave + sidecar in `samples/consolidate/`, or the
/// legacy `samples/objects/` for a project from before the rename) and laid down
/// as N linked instances: editing one updates them all. The bake is ASYNCHRONOUS — the engine
/// renders the submix in the background — so every command that starts one returns a `job_id`
/// rather than lying about work that isn't finished. `job.wait` or `wait_idle` closes the loop.
///
extension CommandRegistry {

    /// Before the job exists: a bake that would lose a coded effect needs `allow_missing` (@see confirmWithoutLanguages).
    private static func requireLanguages(_ vm: EditViewModel, _ objects: [SoundObject], _ p: CommandParams) throws {
        let absent = vm.absentLanguageNames(in: objects)
        guard !absent.isEmpty, try !p.bool("allow_missing", or: false) else { return }
        throw CommandError(code: .invalid_state, message: "the extension \(absent.joined(separator: ", ")) is not installed: "
                           + "its effects would be missing from the picture; pass allow_missing: true to accept")
    }

    func registerConsolidateCommands() {

        register("consolidate.list",
                 summary: "Consolidated object definitions and their instances.") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            // Sorted by name, then by id: two definitions routinely share a name (every clip
            // consolidated from `bip.wav` is called "bip.wav"), and the registry is a dictionary —
            // without the tie-break two identical reads could list them in different orders.
            let definitions = vm.consolidateDefinitions.values.sorted {
                ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString)
            }.map { def -> JSONValue in
                .object([
                    "id": .string(def.id.uuidString),
                    "name": .string(def.name),
                    "revision": .int(def.revision),
                    "was_group": .bool(def.wasGroup),
                    "wave": .string(def.wave),
                    // The image of the content (M-VID-08): the movie beside the wave, null when it shows none.
                    "picture": def.picture.map { v in
                        .object(["file": .string(ProjectFileUsage.pictureName(forWave: def.wave)),
                                 "width": .int(v.pixelSize.width), "height": .int(v.pixelSize.height),
                                 "fps": .number(v.nominalFPS)])
                    } ?? .null,
                    // What closing an edit session does to the other instances: ask | propagate | variant.
                    "close_mode": .string(def.closeMode.rawValue),
                    // Placements + definitions whose content holds this one (nested instances).
                    "instance_count": .int(vm.consolidateUserCount(def.id)),
                    // False with a single instance: a variant would have nothing to preserve, so a
                    // closing applies everywhere whatever `close_mode` says (the setting is kept).
                    "variant_available": .bool(vm.consolidateHasOtherInstances(def.id)),
                    // Stale = a definition this one depends on has been re-baked since.
                    // Exposing it saves a script from hearing a sound that is no longer the right one.
                    "stale": .bool(vm.isConsolidateStale(def.id)),
                    "placements": .array(vm.placementIDs(forConsolidate: def.id)
                        .map { .string($0.uuidString) }),
                    // The placements the violet link traits join together (the placements, minus the
                    // stage of a session about to leave for a variant).
                    "linked": .array(vm.placementIDs(forConsolidate: def.id)
                        .filter { !vm.isForkingStage($0) }.map { .string($0.uuidString) }),
                ])
            }
            return .object(["definitions": .array(definitions), "count": .int(definitions.count)])
        }

        register("consolidate.video_format",
                 summary: "The ProRes a consolidated object's image is written in, for every project (a preference): lt, "
                        + "422 or hq. ProRes 4444 is used instead when the content has holes or fades. Without `format`, reads it.",
                 params: [ParamSpec("format", "string", required: false, "lt, 422 or hq.")]) { p in
            if let name = try p.optionalString("format") {
                guard let choice = VideoEncoding.ProRes(rawValue: name) else {
                    throw CommandError(code: .bad_params, message: "format: lt, 422 or hq (got '\(name)')")
                }
                ObjekatPreferences.shared.consolidatedProRes = choice
            }
            return .object(["format": .string(ObjekatPreferences.shared.consolidatedProRes.rawValue)])
        }

        register("consolidate.set_close_mode",
                 summary: "Sets what closing an edit session does to the OTHER instances of a consolidated "
                        + "object: `ask` (ask when there are others), `propagate` (everywhere) or `variant` "
                        + "(the opened instance becomes a new consolidated object). One undo point.",
                 params: [ParamSpec("id", "uuid", "Consolidated object (definition id, as consolidate.list gives it)."),
                          ParamSpec("mode", "string", "ask, propagate or variant.")],
                 undo: .bus) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("id")
            guard vm.consolidateDefinitions[id] != nil else {
                throw CommandError(code: .not_found, message: "unknown consolidated object: \(id.uuidString)")
            }
            let name = try p.string("mode")
            guard let mode = ConsolidateCloseMode(rawValue: name) else {
                throw CommandError(code: .bad_params, message: "mode: ask, propagate or variant (got '\(name)')")
            }
            vm.setConsolidateCloseMode(id, to: mode)
            return .object(["id": .string(id.uuidString), "close_mode": .string(mode.rawValue)])
        }

        register("consolidate.make",
                 summary: "Turns an object into a reusable consolidated object (asynchronous bake). Returns a job_id. "
                        + "A group or a lone clip is the CONTENT (its FX, window and children are baked into the wave); "
                        + "its fader, pan, mute, fades and sends stay on the placement, which becomes an instance.",
                 params: [ParamSpec("id", "uuid", "Group or clip to share."),
                          ParamSpec("also_link", "array<uuid>", required: false,
                                    "Other objects to replace with a linked instance."),
                          ParamSpec("mid_chain_sends", "string", required: false,
                                    "What to do with the sends the bake breaks: the object's own that do not follow "
                                  + "its fader (`input`, `chain`, or `end` without `follows_mix`), and, for a group, those of its children "
                                  + "towards an aux outside it (`lost`: they go with the child, whatever the choice). "
                                  + "`refuse` (default) fails with invalid_state and lists them, nothing changed; "
                                  + "`fold` puts the object's own back to post-fader; `remove` deletes them. Both "
                                  + "are one undo point of their own, taken before the bake."),
                          ParamSpec("allow_missing", "bool", required: false,
                                    "Bake even if a coded image effect has its extension missing: the picture is "
                                  + "written without it. Refused otherwise.")],
                 // The bake pushes its own undo when it commits (`finishConsolidate`).
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            _ = try CommandContext.shared.requireEngine()
            let id = try p.uuid("id")
            guard let object = vm.find(id: id) else {
                throw CommandError(code: .not_found, message: "unknown object: \(id.uuidString)")
            }
            guard !object.isConsolidateInstance else {
                throw CommandError(code: .invalid_state, message: "already an instance of a consolidated object")
            }
            if let why = vm.sessionRefusal(.consolidate, ids: [id]) { throw CommandError(code: .invalid_state, message: why) }
            // An empty clip or a sub-group under an instrument group is not consolidated (E6): refused before the job exists.
            if vm.refusesConsolidating(id) {
                throw CommandError(code: .invalid_state, message: "refused by an instrument group",
                                   details: .object(["reason": .string(vm.takeGroupInstrumentRefusal()?.rawValue ?? "")]))
            }
            guard vm.consolidateFolder != nil else {
                throw CommandError(code: .invalid_state,
                                   message: "save the project first (samples/consolidate/ is required)")
            }
            guard !vm.isBaking(id) else {
                throw CommandError(code: .invalid_state, message: "a render is already running on this object")
            }
            guard !vm.isBakingInAnotherTab(id) else {
                throw CommandError(code: .invalid_state,
                                   message: "another tab holds a version of this project where this object is being rendered")
            }
            let alsoLink = p.raw["also_link"] == nil ? [] : try p.uuids("also_link")
            // The sends that tap inside the chain (docs/plan_sends_rework.md, Q-U6): no alert is ever
            // possible from here, so the caller says what to do, and the safe default is to refuse.
            let policyName = try p.string("mid_chain_sends", or: SendBakePolicy.Choice.refuse.rawValue)
            guard let policy = SendBakePolicy.Choice(rawValue: policyName) else {
                throw CommandError(code: .bad_params,
                                   message: "mid_chain_sends: refuse, fold or remove (got '\(policyName)')")
            }
            let concerned = vm.midChainSends(of: [id] + alsoLink)
            if policy == .refuse, !concerned.isEmpty {
                throw CommandError(
                    code: .invalid_state,
                    message: "mid_chain_sends: \(concerned.count) send(s) would not survive the bake (`lost`: a group's child "
                           + "sending outside it); pass mid_chain_sends = fold or remove, or move them first",
                    details: .array(concerned.map { c in
                        .object(["object": .string(c.objectID.uuidString),
                                 "aux": .string(c.auxID.uuidString),
                                 "position": .string(c.position.name), "lost": .bool(c.isLost)])
                    }))
            }
            try Self.requireLanguages(vm, [object], p)
            let jobID = JobRegistry.shared.begin(command: "consolidate.make", work: vm.work)
            if object.isGroup {
                vm.consolidate(groupID: id, alsoLinkIDs: alsoLink, midChainSends: policy)
            } else {
                // A lone clip is its own content: no wrapper group. Its fader, fades and sends
                // become the instance's (the wave holds the clip's source, window and FX).
                vm.consolidateClip(clipID: id, alsoLinkIDs: alsoLink, midChainSends: policy)
            }
            CommandAdapters.followBake(jobID, in: vm) {
                .object(["definitions": .int(vm.consolidateDefinitions.count)])
            }
            return .object(["job_id": .string(jobID)])
        }

        register("consolidate.state",
                 summary: "Consolidated object editing in progress (the open stack), and the "
                        + "consolidated renders running with their progress (0…1).") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            // The consolidated renders running, each with the fraction its filling circle SHOWS
            // (@see RenderProgressStore) — the store the circles read, not a second reading of
            // the engine, so what a script asserts is what the eye would see. `progress` is null
            // until the engine's first answer for that render. A bake names the OBJECT wearing the
            // veil; an automatic re-bake names the DEFINITION, whose instances all fill in step.
            func progress(_ key: UUID) -> JSONValue {
                guard let f = vm.renderProgress.fraction(for: key) else { return .null }
                return .number(f)
            }
            let bakes: [JSONValue] = vm.bakingIDs.sorted { $0.uuidString < $1.uuidString }.map { id in
                .object(["kind": .string("bake"), "object": .string(id.uuidString),
                         "progress": progress(id)])
            }
            let rebakes: [JSONValue] = vm.recomputingConsolidateIDs.sorted { $0.uuidString < $1.uuidString }.map { defID in
                .object(["kind": .string("rebake"), "definition": .string(defID.uuidString),
                         "progress": progress(defID)])
            }
            return .object([
                "editing": .bool(vm.isEditingConsolidate),
                "definition": .stringOrNull(vm.editingConsolidateID?.uuidString),
                "placement": .stringOrNull(vm.editingPlacementID?.uuidString),
                // The CONTENT ROOT inside the open stage: the one child of the placement, and the
                // only thing a commit bakes (@see SoundObject.consolidateStage).
                "content_root_id": .stringOrNull(vm.editingContentRootID?.uuidString),
                // Whether that root is a mere frame (@see SoundObject.isNeutralContentRoot), read LIVE; null
                // when no session is open.
                "content_root_neutral": vm.editingContentRootID.flatMap { vm.find(id: $0) }
                    .map { JSONValue.bool($0.isNeutralContentRoot) } ?? .null,
                // The stack has more than one level when a consolidated object is opened INSIDE another.
                "depth": .int(vm.consolidateEditStack.count),
                // What the violet traits join the open instance to (empty while it closes in `variant`).
                "linked_with": .array((vm.editingPlacementID.flatMap { vm.find(id: $0) }
                    .map { vm.consolidateLinkMembers(of: $0).map { .string($0.uuidString) } }) ?? []),
                "close_mode": .stringOrNull(vm.editingConsolidateID.flatMap { vm.consolidateDefinitions[$0]?.closeMode.rawValue }),
                // Placements (the open one included) + nested definitions using the open content.
                "instance_count": .int(vm.editingConsolidateID.map { vm.consolidateUserCount($0) } ?? 0),
                "variant_available": .bool(vm.editingConsolidateID.map { vm.consolidateHasOtherInstances($0) } ?? false),
                "renders": .array(bakes + rebakes),
            ])
        }

        register("consolidate.edit_begin",
                 summary: "Opens an instance for editing: the instance becomes a STAGE (a group holding its "
                        + "own FX, mix, window and sends) with ONE child, the content root, and the other "
                        + "instances become its live mirror (see consolidate.state content_root_id).",
                 params: [ParamSpec("placement", "uuid", "Instance to open."),
                          ParamSpec("missing_plugins", "bool", required: false,
                                    "Required (true) when plugins of the content are not on this machine: closing "
                                  + "the edit renders the sound without them.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let placementID = try p.uuid("placement")
            guard let placement = vm.find(id: placementID), placement.isConsolidateInstance else {
                throw CommandError(code: .not_found,
                                   message: "unknown instance: \(placementID.uuidString)")
            }
            vm.openConsolidate(viaPlacementID: placementID)
            guard vm.editingPlacementID == placementID else {
                throw CommandError(code: .invalid_state,
                                   message: "opening refused (sidecar unreadable, or a render is running)")
            }
            return .object(["placement": .string(placementID.uuidString),
                            "definition": .stringOrNull(vm.editingConsolidateID?.uuidString),
                            "depth": .int(vm.consolidateEditStack.count)])
        }

        register("consolidate.edit_commit",
                 summary: "Commits the edit in progress (asynchronous). Returns a job_id. By default re-bakes the "
                        + "definition and propagates it to every instance. `mode` decides for THIS commit what "
                        + "happens to the other instances: `propagate` (everywhere) or `variant` (the opened "
                        + "instance leaves for a NEW consolidated object: new definition, revision 1, the others "
                        + "untouched). Without `mode` the object's setting applies (consolidate.set_close_mode); "
                        + "setting `ask` with other instances using the content answers invalid_state "
                        + "\"mode required\" and the session stays open (a command never opens a box). "
                        + "Nothing changed in the content = nothing forked, nothing re-baked, and no mode needed. "
                        + "A `variant` (asked or set) with NO other instance applies everywhere instead, with no "
                        + "error: the answer says `forked` (false then, and when nothing changed). "
                        + "`remember` (needs `mode`) also stores that mode as the object's own setting, like the "
                        + "\"Remember\" box of the Ask dialogue: written by the closing itself, so ONE undo gives "
                        + "back the content and the setting; nothing is written when nothing changed or the "
                        + "render fails. The answer says `remembered`.",
                 params: [ParamSpec("mode", "string", required: false, "propagate or variant."),
                          ParamSpec("remember", "bool", required: false,
                                    "Also store `mode` as the object's setting (default false)."),
                          ParamSpec("force", "bool", required: false,
                                    "Re-bake even if nothing seems changed — the green ✓ (default false)."),
                          ParamSpec("allow_missing", "bool", required: false, "As `consolidate.make`.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let force = try p.bool("force", or: false)
            guard vm.isEditingConsolidate, let defID = vm.editingConsolidateID else {
                throw CommandError(code: .invalid_state, message: "no edit in progress")
            }
            if let placement = vm.editingPlacementID, vm.isBakingInAnotherTab(placement) {
                throw CommandError(code: .invalid_state,
                                   message: "another tab holds a version of this project where this object is being rendered")
            }
            var mode: ConsolidateCloseMode? = nil
            let remember = try p.bool("remember", or: false)
            if remember, p.raw["mode"] == nil {
                throw CommandError(code: .bad_params, message: "remember needs a mode (propagate or variant)")
            }
            if p.raw["mode"] != nil {
                let name = try p.string("mode")
                guard name == "propagate" || name == "variant", let m = ConsolidateCloseMode(rawValue: name) else {
                    throw CommandError(code: .bad_params, message: "mode: propagate or variant (got '\(name)')")
                }
                mode = m
            } else if vm.consolidateDefinitions[defID]?.closeMode == .ask,
                      (force || vm.consolidateContentModifiedSinceOpening),
                      vm.consolidateUserCount(defID, excluding: vm.editingPlacementID) > 0 {
                throw CommandError(code: .invalid_state,
                                   message: "mode required: this consolidated object is set to ask and other "
                                          + "instances use it (pass mode = propagate or variant)")
            }
            // Decided BEFORE the closing tears the session down: does this commit leave for a new object?
            let forked = (force || vm.consolidateContentModifiedSinceOpening)
                && vm.effectiveCloseMode(requested: mode, defID: defID,
                                         placementID: vm.editingPlacementID) == .variant
            if force || vm.consolidateContentModifiedSinceOpening, let content = vm.editingContentRootID.flatMap({ vm.find(id: $0) }) {
                try Self.requireLanguages(vm, [content], p)
            }
            let jobID = JobRegistry.shared.begin(command: "consolidate.edit_commit", work: vm.work)
            // Decided now as well: only a closing that changes something writes the setting.
            let remembered = remember && (force || vm.consolidateContentModifiedSinceOpening)
            vm.closeConsolidate(mode: mode, remember: remember, force: force)
            CommandAdapters.followBake(jobID, in: vm) {
                .object(["editing": .bool(vm.isEditingConsolidate), "forked": .bool(forked),
                         "remembered": .bool(remembered)])
            }
            return .object(["job_id": .string(jobID), "forked": .bool(forked),
                            "remembered": .bool(remembered)])
        }

        register("consolidate.edit_cancel",
                 summary: "Abandons the edit in progress and puts the instance back as it was. Refused "
                        + "(invalid_state) when the content was changed, unless 'discard' is true.",
                 params: [ParamSpec("discard", "bool", required: false,
                                    "true = the changes made to the content are thrown away.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard vm.isEditingConsolidate else {
                throw CommandError(code: .invalid_state, message: "no edit in progress")
            }
            guard try p.bool("discard", or: false) || !vm.consolidateContentModifiedSinceOpening else {
                throw CommandError(code: .invalid_state,
                                   message: "the content was changed — pass discard: true to abandon the changes, "
                                          + "or call consolidate.edit_commit")
            }
            vm.cancelConsolidateEdit()
            return .object(["editing": .bool(vm.isEditingConsolidate),
                            "depth": .int(vm.consolidateEditStack.count)])
        }

        register("consolidate.unmake",
                 summary: "Detaches an instance: it becomes an ordinary object again, with its "
                        + "content restored, and stops following the definition.",
                 params: [ParamSpec("placement", "uuid", "Instance to detach."),
                          ParamSpec("normal_speed", "bool", required: false,
                                    "Required (true) for an instance whose speed was changed: its content comes "
                                  + "back at normal speed, hence at another pitch."),
                          ParamSpec("missing_plugins", "bool", required: false,
                                    "Required (true) when plugins of the content are not on this machine: closing "
                                  + "the edit renders the sound without them.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let placementID = try p.uuid("placement")
            guard let placement = vm.find(id: placementID), placement.isConsolidateInstance else {
                throw CommandError(code: .not_found,
                                   message: "unknown instance: \(placementID.uuidString)")
            }
            if let why = vm.sessionRefusal(.deconsolidate, ids: [placementID]) { throw CommandError(code: .invalid_state, message: why) }
            let accepted = try p.bool("normal_speed", or: false)
            guard accepted || !vm.detachingChangesPitch(placement) else {
                throw CommandError(code: .invalid_state,
                                   message: "the instance's speed was changed: its content would come back at normal "
                                          + "speed — pass normal_speed: true to accept it")
            }
            vm.deconsolidate(placementID: placementID, acceptingNormalSpeed: accepted)
            return .object(["placement": .string(placementID.uuidString),
                            "still_linked": .bool(vm.find(id: placementID)?.isConsolidateInstance ?? false)])
        }

        // MARK: - Hidden aliases (@see plan_consolidate.md, décision Q1)
        //
        // The family was `definition.*` before this rename; every script written against it keeps
        // working, transparently, through `execute`. Absent from bare `help`'s listing — a script
        // discovering the API fresh should only ever be offered the new names.
        registerAlias("definition.list", for: "consolidate.list")
        registerAlias("definition.make", for: "consolidate.make")
        registerAlias("definition.state", for: "consolidate.state")
        registerAlias("definition.edit_begin", for: "consolidate.edit_begin")
        registerAlias("definition.edit_commit", for: "consolidate.edit_commit")
        registerAlias("definition.edit_cancel", for: "consolidate.edit_cancel")
        registerAlias("definition.detach", for: "consolidate.unmake")
    }
}
