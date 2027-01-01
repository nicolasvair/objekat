import Foundation

/// Cross-project paste (tabs INC 2 — @see `project_multi_project_tabs_plan`, memory).
///
/// `CrossProjectImport.plan(_:target:)` is a PURE function: it reads only its two arguments,
/// touches no engine, and mutates nothing that could be "the target" — it hands back a plan the
/// caller applies through the EXISTING `add`/`addChild`/`resyncAllSends`/`resolveOverlaps`
/// primitives (@see `EditViewModel+CrossProjectPaste.swift`). It exists because the intra-project
/// clipboard (`EditViewModel+Clipboard.swift`) is unsafe to reuse as-is across two DIFFERENT
/// projects: a Save-As-derived project version can share object/plugin UUIDs with its sibling
/// (the "V1/V2" case), and `copiedPlugins`/`copiedInstruments` (`EditViewModel+Plugins.swift`)
/// read the LIVE engine by a clipboard object's UUID and `update(id:)` the CURRENT view-model —
/// both of which, aimed at a clipboard object whose UUID happens to already exist in the TARGET
/// project, would silently read or corrupt the wrong object. This file never does either: every
/// plugin clone is "cold", built only from `ObjectPlugin.stateXML` already frozen into the
/// clipboard by `withCapturedPluginStates` at COPY time, in the SOURCE tab while its own engine
/// was still live.
///
/// Rules this function encodes (the full list is the INC2 spec, memory `project_multi_project_tabs_plan`):
/// - every object, plugin/instrument and MIDI note gets a FRESH id;
/// - an FX link's instances are recreated under a NEW bin (never attached to a bin of the target
///   side); a plain plugin carries no link of its own (the single-instance link no longer exists);
/// - `stemID` is always forced to `nil` (INC2 rule: everything pasted lands on the Main);
/// - a send whose aux exists inside the batch is remapped; a send to an aux NOT in the batch is
///   DROPPED, automation curve (and `automationTouchOrder` entry) included, rather than left
///   dangling on an aux id that means nothing in the target;
/// - a consolidated object ALWAYS becomes a brand new `ConsolidateDefinition` (fresh id, its
///   `dependsOn` remapped recursively) — never shares a definition with anything already in the
///   target, even if the ids happened to collide;
/// - the file(s) a consolidated definition or a plain clip point at are NEVER copied — they stay
///   at the clipboard's `originFolder`, which is why `CrossProjectPastePlan` also hands back a
///   `consolidateOriginFolders` map for the caller to fold into its own resolver
///   (`ConsolidateFolders.resolve(..., extraDirs:)`);
/// - MIDI note musical times (`startBeat`/`lengthBeats`) are copied AS-IS — no tempo conversion,
///   by design (INC2 rule: keep musical measures/beats, not wall-clock time).
enum CrossProjectImport {

    /// The frozen, self-contained record of what the user copied — hoisted, at copy time, out of
    /// the normal `EditViewModel.clipboard`/`consolidateDefinitions` into something that can
    /// survive the origin tab going away or changing under it.
    struct Clipboard {
        var clips: [SoundObject]
        var comments: [TimelineComment]
        /// Every `ConsolidateDefinition` any clip (or nested child) in `clips` points to,
        /// keyed by its ORIGINAL id — a superset is harmless, `plan()` only ever looks up what a
        /// clip actually references.
        var consolidateDefinitions: [UUID: ConsolidateDefinition]
        /// Every FX link (bin of shared plugins) a clip's chain refers to, keyed by its ORIGINAL id.
        /// A pasted block gets a NEW bin cloned from it — never the source project's own id, which
        /// would bind the paste to a bin the target does not know (or, worse, knows by chance).
        var fxLinks: [UUID: FXLink] = [:]
        /// The source project's own folder — where its media and consolidated waves live, and
        /// where they are read from AFTER the paste too (media is never copied).
        var originFolder: URL
        /// Where the copy was taken from, in the source's own timeline frame.
        var originTime: Double
        var originLane: Int
        /// Set when the clipboard is a ZONE's fragments (a time-selection copy): the zone's length
        /// and its lanes in the source's own frame. The paste then re-creates the selection, as the
        /// same-tab `paste()` does. nil = an ordinary object copy (no selection afterwards).
        var selectionDuration: Double? = nil
        var lanes: Set<Int>? = nil
    }

