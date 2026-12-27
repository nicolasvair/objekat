import Foundation

// What a send follows (M-MIX-14, S-MIX-12, S-MIX-16): the volume and the pan of its object, and of every group between
// the object and the aux, curves included, unless its switch cuts them. The windows and the fades act in any case.
//
// The engine lays them on the send's copy from the MODEL's values (@see OBJFollowMix.h): the objects' own faders carry the
// listening too, and a solo of the aux silences the groups while their children's sends must go on.

extension EditViewModel {

    /// Whether the engine takes this send BEFORE its object's fader: everywhere but at the end of the chain, and there
    /// too when it does not follow the volume, or carries plugins (the volume acts after them, S-MIX-12).
    static func tapsBeforeFader(_ send: AuxSend, of object: SoundObject) -> Bool {
        object.sendPosition(auxID: send.auxID) != .end || !send.followsMix || !send.plugins.isEmpty
    }

    /// The engine's code for the place of a send (OBJBridgeSendPlugin::TapPosition).
    func enginePosition(of key: SendKey) -> Int {
        guard let object = find(id: key.sender), let send = object.sends.first(where: { $0.auxID == key.aux }) else { return 0 }
        switch object.sendPosition(auxID: key.aux) {
        case .input?: return 2
        case .chain?: return 3
        default:      return Self.tapsBeforeFader(send, of: object) ? 1 : 0
        }
    }

    /// The groups a send goes through on its way: those that hold the sender and not the aux, nearest first.
    func groupsBetween(sender: UUID, aux: UUID) -> [UUID] {
        let parents = parentIDMap()
        var above: Set<UUID> = []
        var a = parents[aux]
        while let x = a { above.insert(x); a = parents[x] }
        var out: [UUID] = []
        var g = parents[sender]
        while let x = g, !above.contains(x) { out.append(x); g = parents[x] }
        return out
    }

    /// Pushes the mix of `object` to the sends that take it from the model. Free when none does.
    func pushFollowMix(_ object: SoundObject) {
        guard let engine, followMixKeys.contains(object.id) else { return }
        func points(_ ref: ParamRef) -> [[String: Any]] {
            // A controller holds the parameter: the value it writes rules, like on the object's own fader.
            guard !controlRuntime.automationOverrides.contains(where: { $0.objectID == object.id && $0.ref == ref }) else { return [] }
            return modelCurvePoints(ref, on: object)
        }
        engine.setFollowMixForID(object.id.uuidString, gainDb: object.volume, pan: object.pan,
                                 gainPoints: points(.volume), panPoints: points(.pan))
    }

    /// Before the engine lays the sends: the objects they follow, and their mix.
    func settleFollowMixes(_ sends: [SendKey]) {
        followMixKeys = sends.reduce(into: []) { keys, s in
            keys.insert(s.sender)
            keys.formUnion(groupsBetween(sender: s.sender, aux: s.aux))
        }
        for id in followMixKeys { if let o = find(id: id) { pushFollowMix(o) } }
    }

    /// The switch of a send. False: no such send. Takes no undo point.
    @discardableResult
    func setSendFollowsMix(from objectID: UUID, to auxID: UUID, _ follows: Bool) -> Bool {
        guard let send = sendEntry(from: objectID, to: auxID) else { return false }
        guard send.followsMix != follows else { return true }
        update(id: objectID) { o in
            for i in o.sends.indices where o.sends[i].auxID == auxID { o.sends[i].followsMix = follows }
        }
        scheduleBridgeSync()
        isDirty = true
        return true
    }

    // MARK: - A project of before format 57

    /// The objects whose sends no longer sound as they did in a file older than format 57: a group on their way has a
    /// volume, a pan, a fade or an edge that did not act on them, or their plugins now come before the volume.
    static func sendsHeardDifferently(_ items: [SoundObject], from version: Int) -> [SoundObject] {
        guard version < 57 else { return [] }
        func mixes(_ o: SoundObject) -> Bool {
            o.volume != 0 || o.pan != 0 || o.automation.contains { ($0.param == .volume || $0.param == .pan) && !$0.points.isEmpty }
        }
        func ids(_ o: SoundObject) -> Set<UUID> {
            guard case .group(let children, _) = o.kind else { return [o.id] }
            return children.reduce(into: [o.id]) { $0.formUnion(ids($1)) }
        }
        var out: [SoundObject] = []
        func walk(_ o: SoundObject, above: [(group: SoundObject, holds: Set<UUID>)]) {
            let changed = o.sends.contains(where: { (send: AuxSend) -> Bool in
                let level = o.automation.contains { $0.param == .send(auxID: send.auxID) && !$0.points.isEmpty }
                guard send.enabled, send.levelDb > sendMinDb || level else { return false }
                if send.followsMix, !send.plugins.isEmpty, mixes(o) { return true }
                return above.contains { g, holds in
                    guard !holds.contains(send.auxID) else { return false }
                    return (send.followsMix && mixes(g)) || g.fadeIn > 0 || g.fadeOut > 0 || g.loopEnabled
                        || (!g.isInfinite && (o.isInfinite || o.startTime < g.startTime - 1e-6 || o.startTime + o.duration > g.startTime + g.duration + 1e-6))
                }
            })
            if changed { out.append(o) }
            guard case .group(let children, _) = o.kind else { return }
            let next = above + [(o, ids(o))]
            for c in children { walk(c, above: next) }
        }
        for o in items { walk(o, above: []) }
        return out
    }

    /// Says it once the project is there, with the list (S-MIX-16).
    func tellSendsHeardDifferently() {
        guard let names = lastProjectLoad?.sendsHeardDifferently, !names.isEmpty else { return }
        let shown = names.prefix(12).map { "\u{2022} " + $0 } + (names.count > 12 ? ["\u{2026}"] : [])
        let title = L("load.sends57.title"), info = L("load.sends57.info", shown.joined(separator: "\n"))
        guard dialogPolicy == .ask, hasInterface, CommandQuestion.current == nil else { return notify(title, info) }
        DispatchQueue.main.async { self.notify(title, info, style: .informational) }      // once the tab is in place
    }
}
