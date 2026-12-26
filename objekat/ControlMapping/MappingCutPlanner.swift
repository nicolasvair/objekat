import Foundation

// MARK: - What a cut does to the mappings aimed at the object it cuts
// (docs/plan_midi_mapping.md, 2.10 and 2.17, section 8 — increment 3b)
//
// A mapping names its object by UUID, and a cut that leaves TWO pieces gives the right one a NEW UUID (`_splitInternal`:
// the left piece keeps the object's own id). So the model, left to itself, would send every mapping to the left piece
// by an accident of implementation. This file turns that accident into a rule, and into a question when the rule is
// not obvious. PURE: no model, no engine, no dialogue — it takes the mappings, says what changes, and `applied(to:)`
// replays that change (forward, or in reverse for ⌘Z) on a plain list. `tools/test_mapping_cut_planner.swift` asserts
// all of it with no screen.
//
// ═══ The rules ═══
//
//  - THE QUESTION is asked when a mapping aims at an object the gesture cuts AND both pieces survive. Four answers:
//    `left` (what the model did anyway: the default button), `right` (the mapping moves to the new id), `both` (the
//    mapping stays and an INDEPENDENT copy — new id, same source, same settings — aims at the right piece) and
//    `remove`. One question per GESTURE, whatever the number of objects: the answer applies to all of them.
//  - A CUT THAT KEEPS ONE SIDE (the Cut tool dragged, `keep`) asks nothing: the mapping follows the piece that
//    survives, the right one included (that is the one that needs a new id).
//  - A PLUGIN of the object follows its piece. The right piece's plugins are CLONES under fresh ids (and so, in the
//    group case, are the left piece's): a mapping on `ParamRef.plugin(key, …)` has to be re-aimed at the clone that
//    stands where the plugin stood, which is what `remap` carries (pairing of the chains' leaves, the way a copied
//    automation curve does it — `SoundObject.pluginIDRemap`). A mapping whose plugin has no counterpart on the right
//    piece CANNOT follow it: it stays where it is and is reported `unresolved`, never invented.
//  - A mapping that aims at a DESCENDANT of a cut group is not concerned: the question is about the objects the
//    gesture cuts, and a descendant keeps its id (the originals stay whole on the left of a window-only cut) or is
//    cut by the group's own deep cut, which keeps the left piece's id as ever.
//
// ═══ The effect is replayable ═══
//
// A cut is in the history and the mappings are not, with ONE exception — what the cut itself did to them (N2). The
// effect is therefore a value: which mapping went from which target to which, which were added (and after which), which
// were removed (and from where). `applied(to:reverse:)` replays it either way. It touches ONLY the mappings it names
// and only if they are still there: a mapping the hand removed since stays removed, one it added is left alone.

/// The four answers to the question.
enum MappingCutChoice: String, CaseIterable, Equatable {
    case left, right, both, remove
}

/// What the session does when a cut meets mappings (`mapping.set_cut_policy`): ask, or always answer the same.
enum MappingCutPolicy: Equatable {
    case ask
    case fixed(MappingCutChoice)

    init?(name: String) {
        if name == "ask" { self = .ask; return }
        guard let c = MappingCutChoice(rawValue: name) else { return nil }
        self = .fixed(c)
    }

    var name: String {
        switch self {
        case .ask:          return "ask"
        case .fixed(let c): return c.rawValue
        }
    }
}

/// An object cut in two, both pieces surviving. `original` is the LEFT piece (it keeps the id), `right` the new one.
/// The remaps pair the plugin ids of the object as it was with those of each piece (empty = the ids did not change
/// / nothing to say).
struct MappingCutPieces: Equatable {
    var original: UUID
    var right: UUID
    var leftRemap: [UUID: UUID] = [:]
    var rightRemap: [UUID: UUID] = [:]
}

