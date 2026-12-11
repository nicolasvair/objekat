import Foundation

// MARK: - Addressing an automatable parameter
//
// ParamRef names WHAT is automated, independently of the object carrying it: an automation is
// the pair (ParamRef, [AutomationPoint]). The addressing is uniform — the object's gain and
// pan, the chain trims, a send's level, a plugin's parameter — so that a single code path
// reads, draws and (later) pushes any curve to the engine. Every new target is added HERE,
// not in the views.

/// An automatable parameter of a `SoundObject`.
///
/// `Hashable`: it doubles as a row identity in the automation band (one row = one ParamRef)
/// and as a de-duplication key. `Codable` with an explicit discriminant (`type`), like
/// `SoundObject.Kind`: the session JSON stays readable and a case added later renumbers
/// nothing.
enum ParamRef: Codable, Equatable, Hashable {
    /// The object's fader, in dB.
    case volume
    /// The object's pan, -1 (left) … +1 (right).
    case pan
    /// The INPUT trim of the plugin chain, in dB — DECODABLE ONLY (a file written before format 25):
    /// `LegacyGainMigration` moves such a curve onto a gain stage's `gain` at load, and nothing
    /// produces this case any more (the engine has no trim to aim it at).
    case chainInGain
    /// The OUTPUT trim of the plugin chain, in dB — decodable only, like `chainInGain`.
    case chainOutGain
    /// The level of a send towards an aux, in dB. `auxID` = the receiving aux (`AuxSend.auxID`).
    case send(auxID: UUID)
    /// A parameter of a plugin in the rack. `pluginKey` = `ObjectPlugin.id` (already the key the
    /// engine receives, see `getPluginParams:` / `setPluginParam:`), `paramID` = the parameter
    /// identifier the engine reports in that same call.
    case plugin(pluginKey: UUID, paramID: String)
    /// The SPEED of an audio clip, in semitones (varispeed: 2^(st/12) — duration AND pitch). Unlike
    /// every other target it moves the object's GEOMETRY: the clip's length is the time its source
    /// range takes at the speed drawn, and an edit makes the untouched points follow their
    /// material (@see SpeedWarp, EditViewModel.reflowSpeed). Audio clips only, never looping.
    case speed
    /// A parameter of an IMAGE effect (@see VideoEffect): `effectID` = the effect's id, `key` = the
    /// parameter's key. Normalised 0…1 like a plugin's; never pushed to the engine — the picture is drawn
    /// in Swift, and reads the curve there (@see VideoEffectsRender).
    case videoEffect(effectID: UUID, key: String)