    /// What the destination side of the paste decided, in ITS OWN timeline frame — mirrors the
    /// positioning `EditViewModel.paste()` already computes from `timeSelection`/`cursorPosition`/
    /// `caretLane` for the intra-project case.
    struct PasteTarget {
        var pasteTime: Double
        var pasteLane: Int
    }

    /// Everything the caller needs to actually place the batch — ids all fresh, positions already
    /// shifted into the target's frame, nothing left for the caller to invent.
    struct Plan {
        var clips: [SoundObject]
        var comments: [TimelineComment]
        var newConsolidateDefinitions: [ConsolidateDefinition]
        var consolidateOriginFolders: [UUID: URL]
        /// The bins the pasted blocks belong to, ALL new (one per source bin of the batch): to be
        /// registered in the target BEFORE the objects that refer to them are added.
        var newFXLinks: [FXLink] = []
        /// The sends taken off because their aux is not part of the copy (told to the user, M-PRJ-18).
        var droppedSends = 0
    }

    static func plan(_ clipboard: Clipboard, target: PasteTarget) -> Plan {
        // Every object id in the batch, at EVERY level (a send inside a nested group may target
        // an aux that is a SIBLING at the top level, or vice versa) — pre-registered so remapping
        // does not depend on visit order.
        var objectIDMap: [UUID: UUID] = [:]
        func registerIDs(_ o: SoundObject) {
            objectIDMap[o.id] = UUID()
            if case .group(let children, _) = o.kind {
                for c in children { registerIDs(c) }
            }
        }
        for o in clipboard.clips { registerIDs(o) }

        // Source bin id -> its new copy, and the definition plugins' old id -> new id (the members'
        // `linkGroupID` names a DEFINITION plugin, so it follows the second table).
        var fxLinkMap: [UUID: UUID] = [:]
        var fxDefMap: [UUID: UUID] = [:]
        var newFXLinks: [FXLink] = []
        var consolidateMap: [UUID: UUID] = [:]
        var newDefs: [ConsolidateDefinition] = []
        var originFolders: [UUID: URL] = [:]

        func freshConsolidateID(_ old: UUID) -> UUID {
            if let mapped = consolidateMap[old] { return mapped }
            let new = UUID()
            consolidateMap[old] = new
            originFolders[new] = clipboard.originFolder
            if let def = clipboard.consolidateDefinitions[old] {
                var newDef = def
                newDef.id = new
                newDef.dependsOn = def.dependsOn.map { dep in
                    var d = dep
                    d.consolidateID = freshConsolidateID(dep.consolidateID)
                    return d
                }
                newDefs.append(newDef)
            }
            return new
        }

        /// Clones a plugin list with fresh ids, "cold" — built only from what is already frozen
        /// in the clipboard (`stateXML`), never the live engine and never `update(id:)` on
        /// anything (@see the file's own header comment for why). Recursive: a rack carrier
        /// clones its voices with new ids too, and every LEAF's old→new id lands in the same
        /// `pluginIDMap`, rack-nested or not, since a `ParamRef.plugin` automation ref can name
        /// any leaf. A leaf carries no link of its own (the bins' instances are rebuilt by `cloneBlock`).
        /// A sidechain key follows its source into the batch when the source was pasted too; a key
        /// naming anything else (another project's object, a stem — everything lands on Main) is
        /// dropped: it would name nothing of this project. @see SidechainSource
        func remapSidechain(_ sc: SidechainSource?) -> SidechainSource? {
            guard let sc, let mapped = objectIDMap[sc.sourceID] else { return nil }
            return SidechainSource(sourceID: mapped)
        }

        func clonePlugins(_ plugins: [ObjectPlugin]) -> ([ObjectPlugin], [UUID: UUID]) {
            var pluginIDMap: [UUID: UUID] = [:]
            func cloneLeaf(_ p: ObjectPlugin) -> ObjectPlugin {
                let newID = UUID()
                pluginIDMap[p.id] = newID
                return ObjectPlugin(id: newID, name: p.name, manufacturer: p.manufacturer,
                                    identifier: p.identifier, formatName: p.formatName,
                                    isEnabled: p.isEnabled, stateXML: p.stateXML,
                                    colorIndex: p.colorIndex,
                                    sidechain: remapSidechain(p.sidechain),
                                    monoFold: p.monoFold).withTrims(of: p)
            }
            /// A bin's block: the bin is recreated as a NEW one (once per source bin of the batch, so
            /// two pasted objects sharing a bin still share it), the instances get fresh ids and
            /// name the NEW definition. A bin the clipboard does not carry cannot be recreated:
            /// its instances then land inline, as plain independent plugins.
            func cloneBlock(_ p: ObjectPlugin, _ fb: FXLinkBlock) -> [ObjectPlugin] {
                guard let old = clipboard.fxLinks[fb.linkID] else {
                    return ObjectPlugin.mappingAllEntries(fb.plugins) { inst in
                        // A parallel block of the bin (format 50) stays one, under an id of its own (its
                        // branches are already cloned).
                        if inst.isRack {
                            var q = inst
                            q.id = UUID()
                            q.linkGroupID = nil
                            q.detachedLinkGroupID = nil
                            pluginIDMap[inst.id] = q.id
                            return q
                        }
                        // A channel choice inside the bin stays a choice, under an id of its own.
                        if inst.isChannelPick {
                            var pick = inst.copiedChannelPick()
                            pick.linkGroupID = nil
                            pick.detachedLinkGroupID = nil
                            pluginIDMap[inst.id] = pick.id
                            return pick
                        }
                        let newID = UUID()
                        pluginIDMap[inst.id] = newID
                        return ObjectPlugin(id: newID, name: inst.name, manufacturer: inst.manufacturer,
                                            identifier: inst.identifier, formatName: inst.formatName,
                                            isEnabled: inst.isEnabled, stateXML: inst.stateXML,
                                            colorIndex: inst.colorIndex,
                                            sidechain: remapSidechain(inst.sidechain),
                                            monoFold: inst.monoFold).withTrims(of: inst)
                    }
                }
                let newLinkID: UUID
                if let mapped = fxLinkMap[fb.linkID] {
                    newLinkID = mapped
                } else {
                    // At any depth: the parallel blocks of the definition and their branches (format 50).
                    let defs = ObjectPlugin.mappingAllEntries(old.plugins) { d in
                        let nd = UUID()
                        fxDefMap[d.id] = nd
                        var c = d
                        c.id = nd
                        c.sidechain = remapSidechain(d.sidechain)
                        return c
                    }
                    var nl = FXLink(name: old.name, colorIndex: old.colorIndex, plugins: defs,
                                    isEnabled: old.isEnabled)
                    // The naming rule travels (plan_synoptic_rework B.0.6): a name typed by hand stays the
                    // user's; a bin following an object of the batch follows its copy, one following an
                    // object left behind in the other project follows nobody.
                    nl.userNamed = old.userNamed
                    nl.nameSourceID = old.nameSourceID.flatMap { objectIDMap[$0] }
                    newFXLinks.append(nl)
                    fxLinkMap[fb.linkID] = nl.id
                    newLinkID = nl.id
                }
                var block = fb
                block.linkID = newLinkID
                block.plugins = ObjectPlugin.mappingAllEntries(fb.plugins) { inst in
                    let newID = UUID()
                    pluginIDMap[inst.id] = newID
                    var q = inst
                    q.id = newID
                    q.linkGroupID = inst.linkGroupID.flatMap { fxDefMap[$0] }
                    q.detachedLinkGroupID = inst.detachedLinkGroupID.flatMap { fxDefMap[$0] }
                    q.sidechain = remapSidechain(inst.sidechain)
                    return q
                }
                let newBlockID = UUID()
                pluginIDMap[p.id] = newBlockID
                var np = p
                np.id = newBlockID
                np.fxBlock = block
                return [np]
            }
            func cloneSeries(_ series: [ObjectPlugin]) -> [ObjectPlugin] {
                series.flatMap { p -> [ObjectPlugin] in
                    // A marker follows its send: remapped onto the pasted aux, or dropped with the send
                    // when the aux is not in the lot (@see the `sends` remap below).
                    if let m = p.sendMarker {
                        guard let newAux = objectIDMap[m.auxID] else { return [] }
                        return [ObjectPlugin.makeSendMarker(for: newAux)]
                    }
                    // A channel choice on a cable travels with the chain it stands in, under an id of its own.
                    if p.isChannelPick { return [p.copiedChannelPick()] }
                    if let fb = p.fxBlock { return cloneBlock(p, fb) }
                    if let rack = p.rack {
                        let newID = UUID()
                        pluginIDMap[p.id] = newID
                        return [ObjectPlugin(id: newID, name: p.name, manufacturer: p.manufacturer,
                                             identifier: p.identifier, formatName: p.formatName,
                                             isEnabled: p.isEnabled,
                                             rack: PluginRack(voices: rack.voices.map(cloneSeries),
                                                              wetDb: rack.wetDb,
                                                              voiceMutes: rack.voiceMutes,
                                                              instrumentSlots: rack.instrumentSlots),
                                             colorIndex: p.colorIndex,
                                             monoFold: p.monoFold).withTrims(of: p)]
                    }
                    return [cloneLeaf(p)]
                }
            }
            let cloned = cloneSeries(plugins)
            return (cloned, pluginIDMap)
        }

        func cloneNotes(_ notes: [MidiNote]) -> [MidiNote] {
            notes.map { n in
                var m = n
                m.id = UUID()
                return m
            }
        }

        /// Remaps a `ParamRef` onto the cloned batch, or drops it (`nil`) when it points outside
        /// the batch: a `.plugin` ref whose plugin was not cloned alongside it, or a `.send` ref
        /// whose aux is not part of the pasted batch. Every other case (`.volume`, `.pan`, and the
        /// decodable-only `.chainInGain` / `.chainOutGain`) needs no remap at all.
        func remapParamRef(_ ref: ParamRef, pluginIDMap: [UUID: UUID]) -> ParamRef? {
            switch ref {
            case .plugin(let pluginKey, let paramID):
                guard let newKey = pluginIDMap[pluginKey] else { return nil }
                return .plugin(pluginKey: newKey, paramID: paramID)
            case .send(let auxID):
                guard let newAux = objectIDMap[auxID] else { return nil }
                return .send(auxID: newAux)
            default:
                return ref
            }
        }

        // Where the batch lands: every start in it moves by `dt`, the rows of the TOP-LEVEL entries
        // by `laneDelta`. (Declared before `cloneObject`, which carries `dt` down the tree.)
        let dt = target.pasteTime - clipboard.originTime
        let laneDelta = target.pasteLane - clipboard.originLane
        var droppedSends = 0

        func cloneObject(_ o: SoundObject) -> SoundObject {
            var no = o
            no.id = objectIDMap[o.id] ?? UUID()
            no.stemID = nil

            // A group's own comments are in ABSOLUTE time like its children: they travel by the
            // same `dt`, under fresh ids (a selection names a comment by id).
            no.comments = o.copiedComments(shiftedBy: dt)
            no.ownTempo = o.ownTempo?.shifted(by: dt)      // M-TMP-15

            let (newPlugins, trunkIDMap) = clonePlugins(o.plugins)
            var pluginIDMap = trunkIDMap
            no.plugins = newPlugins

            // An ARA source (Melodyne): a brand-new plugin id (never shared, never linked), the archive
            // as the clipboard froze it at copy time. Nothing is read from the target's engine — the
            // archive is the whole content of the source (docs/ara_melodyne_plan.md, step 8).
            no.araSource = o.araSource?.copiedForNewObject()

            // A recording zone's input is the ORIGIN card's channel number: the target project has its
            // own inputs (and its own names), so the pasted group arrives unassigned.
            no.recordInput = nil
            no.recordMidiInput = nil      // the same for a MIDI zone: its input is the origin machine's device
            no.recordTakeMode = nil
            no.midiSequence = nil         // the sequence lives in the ORIGIN project: the clip keeps the notes it holds

            // The instrument slot (index 0 of a MIDI clip) is never linked and never a rack —
            // a fresh id, cold, is enough (mirrors `copiedInstruments`'s shape with no engine read).
            no.instruments = o.instruments.map { inst in
                ObjectPlugin(id: UUID(), name: inst.name, manufacturer: inst.manufacturer,
                            identifier: inst.identifier, formatName: inst.formatName,
                            isEnabled: inst.isEnabled, stateXML: inst.stateXML,
                            colorIndex: inst.colorIndex,
                            sidechain: remapSidechain(inst.sidechain),
                            monoFold: inst.monoFold).withTrims(of: inst)
            }

            // A send follows its aux into the batch or is dropped — WITH its plugins (INC 3): the third
            // root is cloned cold like the chain (fresh ids) but INDEPENDENT — a send's plugin is never linked — and its
            // old → new ids join the table, so that the curves aimed at a send plugin follow. A send
            // that is dropped leaves its plugins out of the table: their curves are dropped below.
            no.sends = o.sends.compactMap { send -> AuxSend? in
                guard let newAux = objectIDMap[send.auxID] else { droppedSends += 1; return nil }
                var s = send
                s.auxID = newAux
                if !send.plugins.isEmpty {
                    let (cloned, sendIDMap) = clonePlugins(SendChain.sanitised(send.plugins))
                    s.plugins = SendChain.sanitised(cloned)   // unlinked, whatever clonePlugins remapped
                    pluginIDMap.merge(sendIDMap) { a, _ in a }
                }
                return s
            }

            no.automation = o.automation.compactMap { lane -> AutomationLane? in
                guard let newRef = remapParamRef(lane.param, pluginIDMap: pluginIDMap) else { return nil }
                var l = lane
                l.param = newRef
                return l
            }
            no.automationTouchOrder = o.automationTouchOrder.compactMap {
                remapParamRef($0, pluginIDMap: pluginIDMap)
            }

            if let cid = o.consolidateID {
                no.consolidateID = freshConsolidateID(cid)
            }

            switch o.kind {
            case .group(let children, let isExpanded):
                // A child's start is ABSOLUTE (the group's frame is the timeline's: `makeCopy`
                // moves every child by the group's own `dt`), so it travels by `dt` like its group
                // — each level shifts the descendants it holds, the caller shifts the top level.
                // Rows are the group's own base rows: they stay.
                no.kind = .group(children: children.map { child in
                    var c = cloneObject(child)
                    c.startTime += dt
                    return c
                }, isExpanded: isExpanded)
            case .midiClip(let notes, let lengthBeats):
                no.kind = .midiClip(notes: cloneNotes(notes), lengthBeats: lengthBeats)
            default:
                break
            }
            // One pick per cable, none on an instrument or a send's chain (pure: the file is not read
            // here, the clipboard's chains were consistent where they were copied).
            return no.sanitisingChannelPicks()
        }

        // The top-level entries are the only ones whose ROW moves (`copySelected()` stored their
        // display row; a nested child keeps its base row inside its group), and the only ones
        // shifted here — their descendants' starts were shifted by `cloneObject` above, once each.
        let placedClips: [SoundObject] = clipboard.clips.map { src in
            var clone = cloneObject(src)
            clone.startTime += dt
            clone.lane += laneDelta
            return clone
        }

        // The FREE comments of the clipboard (the timeline's own, and those of a group that was not
        // copied itself) carry an absolute start and a DISPLAY row, like `clips`: they move by the
        // same `dt` and `laneDelta` and are re-identified. The caller routes each into the frame it
        // lands in (`pastePlacement`), exactly as for an object. (The comments of a copied group are
        // in the group: @see cloneObject.)
        let placedComments: [TimelineComment] = clipboard.comments.map { c in
            var copy = c
            copy.id = UUID()
            copy.parentID = nil
            copy.startTime += dt
            copy.lane = max(0, copy.lane + laneDelta)
            return copy
        }

        return Plan(clips: placedClips,
                    comments: placedComments,
                    newConsolidateDefinitions: newDefs,
                    consolidateOriginFolders: originFolders,
                    newFXLinks: newFXLinks,
                    droppedSends: droppedSends)
    }
}