/// An object cut where ONE piece survives. `survivor == original` for the left one; another id for the right one.
struct MappingCutSurvivor: Equatable {
    var original: UUID
    var survivor: UUID
    var remap: [UUID: UUID] = [:]
}

/// What a gesture did to the mappings — a cut that re-aims them, or a hand that makes, changes or removes one — as a
/// replayable value: the undo point taken before the gesture carries it (@see EditSnapshot.mappingCuts).
struct MappingCutEffect: Equatable {
    struct Retarget: Equatable {
        var mapping: UUID
        var from: ControlTarget
        var to: ControlTarget
    }
    struct Addition: Equatable {
        var mapping: ControlMapping
        /// The mapping it was made from: the copy sits right after it in the list. nil: a mapping of its own, at the end.
        var after: UUID?
    }
    struct Removal: Equatable {
        var mapping: ControlMapping
        /// Its place in the list when it went.
        var index: Int
    }

    struct Change: Equatable {
        var before: ControlMapping
        var after: ControlMapping
    }

    var retargeted: [Retarget] = []
    var changed: [Change] = []
    var added: [Addition] = []
    var removed: [Removal] = []
    /// Mappings that could not follow the right piece (a plugin with no counterpart): they stayed on the left piece.
    var unresolved: [UUID] = []

    var isEmpty: Bool { retargeted.isEmpty && changed.isEmpty && added.isEmpty && removed.isEmpty }

    /// The mappings it names: the router forgets what it knew of them when the effect is laid or taken back.
    var touched: Set<UUID> {
        Set(retargeted.map(\.mapping) + changed.map(\.after.id) + added.map(\.mapping.id) + removed.map(\.mapping.id))
    }

    mutating func merge(_ other: MappingCutEffect) {
        retargeted += other.retargeted
        changed += other.changed
        added += other.added
        removed += other.removed
        unresolved += other.unresolved
    }

    /// The list after this effect (`reverse: false`) or before it (`reverse: true`). Only the mappings the effect names
    /// are touched, and only if they are there.
    func applied(to list: [ControlMapping], reverse: Bool) -> [ControlMapping] {
        var out = list
        if !reverse {
            for r in retargeted {
                if let i = out.firstIndex(where: { $0.id == r.mapping }) { out[i].target = r.to }
            }
            for c in changed {
                if let i = out.firstIndex(where: { $0.id == c.after.id }) { out[i] = c.after }
            }
            let gone = Set(removed.map(\.mapping.id))
            out.removeAll { gone.contains($0.id) }
            for a in added where !out.contains(where: { $0.id == a.mapping.id }) {
                if let i = out.firstIndex(where: { $0.id == a.after }) { out.insert(a.mapping, at: i + 1) }
                else { out.append(a.mapping) }
            }
        } else {
            let made = Set(added.map(\.mapping.id))
            out.removeAll { made.contains($0.id) }
            for r in removed.sorted(by: { $0.index < $1.index }) where !out.contains(where: { $0.id == r.mapping.id }) {
                out.insert(r.mapping, at: Swift.min(r.index, out.count))
            }
            for c in changed.reversed() {
                if let i = out.firstIndex(where: { $0.id == c.before.id }) { out[i] = c.before }
            }
            for r in retargeted {
                if let i = out.firstIndex(where: { $0.id == r.mapping }) { out[i].target = r.from }
            }
        }
        return out
    }
}

extension Array where Element == MappingCutEffect {
    /// A gesture's effects, replayed in order (forward) or last to first (back).
    func applied(to list: [ControlMapping], reverse: Bool) -> [ControlMapping] {
        (reverse ? Array(self.reversed()) : self).reduce(list) { $1.applied(to: $0, reverse: reverse) }
    }
}

enum MappingCutPlanner {

    // MARK: Who is concerned

