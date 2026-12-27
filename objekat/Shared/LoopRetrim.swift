import Foundation

/// The arithmetic of a loop's grid: the phase of a pattern, where its bounds are SHOWN, and what a looping GROUP
/// becomes when its left edge moves or when it is cut. Foundation only, compiled alone by
/// `tools/test_loop_retrim.swift`. A looping CLIP's own window is `ClipReading.window`.
///
/// The rule all of them serve (M-GRP-09): the pattern is ANCHORED, in the matter AND on the timeline. The repeats keep
/// their grid, an edge only moves the WINDOW over that grid, and what is heard at an instant that stays inside the
/// window does not change. Going out and back is the identity.
enum LoopRetrim {

    /// `x` modulo `p`, in `[0, p)`; a value within `1e-9` of a whole number of periods is snapped
    /// to 0 so that a round trip (+δ then −δ) returns EXACTLY the initial phase instead of `P − ε`.
    static func phase(_ x: Double, period p: Double) -> Double {
        guard p > 0 else { return 0 }
        let k = (x / p).rounded()
        if abs(x - k * p) < 1e-9 { return 0 }
        let r = x - (x / p).rounded(.down) * p
        return r >= p ? 0 : max(0, r)
    }

    // MARK: - Where the bounds are SHOWN

    /// How far the IN/OUT markers are drawn (and grabbed) from where they are STORED, in seconds
    /// local to the block: `k·P` with `k` the smallest whole number of periods that brings IN onto
    /// the block's left edge or after it (`IN + k·P ≥ 0`), 0 when IN is already there.
    ///
    /// Why. After a left trim the anchored retrim (@see ClipReading.window) leaves IN in `]−P, 0]`: BEFORE the
    /// left edge, where nothing is drawn and nothing can be grabbed — the bounds seemed lost the
    /// moment the edge crossed them. The cycle that follows is the same pattern one period later,
    /// so it is that one that is shown: IN at `IN + k·P`, OUT at `OUT + k·P`, the FIRST cycle that
    /// starts inside the block. Storage and engine are untouched; this is a reading, and the one
    /// function the drawing, the hit test, the hover and the drag preview all call.
    ///
    /// Dragging the marker shown by `d` moves the stored bound by the same `d` (the offset is
    /// carried through the gesture, @see `LoopRangeDragState.shift`).
    ///
    /// A range with no period (OUT ≤ IN) is shown where it is. A block shorter than the distance to
    /// the shown IN has no marker to draw (the caller only draws what falls inside the block):
    /// opening the block again brings them back.
    nonisolated static func displayShift(start: Double, end: Double) -> Double {
        let period = end - start
        guard period > 1e-6, start < -1e-9 else { return 0 }
        // A hair of tolerance so that an IN that lies one whole period before the edge (to the bit)
        // is shown ON the edge instead of one period further.
        let k = max(0, (-start / period - 1e-9).rounded(.up))
        return k * period
    }

    /// `(start, end)` shifted by `displayShift` — the bounds as they are shown — and the shift itself.
    nonisolated static func displayed(start: Double, end: Double) -> (start: Double, end: Double, shift: Double) {
        let shift = displayShift(start: start, end: end)
        return (start + shift, end + shift, shift)
    }

    /// Where the markers stand for a block `duration` seconds long: the shift that brings them onto
    /// the cycle to show, and whether they are PINNED onto the block's edges.
    ///
    /// The cycle shown is the first one that starts at or after the left edge (`displayShift`). When
    /// the block is shorter than the distance to that IN — a crop leaves no cycle boundary inside
    /// it — there is nothing to grab, and the bounds would be lost. Then the cycle shown is the one
    /// that CROSSES the block (the one holding its left edge: IN ≤ 0 < OUT), and since both of its
    /// bounds lie outside the block (IN before the left edge, OUT after the right one) they are
    /// PINNED onto the two edges, where the upper half of an edge stays grabbable
    /// (@see ClipEditZone.resolve). Dragging a pinned marker moves the STORED bound by the hand's
    /// travel, from where it really is. The same function draws, hit-tests, hovers and previews.
    struct MarkerFrame: Equatable {
        var shift: Double
        var pinned: Bool
    }

    nonisolated static func markerFrame(start: Double, end: Double, duration: Double) -> MarkerFrame {
        let period = end - start
        guard period > 1e-6 else { return MarkerFrame(shift: 0, pinned: false) }
        var shift = displayShift(start: start, end: end)
        guard start + shift > duration + 1e-9 else { return MarkerFrame(shift: shift, pinned: false) }
        // No cycle starts inside the block: take the cycle that holds its left edge (one period back
        // when IN had to be pushed; an IN stored past the right edge stays where it is).
        if shift > 0 { shift -= period }
        return MarkerFrame(shift: shift, pinned: true)
    }

    /// The markers' positions (seconds local to the block): the stored bounds + `shift`, onto the
    /// block's edges when `pinned`. For a pinned frame the TRUE positions (unclamped) are the stored
    /// bounds + `shift`; these are the ones that are drawn and hit-tested.
    nonisolated static func markerPositions(start: Double, end: Double, frame: MarkerFrame,
                                            duration: Double) -> (start: Double, end: Double) {
        let a = start + frame.shift, b = end + frame.shift
        guard frame.pinned else { return (a, b) }
        let hi = max(0, duration)
        return (min(max(a, 0), hi), min(max(b, 0), hi))
    }

