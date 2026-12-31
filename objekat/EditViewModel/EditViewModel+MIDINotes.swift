import Foundation

// Editing notes in the piano roll (step C): navigation (an octave shift with the visible
// window following), copy/paste of notes, and duplication in place (alt-drag). All these
// operations line up with the conventions already in place for clips/groups.
// See project_midi_integration.
extension EditViewModel {

    /// The default pitch at the bottom of the piano roll's window (C3). The window shows 2 octaves.
    static let pianoRollDefaultBasePitch = 48
    /// The highest possible bottom pitch: 24 semitones are shown above it, capped at 127.
    static let pianoRollMaxBasePitch = 127 - 24

    /// **A piano roll's window always starts on a C.** One door onto the rule, which lives with the
    /// rest of the framing's arithmetic — where it can be compiled alone and asserted with no
    /// screen. @see `pianoRollBaseOnC`.
    static func basePitchOnC(_ pitch: Int, rows: Int) -> Int {
        pianoRollBaseOnC(pitch, rows: rows)
    }

    // MARK: - The note clipboard

    /// The copied notes, normalised so that the earliest starts at beat 0 (the pitches
    /// stay absolute). `sourceClipID` = the clip of origin, the default paste target.
    struct MidiNotesClipboard {
        var notes: [MidiNote]
        var sourceClipID: UUID
        /// A passage of expression copied INSTEAD of notes (its points from beat 0), and how long it lasts.
        var expression: MidiExpressionLane? = nil
        var expressionLength: Double = 0
        /// Points of the notes' curves copied INSTEAD of notes.
        var curves: MidiCurvePassage? = nil
    }

    /// Every MIDI clip in the project (top-level + descendants of groups), flattened.
    private func forEachMidiClip(_ body: (SoundObject) -> Void) {
        func walk(_ arr: [SoundObject]) {
            for o in arr {
                if o.isMIDI { body(o) }
                if case .group(let ch, _) = o.kind { walk(ch) }
            }
        }
        walk(items)
    }

    /// Groups the selected notes by the MIDI clip that owns them.
    private func selectedMidiNotesByClip() -> [UUID: Set<UUID>] {
        var byClip: [UUID: Set<UUID>] = [:]
        forEachMidiClip { o in
            let owned = Set(o.midiNotes.map(\.id)).intersection(selectedMidiNoteIDs)
            if !owned.isEmpty { byClip[o.id] = owned }
        }
        return byClip
    }

    // MARK: - Disable / enable

    /// Disables (or re-enables) notes: a disabled note stays in the model, is drawn greyed and is
    /// never pushed to the engine (@see `MidiNote.disabled`). ONE undo point;
    /// `noteIDs` may span several clips. Returns how many notes actually changed (0 = nothing done,
    /// no undo point).
    @discardableResult
    func setMidiNotesDisabled(_ noteIDs: Set<UUID>, disabled: Bool) -> Int {
        var byClip: [UUID: Set<UUID>] = [:]
        forEachMidiClip { o in
            let owned = Set(o.midiNotes.filter { noteIDs.contains($0.id) && $0.disabled != disabled }.map(\.id))
            if !owned.isEmpty { byClip[o.id] = owned }
        }
        guard !byClip.isEmpty else { return 0 }
        pushUndo()
        var changed = 0
        for (clipID, ids) in byClip {
            update(id: clipID) { obj in
                guard obj.isMIDI else { return }
                obj = absorbingMidiSequence(obj)
                var notes = obj.midiNotes
                for i in notes.indices where ids.contains(notes[i].id) { notes[i].disabled = disabled }
                obj.midiNotes = notes
            }
            changed += ids.count
        }
        isDirty = true
        return changed
    }

    /// What a right click on a note acts upon: the whole note selection when it holds that note,
    /// otherwise the note alone — which then BECOMES the selection, as a left click would make it
    /// (the objects' own rule for a right click on a body).
    func midiNotesForContextClick(_ noteID: UUID) -> Set<UUID> {
        if selectedMidiNoteIDs.contains(noteID) { return selectedMidiNoteIDs }
        selectedMidiNoteIDs = [noteID]
        return [noteID]
    }

    /// The disabled state of a set of notes, wherever they live: (any enabled, any disabled).
    func midiNotesDisabledState(_ noteIDs: Set<UUID>) -> (anyEnabled: Bool, anyDisabled: Bool) {
        var on = false, off = false
        forEachMidiClip { o in
            for n in o.midiNotes where noteIDs.contains(n.id) { if n.disabled { off = true } else { on = true } }
        }
        return (on, off)
    }

    // MARK: - Copy / paste

