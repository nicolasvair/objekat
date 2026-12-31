import Foundation

// MARK: - The reference and the clips that follow it (spec M-MID-39 to 44; the rules are `ReferenceTuning`'s)
//
// The document only says each clip's role, and which notes were detached. The correction (`lift`, in semitones, added to a note's
// bend) is found again every time it is needed: laid on the engine's copy of the document (`tuningForEngine`), and on what the piano
// roll draws (`heard`). Written in the curves by a freeze alone.

extension EditViewModel {

    /// What the reference was read from, so that it is not read again at every frame.
    struct ReferenceSource: Equatable {
        struct Clip: Equatable {
            var notes: [MidiNote]
            var start: Double, loop: [Double]
            var passes: [TimePass]
        }
        var clips: [Clip]
        var tempo: Double
    }

    private static func loop(of o: SoundObject) -> (from: Double, to: Double)? {
        o.loopEnabled ? (o.loopRangeStart ?? 0, o.loopRangeEnd ?? o.duration) : nil
    }

    /// When the content of `o` plays, for an object that plays at `outer`.
    private static func passes(_ o: SoundObject, in outer: [TimePass]) -> [TimePass] {
        o.isInfinite ? outer : TimePass.through(outer, start: o.startTime, end: o.startTime + o.duration, loop: loop(of: o))
    }

    private func outerPasses(of id: UUID) -> [TimePass] {
        ancestorChain(of: id).reversed().reduce([.whole]) { Self.passes($1, in: $0) }
    }

    /// The MPE clips of that role, and when what is above them plays. What a consolidated object holds has none.
    private func tunedClips(_ role: TuningRole) -> [(clip: SoundObject, outer: [TimePass])] {
        var out: [(SoundObject, [TimePass])] = []
        let closed = sessionContentRootIDs
        func walk(_ list: [SoundObject], _ frame: TempoFrame, _ outer: () -> [TimePass]) {
            for o in list where !closed.contains(o.id) {
                // As the engine has it: counted at one tempo, its turns written out where they are not all as long.
                if o.tuningRole == role, o.isMIDI, o.mpe { out.append((steady(o, in: frame), outer())) }
                if case .group(let children, _) = o.kind { walk(children, self.frame(inside: o, above: frame)) { Self.passes(o, in: outer()) } }
            }
        }
        walk(items, projectFrame) { [.whole] }
        return out
    }

    /// The chords of the reference; nil when no clip dictates. Muted, a clip still does; its disabled notes do not.
    var referenceTuning: ReferenceTuning? {
        let found = tunedClips(.reference)
        guard !found.isEmpty else { return nil }
        let source = ReferenceSource(clips: found.map { clip, outer in
            .init(notes: clip.midiNotes, start: clip.startTime, loop: Self.loop(of: clip).map { [$0.from, $0.to] } ?? [], passes: Self.passes(clip, in: outer))
        }, tempo: tempo)
        if let kept = referenceCache, kept.source == source { return kept.tuning }
        let tuning = ReferenceTuning(Self.played(found, tempo: tempo).map(\.note))
        referenceCache = (source, tuning)
        return tuning
    }

    /// The notes of the reference as they play along the timeline: one that loops comes back at each turn.
    var referenceNotes: [(clip: UUID, id: UUID, note: ReferenceTuning.Note)] { Self.played(tunedClips(.reference), tempo: tempo) }

    private static func played(_ found: [(clip: SoundObject, outer: [TimePass])], tempo: Double) -> [(clip: UUID, id: UUID, note: ReferenceTuning.Note)] {
        let beat = 60 / tempo
        var notes: [(clip: UUID, id: UUID, note: ReferenceTuning.Note)] = []
        for (clip, outer) in found {
            let passes = Self.passes(clip, in: outer)
            let looped = Self.loop(of: clip)
            for n in clip.midiNotes where !n.disabled {
                // What the engine plays of it (@see midiNode): masked before the left edge, cut to the pattern of a loop.
                let a = n.startBeat * beat, b = a + n.lengthBeats * beat
                guard looped != nil || a >= 0 else { continue }
                let from = looped.map { max(a, $0.from) } ?? a, to = looped.map { min(b, $0.to) } ?? b
                guard to > from else { continue }
                for p in passes {
                    let s = max(p.from, clip.startTime + from + p.shift), e = min(p.to, clip.startTime + to + p.shift)
                    if e > s { notes.append((clip.id, n.id, .init(start: s, end: e, height: Double(n.pitch) + n.curves.startBend))) }
                }
            }
        }
        return notes
    }

