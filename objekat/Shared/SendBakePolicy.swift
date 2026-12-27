import Foundation

// What becomes of the sends that tap INSIDE a chain when that chain is baked into a wave
// (docs/plan_sends_rework.md §A.i, question Q-U6, confirmed: the user is ASKED at the moment of the
// operation).
//
// A consolidated object is created by rendering the object — its plugin chain included — into a wave;
// the placement that replaces it has NO chain left. A send at the end that
// follows the volume keeps its meaning. A send at
// `input` or `chain(i)` taps a signal that no longer exists after the bake: its marker would die with
// the chain, and its `input` would silently become the baked signal. So it is CONCERNED, and the
// operation must first be told what to do with it:
//
//     fold     the send goes to the end, following the volume (its marker, if any, goes; its level, its curve and its
//              PLUGINS stay: a fold changes where the send is taken, not what it is)
//     remove   the send is deleted (entry, marker, automation lane aimed at it, its plugins and the
//              lanes aimed at them)
//     refuse   nothing is changed and the operation does not start (the default of the API)
//
// A send at the end that does NOT follow the volume is concerned like them (M-MIX-25): the bake renders the object's fader into the wave, and the
// send would no longer hear the same level.
//
// A GROUP also loses what its children send OUTSIDE it: inside the wave there is no child left to send. Nothing can be
// folded there, so those sends are only LISTED (`isLost`): going on, whatever the choice, is accepting to lose them.
//
// PURE: no engine, no view-model. The view-model asks (`EditViewModel+SendBake`), then calls
// `resolve` on the model BEFORE the existing bake path runs; that path is otherwise untouched.
//
//     swiftc -parse-as-library <the files of tools/test_send_bake_policy.swift's header> \
//         tools/test_send_bake_policy.swift -o /tmp/tsbp && /tmp/tsbp

enum SendBakePolicy {

    /// What to do with the concerned sends. The raw values are the API's `mid_chain_sends`.
    enum Choice: String, CaseIterable {
        case refuse, fold, remove
    }

    /// One send that the bake would break.
    struct Concerned: Equatable {
        let objectID: UUID
        let objectName: String
        let auxID: UUID
        let position: SendPosition
        /// The send of a child of the baked group towards an aux outside it: it goes with the child.
        var isLost = false
    }

    /// True for the positions that tap upstream of the baked wave, and for a send that does not follow the volume and the
    /// pan (M-MIX-25).
    static func isConcerned(_ position: SendPosition, followsMix: Bool) -> Bool { position != .end || !followsMix }

    /// What baking `object` breaks: its OWN sends taken upstream of the wave, then the sends of its children that go
    /// outside it, whatever their position. A placement that is already an instance is not baked.
    static func concerned(in object: SoundObject) -> [Concerned] {
        guard !object.isAux, !object.isConsolidateInstance else { return [] }
        let own = object.sends.compactMap { send -> Concerned? in
            guard let position = object.sendPosition(auxID: send.auxID), isConcerned(position, followsMix: send.followsMix) else { return nil }
            return Concerned(objectID: object.id, objectName: object.displayName, auxID: send.auxID, position: position)
        }
        guard case .group(let children, _) = object.kind else { return own }
        let inside = ids(children)
        func lost(_ o: SoundObject) -> [Concerned] {
            let mine = o.sends.filter { !inside.contains($0.auxID) }.map {
                Concerned(objectID: o.id, objectName: o.displayName, auxID: $0.auxID,
                          position: o.sendPosition(auxID: $0.auxID) ?? .end, isLost: true)
            }
            guard case .group(let c, _) = o.kind else { return mine }
            return mine + c.flatMap(lost)
        }
        return own + children.flatMap(lost)
    }

    private static func ids(_ objects: [SoundObject]) -> Set<UUID> {
        objects.reduce(into: []) { all, o in
            all.insert(o.id)
            if case .group(let c, _) = o.kind { all.formUnion(ids(c)) }
        }
    }

    static func concerned(in objects: [SoundObject]) -> [Concerned] {
        objects.flatMap { concerned(in: $0) }
    }

    /// `object` once the choice is applied to its OWN concerned sends. `refuse` changes nothing.
    /// Sends that are not concerned are returned as they are.
    static func resolve(_ object: SoundObject, choice: Choice) -> SoundObject {
        let targets = concerned(in: object).filter { !$0.isLost }.map(\.auxID)
        guard choice != .refuse, !targets.isEmpty else { return object }
        var o = object
        switch choice {
        case .refuse:
            break
        case .fold:
            for aux in targets {
                o = o.settingSendPosition(auxID: aux, .end)
                for i in o.sends.indices where o.sends[i].auxID == aux { o.sends[i].followsMix = true }
            }
        case .remove:
            // Entry, marker, the level's lane — and the send's PLUGINS with the lanes aimed at them.
            o = o.removingSends(Set(targets))
        }
        return o
    }
}
