import Foundation
import AppKit
import SwiftUI

struct PluginScanProgress: Equatable {
    var name: String
    var done: Int
    var total: Int
}

extension EditViewModel {

    // MARK: - Plugins absent from the machine (before opening baked content)

    /// The display names ("Name [FORMAT]") of the plugins referenced by `objects` and their WHOLE
    /// sub-tree — FX chains, parallel blocks, the virtual instruments of MIDI clips — that are
    /// not installed here. An EMPTY catalogue excuses nothing: no plugin scanned = no
    /// plugin available, so everything the content asks for is missing (user decision, 2026-08-08).
    func missingPluginNames(in objects: [SoundObject]) -> [String] {
        let installed = Set(availablePlugins.map { "\($0.formatName)\u{1}\($0.identifier)" })
        var refs: [ObjectPlugin] = []
        for o in objects { Self.collectPluginRefs(in: o, into: &refs) }
        var seen: Set<String> = []
        var out: [String] = []
        for p in refs where !p.isBuiltIn {   // the Tracktion built-ins are always available
            let key = "\(p.formatName)\u{1}\(p.identifier)"
            guard !installed.contains(key), seen.insert(key).inserted else { continue }
            out.append("\(p.name) [\(p.formatLabel)]")
        }
        return out
    }

    /// Asks for confirmation before opening one or more baked contents with missing
    /// plugins: closing it renders the sound again, WITHOUT those effects, over the render that had them
    /// (the plugins themselves stay in the content, M-PLG-12). ONE single alert for the whole
    /// batch. Returns true if we can carry on; asks nothing if nothing is missing.
    func confirmMissingPluginsBeforeOpening(_ subtrees: [SoundObject], what: String) -> Bool {
        let missing = missingPluginNames(in: subtrees)
        guard !missing.isEmpty else { return true }
        return confirm(L("plugins.missing.title"),
                       L("plugins.missing.onBake.info", what,
                         missing.map { "• \($0)" }.joined(separator: "\n")),
                       yes: L("plugins.missing.openAnyway"),
                       no: L("common.cancel"), api: "missing_plugins")
    }

    /// Convenience: a single content.
    func confirmMissingPluginsBeforeOpening(_ subtree: SoundObject, what: String) -> Bool {
        confirmMissingPluginsBeforeOpening([subtree], what: what)
    }

    /// Flattens a sub-tree's plugins: the object's FX chain + instruments, the branches of the parallel
    /// blocks, then recursion into a group's children.
    private static func collectPluginRefs(in object: SoundObject, into out: inout [ObjectPlugin]) {
        collectPluginRefs(object.plugins, into: &out)
        collectPluginRefs(object.instruments, into: &out)
        collectPluginRefs(SendChain.sendPlugins(of: object), into: &out)   // the third root (INC 3)
        if let ara = object.araSource { out.append(ara.plugin) }   // Melodyne missing ⇒ the object plays dry
        if case .group(let children, _) = object.kind {
            for c in children { collectPluginRefs(in: c, into: &out) }
        }
    }

    private static func collectPluginRefs(_ plugins: [ObjectPlugin], into out: inout [ObjectPlugin]) {
        for p in plugins {
            if p.isContainer {
                for v in p.childSeries { collectPluginRefs(v, into: &out) }
            } else {
                out.append(p)
            }
        }
    }

    // MARK: - An FX chain host (a timeline object OR a stem/master bus) — INC 2
    //
    // The whole FX pipeline (synoptic rack, chain gains, link, meters) is keyed by UUID on the
    // engine side (userPluginListForKey:). A stem (or the Main) exposes a `pluginList` resolvable by its
    // key → the pipeline is reused as it is. These primitives read/write the host's FX chain,
    // whether the host is a SoundObject (storage = obj.plugins) or a bus (storage = stem.plugins).

    /// The stem's index if `hostID` names a bus (a stem or the Main), otherwise nil (= a timeline object).
    func stemIndex(_ hostID: UUID) -> Int? {
        stems.firstIndex(where: { $0.id == hostID })
    }

    /// True if `hostID` names a bus (a stem or the Main) rather than a timeline object.
    func isStemHost(_ hostID: UUID) -> Bool { stemIndex(hostID) != nil }

    /// The host's plugins (its FX chain). nil if the host does not exist.
    /// A send's mini-chain is a host too (INC 3, @see EditViewModel+SendChain): its plugins.
    func chainPlugins(_ hostID: UUID) -> [ObjectPlugin]? {
        if let i = stemIndex(hostID) { return stems[i].plugins }
        // A PICTURE (an imported video's image) has no chain: nil is "no such host", which is the answer
        // every door that would put a plugin on it (add, drop, transfer, paste) already refuses on.
        if let o = find(id: hostID) { return o.isPicture ? nil : o.plugins }
        if let chain = inputChainPlugins(hostID) { return chain }       // an input's chain (E9)
        if let k = sendChainKey(hostID) { return sendEntry(from: k.sender, to: k.aux)?.plugins }
        return nil
    }

    /// Mutates the host's FX chain (object, bus or send). Returns true if the host exists.
    /// A send's mini-chain is written through its SENDER and sanitised (leaves only).
    @discardableResult
    func updateChainPlugins(_ hostID: UUID, _ f: (inout [ObjectPlugin]) -> Void) -> Bool {
        if let i = stemIndex(hostID) {
            f(&stems[i].plugins)
            Self.settlingChannelPicks(&stems[i].plugins)
            isDirty = true
            return true
        }
        if find(id: hostID) == nil, isInputHost(hostID) { return updateInputChainPlugins(hostID, f) }
        if find(id: hostID) == nil, let k = sendChainKey(hostID) {
            var written = false
            update(id: k.sender) { o in
                guard let i = o.sends.firstIndex(where: { $0.auxID == k.aux }) else { return }
                var plugins = o.sends[i].plugins
                f(&plugins)
                o.sends[i].plugins = SendChain.sanitised(plugins)
                written = true
            }
            return written
        }
        if find(id: hostID)?.isPicture == true { return false }
        return update(id: hostID) { f(&$0.plugins); Self.settlingChannelPicks(&$0.plugins) }
    }

    /// Every edit of a chain goes through here, so the cable picks are put back in order once it is done:
    /// at most one per cable (a card removed between two chosen cables: the upstream one wins) and ahead of
    /// the send markers of its gap. Idempotent, and a chain with no pick is not touched at all.
    static func settlingChannelPicks(_ plugins: inout [ObjectPlugin]) {
        guard ChannelPicks.containsPick(in: plugins) else { return }
        let settled = ChannelPicks.sanitised(plugins)
        if settled != plugins { plugins = settled }
    }

    // MARK: - Plugins

    func loadCachedPlugins() {
        guard let engine else { return }
        availablePlugins = (engine.availablePlugins() as? [[String: Any]] ?? []).compactMap { d in
            Self.availablePlugin(from: d)
        }
        if !availablePlugins.isEmpty {
            NSLog("[OBJ] \(availablePlugins.count) plugins loaded from the cache")
        }
    }

    /// Parses an entry of the engine catalogue (a heterogeneous dict) into an `AvailablePlugin`.
    private static func availablePlugin(from d: [String: Any]) -> AvailablePlugin? {
        guard let name = d["name"] as? String, let manufacturer = d["manufacturer"] as? String,
              let identifier = d["identifier"] as? String, let format = d["format"] as? String
        else { return nil }
        let isInstrument = (d["isInstrument"] as? NSNumber)?.boolValue ?? false
        let isARA = (d["isARA"] as? NSNumber)?.boolValue ?? false
        return AvailablePlugin(name: name, manufacturer: manufacturer,
                               identifier: identifier, formatName: format,
                               isInstrument: isInstrument, isARA: isARA)
    }

    func rescanPlugins() {
        engine?.clearPluginCache()
        scanPlugins()
    }

    func diagnosticScanPlugins() {
        engine?.diagnosticScanPlugins()
    }

    func diagnosePlugin(objectID: UUID, pluginID: UUID) {
        guard let obj = find(id: objectID),
              let plug = obj.plugins.first(where: { $0.id == pluginID })
        else { return }
        engine?.diagnosePlugin(plug.identifier, format: plug.formatName, name: plug.name)
    }

    func diagnosticPluginStates(objectID: UUID) {
        func log(_ msg: String) { print("[DIAG] \(msg)") }
        guard let obj = find(id: objectID) else {
            log("diagnosticPluginStates: object \(objectID.uuidString) not found")
            return
        }
        let plugins = obj.plugins
        let label = obj.label ?? objectID.uuidString
        log("── Plugin state of object \(label) ──")
        log("\(plugins.count) plugin(s) in the Swift model")
        for (i, plug) in plugins.enumerated() {
            let state = pluginInstanceState(pluginID: plug.id)
            let stateLabel = ["?", "loading", "READY", "ERROR"][min(state, 3)]
            let err = pluginLoadError(pluginID: plug.id).map { " — '\($0)'" } ?? ""
            log("  [\(i)] \(plug.name) [\(plug.formatName)] id=\(plug.id.uuidString.prefix(8)) state=\(stateLabel)\(err)")
            if state == 3 && plug.formatName == "VST3" {
                engine?.diagnosVST3Load(plug.identifier)
            }
        }
        if plugins.isEmpty { log("  (no plugin on this object)") }
        log("─────────────────────────────────────")
    }