    var hasReference: Bool { !tunedClips(.reference).isEmpty }

    /// The clip takes its heights from the reference as things stand.
    func isFollowing(_ clip: SoundObject) -> Bool {
        clip.tuningRole == .follows && clip.isMIDI && clip.mpe && !isInsideConsolidated(clip.id) && referenceTuning != nil
    }

    /// What an object being edited out of its consolidated one holds has no role.
    func isInsideConsolidated(_ id: UUID) -> Bool {
        let closed = sessionContentRootIDs
        return !closed.isEmpty && (closed.contains(id) || ancestorChain(of: id).contains { closed.contains($0.id) })
    }

    private func lift(_ n: MidiNote, at t: Double, _ ref: ReferenceTuning) -> Double {
        let own = Double(n.pitch) + n.curves.startBend
        return n.tuningDetached ? 0 : ref.height(own, at: t) - own
    }

    /// Note by note, at each pass that differs from the one before.
    private func lifts(of clip: SoundObject, _ passes: [TimePass], _ ref: ReferenceTuning) -> [(pass: TimePass, lifts: [Double])] {
        let beat = 60 / tempo, from = Self.loop(of: clip)?.from
        var out: [(pass: TimePass, lifts: [Double])] = []
        for p in passes {
            let all = clip.midiNotes.map { n -> Double in
                let a = n.startBeat * beat
                return lift(n, at: clip.startTime + (from.map { max(a, $0) } ?? a) + p.shift, ref)
            }
            if out.last?.lifts != all { out.append((p, all)) }
        }
        return out
    }

    /// What the engine adds to the bends of the clips that follow: by clip, [where it begins, one lift per note] for each pass.
    /// `asked`: what it is about to play, where a content already frozen has no role left.
    func tuningForEngine(_ asked: [SoundObject]) -> [String: [[Double]]]? {
        var following: Set<UUID> = []
        func walk(_ list: [SoundObject]) {
            for o in list {
                if o.tuningRole == .follows { following.insert(o.id) }
                if case .group(let children, _) = o.kind { walk(children) }
            }
        }
        walk(asked)
        guard !following.isEmpty else { return nil }
        let found = tunedClips(.follows).filter { following.contains($0.clip.id) }
        guard !found.isEmpty, let ref = referenceTuning else { return nil }
        return Dictionary(uniqueKeysWithValues: found.map { clip, outer in
            (clip.id.uuidString, lifts(of: clip, Self.passes(clip, in: outer), ref).map { [$0.pass.from] + $0.lifts })
        })
    }

    /// The clip as the piano roll draws it: each note where it sounds the first time it plays.
    func heard(_ clip: SoundObject) -> SoundObject {
        guard clip.tuningRole == .follows, isFollowing(clip), let ref = referenceTuning,
              case .midiClip(var notes, let length) = clip.kind else { return clip }
        let frame = tempoFrame(of: clip.id), passes = Self.passes(clip, in: outerPasses(of: clip.id))
        for i in notes.indices {
            let t = frame.time(from: clip.startTime, plus: notes[i].startBeat)
            let p = passes.first { t + $0.shift >= $0.from - 1e-9 && t + $0.shift < $0.to } ?? passes.first
            notes[i].curves.lift = lift(notes[i], at: t + (p?.shift ?? 0), ref)
        }
        var out = clip
        out.kind = .midiClip(notes: notes, lengthBeats: length)
        return out
    }