    private enum CodingKeys: String, CodingKey { case type, auxID, pluginKey, paramID, effectID, key }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .volume:       try c.encode("volume", forKey: .type)
        case .pan:          try c.encode("pan", forKey: .type)
        case .chainInGain:  try c.encode("chainInGain", forKey: .type)
        case .chainOutGain: try c.encode("chainOutGain", forKey: .type)
        case .speed:        try c.encode("speed", forKey: .type)
        case .send(let auxID):
            try c.encode("send", forKey: .type)
            try c.encode(auxID, forKey: .auxID)
        case .plugin(let pluginKey, let paramID):
            try c.encode("plugin", forKey: .type)
            try c.encode(pluginKey, forKey: .pluginKey)
            try c.encode(paramID,   forKey: .paramID)
        case .videoEffect(let effectID, let key):
            try c.encode("videoEffect", forKey: .type)
            try c.encode(effectID, forKey: .effectID)
            try c.encode(key,      forKey: .key)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "volume":       self = .volume
        case "pan":          self = .pan
        case "chainInGain":  self = .chainInGain
        case "chainOutGain": self = .chainOutGain
        case "speed":        self = .speed
        case "send":
            self = .send(auxID: try c.decode(UUID.self, forKey: .auxID))
        case "plugin":
            self = .plugin(pluginKey: try c.decode(UUID.self, forKey: .pluginKey),
                           paramID:   try c.decode(String.self, forKey: .paramID))
        case "videoEffect":
            self = .videoEffect(effectID: try c.decode(UUID.self, forKey: .effectID),
                                key: try c.decode(String.self, forKey: .key))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c,
                debugDescription: "unknown ParamRef: \(other)")
        }
    }

    /// The short name shown at the head of a row, WITHOUT resolving any external name: a send or
    /// a plugin parameter only has a readable name if you ask the project (the aux's name, the
    /// plugin's name). The full label is composed on the view-model's side
    /// (@see EditViewModel.automationLabel).
    var shortLabel: String {
        switch self {
        case .volume:       return "volume"
        case .pan:          return "pan"
        case .chainInGain:  return "trim in"
        case .chainOutGain: return "trim out"
        case .send:         return "envoi"
        case .plugin:       return "plugin"
        case .speed:        return "vitesse"
        case .videoEffect:  return "image"
        }
    }

    /// The parameter's value range — the VERTICAL axis of its automation row. The bounds are the
    /// ones the inspector already imposes (fader: -96…40 dB, send: `sendMinDb`…`sendMaxDb`), so
    /// that a curve and the static setting talk about the same scale.
    ///
    /// Plugin parameters are NORMALISED 0…1 — and that is OUR convention, not the engine's:
    /// Tracktion does normalise the parameters of an EXTERNAL plugin, but not those of a built-in,
    /// whose range is in real units (a frequency runs from 30 to 18000 Hz). Without that
    /// normalisation, the same curve would mean two different things depending on the plugin's
    /// family. Denormalisation happens when pushing, given the range the engine announces
    /// (@see EditViewModel.denormalizedPluginValue).
    var valueRange: ClosedRange<Float> {
        switch self {
        case .volume:                     return -96...40
        case .pan:                        return -1...1
        case .chainInGain, .chainOutGain: return -24...24
        case .send:                       return sendMinDb...sendMaxDb
        case .plugin, .videoEffect:       return 0...1
        case .speed:                      return -48...48
        }
    }

    /// The value's STEP under a gesture: a whole dB for everything counted in dB, 10 % for pan —
    /// exactly the steps of the inspector's boxes, so that a curve is set on the same numbers as a
    /// fader. nil for a plugin parameter: its normalised range has no unit, and a step there would
    /// be arbitrary.
    ///
    /// It is a DETENT, not a snap, and the difference is the whole point: it answers neither to
    /// the timeline's snap nor to ⌘. The grid is about TIME — where a point is PLACED — and a
    /// value has nothing to place itself against; reducing the precision is about not having to
    /// decide between -3.0 and -3.4 dB, and that is wanted whatever the grid is doing. Exactly the
    /// same rule, for exactly the same reason, as the pan's (@see EditViewModel.detentedPan), and
    /// it lives at the hand's door (@see AutomationBandView.detentedValue), never in the model:
    /// a curve pushed to the engine and a script's own value stay exact.
    var valueStep: Float? {
        switch self {
        case .volume, .chainInGain, .chainOutGain, .send: return 1
        case .pan:                                        return 0.1
        case .plugin, .videoEffect:                       return nil
        case .speed:                                      return 1
        }
    }

    /// The parameter's 'resting' value, drawn faintly on an empty row: it places the axis's zero
    /// (0 dB, the centre of the pan) without which an empty band has no scale.
    var neutralValue: Float {
        switch self {
        case .volume, .chainInGain, .chainOutGain, .send: return 0
        case .pan:                                        return 0
        case .plugin, .videoEffect:                       return 0.5
        case .speed:                                      return 0
        }
    }

    /// A dB value → text: NO decimal when the value is round (`+3 dB`, `-12 dB`), one when it
    /// carries something (`-12.5 dB`). The value is first brought onto the tenth it is read at, so
    /// that a -11.97 coming out of a drag reads `-12 dB` and not `-12.0 dB`; zero carries NO sign
    /// at all (`0 dB`, never `+0 dB` nor `-0 dB`).
    /// The detent already lands the gesture on whole dB (@see `valueStep`): a decimal shown here
    /// means the value really has one.
    static func formatDb(_ value: Float) -> String {
        let tenths = (value * 10).rounded()
        let rounded = tenths == 0 ? 0 : tenths / 10
        let hasDecimal = tenths.truncatingRemainder(dividingBy: 10) != 0
        // Zero has no direction: `+0 dB` reads like a gain that is not one (and `-0 dB` like an
        // attenuation that is not one either). The explicit sign is kept for everything else — it
        // is what tells a gain from a cut at a glance.
        guard rounded != 0 else { return "0 dB" }
        return String(format: hasDecimal ? "%+.1f dB" : "%+.0f dB", rounded)
    }

    /// Value → short text, in the parameter's unit. Shown during an editing gesture, where a low
    /// line says nothing precise to the eye: it is the only figure one has.
    func format(_ value: Float) -> String {
        switch self {
        case .volume, .chainInGain, .chainOutGain:
            return Self.formatDb(value)
        case .send:
            return value <= sendMinDb ? "-∞" : Self.formatDb(value)
        case .pan:
            if abs(value) < 0.005 { return "C" }
            return String(format: "%@%.0f", value < 0 ? "G" : "D", abs(value) * 100)
        case .plugin:
            return String(format: "%.2f", value)
        case .videoEffect:
            return String(format: "%.0f %%", value * 100)
        case .speed:
            // Semitones and the ratio they make: "+7 dt ×1.50". A whole semitone shows no decimal.
            let st = (value * 10).rounded() / 10
            let ratio = exp2(Double(st) / 12)
            let stText = st.truncatingRemainder(dividingBy: 1) == 0
                ? String(format: st == 0 ? "0 dt" : "%+.0f dt", st)
                : String(format: "%+.1f dt", st)
            return stText + String(format: " ×%.2f", ratio)
        }
    }
}

