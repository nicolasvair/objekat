import Foundation

// MARK: - Markers, regions

/// A named point in time — or a named SPAN, when `duration > 0`.
///
/// ONE type for the marker and the region, because a region IS a marker that has an end: the
/// name, the selection, the deletion, the renaming, the persistence and the command API are the
/// same thing twice otherwise. Only the DRAWING branches on `isRegion` (a flag against a bar), and
/// that is one `if` rather than a second implementation.
///
/// TWO FRAMES OF REFERENCE, and this is the trap to keep in mind — the same trap the session
/// format already carries between seconds and beats:
///   - in `MarkerLane.markers`, `time` is ABSOLUTE on the timeline;
///   - in `SoundObject.markers`, `time` is RELATIVE to the start of the object, exactly like an
///     automation point (@see AutomationPoint) and for the same reason: moving the object, changing
///     its lane or trimming its right edge then costs nothing.
/// Nothing in the type distinguishes the two — a marker does not know where it lives. The
/// transformations below are written for the RELATIVE frame (they are what an editing gesture
/// applies to an object's markers); a lane's markers only ever get `shiftedInTime`, and only when
/// the whole timeline slides.
struct Marker: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var time: Double
    /// 0 = a point (a marker). > 0 = a span (a region).
    var duration: Double = 0
    var name: String = ""
    /// Its own hue, an index into `ObjectColorPalette`. nil = it takes the colour of whatever
    /// carries it — the ROW for a mark of the band, white for one carried by an object.
    ///
    /// Inheritance is the default on purpose: a colour is laid on a mark to say what KIND of mark
    /// it is (a cue, a question, a thing to redo), and a row recoloured must recolour everything on
    /// it that has not asked for otherwise. A hue set here is a deliberate exception, and it
    /// outlives a recolouring of the row.
    var colorIndex: Int? = nil

    init(id: UUID = UUID(), time: Double, duration: Double = 0, name: String = "",
         colorIndex: Int? = nil) {
        self.id = id
        self.time = time
        self.duration = duration
        self.name = name
        self.colorIndex = colorIndex
    }

    /// A tolerance rather than `> 0`: a region dragged down to nothing by a splice, or one whose
    /// bounds were computed, must read as a point rather than as a bar 3 nanoseconds wide.
    var isRegion: Bool { duration > 1e-9 }
    var endTime: Double { time + duration }

    /// The shortest a REGION may be, in seconds — the ONE definition, read by every door that sets
    /// a region's length: the band's crop, the creation from a time selection, the `marker.*` and
    /// `object.*_marker` commands, and the ripple's splice. Under a second a region no longer
    /// names a passage one can hear, and it is also what keeps it from collapsing into a point
    /// (`duration == 0` is what MAKES a marker). A floor, not a snap: nothing rounds to it.
    /// NOT applied on load — an older session's shorter region is read as it was written.
    static let minRegionDuration: Double = 1.0

    /// A length as a region may hold it: 0 (or less) stays 0 — a point, a marker — and anything
    /// positive is raised to `minRegionDuration`.
    static func clampedRegionDuration(_ d: Double) -> Double {
        d > 1e-9 ? Swift.max(minRegionDuration, d) : 0
    }

    enum CodingKeys: String, CodingKey { case id, time, duration, name, colorIndex }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id         = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        time       = try c.decode(Double.self, forKey: .time)
        duration   = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        name       = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        colorIndex = try c.decodeIfPresent(Int.self, forKey: .colorIndex)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(time, forKey: .time)
        if duration != 0 { try c.encode(duration, forKey: .duration) }
        if !name.isEmpty { try c.encode(name, forKey: .name) }
        // Written only when it IS an exception: an absent key reads as 'the colour of what carries
        // me', which is what nearly every mark wants.
        if let colorIndex { try c.encode(colorIndex, forKey: .colorIndex) }
    }
}

