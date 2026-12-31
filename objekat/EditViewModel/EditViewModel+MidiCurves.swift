import Foundation

// MARK: - Editing the curves of the notes in the piano roll (@see MidiCurveLayer for the hand, MidiCurveGeometry for the rules)
//
// The selector under the notes chooses which curve the hand edits: the bend, drawn on the notes themselves, the pressure or
// the timbre, in the band under them. Once the hand has set a curve, the curves hold the keyboard: ⌫ takes points, never notes. A
// note clicked takes it back.

/// The points selected; none = the hand is in the curves all the same. Dropped by any selection of notes.
struct MidiCurveSelection: Equatable {
    var clipID: UUID
    var kind: MidiNoteCurveKind
    var points: Set<MidiCurvePointRef> = []
}

/// Points copied: note by note, from the start of each.
struct MidiCurvePassage {
    var kind: MidiNoteCurveKind
    var notes: [[AutomationPoint]]
}

extension EditViewModel {

    static func midiCurveCode(_ kind: MidiNoteCurveKind) -> String { "note.\(kind.rawValue)" }

    /// The curve the piano roll of `clip` edits; nil = none, or the clip is not MPE.
    func shownMidiCurve(of clip: SoundObject) -> MidiNoteCurveKind? {
        guard clip.mpe, let code = midiExpressionShownByClip[clip.id] else { return nil }
        return MidiNoteCurveKind.allCases.first { Self.midiCurveCode($0) == code }
    }

    func showMidiCurve(_ kind: MidiNoteCurveKind, inClip id: UUID) {
        midiExpressionShownByClip[id] = Self.midiCurveCode(kind)
        midiExpressionRange = nil
        midiCurveSelection = nil
    }

    /// The MPE box under the hand: ticked, the bend comes into view on the notes.
    func toggleMPE(clip id: UUID) {
        guard let clip = find(id: id) else { return }
        guard setMPE(!clip.mpe, clip: id), !clip.mpe else { return }
        settleMidiPitches(Set(clip.midiNotes.map(\.id)), inClip: id)
        if shownMidiCurve(of: find(id: id) ?? clip) == nil { showMidiCurve(.bend, inClip: id) }
    }

    /// The end of a gesture on these notes: each takes the number nearest to where it starts (@see MidiNoteCurves.settle), in the
    /// gesture's own undo step. The API's setters never come here: they stay exact.
    func settleMidiPitches(_ ids: Set<UUID>, inClip id: UUID) {
        guard let clip = find(id: id), clip.mpe,
              clip.midiNotes.contains(where: { n in var c = n.curves, p = n.pitch; return ids.contains(n.id) && c.settle(&p) }) else { return }
        updateMidiNotes(inObject: id) { notes in
            for i in notes.indices where ids.contains(notes[i].id) {
                var n = notes[i]
                if n.curves.settle(&n.pitch) { notes[i] = n }
            }
        }
    }

    static func midiCurveName(_ kind: MidiNoteCurveKind) -> String {
        switch kind {
        case .bend: return L("midi.curve.bend")
        case .pressure: return L("midi.curve.pressure")
        case .timbre: return L("midi.curve.timbre")
        }
    }

    /// The selection while it is what the keyboard acts on, without what an undo may have taken from under it.
    var liveMidiCurveSelection: MidiCurveSelection? {
        guard var s = midiCurveSelection, focusedPianoRollClipID == s.clipID, let clip = find(id: s.clipID),
              shownMidiCurve(of: clip) == s.kind else { return nil }
        if !s.points.isEmpty {
            let counts = Dictionary(uniqueKeysWithValues: clip.midiNotes.map { ($0.id, $0.curves[s.kind].count) })
            s.points = s.points.filter { $0.index < counts[$0.noteID] ?? 0 }
        }
        return s
    }

    /// Selects points (none = the curves hold the keyboard). The notes selected stay: they say which curves answer first.
    func selectMidiCurvePoints(_ points: Set<MidiCurvePointRef>, kind: MidiNoteCurveKind, inClip id: UUID) {
        let next = MidiCurveSelection(clipID: id, kind: kind, points: points)
        if midiCurveSelection != next { midiCurveSelection = next }
        if focusedMidiClipID != id { focusedMidiClipID = id }
    }