    /// Copies the selected notes (normalised from beat 0). The default paste target clip
    /// = that of the first note met.
    func copySelectedMidiNotes() {
        guard !selectedMidiNoteIDs.isEmpty else { return }
        let byClip = selectedMidiNotesByClip()
        guard !byClip.isEmpty else { return }
        sendClipboardIsLive = false     // a newer copy: ⌘V no longer means the sends

        var collected: [MidiNote] = []
        var sourceClipID: UUID? = nil
        forEachMidiClip { o in
            guard let ids = byClip[o.id] else { return }
            if sourceClipID == nil { sourceClipID = o.id }
            collected.append(contentsOf: o.midiNotes.filter { ids.contains($0.id) })
        }
        guard let src = sourceClipID, let minBeat = collected.map(\.startBeat).min() else { return }

        midiNotesClipboard = MidiNotesClipboard(
            notes: collected.map { n in
                var c = n; c.startBeat = max(0, n.startBeat - minBeat); return c
            },
            sourceClipID: src
        )
        clipboardDidChangeHook?(.midiNotes)
    }

    /// The MIDI clip whose piano roll holds the keyboard: the last one a click or a drag landed in
    /// (`focusedMidiClipID`), provided it is STILL on screen — it exists, its piano roll is open
    /// (and not hidden under the automation band) and the clip is on a displayed row (not in a
    /// folded group). Read where it is used rather than cleared at every path that can hide a piano
    /// roll (folding a group, opening the band, an undo, a delete): the paths are many, the test is
    /// one. nil = no piano-roll context, the notes' shortcuts only follow a note selection.
    var focusedPianoRollClipID: UUID? {
        guard let id = focusedMidiClipID, let clip = find(id: id), let place = midiEditorPlace(of: clip),
              place != .clip || laneEntries.contains(where: { $0.item.id == id }) else { return nil }
        return id
    }

    /// The paste's target clip: the one whose piano roll was clicked (`focusedPianoRollClipID`),
    /// otherwise the clipboard's source clip if it still exists and is still MIDI, otherwise a MIDI
    /// clip taken from the current clip selection. A copy taken in ANOTHER tab (@see
    /// `clipboardIsForeignHook`) skips the source-clip step: its id names a clip of that document,
    /// and a sibling version (Save As) may hold a clip of the same id that nothing here designates.
    private func midiPasteTargetClipID(_ cb: MidiNotesClipboard) -> UUID? {
        if let focused = focusedPianoRollClipID { return focused }
        if clipboardIsForeignHook?(.midiNotes) != true,
           let src = find(id: cb.sourceClipID), src.isMIDI { return cb.sourceClipID }
        var fallback: UUID? = nil
        forEachMidiClip { o in if fallback == nil, selectedIDs.contains(o.id) { fallback = o.id } }
        return fallback
    }

    /// True if pasting notes is possible (a non-empty clipboard + a resolved target clip).
    var canPasteMidiNotes: Bool {
        guard let cb = midiNotesClipboard else { return false }
        return midiPasteTargetClipID(cb) != nil
    }

    /// True when ⌘V belongs to the notes: notes are selected, or a piano roll holds the keyboard (a
    /// click on its background selects no note but is still "in the piano roll"), AND there is
    /// something to paste there. The notes' clipboard and the objects' stay two: the context decides.
    var pasteGoesToMidiNotes: Bool {
        !midiEditorIsIdle && (!selectedMidiNoteIDs.isEmpty || focusedPianoRollClipID != nil) && canPasteMidiNotes
    }

