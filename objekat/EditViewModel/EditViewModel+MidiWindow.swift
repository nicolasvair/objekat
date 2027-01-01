import Foundation

// MARK: - The pieces of a MIDI clip (@see MidiContentWindow, the pure rules)

extension EditViewModel {

    /// What a piece of a MIDI clip holds: the notes and the expressions in ITS frame, its length, its window on a shared
    /// sequence (a live take) and its loop bounds.
    struct MidiPiece {
        var notes: [MidiNote]
        var expressions: [MidiExpressionLane]
        var lengthBeats: Double
        var sequence: MidiSequenceRef?
        var loopStart: Double?
        var loopEnd: Double?
    }

    /// The piece of `obj` whose window goes from `lo` to `hi` (seconds local to the clip; nil = its end).
    /// The ONE place that shifts a MIDI clip's content for a cut, a fragment, a hole, a trim:
    ///   • a classic clip: ALL its notes, shifted — what falls outside the piece is masked, not lost;
    ///   • a LOOPING clip: the same, the pattern staying anchored on the timeline (the bounds follow);
    ///   • a live take of a recording through a loop: the notes of its window and the reference moved with
    ///     it, the rest of the capture being one resolve away (@see MidiSequenceWindow).
    /// `freshIDs`: for a piece that is a NEW object (a note's id is unique across the project).
    /// `start`: where `obj` stood when `lo` and `hi` were read, for a caller that has already moved its edge.
    func midiPiece(of obj: SoundObject, from lo: Double, to hi: Double? = nil, freshIDs: Bool, start: Double? = nil) -> MidiPiece {
        let frame = tempoFrame(of: obj.id), zero = start ?? obj.startTime
        func beatsFromSeconds(_ t: Double) -> Double { frame.beats(from: zero, to: zero + t) }
        let loop = obj.loopMarkerLocalRange
        // A looping take cannot be a window on a line: the pattern it repeats would leave with the edge.
        let src = loop == nil ? obj : absorbingMidiSequence(obj)
        let loBeat = beatsFromSeconds(lo)
        let length = src.midiLengthBeats - loBeat
        let lengthBeats = max(0.01, hi.map { min(length, beatsFromSeconds($0) - loBeat) } ?? length)

        if let ref = src.liveMidiSequence {
            let hiBeat = hi.map { beatsFromSeconds($0) } ?? .infinity
            let eps = MidiContentWindow.epsilon
            let window = src.midiNotes.filter { $0.startBeat >= loBeat - eps && $0.startBeat < hiBeat - eps }
            var notes = MidiContentWindow.rebased(window, by: loBeat)
            if freshIDs { notes = Self.freshNoteIDs(notes) }
            let expressions = MidiExpressions.window(src.midiExpressions, offsetBeats: loBeat, lengthBeats: lengthBeats)
            return MidiPiece(notes: notes, expressions: expressions, lengthBeats: lengthBeats, sequence: ref.shifted(by: loBeat).signed(notes),
                             loopStart: obj.loopRangeStart, loopEnd: obj.loopRangeEnd)
        }

        var shift = loBeat
        var bounds = (obj.loopRangeStart, obj.loopRangeEnd)
        if let loop, lo != 0,
           let a = MidiContentWindow.anchoredLoop(loopIn: loop.start, loopOut: loop.end, shift: lo) {
            shift = beatsFromSeconds(a.noteShift)
            bounds = (a.loopIn, a.loopOut)
        }
        var notes = MidiContentWindow.rebased(src.midiNotes, by: shift)
        if freshIDs { notes = Self.freshNoteIDs(notes) }
        return MidiPiece(notes: notes, expressions: MidiExpressions.shifted(src.midiExpressions, by: shift),
                         lengthBeats: lengthBeats, sequence: nil,
                         loopStart: bounds.0, loopEnd: bounds.1)
    }

    /// Writes a piece into an object (its notes, its reference and its loop bounds — never its edges).
    func adopt(_ piece: MidiPiece, in obj: inout SoundObject) {
        obj.kind = .midiClip(notes: piece.notes, lengthBeats: piece.lengthBeats)
        obj.midiExpressions = piece.expressions
        obj.midiSequence = piece.sequence
        obj.loopRangeStart = piece.loopStart
        obj.loopRangeEnd = piece.loopEnd
    }

    /// `obj` as a CLASSIC clip: a live take keeps the whole capture it was looking at, masked on either side of
    /// its window. To be called by whatever is about to make it stop following its sequence (an edit of its
    /// notes, a loop, a paste into another project). Anything else comes back as it is.
    func absorbingMidiSequence(_ obj: SoundObject) -> SoundObject {
        guard let ref = obj.liveMidiSequence, let sequence = midiSequences[ref.id],
              case .midiClip(let notes, let lengthBeats) = obj.kind else { return obj }
        var o = obj
        o.kind = .midiClip(notes: MidiSequenceWindow.absorbed(ref: ref, current: notes, sequence: sequence),
                           lengthBeats: lengthBeats)
        // Its expressions too, whole, in the clip's frame.
        if let lanes = sequence.expressions { o.midiExpressions = MidiExpressions.shifted(lanes, by: ref.offsetBeats) }
        o.midiSequence = nil
        return o
    }

    /// The same over a whole sub-tree (what leaves for another project).
    func absorbingMidiSequences(_ obj: SoundObject) -> SoundObject {
        guard case .group(let children, let isExpanded) = obj.kind else { return absorbingMidiSequence(obj) }
        var o = obj
        o.kind = .group(children: children.map { absorbingMidiSequences($0) }, isExpanded: isExpanded)
        return o
    }

    /// The notes of a clip that are SHOWN (the piano roll's own reading): what a gesture on « every note »
    /// means. A masked note is never taken by it.
    func shownMidiNoteIDs(of obj: SoundObject) -> Set<UUID> {
        let length = beats(of: obj.id, at: obj.startTime, to: obj.duration)
        return Set(obj.midiNotes.filter { MidiContentWindow.shows($0, lengthBeats: length) }.map(\.id))
    }
}
