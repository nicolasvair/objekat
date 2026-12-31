import AppKit

// MARK: - Laying down a MIDI file (spec M-MID-24 to 29, I-MID-18 and 19)
//
// `MidiFile` reads the file and knows no model. This is the other half: a file becomes a clip, or one folded group
// with a clip per track, laid down by the very doors of any dropped file (`placeDropEntries`). The clips carry no
// instrument: one laid on the group plays them all.

extension EditViewModel {

    /// A MIDI file in a drop. `bpm` turns its beats into the seconds of the timeline: the project's tempo, set when
    /// the drop is committed.
    struct MidiFileEntry: Sendable {
        var url: URL
        var file: MidiFile
        var bpm: Double = 120

        nonisolated var name: String { url.deletingPathExtension().lastPathComponent }
        nonisolated var duration: Double { file.duration(bpm: bpm) }
    }

    /// A MIDI file nothing could be made of, with the reason (for the message).
    struct MidiFileRefusal: Sendable {
        let name: String
        let failure: MidiFile.Failure
    }

    static func midiObject(for entry: MidiFileEntry, start: Double, lane: Int) -> SoundObject {
        let parts = entry.file.parts
        func clip(_ part: MidiFile.Part, lane: Int, label: String) -> SoundObject {
            let perUnit = entry.file.beatsPerUnit(bpm: entry.bpm)
            let secondsPerBeat = 60 / entry.bpm
            let length = part.length * perUnit
            var o = SoundObject(id: UUID(), startTime: start, duration: length * secondsPerBeat, lane: lane, label: label,
                                kind: .midiClip(notes: part.notes.map {
                                    var n = MidiNote(pitch: $0.pitch, startBeat: $0.start * perUnit,
                                                     lengthBeats: $0.length * perUnit, velocity: $0.velocity)
                                    n.curves = MidiNoteCurves($0.curves, scale: perUnit)
                                    n.curves.settle(&n.pitch)
                                    return n
                                }, lengthBeats: length))
            o.midiExpressions = MidiExpressions.lanes(part.controls.map {
                .init(kind: expressionKind($0.kind), time: $0.at * perUnit * secondsPerBeat, value: $0.value)
            }, start: 0, bpm: entry.bpm)
            o.mpe = part.mpe
            return o
        }
        if parts.count == 1 { return clip(parts[0], lane: lane, label: entry.name) }
        let children = parts.enumerated().map { i, part in
            clip(part, lane: i, label: part.name ?? L("import.midi.track", i + 1))
        }
        return SoundObject(id: UUID(), startTime: start, duration: entry.duration, lane: lane, label: entry.name,
                           kind: .group(children: children, isExpanded: false))
    }

    private static func expressionKind(_ k: MidiFile.ControlKind) -> MidiExpressionKind {
        switch k {
        case .controller(let n): return .controller(n)
        case .pitchBend: return .pitchBend
        case .channelPressure: return .channelPressure
        case .polyPressure(let p): return .polyPressure(p)
        }
    }

    // MARK: The tempo

    enum MidiTempoChoice: Equatable { case project, file(Double) }

    /// The tempo of the first MIDI file of the drop that is not at the project's, as the project would hold it.
    func differingMidiTempo(in entries: [DropEntry]) -> (name: String, bpm: Double)? {
        for case .midi(let m) in entries {
            guard let t = m.file.tempo else { continue }
            let bpm = TempoText.rounded(max(20, min(300, t)))
            if bpm != TempoText.rounded(tempo) { return (m.name, bpm) }
        }
        return nil
    }

    /// Which tempo the drop keeps, asked once and only when they differ. nil = cancelled: nothing is laid down.
    /// `assume_yes` takes the first button, the project's tempo: it changes nothing else.
    func askMidiTempo(for entries: [DropEntry]) -> MidiTempoChoice? {
        guard let other = differingMidiTempo(in: entries) else { return .project }
        let mine = TempoText.display(tempo), theirs = TempoText.display(other.bpm)
        let title = L("import.midi.tempo.title", theirs)
        let info = L("import.midi.tempo.info", other.name, theirs, mine)
        if cannotAsk(title, info, hint: "pass tempo: project or file") { return nil }
        switch dialogPolicy {
        case .assumeYes:
            recordDialog(title, info, answer: "project")
            return .project
        case .assumeNo:
            recordDialog(title, info, answer: "cancel")
            return nil
        case .ask:
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = info
            alert.alertStyle = .informational
            alert.addButton(withTitle: L("import.midi.tempo.project", mine))
            alert.addButton(withTitle: L("import.midi.tempo.file", theirs))
            alert.addButton(withTitle: L("common.cancel")).keyEquivalent = "\u{1b}"
            switch alert.runModal() {
            case .alertFirstButtonReturn: return .project
            case .alertSecondButtonReturn: return .file(other.bpm)
            default: return nil
            }
        }
    }

    func reportMidiFileIssues(_ load: DropLoad) {
        guard let first = load.midiRefusals.first else { return }
        notify(L("import.midi.failed.title"),
               L(first.failure == .noNotes ? "import.midi.failed.noNotes" : "import.midi.failed.unreadable", first.name))
    }
}