    /// What the pitch grid draws in this clip when it follows the reference: its chords, and the instant of the timeline a beat of the
    /// clip plays at, the first time it does. A clip of the reference would only be shown its own notes: none.
    func referenceGrid(of clip: SoundObject) -> (tuning: ReferenceTuning, time: (Double) -> Double, changes: [Double])? {
        guard clip.mpe, clip.tuningRole != .reference, pitchGridMode == .reference, let ref = referenceTuning else { return nil }
        let frame = tempoFrame(of: clip.id), start = clip.startTime
        let passes = Array(Self.passes(clip, in: outerPasses(of: clip.id)).prefix(4))
        let time: (Double) -> Double = { b in
            let t = frame.time(from: start, plus: b)
            return t + (passes.first { t + $0.shift >= $0.from - 1e-9 && t + $0.shift < $0.to } ?? passes.first ?? .whole).shift
        }
        let last = frame.beats(from: start, to: start + clip.duration)
        let changes = passes.flatMap { p in ([p.from, p.to] + ref.times.map { $0 - ReferenceTuning.early }).map { frame.beats(from: start, to: $0 - p.shift) } }
        return (ref, time, [0] + Set(changes.filter { $0 > 1e-6 && $0 < last - 1e-6 }).sorted() + [last])
    }

    // MARK: The hand

    /// nil = free: the notes come back to their own heights. One undo.
    @discardableResult
    func setTuningRole(_ role: TuningRole?, clip id: UUID) -> Bool {
        guard let clip = find(id: id), clip.isMIDI, clip.mpe, clip.tuningRole != role, !isInsideConsolidated(id) else { return false }
        pushUndo()
        update(id: id) { $0.tuningRole = role }
        isDirty = true
        return true
    }

    /// A detached note keeps the height it has now, whatever the reference does; put back, it follows again. One undo.
    @discardableResult
    func setMidiNotesDetached(_ ids: Set<UUID>, _ detached: Bool) -> Int {
        var changes: [(clip: UUID, notes: [UUID: Double])] = []
        for (clip, _) in tunedClips(.follows) {
            let touched = heard(clip).midiNotes.filter { ids.contains($0.id) && $0.tuningDetached != detached }
            if !touched.isEmpty { changes.append((clip.id, Dictionary(uniqueKeysWithValues: touched.map { ($0.id, $0.curves.lift) }))) }
        }
        guard !changes.isEmpty else { return 0 }
        pushUndo()
        for (clip, lifts) in changes {
            updateMidiNotes(inObject: clip) { notes in
                for i in notes.indices {
                    guard let lift = lifts[notes[i].id] else { continue }
                    if detached { notes[i].curves.raise(by: lift) }
                    notes[i].tuningDetached = detached
                }
            }
        }
        isDirty = true
        return changes.reduce(0) { $0 + $1.notes.count }
    }

    /// Of these notes, those that follow and those that were detached.
    func midiNotesTuningState(_ ids: Set<UUID>) -> (following: Bool, detached: Bool) {
        let notes = tunedClips(.follows).flatMap(\.clip.midiNotes).filter { ids.contains($0.id) }
        return (notes.contains { !$0.tuningDetached }, notes.contains(where: \.tuningDetached))
    }

    /// What the hand took of the bends before a gesture: how they were heard.
    typealias HeardBends = [UUID: (lift: Float, start: Float, detached: Bool)]

    /// The bends of a clip as the piano roll holds it (@see `heard`), before a gesture on them.
    func heardBends(of clip: SoundObject) -> HeardBends {
        guard clip.tuningRole == .follows else { return [:] }
        return Dictionary(uniqueKeysWithValues: clip.midiNotes.map { ($0.id, (Float($0.curves.lift), Float($0.curves.startBend), $0.tuningDetached)) })
    }

    /// Lays bends as they are HEARD. A note whose start did not move goes on following: its correction stays out of its curve. Any
    /// other is detached there (M-MID-43). The rest of the clips take their curves as they come.
    func setHeardMidiNoteBends(_ curves: [UUID: [AutomationPoint]], from was: HeardBends, inObject id: UUID) {
        updateMidiNotes(inObject: id) { notes in
            for i in notes.indices {
                guard var pts = curves[notes[i].id] else { continue }
                if let w = was[notes[i].id] {
                    let start = AutomationCurveMath.value(at: 0, in: pts, default: w.start)
                    let detached = w.detached || abs(start - w.start) > 1e-4
                    if !detached { for k in pts.indices { pts[k].v -= w.lift } }
                    notes[i].tuningDetached = detached
                }
                notes[i].curves.bend = MidiNoteCurves.clean(pts, .bend)
            }
        }
    }