    /// Pastes the clipboard's notes into the target clip, at the caret (the black cursor), snapped to
    /// the grid. Pitches kept; relative timing kept. Selects the copies. ONE undo step, which also
    /// carries the clip's lengthening when the notes run past its end (a non-looping clip's right
    /// edge goes out to the end of the last note — a note past the end would be mute), and the caret
    /// goes to the end of what was pasted (`seekRequest`, like the objects' paste), so a second ⌘V
    /// chains onto the first.
    func pasteMidiNotes() {
        guard let cb = midiNotesClipboard, !cb.notes.isEmpty || cb.expression != nil || cb.curves != nil,
              let targetID = midiPasteTargetClipID(cb),
              let clip = find(id: targetID), clip.isMIDI else { return }

        if let curves = cb.curves { pasteMidiCurves(curves, inClip: targetID); return }

        let frame = tempoFrame(of: targetID)
        let g = effectiveSnapGrid
        let snappedAbs = (effectiveSnapEnabled && g > 0)
            ? (cursorPosition / g).rounded() * g : cursorPosition
        let anchorBeat = max(0, frame.beats(from: clip.startTime, to: snappedAbs))
        if let lane = cb.expression {
            pasteMidiExpression(lane, length: cb.expressionLength, inClip: targetID, atBeat: anchorBeat)
            return
        }
        // The end of the pasted block, in beats from the clip's start.
        let endBeat = anchorBeat + (cb.notes.map { $0.startBeat + $0.lengthBeats }.max() ?? 0)
        let endAbs = frame.time(from: clip.startTime, plus: endBeat)

        pushUndo()
        var newIDs: Set<UUID> = []
        update(id: targetID) { obj in
            guard obj.isMIDI else { return }
            obj = absorbingMidiSequence(obj)
            for n in cb.notes {
                var c = n
                c.id = UUID()
                c.startBeat = max(0, anchorBeat + n.startBeat)
                obj.midiNotes.append(c)
                newIDs.insert(c.id)
            }
        }
        // The notes first (editing them detaches a take from its sequence), then the window: a
        // right edge pulled out through the door the mouse and `object.set_duration` use. A looping
        // clip has no edge (its window is a porthole onto the pattern): left as it is.
        if !clip.loopEnabled, endAbs > clip.startTime + clip.duration + 1e-6 {
            withCrossfadeRefit(around: [targetID]) {
                updateDuration(id: targetID, duration: endAbs - clip.startTime)
            }
            resolveOverlaps(for: targetID)
        }
        selectedMidiNoteIDs = newIDs
        seekRequest = endAbs
        isDirty = true
    }

    // MARK: - Transposition (semitone / octave)

    /// Transposes the selected notes by `delta` semitones. If `followWindow` is true (an octave
    /// shift), the piano roll's visible window follows by the same delta so that the notes stay
    /// on screen in the same place (only the octave labels change).
    func transposeSelectedMidiNotes(bySemitones delta: Int, followWindow: Bool = false) {
        guard !selectedMidiNoteIDs.isEmpty, delta != 0 else { return }
        let byClip = selectedMidiNotesByClip()
        guard !byClip.isEmpty else { return }

        pushUndo()
        for (clipID, noteIDs) in byClip {
            update(id: clipID) { obj in
                guard obj.isMIDI else { return }
                obj = absorbingMidiSequence(obj)
                for i in obj.midiNotes.indices where noteIDs.contains(obj.midiNotes[i].id) {
                    obj.midiNotes[i].pitch = (obj.midiNotes[i].pitch + delta).clamped(to: 0...127)
                }
            }
            if followWindow, midiEditor?.clipID == clipID {
                // Out of its clip, the editor's own view follows.
                if let top = midiEditorTopByClip[clipID] { midiEditorTopByClip[clipID] = top + Double(delta) }
            } else if followWindow {
                let base = pianoRollBasePitchByClip[clipID] ?? Self.pianoRollDefaultBasePitch
                // The bound only has to keep the value sane — `basePitchOnC` is what keeps it on
                // an octave. A transpose of anything but a whole octave therefore moves the notes
                // WITHIN the window rather than dragging the reference along with them, which is
                // the right reading: the keyboard did not move.
                pianoRollBasePitchByClip[clipID] =
                    Self.basePitchOnC((base + delta).clamped(to: 0...Self.pianoRollMaxBasePitch),
                                      rows: 24)
            }
        }
        isDirty = true
    }

    /// A shift of one octave (`direction` = +1 / -1), with the window following. See `transposeSelectedMidiNotes`.
    func shiftSelectedMidiNotesByOctave(_ direction: Int) {
        transposeSelectedMidiNotes(bySemitones: direction * 12, followWindow: true)
    }

    // MARK: - Piano roll display settings (oct / crop / zoom)

    /// The bounds of a row's height (zoom +/-). To be adjusted as needed (see the specification).
    static let pianoRollMinRowHeight: Double = 4
    static let pianoRollMaxRowHeight: Double = 48

    /// Zoom +/-: adjusts the GLOBAL height per note (thinner / thicker notes). It does NOT
    /// affect the band's height (which depends on the blockHeight vertical zoom): only the row
    /// density changes. Pure UI.
    func pianoRollZoom(_ direction: Int) {
        let factor = direction > 0 ? 1.2 : 1.0 / 1.2
        pianoRollRowHeight = (pianoRollRowHeight * factor)
            .clamped(to: Self.pianoRollMinRowHeight...Self.pianoRollMaxRowHeight)
    }