    func scanPlugins() {
        guard let engine, !isScanning else { return }
        isScanning = true
        engine.scanPlugins(progress: { [weak self] name, done, total in
            guard let self, self.isScanning else { return }
            self.scanProgress = PluginScanProgress(name: name, done: done, total: total)
        }) { [weak self] list in
            let plugins = (list as? [[String: Any]] ?? []).compactMap { d in
                Self.availablePlugin(from: d)
            }
            DispatchQueue.main.async { [weak self] in
                self?.availablePlugins = plugins
                self?.isScanning = false
                self?.retryAbsentPlugins()
            }
        }
    }

    // MARK: - The rack compiler (step 2): model → engine
    //
    // The source of truth = the `[ObjectPlugin]` tree (series + `rack` parallel blocks). On EVERY
    // edit the object's engine rack is RECOMPILED: `compileRack` serialises the tree into an NSArray
    // spec and calls `-compileUserRackForObjectID:tree:` (reconciliation by id on the engine side).

    /// Serialises the model tree into the spec the engine compiler expects (recursive over the
    /// voices of a parallel block).
    private func rackSpec(for plugins: [ObjectPlugin], topLevel: Bool = false, passive: Bool = false) -> [[String: Any]] {
        plugins.enumerated().compactMap { (k, p) in
            // A send's marker is not a plugin: the engine has nothing to resolve for it. It travels as an
            // ORDERING TOKEN, `{kind: "send", aux}`, at the root only (a marker lives nowhere else): the
            // engine records the root order with it and -applySendPositionsForKey: reads the place of
            // the send from there. It carries no `id` — nothing in the engine is created or erased for it.
            if let m = p.sendMarker {
                return topLevel ? ["kind": "send", "aux": m.auxID.uuidString] : nil
            }
            // A choice of cable is not a plugin either, and the engine must never try to resolve it as one: it
            // travels as `{kind: "pick"}` and is laid as an ObjChannelMode at its place (its on/off is the
            // bin's, when it stands in one: the bin's mapping below folds it into each entry).
            if let pick = p.channelPick {
                return ["id": p.id.uuidString, "kind": "pick", "mode": pick.mode.rawValue, "enabled": p.isEnabled]
            }
            if let rack = p.rack {
                return ["id": p.id.uuidString,
                        "kind": "rack",
                        "voices": rack.voices.map { rackSpec(for: $0, passive: passive) },
                        // The effective gain (silence for muted branches) → the mute survives the recompile.
                        "wetDb": Self.effectiveWetDb(rack).map { Double($0) }]
            }
            if let block = p.fxBlock {
                // An FX link's block: its instances (already in the bin's order), which the engine
                // unfolds into leaves. The common on/off is folded into each leaf's own, so the engine
                // has one flag per plugin to read. The bin has no output section on the engine side
                // any more (format 25): its output is a gain stage, one of its leaves.
                let out = fxOutput(of: p)
                return ["id":      p.id.uuidString,
                        "kind":    "fxlink",
                        // At any depth: a parallel block of the bin (format 50) folds it into its branches' leaves.
                        "plugins": rackSpec(for: ObjectPlugin.mappingAllEntries(block.plugins) { leaf in
                            var l = leaf; l.isEnabled = leaf.isEnabled && out.isEnabled; return l }, passive: passive)]
            }
            var d: [String: Any] = [
                "id":         p.id.uuidString,
                "kind":       "plugin",
                "identifier": p.identifier,
                "format":     p.formatName,
                "name":       p.name,
                // A passive chain (an empty clip's, a sub-group's below a host) is compiled but off: plan 2.5.
                "enabled":    p.isEnabled && !passive
            ]
            if let s = p.stateXML, !s.isEmpty { d["stateXML"] = s }
            // What a one-input plugin is fed from a stereo signal (@see MonoFold). A plugin with NO choice (a
            // file written before it existed) plays `MonoFold.whenUnset` (the sum, since 21 October 2026); were
            // that switch nil it would send nothing and the engine would keep the legacy graph. A CHOSEN fold travels, `left` included (its output then
            // replaces the pair, the right channel cut). The engine lays its service plugins only where the
            // plugin really has one input (it reads the live bus), so the key can travel for every leaf.
            // A pick that stands right before the plugin has already made the pair L = R: the plugin then reads
            // the LEFT channel (exact, and no IN half is laid — @see ChannelPicks.engineFold). Nothing but the
            // record's own fold otherwise, so a chain with no pick gives the spec it always gave.
            let visible = ChannelPicks.visibleIndex(ofModelIndex: k, in: plugins)
            if let f = ChannelPicks.engineFold(forVisible: visible, in: plugins) { d["fold"] = f.rawValue }
            return d
        }
    }

    /// The leaves of a chain, parallel branches and bins included.
    static func pluginLeaves(_ plugins: [ObjectPlugin]) -> [ObjectPlugin] {
        var out: [ObjectPlugin] = []
        collectPluginRefs(plugins, into: &out)
        return out
    }

    /// Records which of `plugins` the engine has no instance of (`failed`) and forgets the others.
    private func noteAbsentPlugins(_ failed: Set<UUID>, among plugins: [ObjectPlugin]) {
        let leaves = Self.pluginLeaves(plugins)
        // Tracktion keeps an empty place for one it cannot load, the Rust engine says so in `failed`.
        let empty = leaves.filter { !$0.isBuiltIn && engine?.pluginInstanceState($0.id.uuidString) == 3 }.map(\.id)
        guard !failed.isEmpty || !empty.isEmpty || !absentPluginIDs.isEmpty else { return }
        let now = absentPluginIDs.subtracting(leaves.map(\.id)).union(failed).union(empty)
        if now != absentPluginIDs { absentPluginIDs = now }
    }

    /// The same for an object's instruments: `laid` = the keys the engine gave an instance to.
    private func noteInstruments(_ object: SoundObject, laid: [String]) {
        let there = Set(laid.map { $0.uppercased() })
        let missing = object.instruments.filter { !there.contains($0.id.uuidString.uppercased()) }
        noteAbsentPlugins(Set(missing.map(\.id)), among: object.instruments)
        if missingPluginCapture != nil {
            for p in missing { missingPluginCapture?.insert("\(p.name) [\(p.formatName)]") }
        }
    }

    /// Every plugin of the project, with its host left out.
    private var everyPluginLeaf: [ObjectPlugin] {
        var out = stems.flatMap { Self.pluginLeaves($0.plugins) }
        func walk(_ objects: [SoundObject]) {
            for o in objects {
                out += Self.pluginLeaves(o.plugins) + Self.pluginLeaves(o.instruments)
                    + o.sends.flatMap { Self.pluginLeaves($0.plugins) }
                if case .group(let children, _) = o.kind { walk(children) }
            }
        }
        walk(items)
        return out
    }

