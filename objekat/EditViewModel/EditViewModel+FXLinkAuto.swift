import Foundation

// MARK: - FX links — the AUTOMATIC creation (a copy of plain plugins joins a bin)
//
// `copiedPlugins(of:)` is the one door every automatic copy of an object's chain goes through: a
// cut / split, `makeCopy`, ⌥-copy, a paste, a duplicate, an overlap's fragments. It used to write a
// `linkGroupID` on the plain plugins of the ORIGINAL and hand the copy the same group. It now makes a
// BIN instead (an `FXLink`): the copy receives a block of it, and the original is to receive one too.
//
// WHY THE ORIGINAL IS NOT CONVERTED ON THE SPOT. The callers of `copiedPlugins` do not agree on what
// the original is when it comes back: some re-read it from the model afterwards (an aux, a MIDI clip),
// others write back a value they took BEFORE the call (a clip that is the child of a group, the left
// halves of a detached sub-tree), so a conversion made in the model at that instant would be crushed
// by the stale value the caller lays down a few lines later — and the engine, compiled from the
// converted chain, would disagree with a model that no longer says so. So the conversion is
// DEFERRED and idempotent:
//
//   • `copiedPlugins` only REGISTERS the intention (`fxPendingSources[objectID]`: which entries of that
//     object — plain plugins and parallel blocks, whole — stand for which definition entries of which bin);
//   • `adoptPendingFXSources()` applies it to whatever the model holds by then — at the top of
//     `rewireLinkGroups()` (which every path that adds the copy to the engine goes through) — and
//     `syncPlugins` applies it to the object it is compiling BY VALUE. Applying it twice, or to a
//     chain that already holds the block, changes nothing;
//   • it dies with the gesture: cleared by `pushUndo` (a new gesture), by an undo/redo (which restores
//     plain plugins with the very same ids — adopting them again would undo the undo), by a new
//     project and by a load.
//
// The mirror needs no synchronisation code of its own: an instance of a bin's plugin carries
// `linkGroupID == the definition plugin's id`, which is what `rewireLinkGroups` already turns into an
// engine mirror.

/// What `copiedPlugins` promised for one run of one object: the bin, the run's top-level entries (ids of
/// the original's chain, in chain order) and, for EVERY entry of the run at any depth — a parallel block
/// and what its branches hold (format 50) — the definition entry it stands for.
struct FXPendingSource {
    var linkID: UUID
    var top: [UUID]
    var defByOrig: [UUID: UUID]
}

extension EditViewModel {

    // MARK: Building a definition from a run (shared by the automatic and the explicit creation)

    /// The definition entries of `run` (plain plugins and eligible parallel blocks, @see isFXLinkEligible):
    /// fresh ids, the same SHAPE, each leaf born from `states` (its live state, or its own). `defByOrig`
    /// receives the definition id of every entry, at any depth.
    static func fxDefinitionEntries(_ run: [ObjectPlugin], states: [UUID: String?],
                                    defByOrig: inout [UUID: UUID]) -> [ObjectPlugin] {
        var out: [ObjectPlugin] = []
        for p in run {
            let d: ObjectPlugin
            if let rack = p.rack {
                var voices: [[ObjectPlugin]] = []
                for v in rack.voices { voices.append(fxDefinitionEntries(v, states: states, defByOrig: &defByOrig)) }
                d = ObjectPlugin(id: UUID(), name: p.name, manufacturer: "", identifier: "", formatName: "",
                                 isEnabled: p.isEnabled,
                                 rack: PluginRack(voices: voices, wetDb: rack.wetDb, voiceMutes: rack.voiceMutes),
                                 colorIndex: p.colorIndex, monoFold: nil)
            } else if p.isChannelPick {
                // A channel choice on a cable of a branch: a choice of the definition (the choice IS the mode).
                var q = p.copiedChannelPick()
                q.linkGroupID = nil
                q.detachedLinkGroupID = nil
                d = q
            } else {
                d = ObjectPlugin(id: UUID(), name: p.name, manufacturer: p.manufacturer,
                                 identifier: p.identifier, formatName: p.formatName,
                                 isEnabled: p.isEnabled, stateXML: states[p.id] ?? p.stateXML,
                                 colorIndex: p.colorIndex, sidechain: p.sidechain,
                                 monoFold: p.monoFold).withTrims(of: p)
            }
            defByOrig[p.id] = d.id
            out.append(d)
        }
        return out
    }

