import Foundation

// MARK: - Drawing the notes where the tempo varies (spec S-TMP-01, M-TMP-11)
//
// The previews of the timeline draw a clip's notes at ONE tempo. Where the map says otherwise they are handed what the engine
// is: the copy counted at that one tempo (`steady`), whose notes fall on the same instants. Nothing here is ever edited.

extension EditViewModel {

    struct DrawnTempo {
        var writes = -1
        var map: TempoMap?
        /// A group somewhere has a tempo of its own.
        var own = false
        var made: [UUID: (from: SoundObject, to: SoundObject)] = [:]
    }

    /// Something is counted at another tempo than the document's first one.
    private var tempoVaries: Bool {
        let roots = items                                   // observed, whatever the cache answers
        if drawnTempo.writes != itemsWriteCount || drawnTempo.map != tempoMap {
            func own(_ list: [SoundObject]) -> Bool {
                list.contains { o in
                    guard case .group(let children, _) = o.kind else { return false }
                    return o.ownTempo != nil || own(children)
                }
            }
            drawnTempo = DrawnTempo(writes: itemsWriteCount, map: tempoMap, own: own(roots))
        }
        return drawnTempo.own || tempoMap.constantBPM == nil
    }

    private func made(_ o: SoundObject) -> SoundObject {
        if let kept = drawnTempo.made[o.id], kept.from == o { return kept.to }
        var out = steady(o, in: tempoFrame(of: o.id))
        out.ownTempo = o.ownTempo
        drawnTempo.made[o.id] = (o, out)
        return out
    }

    /// A group as the timeline draws its content.
    func drawn(_ o: SoundObject) -> SoundObject { o.isGroup && tempoVaries ? made(o) : o }

    func drawn(_ e: LaneEntry) -> LaneEntry {
        guard e.item.isGroup, tempoVaries else { return e }
        return LaneEntry(displayLane: e.displayLane, item: made(e.item), absStart: e.absStart, depth: e.depth, parentID: e.parentID,
                         expandedSpan: e.expandedSpan, clipLo: e.clipLo, clipHi: e.clipHi)
    }

    /// The notes of a MIDI clip to draw, and the loop to fold them by, `looping` being the one shown: none when the turns do not
    /// all last the same time, they are then written out.
    func drawnNotes(_ clip: SoundObject, looping: (start: Double, end: Double)?) -> (notes: [MidiNote], loop: (start: Double, end: Double)?) {
        guard clip.isMIDI, tempoVaries else { return (clip.midiNotes, looping) }
        // A loop the hand is changing is shown by its first turn.
        if let l = looping, let own = clip.loopMarkerLocalRange, own.start != l.start || own.end != l.end {
            return (drawn(clip.midiNotes, of: clip), looping)
        }
        let out = made(clip)
        return (out.midiNotes, out.loopMarkerLocalRange == nil ? nil : looping)
    }

    /// Notes of `clip` that are not its own (a window previewed under the hand).
    func drawn(_ notes: [MidiNote], of clip: SoundObject) -> [MidiNote] {
        guard tempoVaries else { return notes }
        var o = clip
        o.midiSequence = nil
        o.loopEnabled = false
        o.midiNotes = notes
        return steady(o, in: tempoFrame(of: clip.id)).midiNotes
    }
}