extension ParamRef {
    /// The same target, with the AUX it names transposed into a copy of the subtree: a send that
    /// pointed at a copied aux now points at its copy. For a curve, the counterpart of what
    /// `EditViewModel.remappingSends` does to the send itself — without it, the curve and the send
    /// it drives would end up on two different auxes.
    ///
    /// The other cases are returned as they are. Remapping PLUGINS is another matter
    /// (@see SoundObject.remapping): a plugin's identity is never copied, and a curve whose plugin
    /// has no counterpart is dropped rather than left dangling.
    func remappingAux(using idMap: [UUID: UUID]) -> ParamRef {
        guard case .send(let auxID) = self, let mapped = idMap[auxID] else { return self }
        return .send(auxID: mapped)
    }
}

// MARK: - Point and curve

/// An automation point.
///
/// TIME RELATIVE to the start of the clip, in SECONDS — exactly as MIDI notes are in relative
/// beats (`MidiNote.startBeat`). An intended consequence: moving an object along the timeline,
/// changing its lane or trimming its RIGHT edge touches NO point.
///
/// The flip side is that any gesture which moves the ORIGIN of that reference without moving the
/// material (trimming the LEFT edge, the right half of a cut, a fragment of a time selection)
/// has to rebase the points itself, just as the same gesture already rebases a MIDI clip's notes
/// (@see EditViewModel.updateTrim). The transformations that take care of it are gathered below
/// (`shifted` / `split` / `mirrored` / `timeScaled`); a NEGATIVE time is legitimate there — it is
/// material hidden by the edge, not an error (@see AutomationLane.audiblePoints).
///
/// `c` is the CURVATURE of the segment leaving this point: 0 = straight, ±1 = a step, a smooth
/// monotonic bend in between (@see AutomationCurveShape for the family and its exact properties).
/// The engine does not share that family: a bent segment is SAMPLED into straight ones on the way
/// to it (@see EditViewModel.engineCurvePoints), only straight segments and the ±1 steps going
/// through as they are.
nonisolated struct AutomationPoint: Codable, Equatable, Hashable, Sendable {
    var t: Double   // seconds from the start of the clip
    var v: Float    // the value, within `ParamRef.valueRange`
    var c: Float    // curvature of the outgoing segment, -1…+1

    init(t: Double, v: Float, c: Float = 0) {
        self.t = t; self.v = v; self.c = c
    }
}