    // MARK: Tuning the reference (M-MID-45). The calculation is an extension's.

    /// What a panel under way has laid, and what was there before it.
    struct MidiTuning {
        typealias Pitch = [UUID: (pitch: Int, bend: [AutomationPoint])]
        var before: Pitch = [:]
        var laid: Pitch = [:]
        /// Its undo step, valid as long as nobody else touched the stack.
        var step: (pushes: Int, depth: Int, wasDirty: Bool)?
    }

    /// Moves notes of an MPE clip to these starting heights (semitones), the shape of their curves kept. One undo; with a `panel`, one
    /// for all it lays while it is open: validated, it stays; ended any other way, everything goes back.
    func tuneMidiNotes(_ heights: [UUID: Double], clip id: UUID, panel: UUID? = nil) {
        guard let clip = find(id: id), clip.isMIDI, clip.mpe else { return }
        midiTunings = midiTunings.filter { scriptPanels.panels[$0.key] != nil }
        var t = panel.flatMap { midiTunings[$0] } ?? MidiTuning()
        // A note somebody else moved meanwhile starts again from there.
        for n in clip.midiNotes where heights[n.id] != nil || t.laid[n.id] != nil {
            if let laid = t.laid[n.id], laid.pitch == n.pitch, laid.bend == n.curves.bend { continue }
            t.before[n.id] = (n.pitch, n.curves.bend)
        }
        var next: MidiTuning.Pitch = [:]
        for (note, was) in t.before {
            guard let to = heights[note] else { continue }
            var curves = MidiNoteCurves(bend: was.bend), pitch = was.pitch
            curves.raise(by: to - Double(pitch) - curves.startBend)
            _ = curves.settle(&pitch)
            next[note] = (pitch, curves.bend)
        }
        if !holdsStep(t) {
            let wasDirty = isDirty
            pushUndo()
            t.step = (Int(undoPushCount), undoStack.count, wasDirty)
        }
        lay(next.merging(t.before) { new, _ in new }, over: nil, inClip: id)
        t.laid = next
        guard let panel, scriptPanels.panels[panel]?.state == .open else { panel.map { midiTunings[$0] = nil }; return }
        midiTunings[panel] = t
        scriptPanels.whenEnded[panel] = { [weak self] state in
            // Validated, its program may still have the last values to lay.
            if state != .validated { self?.giveBackTuning(panel, clip: id) }
        }
    }

    /// Before the document leaves the screen: what no one has validated goes back while it can still be found.
    func endMidiTunings() {
        for panel in midiTunings.keys { scriptPanels.end(panel, as: .closed) }
    }

    private func holdsStep(_ t: MidiTuning) -> Bool {
        t.step.map { $0.pushes == Int(undoPushCount) && $0.depth == undoStack.count } ?? false
    }

    private func giveBackTuning(_ panel: UUID, clip id: UUID) {
        guard let t = midiTunings.removeValue(forKey: panel), let clip = find(id: id),
              clip.midiNotes.contains(where: { n in t.laid[n.id].map { $0.pitch == n.pitch && $0.bend == n.curves.bend } ?? false }) else { return }
        let mine = holdsStep(t)
        if !mine { pushUndo() }
        lay(t.before, over: t.laid, inClip: id)
        if mine, let step = t.step {
            dropUndoPoint()
            isDirty = step.wasDirty
        }
    }

    /// `over`: only the notes still as they are there.
    private func lay(_ pitches: MidiTuning.Pitch, over: MidiTuning.Pitch?, inClip id: UUID) {
        updateMidiNotes(inObject: id) { notes in
            for i in notes.indices {
                guard let to = pitches[notes[i].id] else { continue }
                if let over { guard let was = over[notes[i].id], was.pitch == notes[i].pitch, was.bend == notes[i].curves.bend else { continue } }
                notes[i].pitch = to.pitch
                notes[i].curves.bend = to.bend
            }
        }
    }

    // MARK: Freezing

