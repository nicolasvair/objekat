import Foundation

// MARK: - MPE: a clip whose notes play their own curves (@see MidiNoteCurves)

extension EditViewModel {

    /// The clip's MPE box (one undo). The curves stay in the notes when it is off: they are only silent.
    @discardableResult
    func setMPE(_ on: Bool, clip id: UUID) -> Bool {
        guard let clip = find(id: id), clip.isMIDI, clip.mpe != on else { return false }
        pushUndo()
        update(id: id) { $0.mpe = on }
        isDirty = true
        return true
    }

    /// Replaces one curve of one note, live (no undo: the gesture has pushed its own). Empty = no curve.
    func setMidiNoteCurve(_ points: [AutomationPoint], kind: MidiNoteCurveKind, noteID: UUID, inObject id: UUID) {
        updateMidiNote(inObject: id, noteID: noteID) { $0.curves[kind] = MidiNoteCurves.clean(points, kind) }
    }
}
