import Foundation

// MARK: - A MIDI clip is a WINDOW on its notes — the pure rules
//
// A clip's edges never destroy a note: what begins before beat 0 or at/after the clip's end is MASKED
// (neither drawn, nor editable, nor heard) and comes back when the edge is pulled out again. A trim
// always worked that way; every gesture that makes a PIECE of a clip (the cut, a zone copied or
// removed, the deep cut of a group) now does too: the piece keeps ALL the notes, shifted into its frame.
//
//   • A note straddling an edge keeps its length: the clip's end silences it, and its tail is not
//     triggered again on the other side (its attack lies before that piece's beat 0).
//   • `rebased` is the ONE shift, `joined` the ONE join: whatever else a MIDI clip comes to carry in
//     beats relative to its start has these two places to follow.
//
// Foundation only, compiled and asserted alone (tools/test_midi_content_window.swift).

enum MidiContentWindow {

    /// Two instants closer than this (beats) are one: the noise of seconds ↔ beats.
    static let epsilon = 1e-7

    /// `notes` seen from a frame whose origin is `shift` beats LATER. An attack within the float's
    /// noise of the new origin is laid ON it, or it would be masked by a rounding.
    static func rebased(_ notes: [MidiNote], by shift: Double) -> [MidiNote] {
        guard shift != 0 else { return notes }
        return notes.map { n in
            var m = n
            m.startBeat -= shift
            if abs(m.startBeat) < epsilon { m.startBeat = 0 }
            return m
        }
    }

    /// True when the note's attack is inside `[0, lengthBeats[`: it is heard.
    static func shows(_ n: MidiNote, lengthBeats: Double) -> Bool {
        n.startBeat >= 0 && n.startBeat < lengthBeats - epsilon
    }

    /// The notes of ONE clip out of two pieces: `a` (window `[0, lengthA[`) and `b`, whose beat 0 lands at
    /// `offsetB` (past `lengthA`, the gap is silence; before it, the two overlap and every note shown stays).
    ///
    ///   • what each piece SHOWS is kept, whole; what is masked at the two OUTER ends stays masked there;
    ///   • what is masked at the JUNCTION goes: it was not heard, and the join would bring it to light;
    ///   • a note `a` shows that runs past `a`'s end was heard up to that end only: it is cut there, UNLESS
    ///     `b` touches `a` and holds the same note masked (one note a cut went through): it is whole again.
    static func joined(_ a: [MidiNote], lengthA: Double, _ b: [MidiNote], offsetB: Double) -> [MidiNote] {
        let contiguous = abs(offsetB - lengthA) < 1e-4
        var out: [MidiNote] = []
        for n in a where n.startBeat < lengthA - epsilon {
            var m = n
            if n.startBeat >= 0, n.startBeat + n.lengthBeats > lengthA + epsilon {
                let twin = contiguous && b.contains {
                    $0.startBeat < 0 && $0.pitch == n.pitch && $0.velocity == n.velocity
                        && abs($0.startBeat + offsetB - n.startBeat) < 1e-4
                        && abs($0.lengthBeats - n.lengthBeats) < 1e-4
                }
                if !twin { m.lengthBeats = max(0.01, lengthA - n.startBeat) }
            }
            out.append(m)
        }
        for n in b where n.startBeat >= 0 {
            var m = n
            m.startBeat += offsetB
            out.append(m)
        }
        return out
    }

    // MARK: - The loop

    /// Where a looping clip's pattern goes when the clip's LEFT edge moves by `shift` beats (positive = in):
    /// the pattern stays anchored on the timeline, the edge only moves the window over it — the rule of a
    /// looping audio clip (@see LoopRetrim.anchored) and of a group's porthole.
    ///
    /// `loopIn` / `loopOut`: beats, local to the current edge. An IN inside the block plays ON the left
    /// edge (the existing convention), so the cycle under way starts at `min(0, IN)`. The result is the
    /// canonical form: IN in `]−P, 0]`. `noteShift` is what `rebased` must take off the notes so that they
    /// stay on the pattern. nil when the loop has no period.
    static func anchoredLoop(loopIn: Double, loopOut: Double, shift: Double)
        -> (noteShift: Double, loopIn: Double, loopOut: Double)? {
        let period = loopOut - loopIn
        guard period > 1e-6 else { return nil }
        let phi = LoopRetrim.phase(shift - min(0, loopIn), period: period)
        let newIn = phi == 0 ? 0 : -phi                 // never −0.0
        return (loopIn - newIn, newIn, newIn + period)
    }

    /// What the engine is handed for a looping clip: the pattern in its own frame (its loop range cannot
    /// start below zero) and the PHASE at the left edge. `lift` is added to the notes and to the bounds.
    static func engineLoop(loopIn: Double, loopOut: Double) -> (lift: Double, start: Double, end: Double, phase: Double) {
        guard loopIn < 0 else { return (0, loopIn, loopOut, 0) }
        return (-loopIn, 0, loopOut - loopIn, -loopIn)
    }

    /// The notes of a looping clip in that frame, reduced to what the cycle PLAYS: those that overlap
    /// `[IN, OUT[`, one that began before IN starting on it (what the engine does of it anyway, but it
    /// refuses a note below 0).
    static func patternNotes(_ notes: [MidiNote], loopIn: Double, loopOut: Double) -> [MidiNote] {
        let lift = engineLoop(loopIn: loopIn, loopOut: loopOut).lift
        return notes.compactMap { n in
            let end = n.startBeat + n.lengthBeats
            guard n.startBeat < loopOut - epsilon, end > loopIn + epsilon else { return nil }
            var m = n
            m.startBeat = max(n.startBeat, loopIn) + lift
            if abs(m.startBeat) < epsilon { m.startBeat = 0 }
            m.lengthBeats = end + lift - m.startBeat
            return m
        }
    }
}

extension MidiSequenceWindow {
    /// Everything the sequence holds, in the clip's frame: the notes the clip has (untouched, ids included),
    /// plus the others MASKED on either side. What a take becomes when it stops following its sequence:
    /// nothing of the capture is lost, an edge pulled out still reveals it.
    static func absorbed(ref: MidiSequenceRef, current: [MidiNote], sequence: MidiSequence) -> [MidiNote] {
        // Compared by what they ARE and not by id: a copy of a take carries fresh ids.
        var held: [Int: [Double]] = [:]
        for n in current { held[n.pitch, default: []].append(n.startBeat) }
        var out = current
        for n in sequence.notes {
            let start = n.startBeat - ref.offsetBeats
            if held[n.pitch]?.contains(where: { abs($0 - start) < 1e-6 }) == true { continue }
            out.append(MidiNote(pitch: n.pitch, startBeat: start, lengthBeats: n.lengthBeats, velocity: n.velocity))
        }
        return out
    }
}
