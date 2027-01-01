import Foundation

// MARK: - The expressions of a MIDI clip in the piano roll (@see MidiExpressions for the rules)
//
// The band under the notes shows ONE kind at a time. Its gestures are the notes': a double click makes or deletes a point,
// dragging a point moves it, dragging the background traces a selection — here a passage in time — that ⌫, ⌘X, ⌘C and ⌘V
// work on and that moves whole; the band's pencil draws instead of selecting. The passage copied goes into the notes' own
// clipboard (`MidiNotesClipboard.expression`): ⌘V lays the last thing copied, notes or a passage.

/// The passage of one lane selected in a piano roll, in beats from the clip's start.
struct MidiExpressionRange: Equatable {
    var clipID: UUID
    var kind: MidiExpressionKind
    var from: Double
    var to: Double

    /// Both edges included: the point one traced up to is in.
    func contains(_ beat: Double) -> Bool { beat >= from - MidiExpressions.epsilon && beat <= to + MidiExpressions.epsilon }
}

extension EditViewModel {

    /// The kinds a band offers besides those the clip holds.
    static let usualMidiExpressions: [MidiExpressionKind] = [.pitchBend, .channelPressure, .controller(1), .controller(2),
                                                             .controller(7), .controller(11), .sustain]

    /// The kind the piano roll of `clip` shows: the one chosen, else the first the clip holds; nil = no band.
    func shownMidiExpression(of clip: SoundObject) -> MidiExpressionKind? {
        guard let choice = midiExpressionShownByClip[clip.id] else { return clip.midiExpressions.first?.kind }
        return MidiExpressionKind(code: choice)
    }

    /// The band shows the notes' velocities (@see MidiVelocityBandView) and not an expression.
    static let velocityBandCode = "velocity"
    func showsMidiVelocities(of clip: SoundObject) -> Bool { midiExpressionShownByClip[clip.id] == Self.velocityBandCode }

    func showMidiVelocities(inClip id: UUID) {
        midiExpressionShownByClip[id] = Self.velocityBandCode
        midiExpressionRange = nil
        midiCurveSelection = nil
    }

    /// Lays the velocities of these notes, live (no undo point: the gesture has pushed its own).
    func setMidiVelocities(_ velocities: [UUID: Int], inClip id: UUID) {
        guard !velocities.isEmpty else { return }
        updateMidiNotes(inObject: id) { notes in
            for i in notes.indices { if let v = velocities[notes[i].id] { notes[i].velocity = v } }
        }
    }

    /// Chooses the kind shown (nil = hides the band).
    func showMidiExpression(_ kind: MidiExpressionKind?, inClip id: UUID) {
        midiExpressionShownByClip[id] = kind?.code ?? ""
        midiExpressionRange = nil
        midiCurveSelection = nil
    }

    /// The selected passage while it is what the keyboard acts on: its piano roll holds the keyboard and shows its kind.
    var liveMidiExpressionRange: MidiExpressionRange? {
        guard let r = midiExpressionRange, focusedPianoRollClipID == r.clipID, let clip = find(id: r.clipID),
              shownMidiExpression(of: clip) == r.kind else { return nil }
        return r
    }

    /// Selects a passage (nil = none): the notes selected are let go of, ⌫ has one thing in front of it.
    func selectMidiExpression(_ range: MidiExpressionRange?) {
        if range != nil { selectedMidiNoteIDs = [] }     // its `didSet` drops the passage: the order matters
        midiExpressionRange = range
        if let range { focusedMidiClipID = range.clipID }
    }

    /// The points of one lane of a clip.
    func midiExpressionPoints(_ id: UUID, _ kind: MidiExpressionKind) -> [MidiExpressionPoint] {
        find(id: id)?.midiExpressions.first { $0.kind == kind }?.points ?? []
    }

