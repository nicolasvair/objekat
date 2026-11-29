import Foundation

// MARK: - The control mappings, as the project keeps them (docs/plan_midi_mapping.md, 2.13)
//
// INCREMENT 1: storage, persistence, and the three writes the API's CRUD needs. Listening to a
// device, routing a value to its target, learning and the window are later increments and will live
// beside this in the same extension family.
//
// Two doors, exactly like the card's recording inputs (@see EditViewModel+Record), and for the same reason:
//
//  - `setControlMappings` is the LOAD door — a project opening, a tab restored, a new project. It replaces the
//    list and never marks the project modified.
//  - `addControlMapping` / `updateControlMapping` / `removeControlMapping` are the HAND's (and the API's) door.
//    They are OUTSIDE THE UNDO — a mapping is a setting of the session, not an edit of the matter (the loop is
//    outside it for the same reason) — but the project IS marked modified, so the next save writes them.
//    No `pushUndo` here, ever: ⌘Z neither undoes a mapping nor creates one. (The one thing that will touch
//    mappings through the history is the re-aiming caused by a CUT, plan 2.10 / 2.17, increment 3b.)
//
// Resolution is by MODEL only (`controlTargetResolves`): an object found by id, a plugin found in its
// chain, a bus found by id. No engine call: a mapping whose target is gone is not an error, it is an
// ORPHAN — it stays in the file, inert, and works again if the target comes back (an undo of the delete).

extension EditViewModel {

    // MARK: Load door

    /// Replaces the project's mappings. Never marks the project modified.
    func setControlMappings(_ list: [ControlMapping]) {
        if controlMappings != list { controlMappings = list }
    }

    // MARK: Reading

    func controlMapping(id: UUID) -> ControlMapping? {
        controlMappings.first { $0.id == id }
    }

    /// Whether what a mapping is aimed at still exists in the project. A MODEL question — an object by
    /// id, a plugin by id in that object's chain (`resolvesAutomationTarget`: the plugin must be IN the
    /// chain of THIS object, which is also what protects against an id duplicated in a hand-edited
    /// file), a bus by id and a plugin in ITS chain, an action this build knows.
    func controlTargetResolves(_ target: ControlTarget) -> Bool {
        switch target {
        case .param(let objectID, let ref):
            return find(id: objectID)?.resolvesAutomationTarget(ref) ?? false
        case .stemPlugin(let stemID, let pluginKey, _):
            guard let stem = stems.first(where: { $0.id == stemID }) else { return false }
            return SoundObject.containsPlugin(pluginKey, in: stem.plugins)
        case .objectSwitch(let objectID, _):
            return find(id: objectID) != nil
        case .action(let action):
            return action.isKnown
        }
    }

    // MARK: Writing (hand and API)

    /// Appends a mapping. The caller validates (@see `Commands+Mapping`); the model stores. Outside the undo.
    func addControlMapping(_ mapping: ControlMapping) {
        controlMappings.append(mapping)
        isDirty = true
    }

    /// Changes one mapping in place. Returns the result, or nil if there is no such mapping. Marks the project
    /// modified only if something actually changed. Outside the undo.
    @discardableResult
    func updateControlMapping(id: UUID, _ change: (inout ControlMapping) -> Void) -> ControlMapping? {
        guard let i = controlMappings.firstIndex(where: { $0.id == id }) else { return nil }
        var next = controlMappings[i]
        change(&next)
        if next != controlMappings[i] {
            controlMappings[i] = next
            isDirty = true
        }
        return next
    }

    /// Removes one mapping. Returns it, or nil if there is no such mapping. Outside the undo.
    @discardableResult
    func removeControlMapping(id: UUID) -> ControlMapping? {
        guard let i = controlMappings.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = controlMappings.remove(at: i)
        isDirty = true
        return removed
    }
}