    /// Writes the correction in the curves and frees the clip. One undo. Refused where one pattern would need several heights: in a
    /// group that loops over different chords.
    @discardableResult
    func freezeTuning(clip id: UUID) -> Bool {
        guard let clip = find(id: id), isFollowing(clip), let ref = referenceTuning else { return false }
        let outer = outerPasses(of: id)
        guard outer.count == 1 || lifts(of: clip, Self.passes(clip, in: outer), ref).count == 1 else {
            refuse(L("midi.tuning.freeze.loop"))
            return false
        }
        pushUndo()
        let frozen = frozenTuning(clip)
        update(id: id) { $0 = frozen }
        isDirty = true
        return true
    }

    /// `o` and all it holds with no role left, sounding as they do here: what leaves for a consolidated object or another project.
    /// A clip whose loop plays different chords is written out, turn after turn; in a GROUP that loops, the first turn is kept.
    func frozenTuning(_ o: SoundObject) -> SoundObject {
        let ref = isInsideConsolidated(o.id) ? nil : referenceTuning
        func freeze(_ o: SoundObject, _ outer: [TimePass]) -> SoundObject {
            var r = o
            if case .group(let children, let open) = o.kind {
                let inner = Self.passes(o, in: outer)
                r.kind = .group(children: children.map { freeze($0, inner) }, isExpanded: open)
            }
            guard o.isMIDI, o.tuningRole != nil else { return r }
            r = absorbingMidiSequence(o)
            r.tuningRole = nil
            // Reckoned at one tempo, then told again in the crotchets of its place.
            let frame = tempoFrame(of: o.id), constant = TempoFrame(map: TempoMap(bpm: tempo))
            r = steady(r, in: frame)
            if o.tuningRole == .follows, o.mpe, let ref {
                let passes = Self.passes(r, in: outer), all = lifts(of: r, passes, ref)
                if all.count > 1, outer.count == 1, let loop = Self.loop(of: r) {
                    writeOut(&r, loop, passes, ref)
                } else if let first = all.first?.lifts {
                    var notes = r.midiNotes
                    for i in notes.indices { notes[i].curves.raise(by: first[i]) }
                    r.midiNotes = notes
                }
            }
            r.midiNotes = r.midiNotes.map { var n = $0; n.tuningDetached = false; return n }
            return recounted(r, from: constant, to: frame)
        }
        return freeze(o, find(id: o.id) == nil ? [.whole] : outerPasses(of: o.id))
    }

    /// A looping clip as a plain one that plays the same: every turn's notes, at the heights of its place.
    private func writeOut(_ r: inout SoundObject, _ loop: (from: Double, to: Double), _ passes: [TimePass], _ ref: ReferenceTuning) {
        let beat = 60 / tempo, lo = loop.from / beat, hi = loop.to / beat, end = r.duration / beat
        var notes: [MidiNote] = [], lanes: [MidiExpressionKind: [MidiExpressionPoint]] = [:]
        for (k, p) in passes.enumerated() {
            let by = p.shift / beat
            for n in r.midiNotes where n.startBeat < hi - 1e-9 && n.startBeat + n.lengthBeats > lo + 1e-9 {
                let a = max(n.startBeat, lo), from = max(0, a + by), to = min(end, min(n.startBeat + n.lengthBeats, hi) + by)
                guard to - from > 1e-6 else { continue }
                var m = n
                if k > 0 { m.id = UUID() }
                m.curves.raise(by: lift(n, at: r.startTime + a * beat + p.shift, ref))
                m.curves.rebase(by: from - (n.startBeat + by))
                m.startBeat = from
                m.lengthBeats = to - from
                notes.append(m)
            }
            for l in MidiExpressions.shifted(MidiExpressions.played(r.midiExpressions, from: lo, to: hi), by: -by) { lanes[l.kind, default: []] += l.points }
        }
        r.kind = .midiClip(notes: notes, lengthBeats: max(0.01, end))
        r.midiSequence = nil
        r.midiExpressions = lanes.map { .init(kind: $0.key, points: $0.value) }.sorted { $0.kind < $1.kind }
        r.loopEnabled = false
        r.loopRangeStart = nil
        r.loopRangeEnd = nil
    }
}
