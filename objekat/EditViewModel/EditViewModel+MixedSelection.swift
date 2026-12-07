import Foundation

// MARK: - A selection of objects AND comments
//
// The slot `selectedAnnotations` stays the only place a comment's selection lives, and the
// exclusivity with `selectedIDs` is lifted for COMMENTS only, and only for the gestures that ADD
// (@see `withMixedSelection`, `selectAnnotations`). What follows is what the keyboard and the menus
// do with such a selection: the deletions (one undo for the lot) and the group that takes the
// comments along. The rubber band does NOT pick comments up into the selection: it is a time
// selection, and every operation on a time selection takes the comments that start in it anyway
// (copy, cut, delete, duplicate, translate) — a second, competing reading of "what is in the
// rectangle" would have taken ⌫ away from the range's own delete.
//
// The rule that keeps it safe is that every command of the OBJECTS reads `selectedIDs` /
// `effectiveSelectedIDs`, which never hold a comment: mute, solo, bake, plugins, sends, fades, gain
// and the inspector therefore ignore the comments of a mixed selection without a line of code.

extension EditViewModel {

    /// The comments among the selected annotations, in the order they were picked.
    var selectedCommentIDs: [UUID] {
        selectedAnnotations.compactMap { if case .comment(let c) = $0 { return c } else { return nil } }
    }

    /// The selected comments that live in `frame` (nil = the timeline's own list, else the group
    /// that carries them) — what a group born into that frame can take in.
    func selectedCommentIDs(inFrame frame: UUID?) -> [UUID] {
        selectedCommentIDs.filter { commentLocation(id: $0)?.parent == frame }
    }

    /// True when the selection holds at least one object AND one comment.
    var hasMixedSelection: Bool { !selectedIDs.isEmpty && !selectedCommentIDs.isEmpty }

    // MARK: Deleting

    /// ⌫ on a mixed selection: the objects AND the comments go, in ONE undo step. The objects first
    /// — a comment carried by a group that goes with it is no longer there to delete, and
    /// `removeAnnotations` skips what no longer exists.
    func deleteMixedSelection() {
        let notes = selectedAnnotations
        singleUndoStep {
            edit { removeSelected() }
            removeAnnotations(notes)
        }
    }

    /// ⌥⌫ on a mixed selection (Q-D5): the objects are rippled away, and the selected comments are
    /// deleted with them — one undo. A comment is not a passage of time, so it closes no gap of its
    /// own; the ripple the OBJECTS make moves the rest of the container's comments as it moves its
    /// children (@see rippleRemoveTimeRange). Nothing happens, and no undo point is left, if the
    /// hand cancelled a question put to a mapping.
    @discardableResult
    func rippleDeleteMixedSelection(mappingOnCut: MappingCutChoice? = nil) -> Bool {
        let notes = selectedAnnotations
        let dirtyBefore = isDirty
        var changed = false
        var cancelled = false
        controlRuntime.lastCutOutcome = MappingCutOutcome()   // a stale answer must not read as ours
        singleUndoStep {
            let rippled = rippleDeleteSelectedObjects(mappingOnCut: mappingOnCut)
            if controlRuntime.lastCutOutcome.cancelled { cancelled = true; return }
            let removed = removeAnnotations(notes)
            changed = rippled || removed > 0
        }
        if cancelled || !changed {
            _ = undoStack.popLast()
            isDirty = dirtyBefore
            return false
        }
        return true
    }

    /// What ⌫ (⌥⌫ with `option`) does when the selection holds annotations — the one decision the
    /// key handler and the command API share:
    ///  - annotations ALONE: they go, in one undo (`deleteSelectedAnnotation`);
    ///  - a MIXED selection, ⌥: the objects are rippled away and the comments go with them;
    ///  - a mixed selection under the Volume, Pan or Send tool: the tool's RESET, on the objects —
    ///    nothing is deleted and the comments are left alone;
    ///  - otherwise: objects and comments go together, in one undo.
    func performDeleteKeyOnAnnotations(option: Bool) {
        if selectedIDs.isEmpty {
            deleteSelectedAnnotation()                      // internal undo push
        } else if option {
            rippleDeleteMixedSelection()                    // internal undo push
        } else if activeTool == .toolVolume {
            edit { resetVolumeSelected() }
        } else if activeTool == .toolPan {
            edit { resetPanSelected() }
        } else if activeTool == .toolAux {
            resetSelectedObjectsSends()                     // internal undo push
        } else {
            deleteMixedSelection()                          // ONE undo, objects + comments
        }
    }

    // MARK: ⌘G

    /// Brings `ids` — comments of the frame the new group was born into — inside it. Their times
    /// are absolute and stay as they are; their row becomes a row of the group's band: the row of
    /// the member that sat on their own row, or the next one down (never a row of their own, so
    /// the band is exactly as tall as it would have been without them).
    func adoptComments(_ ids: [UUID], intoGroup groupID: UUID, memberLanes: Set<Int>) {
        let lanes = memberLanes.sorted()
        for id in ids {
            guard let loc = commentLocation(id: id), loc.parent != groupID,
                  detachComment(id: id) != nil else { continue }
            var c = loc.comment
            c.lane = min(lanes.filter { $0 < loc.comment.lane }.count, max(0, lanes.count - 1))
            attachComment(c, to: groupID)
        }
        isDirty = true
    }
}