    /// The instances of `run` in bin `link`, entry for entry (`defByOrig` names each one's definition):
    /// `fresh` = a COPY (new ids, a new instance per leaf), otherwise the run's entries THEMSELVES (same
    /// ids: a live AudioUnit is never reloaded) joined to the definition. A parallel block's carrier keeps
    /// the definition's branch gains and mutes. nil when an entry has no definition any more.
    static func fxInstanceEntries(_ run: [ObjectPlugin], link: FXLink, defByOrig: [UUID: UUID],
                                  states: [UUID: String?], fresh: Bool) -> [ObjectPlugin]? {
        let defs = Dictionary(link.definitionEntries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func build(_ series: [ObjectPlugin]) -> [ObjectPlugin]? {
            var out: [ObjectPlugin] = []
            for p in series {
                guard let defID = defByOrig[p.id], let d = defs[defID] else { return nil }
                if let rack = p.rack {
                    guard let drack = d.rack, drack.voices.count == rack.voices.count else { return nil }
                    var voices: [[ObjectPlugin]] = []
                    for v in rack.voices {
                        guard let iv = build(v) else { return nil }
                        voices.append(iv)
                    }
                    var q = p
                    if fresh { q.id = UUID() }
                    q.linkGroupID = d.id
                    q.detachedLinkGroupID = nil
                    q.isEnabled = d.isEnabled
                    q.rack = PluginRack(voices: voices, wetDb: drack.wetDb, voiceMutes: drack.voiceMutes)
                    out.append(q)
                } else if p.isChannelPick {
                    // A channel choice of a branch: its instance names the definition's (an id of its own when copied).
                    var q = fresh ? p.copiedChannelPick() : p
                    q.linkGroupID = d.id
                    q.detachedLinkGroupID = nil
                    q.channelPick = d.channelPick
                    out.append(q)
                } else if fresh {
                    out.append(ObjectPlugin(id: UUID(), name: p.name, manufacturer: p.manufacturer,
                                            identifier: p.identifier, formatName: p.formatName,
                                            isEnabled: d.isEnabled, stateXML: states[p.id] ?? p.stateXML,
                                            linkGroupID: defID, colorIndex: p.colorIndex,
                                            sidechain: p.sidechain,
                                            monoFold: p.monoFold).withTrims(of: p))
                } else {
                    var q = p
                    if let s = states[p.id] { q.stateXML = s }
                    q.linkGroupID = d.id
                    q.detachedLinkGroupID = nil
                    q.isEnabled = d.isEnabled
                    out.append(q)
                }
            }
            return out
        }
        return build(run)
    }

    // MARK: Creating the bin for a copied run

    /// Makes (or finds again) the bin of one run of `object` — plain plugins and the parallel blocks among
    /// them, WHOLE (format 50: a chain that branches is linked branches included) — and returns the block
    /// the COPY carries. `state` reads a plugin's live state (and records it for the write-back).
    func copiedRun(_ run: [ObjectPlugin], of object: SoundObject,
                   state: (ObjectPlugin) -> String?) -> ObjectPlugin {
        let top = run.map(\.id)
        // A fragment (@see `fragmentsKeepPlugins`) holds the original's plugins under an id of its own: the bin is made
        // with the original, if it is still there.
        var object = object
        if find(id: object.id) == nil, let leaf = Self.flattenLeaves(run).first,
           let ref = allPluginRefs().first(where: { $0.plugin.id == leaf.id }), let original = find(id: ref.objectID) {
            object = original
        }
        // Read once per plugin: the live state comes off the engine.
        let states = Dictionary(Self.flattenLeaves(run).map { ($0.id, state($0)) },
                                uniquingKeysWith: { a, _ in a })
        // The same run copied twice in one gesture (a plain clip cut in three, an overlap resolved
        // on both sides) joins ONE bin — the second copy is a member like the first.
        let known = fxPendingSources[object.id]?.first { $0.top == top }
        var link: FXLink
        var defByOrig: [UUID: UUID] = [:]
        if let known, let existing = fxLink(known.linkID) {
            link = existing
            defByOrig = known.defByOrig
        } else {
            let defs = Self.fxDefinitionEntries(run, states: states, defByOrig: &defByOrig)
            // Named after the object it was copied FROM (the original: `object`), and following it.
            // `object.displayName`, not only the model's reading: a cut group is no longer in `items`.
            link = makeFXLink(name: nil, source: object.id, sourceName: object.displayName, plugins: defs)
            fxLinks.append(link)
            fxPendingSources[object.id, default: []].append(
                FXPendingSource(linkID: link.id, top: top, defByOrig: defByOrig))
        }
        let instances = Self.fxInstanceEntries(run, link: link, defByOrig: defByOrig,
                                               states: states, fresh: true) ?? []
        return FXLink.blockEntry(linkID: link.id, name: link.name, instances: instances)
    }

    // MARK: Adopting the original

    /// `plugins` with the pending runs of `objectID` turned into their block, or nil when none applies
    /// (nothing pending, the entries are no longer there as plain entries, or already adopted). The
    /// instances are the ORIGINAL entries themselves (same ids: a live AudioUnit is never reloaded),
    /// joined to the bin's definition — a parallel block with everything its branches hold.
    func fxAdopting(_ plugins: [ObjectPlugin], for objectID: UUID) -> [ObjectPlugin]? {
        guard let pending = fxPendingSources[objectID], !pending.isEmpty else { return nil }
        var chain = plugins
        var changed = false
        for src in pending {
            guard let link = fxLink(src.linkID) else { continue }
            let want = Set(src.top)
            let found = chain.enumerated().filter { want.contains($0.element.id) }
            guard found.count == want.count,
                  found.allSatisfy({ Self.isFXLinkEligible($0.element) }) else { continue }
            let ordered = src.top.compactMap { id in chain.first { $0.id == id } }
            guard ObjectPlugin.allEntries(ordered).allSatisfy({ src.defByOrig[$0.id] != nil }),
                  let instances = Self.fxInstanceEntries(ordered, link: link, defByOrig: src.defByOrig,
                                                         states: [:], fresh: false),
                  instances.count == want.count else { continue }
            let firstIndex = found.map(\.offset).min()!
            let block = FXLink.blockEntry(linkID: link.id, name: link.name, instances: instances)
            var out: [ObjectPlugin] = []
            for (i, p) in chain.enumerated() {
                if i == firstIndex { out.append(block) }
                if !want.contains(p.id) { out.append(p) }
            }
            chain = out
            changed = true
        }
        return changed ? chain : nil
    }

    /// Applies every pending adoption to the objects the model holds NOW, and recompiles what moved.
    /// Idempotent. An entry whose object is not in the model is kept — it may still arrive, or be
    /// compiled by value (`syncPlugins`) — until the gesture ends (@see the head of this file).
    func adoptPendingFXSources() {
        guard !fxPendingSources.isEmpty else { return }
        var recompile: [UUID] = []
        for id in Array(fxPendingSources.keys) {
            guard let chain = chainPlugins(id), let adopted = fxAdopting(chain, for: id) else { continue }
            updateChainPlugins(id) { $0 = adopted }
            recompile.append(id)
        }
        for id in recompile { compileRack(objectID: id) }
        if !recompile.isEmpty { isDirty = true }
    }

    /// Forgets the pending adoptions: the gesture that made them is over.
    func clearPendingFXSources() {
        if !fxPendingSources.isEmpty { fxPendingSources = [:] }
    }
}