/// One ROW of the marker band: a named, colour-coded, showable/hideable layer holding markers and
/// regions together.
///
/// WHY SEVERAL ROWS rather than the single lane a DAW usually offers. A project passes through
/// several hands, and each pass wants to leave its own marks without erasing the previous ones —
/// the mixing notes, the editing points, someone else's questions. A row one can hide is what
/// makes those readings coexist; one row shared by everybody would make them fight for the same
/// 16 pixels.
///
/// A row is PURELY VISUAL: it names moments, it changes nothing that is heard. Nothing in the
/// engine knows it exists.
struct MarkerLane: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var name: String
    var colorIndex: Int
    /// Hidden = the row keeps its content and gives its 16 px back. It is not a deletion.
    var isVisible: Bool = true
    var markers: [Marker] = []

    init(id: UUID = UUID(), name: String, colorIndex: Int, isVisible: Bool = true,
         markers: [Marker] = []) {
        self.id = id
        self.name = name
        self.colorIndex = colorIndex
        self.isVisible = isVisible
        self.markers = markers
    }

    /// Markers in reading order. Storage is not assumed sorted — creating one in the middle of a
    /// row would otherwise have to hold that invariant, and nothing needs it but the drawing.
    var sortedMarkers: [Marker] { markers.sorted { $0.time < $1.time } }

    enum CodingKeys: String, CodingKey { case id, name, colorIndex, isVisible, markers }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id         = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name       = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        colorIndex = try c.decodeIfPresent(Int.self, forKey: .colorIndex) ?? 0
        isVisible  = try c.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true
        markers    = try c.decodeIfPresent([Marker].self, forKey: .markers) ?? []
    }
}

// MARK: - A comment laid on the timeline

