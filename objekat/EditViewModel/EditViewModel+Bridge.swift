import Foundation

// The audio bridge, model side: which plugin's sidechain input is keyed by which object or stem,
// and the sync that lays it down in the engine (docs/plan_sidechain.md §5.9–§5.11).
//
// The model is the SOLE authority. A key is `ObjectPlugin.sidechain` — written, saved, copied and
// undone like any other field of the plugin. Everything derived from it (is the route valid? which
// units must run after which? at which rank?) is computed by `BridgeScope.plan` on every sync and
// NEVER stored — the lesson of `automationTouchOrder`: anything recorded outside the undo stack
// makes objects unrecoverable if the snapshot compares it. The engine side (the tap plugins, the
// wires, the ranks) is a projection, rebuilt from the plan by `syncBridge`.
//
// `BridgeScope` is where the rules live (scope, cycles, what a deleted source becomes). This file
// only reads the model into its vocabulary, asks, and pushes the answer.

/// Why `setSidechain` refused.
enum BridgeSidechainError: Error, Equatable {
    case notAPlugin                          // the id is not a leaf plugin or instrument of that host
    case refused(BridgeScope.Refusal)        // the rules say no
    case cannotSidechain                     // the live plugin has no sidechain input (or is still loading)
}

extension EditViewModel {

    // MARK: - Reading the model

    /// The nodes of the model in `BridgeScope`'s terms: every object (depth first, array order), then
    /// the stems (the first is the Main). What the send rules (`sendScopeIndex`) read on their own.
    func bridgeNodes() -> [BridgeScope.Node] {
        var nodes: [BridgeScope.Node] = []
        let main = mainStemID
        func walk(_ array: [SoundObject], parent: UUID?) {
            for o in array {
                let kind: BridgeScope.Kind
                if case .group = o.kind { kind = .group } else if o.isAux { kind = .aux } else { kind = .object }
                // A child follows its top-level ancestor: only a top-level object names its stem.
                let stem: UUID? = parent == nil ? ((o.stemID == nil || o.stemID == main) ? nil : o.stemID) : nil
                nodes.append(BridgeScope.Node(id: o.id, kind: kind, parent: parent, stem: stem))
                if case .group(let children, _) = o.kind { walk(children, parent: o.id) }
            }
        }
        walk(items, parent: nil)
        for s in stems {
            nodes.append(BridgeScope.Node(id: s.id, kind: s.id == main ? .main : .stem, parent: nil, stem: nil))
        }
        return nodes
    }

    /// Is this send ALIVE — worth laying in the engine at all? Cut or at -∞ with no curve, it costs
    /// nothing and blocks nothing; a CURVE needs the plugin even when the static level is -∞.
    func isSendAlive(_ send: AuxSend, on object: SoundObject) -> Bool {
        send.enabled && (!send.isSilent || isAutomated(.send(auxID: send.auxID), on: object))
    }

