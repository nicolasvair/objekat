import AppKit
import AVFoundation

// The BAKE machinery shared by everything that renders a sub-tree into a wave: creating a sound
// object (`consolidate`), closing an edit (`closeConsolidate`) and the headless re-bake of a
// definition (`rebakeConsolidateInBackground`). Nothing here knows about consolidated objects — these are
// primitives: the render span, a deep copy with fresh ids, realigning a restored sub-tree
// onto a placement, naming a file, a lock during a render.
// @see EditViewModel+Consolidate

extension EditViewModel {

    // MARK: - Span and duration

    /// The ABSOLUTE time span actually taken up by a group and its whole sub-tree
    /// (children, sub-groups, auxes), the group's bounds included. Used to render ALL the content
    /// (not just the window) → the baked clip can reveal the tail/the pre-window by trimming.
    func bakeRenderRange(_ group: SoundObject) -> (start: Double, end: Double) {
        group.bakeSpan   // pure model code, @see SoundObject.bakeSpan (ConsolidateContentRoot.swift)
    }

    /// The real duration (in seconds) of an audio file, or nil if it cannot be read.
    func audioFileDuration(_ url: URL) -> Double? {
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        let sr = f.fileFormat.sampleRate
        return sr > 0 ? Double(f.length) / sr : nil
    }

    // MARK: - A deep copy with fresh ids