    // MARK: - The left edge of a LOOPING group

    /// A looping group's new frame: the content's shift and the bounds local to the new edge.
    struct Porthole: Equatable {
        var shift: Double
        var loopStart: Double
        var loopEnd: Double
    }

    /// What keeps the phase of a looping GROUP whose left edge comes to lie at `time`: how far its
    /// content must move (`shift`, the group's own children being what the loop repeats) and its
    /// IN/OUT bounds local to the new edge. The group counterpart of `ClipReading.window`: a group has no
    /// file to read at an offset, so the pattern is anchored by laying its content on the repeat
    /// that starts at or before the edge (the bounds come out ≤ 0, like the right half of a cut).
    ///
    /// The grid starts at `min(startTime, IN)`, not at IN: a group whose IN lies inside it plays IN
    /// on its LEFT EDGE.
    ///
    /// `allowEarlier`: false = a cut or a deletion (the edge only ever moves INTO the group, so the
    /// repeat is never before the grid's origin); true = a trim, whose edge may also go OUT beyond
    /// the origin, where the grid carries on backwards — the pattern gains cycles. Then the content
    /// moves by whole periods, and `time` within `1e-9` periods of a repeat counts as ON it, so that
    /// going out and back is the identity.
    ///
    /// `nil` when the loop has no period (OUT − IN ≤ 1 ms).
    nonisolated static func porthole(startTime: Double, loopStart a: Double, loopEnd b: Double,
                         at time: Double, allowEarlier: Bool) -> Porthole? {
        let period = b - a
        guard period > 0.001 else { return nil }
        let inAbs  = startTime + a                      // the IN point, in timeline time
        let origin = min(startTime, inAbs)              // where the engine's repeats start
        let x = (time - origin) / period
        var k: Double
        if allowEarlier {
            let r = x.rounded()
            k = abs(x - r) < 1e-9 ? r : x.rounded(.down)
        } else {
            k = max(0, x.rounded(.down))
        }
        if k == 0 { k = 0 }                             // never −0.0
        let newInAbs = origin + k * period
        let loopStart = newInAbs - time
        return Porthole(shift: newInAbs - inAbs,
                        loopStart: loopStart == 0 ? 0 : loopStart,
                        loopEnd: loopStart + period)
    }

    // MARK: - The RIGHT half of a cut looping group: the pattern ROTATED onto its edge

    /// Where the content of the right half of a looping group cut at `time` goes, so that the
    /// half sounds exactly as before AND its content lies inside its own window, IN on its left
    /// edge (IN = 0, OUT = P): the pattern is ROTATED at the phase `φ` the cut falls on.
    ///
    /// In the ORIGINAL group's frame (absolute times), with `inAbs` the IN point of the repeat
    /// under way and `cutAbs = inAbs + φ` the material heard at the cut:
    ///   • pre  `[…, inAbs[`        (before IN, never heard)   → just before the new IN  (`+φ`)
    ///   • head `[inAbs, cutAbs[`   (the part of the repeat already played) → at the END of the new
    ///     first repeat (`+P`) — where the loop's own wrap used to put it;
    ///   • tail `[cutAbs, outAbs[`  (what is still to play) → ON the new edge (`+0`);
    ///   • post `[outAbs, …[`       (after OUT, never heard) → just after the new OUT (`+φ`).
    /// Each is then carried by `shift` (the porthole's whole periods). The content is cut at the
    /// three bounds first (`cuts`), so no piece straddles two regions. `φ = 0` (a cut ON a repeat):
    /// no cut, everything moves by `shift` — the plain porthole, already canonical.
    ///
    /// The bound the RIGHT half takes is local: `loopStart = 0`, `loopEnd = P`.
    struct Rotation: Equatable {
        var shift: Double
        var phi: Double
        var period: Double
        var inAbs: Double
        var cutAbs: Double
        var outAbs: Double

        static let eps = 1e-9

        /// The bounds the content must be cut at (empty when `φ = 0`).
        var cuts: [Double] { phi == 0 ? [] : [inAbs, cutAbs, outAbs] }

        /// How far a piece (or a comment) STARTING at `s`, original frame, is carried.
        func move(forStart s: Double) -> Double {
            guard phi > 0 else { return shift }
            if s < inAbs - Rotation.eps  { return shift + phi }      // pre
            if s < cutAbs - Rotation.eps { return shift + period }   // head
            if s < outAbs - Rotation.eps { return shift }            // tail
            return shift + phi                                       // post
        }
    }

    /// `nil` when the group does not loop usably (@see porthole).
    nonisolated static func rotation(startTime: Double, loopStart a: Double, loopEnd b: Double,
                                     at time: Double) -> Rotation? {
        guard let p = porthole(startTime: startTime, loopStart: a, loopEnd: b,
                               at: time, allowEarlier: false) else { return nil }
        let period = b - a
        var shift = p.shift
        var phi = -p.loopStart
        // A cut ON a repeat, within the float's noise: the next repeat, not a sliver of a rotation.
        if phi < Rotation.eps { phi = 0 }
        if period - phi < Rotation.eps { phi = 0; shift += period }
        // The IN point of the repeat under way, ORIGINAL frame (before `shift`): after the shift it
        // lies `φ` before the cut.
        let inOrig = (time - phi) - shift
        return Rotation(shift: shift, phi: phi, period: period,
                        inAbs: inOrig, cutAbs: inOrig + phi, outAbs: inOrig + period)
    }
}
