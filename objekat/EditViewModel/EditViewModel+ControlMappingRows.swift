import Foundation

// MARK: - The rows of the « MIDI mapping » window (docs/plan_midi_mapping.md, 1.1 — increment 6)
//
// What the list shows, as plain values: computed by the view model so that the window draws and `mapping.list` /
// `mapping.window.status` read the same thing. One call is one O(N) walk of the mappings (labels included), made by the
// window a few times a second and never inside its body.

struct ControlMappingRow: Identifiable, Equatable {
    let mapping: ControlMapping
    var id: UUID { mapping.id }
    let sourceLabel: String
    /// Whose it is (an object's or a bus's name; empty for an action) and what it is.
    let owner: String
    let what: String
    /// The object, bus or plugin is in the project.
    let targetFound: Bool
    /// The device is plugged in (a key is always there).
    let sourceLive: Bool
    /// The target is active at the position asked about (and found, and the source live).
    let activeNow: Bool
    /// A key the app already uses (increment 8): what it does there — « Couper (C) » — and who has it ("app" | "system" |
    /// "reserved"). nil when the mapping is not in conflict. The mapping is inert while it is.
    var conflict: Conflict? = nil

    struct Conflict: Equatable {
        var kind: String
        var label: String
        var shortcutID: String
    }

    /// One line, the way a script reads it.
    var targetLabel: String { owner.isEmpty ? what : owner + " · " + what }

    /// The same row for a mapping whose SETTINGS changed (invert, min, max, mode…): nothing a setting does moves the labels or
    /// the activity, so the window patches the row it edits instead of recomputing the whole list at every frame of a drag.
    func with(mapping: ControlMapping) -> ControlMappingRow {
        ControlMappingRow(mapping: mapping, sourceLabel: sourceLabel, owner: owner, what: what,
                          targetFound: targetFound, sourceLive: sourceLive, activeNow: activeNow, conflict: conflict)
    }
}

extension EditViewModel {

    /// The mappings the window lists, in the order they were made, narrowed by the source filter and — when asked — to the
    /// ones whose target is active at `t` (the head when nil).
    func controlMappingRows(activeOnly: Bool, sources: ControlLearn.Sources, at t: Double? = nil) -> [ControlMappingRow] {
        let states = controlMappingStates(at: t).states
        var rows: [ControlMappingRow] = []
        rows.reserveCapacity(states.count)
        for st in states {
            let m = st.mapping
            guard m.source.isMIDI ? sources.includesMIDI : sources.includesKeys else { continue }
            if activeOnly, !st.activeNow { continue }
            let parts = controlTargetParts(m.target)
            rows.append(ControlMappingRow(mapping: m, sourceLabel: controlSourceLabel(m.source),
                                          owner: parts.owner, what: parts.what, targetFound: st.targetFound,
                                          sourceLive: st.sourceLive, activeNow: st.activeNow,
                                          conflict: st.conflict.map(controlRowConflict)))
        }
        return rows
    }

    /// What a conflicting key is, as the row says it.
    func controlRowConflict(_ d: UserKeyDecision) -> ControlMappingRow.Conflict {
        switch d {
        case .app(let s):    return .init(kind: "app", label: controlKeyTakenLabel(d), shortcutID: s.id)
        case .system(let s): return .init(kind: "system", label: controlKeyTakenLabel(d), shortcutID: s.id)
        default:             return .init(kind: "reserved", label: controlKeyTakenLabel(d), shortcutID: "")
        }
    }

    /// The sentence under the top bar: what mapping mode is waiting for, or what it has just done.
    func controlLearnHint() -> String {
        let learn = controlLearn
        guard learn.active else { return L("mapping.window.hint.off") }
        guard let pending = learn.pending else { return L("mapping.window.hint.pick") }
        let target = controlTargetLabel(pending)
        // A key just refused (increment 8) says so, with what the key already does, until the next key or function.
        if let r = learn.keyRefusal {
            return r.kind == "reserved"
                ? L("mapping.window.hint.keyReserved", r.key, target)
                : L("mapping.window.hint.keyTaken", r.key, r.label, target)
        }
        if let id = learn.boundMappingID, let m = controlMapping(id: id) {
            return L("mapping.window.hint.bound", target, controlSourceLabel(m.source))
        }
        return L("mapping.window.hint.pending", target)
    }
}

extension EditViewModel {

    /// Removes a mapping the way the window's ✕ and ⌫ do: the router forgets what it knew of it and mapping mode lets go of it
    /// if it was the one just made. Outside the undo (@see `removeControlMapping`).
    @discardableResult
    func deleteControlMapping(id: UUID) -> Bool {
        guard removeControlMapping(id: id) != nil else { return false }
        controlRuntime.router.forget([id])
        if controlLearn.boundMappingID == id { controlLearn.boundMappingID = nil }
        return true
    }
}