/// A free text laid over a span of the timeline: a note to oneself or to the next person, in the
/// place it talks about.
///
/// It is NOT a `SoundObject`, and that is a decision rather than a shortcut. The closest precedent
/// in the model is the `aux` — an object that holds no file — and it reaches 22 files and 62 sites,
/// while still creating an object on the engine's side. A comment would be the first item with NO
/// engine object at all: a new special case in the one place of the project it is least safe to add
/// one (the engine sync). Living beside `items` — or inside a group's own `comments` list — it
/// touches neither the engine, nor the bake, nor the export, nor the stems.
///
/// WHERE IT LIVES. Either in `EditViewModel.comments` (the timeline's own) or in the
/// `SoundObject.comments` of a GROUP (a note laid in that group's band). In both cases `startTime`
/// is ABSOLUTE edit time, exactly as a child's `startTime` is, and `lane` is a BASE row of the
/// frame that holds it (the timeline's, or the group's band: 0 = the first row under the group).
/// So a comment behaves like a child of its group: a move or a copy of the group carries it
/// (@see SoundObject.shiftStartTimes), while a TRIM of the group's edge leaves it where it stands —
/// an absolute time does not follow an edge. It is drawn even where the group's window no longer
/// reaches (a note left before the in after a crop), and a deep cut gives it, whole, to the side where
/// it STARTS (a window-only cut COPIES it into both halves — the right one under a fresh id, and a part
/// outside its group's window is veiled like a child's: lot I, @see PlacedComment.window). A comment
/// inherits nothing else for free: the gestures that take time out or open it (ripple, "insert time")
/// name it explicitly — @see the extension below.
///
/// WHAT THE HAND DOES WITH IT (lot I, docs/plan_retouches_2026-12-09_I_commentaires_objets.md): it is a
/// BOX of the same rank as an object for every gesture that is about space and time — the rubber band,
/// ⇧-click, ↑/↓ and ⌘A take it (`FootprintRules`), its body starts the object's move (snap on its edges,
/// ⌥ copy, floor at 0, insertion between two rows: `MoveDragState.heldComment`), a zone that holds it
/// is carried like any other, its edges crop it (several at once: `CommentCrop`), a ripple or an insertion
/// of time slides the comments of the SELECTED rows. It stays out of everything that is about matter: it
/// never enters `selectedIDs`, the cutter does not cut it, it is not trimmed by the overlap resolution.
struct TimelineComment: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    /// Its start, in EDIT seconds — ALWAYS absolute, whichever list holds it.
    var startTime: Double
    var duration: Double
    /// LEGACY, read for the migration only. Before session format 43 a comment laid in a group sat
    /// in the timeline's list with this id and a `startTime` RELATIVE to the group; it now lives in
    /// the group's own `comments` (@see SoundObject.migratingGroupComments). Never written, and nil
    /// for every comment in memory once a project is loaded.
    var parentID: UUID? = nil
    /// The row it is laid on, in the BASE frame — `SoundObject.lane`'s own, not the visual row
    /// index. The timeline's frame when it lives in `EditViewModel.comments`, the holding group's
    /// band otherwise.
    ///
    /// BASE and not DISPLAY, and this is the whole point: opening a group inserts its children's
    /// rows into the display and pushes everything below DOWN. A display row stored here would stay
    /// put while the lane it was talking about slid away, so a note left beside a clip would end up
    /// beside somebody else's. Stored in the base frame it moves with the rest, and the conversion
    /// is done at the one place it is needed — the drawing and the hit-testing
    /// (@see TimelineView.displayLane(for:), and the recurring trap it belongs to:
    /// every conversion counts `expandedSpan`, groups AND open piano rolls AND automation bands).
    var lane: Int
    /// The text, in markdown. Inline only (bold, italic, code, links) — that is what SwiftUI's
    /// `AttributedString(markdown:)` renders in a `Text`, and it is what a note needs.
    var text: String = ""
    /// A hue from `ObjectColorPalette`, or nil — and nil is WHITE rather than a hue of the palette.
    /// A comment is not matter: it must not read as one more object laid on the lane, and white is
    /// the one value the object palette does not hold. A hue is then something one CHOOSES, to sort
    /// the notes among themselves.
    var colorIndex: Int? = nil

    init(id: UUID = UUID(), startTime: Double, duration: Double, lane: Int,
         text: String = "", colorIndex: Int? = nil, parentID: UUID? = nil) {
        self.id = id
        self.startTime = startTime
        self.duration = duration
        self.lane = lane
        self.text = text
        self.colorIndex = colorIndex
        self.parentID = parentID
    }

    var endTime: Double { startTime + duration }

    enum CodingKeys: String, CodingKey {
        case id, startTime, duration, lane, text, colorIndex, parentID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id         = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        startTime  = try c.decode(Double.self, forKey: .startTime)
        duration   = try c.decode(Double.self, forKey: .duration)
        lane       = try c.decodeIfPresent(Int.self, forKey: .lane) ?? 0
        text       = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        colorIndex = try c.decodeIfPresent(Int.self, forKey: .colorIndex)
        // Present only in a session written before format 43 (@see parentID).
        parentID   = try c.decodeIfPresent(UUID.self, forKey: .parentID)
    }

    /// `parentID` is never written: the holder is the list the comment sits in.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(startTime, forKey: .startTime)
        try c.encode(duration, forKey: .duration)
        try c.encode(lane, forKey: .lane)
        try c.encode(text, forKey: .text)
        try c.encodeIfPresent(colorIndex, forKey: .colorIndex)
    }
}

// MARK: - Transformations of an object's markers under the editing gestures
//
// The strict counterpart of `Array where Element == AutomationLane` (@see Automation.swift), with
// the SAME five names and the same semantics — because these two payloads are transformed at the
// same ~30 call sites, one line each. Two identical names side by side is what keeps a gesture from
// remembering the curves and forgetting the markers.
//
// The one place they part company is the empty case. An empty curve must never be created (the
// 'no point = no automation' invariant, where an absent row hands the parameter back to its static
// value); an empty marker list is simply a list with nothing in it, and a marker whose material
// has gone is DELETED rather than interpolated — a name for a passage that no longer exists would
// be a lie, where a curve's value is still needed.
extension Array where Element == Marker {

    /// Markers shifted by `dt` in the object's frame. `dt < 0` = the origin moves forward
    /// (trimming the left edge, the right half of a cut): the marker stays stuck to the MATERIAL
    /// and not to the edge.
    ///
    /// Non-destructive, exactly like an automation point and a trimmed clip's MIDI notes: a marker
    /// pushed past the start keeps a NEGATIVE time and comes back if the edge is reopened. It is
    /// simply not drawn.
    func shiftedInTime(by dt: Double) -> [Marker] {
        guard dt != 0 else { return self }
        return map { var m = $0; m.time += dt; return m }
    }

