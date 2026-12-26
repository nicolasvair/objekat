import Foundation

// MARK: - FX links — the mutations
//
// Reading (registry, members, output) is in `EditViewModel+FXLink.swift`; the model and its rules
// are at the head of `FXLink.swift`. Everything that CHANGES a bin lives here, and follows one
// shape:
//
//   1. the DEFINITION (`fxLinks`) is edited — order, membership, on/off, output section;
//   2. `reconcileFXLinkMembers` rebuilds every ATTACHED member's block from it, reusing the
//      instances that already answer to a definition plugin (same id ⇒ a live AudioUnit, an open
//      editor and the automation aimed at it all survive), then recompiles the members' chains —
//      or, when only a flag or a level moved, pushes it hot with no recompile;
//   3. the mirror (`linkGroupID == definition id`) is re-armed on the engine side.
//
// A public entry point pushes ONE undo point for the gesture (`undo: false` for a caller that has
// its own — the automatic creation runs inside a cut, a paste, a duplicate). The registry and the
// chains restore together (@see EditSnapshot.fxLinks), which is why an undo needs nothing here.

extension EditViewModel {

    // MARK: Tree helpers

    /// `f` applied to the block `blockID`, wherever it sits (a block may be in a parallel branch).
    static func updatingBlock(_ blockID: UUID, in plugins: [ObjectPlugin],
                              _ f: (inout ObjectPlugin) -> Void) -> [ObjectPlugin] {
        plugins.map { p in
            if p.id == blockID, p.fxBlock != nil {
                var q = p
                f(&q)
                return q
            }
            if p.rack != nil { return p.mappingChildSeries { updatingBlock(blockID, in: $0, f) } }
            return p
        }
    }

    /// The block `blockID` of a chain, if there is one.
    static func findBlock(_ blockID: UUID, in plugins: [ObjectPlugin]) -> ObjectPlugin? {
        fxBlocks(in: plugins).first { $0.id == blockID }
    }

    /// A block replaced by other entries (the instances, inline), or removed when `with` is empty.
    static func replacingBlock(_ blockID: UUID, in plugins: [ObjectPlugin],
                               with replacement: [ObjectPlugin]) -> [ObjectPlugin] {
        plugins.flatMap { p -> [ObjectPlugin] in
            if p.id == blockID, p.fxBlock != nil { return replacement }
            if p.rack != nil { return [p.mappingChildSeries { replacingBlock(blockID, in: $0, with: replacement) }] }
            return [p]
        }
    }

    /// Any entry (a plain plugin, a parallel block, a pick) removed wherever it sits, what it holds with it.
    static func removingEntries(_ ids: Set<UUID>, from plugins: [ObjectPlugin]) -> [ObjectPlugin] {
        plugins.compactMap { p in
            if ids.contains(p.id) { return nil }
            return p.isContainer ? p.mappingChildSeries { removingEntries(ids, from: $0) } : p
        }
    }

    /// Any entry (a plain plugin or a parallel block) replaced by `replacement`, wherever it sits.
    static func replacingEntry(_ id: UUID, with replacement: ObjectPlugin,
                               in plugins: [ObjectPlugin]) -> [ObjectPlugin] {
        plugins.map { p in
            if p.id == id { return replacement }
            return p.isContainer ? p.mappingChildSeries { replacingEntry(id, with: replacement, in: $0) } : p
        }
    }

    /// `f` applied to the entry `id` (a plugin or a parallel block), wherever it sits.
    static func updatingEntry(_ id: UUID, in plugins: [ObjectPlugin],
                              _ f: (inout ObjectPlugin) -> Void) -> [ObjectPlugin] {
        plugins.map { p in
            if p.id == id { var q = p; f(&q); return q }
            return p.isContainer ? p.mappingChildSeries { updatingEntry(id, in: $0, f) } : p
        }
    }

    /// True when the series `location` lies INSIDE a bin's block: the block's own series, or a branch of a
    /// parallel block that sits (at any depth) in one (format 50).
    static func isInsideFXBlock(_ location: SeriesLocation, in plugins: [ObjectPlugin]) -> Bool {
        switch location {
        case .root:                  return false
        case .block:                 return true
        case .voice(let rackID, _):  return enclosingFXBlock(of: rackID, in: plugins) != nil
        }
    }

    /// The entries a bin can be made of: plain plugins (anything that is not a container) and, since
    /// format 50, PARALLEL BLOCKS whose branches hold nothing but such entries (plain plugins, or parallel
    /// blocks of the same) — so a chain that branches goes into its bin WHOLE, branches included. A bin's
    /// block, a send's marker or a cable pick anywhere inside a parallel block keeps it out.
    static func isFXLinkEligible(_ p: ObjectPlugin) -> Bool {
        // A parallel block goes in WHOLE: its branches hold plugins, parallel blocks and the channel choices
        // of their cables (a choice in a branch is the bin's, every member's) — never a send's marker nor a bin.
        if let rack = p.rack {
            return rack.voices.allSatisfy { $0.allSatisfy { $0.isChannelPick || isFXLinkEligible($0) } }
        }
        return !p.isContainer
    }