    /// The model in `BridgeScope`'s terms: the nodes (@see bridgeNodes) and one route per plugin that
    /// carries a key — the leaves of every chain (racks and FX link blocks walked down) and the
    /// instruments — followed, after each object's keys, by one route per ALIVE send (in `sends`
    /// order). `routeOwners[i]` names the owner
    /// of `routes[i]`.
    func bridgeTopology() -> (nodes: [BridgeScope.Node], routes: [BridgeScope.Route],
                              routeOwners: [BridgeRouteOwner]) {
        let nodes = bridgeNodes()
        var routes: [BridgeScope.Route] = []
        var owners: [BridgeRouteOwner] = []

        func collectLeaves(_ plugins: [ObjectPlugin], into out: inout [ObjectPlugin]) {
            for p in plugins {
                if p.isChainMarker { continue }       // the place of a send, not a plugin
                if let rack = p.rack { for voice in rack.voices { collectLeaves(voice, into: &out) } }
                else if let block = p.fxBlock { collectLeaves(block.plugins, into: &out) }
                else { out.append(p) }
            }
        }
        func addRoutes(host: UUID, chain: [ObjectPlugin], instruments: [ObjectPlugin], onSends: [ObjectPlugin] = []) {
            var leaves: [ObjectPlugin] = []
            collectLeaves(chain, into: &leaves)
            collectLeaves(instruments, into: &leaves)
            // A keyed plugin a SEND carries (INC 3): its reader sits in the sender's clip like a
            // trunk leaf's — the route's host is the SENDER.
            collectLeaves(onSends, into: &leaves)
            for p in leaves {
                guard let key = p.sidechain else { continue }
                routes.append(BridgeScope.Route(source: key.sourceID, host: host, consumer: .sidechain(plugin: p.id)))
                owners.append(.plugin(host: host, plugin: p.id))
            }
        }
        func walk(_ array: [SoundObject]) {
            for o in array {
                addRoutes(host: o.id, chain: o.plugins, instruments: o.instruments,
                          onSends: SendChain.sendPlugins(of: o))
                // An aux sends like any object since format 42 (the plan refuses what would loop).
                for send in o.sends where isSendAlive(send, on: o) {
                    routes.append(BridgeScope.Route(source: o.id, host: send.auxID, consumer: .auxInput(sender: o.id)))
                    owners.append(.send(sender: o.id, aux: send.auxID))
                }
                if case .group(let children, _) = o.kind { walk(children) }
            }
        }
        walk(items)
        for s in stems { addRoutes(host: s.id, chain: s.plugins, instruments: []) }
        return (nodes, routes, owners)
    }

    /// The send rules over the current tree, built once per change of `items` / `stems`. What
    /// `canRouteSend`, the offer (`reachableAuxes`) and the inspector read instead of each carrying a
    /// copy of the rule.
    var sendScopeIndex: BridgeScope.SendIndex {
        _ = items
        if let sendScopeIndexCache { return sendScopeIndexCache }
        let index = BridgeScope.SendIndex(nodes: bridgeNodes())
        sendScopeIndexCache = index
        return index
    }

    // MARK: - Syncing the engine

    /// An export is going on that the live Edit must not be touched for: a direct render, a render on a copy
    /// launched from the project in front, or a render of the queue while its clone is being made.
    var exportBlocksBridgeSync: Bool {
        if let job = exportJob, job.isRunning, !(job.rendersFromSnapshot && job.phase != .preparing) { return true }
        if let batch = exportBatch, batch.isActive, !batch.source.isSnapshot { return true }
        return false
    }