    /// Time scaled (varispeed). `k` = the timeline's stretch factor, `oldSpeed / newSpeed`: a
    /// region has to tighten with the material it names, hence its `duration` scaling too.
    func timeScaled(by k: Double) -> [Marker] {
        guard k > 0, k != 1 else { return self }
        return map { var m = $0; m.time *= k; m.duration *= k; return m }
    }

    /// Flipped inside a window of length `duration` — the counterpart of a clip played backwards.
    /// A point at `t` lands on `duration - t`; a region [t, t+d] lands on
    /// [duration - t - d, duration - t], since it is the SPAN that mirrors and not its left edge.
    func mirroredInTime(over duration: Double) -> [Marker] {
        map { var m = $0; m.time = duration - m.endTime; return m }
    }

    /// Cuts at the relative time `s`: what is before stays in the left frame, what is after is
    /// rebased on the cut.
    ///
    /// A REGION that straddles the cut is divided in two, each half keeping the name — the same
    /// thing that happens to the object itself, whose two halves both keep their label. A region
    /// names a passage; cutting the passage cuts the region.
    func splitInTime(at s: Double) -> (left: [Marker], right: [Marker]) {
        var l: [Marker] = [], r: [Marker] = []
        for m in self {
            // A point, or a region entirely on one side.
            if m.endTime <= s || !m.isRegion {
                if m.time < s { l.append(m) }
                else { var q = m; q.time -= s; r.append(q) }
                continue
            }
            if m.time >= s {
                var q = m; q.time -= s; r.append(q)
                continue
            }
            // A region straddling the cut: one half each, the name on both.
            var left = m
            left.duration = s - m.time
            l.append(left)
            var right = m
            right.id = UUID()          // two halves cannot share an identity
            right.time = 0
            right.duration = m.endTime - s
            r.append(right)
        }
        return (l, r)
    }

    /// Takes the span [from, to] out and closes the gap behind it (the ripple's counterpart of
    /// `splitInTime`, for an object that keeps ONE identity).
    ///
    /// A marker inside the hole DISAPPEARS: it named material that has gone. A region overlapping
    /// the hole loses the overlapping part and keeps the rest — never less than
    /// `minRegionDuration`, lengthened from its start if need be; one entirely inside disappears
    /// with it. Times local to the object, as everywhere here.
    func splicedInTime(removing from: Double, to: Double) -> [Marker] {
        let hole = to - from
        guard hole > 1e-9 else { return self }
        var out: [Marker] = []
        for m in self {
            guard m.isRegion else {
                if m.time < from { out.append(m) }
                else if m.time >= to { var q = m; q.time -= hole; out.append(q) }
                continue                                  // inside the hole: it goes
            }
            let lo = Swift.max(m.time, from), hi = Swift.min(m.endTime, to)
            let overlap = Swift.max(0, hi - lo)
            guard overlap > 1e-9 else {                   // wholly outside the hole
                var q = m
                if m.time >= to { q.time -= hole }
                out.append(q)
                continue
            }
            let newDuration = m.duration - overlap
            guard newDuration > 1e-9 else { continue }    // wholly swallowed
            var q = m
            q.time = Swift.min(m.time, from)
            // Never shorter than the floor: what is left is kept, and lengthened from its (shifted)
            // start up to `minRegionDuration` if the hole ate too much of it.
            q.duration = Marker.clampedRegionDuration(newDuration)
            out.append(q)
        }
        return out
    }

    /// Opens a blank of `length` seconds at the time `at` — the exact inverse of `splicedInTime`
    /// over the same span (insert, then remove [at, at + length]: the identity, for a region of at
    /// least `minRegionDuration`). The ruler's "insert time".
    ///
    /// A mark AT or AFTER `at` slides forward by `length`, a region included — it starts on the far
    /// side of the blank. A REGION that CONTAINS `at` (starts before it, ends after it) is
    /// LENGTHENED: it names a passage and the passage has just grown, so its start stays and its end
    /// goes on by `length`. A mark or a region that ends AT `at` (or before) is left alone — the
    /// blank opens after it. Nothing is ever dropped. Times in whatever frame the caller holds.
    func insertingTime(at: Double, length: Double) -> [Marker] {
        guard length > 1e-9 else { return self }
        return map { m in
            var q = m
            if m.time >= at {
                q.time += length
            } else if m.isRegion, m.endTime > at {
                q.duration += length
            }
            return q
        }
    }
}