    /// The runs of consecutive eligible entries of the ROOT series, each a list of ids in chain
    /// order. What an automatic creation turns into bins: a bin's block, a send's marker or a cable pick
    /// breaks a run, so that no plugin ever changes its place in the signal path.
    static func fxLinkEligibleRuns(in plugins: [ObjectPlugin]) -> [[UUID]] {
        var runs: [[UUID]] = []
        var current: [UUID] = []
        for p in plugins {
            if isFXLinkEligible(p) { current.append(p.id) }
            else if !current.isEmpty { runs.append(current); current = [] }
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    // MARK: State helpers

    /// A plugin's state as it REALLY is: read off the live instance when there is one.
    func fxLiveState(of p: ObjectPlugin) -> String? {
        let live = engine?.getPluginStateXML(p.id.uuidString)
        return (live?.isEmpty == false) ? live : p.stateXML
    }

    /// The state of a definition plugin as the bin sounds: the live state of the member that carried
    /// the bin's LAST REAL EDIT (`OBJEngineCore.linkGroupAuthority:` — a hand on it, which the
    /// mirror and the resting-state sync then laid on the others), or, if nothing has been edited
    /// since the bin was armed, the state the definition already holds. Never "the first member
    /// that answers": members can disagree (one reset to its factory settings by a late
    /// notification, two members saved apart by an older build), and the first one in chain order
    /// is no reason to believe it. A definition with no state at all (a legacy file) falls back on
    /// the first member that has one. `flushLinkedStateSync` first, so a change made a moment ago
    /// has reached the others and named its member.
    private func fxDefinitionLiveState(_ d: ObjectPlugin,
                                       members: [(hostID: UUID, block: ObjectPlugin)]) -> String? {
        engine?.flushLinkedStateSync()
        let instances = members.flatMap { m in
            ObjectPlugin.allEntries(m.block.fxBlock?.plugins ?? []).filter { $0.linkGroupID == d.id }
        }
        if let auth = engine?.linkGroupAuthority(d.id.uuidString),
           let inst = instances.first(where: { $0.id.uuidString == auth }),
           let s = fxLiveState(of: inst), !s.isEmpty {
            return s
        }
        if let s = d.stateXML, !s.isEmpty { return s }
        for inst in instances {
            if let s = fxLiveState(of: inst), !s.isEmpty { return s }
        }
        return d.stateXML
    }

    /// Writes the state of every definition plugin as the bin sounds into the registry
    /// (@see `fxDefinitionLiveState`). Called before a member leaves the bin, so a later attach is
    /// born from what the bin sounded like and not from the state it was created with.
    func refreshFXDefinitionStates(_ linkID: UUID) {
        guard let i = fxLinkIndex(linkID) else { return }
        let members = fxLinkAttachedMembers(linkID)
        guard !members.isEmpty else { return }
        // Every leaf, at any depth (the branches of a parallel block of the bin included).
        var byDef: [UUID: String] = [:]
        for d in fxLinks[i].definitionLeaves {
            if let s = fxDefinitionLiveState(d, members: members), !s.isEmpty { byDef[d.id] = s }
        }
        fxLinks[i].plugins = Self.settingDefinitionStates(byDef, in: fxLinks[i].plugins)
    }

    /// The bin takes the settings of ONE host's instances, whatever any other member holds — when
    /// that host is all there is of the bin (@see `reattachFXBlock`).
    private func adoptFXDefinitionStates(_ linkID: UUID, fromHost hostID: UUID, blockID: UUID) {
        guard let i = fxLinkIndex(linkID), let chain = chainPlugins(hostID),
              let block = Self.findBlock(blockID, in: chain) else { return }
        var byDef: [UUID: String] = [:]
        for inst in Self.flattenLeaves(block.fxBlock?.plugins ?? []) {
            guard let g = inst.linkGroupID, let s = fxLiveState(of: inst), !s.isEmpty else { continue }
            byDef[g] = s
        }
        fxLinks[i].plugins = Self.settingDefinitionStates(byDef, in: fxLinks[i].plugins)
    }

    /// A definition with the states `byDef` written on its entries, at any depth.
    static func settingDefinitionStates(_ byDef: [UUID: String], in plugins: [ObjectPlugin]) -> [ObjectPlugin] {
        guard !byDef.isEmpty else { return plugins }
        return ObjectPlugin.mappingAllEntries(plugins) { d in
            guard let s = byDef[d.id] else { return d }
            var q = d
            q.stateXML = s
            return q
        }
    }

    private func updateFXLink(_ id: UUID, _ f: (inout FXLink) -> Void) {
        guard let i = fxLinkIndex(id) else { return }
        f(&fxLinks[i])
        // The choices of cable inside a bin keep the rules of a chain: one per cable, upstream wins.
        if ChannelPicks.containsPick(in: fxLinks[i].plugins) {
            fxLinks[i].plugins = ChannelPicks.sanitised(fxLinks[i].plugins)
        }
        isDirty = true
    }

    // MARK: A bin's name (plan_synoptic_rework B.9)
    //
    // A bin takes the name of the object it is made from ("Kick"), FOLLOWS that object's renaming for as
    // long as the user has not named the bin by hand, and is told apart from its namesakes by a number
    // ("Kick 2", "Kick 3"). Created from several objects, it is named after the FIRST in time. An EXPLICIT
    // name (the API's `name`, the inline field) is the user's: kept as typed, never followed again.

    /// `base`, or `base 2`, `base 3`… — the first one `taken` does not hold.
    static func uniqueName(_ base: String, avoiding taken: Set<String>) -> String {
        if !taken.contains(base) { return base }
        var n = 2
        while taken.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// The names a new or renamed bin must avoid: the bins that are really in use (some block refers to
    /// them, or a cut has promised them a block), `excluding` the bin being renamed. An orphan — what a
    /// deleted object leaves in memory for the undo — does not hold its name. Only read when a plain
    /// comparison with the whole registry finds a namesake, so the common creation stays O(bins).
    private func fxLinkNamesInUse(excluding: UUID? = nil, base: String) -> Set<String> {
        let all = fxLinks.filter { $0.id != excluding }
        guard all.contains(where: { $0.name == base || $0.name.hasPrefix(base + " ") }) else { return [] }
        var live = Set(fxLinkPendingIDs())
        for b in allFXBlocks() { if let l = b.block.fxBlock?.linkID { live.insert(l) } }
        return Set(all.filter { live.contains($0.id) }.map(\.name))
    }

    /// The bins a cut / paste has created whose blocks are not yet in a chain (@see `fxPendingSources`).
    private func fxLinkPendingIDs() -> [UUID] {
        fxPendingSources.values.flatMap { $0.map(\.linkID) }
    }

    /// The default name: "FX link N" (nobody to follow).
    func uniqueFXLinkName(_ base: String?) -> String {
        if let base, !base.isEmpty { return base }
        var n = fxLinks.count + 1
        let taken = Set(fxLinks.map(\.name))
        while taken.contains("\(L("fxlink.default_name")) \(n)") { n += 1 }
        return "\(L("fxlink.default_name")) \(n)"
    }

    /// What a host (an object, a group, an aux, a stem or the Main) is called, as a bin made from it
    /// would be named after it. nil for an unknown host or an empty name.
    func fxLinkSourceName(of hostID: UUID) -> String? {
        let name: String?
        if let o = find(id: hostID) { name = o.displayName }
        else if let i = stemIndex(hostID) { name = stems[i].name }
        else { name = nil }
        guard let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return name
    }

    /// The identity of a NEW bin: an explicit name is the user's (`userNamed`, follows nobody);
    /// otherwise the source's name made unique, and the source remembered. No source and no name:
    /// "FX link N".
    ///
    /// `sourceName`: the source's displayed name when the CALLER already holds the object, for the moments
    /// when `find(id:)` cannot see it any more — a cut GROUP is taken out of `items` before its plugins
    /// are copied (@see `_splitInternal`, case 3), and a bin named from the model alone came out as
    /// "FX link N". The source id is kept all the same: the bin still follows the object's renaming.
    func newFXLinkIdentity(explicitName: String?, source: UUID?,
                           sourceName: String? = nil) -> (name: String, source: UUID?, userNamed: Bool) {
        if let explicitName {
            let trimmed = explicitName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return (trimmed, nil, true) }
        }
        let held = sourceName.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        if let source, let base = fxLinkSourceName(of: source) ?? held {
            return (Self.uniqueName(base, avoiding: fxLinkNamesInUse(base: base)), source, false)
        }
        return (uniqueFXLinkName(nil), nil, false)
    }

    /// A new bin, named after `source` (or as the user said). Not registered.
    func makeFXLink(name: String?, source: UUID?, sourceName: String? = nil, plugins: [ObjectPlugin]) -> FXLink {
        let identity = newFXLinkIdentity(explicitName: name, source: source, sourceName: sourceName)
        var link = FXLink(name: identity.name, plugins: plugins)
        link.nameSourceID = identity.source
        link.userNamed = identity.userNamed
        return link
    }

    /// The bins that FOLLOW one of `sourceIDs` take `newName` again (made unique like at creation).
    /// Called INSIDE a rename that has already pushed its undo point: one gesture, one ⌘Z. A bin the
    /// user named, one without a source, and one whose source is elsewhere are left alone. In the
    /// registry's order, so that two bins of one source come out "Kik" and "Kik 2", never swapped.
    func followRename(of sourceIDs: Set<UUID>, to newName: String) { followRenames(sourceIDs.map { ($0, newName) }) }

    /// Several sources at once (stems renumbered): two bins that EXCHANGE their names must not see each other's old one
    /// as taken, so all that follow give their name up first.
    func followRenames(_ renamed: [(id: UUID, name: String)]) {
        func follows(_ link: FXLink) -> String? {
            guard !link.userNamed, let s = link.nameSourceID else { return nil }
            return renamed.first { $0.id == s && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }?.name
        }
        let before = Dictionary(uniqueKeysWithValues: fxLinks.filter { follows($0) != nil }.map { ($0.id, $0.name) })
        guard !before.isEmpty else { return }
        for i in fxLinks.indices where before[fxLinks[i].id] != nil { fxLinks[i].name = "" }
        for i in fxLinks.indices {
            guard let old = before[fxLinks[i].id], let name = follows(fxLinks[i]) else { continue }
            let base = name.trimmingCharacters(in: .whitespacesAndNewlines)
            fxLinks[i].name = Self.uniqueName(base, avoiding: fxLinkNamesInUse(excluding: fxLinks[i].id, base: base))
            if fxLinks[i].name != old { isDirty = true }
        }
    }

    // MARK: Reconciling the members

    /// Rebuilds every ATTACHED block of bin `linkID` from its definition, then either recompiles the
    /// chains that moved (`compile`) or, when only flags and levels changed, pushes them hot.
    func reconcileFXLinkMembers(_ linkID: UUID, compile: Bool = true) {
        guard let link = fxLink(linkID) else { return }
        let members = fxLinkAttachedMembers(linkID)

        // The state a NEW instance is born with: the bin's, as one of its members plays it now.
        // Read BEFORE the model is touched — nothing is read from the engine inside a mutation.
        var fresh: [UUID: String] = [:]
        for d in link.definitionLeaves {
            let missing = members.contains { m in
                !ObjectPlugin.allEntries(m.block.fxBlock?.plugins ?? []).contains { $0.linkGroupID == d.id }
            }
            if missing, let s = fxDefinitionLiveState(d, members: members), !s.isEmpty { fresh[d.id] = s }
        }

        let keep = Set(link.definitionEntries.map(\.id))
        var dropped: [UUID] = []
        var touched: [UUID] = []
        for m in members {
            let old = m.block.fxBlock?.plugins ?? []
            dropped += ObjectPlugin.allEntries(old).filter { !($0.linkGroupID.map(keep.contains) ?? false) }.map(\.id)
            updateChainPlugins(m.hostID) { chain in
                chain = Self.updatingBlock(m.block.id, in: chain) { b in
                    b.fxBlock?.plugins = link.instanceSeries(reusing: old, attached: true) {
                        fresh[$0.id] ?? $0.stateXML
                    }
                }
            }
            if !touched.contains(m.hostID) { touched.append(m.hostID) }
        }
        for id in dropped {
            endPluginParamTouchWatch(id)
            invalidatePluginParamInfos(id)
        }
        if compile {
            for h in touched { compileRack(objectID: h) }
            rewireLinkGroups()
        } else {
            pushFXLinkOutput(linkID)
        }
        isDirty = true
    }

    // MARK: Creating a bin

    /// Turns plugins of one host into a NEW bin: they become its definition, and the host's own
    /// instances (same ids — nothing is reloaded) form its block, at the place of the first one.
    /// All the entries must be plain plugins or parallel blocks of them (format 50), in ONE series.
    @discardableResult
    func createFXLink(from hostID: UUID, pluginIDs: [UUID], name: String? = nil,
                      nameSource: UUID? = nil, undo: Bool = true) -> UUID? {
        guard engine != nil, let chain = chainPlugins(hostID), !pluginIDs.isEmpty else { return nil }
        guard !(isSendChainHost(hostID) && find(id: hostID) == nil) else { return nil }   // a send holds no bin
        let entries = ObjectPlugin.allEntries(chain)
        var loc: SeriesLocation?
        var found: [(index: Int, plugin: ObjectPlugin)] = []
        for id in Set(pluginIDs) {
            // A plain plugin, or a parallel block whose branches hold nothing else (format 50).
            guard let (l, i) = Self.locate(id, in: chain),
                  let entry = entries.first(where: { $0.id == id }),
                  Self.isFXLinkEligible(entry) else { return nil }
            if Self.isInsideFXBlock(l, in: chain) { return nil }   // already in a bin
            if let loc, loc != l { return nil }         // several series: no obvious place for the block
            loc = l
            found.append((i, entry))
        }
        guard let loc else { return nil }
        found.sort { $0.index < $1.index }

        if undo { pushUndo() }

        // The choice of a cable that runs BETWEEN two of the plugins (nothing but picks and send markers
        // between them) goes into the bin with them: it is one of the bin's own cables now. The others stay
        // where they are, ahead of or behind the block.
        let series = Self.seriesEntries(loc, in: chain) ?? []
        var carried: [ObjectPlugin] = []              // the picks of the chain that go into the block
        var picksBefore: [UUID: ObjectPlugin] = [:]    // plugin id → the pick on the cable that enters it
        for n in found.indices.dropFirst() {
            guard let a = series.firstIndex(where: { $0.id == found[n - 1].plugin.id }),
                  let b = series.firstIndex(where: { $0.id == found[n].plugin.id }), a < b,
                  series[(a + 1)..<b].allSatisfy({ $0.isChainMarker }),
                  let pick = series[(a + 1)..<b].first(where: { $0.isChannelPick }) else { continue }
            picksBefore[found[n].plugin.id] = pick
            carried.append(pick)
        }

        let states = Dictionary(Self.flattenLeaves(found.map(\.plugin)).map { ($0.id, fxLiveState(of: $0)) },
                                uniquingKeysWith: { a, _ in a })
        var defByOrig: [UUID: UUID] = [:]
        var definition: [ObjectPlugin] = []
        for (_, entry) in found {
            if let pick = picksBefore[entry.id] {
                let d = ObjectPlugin.makeChannelPick(mode: pick.channelPick?.mode ?? .sum)
                definition.append(d)
                defByOrig[pick.id] = d.id
            }
            definition += Self.fxDefinitionEntries([entry], states: states, defByOrig: &defByOrig)
        }
        let link = makeFXLink(name: name, source: nameSource ?? hostID, plugins: definition)
        fxLinks.append(link)
        var instances: [ObjectPlugin] = []
        for (_, entry) in found {
            if let pick = picksBefore[entry.id], let g = defByOrig[pick.id] {
                var inst = pick                       // the chain's own pick becomes the instance: same id
                inst.linkGroupID = g
                instances.append(inst)
            }
            instances += Self.fxInstanceEntries([entry], link: link, defByOrig: defByOrig,
                                                states: states, fresh: false) ?? []
        }
        let block = FXLink.blockEntry(linkID: link.id, name: link.name, instances: instances)
        updateChainPlugins(hostID) { c in
            // The block takes the place of the first plugin it gathers: the cables around the run (a choice
            // of channel on the cable that leaves its last plugin, say) stay on their side of it.
            // The others go FIRST: the block's instances may reuse their ids, and a removal that came after
            // the block was laid down would reach them inside it.
            let rest = Self.removingEntries(Set(found.dropFirst().map { $0.plugin.id } + carried.map(\.id)), from: c)
            c = Self.replacingEntry(found[0].plugin.id, with: block, in: rest)
        }
        compileRack(objectID: hostID)
        rewireLinkGroups()
        isDirty = true
        return link.id
    }

    /// A NEW bin with nothing in it, laid on `hostID` at `place` (the signal view's "+" browser, "New FX
    /// link"): the host gets an empty block, its "+" fills the DEFINITION later (@see `fxAddPlugin`),
    /// and every other host can join it. ONE undo point. nil (nothing touched) for a send's chain, a
    /// place inside a bin's block (a bin does not hold a bin), or an unknown host.
    ///
    /// An empty bin is no new state: a bin whose last plugin was dragged out or removed is the same
    /// thing (@see `simplifyTree`: "an emptied bin is the bin's business"); the registry only writes
    /// the bins some block refers to, and this one has its block.
    @discardableResult
    func createEmptyFXLink(on hostID: UUID, at place: (SeriesLocation, Int), name: String? = nil,
                           undo: Bool = true) -> UUID? {
        guard engine != nil, chainPlugins(hostID) != nil else { return nil }
        guard !(isSendChainHost(hostID) && find(id: hostID) == nil) else { return nil }   // a send holds no bin
        if case .block = place.0 { return nil }                                          // a bin does not hold a bin
        if undo { pushUndo() }
        let link = makeFXLink(name: name, source: hostID, plugins: [])
        fxLinks.append(link)
        guard attachFXLink(link.id, to: hostID, at: place, undo: false) != nil else {
            fxLinks.removeAll { $0.id == link.id }
            if undo { _ = undoStack.popLast() }                                          // nothing was written
            return nil
        }
        return link.id
    }

    /// The bin of several OBJECTS (the timeline menu's last entry): the first of them — in timeline
    /// order — that has plugins gives the bin its definition (the first run of plain plugins of its
    /// chain), and every OTHER object receives a block of it at the END of its chain, its own
    /// plugins untouched. Nothing is ever removed from an object that was only asked to join.
    @discardableResult
    func createFXLinkFromObjects(_ ids: [UUID], name: String? = nil, undo: Bool = true) -> UUID? {
        let hosts = ids.compactMap { find(id: $0) }
            .sorted { ($0.startTime, $0.lane) < ($1.startTime, $1.lane) }
        guard let source = hosts.first(where: { !Self.fxLinkEligibleRuns(in: $0.plugins).isEmpty }),
              let run = Self.fxLinkEligibleRuns(in: source.plugins).first else { return nil }
        if undo { pushUndo() }
        // Named after the FIRST object in time, even when the definition comes from a later one.
        guard let linkID = createFXLink(from: source.id, pluginIDs: run, name: name,
                                        nameSource: hosts[0].id, undo: false) else {
            return nil
        }
        for h in hosts where h.id != source.id { attachFXLink(linkID, to: h.id, undo: false) }
        return linkID
    }

    /// The bin of the pieces a ZONE just isolated (the zone menu's "create an FX link"). A cut has
    /// ALREADY given every piece a block of an automatic bin (one per cut object, tying its pieces
    /// together), so the plain plugins `createFXLinkFromObjects` looks for are gone and it would find
    /// nothing to link. The pieces therefore LEAVE the bins that the cut made (`knownLinks` = the
    /// registry as it was BEFORE the isolation: a bin that already existed is the user's, it stays) and
    /// get the common bin from their own, now plain, plugins. A bin the cut made that is left with one
    /// member or none has no reason to exist and is dissolved — the piece that stays keeps its plugins.
    /// Undo is the caller's (`singleUndoStep`).
    @discardableResult
    func createFXLinkFromCutPieces(_ ids: [UUID], knownLinks: Set<UUID>, name: String? = nil) -> UUID? {
        adoptPendingFXSources()      // the originals of the cut's bins join them first: one state to reason on
        var touched = Set<UUID>()
        for id in ids {
            guard let chain = chainPlugins(id) else { continue }
            for b in Self.fxBlocks(in: chain) {
                guard let fb = b.fxBlock, !knownLinks.contains(fb.linkID) else { continue }
                touched.insert(fb.linkID)
                releaseFXBlock(hostID: id, blockID: b.id, undo: false)
            }
        }
        for link in touched where fxLinkMembers(link).count <= 1 { deleteFXLink(link, undo: false) }
        return createFXLinkFromObjects(ids, name: name, undo: false)
    }

    // MARK: Attaching, detaching

    /// Gives `hostID` a block of bin `linkID` (at the end of its chain unless a place is given). A
    /// host that already holds a DETACHED block of this bin gets it reattached instead; one that
    /// already follows it is left as it is. Returns the block's id.
    @discardableResult
    func attachFXLink(_ linkID: UUID, to hostID: UUID, at place: (SeriesLocation, Int)? = nil,
                      undo: Bool = true) -> UUID? {
        guard engine != nil, let link = fxLink(linkID), let chain = chainPlugins(hostID) else { return nil }
        guard !(isSendChainHost(hostID) && find(id: hostID) == nil) else { return nil }   // a send holds no bin
        if let existing = Self.fxBlocks(in: chain).first(where: { $0.fxBlock?.linkID == linkID }) {
            if existing.fxBlock?.isDetached == true {
                return reattachFXBlock(hostID: hostID, blockID: existing.id, undo: undo) ? existing.id : nil
            }
            return existing.id
        }
        if undo { pushUndo() }
        let members = fxLinkAttachedMembers(linkID)
        var fresh: [UUID: String] = [:]
        for d in link.definitionLeaves {
            if let s = fxDefinitionLiveState(d, members: members), !s.isEmpty { fresh[d.id] = s }
        }
        let instances = link.instanceSeries(reusing: [], attached: true) { fresh[$0.id] ?? $0.stateXML }
        let block = FXLink.blockEntry(linkID: linkID, name: link.name, instances: instances)
        let (loc, idx) = place ?? (.root, chain.count)
        updateChainPlugins(hostID) { $0 = Self.inserting(block, into: loc, at: idx, plugins: chain) }
        compileRack(objectID: hostID)
        rewireLinkGroups()
        isDirty = true
        return block.id
    }

    /// Takes a host's block out of the bin without moving it: the host keeps an INDEPENDENT copy of
    /// the chain as it is now — instances, settings, and the bin's common on/off (`local`). The
    /// bin can be rejoined with `reattachFXBlock`.
    @discardableResult
    func detachFXBlock(hostID: UUID, blockID: UUID, undo: Bool = true) -> Bool {
        guard let engine, let chain = chainPlugins(hostID),
              let block = Self.findBlock(blockID, in: chain), let fb = block.fxBlock,
              !fb.isDetached, let link = fxLink(fb.linkID) else { return false }
        if undo { pushUndo() }
        refreshFXDefinitionStates(fb.linkID)
        let local = link.output
        for inst in Self.flattenLeaves(fb.plugins) { engine.clearPluginLinkGroup(inst.id.uuidString) }
        updateChainPlugins(hostID) { c in
            c = Self.updatingBlock(blockID, in: c) { b in
                b.fxBlock?.isDetached = true
                b.fxBlock?.local = local
                b.fxBlock?.plugins = ObjectPlugin.mappingAllEntries(fb.plugins) { inst in
                    var q = inst
                    q.detachedLinkGroupID = inst.linkGroupID ?? inst.detachedLinkGroupID
                    q.linkGroupID = nil
                    return q
                }
            }
        }
        isDirty = true
        return true
    }

    /// Puts a detached block back on its bin: the host REALIGNS on the definition — its order, its
    /// membership, its common on/off — and its instances adopt the settings of the group (it is the
    /// host that aligns, never the members that stayed: coming back must not crush what they set).
    @discardableResult
    func reattachFXBlock(hostID: UUID, blockID: UUID, undo: Bool = true) -> Bool {
        guard let engine, let chain = chainPlugins(hostID),
              let block = Self.findBlock(blockID, in: chain), let fb = block.fxBlock,
              fb.isDetached, let link = fxLink(fb.linkID) else { return false }
        if undo { pushUndo() }
        let others = fxLinkAttachedMembers(fb.linkID).filter { $0.block.id != blockID }
        var fresh: [UUID: String] = [:]
        let held = ObjectPlugin.allEntries(fb.plugins)
        for d in link.definitionLeaves where !held.contains(where: { $0.effectiveLinkGroupID == d.id }) {
            if let s = fxDefinitionLiveState(d, members: others), !s.isEmpty { fresh[d.id] = s }
        }
        let keep = Set(link.definitionEntries.map(\.id))
        for inst in held where !(inst.effectiveLinkGroupID.map(keep.contains) ?? false) {
            endPluginParamTouchWatch(inst.id)
            invalidatePluginParamInfos(inst.id)
        }
        let reused = Self.flattenLeaves(fb.plugins).filter { $0.effectiveLinkGroupID.map(keep.contains) ?? false }
        let realigned = link.instanceSeries(reusing: fb.plugins, attached: true) { fresh[$0.id] ?? $0.stateXML }
        updateChainPlugins(hostID) { c in
            c = Self.updatingBlock(blockID, in: c) { b in
                b.fxBlock?.isDetached = false
                b.fxBlock?.local = nil
                b.fxBlock?.plugins = realigned
            }
        }
        compileRack(objectID: hostID)
        rewireLinkGroups()
        if others.isEmpty {
            // Nobody else follows the bin: this host is all there is of it, so the definition takes
            // ITS settings rather than the host being reset to a state nothing holds any more.
            adoptFXDefinitionStates(fb.linkID, fromHost: hostID, blockID: blockID)
        } else {
            for inst in reused {
                if let g = link.definitionEntries.first(where: { $0.id == inst.effectiveLinkGroupID })?.id {
                    engine.relinkPluginAdoptingGroup(inst.id.uuidString, groupID: g.uuidString)
                }
            }
        }
        pushFXBlockOutput(hostID: hostID, block: Self.findBlock(blockID, in: chainPlugins(hostID) ?? []) ?? block)
        isDirty = true
        return true
    }

    /// The host leaves the bin for good and KEEPS its plugins: the block is replaced, inline, by its
    /// instances — independent, no link of any kind. The bin's common bypass is carried over (the
    /// plugins stay as silent as the block was); a gain stage of the bin comes along as a plugin.
    @discardableResult
    func releaseFXBlock(hostID: UUID, blockID: UUID, undo: Bool = true) -> Bool {
        guard let engine, let chain = chainPlugins(hostID),
              let block = Self.findBlock(blockID, in: chain), let fb = block.fxBlock else { return false }
        if undo { pushUndo() }
        let out = fxOutput(of: block)
        // At any depth: a parallel block of the bin comes out whole, its branches' leaves independent.
        let inline = ObjectPlugin.mappingAllEntries(fb.plugins) { inst -> ObjectPlugin in
            var q = inst
            if !inst.isRack { q.isEnabled = inst.isEnabled && out.isEnabled }
            q.linkGroupID = nil
            q.detachedLinkGroupID = nil
            return q
        }
        for inst in Self.flattenLeaves(fb.plugins) { engine.clearPluginLinkGroup(inst.id.uuidString) }
        updateChainPlugins(hostID) { $0 = Self.replacingBlock(blockID, in: $0, with: inline) }
        compileRack(objectID: hostID)
        isDirty = true
        return true
    }

    /// The host drops the block AND its plugins.
    @discardableResult
    func removeFXBlock(hostID: UUID, blockID: UUID, undo: Bool = true) -> Bool {
        guard engine != nil, let chain = chainPlugins(hostID),
              let block = Self.findBlock(blockID, in: chain), let fb = block.fxBlock else { return false }
        if undo { pushUndo() }
        if !fb.isDetached { refreshFXDefinitionStates(fb.linkID) }
        for inst in ObjectPlugin.allEntries(fb.plugins) {
            endPluginParamTouchWatch(inst.id)
            invalidatePluginParamInfos(inst.id)
        }
        updateChainPlugins(hostID) { $0 = Self.replacingBlock(blockID, in: $0, with: []) }
        compileRack(objectID: hostID)
        isDirty = true
        return true
    }

    /// The hand's door onto `deleteFXLink`: the ✕ menu's « Dissolve everywhere » reaches every object
    /// sharing the link, so it says so first (the API's `fx_link.delete` stays silent).
    func deleteFXLinkAsking(_ linkID: UUID) {
        guard let link = fxLink(linkID) else { return }
        guard confirm(L("fxlink.delete.confirm.title", link.name),
                      L("fxlink.delete.confirm.info", fxLinkMembers(linkID).count),
                      yes: L("fxlink.delete.confirm.button"), no: L("common.cancel")) else { return }
        deleteFXLink(linkID)
    }

    /// Dissolves the bin: every block, attached or detached, is replaced by its instances inline
    /// (independent), and the registry entry goes.
    @discardableResult
    func deleteFXLink(_ linkID: UUID, undo: Bool = true) -> Bool {
        guard fxLink(linkID) != nil else { return false }
        if undo { pushUndo() }
        for m in fxLinkMembers(linkID) { releaseFXBlock(hostID: m.hostID, blockID: m.block.id, undo: false) }
        fxLinks.removeAll { $0.id == linkID }
        isDirty = true
        return true
    }

    /// The hand's door onto `removeFXLinkEverywhere`: the ✕ menu's « Remove everywhere » takes the
    /// plugins off every object sharing the link, so it says so first (the API stays silent).
    func removeFXLinkEverywhereAsking(_ linkID: UUID) {
        guard let link = fxLink(linkID) else { return }
        guard confirm(L("fxlink.remove_all.confirm.title", link.name),
                      L("fxlink.remove_all.confirm.info", fxLinkMembers(linkID).count),
                      yes: L("fxlink.remove_all.confirm.button"), no: L("common.cancel")) else { return }
        removeFXLinkEverywhere(linkID)
    }

    /// Removes the bin from every host: each block goes WITH its plugins (`removeFXBlock`), attached or
    /// detached, and the registry entry goes. One undo point.
    @discardableResult
    func removeFXLinkEverywhere(_ linkID: UUID, undo: Bool = true) -> Bool {
        guard fxLink(linkID) != nil else { return false }
        if undo { pushUndo() }
        for m in fxLinkMembers(linkID) { removeFXBlock(hostID: m.hostID, blockID: m.block.id, undo: false) }
        fxLinks.removeAll { $0.id == linkID }
        isDirty = true
        return true
    }

    /// Moves a block within its host's chain (or into a branch of a parallel block).
    @discardableResult
    func moveFXBlock(hostID: UUID, blockID: UUID, to location: SeriesLocation, at index: Int,
                     undo: Bool = true) -> Bool {
        guard let chain = chainPlugins(hostID), let block = Self.findBlock(blockID, in: chain),
              let (srcLoc, srcIdx) = Self.locate(blockID, in: chain) else { return false }
        if case .block = location { return false }      // a bin does not hold a bin
        var target = index
        if srcLoc == location && srcIdx < index { target = index - 1 }
        if srcLoc == location && target == srcIdx { return false }
        if undo { pushUndo() }
        let removed = Self.replacingBlock(blockID, in: chain, with: [])
        let placed = Self.inserting(block, into: location, at: target, plugins: removed)
        updateChainPlugins(hostID) { $0 = Self.simplifyTree(placed) }
        compileRack(objectID: hostID)
        isDirty = true
        return true
    }

    /// A block let go on ANOTHER host (an object or a bus), by the header's drag: the target gets a block
    /// of the bin at `place` (the end of its chain by default) and, unless `copy`, the source loses its own.
    ///
    ///  • An ATTACHED block: the target JOINS the bin (`attachFXLink`: instances born from the state the
    ///    bin plays now), then the source's block goes (`removeFXBlock`) — in that order, so the bin is
    ///    never left without a member between the two. A copy is the join alone: every copy of a bin
    ///    stays on it.
    ///  • A DETACHED block travels AS IT IS — its own copy of the chain, its output section (`local`), its
    ///    memory of the group — with fresh instance ids (two hosts never share an id: the engine's key).
    ///    A copy of it makes the target JOIN the bin, attached, like any other copy.
    ///
    /// Refuses (false, nothing touched) what the resolver refuses: the same host, a target that already
    /// holds the bin, a block aimed inside a block. One undo point, the parts run with `undo: false`.
    @discardableResult
    func transferFXBlock(blockID: UUID, from sourceID: UUID, to targetID: UUID,
                         at place: (SeriesLocation, Int)? = nil, copy: Bool, undo: Bool = true) -> Bool {
        guard engine != nil, sourceID != targetID,
              let source = chainPlugins(sourceID), let block = Self.findBlock(blockID, in: source),
              let fb = block.fxBlock, let target = chainPlugins(targetID) else { return false }
        if case .block? = place?.0 { return false }                     // a bin does not hold a bin
        if Self.fxBlocks(in: target).contains(where: { $0.fxBlock?.linkID == fb.linkID }) { return false }
        guard fxLink(fb.linkID) != nil else { return false }

        if undo { pushUndo() }

        if fb.isDetached && !copy {
            let instances = ObjectPlugin.mappingAllEntries(fb.plugins) { inst -> ObjectPlugin in
                if inst.isRack {
                    // A parallel block of the bin travels whole, under an id of its own (its branches are
                    // already mapped).
                    var q = inst
                    q.id = UUID()
                    q.linkGroupID = nil
                    return q
                }
                if inst.isChannelPick {
                    // A choice of cable travels with its block, under an id of its own.
                    var q = inst.copiedChannelPick()
                    q.linkGroupID = nil
                    return q
                }
                return ObjectPlugin(id: UUID(), name: inst.name, manufacturer: inst.manufacturer,
                             identifier: inst.identifier, formatName: inst.formatName,
                             isEnabled: inst.isEnabled, stateXML: fxLiveState(of: inst),
                             linkGroupID: nil, detachedLinkGroupID: inst.detachedLinkGroupID,
                             colorIndex: inst.colorIndex, sidechain: inst.sidechain,
                             monoFold: inst.monoFold).withTrims(of: inst)
            }
            var entry = FXLink.blockEntry(linkID: fb.linkID, name: block.name, instances: instances)
            entry.fxBlock?.isDetached = true
            entry.fxBlock?.local = fb.local
            let (loc, idx) = place ?? (.root, target.count)
            updateChainPlugins(targetID) {
                $0 = Self.simplifyTree(Self.inserting(entry, into: loc, at: idx, plugins: $0))
            }
            compileRack(objectID: targetID)
            removeFXBlock(hostID: sourceID, blockID: blockID, undo: false)
            isDirty = true
            return true
        }

        guard attachFXLink(fb.linkID, to: targetID, at: place, undo: false) != nil else { return false }
        if !copy { removeFXBlock(hostID: sourceID, blockID: blockID, undo: false) }
        return true
    }

    // MARK: Plugins going into / out of a bin by a drag

    /// PLAIN plugins of `hostID` JOIN bin `linkID`, which this host already follows: each becomes a plugin of
    /// the DEFINITION, born from its live state, and every other attached member gets an instance of it. This
    /// host's own instances keep their ids (nothing is reloaded, an open editor and the automation stay
    /// aimed at them): they leave their place in the chain and enter the block at `index`, in the chain's
    /// reading order. Returns the definition plugins' ids.
    ///
    /// Refuses (nothing touched) what cannot be a bin's plugin: a container, one
    /// already in a block; and a host without an attached block of this bin.
    @discardableResult
    func fxAdoptPlugins(hostID: UUID, pluginIDs: [UUID], linkID: UUID, at index: Int? = nil,
                        voice: (rackID: UUID, index: Int)? = nil, undo: Bool = true) -> [UUID] {
        guard engine != nil, let link = fxLink(linkID), let chain = chainPlugins(hostID),
              let block = Self.fxBlocks(in: chain).first(where: {
                  $0.fxBlock?.linkID == linkID && $0.fxBlock?.isDetached == false })
        else { return [] }
        // Into a branch of a parallel block of the bin (format 50): the series of the definition, and this
        // host's own branch of it (its parallel block names the definition's).
        let defSeries: SeriesLocation
        let hostSeries: SeriesLocation
        if let voice {
            guard let rack = link.definitionEntries.first(where: { $0.id == voice.rackID })?.rack,
                  rack.voices.indices.contains(voice.index),
                  let carrier = ObjectPlugin.allEntries(block.fxBlock?.plugins ?? []).first(where: {
                      $0.rack != nil && $0.linkGroupID == voice.rackID })
            else { return [] }
            defSeries = .voice(blockID: voice.rackID, voiceIndex: voice.index)
            hostSeries = .voice(blockID: carrier.id, voiceIndex: voice.index)
        } else {
            defSeries = .root
            hostSeries = .block(blockID: block.id)
        }
        let wanted = Set(pluginIDs)
        let leaves = Self.flattenLeaves(chain).filter { wanted.contains($0.id) }
        guard !leaves.isEmpty, leaves.count == wanted.count,
              leaves.allSatisfy({ Self.isFXLinkEligible($0) && Self.enclosingFXBlock(of: $0.id, in: chain) == nil })
        else { return [] }
        if undo { pushUndo() }

        var definition: [ObjectPlugin] = []
        var instances: [ObjectPlugin] = []
        for leaf in leaves {
            let state = fxLiveState(of: leaf)
            let d = ObjectPlugin(id: UUID(), name: leaf.name, manufacturer: leaf.manufacturer,
                                 identifier: leaf.identifier, formatName: leaf.formatName,
                                 isEnabled: leaf.isEnabled, stateXML: state, colorIndex: leaf.colorIndex,
                                 sidechain: leaf.sidechain,
                                 monoFold: leaf.monoFold).withTrims(of: leaf)
            definition.append(d)
            var inst = leaf
            inst.stateXML = state
            inst.linkGroupID = d.id
            instances.append(inst)
        }
        // This host's chain first (the instances out of their place, into the block's series), so that
        // `reconcileFXLinkMembers` finds them and REUSES them; the other members' new instances are born
        // from the state those answer with.
        updateChainPlugins(hostID) { c in
            var rest = Self.removingPlugins(wanted, from: c)
            let at = min(max(0, index ?? Int.max),
                         ChannelPicks.visibleCount(Self.seriesEntries(hostSeries, in: rest) ?? []))
            for (k, inst) in instances.enumerated() {
                rest = Self.inserting(inst, into: hostSeries, at: at + k, plugins: rest)
            }
            c = rest
        }
        updateFXLink(linkID) { l in
            let at = min(max(0, index ?? Int.max), ChannelPicks.visibleCount(Self.seriesEntries(defSeries, in: l.plugins) ?? []))
            for (k, d) in definition.enumerated() {
                l.plugins = Self.inserting(d, into: defSeries, at: at + k, plugins: l.plugins)
            }
        }
        reconcileFXLinkMembers(linkID)
        return definition.map(\.id)
    }

    /// An instance of an ATTACHED bin leaves it, for EVERY member: the plugin goes out of the definition,
    /// and stays on this host as a PLAIN one — same id, same live state, no link — at `place`. The bin's
    /// other members lose their instance. (The bin is not left behind: only the plugin is.)
    ///
    /// `place` is in a series that is not the bin's own block (that would be a reorder of the bin).
    @discardableResult
    func fxExtractPlugins(hostID: UUID, pluginIDs: [UUID], at place: (SeriesLocation, Int),
                          undo: Bool = true) -> [UUID] {
        guard let engine, let chain = chainPlugins(hostID) else { return [] }
        var linkID: UUID?
        var wanted: [UUID: UUID] = [:]            // instance id → definition id
        for id in pluginIDs {
            guard let def = fxDefinition(ofInstance: id, on: hostID) else { return [] }
            if let linkID, linkID != def.linkID { return [] }
            linkID = def.linkID
            wanted[id] = def.definitionID
        }
        guard let linkID, !wanted.isEmpty, fxLink(linkID) != nil else { return [] }
        if case .block(let b) = place.0, let target = Self.findBlock(b, in: chain),
           target.fxBlock?.linkID == linkID, target.fxBlock?.isDetached == false { return [] }
        if undo { pushUndo() }
        // The definition remembers what the bin sounded like BEFORE the plugins leave it.
        refreshFXDefinitionStates(linkID)

        let ordered = Self.flattenLeaves(chain).filter { wanted[$0.id] != nil }
        var plain: [ObjectPlugin] = []
        for inst in ordered {
            var q = inst
            q.stateXML = fxLiveState(of: inst)
            q.linkGroupID = nil
            q.detachedLinkGroupID = nil
            engine.clearPluginLinkGroup(inst.id.uuidString)
            plain.append(q)
        }
        updateChainPlugins(hostID) { c in
            var rest = Self.removingPlugins(Set(wanted.keys), from: c)
            for (k, q) in plain.enumerated() {
                rest = Self.inserting(q, into: place.0, at: place.1 + k, plugins: rest)
            }
            c = Self.simplifyTree(rest)
        }
        let gone = Set(wanted.values)
        updateFXLink(linkID) { $0.plugins = Self.removingEntries(gone, from: $0.plugins) }
        reconcileFXLinkMembers(linkID)
        return plain.map(\.id)
    }

    /// INDEPENDENT copies of `plugins` (leaves of any host's chain) are added to bin `linkID`'s definition at
    /// `index`: every attached member gets an instance, none of them linked to the source. One undo point.
    /// Returns the definition plugins' ids.
    @discardableResult
    func fxAddPluginCopies(linkID: UUID, of plugins: [ObjectPlugin], at index: Int? = nil,
                           voice: (rackID: UUID, index: Int)? = nil, undo: Bool = true) -> [UUID] {
        guard engine != nil, fxLink(linkID) != nil, !plugins.isEmpty,
              !plugins.contains(where: { $0.isContainer }) else { return [] }
        if undo { pushUndo() }
        var added: [UUID] = []
        for (k, p) in plugins.enumerated() {
            // No colour carried over: the copy draws its own, as every independent copy does.
            let template = ObjectPlugin(id: UUID(), name: p.name, manufacturer: p.manufacturer,
                                        identifier: p.identifier, formatName: p.formatName,
                                        isEnabled: p.isEnabled,
                                        monoFold: p.monoFold).withTrims(of: p)
            if let d = fxAddPlugin(linkID: linkID, template: template, state: fxLiveState(of: p),
                                   at: index.map { $0 + k }, voice: voice, undo: false) {
                added.append(d)
            }
        }
        return added
    }

    // MARK: Editing the definition (every attached member follows)

    /// Adds a plugin to the bin's definition, at `index` (the end by default); every attached member
    /// gets an instance. `template` names the plugin (identity, colour); `state` is its starting
    /// state (nil = the plugin's defaults). Returns the DEFINITION plugin's id, or nil when the
    /// engine could not instantiate it anywhere.
    @discardableResult
    func fxAddPlugin(linkID: UUID, template: ObjectPlugin, state: String? = nil, at index: Int? = nil,
                     voice: (rackID: UUID, index: Int)? = nil, undo: Bool = true) -> UUID? {
        guard engine != nil, fxLink(linkID) != nil, !template.isContainer else { return nil }
        if undo { pushUndo() }
        let d = ObjectPlugin(id: UUID(), name: template.name, manufacturer: template.manufacturer,
                             identifier: template.identifier, formatName: template.formatName,
                             isEnabled: template.isEnabled, stateXML: state,
                             colorIndex: template.colorIndex,
                             monoFold: template.monoFold)
        if let voice {
            // Into a branch of a parallel block of the definition (format 50).
            guard let rack = fxLink(linkID)?.definitionEntries.first(where: { $0.id == voice.rackID })?.rack,
                  rack.voices.indices.contains(voice.index) else {
                if undo { _ = undoStack.popLast() }
                return nil
            }
            let series = rack.voices[voice.index]
            let at = min(max(0, index ?? Int.max), ChannelPicks.visibleCount(series))
            updateFXLink(linkID) { l in
                l.plugins = Self.inserting(d, into: .voice(blockID: voice.rackID, voiceIndex: voice.index),
                                           at: at, plugins: l.plugins)
            }
        } else {
            updateFXLink(linkID) { l in
                // `index` is the view's: the choices of cable inside the bin are not cards.
                let at = min(max(0, index ?? Int.max), ChannelPicks.visibleCount(l.plugins))
                l.plugins.insert(d, at: ObjectPlugin.modelIndex(ofVisibleIndex: at, in: l.plugins))
            }
        }
        reconcileFXLinkMembers(linkID)
        // The engine drops the instances it cannot resolve (`compileRack`): a definition plugin
        // that survived in NO member is a plugin the project cannot play — it goes too.
        let survivors = fxLinkAttachedMembers(linkID)
        let played = survivors.isEmpty || survivors.contains {
            ObjectPlugin.allEntries($0.block.fxBlock?.plugins ?? []).contains { $0.linkGroupID == d.id }
        }
        if !played {
            updateFXLink(linkID) { $0.plugins = Self.removingEntries([d.id], from: $0.plugins) }
            return nil
        }
        // The width of the new instances, decided ONCE: stereo for all as soon as one member's signal is
        // (@see EditViewModel+InsertionWidth).
        decideWidthAtInsertion(definitionID: d.id)
        return d.id
    }

    @discardableResult
    func fxRemovePlugin(linkID: UUID, definitionID: UUID, undo: Bool = true) -> Bool {
        fxRemovePlugins(linkID: linkID, definitionIDs: [definitionID], undo: undo)
    }

    /// Several definition plugins out of the bin at once: one undo point, one recompile per member.
    @discardableResult
    func fxRemovePlugins(linkID: UUID, definitionIDs: [UUID], undo: Bool = true) -> Bool {
        guard let link = fxLink(linkID) else { return false }
        let gone = Set(definitionIDs).intersection(link.definitionLeaves.map(\.id))
        guard !gone.isEmpty else { return false }
        // The picks of the cables that enter a one-input plugin of the definition go with it (@see
        // `cableChoicesOwned`): read on the members while they still hold the plugin.
        let owned = fxCableChoicesOwned(linkID: linkID, definitionIDs: gone)
        if undo { pushUndo() }
        refreshFXDefinitionStates(linkID)
        updateFXLink(linkID) { $0.plugins = Self.removingEntries(gone.union(owned), from: $0.plugins) }
        reconcileFXLinkMembers(linkID)
        return true
    }

    /// Reorders the definition: `index` is the plugin's place in the list once it has been taken out.
    @discardableResult
    func fxMovePlugin(linkID: UUID, definitionID: UUID, to index: Int, undo: Bool = true) -> Bool {
        guard let link = fxLink(linkID), let from = link.plugins.firstIndex(where: { $0.id == definitionID })
        else { return false }
        // The view's indices: the choices of cable inside the bin are not cards (they stay on their cables).
        let fromVisible = ObjectPlugin.visibleIndex(ofModelIndex: from, in: link.plugins)
        let target = min(max(0, index), ChannelPicks.visibleCount(link.plugins) - 1)
        if target == fromVisible { return false }
        if undo { pushUndo() }
        updateFXLink(linkID) { l in
            let d = l.plugins.remove(at: from)
            l.plugins.insert(d, at: ObjectPlugin.modelIndex(ofVisibleIndex: target, in: l.plugins))
        }
        reconcileFXLinkMembers(linkID)
        return true
    }

    /// The on/off of ONE plugin of the bin — every attached member's instance follows, hot.
    @discardableResult
    func fxSetPluginEnabled(linkID: UUID, definitionID: UUID, enabled: Bool, undo: Bool = true) -> Bool {
        guard let link = fxLink(linkID),
              let cur = link.definitionLeaves.first(where: { $0.id == definitionID }), cur.isEnabled != enabled,
              !cur.isGainStage   // a gain stage has no bypass of its own (@see GainStage.swift)
        else { return false }
        if undo { pushUndo() }
        updateFXLink(linkID) { $0.plugins = Self.updatingEntry(definitionID, in: $0.plugins) { $0.isEnabled = enabled } }
        reconcileFXLinkMembers(linkID, compile: false)
        return true
    }

    // MARK: The parallel blocks of a definition (format 50)

    /// The gain and/or the mute of branch `voiceIndex` of the definition's parallel block `rackID`: every
    /// attached member's block follows, HOT (no recompile — a drag of the gain must not glitch). No undo
    /// point: the gesture's (the gain box pushes one at the start of its drag, a mute flip is wrapped).
    func fxSetVoice(linkID: UUID, rackID: UUID, voiceIndex: Int, dB: Float? = nil, muted: Bool? = nil) {
        guard fxLink(linkID)?.definitionEntries.contains(where: { $0.id == rackID && $0.isRack }) == true else { return }
        updateFXLink(linkID) { l in
            if let dB { l.plugins = Self.settingVoiceGain(rackID, voiceIndex, dB, in: l.plugins) }
            if let muted { l.plugins = Self.settingVoiceMute(rackID, voiceIndex, muted, in: l.plugins) }
        }
        reconcileFXLinkMembers(linkID, compile: false)
    }

    /// Branch `voiceIndex` out of the definition's parallel block `rackID` (fewer than two left: the block is
    /// inlined, the plugins keep their instances). Every attached member follows. ONE undo point.
    @discardableResult
    func fxRemoveVoice(linkID: UUID, rackID: UUID, voiceIndex: Int, undo: Bool = true) -> Bool {
        guard let rack = fxLink(linkID)?.definitionEntries.first(where: { $0.id == rackID })?.rack,
              rack.voices.indices.contains(voiceIndex) else { return false }
        if undo { pushUndo() }
        refreshFXDefinitionStates(linkID)
        updateFXLink(linkID) { $0.plugins = Self.removingVoice(rackID, voiceIndex, in: $0.plugins) }
        reconcileFXLinkMembers(linkID)
        return true
    }

    /// The bin's COMMON on/off: off bypasses every attached member's block.
    @discardableResult
    func fxSetEnabled(linkID: UUID, enabled: Bool, undo: Bool = true) -> Bool {
        guard let link = fxLink(linkID), link.isEnabled != enabled else { return false }
        if undo { pushUndo() }
        updateFXLink(linkID) { $0.isEnabled = enabled }
        pushFXLinkOutput(linkID)
        return true
    }

    /// The common on/off of a DETACHED block — its own copy of the bin's rules. (A bin has no output
    /// section any more, format 25: a level, pan or mute is a gain stage among its plugins.)
    @discardableResult
    func fxSetLocalEnabled(hostID: UUID, blockID: UUID, enabled: Bool, undo: Bool = true) -> Bool {
        guard let chain = chainPlugins(hostID), let block = Self.findBlock(blockID, in: chain),
              let fb = block.fxBlock, fb.isDetached else { return false }
        if undo { pushUndo() }
        var out = fb.local ?? FXLinkOutput()
        out.isEnabled = enabled
        updateChainPlugins(hostID) { c in
            c = Self.updatingBlock(blockID, in: c) { $0.fxBlock?.local = out }
        }
        if let b = Self.findBlock(blockID, in: chainPlugins(hostID) ?? []) {
            pushFXBlockOutput(hostID: hostID, block: b)
        }
        isDirty = true
        return true
    }

    @discardableResult
    func renameFXLink(_ linkID: UUID, to name: String, undo: Bool = true) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let link = fxLink(linkID), !trimmed.isEmpty, link.name != trimmed else { return false }
        if undo { pushUndo() }
        // A name typed by hand is the user's for good: the bin no longer follows its object.
        updateFXLink(linkID) { $0.name = trimmed; $0.userNamed = true }
        return true
    }

    @discardableResult
    func setFXLinkColor(_ linkID: UUID, colorIndex: Int, undo: Bool = true) -> Bool {
        guard let link = fxLink(linkID), link.colorIndex != colorIndex,
              isValidPluginColorIndex(colorIndex) else { return false }
        if undo { pushUndo() }
        updateFXLink(linkID) { $0.colorIndex = colorIndex }
        return true
    }

    private func isValidPluginColorIndex(_ i: Int) -> Bool { i >= 0 && i < ObjekatPalette.plugins.count }

    // MARK: ⌘R — renaming a bin (plan_synoptic_rework B.9, N1 option A)

    /// What ⌘R renamed.
    enum RenameShortcutTarget: Equatable {
        case fxLink(UUID)       // the signal view's selection designates ONE bin: its inline field opens
        case stem(UUID)         // a stem's popover is open: the name in its header becomes a field
        case input(InputRef)    // the Inputs list holds the keyboard on ONE selected row
        case object(UUID)       // the one selected object (its field in the sound list when the list holds the keyboard)
        case objects([UUID])    // several selected objects: renamed together, numbered in time order
        case annotation(UUID)   // the one selected marker / region / comment
        case markerLane(UUID)   // the selected marker row: its label becomes a field
        case none
    }

    /// The bin the signal view's selection designates, if it designates exactly ONE: every selected
    /// card is an instance inside the same bin's block (or the block's own entry, which is what a click
    /// on the bin's header selects). A plain card, a card of another bin, or nothing: nil.
    func fxLinkDesignatedBySelection() -> UUID? {
        guard let host = selectedPluginHostID, !selectedPluginIDs.isEmpty,
              let chain = chainPlugins(host) else { return nil }
        var links = Set<UUID>()
        for id in selectedPluginIDs {
            if let fb = Self.enclosingFXBlock(of: id, in: chain)?.fxBlock ?? Self.findBlock(id, in: chain)?.fxBlock {
                links.insert(fb.linkID)
            } else {
                return nil
            }
        }
        guard links.count == 1, let only = links.first, fxLink(only) != nil else { return nil }
        return only
    }

    /// Opens the bin's inline rename field (the header's "Rename" entry and ⌘R both come here). The
    /// field commits through `renameFXLink`, which marks the name as the user's.
    func beginRenamingFXLink(_ linkID: UUID) {
        guard fxLink(linkID) != nil else { return }
        SynopticUIState.shared.renamingFXLinkID = linkID
    }

    /// ⌘R. CONTEXTUAL (@see RenameShortcutRoute for the table): the bin the signal view designates, else the
    /// stem whose popover is open, else the one selected row of the Inputs list while it holds the keyboard,
    /// else — what ⌘R has always done in the timeline — the one selected object, or the one selected marker /
    /// region / comment. A context that holds the keyboard but has nothing to rename (the Main's popover, an
    /// Inputs list with no row or several selected) renames NOTHING: it does not fall through to the object.
    /// Returns what it did (the headless scenario reads it).
    @discardableResult
    func performRenameShortcut() -> RenameShortcutTarget {
        let situation = RenameShortcutRoute.Situation<InputRef>(
            fxLink: pluginSurfaceHasKeyboard ? fxLinkDesignatedBySelection() : nil,
            fxLinkHost: selectedPluginHostID,
            openStem: openStemPopoverID,
            mainStem: mainStemID,
            inputPopupOpen: openInputStrip != nil,
            openInput: { if case .audio(let ref)? = openInputStrip { return ref } else { return nil } }(),
            openInputHost: openInputStripHost,
            inputsHoldKeyboard: KeyboardClaim.shared.owner == .inputs,
            selectedInputs: Array(selectedRecordInputs),
            selectedObject: selectedIDs.count == 1 ? selectedIDs.first : nil,
            selectedObjects: Array(selectedIDs),
            // The same shortcut for a marker's name, a region's and a comment's text: one gesture to name
            // a thing, whatever kind of thing it is. `selectedAnnotation` is nil for SEVERAL marks: there
            // is no one name to type over all of them, so ⌘R then does nothing.
            // A mixed selection (objects + comments) is the objects' business: ⌘R never reaches past
            // them to a comment.
            annotation: selectedIDs.isEmpty ? selectedAnnotation?.markerID : nil,
            // A row selected by a click on its label (@see selectedMarkerLaneID).
            markerLane: selectedMarkerLaneID)
        switch RenameShortcutRoute.route(situation) {
        case .fxLink(let link):
            beginRenamingFXLink(link)
            return .fxLink(link)
        case .stem(let id):
            renamingStemID = id
            return .stem(id)
        case .input(let ref):
            renamingInput = ref
            return .input(ref)
        case .object(let id):
            // The sound list holding the keyboard: the name is typed in ITS row, where the hand is.
            if KeyboardClaim.shared.owner == .soundList { renamingListID = id } else { renamingID = id }
            return .object(id)
        case .objects(let ids):
            presentRenameMany(ids)
            return .objects(ids)
        case .annotation(let id):
            renamingID = id
            return .annotation(id)
        case .markerLane(let id):
            renamingID = id
            return .markerLane(id)
        case .none:
            return .none
        }
    }

    // MARK: Redirecting the gestures aimed at a member's instance

    /// The bin and the definition plugin an ATTACHED member's instance stands for; nil for anything
    /// else (a plain plugin, a detached block's copy). A gesture aimed at such an instance is a
    /// gesture on the DEFINITION — the instance itself is never edited on its own.
    func fxDefinition(ofInstance pluginID: UUID, on hostID: UUID) -> (linkID: UUID, definitionID: UUID)? {
        guard let chain = chainPlugins(hostID),
              let block = Self.enclosingFXBlock(of: pluginID, in: chain),
              let fb = block.fxBlock, !fb.isDetached,
              let inst = ObjectPlugin.allEntries(fb.plugins).first(where: { $0.id == pluginID }),
              let g = inst.linkGroupID else { return nil }
        return (fb.linkID, g)
    }

    /// The bin and the definition's parallel block an ATTACHED member's parallel block stands for, when the
    /// series `location` is one of its branches (format 50): a gesture aimed at such a branch is a gesture
    /// on the definition. nil for any other series.
    func fxDefinitionRack(of location: SeriesLocation, on hostID: UUID)
        -> (linkID: UUID, rackID: UUID, voiceIndex: Int)? {
        guard case .voice(let rackID, let vi) = location,
              let def = fxDefinition(ofInstance: rackID, on: hostID) else { return nil }
        return (def.linkID, def.definitionID, vi)
    }

    /// The bin and the series of its DEFINITION that the series `location` of an attached member stands for:
    /// the block's own series → the definition's root; a branch of one of its parallel blocks → that branch
    /// of the definition (format 50). nil for any other series (a plain one, a detached block's).
    func fxDefinitionSeries(of location: SeriesLocation, on hostID: UUID)
        -> (linkID: UUID, series: SeriesLocation)? {
        if case .block(let blockID) = location, let chain = chainPlugins(hostID),
           let fb = Self.findBlock(blockID, in: chain)?.fxBlock, !fb.isDetached { return (fb.linkID, .root) }
        if let r = fxDefinitionRack(of: location, on: hostID) {
            return (r.linkID, .voice(blockID: r.rackID, voiceIndex: r.voiceIndex))
        }
        return nil
    }

    /// Moves the definition entry `definitionID` to the series `series` of the definition, at the VIEW index
    /// `index` read BEFORE it is taken out (the same branch, another branch, the root): a reorder of the bin,
    /// every attached member following, their instances kept. A parallel block left with fewer than two
    /// branches is not touched (branches go explicitly, never because they emptied). ONE undo point.
    @discardableResult
    func fxMoveEntry(linkID: UUID, definitionID: UUID, to series: SeriesLocation, at index: Int,
                     undo: Bool = true) -> Bool {
        guard let link = fxLink(linkID),
              let entry = link.definitionEntries.first(where: { $0.id == definitionID }),
              let (srcLoc, srcIdx) = Self.locate(definitionID, in: link.plugins),
              Self.seriesEntries(series, in: link.plugins) != nil else { return false }
        // A parallel block does not go inside itself.
        if case .voice(let rackID, _) = series,
           rackID == definitionID || ObjectPlugin.allEntries([entry]).contains(where: { $0.id == rackID }) { return false }
        var target = index
        if srcLoc == series && srcIdx < index { target = index - 1 }
        if srcLoc == series && target == srcIdx { return false }   // no movement
        if undo { pushUndo() }
        refreshFXDefinitionStates(linkID)
        updateFXLink(linkID) { l in
            let rest = Self.removingEntries([definitionID], from: l.plugins)
            let count = ChannelPicks.visibleCount(Self.seriesEntries(series, in: rest) ?? [])
            l.plugins = Self.inserting(entry, into: series, at: min(max(0, target), count), plugins: rest)
        }
        reconcileFXLinkMembers(linkID)
        return true
    }

    /// A parallel branch made INSIDE a bin, for every member (format 50): `run` names definition entries of
    /// the definition's series `series` (@see branching). ONE undo point. false = refused, nothing changed.
    @discardableResult
    func fxBranch(linkID: UUID, run: [UUID], at series: SeriesLocation, insertIndex: Int,
                  undo: Bool = true) -> Bool {
        guard let link = fxLink(linkID),
              let next = Self.branching(run: run, at: series, insertIndex: insertIndex, in: link.plugins)
        else { return false }
        if undo { pushUndo() }
        refreshFXDefinitionStates(linkID)
        updateFXLink(linkID) { $0.plugins = next }
        reconcileFXLinkMembers(linkID)
        return true
    }
}