    /// Coalesces to ONE `syncBridge()` per main run-loop turn: a drag writes `items` on every frame.
    func scheduleBridgeSync() {
        guard !bridgeSyncScheduled else { return }
        bridgeSyncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.bridgeSyncScheduled = false
            self.syncBridge()
        }
    }

    /// Reads the model, asks `BridgeScope` for the plan, and lays it down: taps, keys, ranks, in one
    /// engine transaction. The common case — no route anywhere and nothing laid before — costs one
    /// tree walk. An unchanged topology reuses the cached plan (the comparison skips `BridgeScope.plan`
    /// only) but STILL pushes it: the engine can have changed under an unchanged model (a chain remade,
    /// an AU re-instantiated, a clip recreated at rank 0), and every engine call is idempotent — it
    /// marks the transaction dirty, hence rebuilds, only on a real change.
    /// `pushingAutomation: false` for the caller that pushes the curves itself right after
    /// (`resyncAllSends`).
    /// `force`: the caller (adding to the export queue) needs the engine to follow the model NOW and
    /// has made sure no DIRECT render is reading the live Edit — a render on a copy owns its own.
    func syncBridge(pushingAutomation: Bool = true, force: Bool = false) {
        guard let engine else { return }
        // Never modify the Edit during an export (the engine's own rule). Try again shortly: the
        // model may have changed in the meantime and nothing else would sync it. A render of the export
        // QUEUE does not count, once it is under way: it clones a copy frozen earlier and owns that clone,
        // so the live engine goes on following the model (editing another tab meanwhile is its whole point).
        if !force, exportBlocksBridgeSync {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.scheduleBridgeSync()
            }
            return
        }
        // Who feeds which aux is part of what a solo makes heard — the auxes a soloed sender opens, the
        // senders a soloed aux pulls in (@see recomputeSoloAudible, wetListening): a send created, cut,
        // switched or refused DURING a solo recomposes it, once the engine holds the new sends.
        // (An object deleted takes its solo out of the listening, an undo brings both back: `soloIsStored`.)
        defer { if soloIsStored { refreshSolo() } }

        pruneOrphanSends()     // an aux deleted since the last sync: the sends that named it go with it
        let topology = bridgeTopology()
        // The MATERIALISATION rule (INC 3, docs/plan_sends_rework.md §D.2.A.g): a send that is not
        // alive but CARRIES plugins is laid all the same — disabled, no route, no reader — so that its
        // plugins stay loaded with their editors. Not a route of the plan: it blocks nothing.
        let carriers = deadSendCarriers()
        if topology.routes.isEmpty && carriers.isEmpty && !bridgeEngineHasTaps {
            if bridgePlan != BridgeScope.Plan() { bridgePlan = BridgeScope.Plan() }
            if !bridgeRouteStatus.isEmpty { bridgeRouteStatus = [:] }
            if !sendRouteStatus.isEmpty { sendRouteStatus = [:] }
            bridgeLaidSends = []
            bridgeLastTopology = nil
            return
        }
        let plan: BridgeScope.Plan
        if let last = bridgeLastTopology, last.nodes == topology.nodes, last.routes == topology.routes {
            plan = last.plan
        } else {
            plan = BridgeScope.plan(nodes: topology.nodes, routes: topology.routes)
        }

        var status: [UUID: BridgeScope.Refusal] = [:]
        var sendStatus: [SendKey: BridgeScope.Refusal] = [:]
        for (i, why) in plan.refused where topology.routeOwners.indices.contains(i) {
            switch topology.routeOwners[i] {
            case .plugin(_, let plugin): status[plugin] = why
            case .send(let sender, let aux): sendStatus[SendKey(sender: sender, aux: aux)] = why
            }
        }
        // Written only on change: both are observed, and an equal value assigned at every sync would
        // invalidate every view that reads them.
        if plan != bridgePlan { bridgePlan = plan }
        if status != bridgeRouteStatus { bridgeRouteStatus = status }
        // `sendRouteStatus` is written AFTER the engine laid the sends: a send whose plugin the engine
        // could not insert (a full chain) joins the plan's refusals, and writing twice per sync would
        // flicker every view that reads it.

        engine.beginBridgeSync()
        // Sorted: the order the engine sees must not depend on a dictionary's.
        for (source, rank) in plan.taps.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            engine.ensureBridgeTap(forSource: source.uuidString, rank: rank)
        }
        for (i, route) in topology.routes.enumerated() where topology.routeOwners.indices.contains(i) {
            guard let pluginID = topology.routeOwners[i].pluginID else { continue }     // a send: below
            let plugin = pluginID.uuidString
            if plan.refused[i] == nil {
                engine.setSidechain(forPlugin: plugin, source: route.source.uuidString, rank: plan.readerRanks[i] ?? 0)
            } else {
                engine.setSidechain(forPlugin: plugin, source: nil, rank: 0)     // refused: silent
            }
        }
        for (id, rank) in plan.rootRanks.sorted(by: { $0.key.uuidString < $1.key.uuidString }) { engine.setBridgeRank(rank, forID: id.uuidString) }
        for (id, rank) in plan.auxRanks.sorted(by: { $0.key.uuidString < $1.key.uuidString }) { engine.setBridgeRank(rank, forID: id.uuidString) }
        for (id, rank) in plan.innerRanks.sorted(by: { $0.key.uuidString < $1.key.uuidString }) { engine.setBridgeRank(rank, forID: id.uuidString) }

        // The sends the plan accepts: one engine-only plugin each, at the end of the sender's chain.
        // `0` = the engine could not lay it yet (its aux is not born): it is NOT counted as laid, so
        // the next sync — which the aux's birth provokes — finds it new. `-1` = the sender's list is
        // full: refused, with a reason (`chainFull`). `2` = a brand-new plugin, whose curve is gone:
        // the automation is pushed again below.
        var laid: Set<SendKey> = []
        var bornAgain = false
        // A send plugin that is NEW in the engine and carries plugins in the model has an empty
        // mini-chain: its sender's chain is compiled again (the compile owns that content).
        var refill: [UUID] = []
        for i in plan.sendRoutes where topology.routeOwners.indices.contains(i) {
            guard let key = topology.routeOwners[i].sendKey else { continue }
            let entry = sendEntry(from: key.sender, to: key.aux)
            let level = entry?.levelDb ?? sendMinDb
            let gated = sendIsGated(sender: key.sender, aux: key.aux)
            let result = engine.ensureBridgeSend(from: key.sender.uuidString, toAux: key.aux.uuidString,
                                                 levelDb: level, gated: gated,
                                                 position: Self.enginePosition(of: find(id: key.sender)?.sendPosition(auxID: key.aux)),
                                                 alive: true)
            if result > 0 { laid.insert(key) }
            if result == 2 { bornAgain = true }
            if result == 2, entry?.plugins.isEmpty == false, !refill.contains(key.sender) { refill.append(key.sender) }
            if result < 0 { sendStatus[key] = .chainFull }      // the engine's own verdict
        }
        var laidCarriers = 0
        for key in carriers {
            let entry = sendEntry(from: key.sender, to: key.aux)
            let result = engine.ensureBridgeSend(from: key.sender.uuidString, toAux: key.aux.uuidString,
                                                 levelDb: entry?.levelDb ?? sendMinDb,
                                                 gated: sendIsGated(sender: key.sender, aux: key.aux),
                                                 position: Self.enginePosition(of: find(id: key.sender)?.sendPosition(auxID: key.aux)),
                                                 alive: false)
            if result > 0 { laidCarriers += 1 }
            if result == 2, !refill.contains(key.sender) { refill.append(key.sender) }
        }
        engine.commitBridgeSync()
        if sendStatus != sendRouteStatus { sendRouteStatus = sendStatus }

        bridgeEngineHasTaps = !plan.taps.isEmpty || !laid.isEmpty || laidCarriers > 0
        bridgeLaidSends = laid
        bridgeLastTopology = (topology.nodes, topology.routes, plan)
        pushShutKeys()
        // Not during a load: the deferred queue compiles every chain itself, after this.
        if deferredChainCompiles == nil {
            for sender in refill { compileRack(objectID: sender) }
        }
        if bornAgain && pushingAutomation { pushAllAutomation() }
        settleRoutesAfterGesture()
    }

    /// The sends that are NOT alive but carry plugins, and that the static scope allows — in tree
    /// order (@see the materialisation rule in `syncBridge`). `bridgeLaidSends` never holds them: it
    /// means "laid AND alive" (the hot level path, the gate).
    func deadSendCarriers() -> [SendKey] {
        var out: [SendKey] = []
        func walk(_ array: [SoundObject]) {
            for o in array {
                for send in o.sends where !send.plugins.isEmpty && !isSendAlive(send, on: o)
                    && sendScopeIndex.staticRefusal(sender: o.id, aux: send.auxID) == nil {
                    out.append(SendKey(sender: o.id, aux: send.auxID))
                }
                if case .group(let children, _) = o.kind { walk(children) }
            }
        }
        walk(items)
        return out
    }

    /// The engine's code for a send's position (OBJBridgeSendPlugin::TapPosition): 0 post-fader,
    /// 1 pre-fader, 2 input, 3 on the trunk (the root order of the last compile places it).
    static func enginePosition(of position: SendPosition?) -> Int {
        switch position {
        case .none, .some(.postFader): return 0
        case .some(.preFader):         return 1
        case .some(.input):            return 2
        case .some(.chain):            return 3
        }
    }

    /// Plugin id → why its key is refused, computed NOW from the model (pure: no engine call, no
    /// published state touched). What a READING command answers with, so that it never depends on
    /// whether the coalesced sync has run yet.
    func bridgeStatusNow() -> [UUID: BridgeScope.Refusal] {
        let topology = bridgeTopology()
        if topology.routes.isEmpty { return [:] }
        let plan = BridgeScope.plan(nodes: topology.nodes, routes: topology.routes)
        var status: [UUID: BridgeScope.Refusal] = [:]
        for (i, why) in plan.refused where topology.routeOwners.indices.contains(i) {
            if let plugin = topology.routeOwners[i].pluginID { status[plugin] = why }
        }
        return status
    }

    /// The same for the SENDS: (sender, aux) → why it is refused, computed NOW from the model. The
    /// ENGINE's one verdict (`chainFull`: the sender's list had no room) cannot be computed from the
    /// model: it is the last sync's, kept while the send is still in the plan.
    func sendStatusNow() -> [SendKey: BridgeScope.Refusal] {
        let topology = bridgeTopology()
        if topology.routes.isEmpty { return [:] }
        let plan = BridgeScope.plan(nodes: topology.nodes, routes: topology.routes)
        var status: [SendKey: BridgeScope.Refusal] = [:]
        for (i, why) in plan.refused where topology.routeOwners.indices.contains(i) {
            if let key = topology.routeOwners[i].sendKey { status[key] = why }
        }
        for (key, why) in sendRouteStatus where why == .chainFull && status[key] == nil {
            if plan.sendRoutes.contains(where: { topology.routeOwners.indices.contains($0)
                                                  && topology.routeOwners[$0].sendKey == key }) {
                status[key] = why
            }
        }
        return status
    }

    // MARK: - Gestures

    /// The chain a plugin id lives in: the host's `plugins`, or (an object) its `instruments`.
    private func bridgeLeafExists(_ pluginID: UUID, host: UUID) -> Bool {
        func has(_ plugins: [ObjectPlugin]) -> Bool {
            plugins.contains { p in
                if p.isChainMarker { return false }
                if let rack = p.rack { return rack.voices.contains { has($0) } }
                if let block = p.fxBlock { return has(block.plugins) }
                return p.id == pluginID
            }
        }
        if let chain = chainPlugins(host), has(chain) { return true }
        if let o = find(id: host), has(o.instruments) { return true }
        if let o = find(id: host), has(SendChain.sendPlugins(of: o)) { return true }     // on one of its sends
        return false
    }

    /// `plugins` with the key of leaf `pluginID` replaced, or nil if it is not in them.
    private static func settingSidechain(_ key: SidechainSource?, on pluginID: UUID,
                                         in plugins: [ObjectPlugin]) -> [ObjectPlugin]? {
        var found = false
        let out: [ObjectPlugin] = plugins.map { p in
            var q = p
            if let rack = p.rack {
                var voices: [[ObjectPlugin]] = []
                for v in rack.voices {
                    if let nv = settingSidechain(key, on: pluginID, in: v) { voices.append(nv); found = true }
                    else { voices.append(v) }
                }
                q.rack?.voices = voices
            } else if let block = p.fxBlock {
                if let inner = settingSidechain(key, on: pluginID, in: block.plugins) {
                    q.fxBlock?.plugins = inner
                    found = true
                }
            } else if p.id == pluginID && !p.isChainMarker {
                q.sidechain = key
                found = true
            }
            return q
        }
        return found ? out : nil
    }

    /// Keys (`source`) or un-keys (nil) a plugin's sidechain input. Throws when the plugin is not a
    /// leaf of `host`'s chain, when the rules refuse the source (`BridgeScope.candidates`), or when
    /// the live instance has no sidechain input. One undo point; the key is PATCHABLE on undo (no
    /// rebuild, no AU reload — @see `adoptingPluginStates`). On an attached FX link instance the key
    /// belongs to the DEFINITION and is mirrored on every attached instance; on a detached one, only
    /// that instance.
    func setSidechain(host: UUID, plugin: UUID, source: UUID?) throws {
        // A send's mini-chain named as the host: the route's host is the SENDER (the object whose clip
        // the reader sits in); the write below finds the chain that holds the plugin.
        let host = chainOwnerObjectID(host)
        guard bridgeLeafExists(plugin, host: host) else { throw BridgeSidechainError.notAPlugin }

        if let source {
            let topology = bridgeTopology()
            let replacing = topology.routeOwners.firstIndex { $0.pluginID == plugin }
            let verdict = BridgeScope.candidates(host: host, nodes: topology.nodes, routes: topology.routes,
                                                 replacing: replacing)
            if let entry = verdict.first(where: { $0.id == source }) {
                if let why = entry.refusal { throw BridgeSidechainError.refused(why) }
            } else {
                // Not a node: the host itself, or something that does not exist.
                throw BridgeSidechainError.refused(source == host ? .selfSource : .unknownSource)
            }
            if let engine, !engine.pluginCanSidechain(plugin.uuidString) { throw BridgeSidechainError.cannotSidechain }
        }

        pushUndo()
        writeSidechain(source.map { SidechainSource(sourceID: $0) }, on: plugin, host: host)
    }

    /// The write alone: no question, no undo point (@see setSidechain, settleRoutes).
    func writeSidechain(_ key: SidechainSource?, on plugin: UUID, host: UUID) {

        if let def = fxDefinition(ofInstance: plugin, on: host), let li = fxLinkIndex(def.linkID),
           fxLinks[li].definitionLeaves.contains(where: { $0.id == def.definitionID }) {
            // At any depth (a branch of a parallel block of the bin, format 50).
            fxLinks[li].plugins = Self.updatingEntry(def.definitionID, in: fxLinks[li].plugins) { $0.sidechain = key }
            for m in fxLinkAttachedMembers(def.linkID) {
                updateChainPlugins(m.hostID) { chain in
                    chain = Self.updatingBlock(m.block.id, in: chain) { b in
                        guard var block = b.fxBlock else { return }
                        block.plugins = ObjectPlugin.mappingAllEntries(block.plugins) { inst in
                            guard inst.linkGroupID == def.definitionID else { return inst }
                            var q = inst
                            q.sidechain = key
                            return q
                        }
                        b.fxBlock = block
                    }
                }
            }
        } else if let updated = chainPlugins(host).flatMap({ Self.settingSidechain(key, on: plugin, in: $0) }) {
            updateChainPlugins(host) { $0 = updated }
        } else if let o = find(id: host), let updated = Self.settingSidechain(key, on: plugin, in: o.instruments) {
            update(id: host) { $0.instruments = updated }
        } else {
            // On one of the object's sends (INC 3).
            let sendHost = chainHost(holding: plugin, on: host)
            if sendHost != host, let updated = chainPlugins(sendHost).flatMap({ Self.settingSidechain(key, on: plugin, in: $0) }) {
                updateChainPlugins(sendHost) { $0 = updated }
            }
        }
        isDirty = true
        syncBridge()
    }

    /// The sources a plugin's key menu can offer, each allowed or refused (with the reason). The Main
    /// is left out (it is never a source); auxes are listed, refused. Names are what the user sees.
    /// `among` restricts the nodes evaluated (the menu offers a few, not every object).
    func sidechainCandidates(host: UUID, plugin: UUID, among: Set<UUID>? = nil)
        -> [(id: UUID, kind: BridgeScope.Kind, name: String, refusal: BridgeScope.Refusal?)] {
        let topology = bridgeTopology()
        let replacing = topology.routeOwners.firstIndex { $0.pluginID == plugin }
        let kinds = Dictionary(topology.nodes.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a })
        return BridgeScope.candidates(host: host, nodes: topology.nodes, routes: topology.routes,
                                      replacing: replacing, among: among).compactMap { entry in
            guard let kind = kinds[entry.id], kind != .main else { return nil }
            let name: String
            if let s = stems.first(where: { $0.id == entry.id }) { name = s.name }
            else if let o = find(id: entry.id) { name = displayName(of: o) }
            else { name = entry.id.uuidString }
            return (id: entry.id, kind: kind, name: name, refusal: entry.refusal)
        }
    }

    // MARK: - What the signal view shows (the card's Sidechain menu and badge)

    /// The reason a key is refused, for a person. A literal key per case, so that the catalogue's
    /// orphan check sees them used.
    static func sidechainReasonText(_ why: BridgeScope.Refusal) -> String {
        switch why {
        case .unknownSource, .unknownHost: return L("plugin.sidechain.reason.unknownSource")
        case .selfSource:                  return L("plugin.sidechain.reason.selfSource")
        case .ancestorSource:              return L("plugin.sidechain.reason.ancestorSource")
        case .auxSource:                   return L("plugin.sidechain.reason.auxSource")
        case .mainSource:                  return L("plugin.sidechain.reason.mainSource")
        case .cycle:                       return L("plugin.sidechain.reason.cycle")
        // Send-only refusals: a key never meets them (`staticRefusal` branches on the consumer).
        case .hostNotAux, .stemSource, .outOfStem, .auxDescends, .chainFull: return Self.sendReasonText(why)
        }
    }

    /// The reason a SEND is refused, for a person (docs/plan_sends_rework.md §A.3). A literal key per case.
    static func sendReasonText(_ why: BridgeScope.Refusal) -> String {
        switch why {
        case .unknownSource, .unknownHost: return L("send.reason.unknown")
        case .hostNotAux:                  return L("send.reason.hostNotAux")
        case .selfSource:                  return L("send.reason.selfSource")
        // A send is never refused `auxSource` since an aux may send (format 42): the case only keeps the switch
        // exhaustive (the key it used to read is gone).
        case .auxSource:                   return L("plugin.sidechain.reason.auxSource")
        case .auxDescends:                 return L("send.reason.auxDescends")
        case .mainSource, .stemSource:     return L("send.reason.stemSource")
        case .ancestorSource:              return L("send.reason.ancestorSource")
        case .outOfStem:                   return L("send.reason.outOfStem")
        case .cycle:                       return L("send.reason.cycle")
        case .chainFull:                   return L("send.reason.chainFull")
        }
    }

    /// One line about a plugin's key — "Key: Kick", or "Key inactive: loop" — nil when it has none.
    func sidechainBadge(plugin: UUID, host: UUID) -> SidechainBadge? {
        guard let leaf = keyableLeaves(host).first(where: { $0.id == plugin }),
              let key = leaf.sidechain else { return nil }
        let name: String
        if let s = stems.first(where: { $0.id == key.sourceID }) { name = s.id == mainStemID ? L("stem.main.name") : s.name }
        else if let o = find(id: key.sourceID) { name = displayName(of: o) }
        else { name = "?" }
        if let why = bridgeRouteStatus[plugin] {
            return SidechainBadge(text: L("plugin.sidechain.inactive", Self.sidechainReasonText(why)), active: false)
        }
        return SidechainBadge(text: L("plugin.sidechain.badge", name), active: true)
    }
}

/// A plugin's key, as the card says it.
struct SidechainBadge: Equatable {
    var text: String
    var active: Bool
}