    /// Replaces the points of a lane, live (no undo point: the gesture has pushed its own). An empty list removes the lane.
    func setMidiExpressionPoints(_ points: [MidiExpressionPoint], kind: MidiExpressionKind, inClip id: UUID) {
        update(id: id) { obj in
            // A take stops following its sequence: it keeps the whole capture, notes and other lanes.
            obj = absorbingMidiSequence(obj)
            var lanes = obj.midiExpressions.filter { $0.kind != kind }
            let bounded = points.map { MidiExpressionPoint(beat: $0.beat, value: $0.value.clamped(to: kind.range)) }
            lanes.append(.init(kind: kind, points: bounded.sorted { $0.beat < $1.beat }))
            obj.setMidiExpressions(lanes)
        }
        // The lane emptied stays in front of the hand.
        if midiExpressionShownByClip[id] == nil { midiExpressionShownByClip[id] = kind.code }
        isDirty = true
    }

    /// Deletes the points of the selected passage. One undo.
    func deleteSelectedMidiExpression() {
        guard let r = liveMidiExpressionRange else { return }
        let points = midiExpressionPoints(r.clipID, r.kind)
        let kept = points.filter { !r.contains($0.beat) }
        guard kept.count != points.count else { return }
        pushUndo()
        setMidiExpressionPoints(kept, kind: r.kind, inClip: r.clipID)
    }

    /// Copies the selected passage: its points from its start, and the value in force there.
    func copySelectedMidiExpression() {
        guard let r = liveMidiExpressionRange else { return }
        sendClipboardIsLive = false
        let lane = MidiExpressionLane(kind: r.kind, points: midiExpressionPoints(r.clipID, r.kind))
        var points = lane.points.filter { r.contains($0.beat) }.map { MidiExpressionPoint(beat: $0.beat - r.from, value: $0.value) }
        if points.first.map({ $0.beat > MidiExpressions.epsilon }) ?? true, let v = lane.value(at: r.from) {
            points.insert(.init(beat: 0, value: v), at: 0)
        }
        guard !points.isEmpty else { return }
        midiNotesClipboard = MidiNotesClipboard(notes: [], sourceClipID: r.clipID,
                                                expression: .init(kind: r.kind, points: points), expressionLength: r.to - r.from)
        clipboardDidChangeHook?(.midiNotes)
    }

    func cutSelectedMidiExpression() {
        copySelectedMidiExpression()
        deleteSelectedMidiExpression()
    }

    /// Lays a copied passage at the caret, in the kind the target's band shows (its own when the band is closed): what was
    /// there over its length is replaced. One undo; the caret goes to its end, as the notes' paste does.
    func pasteMidiExpression(_ lane: MidiExpressionLane, length: Double, inClip id: UUID, atBeat beat: Double) {
        guard let clip = find(id: id), clip.isMIDI else { return }
        let kind = shownMidiExpression(of: clip) ?? lane.kind
        let scale = Double(kind.range.upperBound) / Double(lane.kind.range.upperBound)
        let pasted = lane.points.map {
            MidiExpressionPoint(beat: $0.beat + beat, value: kind.range == lane.kind.range ? $0.value : Int((Double($0.value) * scale).rounded()))
        }
        let range = MidiExpressionRange(clipID: id, kind: kind, from: beat, to: beat + length)
        pushUndo()
        setMidiExpressionPoints(midiExpressionPoints(id, kind).filter { !range.contains($0.beat) } + pasted, kind: kind, inClip: id)
        midiExpressionShownByClip[id] = kind.code
        selectMidiExpression(range)
        seekRequest = tempoFrame(of: id).time(from: clip.startTime, plus: beat + length)
    }

    /// The name of a kind, as the band's menu writes it.
    static func midiExpressionName(_ kind: MidiExpressionKind) -> String {
        switch kind {
        case .pitchBend: return L("midi.expression.bend")
        case .channelPressure: return L("midi.expression.pressure")
        case .polyPressure(let p): return L("midi.expression.polyPressure", "\(p)")
        case .controller(1): return L("midi.expression.modulation")
        case .controller(2): return L("midi.expression.breath")
        case .controller(7): return L("midi.expression.volume")
        case .controller(11): return L("midi.expression.expression")
        case .controller(64): return L("midi.expression.sustain")
        case .controller(let n): return "CC \(n)"
        }
    }
}