/// The curve of ONE parameter on ONE object.
///
/// The invariant 'no point = no automation': a row with no point does not exist in
/// `SoundObject.automation`, and the model's static value (volume, pan, send level…) goes on
/// ruling alone. So the views must never create an empty entry to 'reserve' a row — the
/// pending row is computed, not stored
/// (@see SoundObject.automationRows).
struct AutomationLane: Codable, Equatable, Identifiable {
    var param: ParamRef
    var points: [AutomationPoint]
    var id: ParamRef { param }

    init(param: ParamRef, points: [AutomationPoint] = []) {
        self.param = param
        self.points = points
    }

    /// Points sorted by increasing time — the order in which a polyline is drawn. Storage is not
    /// assumed sorted: the editing gestures (the next step) move points around, and demanding that
    /// they keep the order would be one more invariant to hold.
    var sortedPoints: [AutomationPoint] { points.sorted { $0.t < $1.t } }
}

/// ONE point, named across the whole project: whose object, which curve, which storage slot.
///
/// Addressed by STORAGE INDEX and not by an id of its own, and that is a decision rather than a
/// shortcut. The whole existing API already addresses points that way
/// (`removeAutomationPoint(at:)`, `adjustAutomationCurvature(at:)`, and
/// `AutomationBandGeometry.ordered`, whose comment calls the storage index "the only stable
/// identifier of a point during a gesture"); a curve can carry hundreds of points, each of which
/// would gain a UUID in the session file and a migration behind it; and the storage is NEVER
/// re-sorted — the invariant is already written above `AutomationLane.points`.
///
/// The price is paid in one place and has to be paid there in full: a selection MUST be purged at
/// every STRUCTURAL change, because an index that survives a point being added or removed now
/// names somebody else. @see EditViewModel.clearAutomationPointSelection and its callers.
struct AutomationPointRef: Hashable {
    let objectID: UUID
    let param: ParamRef
    let index: Int

    init(objectID: UUID, param: ParamRef, index: Int) {
        self.objectID = objectID
        self.param = param
        self.index = index
    }
}

/// The ⌥-wheel's curvature gesture under way (@see EditViewModel.automationCurveWheelAnchor).
struct AutomationCurveWheelAnchor: Equatable {
    let objectID: UUID
    let param: ParamRef
    let index: Int
    /// The knob and the hold owed by the straight-line detent (@see AutomationCurveShape.wheelStep).
    var detent: AutomationCurveShape.WheelDetent
    /// The last curvature the gesture laid: a curve changed by anything else since re-anchors.
    var written: Float
}

// MARK: - Transformations of a curve under the editing gestures
//
// Storing time RELATIVE to the start of the object (@see AutomationPoint) makes moving, changing
// lane and trimming the RIGHT edge free: nothing moves in the points' frame of reference. It does
// NOT make free the gestures that move the ORIGIN of that frame without moving the material
// (trimming the left edge, the right half of a cut, a fragment of a time selection), nor those
// that transform the material itself (reverse, varispeed).
//
// All of them come down to the four primitives below. They live in the MODEL, with no
// view-model and no engine, because they have a dozen callers scattered about (cut, overlaps,
// time selection, clipboard) and a single one of them rewritten wrongly would make the curves
// slide on that one path alone — the kind of divergence one only hears, long afterwards.
extension AutomationLane {

    /// Points shifted by `dt` seconds in the object's frame. `dt < 0` = the origin moves forward
    /// (trimming the left edge, the right half of a cut): the curve stays stuck to the MATERIAL
    /// and not to the edge.
    ///
    /// Non-destructive, exactly like the MIDI notes of a trimmed clip: points that have gone past
    /// the start keep a NEGATIVE time and come back if the edge is reopened. They are neither drawn
    /// nor grabbable (the band starts at x = 0), but they really are PUSHED to the engine: a curve
    /// lives in EDIT time, where `start + t` stays positive, and that is what gives the parameter
    /// the RIGHT value from the clip's very first frame — the one the curve reaches on the way,
    /// not the one of the first point still visible. @see engineCurvePoints, which only bounds at
    /// the TIMELINE's zero.
    func shifted(by dt: Double) -> AutomationLane {
        guard dt != 0 else { return self }
        var l = self
        for i in l.points.indices { l.points[i].t += dt }
        return l
    }

