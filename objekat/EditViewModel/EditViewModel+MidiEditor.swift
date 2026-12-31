import AppKit

// MARK: - Where the MIDI editor is shown (docs/spec/interface/midi.md, I-MID-23)
//
// Under its clip (`SoundObject.pianoRollOpen`, saved with the project), at the bottom of the timeline or in a window of its
// own (`midiEditor`, the session's). One detached editor at a time, and a clip is never shown in two places. The zone at the
// bottom is the MIDI mapping list's: opening one there closes the other.

enum MidiEditorPlace: String { case clip, dock, window }

/// The detached editor: its clip, and where it is (never `.clip`).
struct MidiEditorSlot: Equatable {
    var clipID: UUID
    var place: MidiEditorPlace
}

extension EditViewModel {

    /// Where this clip's editor is shown; nil when it is closed (or hidden under the automation band).
    func midiEditorPlace(of clip: SoundObject) -> MidiEditorPlace? {
        if let slot = midiEditor, slot.clipID == clip.id { return slot.place }
        return clip.showsPianoRollInline ? .clip : nil
    }

    /// The place the hand last chose. With no interface nothing is remembered: under the clip.
    private var usualMidiEditorPlace: MidiEditorPlace {
        hasInterface ? ObjekatPreferences.shared.midiEditorPlace : .clip
    }

    /// Opens the clip's editor there, or moves it there. False when refused: not a MIDI clip, or a window with no interface.
    @discardableResult
    func showMidiEditor(_ id: UUID, at place: MidiEditorPlace) -> Bool {
        guard let clip = find(id: id), clip.isMIDI, place != .window || hasInterface else { return false }
        guard midiEditorPlace(of: clip) != place else { return true }
        // Another clip's notes let go; moving the same editor keeps them.
        if midiEditorPlace(of: clip) == nil { selectedMidiNoteIDs = [] }
        if place == .clip {
            if midiEditor?.clipID == id { midiEditor = nil }
            if clip.automationOpen { setAutomationOpen(id: id, false) }
        } else {
            if place == .dock { MidiMappingWindow.shared.leaveDock(self) }
            midiEditor = MidiEditorSlot(clipID: id, place: place)
            focusMidiEditor()
        }
        if clip.pianoRollOpen != (place == .clip) {
            update(id: id) { $0.pianoRollOpen = place == .clip }
            isDirty = true
        }
        return true
    }

    /// A button of the editor's bar: the place it names, or back under the clip from that very place. Remembered by the app.
    func toggleMidiEditorPlace(_ id: UUID, _ place: MidiEditorPlace) {
        guard let clip = find(id: id) else { return }
        let wanted = midiEditorPlace(of: clip) == place ? .clip : place
        if showMidiEditor(id, at: wanted), hasInterface { ObjekatPreferences.shared.midiEditorPlace = wanted }
    }

    /// Closes the clip's editor, wherever it is.
    func closeMidiEditor(_ id: UUID) {
        guard let clip = find(id: id) else {
            if midiEditor?.clipID == id { midiEditor = nil }
            return
        }
        switch midiEditorPlace(of: clip) {
        case .clip: togglePianoRoll(id: id)
        case .dock, .window:
            midiEditor = nil
            selectedMidiNoteIDs = []
            if focusedMidiClipID == id { focusedMidiClipID = nil }
        case nil: break
        }
    }

    // MARK: Who has the keys (I-MID-43)
    //
    // The detached editor and the timeline share the shortcuts. The editor has them while `focusedMidiClipID` names its clip: a
    // click in it, or opening it. In a window of its own, the project's window in front takes them back, and gives the notes
    // selected back with it. Under its clip, a piano roll has no view of its own: the timeline's rules, as ever.

    /// The detached editor's clip, while it has the keys.
    var focusedMidiEditorClipID: UUID? {
        guard let slot = midiEditor, focusedPianoRollClipID == slot.clipID, !midiEditorIsIdle else { return nil }
        return slot.clipID
    }

    /// The hand was in the editor's window, and the project's is in front: what is selected in there waits.
    var midiEditorIsIdle: Bool {
        guard hasInterface, let slot = midiEditor, slot.place == .window, focusedMidiClipID == slot.clipID,
              let window = titledWindow else { return false }
        return NSApp.keyWindow === window
    }

    /// The notes selected are what ⌫, ⌘C, ⌘X, ⌘V, ⌘D and the arrows act on.
    var midiNotesHaveKeyboard: Bool { !selectedMidiNoteIDs.isEmpty && !midiEditorIsIdle }
    /// The same for the notes' curves, and for a passage of expression.
    var midiCurvesHaveKeyboard: Bool { liveMidiCurveSelection != nil && !midiEditorIsIdle }
    var midiExpressionHasKeyboard: Bool { liveMidiExpressionRange != nil && !midiEditorIsIdle }

    /// A click in the detached editor, or its opening. The notes of another clip let go.
    func focusMidiEditor() {
        guard let slot = midiEditor, focusedMidiClipID != slot.clipID else { return }
        if focusedMidiClipID != nil { selectedMidiNoteIDs = [] }
        focusedMidiClipID = slot.clipID
    }

    /// A click on the timeline. What was selected in the editor lets go, as with any click there.
    func leaveMidiEditor() {
        guard let slot = midiEditor, focusedMidiClipID == slot.clipID else { return }
        focusedMidiClipID = nil
        if !selectedMidiNoteIDs.isEmpty { selectedMidiNoteIDs = [] }
        if midiExpressionRange != nil { midiExpressionRange = nil }
        if midiCurveSelection != nil { midiCurveSelection = nil }
    }

    /// Esc in the detached editor: what is selected in it lets go. False when there is nothing (Esc is then the app's).
    func escapeMidiEditor() -> Bool {
        guard focusedMidiEditorClipID != nil, !selectedMidiNoteIDs.isEmpty || liveMidiExpressionRange != nil
                || !(liveMidiCurveSelection?.points.isEmpty ?? true) else { return false }
        selectedMidiNoteIDs = []   // its `didSet` drops the points and the passage
        return true
    }

    /// The double click, for a detached editor. False: the clip's own band answers (@see togglePianoRoll).
    func toggleDetachedMidiEditor(_ clip: SoundObject) -> Bool {
        if midiEditor?.clipID == clip.id { closeMidiEditor(clip.id); return true }
        guard !clip.pianoRollOpen, usualMidiEditorPlace != .clip else { return false }
        return showMidiEditor(clip.id, at: usualMidiEditorPlace)
    }

    /// The mapping list takes the bottom of the timeline.
    func leaveMidiEditorDock() {
        if let slot = midiEditor, slot.place == .dock { closeMidiEditor(slot.clipID) }
    }
}
