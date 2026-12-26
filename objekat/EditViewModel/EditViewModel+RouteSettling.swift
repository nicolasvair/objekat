import AppKit

// MARK: - What a gesture does to the sends and the keys (M-MIX-21, M-MIX-22)
//
// A route (a send, or a plugin's key) that the plan refuses is silent. Left at that, a move would hush a link without a
// word, and a later move would bring it back. So the routes are SETTLED after each gesture, once the button is up:
//
//  • a gesture that closes a LOOP asks: cut the send or the key at fault, or take the gesture back;
//  • a gesture that makes a send IMPOSSIBLE (its aux is no longer within reach) asks too;
//  • whatever the way, a send that cannot run ends up OFF, with its reason (`AuxSend.refusal`): never "on but silent",
//    so that nothing comes back alone.
//
// Asked on the model and not guessed before each gesture: twenty doors can move an object, one plan judges the result, and
// taking back is the gesture's own undo. A command asks nobody: `cut_routes: true` accepts, otherwise it is refused.

extension EditViewModel {

    /// The routes as the last gesture left them.
    struct SettledRoutes {
        var active: Set<BridgeRouteOwner> = []
        var refused: Set<BridgeRouteOwner> = []
        var undoDepth = 0
        var undoPushes = 0
    }

    private static let loops: Set<BridgeScope.Refusal> = [.cycle, .ancestorSource, .auxDescends]

    /// The hand's door, at the end of each bridge sync: waits for the button to be up, and leaves a running command to its own.
    func settleRoutesAfterGesture() {
        guard !routeSettlingScheduled else { return }
        guard commandsEditing == 0 else { return }
        if isLoadingProject { settledRoutes = nil }
        if NSEvent.pressedMouseButtons == 0, !isLoadingProject, !isRestoringTransport, !exportBlocksBridgeSync { settleRoutes(); return }
        routeSettlingScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            self.routeSettlingScheduled = false
            self.settleRoutesAfterGesture()
        }
    }

    func settleRoutes() {
        guard !isSettlingRoutes, !isRestoringTransport else { return }
        guard !isLoadingProject, !exportBlocksBridgeSync else { return }
        isSettlingRoutes = true
        defer { isSettlingRoutes = false }

        let topology = bridgeTopology()
        var refused = refusals(of: topology)
        let before = settledRoutes
        if !refused.isEmpty, let before {
            // The link at fault is the one this gesture brought: judged after those that were there.
            let order = topology.routes.indices.sorted { a, b in
                let (x, y) = (before.active.contains(topology.routeOwners[a]), before.active.contains(topology.routeOwners[b]))
                return x == y ? a < b : x
            }
            refused = refusals(of: (topology.nodes, order.map { topology.routes[$0] }, order.map { topology.routeOwners[$0] }))
        }
        guard !refused.isEmpty else { return keepSettled(topology.routeOwners, refused: []) }

        if let before {
            let new = refused.filter { !before.refused.contains($0.key) }
            let loops = new.filter { Self.loops.contains($0.value) }
            let lost = new.filter { $0.key.sendKey != nil && !Self.loops.contains($0.value) && before.active.contains($0.key) }
            let asked = loops.merging(lost) { a, _ in a }
            if !asked.isEmpty, !mayCut(asked, isLoop: !loops.isEmpty, since: before) {
                takeBack(to: before)
                let left = bridgeTopology()
                return keepSettled(left.routeOwners, refused: Set(refusals(of: left).keys))
            }
            cut(refused.filter { $0.key.sendKey != nil || loops[$0.key] != nil })
        } else {
            cut(refused.filter { $0.key.sendKey != nil })          // a project as it was read, an undo: nothing to ask
        }
        let left = bridgeTopology()
        keepSettled(left.routeOwners, refused: Set(refusals(of: left).keys))
    }

    private func keepSettled(_ owners: [BridgeRouteOwner], refused: Set<BridgeRouteOwner>) {
        settledRoutes = SettledRoutes(active: Set(owners).subtracting(refused), refused: refused,
                                      undoDepth: undoStack.count, undoPushes: undoPushCount)
    }

    private func refusals(of t: (nodes: [BridgeScope.Node], routes: [BridgeScope.Route], routeOwners: [BridgeRouteOwner]))
        -> [BridgeRouteOwner: BridgeScope.Refusal] {
        guard !t.routes.isEmpty else { return [:] }
        let plan: BridgeScope.Plan
        if let last = bridgeLastTopology, last.nodes == t.nodes, last.routes == t.routes { plan = last.plan }
        else { plan = BridgeScope.plan(nodes: t.nodes, routes: t.routes) }
        var out: [BridgeRouteOwner: BridgeScope.Refusal] = [:]
        // An end that no longer exists was deleted on purpose: its links leave with it, nothing to ask.
        for (i, why) in plan.refused where why != .unknownHost && why != .unknownSource { out[t.routeOwners[i]] = why }
        return out
    }

    /// Asks. True = cut. A step nobody made by hand (a job that ends with no window) has nobody to ask nor to take back.
    private func mayCut(_ asked: [BridgeRouteOwner: BridgeScope.Refusal], isLoop: Bool, since before: SettledRoutes) -> Bool {
        let lines = asked.map { routeLine($0.key, $0.value) }.sorted()
        let title = isLoop ? L("routes.loop.title") : L("routes.lost.title")
        let info = lines.joined(separator: "\n") + "\n\n" + (isLoop ? L("routes.loop.info") : L("routes.lost.info"))
        let canTakeBack = undoStack.count > before.undoDepth || undoPushCount != before.undoPushes
        guard canTakeBack, hasInterface || CommandQuestion.current != nil || dialogPolicy != .ask else {
            notify(title, info)
            return true
        }
        return confirm(title, info, yes: L(isLoop ? "routes.loop.cut" : "routes.lost.go"), no: L("routes.takeBack"),
                       api: "cut_routes")
    }

    /// The gesture, undone, with no redo left behind.
    private func takeBack(to before: SettledRoutes) {
        let steps = max(1, undoStack.count - before.undoDepth)
        for _ in 0..<steps where !undoStack.isEmpty { takeBackLastUndoPoint() }
    }

    /// In the gesture's own undo step.
    private func cut(_ routes: [BridgeRouteOwner: BridgeScope.Refusal]) {
        guard !routes.isEmpty else { return }
        let dirty = isDirty
        for (owner, why) in routes {
            switch owner {
            case .send(let sender, let aux):
                update(id: sender) { o in
                    guard let i = o.sends.firstIndex(where: { $0.auxID == aux }) else { return }
                    o.sends[i].enabled = false
                    o.sends[i].refusal = why.rawValue
                }
                syncSendEngine(objectID: sender, auxID: aux)
            case .plugin(let host, let plugin):
                writeSidechain(nil, on: plugin, host: host)
            }
        }
        isDirty = dirty
        scheduleBridgeSync()
    }

    private func routeLine(_ owner: BridgeRouteOwner, _ why: BridgeScope.Refusal) -> String {
        func name(_ id: UUID) -> String {
            if let s = stems.first(where: { $0.id == id }) { return s.id == mainStemID ? L("stem.main.name") : s.name }
            return find(id: id).map { displayName(of: $0) } ?? "?"
        }
        switch owner {
        case .send(let sender, let aux):
            return L("routes.line.send", name(sender), name(aux), Self.sendReasonText(why))
        case .plugin(let host, let plugin):
            let leaf = keyableLeaves(host).first { $0.id == plugin }
            return L("routes.line.key", leaf?.sidechain.map { name($0.sourceID) } ?? "?", leaf?.name ?? "?", name(host))
        }
    }
}