    /// Time scaled (varispeed). `k` = the timeline's STRETCH factor, hence
    /// `oldSpeed / newSpeed`: speeding a clip up shortens it, and its curve tightens by as much so
    /// as to stay opposite the same material.
    ///
    /// CURVATURE is invariant: `c` shapes the segment's NORMALISED progress (@see
    /// AutomationCurveShape.progress), which a scaling of time leaves unchanged.
    func timeScaled(by k: Double) -> AutomationLane {
        guard k > 0, k != 1 else { return self }
        var l = self
        for i in l.points.indices { l.points[i].t *= k }
        return l
    }

    /// A curve flipped inside a window of length `duration` — the counterpart of a clip played
    /// backwards: what was heard at `t` is now heard at `duration - t`, and the curve has to
    /// follow.
    ///
    /// Curvature takes more than mirroring the times: `c` belongs to the OUTGOING segment of a
    /// point (the engine's convention, @see AutomationCurveMath). After the flip, the point that
    /// OPENS a segment is the one that used to close it — so the curvature moves back one place —
    /// and it changes SIGN: the family satisfies `1 − f_c(1 − u) = f_{−c}(u)` EXACTLY (@see
    /// AutomationCurveShape), for a rising as for a falling segment, the steps of ±1 included.
    func mirrored(over duration: Double) -> AutomationLane {
        let s = sortedPoints
        guard !s.isEmpty else { return self }
        var out: [AutomationPoint] = []
        out.reserveCapacity(s.count)
        for i in stride(from: s.count - 1, through: 0, by: -1) {
            out.append(AutomationPoint(t: duration - s[i].t, v: s[i].v,
                                       c: i > 0 ? -s[i - 1].c : 0))
        }
        return AutomationLane(param: param, points: out)
    }

    /// Cuts the curve at the relative time `s`: the left half keeps its frame, the right half is
    /// rebased on the cut. Both receive an INTERPOLATED point at the cut, at the value the curve
    /// takes there — without it, each half would set off from its surviving neighbour and the cut
    /// would be heard as a jump.
    ///
    /// A half is always returned non-empty when the curve was: the engine holds its FIRST value
    /// before the first point and its LAST after the last (@see AutomationCurveMath.value). A half
    /// with no point would therefore fall back on the static setting — the parameter would change
    /// value for the sole reason that we cut.
    ///
    /// The segment that STRADDLES the cut keeps its shape EXACTLY on both sides: the curve family
    /// is closed under restriction (@see AutomationCurveShape.subCurvature), so its left point takes
    /// the curvature of the part before the cut and the point laid at the cut that of the part
    /// after. (Until October 2026 both halves carried the SAME curvature over a shorter span — the
    /// old bézier could not be subdivided in this one-parameter model — and the inside of that
    /// segment was redrawn.)
    func split(at s: Double) -> (left: AutomationLane, right: AutomationLane) {
        var sorted = sortedPoints
        guard !sorted.isEmpty else { return (self, self) }
        let vCut = AutomationCurveMath.value(at: s, in: sorted, default: param.neutralValue)
        var cCut = sorted.last(where: { $0.t < s })?.c ?? 0
        if let cut = AutomationCurveMath.cutCurvatures(at: s, in: sorted) {
            sorted[cut.leftIndex].c = cut.left
            cCut = cut.right
        }

        var left = sorted.filter { $0.t < s }
        if left.isEmpty {
            left = [AutomationPoint(t: 0, v: vCut)]          // the plateau before the first point
        } else if sorted.contains(where: { $0.t >= s }) {
            left.append(AutomationPoint(t: s, v: vCut))
        }

        var right = sorted.filter { $0.t >= s }.map { p -> AutomationPoint in
            var q = p; q.t -= s; return q
        }
        if right.first.map({ $0.t > 1e-9 }) ?? true {
            right.insert(AutomationPoint(t: 0, v: vCut, c: cCut), at: 0)
        }
        return (AutomationLane(param: param, points: left),
                AutomationLane(param: param, points: right))
    }

}