    /// After a load: the plugins the engine only finds missing when it opens them, once the document is laid (the Rust
    /// engine). Looked at again while some are still opening, for `tries` half-seconds; then the report.
    func settleAbsentPlugins(load token: Int, tries: Int = 20) {
        guard token == projectLoadToken else { return }
        let states = everyPluginLeaf.filter { !$0.isBuiltIn && $0.isEnabled }
            .map { ($0, engine?.pluginInstanceState($0.id.uuidString) ?? 0) }
        let found = states.filter { $0.1 == 3 && !absentPluginIDs.contains($0.0.id) }.map(\.0)
        if !found.isEmpty {
            absentPluginIDs.formUnion(found.map(\.id))
            pendingMissingPluginsReport = (pendingMissingPluginsReport ?? []).union(found.map { "\($0.name) [\($0.formatName)]" })
        }
        if tries > 0, states.contains(where: { $0.1 == 1 }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.settleAbsentPlugins(load: token, tries: tries - 1)
            }
        } else {
            flushPendingMissingPluginsReportIfAny()
        }
    }

    /// The plugin the hand has just added and the engine refused: out of the model again. True = it was refused.
    func takeBackUnresolved(_ pluginID: UUID, host: UUID, failed: [UUID]) -> Bool {
        guard failed.contains(pluginID) else { return false }
        updateChainPlugins(host) { p in p = Self.removingPlugins([pluginID], from: p) }
        absentPluginIDs.remove(pluginID)
        return true
    }

    /// A scan ended: the hosts holding an absent plugin are compiled again, one that was installed comes back.
    func retryAbsentPlugins() {
        guard !absentPluginIDs.isEmpty, loadState == nil else { return }
        let absent = absentPluginIDs
        let held = { (plugins: [ObjectPlugin]) in Self.pluginLeaves(plugins).contains { absent.contains($0.id) } }
        for stem in stems where held(stem.plugins) { compileRack(objectID: stem.id) }
        func walk(_ objects: [SoundObject]) {
            for o in objects {
                if held(o.plugins) || o.sends.contains(where: { held($0.plugins) }) { compileRack(objectID: o.id) }
                if held(o.instruments) { syncInstruments(o) }
                if case .group(let children, _) = o.kind { walk(children) }
            }
        }
        walk(items)
        let inputHosts = inputChains.audio.values.filter { held($0.plugins) }.map(\.hostID)
                       + inputChains.midi.values.filter { held($0.plugins) }.map(\.hostID)
        for host in inputHosts where mountedInputHosts.contains(host) { compileRack(objectID: host) }
        rewireLinkGroups()
    }

    /// (Re)compiles the object's engine rack from the `plugins` given. Returns the ids of the plugins the
    /// engine could not resolve; they stay in the model (M-PLG-12).
    @discardableResult
    ///
    /// `sends`: the object's sends, whose plugins are compiled into the send plugins' own lists (INC 3).
    /// nil = read from the model (a bus has none); a caller that compiles BY VALUE (`syncPlugins`) hands
    /// over the object's.
    func compileRack(objectID: UUID, plugins: [ObjectPlugin], sends: [AuxSend]? = nil) -> [UUID] {
        guard let engine else { return [] }
        // An input's chain edited while nothing holds it mounted (a script, an editor): the host is registered first
        // (E9). `mountInputHost` compiles through here once the host is in `mountedInputHosts`, so this runs once.
        if isInputHost(objectID), !mountedInputHosts.contains(objectID) {
            openInputHosts.insert(objectID)
            mountInputHost(objectID)
            return []
        }
        let owner = find(id: objectID)
        let sendChains = sendChainSpec(sender: objectID, sends: sends ?? owner?.sends ?? []) { rackSpec(for: $0) }
        // Plan 2.5: the FX of an empty clip, or of a sub-group below a host, are compiled but disabled. The walk up
        // the tree is paid only by a chain that has something in it.
        let passive = !plugins.isEmpty && (owner.map { o in
            isChainPassive(o, ancestors: { ancestorChain(of: objectID) }) } ?? false)
        if passive { passiveChainIDs.insert(objectID) } else { passiveChainIDs.remove(objectID) }
        let failedKeys = engine.compileUserRack(forObjectID: objectID.uuidString,
                                                tree: rackSpec(for: plugins, topLevel: true, passive: passive),
                                                sendChains: sendChains) as? [String] ?? []
        if isInputHost(objectID) { compiledInputHosts.insert(objectID) }
        let failed = Set(failedKeys.compactMap { UUID(uuidString: $0) })
        // A plugin this machine has not got STAYS in the model, with its settings, its curves, its link and its
        // key: it is off, and every compile asks the engine for it again (M-PLG-12). Only a plugin the hand
        // has just added is taken back, by its own caller (@see `takeBackUnresolved`).
        let whole = plugins + (sends ?? owner?.sends ?? []).flatMap(\.plugins)
        noteAbsentPlugins(failed, among: whole)
        if !failed.isEmpty, missingPluginCapture != nil {
            for name in Self.pluginDisplayNames(failed, in: whole) { missingPluginCapture?.insert(name) }
        }
        // A compilation makes plugin instances anew, and their curves live on them (a gain stage's
        // included). No effect for a BUS (stem or master), which is not a sound object and has no
        // automation.
        pushAutomation(objectID)
        // A recompiled AU is a NEW instance with its sidechain stripped (the model, not the engine,
        // is the authority on keys): lay them again. Coalesced — a load compiles every object.
        scheduleBridgeSync()
        // The engine's chain against the model's (a node the model does not know about, a branch too many…):
        // written to the diagnostic journal only (@see EditViewModel+ChainAudit, bug of 2026-12-12).
        journalChainAudit(host: objectID)
        return Array(failed)
    }

    /// The variant that reads the plugins from the current model (object OR bus).
    @discardableResult
    func compileRack(objectID: UUID) -> [UUID] {
        // A send's mini-chain is compiled with its SENDER's chain (the engine owns it there).
        if let k = sendChainKey(objectID), find(id: objectID) == nil { return compileRack(objectID: k.sender) }
        guard let plugins = chainPlugins(objectID) else { return [] }
        return compileRack(objectID: objectID, plugins: plugins)
    }

    /// The display names ("Name [FORMAT]") of the plugins whose id is in `ids`, looked up
    /// recursively (the voices of parallel blocks included). Used by the "missing plugins" message.
    static func pluginDisplayNames(_ ids: Set<UUID>, in plugins: [ObjectPlugin]) -> [String] {
        var out: [String] = []
        for p in plugins {
            if p.isContainer {
                for v in p.childSeries { out += pluginDisplayNames(ids, in: v) }
            } else if ids.contains(p.id) {
                out.append("\(p.name) [\(p.formatName)]")
            }
        }
        return out
    }

    /// Puts `replacement` where the leaf `id` stands, in whatever series holds it: the neighbouring cables
    /// (the choices of channel, the markers) stay exactly on the side of the place where they were.
    static func replacingPlugin(_ id: UUID, with replacement: ObjectPlugin,
                                in plugins: [ObjectPlugin]) -> [ObjectPlugin] {
        plugins.map { p in
            if p.id == id, !p.isContainer { return replacement }
            if p.isContainer { return p.mappingChildSeries { replacingPlugin(id, with: replacement, in: $0) } }
            return p
        }
    }

    /// Recursively removes (voices included) the plugins whose id is in `ids`. A choice of channel on a
    /// cable (a pick) goes only when ITS id is named: the removal of a card leaves the choices of the
    /// neighbouring cables alone (they merge, upstream wins, Q6) — except the one that enters a MONO (1 -> 1)
    /// plugin, which belongs to it: the caller names it (@see `cableChoicesOwned`) before the removal.
    static func removingPlugins(_ ids: Set<UUID>, from plugins: [ObjectPlugin]) -> [ObjectPlugin] {
        plugins.compactMap { p in
            // A choice of cable is a container with no series of its own: it goes when its id is named
            // (the bin that carries it off), it is not a card that a removal of cards could reach by chance.
            if p.isChannelPick { return ids.contains(p.id) ? nil : p }
            if p.isContainer { return p.mappingChildSeries { removingPlugins(ids, from: $0) } }
            return ids.contains(p.id) ? nil : p
        }
    }

    func addPlugin(objectID: UUID, available: AvailablePlugin) {
        // Plugins ARE allowed on a consolidated instance: they apply to the baked
        // submix, and stay proper to THAT instance. On opening as on detaching,
        // they are carried over AFTER the restored internal plugins (see openConsolidate / deconsolidate).
        guard chainPlugins(objectID) != nil, engine != nil else { return }
        // A send's mini-chain takes plain plugins only, up to its own limit (@see SendChain.refusal).
        if let why = sendChainRefusal(adding: 1, to: objectID, instrument: available.isInstrument) {
            NSLog("[SENDS] plugin not added to a send: %@", why.rawValue)
            refuse(Self.sendChainRefusalText(why))
            return
        }
        let plug = freshPlugin(available)      // its type's default preset, if one is set
        Diag.log(.plug, "ajout « \(available.name) » (\(available.formatName), \(available.manufacturer)) "
                 + "sur \(Diag.short(objectID)) plugin=\(Diag.short(plug.id))")
        pushUndo()
        updateChainPlugins(objectID) { $0.append(plug) }
        if takeBackUnresolved(plug.id, host: objectID, failed: compileRack(objectID: objectID)) {
            // Not found: the entry is out of the model again → purge the catalogue.
            availablePlugins.removeAll { $0.identifier == available.identifier && $0.formatName == available.formatName }
        } else if plug.isBuiltIn {
            openBuiltInPluginEditor(plug: plug)
        } else {
            decideWidthAtInsertion(pluginID: plug.id, host: objectID)   // mono/stereo, once (@see EditViewModel+InsertionWidth)
            openPluginEditor(objectID: objectID, pluginID: plug.id)
        }
        isDirty = true
    }

    // MARK: - Instruments (MIDI clips)

    /// (Re)pushes the instrument of a MIDI clip OR of a group to the engine (slot index 0 of its container's
    /// chain, outside the FX rack). A single instrument — the first of `instruments` is taken. Empty ⇒ removes
    /// the engine instrument. A group's instrument plays the notes of the empty MIDI clips below it
    /// (@see GroupInstrumentRule.host).
    /// - Parameter rewireLinks: false only while `ProjectLoader` drains `deferredChainCompiles`
    ///   itself (it calls `rewireLinkGroups()` once, after the whole queue). Every other caller
    ///   keeps the original, immediate behaviour (default true).
    func syncInstruments(_ object: SoundObject, rewireLinks: Bool = true) {
        guard let engine else { return }
        if object.instruments.count >= 2 {
            // Several instruments PLAYED IN PARALLEL: the engine lays a parallel block at the head of the chain,
            // one branch per instrument, their outputs summed (@see setInstruments:forObjectID:).
            let infos: [[String: Any]] = object.instruments.map { inst in
                var info: [String: Any] = ["pluginKey": inst.id.uuidString, "identifier": inst.identifier,
                                           "format": inst.formatName, "name": inst.name]
                if let s = inst.stateXML, !s.isEmpty { info["stateXML"] = s }
                return info
            }
            let t0 = CFAbsoluteTimeGetCurrent()
            noteInstruments(object, laid: engine.setInstruments(infos, forObjectID: object.id.uuidString))
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            if ms >= 1 { NSLog("[PERF] %d instruments instantiated in %.0f ms", object.instruments.count, ms) }
            pushInstrumentSwitches(object)
            if rewireLinks, object.instruments.contains(where: { $0.linkGroupID != nil }) { rewireLinkGroups() }
        } else if let inst = object.instruments.first {
            var info: [String: Any] = [
                "pluginKey":  inst.id.uuidString,
                "identifier": inst.identifier,
                "format":     inst.formatName,
                "name":       inst.name
            ]
            if let s = inst.stateXML, !s.isEmpty { info["stateXML"] = s }
            // A perf note: each MIDI clip carries ITS instrument, so duplicating / cutting
            // a clip instantiates one more AU (+ restoring its state). It is the second suspect
            // when those gestures drag — the other being the undo snapshot's state capture.
            let t0 = CFAbsoluteTimeGetCurrent()
            noteInstruments(object, laid: [engine.setInstrument(info, forObjectID: object.id.uuidString,
                                                                stateXML: inst.stateXML)].compactMap { $0 })
            pushInstrumentSwitches(object)
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            if ms >= 1 { NSLog("[PERF] instrument \"%@\" instantiated in %.0f ms", inst.name, ms) }
            // A LINKED instrument: the link arms on the instance that has just been born — otherwise a
            // MIDI clip with no FX never went through `syncPlugins`, the only caller of the rewiring,
            // and reopening the project left the link silent. Idempotent, and the siblings not yet
            // instantiated are caught up by the next pass (the same contract as syncPlugins).
            if rewireLinks, inst.linkGroupID != nil { rewireLinkGroups() }
        } else {
            engine.removeInstrument(forObjectID: object.id.uuidString)
        }
    }

    /// On or off, as the model says it: an instance taken back from the parking (an undo) still wears the switch it
    /// was put away with.
    private func pushInstrumentSwitches(_ object: SoundObject) {
        for inst in object.instruments {
            engine?.setPlugin(inst.id.uuidString, enabled: inst.isEnabled, forObjectID: object.id.uuidString)
        }
    }

    /// Assigns a virtual instrument to a MIDI clip or to a group (replacing any current one), then pushes it
    /// to the engine. No effect on any other object.
    func setInstrument(objectID: UUID, available: AvailablePlugin) {
        // A MIDI input's chain holds an instrument too (inputs panel): no group rule applies to it.
        if case .midi? = inputHostKind(objectID) { setInputInstrument(hostID: objectID, available: available); return }
        guard let obj = find(id: objectID), obj.isMIDI || obj.isGroup, engine != nil else { return }
        // One instrument per chain, none below an instrument group, none over audio (E5): refused before the undo point.
        if refusesInstrument(on: objectID) { return }
        let inst = freshPlugin(available)      // its type's default preset, if one is set
        pushUndo()
        update(id: objectID) { $0.instruments = [inst] }
        if let updated = find(id: objectID) { syncInstruments(updated) }
        refreshPassiveChains()      // a host appeared: the FX of the sub-groups below it go passive
        isDirty = true
    }

    /// Adds an instrument BESIDE those already there: they all receive the object's notes and their outputs are
    /// summed (a layer — a pad under a piano). The first instrument goes through `setInstrument`. A MIDI clip or a group;
    /// a MIDI input's chain keeps one instrument. Same refusals as `setInstrument`, before the undo point.
    func addInstrument(objectID: UUID, available: AvailablePlugin) {
        guard let obj = find(id: objectID), obj.isMIDI || obj.isGroup, engine != nil else { return }
        if obj.instruments.isEmpty { setInstrument(objectID: objectID, available: available); return }
        let inst = freshPlugin(available)
        pushUndo()
        update(id: objectID) { $0.instruments.append(inst) }
        if let updated = find(id: objectID) { syncInstruments(updated) }
        isDirty = true
    }

    /// Removes ONE of the instruments of an object (the others keep playing). The last one = `removeInstrument`.
    func removeInstrument(objectID: UUID, pluginID: UUID) {
        guard let obj = find(id: objectID), obj.instruments.contains(where: { $0.id == pluginID }) else { return }
        if obj.instruments.count == 1 { removeInstrument(objectID: objectID); return }
        pushUndo()
        update(id: objectID) { $0.instruments.removeAll { $0.id == pluginID } }
        if let updated = find(id: objectID) { syncInstruments(updated) }
        isDirty = true
    }

    /// Removes the instrument(s) of a MIDI clip or of a group (model + engine).
    func removeInstrument(objectID: UUID) {
        if case .midi? = inputHostKind(objectID) { removeInputInstrument(hostID: objectID); return }
        guard find(id: objectID) != nil, engine != nil else { return }
        pushUndo()
        update(id: objectID) { $0.instruments = [] }
        engine?.removeInstrument(forObjectID: objectID.uuidString)
        refreshPassiveChains()      // the host is gone: the FX below it come back
        isDirty = true
    }

    /// Toggles the bypass of a MIDI clip's INSTRUMENT. It does not live in the FX chain
    /// (`plugins`) but in `instruments`: `togglePluginEnabled`, which looks in the chain,
    /// did not find it and its on/off button stayed inert. On the engine side, on the other hand, it is
    /// an instance like the others, registered in the same `_pluginMap` (@see setInstrument:) —
    /// so the realtime bypass applies to it in exactly the same way, with no recompile.
    /// The instrument's bypass. Undoable for the same reason as an FX's, and it is the SAME
    /// button on the same card — one of the two without ⌘Z would be the odd one out.
    func toggleInstrumentEnabled(objectID: UUID, pluginID: UUID) {
        if case .midi? = inputHostKind(objectID) { toggleInputInstrumentEnabled(hostID: objectID, pluginID: pluginID); return }
        guard let engine,
              let inst = find(id: objectID)?.instruments.first(where: { $0.id == pluginID })
        else { return }
        let newEnabled = !inst.isEnabled
        pushUndo()
        engine.setPlugin(pluginID.uuidString, enabled: newEnabled, forObjectID: objectID.uuidString)
        update(id: objectID) { o in
            o.instruments = o.instruments.map { p in
                guard p.id == pluginID else { return p }
                var q = p
                q.isEnabled = newEnabled
                return q
            }
        }
        isDirty = true
    }

    /// The object hosting `pluginID` as its instrument, if one does. Used by the drop: an
    /// instrument dropped onto another object does not join its FX chain (it needs MIDI as its
    /// input) but its instrument SLOT — @see transferInstrument.
    func isInstrument(_ pluginID: UUID, of objectID: UUID) -> Bool {
        if let o = find(id: objectID) { return o.instruments.contains { $0.id == pluginID } }
        return inputInstrument(objectID)?.id == pluginID          // a MIDI input's instrument
    }

    /// The instrument slot of a chain host: an object's, or a MIDI input's. Nil for a bus or an audio input.
    func chainInstrument(_ hostID: UUID) -> ObjectPlugin? {
        if let o = find(id: hostID) { return o.instruments.first }
        return inputInstrument(hostID)
    }

    /// The instruments the synoptic walks: all of an object's (they play in parallel), a MIDI input's one.
    func chainInstruments(_ hostID: UUID) -> [ObjectPlugin] {
        if let o = find(id: hostID) { return o.instruments }
        return inputInstrument(hostID).map { [$0] } ?? []
    }

    /// Rewrites the instrument slot of a chain host (an object's list, or the single instrument of a MIDI input's chain).
    func updateChainInstruments(_ hostID: UUID, _ f: ([ObjectPlugin]) -> [ObjectPlugin]) {
        if find(id: hostID) != nil {
            update(id: hostID) { $0.instruments = f($0.instruments) }
        } else if let key = inputChains.midiKey(ofHost: hostID), var chain = inputChains.midi[key] {
            chain.instrument = f(chain.instrument.map { [$0] } ?? []).first
            inputChains.midi[key] = chain
            isDirty = true
        }
    }

    /// Whether `hostID` is the chain of a MIDI input (it shows the instrument slot, like a MIDI clip).
    func isMidiInputHost(_ hostID: UUID) -> Bool {
        if case .midi? = inputHostKind(hostID) { return true }
        return false
    }

    /// Dragging an instrument onto another instrument slot — a MIDI clip's, a group's (E5), a MIDI input's — takes the place of
    /// the target's instrument (a slot holds only one, @see setInstrument). The SOURCE is read by host: an object's slot or a
    /// MIDI input's (its popup in the Inputs tab). `copy` (⌥) leaves the original in place, otherwise the source ends up with no
    /// instrument — the same convention as `copyPlugin` / `movePlugin` for the FX chain; a MIDI input that loses its instrument
    /// stops being heard (nothing plays it any more). The instance's current state is captured along the way: the target
    /// sounds as the source sounded.
    /// No effect if the target takes none (the group rule is asked before the undo point; `pluginDropOutcome` already told
    /// the cursor).
    func transferInstrument(sourceObjectID: UUID, pluginID: UUID, targetObjectID: UUID,
                            copy: Bool) {
        guard let engine,
              let inst = chainInstruments(sourceObjectID).first(where: { $0.id == pluginID }),
              sourceObjectID != targetObjectID else { return }
        let targetInputKey = inputChains.midiKey(ofHost: targetObjectID)
        if targetInputKey == nil {
            guard let target = find(id: targetObjectID), target.isMIDI || target.isGroup else { return }
            if refusesInstrument(on: targetObjectID,
                                 moving: copy ? nil : (pluginID: pluginID, from: sourceObjectID)) { return }
        }
        let live = engine.getPluginStateXML(pluginID.uuidString)
        let stateXML = (live?.isEmpty == false) ? live : inst.stateXML
        // The link membership of the instance laid down, one per gesture:
        //  • a move — the same logical instance elsewhere: it carries its group, if it has one;
        //  • ⌥ copy — an INDEPENDENT instance, no group (the same rule as copyPlugin).
        let gid: UUID?
        let detached: UUID?
        if !copy                { gid = inst.linkGroupID; detached = inst.detachedLinkGroupID }
        else                    { gid = nil; detached = nil }
        // A BRAND-NEW UUID: the engine's `_pluginMap` key is the model's id — reusing the
        // source's would make both slots point at the same entry (@see copiedInstruments).
        let placed = ObjectPlugin(id: UUID(), name: inst.name, manufacturer: inst.manufacturer,
                                  identifier: inst.identifier, formatName: inst.formatName,
                                  isEnabled: inst.isEnabled, stateXML: stateXML,
                                  linkGroupID: gid, detachedLinkGroupID: detached,
                                  colorIndex: inst.colorIndex, sidechain: inst.sidechain,
                                  monoFold: inst.monoFold).withTrims(of: inst)
        pushUndo()
        if !copy {
            if let chainKey = inputChains.midiKey(ofHost: sourceObjectID) {
                takeInstrumentOffInput(chainKey: chainKey)
            } else {
                // Only the instrument carried leaves: the others of a parallel set stay and play on.
                update(id: sourceObjectID) { $0.instruments.removeAll { $0.id == pluginID } }
                if let src = find(id: sourceObjectID) { syncInstruments(src) }
            }
        }
        if let key = targetInputKey {
            // A MIDI input: the instrument replaces its own, the FX behind it stay (remounted behind the new one).
            if mountedInputHosts.contains(targetObjectID) { unmountInputHost(targetObjectID, capture: true) }
            inputChains.midi[key]?.instrument = placed
            syncInputChains()
        } else {
            update(id: targetObjectID) { $0.instruments = [placed] }
            // syncInstruments creates the engine instance: the link can only arm AFTER
            // (setPluginLinkGroup returns doing nothing if the key is not in the `_pluginMap`).
            if let updated = find(id: targetObjectID) { syncInstruments(updated) }
        }
        if let gid {
            engine.setPluginLinkGroup(placed.id.uuidString, groupID: gid.uuidString)
        }
        refreshPassiveChains()
        isDirty = true
    }

    func removePlugin(objectID: UUID, pluginID: UUID) {
        guard chainPlugins(objectID) != nil, engine != nil else { return }
        // An instance of an attached FX link is not removed on its own: the bin's DEFINITION loses
        // the plugin, and every member with it.
        if let def = fxDefinition(ofInstance: pluginID, on: objectID) {
            fxRemovePlugin(linkID: def.linkID, definitionID: def.definitionID)
            return
        }
        // The choice of channel on the cable that enters a one-input plugin is the plugin's: read before
        // the removal (it needs the chain as it stands), and taken away in the same undo step.
        let owned = cableChoicesOwned(by: [pluginID], host: objectID)
        Diag.log(.plug, "retrait plugin=\(Diag.short(pluginID)) de \(Diag.short(objectID))")
        pushUndo()
        // The touch listening RETAINS the plugin: leaving it armed would keep it alive after it has been
        // removed from the chain. And what was known of its parameters is worth nothing any more.
        endPluginParamTouchWatch(pluginID)
        invalidatePluginParamInfos(pluginID)
        // Removes the plugin then folds the tree back (emptied branches removed, a 1-branch parallel inlined).
        updateChainPlugins(objectID) { p in
            p = Self.simplifyTree(Self.removingPlugins(Set([pluginID]).union(owned.pickIDs), from: p))
        }
        if owned.resetFileMode { resetFileChannelMode(host: objectID) }
        compileRack(objectID: objectID)
        isDirty = true
    }

    /// Bypasses or re-enables a plugin. A realtime bypass — honoured in the rack by `PluginNode`,
    /// so nothing is recompiled — but an UNDOABLE one: it went without an undo point until
    /// 15 September 2026, on the reasoning that a mere flag is not an edit. That reasoning was
    /// wrong, and the test is the ear: bypassing a plugin CHANGES WHAT IS HEARD, which is the only
    /// thing that qualifies a gesture for ⌘Z. Nothing else in this chain is silently irreversible.
    /// The snapshot carries `isEnabled`, and `compileRack` reapplies it leaf by leaf on the way back.
    func togglePluginEnabled(objectID: UUID, pluginID: UUID) {
        // Recursive reads/writes: the plugin may live in a branch of a parallel block.
        guard let plugins = chainPlugins(objectID),
              let plug = Self.flattenLeaves(plugins).first(where: { $0.id == pluginID }),
              let engine else { return }
        // A gain stage has no bypass of its own (its card has no power button): neutral is 0 dB.
        // A bin's common on/off still takes it with the rest of the bin (@see GainStage.swift).
        guard !plug.isGainStage else {
            NSLog("[GAIN] no bypass on a gain stage (%@)", pluginID.uuidString)
            return
        }
        guard !absentPluginIDs.contains(pluginID) else { return refuse(L("plugins.absent.reason")) }
        let newEnabled = !plug.isEnabled
        // The bypass of an attached FX link's instance is the bin's: every member's instance follows.
        if let def = fxDefinition(ofInstance: pluginID, on: objectID) {
            fxSetPluginEnabled(linkID: def.linkID, definitionID: def.definitionID, enabled: newEnabled)
            return
        }
        pushUndo()
        engine.setPlugin(pluginID.uuidString, enabled: engineEnabled(newEnabled, onHost: objectID),
                         forObjectID: engineHostKey(objectID).uuidString)
        updateChainPlugins(objectID) { p in p = Self.settingEnabled(pluginID, newEnabled, in: p) }
        isDirty = true
    }

    /// The default value of a parameter, in its own unit; nil when the plugin declares none.
    func pluginParamDefault(_ pluginID: UUID, index: Int) -> Float? {
        let raw = engine?.getPluginParams(pluginID.uuidString) as? [[String: Any]] ?? []
        return raw.indices.contains(index) ? raw[index]["defaultValue"] as? Float : nil
    }

    func getPluginParams(pluginID: UUID) -> [(index: Int, name: String, value: Float, min: Float, max: Float, valueString: String, curvePoints: Int, paramID: String)] {
        guard let engine else { return [] }
        let raw = engine.getPluginParams(pluginID.uuidString) as? [[String: Any]] ?? []
        return raw.enumerated().compactMap { idx, d in
            guard let name = d["name"] as? String,
                  let value = d["value"] as? Float,
                  let min   = d["minValue"] as? Float,
                  let max   = d["maxValue"] as? Float,
                  let vs    = d["valueAsString"] as? String
            else { return nil }
            return (index: idx, name: name, value: value, min: min, max: max, valueString: vs,
                    curvePoints: d["curvePoints"] as? Int ?? 0, paramID: d["paramID"] as? String ?? "")
        }
    }

    /// `fromWindow`: a slider of the plugin's own window (its step is made by EditViewModel+PluginHand).
    func setPluginParam(pluginID: UUID, index: Int, value: Float, fromWindow: Bool = false) {
        engine?.setPluginParam(pluginID.uuidString, index: Int32(index), value: value)
        if !fromWindow { pluginHandIsStale(pluginID) }
        // This parameter becomes its object's "automation to come" row. The index is translated
        // into a `paramID` — that is what `ParamRef` addresses, and the index of an external plugin is
        // only stable for a given instance.
        if let pid = pluginParamInfos(pluginID).first(where: { $0.value.index == index })?.key {
            recordPluginParamTouch(pluginKey: pluginID, paramID: pid)
        }
        notePresetParamTouched(pluginID)
        isDirty = true
    }

    func openPluginEditor(objectID: UUID, pluginID: UUID) {
        guard hasInterface, let engine else { return }
        guard !absentPluginIDs.contains(pluginID) else { return refuse(L("plugins.absent.reason")) }
        Diag.log(.plug, "ouverture de l'éditeur plugin=\(Diag.short(pluginID)) sur \(Diag.short(objectID))")
        let colorIndex = leafPlugins(objectID: objectID).first(where: { $0.id == pluginID })?.colorIndex ?? 0
        nativeEditorHosts[pluginID] = objectID
        noteEditorBirthScreen(pluginID)
        engine.openPluginEditor(pluginID.uuidString, colorHex: ObjekatPalette.pluginHex(colorIndex))
        // The opening is ASYNCHRONOUS (the engine waits for the instance to be loaded); arming
        // the listening straight away is risk-free — it returns by itself if the plugin is not
        // in the `_pluginMap` yet, and the user cannot touch anything before the window
        // exists. The closing, for its part, goes through `onEditorVisibilityChanged`.
        beginPluginParamTouchWatch(pluginID)
    }

    /// False with `--headless`: there is no window, no graphics context and nobody to look.
    ///
    /// It is read by the TWO functions that open an editor, and there rather than at their callers,
    /// because opening one is a SIDE EFFECT of gestures that are about something else — adding a
    /// plugin opens its editor, and `plugin.add` is a perfectly ordinary command for a script to
    /// send. A guard at each caller is a guard the next caller forgets; the API's contract already
    /// says no command opens an editor (@see Commands+Plugins), and this is what makes that true.
    var hasInterface: Bool { !LaunchArguments.process.headless }

    /// Closes a plugin's editor, native or built-in, if it is open.
    func closePluginEditor(plug: ObjectPlugin) {
        if let controller = builtInEditorWindows[plug.id] {
            // `close()` triggers the controller's callback, which cleans up the map, the parameter-touch
            // listening and `openEditorPluginID` — do nothing more here.
            controller.close()
            return
        }
        engine?.closePluginEditor(plug.id.uuidString)
    }

    /// Is this plugin's editor open? (a JUCE window for an external one, a Swift NSWindow
    /// for a built-in). `openEditorPluginID` is not enough: it retains only the LAST
    /// editor opened whereas several can be open at once.
    func isPluginEditorOpen(plug: ObjectPlugin) -> Bool {
        if builtInEditorWindows[plug.id] != nil { return true }
        return engine?.isPluginEditorOpen(plug.id.uuidString) ?? false
    }

    /// Opens the editor, or CLOSES it if it is already open. It is the double-click gesture on
    /// a synoptic card: the same gesture opens and closes, without having to aim at the cross of
    /// the plugin's window.
    func togglePluginEditor(objectID: UUID, plug: ObjectPlugin) {
        if isPluginEditorOpen(plug: plug) {
            closePluginEditor(plug: plug)
        } else if plug.isBuiltIn {
            holdInputHost(objectID, forEditorOf: plug.id)
            openBuiltInPluginEditor(plug: plug)
        } else {
            holdInputHost(objectID, forEditorOf: plug.id)
            openPluginEditor(objectID: objectID, pluginID: plug.id)
        }
    }

    /// F held + Esc: hides every open plugin editor (native AND built-in) from the screen, or brings
    /// them back. A TOGGLE read off what is on screen and not off a flag: if any editor is visible
    /// they all go (and are remembered), otherwise the remembered ones return. So an editor opened
    /// while the others are put away does not leave the chord one press out of step, and one that
    /// was closed meanwhile does not come back to life. The editors stay OPEN throughout (a double
    /// click on their card still closes them, `isPluginEditorOpen` is unchanged), and returning
    /// them gives no keyboard focus away from the timeline, the chord being typed there.
    /// With `--headless` there is no window, hence nothing to do (@see hasInterface).
    func togglePluginEditorsVisibility() {
        guard hasInterface else { return }
        // A locked window is not concerned: it neither goes nor counts (@see EditorLockRules).
        let visibleBuiltIn = builtInEditorWindows.filter { $0.value.window?.isVisible == true && !isEditorLocked($0.key) }
        let visibleNative = unlockedEditorKeys(engine?.visiblePluginEditorKeys() ?? [])
        if !visibleBuiltIn.isEmpty || !visibleNative.isEmpty {
            chordHiddenBuiltInEditors = Array(visibleBuiltIn.keys)
            for controller in visibleBuiltIn.values { controller.window?.orderOut(nil) }
            engine?.hidePluginEditors(visibleNative)
            chordHiddenNativeEditors = visibleNative
        } else {
            for id in chordHiddenBuiltInEditors {
                builtInEditorWindows[id]?.window?.orderFront(nil)
            }
            engine?.showPluginEditors(chordHiddenNativeEditors)
            chordHiddenBuiltInEditors = []
            chordHiddenNativeEditors = []
        }
    }

    /// Whether a bare Esc, read NOW, closes the plugin windows: only when no solo is left to leave
    /// (a solo is what the first Esc takes away, the windows the second).
    var escapeClosesPluginEditors: Bool { !hasAnySolo }

    /// A bare Esc with no solo: CLOSES every plugin editor (not a hide — f + H is the hide), the ones
    /// f + H had put away included, which are still open underneath.
    /// Is any plugin window open — native, ARA, built-in or image effect, the ones f + H put away
    /// included — the LOCKED ones left out? What an Esc would close.
    var isAnyPluginWindowOpen: Bool {
        !EditorLockRules.concerned(openEditorIDs, locked: Set(editorLocks.keys)).isEmpty
    }

    func closePluginEditorsFromEscape() {
        closeAllPluginEditors(sparingLocked: true)
        chordHiddenBuiltInEditors = []
        chordHiddenNativeEditors = []
    }

    /// A BARE Esc, once the chords and the modes in progress (route pick, open consolidated object) have
    /// had their say — @see TimelineKeyHandler, case 53. Returns whether it closed the plugin windows.
    /// `windowsOpen` stands in for `isAnyPluginWindowOpen` (the API, headless, opens no window).
    @discardableResult
    func performBareEscape(windowsOpen: Bool? = nil) -> Bool {
        // A solo is what the first Esc leaves; only an Esc with NO solo left closes the
        // plugin windows — so getting out of a solo never costs the editors one was using.
        // Read BEFORE `clearAllSolo` below (@see EditViewModel.escapeClosesPluginEditors).
        let closeEditors = escapeClosesPluginEditors && (windowsOpen ?? isAnyPluginWindowOpen)
        // An Esc that closes plugin windows keeps the selection: one more Esc deselects.
        if !closeEditors {
            selectIDs([])
            selectedMidiNoteIDs.removeAll()
            clearAutomationPointSelection()
            selectedMarkerLaneID = nil
        }
        activeTool = .toolSelection
        isToolPermanent = true
        heldToolKeyCode = nil
        stemAssignIndex = nil
        stopExtensionTools()
        clearAllSolo()   // Esc also turns every solo off (committed AND temporary)
        // A safety net: if the 's' keyUp was lost (an app switch mid-hold),
        // Esc gives the click its normal part back.
        soloKeyHeld = false
        KeyboardClaim.shared.revoke()   // gives a value box's keyboard back too
        // A bare Esc also leaves every recording zone unarmed (the earlier branches above do not:
        // each of them answers what it is in the middle of and returns first).
        disarmAllRecordZones()
        if closeEditors { closePluginEditorsFromEscape() }
        return closeEditors
    }

    /// Lowers (false) or restores (true) the "always in front" level of the editors,
    /// native AND built-in. Called by the plugin browser for as long as it is shown: an
    /// AppKit popover lives at the normal level and cannot come in front of a floating window,
    /// so it is the floating windows that come down. Idempotent.
    func setPluginEditorsFloating(_ floating: Bool) {
        engine?.setPluginEditorsFloating(floating)
        for controller in builtInEditorWindows.values {
            controller.window?.level = floating ? .floating : .normal
        }
    }

    /// Opens (or brings back to the front if already open) the editor window of a Tracktion
    /// built-in plugin. The counterpart of `openPluginEditor` for external plugins — the same role
    /// (`openEditorPluginID`), but with a window managed on the Swift side rather than by the JUCE engine
    /// since the built-in UI is already 100% SwiftUI (@see BuiltInPluginEditorWindowController).
    func openBuiltInPluginEditor(plug: ObjectPlugin) {
        // A gain stage has no editor: its controls are its card's (@see GainStage.swift).
        guard hasInterface, !plug.isGainStage else { return }
        if let existing = builtInEditorWindows[plug.id] {
            existing.window?.makeKeyAndOrderFront(nil)
            placeTiledEditor(plug.id)
            return
        }
        let controller = BuiltInPluginEditorWindowController(plug: plug, viewModel: self) { [weak self] in
            guard let self else { return }
            // Where it closes is where it will reopen (@see EditViewModel+EditorFrames).
            if let frame = self.builtInEditorWindows[plug.id]?.window?.frame {
                self.rememberEditorFrame(pluginID: plug.id, frame: frame)
            }
            self.builtInEditorWindows[plug.id] = nil
            if self.openEditorPluginID == plug.id { self.openEditorPluginID = nil }
            self.endPluginParamTouchWatch(plug.id)
            self.editorDidClose(plugin: plug.id)
        }
        controller.window?.level = .floating
        if let window = controller.window {
            if let remembered = rememberedEditorOrigin(pluginID: plug.id, size: window.frame.size) {
                // It has been open before: back where it was (the mosaic, when one is under way,
                // takes precedence — @see rememberedEditorOrigin).
                window.setFrameOrigin(remembered)
            } else {
                // Its first time: centred on the screen one clicked on, shifted off the editors already open.
                noteEditorBirthScreen(plug.id)
                window.setFrameOrigin(editorBirthOrigin(plug.id, size: window.frame.size))
            }
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        builtInEditorWindows[plug.id] = controller
        openEditorPluginID = plug.id
        beginPluginParamTouchWatch(plug.id)
        placeTiledEditor(plug.id)
        lockedEditorDidAppear(plug.id)
    }

    /// Opens the editors of several plugins at once (a double click on a multiple selection),
    /// each through the SAME path as a single one (`openPluginEditor` / `openBuiltInPluginEditor`),
    /// and lays them out on the screen — in rows, or in the four corners when rows cannot hold them
    /// all — instead of on top of each other (@see EditorTiling).
    /// An editor already open joins the arrangement too.
    func openPluginEditors(objectID: UUID, plugs: [ObjectPlugin]) {
        guard hasInterface, !plugs.isEmpty else { return }
        // The locked ones go to their own place: the mosaic lays the others.
        let tiled = EditorLockRules.concerned(plugs.map(\.id), locked: Set(editorLocks.keys))
        if let area = Self.clickedScreenArea(), !tiled.isEmpty {
            editorTiling = EditorTiling(area: area, order: tiled)
        }
        for p in plugs {
            holdInputHost(objectID, forEditorOf: p.id)
            if p.isBuiltIn {
                openBuiltInPluginEditor(plug: p)
            } else {
                // Already open: the engine only brings it to the front, no "opened" callback
                // will come — it is placed now. Otherwise it is placed when it appears.
                let wasOpen = isPluginEditorOpen(plug: p)
                openPluginEditor(objectID: objectID, pluginID: p.id)
                if wasOpen { placeTiledEditor(p.id) }
            }
        }
    }

    /// Lays the batch under way again now that the editor of `pluginID` has appeared, if it is one
    /// of it. Called when a window appears (built-in: at once; native: from `onEditorVisibilityChanged`).
    ///
    /// The rows-or-corners choice is made over the WHOLE batch (@see EditorTiling), and an AU/VST
    /// window's size is only known once it exists — so at every arrival the windows already there are
    /// laid again together, in chain order. Each window is placed the moment it appears (nothing waits
    /// on the slowest instance or on a timer), the layout is prefix-stable (an arrival moves the
    /// earlier ones only when it flips the batch from rows to corners, once), and the final state
    /// does not depend on the order the instances finished loading in.
    func placeTiledEditor(_ pluginID: UUID) {
        guard var tiling = editorTiling else { return }
        // A native editor that never comes (instance in error, no GUI) must not keep the batch
        // alive forever: past this delay, a later opening is an ordinary one.
        if ProcessInfo.processInfo.systemUptime - tiling.startedAt > EditorTiling.batchLifetime { editorTiling = nil; return }
        guard tiling.pending.contains(pluginID), tiledEditorWindow(pluginID) != nil else { return }
        tiling.pending.remove(pluginID)
        // A window closed meanwhile simply drops out of the arrangement.
        let windows = tiling.arrived.compactMap { tiledEditorWindow($0) }
        let layout = EditorTiling.layout(sizes: windows.map(\.frame.size), in: tiling.area)
        for (window, origin) in zip(windows, layout.origins) { window.setFrameOrigin(origin) }
        // Corners overlap: order them so that no title bar is covered (@see Layout.backToFront).
        if layout.mode == .corners {
            for k in layout.backToFront { windows[k].orderFront(nil) }
        }
        editorTiling = tiling.pending.isEmpty ? nil : tiling
    }

    private func tiledEditorWindow(_ pluginID: UUID) -> NSWindow? {
        builtInEditorWindows[pluginID]?.window ?? engine?.pluginEditorNSWindow(pluginID.uuidString)
    }

    func pluginInstanceState(pluginID: UUID) -> Int {
        absentPluginIDs.contains(pluginID) ? 3 : Int(engine?.pluginInstanceState(pluginID.uuidString) ?? 0)
    }

    func pluginLoadError(pluginID: UUID) -> String? {
        absentPluginIDs.contains(pluginID) ? L("plugins.absent.reason") : engine?.pluginLoadError(pluginID.uuidString)
    }

    /// The audio level measured (0..1) at the output of a plugin in the rack (the synoptic meter).
    func pluginAudioLevel(objectID: UUID, pluginID: UUID) -> Double {
        Double(engine?.audioLevel(forPluginKey: pluginID.uuidString, forObjectID: engineHostKey(objectID).uuidString) ?? 0)
    }

    /// Registers (or, with an empty list, withdraws) the plugins a view wants metered. `owner` names the
    /// view (several synoptics can be open at once: the engine measures the UNION of their lists);
    /// `ids` is the COMPLETE list that view shows, `objectID` the host it shows them for (a stem, the Main
    /// or an object — the host check of the read, @see pluginAudioLevel). The engine puts nothing in the
    /// graph for it: a flag on each plugin and a client on its own measurer.
    func setMeteredPlugins(owner: String, objectID: UUID, ids: [UUID]) {
        guard let engine else { return }
        // A host that no longer exists has nothing to measure.
        let live = ids.isEmpty || chainPlugins(objectID) != nil || find(id: objectID) != nil
        engine.setMeteredPluginKeys(live ? ids.map(\.uuidString) : [], forOwner: owner)
    }

    /// The transport playing (so as to poll the meter only during playback).
    var isTransportPlaying: Bool { engine?.isCurrentlyPlaying() ?? false }

    /// Clones the instrument (slot index 0 of a MIDI clip) for a NEW object: a BRAND-NEW
    /// UUID (indispensable — the `_pluginMap` key on the engine side is `ObjectPlugin.id`;
    /// reusing the id would make every paste point at the same entry, so only
    /// the last would stay editable) + the state captured live if the source instance
    /// still exists, otherwise falling back on the `stateXML` already carried by the model (a clipboard
    /// fragment whose original has gone, frozen through `withCapturedPluginStates`).
    func copiedInstruments(of object: SoundObject) -> [ObjectPlugin] {
        object.instruments.map { inst in
            let live = engine?.getPluginStateXML(inst.id.uuidString)
            return ObjectPlugin(id: UUID(), name: inst.name, manufacturer: inst.manufacturer,
                                identifier: inst.identifier, formatName: inst.formatName,
                                isEnabled: inst.isEnabled,
                                stateXML: (live?.isEmpty == false) ? live : inst.stateXML,
                                sidechain: inst.sidechain,
                                monoFold: inst.monoFold).withTrims(of: inst)
        }
    }

    /// Clones an object's plugin list for a NEW object (paste / duplicate /
    /// split): new UUIDs AND the state (`stateXML`) captured live from the engine
    /// when the source instance still exists, otherwise falling back on the `stateXML` already carried
    /// by the model (the case of a clipboard fragment whose original has gone —
    /// frozen at copy/cut time through `withCapturedPluginStates`).
    /// Without this, `syncPlugins` recreates the plugins at their default values.
    ///
    /// The gesture's answer decides (@see EditViewModel+CopiedPlugins): linked, copied apart, or none.
    /// LINKED BY DEFAULT through an FX link: a run of plain plugins is copied into a bin shared
    /// with the source (@see copiedRun). Plugins that cannot join one stay independent.
    func copiedPlugins(of object: SoundObject) -> [ObjectPlugin] {
        // The states re-read from the engine, put back into the ORIGINAL's model in ONE write. Without
        // it the source kept a stale `stateXML` — its setting lived only in the engine instance —
        // and the first recompilation to come along (undo, regrouping, reloading) brought it back
        // to its factory settings, while the copy, for its part, left with the right state.
        var capturedStates: [(UUID, String)] = []
        func liveState(_ p: ObjectPlugin) -> String? {
            let live = engine?.getPluginStateXML(p.id.uuidString)
            let xml = (live?.isEmpty == false) ? live : nil
            if let xml { capturedStates.append((p.id, xml)) }
            return xml ?? p.stateXML
        }
        // A plugin that lives on its own (a voice of a parallel block, say), outside every bin.
        // It carries NO link: an automatic copy of plain plugins joins an FX link (a bin) instead
        // of writing a `linkGroupID`, @see copiedRun.
        func copyLeaf(_ p: ObjectPlugin) -> ObjectPlugin {
            ObjectPlugin(id: UUID(), name: p.name, manufacturer: p.manufacturer,
                         identifier: p.identifier, formatName: p.formatName,
                         isEnabled: p.isEnabled, stateXML: liveState(p),
                         colorIndex: p.colorIndex,
                         sidechain: p.sidechain,
                         monoFold: p.monoFold).withTrims(of: p)
        }
        /// A bin's block copied as it is: fresh ids, the same bin, the same attachment (a detached
        /// block gives a detached copy, with its own output section).
        func copyBlock(_ p: ObjectPlugin, _ fb: FXLinkBlock) -> ObjectPlugin {
            var nb = fb
            // At any depth: a parallel block of the bin (format 50) and its branches get fresh ids too.
            nb.plugins = ObjectPlugin.mappingAllEntries(fb.plugins) { inst in
                var q = inst
                q.id = UUID()
                if !inst.isContainer { q.stateXML = liveState(inst) }
                return q
            }
            var np = p
            np.id = UUID()
            np.fxBlock = nb
            return np
        }
        func copySeries(_ plugins: [ObjectPlugin], topLevel: Bool) -> [ObjectPlugin] {
            var out: [ObjectPlugin] = []
            var i = 0
            while i < plugins.count {
                let p = plugins[i]
                if topLevel, Self.isFXLinkEligible(p) {
                    var run: [ObjectPlugin] = []
                    while i < plugins.count, Self.isFXLinkEligible(plugins[i]) { run.append(plugins[i]); i += 1 }
                    out.append(copiedRun(run, of: object, state: liveState))
                    continue
                }
                i += 1
                if p.isSendMarker {
                    // The copy of an object keeps its sends (same auxes): its markers go with them, each
                    // with an id of its own.
                    out.append(p.copiedSendMarker())
                } else if p.isChannelPick {
                    // A choice written on a cable travels with its cable, under an id of its own
                    // (a pick of a bin keeps its definition's `linkGroupID`).
                    out.append(p.copiedChannelPick())
                } else if let fb = p.fxBlock {
                    out.append(copyBlock(p, fb))
                } else if let rack = p.rack {
                    out.append(ObjectPlugin(id: UUID(), name: p.name, manufacturer: p.manufacturer,
                                            identifier: p.identifier, formatName: p.formatName,
                                            isEnabled: p.isEnabled,
                                            rack: PluginRack(voices: rack.voices.map { copySeries($0, topLevel: false) },
                                                             wetDb: rack.wetDb,
                                                             voiceMutes: rack.voiceMutes),
                                                             monoFold: p.monoFold).withTrims(of: p))
                } else {
                    out.append(copyLeaf(p))
                }
            }
            return out
        }
        let choice = copiedPluginsGesture?.choice ?? .link
        let copied: [ObjectPlugin]
        if fragmentsKeepPlugins {
            copied = ObjectPlugin.mappingAllEntries(object.plugins) { p in
                var q = p
                if !p.isContainer { q.stateXML = liveState(p) }
                return q
            }
        } else {
            copied = copySeries(choice == .none ? Self.chainWithoutPlugins(object.plugins) : object.plugins,
                                topLevel: choice == .link)
        }
        if !capturedStates.isEmpty {
            update(id: object.id) { obj in
                for (id, xml) in capturedStates { obj.plugins = Self.settingStateXML(id, xml, in: obj.plugins) }
            }
        }
        return copied
    }

    // MARK: - LINK between plugin instances

    /// The data for the overlay when a plugin's editor is open. Always: the source clip
    /// is highlighted (an "active" halo). If the plugin belongs to an FX link's bin: the hosts
    /// sharing the bin are highlighted too + joined by the star. Otherwise: a single clip.
    struct LinkOverlayInfo {
        let sourceObjectID: UUID        // the clip whose editor is open (an emphasised halo)
        let memberObjectIDs: [UUID]     // the clips to highlight (the source included; >1 if linked)
        /// The colour of the link: the BIN's (`FXLink.color`) for a plugin held by an FX link's
        /// block, whose members are the hosts sharing the bin; otherwise the identity colour OF
        /// THIS plugin (@see ObjectPlugin.color).
        let color: Color
        /// The palette index behind `color` (the bin's, or the plugin's own) — readable by a script.
        let colorIndex: Int
        /// The bin the source plugin belongs to, nil for a plain plugin.
        let fxLinkID: UUID?
    }

    /// The overlay of the plugin whose editor is open.
    var linkOverlayInfo: LinkOverlayInfo? {
        guard let pid = openEditorPluginID else { return nil }
        return linkOverlayInfo(forPlugin: pid)
    }

    /// The overlay a plugin would arm while its editor is open. A plugin held by an FX link's block
    /// takes the BIN's colour and joins the hosts that share the bin (attached blocks: a detached
    /// block has left the group, so it stands alone); any other plugin stands alone, in its own colour.
    func linkOverlayInfo(forPlugin pid: UUID) -> LinkOverlayInfo? {
        let refs = allPluginRefs()
        guard let src = refs.first(where: { $0.plugin.id == pid }) else { return nil }
        if let block = Self.enclosingFXBlock(of: pid, in: chainPlugins(src.objectID) ?? []),
           let fb = block.fxBlock {
            let link = fxLink(fb.linkID)
            let idx = link?.colorIndex ?? src.plugin.colorIndex
            var members: [UUID] = [src.objectID]
            if !fb.isDetached {
                for m in fxLinkAttachedMembers(fb.linkID) where !members.contains(m.hostID) {
                    members.append(m.hostID)
                }
            }
            return LinkOverlayInfo(sourceObjectID: src.objectID, memberObjectIDs: members,
                                   color: ObjekatPalette.plugin(idx), colorIndex: idx, fxLinkID: fb.linkID)
        }
        // Not in a bin → highlight the single edited clip.
        return LinkOverlayInfo(sourceObjectID: src.objectID, memberObjectIDs: [src.objectID],
                               color: src.plugin.color, colorIndex: src.plugin.colorIndex, fxLinkID: nil)
    }

    /// (Re)establishes on the engine side every link the model describes. Idempotent.
    /// Called at the end of `syncPlugins` → covers project loading, paste, split, groups.
    func rewireLinkGroups() {
        guard let engine else { return }
        adoptPendingFXSources()   // the originals of an automatic FX link join their bin first
        func walk(_ arr: [SoundObject]) {
            for obj in arr {
                // Instruments included: they live outside the FX chain (`instruments`) but
                // on the engine side they are in the same `_pluginMap`, hence linkable like the FX.
                // NOT the plugins its SENDS carry (INC 3): a send's plugin is never linked
                // (@see SendChain.sanitised) — this walk does not even look at them.
                for p in Self.flattenLeaves(obj.plugins) + obj.instruments where p.linkGroupID != nil {
                    engine.setPluginLinkGroup(p.id.uuidString, groupID: p.linkGroupID!.uuidString)
                }
                if case .group(let children, _) = obj.kind { walk(children) }
            }
        }
        walk(items)
        // The buses' chains: an FX link can sit on one, and its instances are mirrors like any
        // other.
        for s in stems {
            for p in Self.flattenLeaves(s.plugins) {
                if let g = p.linkGroupID, Self.enclosingFXBlock(of: p.id, in: s.plugins) != nil {
                    engine.setPluginLinkGroup(p.id.uuidString, groupID: g.uuidString)
                }
            }
        }
        // The instances are (re)made: their trims follow them (@see EditViewModel+Trims).
        syncAllPluginTrims()
    }

    /// Every (objectID, plugin) instance in the project, flattened (recursively).
    func allPluginRefs() -> [(objectID: UUID, plugin: ObjectPlugin)] {
        var out: [(UUID, ObjectPlugin)] = []
        func walk(_ arr: [SoundObject]) {
            for obj in arr {
                // Flattened leaves: includes the plugins in the parallel branches (excludes the
                // rack carriers). Without this, link/siblings would ignore the nested plugins.
                // The INSTRUMENT slot counts as an instance: it links, unlinks and
                // counts like an FX (@see transferInstrument).
                // And the plugins its SENDS carry (INC 3): `objectID` is the SENDER — to WRITE one of
                // them, resolve its chain host first (@see chainHost(holding:on:)).
                for p in SendChain.allRoots(of: obj) { out.append((obj.id, p)) }
                if case .group(let children, _) = obj.kind { walk(children) }
            }
        }
        walk(items)
        return out
    }

    /// An instance carried by a host, an FX chain **or** an instrument slot. The link does not tell
    /// the two apart: on the engine side they are in the same `_pluginMap` (@see setInstrument:).
    func hostedPlugin(_ pluginID: UUID, of hostID: UUID) -> ObjectPlugin? {
        if let p = leafPlugins(objectID: hostID).first(where: { $0.id == pluginID }) { return p }
        if let inst = inputInstrument(hostID), inst.id == pluginID { return inst }       // a MIDI input's instrument (E9)
        guard let o = find(id: hostID) else { return nil }
        if let p = o.instruments.first(where: { $0.id == pluginID }) { return p }
        return SendChain.sendPlugins(of: o).first { $0.id == pluginID }     // on one of its sends (INC 3)
    }

    // The two gestures a dragged card speaks when it lands on ANOTHER object — nothing = move,
    // ⌥ = an independent copy. They are the one-card doors onto `transferPlugins`, which is where
    // the rules really live: a selection of several cards takes exactly the same two, and two
    // implementations of "carry a plugin across" would be two places for the colour and the live
    // state to be got subtly wrong. (Sharing parameters between objects is the FX link's job.)
    // @see EditViewModel+PluginSelection

    /// A drag with NO modifier: moves the plugin from one clip to another (removed from the source).
    /// Keeps `linkGroupID` (the same logical plugin, another clip).
    func movePlugin(sourceObjectID: UUID, pluginID: UUID, targetObjectID: UUID) {
        transferPlugins([pluginID], from: sourceObjectID, to: targetObjectID, mode: .move)
    }

    /// A drag with ⌥: an INDEPENDENT copy of the plugin onto the target (a new UUID, no link).
    func copyPlugin(sourceObjectID: UUID, pluginID: UUID, targetObjectID: UUID) {
        transferPlugins([pluginID], from: sourceObjectID, to: targetObjectID, mode: .copy)
    }

    /// - Parameter rewireLinks: false only when the caller is draining `deferredChainCompiles`
    ///   itself and will call `rewireLinkGroups()` ONCE after the whole queue — every other
    ///   caller keeps the original, immediate behaviour (default true).
    func syncPlugins(_ object: SoundObject, rewireLinks: Bool = true) {
        guard engine != nil else { return }
        // A source object the automatic FX link creation promised to a bin, compiled BY VALUE here:
        // its plain plugins become the bin's block first (@see EditViewModel+FXLinkAuto).
        let chain = fxAdopting(object.plugins, for: object.id) ?? object.plugins
        // Recompiles the rack from the model (project loading, paste, split, groups).
        // The plugins that cannot be found stay in the model, off (M-PLG-12). enabled/bypass is
        // applied on the compiler side (setEnabled per leaf during the reconciliation).
        compileRack(objectID: object.id, plugins: chain, sends: object.sends)
        // (Re)establishes the links: the instance has just been (re)created, and so have its siblings.
        if rewireLinks { rewireLinkGroups() }
    }

    // MARK: - Deferred chain/instrument compiles (project loading)

    /// One entry of the queue a project load fills instead of compiling on the spot — the whole
    /// point of deferring is to let `ProjectLoader` drive the plugin phase (progress, breathing
    /// the run loop) rather than have every `syncAdd` recompile inline. An instrument is its OWN
    /// case (not folded into `.plugins`): instantiating a VSTi is the single most expensive step
    /// measured (1.2–5.2 s), so the progress bar must be able to name it and weigh it apart from
    /// an FX chain (@see project_load_progress_plan).
    enum DeferredChainCompile {
        case plugins(SoundObject)
        case instrument(SoundObject)
        /// An ARA source (Melodyne): its own case so the progress bar can weigh it (a first instance
        /// costs ~1.4 s) and so it is set AFTER the object's chain is queued behind it (@see engineAddClip).
        case ara(SoundObject)
    }

    /// Replaces every direct `syncPlugins`/`syncInstruments` call made while an object is (re)added
    /// to the engine (`engineAddClip`, `engineAddMidiClip`, `engineAddAux`, `syncAddGroup`): queues
    /// the compile when a load is in flight, compiles immediately otherwise. The single door so
    /// that no call site can forget the queue and compile "a little bit during loading" by accident.
    func scheduleChainCompile(_ entry: DeferredChainCompile) {
        if deferredChainCompiles != nil {
            deferredChainCompiles?.append(entry)
        } else {
            applyChainCompile(entry, rewireLinks: true)
        }
    }

    /// Executes one queued entry. `rewireLinks` is false while `ProjectLoader` drains the whole
    /// queue (it calls `rewireLinkGroups()` itself, once, after the last entry).
    func applyChainCompile(_ entry: DeferredChainCompile, rewireLinks: Bool) {
        switch entry {
        case .plugins(let object):
            syncPlugins(object, rewireLinks: rewireLinks)
        case .instrument(let object):
            syncInstruments(object, rewireLinks: rewireLinks)
        case .ara(let object):
            syncARASource(object)
        }
    }

    // MARK: - Plugin id uniqueness (audit)

    /// Plugin ids held more than once in the LIVE model (`items` + `stems`), each with the hosts
    /// involved. Empty is the invariant: the load repairs a file that breaks it
    /// (`PluginIDUniqueness.deduplicated`), so a non-empty answer mid-session means an in-app path
    /// minted a copy without fresh ids. Read by `debug.plugin_id_audit`.
    func duplicatePluginIDs() -> [(id: UUID, hosts: [UUID])] {
        PluginIDUniqueness.duplicates(items: items, stems: stems)
    }
}