    /// The mappings aimed at one of `objects` (a parameter, a plugin parameter, a send, mute) — in the list's order.
    static func affected(_ mappings: [ControlMapping], objects: Set<UUID>) -> [ControlMapping] {
        mappings.filter { m in m.target.objectID.map { objects.contains($0) } ?? false }
    }

    /// Whether a gesture that cuts `bothSurvive` (objects that will each leave two pieces) owes the user a question.
    static func needsQuestion(_ mappings: [ControlMapping], bothSurvive objects: Set<UUID>) -> Bool {
        !affected(mappings, objects: objects).isEmpty
    }

    // MARK: Re-aiming a target

    /// `target` aimed at `objectID`, its plugin (if any) looked up in `remap`. `strict`: a plugin with no counterpart
    /// makes the answer nil (the right piece — nothing is invented); not strict: it keeps its key (the left piece,
    /// whose ids mostly did not move).
    static func retargeted(_ target: ControlTarget, to objectID: UUID, remap: [UUID: UUID], strict: Bool) -> ControlTarget? {
        switch target {
        case .param(_, let ref):
            guard case .plugin(let key, let paramID) = ref else { return .param(objectID: objectID, ref: ref) }
            if let fresh = remap[key] { return .param(objectID: objectID, ref: .plugin(pluginKey: fresh, paramID: paramID)) }
            return strict ? nil : .param(objectID: objectID, ref: ref)
        case .objectSwitch(_, let kind):
            return .objectSwitch(objectID: objectID, kind: kind)
        case .stemPlugin, .action:
            return target
        }
    }

    // MARK: Two pieces survive

    /// What `choice` does to the mappings aimed at `split.original`, against the list as it is NOW.
    static func plan(_ mappings: [ControlMapping], split: MappingCutPieces, choice: MappingCutChoice,
                     makeID: () -> UUID = UUID.init) -> MappingCutEffect {
        var effect = MappingCutEffect()
        for (index, m) in mappings.enumerated() where m.target.objectID == split.original {
            // What staying on the left piece costs: its plugin may carry another id now (a group's left piece is a clone).
            let leftTarget = retargeted(m.target, to: split.original, remap: split.leftRemap, strict: false) ?? m.target
            let rightTarget = retargeted(m.target, to: split.right, remap: split.rightRemap, strict: true)

            func stayLeft() {
                if leftTarget != m.target {
                    effect.retargeted.append(.init(mapping: m.id, from: m.target, to: leftTarget))
                }
            }

            switch choice {
            case .left:
                stayLeft()
            case .right:
                if let rightTarget {
                    effect.retargeted.append(.init(mapping: m.id, from: m.target, to: rightTarget))
                } else {
                    stayLeft()
                    effect.unresolved.append(m.id)
                }
            case .both:
                stayLeft()
                if let rightTarget {
                    let copy = ControlMapping(id: makeID(), source: m.source, target: rightTarget, mode: m.mode,
                                         takeover: m.takeover, invert: m.invert, minValue: m.minValue,
                                         maxValue: m.maxValue, feedback: m.feedback)
                    effect.added.append(.init(mapping: copy, after: m.id))
                } else {
                    effect.unresolved.append(m.id)
                }
            case .remove:
                effect.removed.append(.init(mapping: m, index: index))
            }
        }
        return effect
    }

    // MARK: One piece survives

    /// The mappings follow the piece that is left (no question). Nothing to do when it is the left piece and its plugins
    /// kept their ids.
    static func plan(_ mappings: [ControlMapping], survivor: MappingCutSurvivor) -> MappingCutEffect {
        var effect = MappingCutEffect()
        let moves = survivor.survivor != survivor.original
        for m in mappings where m.target.objectID == survivor.original {
            if let to = retargeted(m.target, to: survivor.survivor, remap: survivor.remap, strict: moves) {
                if to != m.target { effect.retargeted.append(.init(mapping: m.id, from: m.target, to: to)) }
            } else {
                effect.unresolved.append(m.id)
            }
        }
        return effect
    }
}