    /// A deep copy of a sub-tree with FRESH ids everywhere (objects + plugins), remapping
    /// the internal references: sends pointing at an aux OF the sub-tree, and FX link bins. Two
    /// instances taken from the same sidecar thus produce independent sub-trees, openable
    /// separately with no id collision. Used to open a consolidated object, to detach an
    /// instance, to lay a live mirror, and for the headless re-bake of a definition (which
    /// instantiates a sub-tree in the engine with no collision with the timeline).
    func deepFreshCopy(_ root: SoundObject) -> SoundObject {
        var idMap: [UUID: UUID] = [:]
        func collectIDs(_ o: SoundObject) {
            idMap[o.id] = UUID()
            if case .group(let ch, _) = o.kind { ch.forEach(collectIDs) }
        }
        collectIDs(root)

        // A sidechain key naming an object OF the sub-tree follows it to its fresh id; one naming
        // something outside keeps its source (the same project). @see SidechainSource
        func freshSidechain(_ sc: SidechainSource?) -> SidechainSource? {
            guard var sc else { return nil }
            if let mapped = idMap[sc.sourceID] { sc.sourceID = mapped }
            return sc
        }

        // FX links (bins of shared plugins): the copy gets NEW bins — two sub-trees taken from one
        // sidecar must not share a bin. A bin is recreated
        // from what its ATTACHED blocks hold (their instances give the definition, the block's own
        // `local` — frozen by `encodedConsolidateSidecar` — or the live registry gives its output
        // section), once per source bin. Detached blocks stay detached, and name the new bin if there
        // is one. Registered at the end, so that the registry is never touched half-way.
        var fxLinkIDMap: [UUID: UUID] = [:]
        var fxDefMap: [UUID: UUID] = [:]
        var createdFXLinks: [UUID: FXLink] = [:]
        func freshFXLinkID(_ old: UUID) -> UUID {
            if let n = fxLinkIDMap[old] { return n }
            let n = UUID(); fxLinkIDMap[old] = n; return n
        }
        func freshFXDef(_ old: UUID) -> UUID {
            if let n = fxDefMap[old] { return n }
            let n = UUID(); fxDefMap[old] = n; return n
        }
        func freshBlock(_ p: ObjectPlugin, _ fb: FXLinkBlock) -> ObjectPlugin {
            var nb = fb
            nb.linkID = freshFXLinkID(fb.linkID)
            if !fb.isDetached {
                let out = fb.local ?? fxLink(fb.linkID)?.output ?? FXLinkOutput()
                nb.local = nil
                if createdFXLinks[nb.linkID] == nil {
                    func definitionEntries(_ series: [ObjectPlugin]) -> [ObjectPlugin] {
                                      series.compactMap { inst in
                                          guard let g = inst.linkGroupID else { return nil }
                                          // A parallel block of the bin (format 50) is one of the definition too.
                                          if let rack = inst.rack {
                                              var d = inst
                                              d.id = freshFXDef(g)
                                              d.linkGroupID = nil
                                              d.detachedLinkGroupID = nil
                                              d.rack?.voices = rack.voices.map { definitionEntries($0) }
                                              return d
                                          }
                                          // A channel choice of the block is a choice of the definition too.
                                          if inst.isChannelPick {
                                              var d = inst
                                              d.id = freshFXDef(g)
                                              d.linkGroupID = nil
                                              d.detachedLinkGroupID = nil
                                              return d
                                          }
                                          return ObjectPlugin(id: freshFXDef(g), name: inst.name,
                                                              manufacturer: inst.manufacturer,
                                                              identifier: inst.identifier,
                                                              formatName: inst.formatName,
                                                              isEnabled: inst.isEnabled,
                                                              stateXML: inst.stateXML,
                                                              colorIndex: inst.colorIndex,
                                                              sidechain: freshSidechain(inst.sidechain),
                                                              monoFold: inst.monoFold).withTrims(of: inst)
                                      }
                    }
                    let reg = fxLink(fb.linkID)
                    var link = FXLink(id: nb.linkID, name: reg?.name ?? p.name,
                                      colorIndex: reg?.colorIndex,
                                      plugins: definitionEntries(fb.plugins))
                    link.output = out
                    // The naming rule travels (plan_synoptic_rework B.0.6): a name typed by hand stays the
                    // user's; the object the bin follows is followed in the copy (its fresh id when it is
                    // of the sub-tree, the same object otherwise — the same project, as a sidechain key).
                    link.userNamed = reg?.userNamed ?? false
                    link.nameSourceID = reg?.nameSourceID.map { idMap[$0] ?? $0 }
                    createdFXLinks[nb.linkID] = link
                }
            }
            nb.plugins = ObjectPlugin.mappingAllEntries(fb.plugins) { inst in
                var q = inst
                q.id = UUID()
                q.linkGroupID = inst.linkGroupID.map(freshFXDef)
                q.detachedLinkGroupID = inst.detachedLinkGroupID.map(freshFXDef)
                q.sidechain = freshSidechain(inst.sidechain)
                return q
            }
            var np = p
            np.id = UUID()
            np.fxBlock = nb
            return np
        }

        // Recursive: it preserves the parallel blocks (a rack carrier re-clones its voices) — otherwise
        // the restoration flattens/loses the parallel structure. Ids regenerated on the leaves.
        func freshPlugins(_ plugins: [ObjectPlugin]) -> [ObjectPlugin] {
            plugins.map { p in
                if let m = p.sendMarker {
                    // A fresh id; an aux internal to the sub-tree follows it to its copy (as the send does).
                    return ObjectPlugin.makeSendMarker(for: idMap[m.auxID] ?? m.auxID)
                }
                // A channel choice on a cable: the copy gets one of its own (the id is the engine's key).
                if p.isChannelPick { return p.copiedChannelPick() }
                if let fb = p.fxBlock { return freshBlock(p, fb) }
                if let rack = p.rack {
                    return ObjectPlugin(id: UUID(), name: p.name, manufacturer: p.manufacturer,
                                        identifier: p.identifier, formatName: p.formatName,
                                        isEnabled: p.isEnabled,
                                        rack: PluginRack(voices: rack.voices.map { freshPlugins($0) },
                                                         wetDb: rack.wetDb,
                                                         voiceMutes: rack.voiceMutes,
                                                         instrumentSlots: rack.instrumentSlots),
                                                         monoFold: p.monoFold).withTrims(of: p)
                }
                return ObjectPlugin(id: UUID(), name: p.name, manufacturer: p.manufacturer,
                                    identifier: p.identifier, formatName: p.formatName,
                                    isEnabled: p.isEnabled, stateXML: p.stateXML,
                                    colorIndex: p.colorIndex,
                                    sidechain: freshSidechain(p.sidechain),
                                    monoFold: p.monoFold).withTrims(of: p)
            }
        }

        func rebuild(_ o: SoundObject) -> SoundObject {
            var n = o
            n.id = idMap[o.id] ?? UUID()
            // A group's notes get fresh identities too: two sub-trees taken from one sidecar (an
            // opening and its live mirrors) must not carry two comments with the same id.
            n.comments = o.comments.withFreshIDs
            n.plugins = freshPlugins(o.plugins)
            n.instruments = freshPlugins(o.instruments)   // fresh instrument ids (MIDI clips)
            n.sends = o.sends.map { s in
                var ns = s
                if let mapped = idMap[s.auxID] { ns.auxID = mapped }  // an aux internal to the sub-tree
                // The plugins the send CARRIES (INC 3) are copies like the chain's: fresh ids, fresh
                // link groups — a by-value copy would give two sub-trees the same plugin ids.
                ns.plugins = SendChain.sanitised(freshPlugins(SendChain.sanitised(s.plugins)))
                return ns
            }
            // The curves name their targets BY IDENTIFIER: a plugin that has just changed
            // id, an aux that has just been copied. Without this remapping, the automation of a shared
            // object pointed, on the second copy, at plugins that are no longer its own —
            // silent, and impossible to reattach. The same positional pairing of the leaves as
            // `derivedCopy` (cloning only reshuffles the ids, the structure is preserved);
            // what does not pair up is dropped rather than kept dangling.
            var pluginRemap = SoundObject.pluginIDRemap(from: o.plugins, to: n.plugins)
            pluginRemap.merge(SoundObject.pluginIDRemap(from: o.instruments, to: n.instruments)) { a, _ in a }
            // The third root, paired by POSITION (the aux of a send may itself have been remapped).
            for (a, b) in zip(o.sends, n.sends) where a.plugins.count == b.plugins.count {
                for (x, y) in zip(a.plugins, b.plugins) { pluginRemap[x.id] = y.id }
            }
            n.automation = o.automation.compactMap { lane in
                guard let ref = SoundObject.remapping(lane.param, with: pluginRemap) else { return nil }
                return AutomationLane(param: ref.remappingAux(using: idMap), points: lane.points)
            }
            n.automationTouchOrder = o.automationTouchOrder.compactMap {
                SoundObject.remapping($0, with: pluginRemap)?.remappingAux(using: idMap)
            }
            if case .group(let ch, let e) = o.kind {
                n.kind = .group(children: ch.map(rebuild), isExpanded: e)
            }
            // NOTES also have a project identity (selection / editing resolved by id
            // across every clip): two sub-trees taken from the same sidecar must carry
            // distinct notes. @see EditViewModel.freshNoteIDs
            // A take keeps the capture it was looking at, when this project still holds it.
            let classic = absorbingMidiSequence(o)
            if case .midiClip(let notes, let len) = classic.kind {
                n.kind = .midiClip(notes: Self.freshNoteIDs(notes), lengthBeats: len)
                n.midiExpressions = classic.midiExpressions
                n.mpe = classic.mpe
                n.midiSequence = nil     // taken from a sidecar: the sequence it named is not this project's to follow
            }
            return n
        }
        let rebuilt = rebuild(root)
        fxLinks += createdFXLinks.values
        return rebuilt
    }

    // MARK: - Naming, alert, lock

    /// A safe (alphanumeric) file name derived from an object's name, to christen a baked wave.
    func bakeSafeName(_ s: String) -> String {
        let comp = (s as NSString).lastPathComponent
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        return comp.isEmpty ? "Objet" : comp.joined(separator: "_")
    }

    /// An alert of the "render" family. The body delegates to `notify`: the dialogue policy
    /// applies, and under external driving the message is JOURNALLED instead of blocking the
    /// main loop on a click nobody will make. See EditViewModel+Dialogs.
    func bakeAlert(_ title: String, _ info: String) {
        notify(title, info)
    }

    /// True if a bake (a background render) of this object is under way. A soft lock: the sub-tree stays
    /// live and playable, but creating/opening/detaching/dissolving are blocked for the length of the
    /// render. @see EditViewModel.bakingIDs
    func isBaking(_ id: UUID) -> Bool { bakingIDs.contains(id) }
}