    /// oct +/-: moves a clip's piano roll VIEW (without transposing the notes). In normal mode it
    /// shifts the pitch window by an octave (bounded 0...127, the fine reframing done at display time).
    /// In crop mode it scrolls through the list of pitches in use (an "octave" step means nothing
    /// on a non-linear axis). Pure UI.
    func shiftPianoRollView(clipID: UUID, direction: Int) {
        if pianoRollCropByClip[clipID] ?? false {
            let cur = pianoRollCropOffsetByClip[clipID] ?? 0
            pianoRollCropOffsetByClip[clipID] = max(0, cur + direction)
        } else {
            let base = pianoRollBasePitchByClip[clipID] ?? Self.pianoRollDefaultBasePitch
            // Clamped at 127 this used to stop on a pitch that is no C at the top of its travel,
            // and the window never found one again for the rest of the session — one press of a
            // button whose whole promise is a whole octave. @see `pianoRollBaseOnC`.
            //
            // 24 rows is the default window, and the model has no way of knowing the real one (it
            // depends on the band's height and on the note zoom): the display re-reads the same
            // rule against the height it actually has, so a value a little high is brought back
            // onto a C there rather than being wrong here. @see `PianoRollView.basePitch`.
            pianoRollBasePitchByClip[clipID] =
                Self.basePitchOnC(base + direction * 12, rows: 24)
        }
    }

    /// Toggles a clip's crop mode (the pitches in use only).
    func togglePianoRollCrop(clipID: UUID) {
        pianoRollCropByClip[clipID] = !(pianoRollCropByClip[clipID] ?? false)
        pianoRollCropOffsetByClip[clipID] = 0   // starts again from the top of the list
    }

    // MARK: - Cut / duplicate

    /// Cut = copy the note selection then delete it (a single undo, carried by the
    /// deletion). See `copySelectedMidiNotes` / `deleteSelectedMidiNotes`.
    func cutSelectedMidiNotes() {
        guard !selectedMidiNoteIDs.isEmpty else { return }
        copySelectedMidiNotes()
        deleteSelectedMidiNotes()
    }

    /// Duplicates the selected notes, shifted to just after the selection (offset = the selection's
    /// total duration, in beats); the copies become the new selection. A single undo.
    func duplicateSelectedMidiNotes() {
        guard !selectedMidiNoteIDs.isEmpty else { return }
        let byClip = selectedMidiNotesByClip()
        guard !byClip.isEmpty else { return }

        // The global offset = the selection's span (max end − min start) across every clip, so as to
        // keep the copies in step when the selection covers several clips.
        var minStart =  Double.greatestFiniteMagnitude
        var maxEnd   = -Double.greatestFiniteMagnitude
        forEachMidiClip { o in
            guard let ids = byClip[o.id] else { return }
            for n in o.midiNotes where ids.contains(n.id) {
                minStart = min(minStart, n.startBeat)
                maxEnd   = max(maxEnd, n.startBeat + n.lengthBeats)
            }
        }
        let offset = max(0, maxEnd - minStart)
        guard offset > 0 else { return }

        pushUndo()
        var newIDs: Set<UUID> = []
        for (clipID, ids) in byClip {
            update(id: clipID) { obj in
                guard obj.isMIDI else { return }
                obj = absorbingMidiSequence(obj)
                let originals = obj.midiNotes.filter { ids.contains($0.id) }
                for o in originals {
                    var c = o
                    c.id = UUID()
                    c.startBeat = max(0, o.startBeat + offset)
                    obj.midiNotes.append(c)
                    newIDs.insert(c.id)
                }
            }
        }
        selectedMidiNoteIDs = newIDs
        isDirty = true
    }

    // MARK: - Duplication in place (alt-drag)

    /// Duplicates notes IN PLACE (the same positions, new ids) inside `id`, to prime an
    /// alt-drag: the copies will then be moved while the originals stay. Pushes the
    /// undo (the drag that follows mutates live, with no further undo). Returns the notes created
    /// + the old→new id table (to find the note that was grabbed).
    func duplicateMidiNotesInPlace(inObject id: UUID, noteIDs: Set<UUID>)
        -> (newNotes: [MidiNote], oldToNew: [UUID: UUID]) {
        guard !noteIDs.isEmpty else { return ([], [:]) }
        pushUndo()
        var oldToNew: [UUID: UUID] = [:]
        var newNotes: [MidiNote] = []
        update(id: id) { obj in
            guard obj.isMIDI else { return }
            obj = absorbingMidiSequence(obj)
            for o in obj.midiNotes where noteIDs.contains(o.id) {
                var c = o
                c.id = UUID()
                oldToNew[o.id] = c.id
                newNotes.append(c)
            }
            obj.midiNotes.append(contentsOf: newNotes)
        }
        isDirty = true
        return (newNotes, oldToNew)
    }
}