    /// Every point shown, of the notes selected or of all.
    func selectAllMidiCurvePoints() {
        guard let s = liveMidiCurveSelection, let clip = find(id: s.clipID) else { return }
        let shown = shownMidiNoteIDs(of: clip), picked = selectedMidiNoteIDs.intersection(shown)
        var refs: Set<MidiCurvePointRef> = []
        for n in clip.midiNotes where (picked.isEmpty ? shown : picked).contains(n.id) {
            for (i, p) in n.curves[s.kind].enumerated() where p.t >= 0 && p.t <= n.lengthBeats { refs.insert(.init(noteID: n.id, index: i)) }
        }
        selectMidiCurvePoints(refs, kind: s.kind, inClip: s.clipID)
    }

    /// Lays the curves of these notes, live (no undo point: the gesture has pushed its own).
    func setMidiNoteCurves(_ curves: [UUID: [AutomationPoint]], kind: MidiNoteCurveKind, inObject id: UUID) {
        guard !curves.isEmpty else { return }
        updateMidiNotes(inObject: id) { notes in
            for i in notes.indices { if let c = curves[notes[i].id] { notes[i].curves[kind] = MidiNoteCurves.clean(c, kind) } }
        }
    }

    /// One undo; nothing selected, nothing happens.
    func deleteSelectedMidiCurvePoints() {
        guard let s = liveMidiCurveSelection, !s.points.isEmpty, let clip = find(id: s.clipID) else { return }
        var left: [UUID: [AutomationPoint]] = [:]
        for n in clip.midiNotes where s.points.contains(where: { $0.noteID == n.id }) {
            left[n.id] = n.curves[s.kind].enumerated().filter { !s.points.contains(.init(noteID: n.id, index: $0.offset)) }.map(\.element)
        }
        pushUndo()
        setMidiNoteCurves(left, kind: s.kind, inObject: s.clipID)
        if s.kind == .bend { settleMidiPitches(Set(left.keys), inClip: s.clipID) }
        selectMidiCurvePoints([], kind: s.kind, inClip: s.clipID)
    }

    func copySelectedMidiCurvePoints() {
        guard let s = liveMidiCurveSelection, !s.points.isEmpty, let clip = find(id: s.clipID) else { return }
        sendClipboardIsLive = false
        let passages = Self.inReadingOrder(clip.midiNotes).map { n in
            n.curves[s.kind].enumerated().filter { s.points.contains(.init(noteID: n.id, index: $0.offset)) }.map(\.element)
        }.filter { !$0.isEmpty }
        midiNotesClipboard = MidiNotesClipboard(notes: [], sourceClipID: s.clipID, curves: .init(kind: s.kind, notes: passages))
        clipboardDidChangeHook?(.midiNotes)
    }

    func cutSelectedMidiCurvePoints() {
        copySelectedMidiCurvePoints()
        deleteSelectedMidiCurvePoints()
    }

    /// Lays the points copied on the notes selected, from the start of each: the first copied note goes to the first selected,
    /// and round again. What was there over the passage's length is replaced. One undo.
    func pasteMidiCurves(_ passage: MidiCurvePassage, inClip id: UUID) {
        guard let clip = find(id: id), clip.isMIDI, !passage.notes.isEmpty else { return }
        let targets = Self.inReadingOrder(clip.midiNotes.filter { selectedMidiNoteIDs.contains($0.id) })
        guard !targets.isEmpty else { refuse(L("midi.curve.paste.noNote")); return }
        var curves: [UUID: [AutomationPoint]] = [:], pasted: Set<MidiCurvePointRef> = []
        for (k, n) in targets.enumerated() {
            let laid = passage.notes[k % passage.notes.count]
            guard let from = laid.first?.t, let to = laid.last?.t else { continue }
            let kept = n.curves[passage.kind].filter { $0.t < from - 1e-6 || $0.t > to + 1e-6 }
            let before = kept.filter { $0.t < from }
            curves[n.id] = before + laid + kept.filter { $0.t > to }
            pasted.formUnion(laid.indices.map { .init(noteID: n.id, index: before.count + $0) })
        }
        pushUndo()
        setMidiNoteCurves(curves, kind: passage.kind, inObject: id)
        if passage.kind == .bend { settleMidiPitches(Set(curves.keys), inClip: id) }
        if clip.mpe {
            showMidiCurve(passage.kind, inClip: id)
            selectMidiCurvePoints(pasted, kind: passage.kind, inClip: id)
        }
    }

    private static func inReadingOrder(_ notes: [MidiNote]) -> [MidiNote] {
        notes.sorted { $0.startBeat != $1.startBeat ? $0.startBeat < $1.startBeat : $0.pitch < $1.pitch }
    }
}