// MARK: - The same gestures on COMMENTS (the timeline's, or a group's)
//
// A comment is a text laid on the timeline (@see TimelineComment) and it has to follow time when
// time is taken out or opened (the ripple delete, "insert time"). The rule is the POINT rule of the
// marks above, read on the comment's START — the user's ruling: one that starts at or after the edit
// slides, one that starts in a removed span goes, one that starts before keeps its start AND its
// length (it is not lengthened nor trimmed). The same functions serve the timeline's list and a
// group's own `comments`: both hold ABSOLUTE times, so there is no frame to convert.
extension Array where Element == TimelineComment {

    /// Takes the span [from, to] out and closes the gap: a comment starting after it slides back by
    /// its length, one starting INSIDE it disappears (it was written beside material that has
    /// gone), one starting before it stays as it is.
    func splicedInTime(removing from: Double, to: Double) -> [TimelineComment] {
        let hole = to - from
        guard hole > 1e-9 else { return self }
        var out: [TimelineComment] = []
        for c in self {
            if c.startTime < from { out.append(c) }
            else if c.startTime >= to { var q = c; q.startTime -= hole; out.append(q) }
            // else: inside the hole, it goes.
        }
        return out
    }

    /// Opens a blank of `length` at `at`: a comment starting at or after `at` slides forward.
    func insertingTime(at: Double, length: Double) -> [TimelineComment] {
        guard length > 1e-9 else { return self }
        return map { c in
            guard c.startTime >= at else { return c }
            var q = c; q.startTime += length; return q
        }
    }

    /// Every comment moved by `dt` seconds (a group carried in time carries its notes).
    func shiftedInTime(by dt: Double) -> [TimelineComment] {
        guard dt != 0 else { return self }
        return map { var c = $0; c.startTime += dt; return c }
    }

    /// Divides at the absolute time `t` by the START rule: a comment starting before `t` goes left,
    /// one starting at or after goes right. Each is kept WHOLE — a note that straddles the cut is
    /// never shortened nor duplicated (the user's decision: it stays on the side where it begins).
    func partitioned(at t: Double) -> (left: [TimelineComment], right: [TimelineComment]) {
        var l: [TimelineComment] = [], r: [TimelineComment] = []
        for c in self { if c.startTime < t { l.append(c) } else { r.append(c) } }
        return (l, r)
    }

    /// The comments that START in [lo, hi) — whole, never cropped.
    func inSpan(_ lo: Double, _ hi: Double) -> [TimelineComment] {
        filter { $0.startTime >= lo && $0.startTime < hi }
    }

    /// The same notes under new identities: every copy needs them, a selection or an edit naming a
    /// comment by id would otherwise be ambiguous.
    var withFreshIDs: [TimelineComment] {
        map { var c = $0; c.id = UUID(); return c }
    }
}

// MARK: - The same gesture on a SPAN (the playback loop)
extension ClosedRange where Bound == Double {

    /// A span under an "insert time" of `length` at `at`: one that starts at or after `at` slides
    /// whole; one that CONTAINS `at` is LENGTHENED (the passage it names has grown, its start
    /// stays); one that ends at or before `at` is left alone. Returns the span unchanged in that
    /// last case. The playback loop's rule.
    func insertingTime(at: Double, length: Double) -> ClosedRange<Double> {
        guard length > 1e-9 else { return self }
        if lowerBound >= at { return (lowerBound + length)...(upperBound + length) }
        if upperBound > at { return lowerBound...(upperBound + length) }
        return self
    }

    /// The mirror, [from, to] taken out: what stands after slides back, the part inside goes. nil when nothing is left.
    func removingTime(from: Double, to: Double) -> ClosedRange<Double>? {
        func moved(_ t: Double) -> Double { t <= from ? t : (t >= to ? t - (to - from) : from) }
        let lo = moved(lowerBound), hi = moved(upperBound)
        return hi - lo > 1e-6 ? lo...hi : nil
    }
}