// MARK: - The same transformations on ALL of an object's curves
//
// The form the editing sites actually call: they handle the whole `SoundObject.automation`
// array, never a single row.
extension Array where Element == AutomationLane {

    func shiftedInTime(by dt: Double) -> [AutomationLane] { map { $0.shifted(by: dt) } }

    func timeScaled(by k: Double) -> [AutomationLane] { map { $0.timeScaled(by: k) } }

    func mirroredInTime(over duration: Double) -> [AutomationLane] {
        map { $0.mirrored(over: duration) }
    }

    /// Cuts every curve at `s`. Empty rows are dropped on both sides:
    /// 'no point = no automation' (@see AutomationLane).
    func splitInTime(at s: Double) -> (left: [AutomationLane], right: [AutomationLane]) {
        var l: [AutomationLane] = [], r: [AutomationLane] = []
        for lane in self where !lane.points.isEmpty {
            let (a, b) = lane.split(at: s)
            if !a.points.isEmpty { l.append(a) }
            if !b.points.isEmpty { r.append(b) }
        }
        return (l, r)
    }

    /// Takes the span [from, to] OUT of every curve and closes the gap behind it: what followed
    /// `to` comes back to rest on `from`. The ripple's counterpart of `splitInTime` — the object
    /// keeps ONE identity (it is not divided in two), so its curves have to be spliced rather
    /// than distributed. Times LOCAL to the object, as everywhere in this file.
    ///
    /// The seam takes the value of what comes AFTER: at `from` one now hears what one used to
    /// hear at `to`, and the interpolated point the left cut left there would have drawn a jump
    /// towards a value nothing plays any more.
    func splicedInTime(removing from: Double, to: Double) -> [AutomationLane] {
        let hole = to - from
        guard hole > 1e-9 else { return self }
        var out: [AutomationLane] = []
        for lane in self where !lane.points.isEmpty {
            let after  = lane.split(at: to).right.shifted(by: from)
            let before = lane.split(at: from).left.points.filter { $0.t < from - 1e-9 }
            let points = (before + after.points).sorted { $0.t < $1.t }
            if !points.isEmpty { out.append(AutomationLane(param: lane.param, points: points)) }
        }
        return out
    }

    /// Opens a blank of `length` seconds at `at` in every curve — the "insert time" counterpart of
    /// `splicedInTime`, times LOCAL to the object. What follows `at` slides forward by `length`; what
    /// precedes it stays; and the stretch between them HOLDS the value the curve had at `at`, flat:
    /// a blank is silence of time, not a ramp from one value to the next.
    ///
    ///  • No point before `at`: the whole curve shifts (the engine already holds a curve's first
    ///    value before its first point, so the blank is flat by itself).
    ///  • No point at or after `at`: nothing to do (the last value is held to the end anyway).
    ///  • The curve CROSSES `at`: the cut `split(at:)` gives both halves an interpolated point at
    ///    `at` (the left one with a straight outgoing segment, which is the plateau), and the right
    ///    half, shifted, opens on a point at `at + length` carrying the same value and the curvature
    ///    of the segment that was straddled — so the shape after the blank is exactly the shape
    ///    that was there, and the two points around the blank are what make it flat.
    func insertingTime(at: Double, length: Double) -> [AutomationLane] {
        guard length > 1e-9 else { return self }
        var out: [AutomationLane] = []
        for lane in self where !lane.points.isEmpty {
            let hasBefore = lane.points.contains { $0.t < at }
            let hasAfter  = lane.points.contains { $0.t >= at }
            if !hasAfter {
                out.append(lane)
            } else if !hasBefore {
                out.append(lane.shifted(by: length))
            } else {
                let (l, r) = lane.split(at: at)
                out.append(AutomationLane(param: lane.param,
                                          points: l.points + r.shifted(by: at + length).points))
            }
        }
        return out
    }
}
