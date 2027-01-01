import Foundation

// MARK: - What follows the tempo (spec docs/spec/modele/tempo.md)
//
// A MIDI clip's notes are counted in crotchets from its start, everything else is in seconds. A tempo map (`TempoMap`) says
// where the crotchets fall; the FRAME of an object is the map it follows, laid on the timeline. Three operations, no more:
//   • `retimed`   the seconds follow the crotchets (grid in bars): a map that changes, an object laid elsewhere;
//   • `recounted` the crotchets follow the seconds (grid in seconds): nothing moves, every note keeps its instant;
//   • `steady`    the copy the engine reads: every clip counted at ONE tempo, the document's, for the same instants.

extension EditViewModel {

    // MARK: Frames

    /// The map of the project, from the timeline's zero.
    var projectFrame: TempoFrame { TempoFrame(map: tempoMap) }

    /// What the content of `group` follows, `above` being what the group itself follows.
    func frame(inside group: SoundObject, above: TempoFrame) -> TempoFrame { group.isGroup ? group.ownTempo ?? above : above }

    /// The map `id` follows: that of the nearest group above it that has one, failing that the project's.
    func tempoFrame(of id: UUID) -> TempoFrame {
        if let f = fragmentFrames[id], find(id: id) == nil { return f }
        return tempoCarrier(of: id)?.ownTempo ?? projectFrame
    }

    /// Says what `o` and what it holds are counted in while they are apart from the model.
    func noteFrames(of o: SoundObject, _ f: TempoFrame) {
        fragmentFrames[o.id] = f
        if case .group(let children, _) = o.kind { for c in children { noteFrames(of: c, frame(inside: o, above: f)) } }
    }

    /// The group whose own tempo `id` follows; nil: it follows the project.
    func tempoCarrier(of id: UUID) -> SoundObject? {
        let parents = parentIDMap()
        var cursor = parents[id]
        while let p = cursor, let g = find(id: p) {
            if g.ownTempo != nil { return g }
            cursor = parents[p]
        }
        return nil
    }

    /// What the content of the group `id` follows; nil: the project's.
    func tempoFrame(inside id: UUID?) -> TempoFrame {
        guard let id, let g = find(id: id) else { return projectFrame }
        return frame(inside: g, above: tempoFrame(of: id))
    }

    /// The display rows that show a group's own bars (I-TMP-09): those it opens, for its children or for its curves, which
    /// follow its tempo as they do. In display order, a group before those it holds.
    var ownGridRows: [(id: UUID, rows: ClosedRange<Int>, frame: TempoFrame)] {
        laneEntries.compactMap { e in
            guard let own = e.item.ownTempo, e.expandedSpan > 0 else { return nil }
            return (e.item.id, (e.displayLane + 1)...(e.displayLane + e.expandedSpan), own)
        }
    }

    /// What an object laid on this display row follows: the innermost open group there.
    func tempoFrame(atDisplayLane lane: Int) -> TempoFrame {
        tempoFrame(inside: pastePlacement(targetDL: lane, anchorDL: lane, snapshot: laneEntries).groupID)
    }

    /// The grid drawn on this display row: there, a group's curves have its bars too.
    func gridFrame(atDisplayLane lane: Int) -> TempoFrame {
        let curves = laneEntries.last { $0.item.automationOpen && $0.item.ownTempo != nil && lane > $0.displayLane && lane <= $0.displayLane + $0.expandedSpan }
        return curves?.item.ownTempo ?? tempoFrame(atDisplayLane: lane)
    }

    /// The crotchets of the clip `id`, laid at `start`, held between two instants counted in seconds from that start.
    func beats(of id: UUID, at start: Double, from a: Double = 0, to b: Double) -> Double {
        tempoFrame(of: id).beats(from: start + a, to: start + b)
    }

    // MARK: Changing the map

    /// The state a gesture on the tempo started from: each of its values is laid from there, so that a sound cut short by
    /// a faster tempo gets its length back when the tempo comes down again (M-TMP-21). Dies with the next undo point.
    struct TempoGesture {
        var map: TempoMap
        var items: [SoundObject]
        var markerLanes: [MarkerLane]
        var comments: [TimelineComment]
        var loopRegion: ClosedRange<Double>?
        var timeSelection: TimeSelection?
        /// The group whose own tempo is being set; nil: the project's.
        var group: UUID?
        /// `itemsWriteCount` after the gesture's last write: anything else that touched the objects ends it.
        var written: Int
    }

    /// Replaces the project's map as a user ACTION. Grid in bars, everything keeps its musical place (M-TMP-06, 07);
    /// grid in seconds, nothing moves and the notes are counted again (M-TMP-08). A change of time signature alone moves
    /// nothing (M-TMP-05). `continuing`: the next value of a gesture that already laid its undo point.
    func applyTempoMap(_ map: TempoMap, continuing: Bool = false) {
        guard map != tempoMap else { return }
        if !continuing { pushUndo() }
        guard map.points != tempoMap.points else { tempoMap = map; return }
        // The loop follows the tempo in bars: ⌘Z gives it back with the rest (M-AUD-05).
        if gridMode == .bpm { noteLoopInUndo() }
        let base: TempoGesture
        if continuing, let g = tempoGesture, g.group == nil, g.written == itemsWriteCount { base = g } else {
            base = TempoGesture(map: tempoMap, items: items, markerLanes: markerLanes, comments: comments,
                                loopRegion: loopRegion, timeSelection: timeSelection, written: 0)
        }
        let from = TempoFrame(map: base.map), to = TempoFrame(map: map)
        tempoMap = map
        if gridMode == .bpm {
            let place: (Double) -> Double = { to.time(at: from.beat(at: $0)) }
            let laid = retimed(base.items, place: place, picture: { $0 })
            batchItemsMutation { items = laid }
            markerLanes = base.markerLanes.map { lane in
                var l = lane
                l.markers = lane.markers.map { m in
                    var m = m
                    let start = place(m.time)
                    if m.duration > 0 { m.duration = place(m.time + m.duration) - start }
                    m.time = start
                    return m
                }
                return l
            }
            comments = Self.retimed(base.comments, place: place)
            if let r = base.loopRegion { loopRegion = place(r.lowerBound)...place(r.upperBound) }
            if let ts = base.timeSelection {
                let ruler = timeSelectionFromRuler
                let s = TimeSelection(timeRange: place(ts.timeRange.lowerBound)...place(ts.timeRange.upperBound), lanes: ts.lanes)
                if ruler { setTimeSelectionFromRuler(s) } else { timeSelection = s }
            }
            for obj in items { syncPosition(obj) }
        } else {
            let counted = base.items.map { recounted($0, from: from, to: to) }
            batchItemsMutation { items = counted }
        }
        tempoGesture = base
        tempoGesture?.written = itemsWriteCount
    }

    /// The map of the project follows time opened or closed from the ruler (M-TMP-12): the objects have moved by the same
    /// seconds, nothing is laid again. True if the map changed.
    @discardableResult
    func followTime(_ change: (TempoMap) -> TempoMap) -> Bool {
        let map = change(tempoMap)
        guard map != tempoMap else { return false }
        tempoMap = map
        return true
    }

    // MARK: The seconds follow the crotchets

    static func retimed(_ list: [TimelineComment], place: (Double) -> Double) -> [TimelineComment] {
        list.map { c in
            var c = c
            let start = place(c.startTime)
            c.duration = max(0.01, place(c.startTime + c.duration) - start)
            c.startTime = start
            return c
        }
    }

    /// Objects of one container laid again, `place` saying where each instant goes. A sound that would then run over the
    /// next object of its row is cut short there (M-TMP-21); an overlap that was already there is never made longer.
    func retimed(_ list: [SoundObject], place: (Double) -> Double, picture: (Double) -> Double) -> [SoundObject] {
        var out = list.map { retimed($0, place: place, picture: picture) }
        let rows = Dictionary(grouping: list.indices.filter { !list[$0].isInfiniteBus }) { list[$0].lane }
        for row in rows.values where row.count > 1 {
            let sorted = row.sorted { list[$0].startTime < list[$1].startTime }
            for (i, next) in zip(sorted, sorted.dropFirst()) where list[i].isClip && !list[i].isPicture && list[next].startTime > list[i].startTime {
                let shared = max(0, list[i].startTime + list[i].duration - list[next].startTime)
                let room = out[next].startTime + shared - out[i].startTime
                if out[i].duration > room + 1e-6 { applyDuration(to: &out[i], duration: room) }
            }
        }
        return out
    }

    /// One object laid again. Its start goes where its instant goes; a MIDI clip, an aux and a group take their length,
    /// their curves, their marks and their loop along; a sound keeps its length, a picture follows `picture`.
    func retimed(_ o: SoundObject, place: (Double) -> Double, picture: (Double) -> Double) -> SoundObject {
        var r = o
        let s = o.startTime, end = s + o.duration
        guard !o.isPicture else { r.startTime = picture(s); return r }
        let start = place(s)
        r.startTime = start
        // A group with a tempo of its own moves in one piece (M-TMP-09).
        if o.isGroup, o.ownTempo != nil { r.shiftContent(by: start - s); return r }
        var newEnd = place(end)
        switch o.kind {
        case .clip: return r
        case .midiClip, .aux: break
        case .group(let children, let open):
            let laid = retimed(children, place: place, picture: picture)
            r.kind = .group(children: laid, isExpanded: open)
            r.comments = Self.retimed(o.comments, place: place)
            // A window that fitted its content goes on fitting it: a sound in it kept its length.
            if let was = children.map({ $0.startTime + $0.duration }).max(), abs(end - was) <= 0.001,
               let now = laid.map({ $0.startTime + $0.duration }).max() { newEnd = now }
        }
        r.duration = max(0.01, newEnd - start)
        if let a = o.loopRangeStart { r.loopRangeStart = place(s + a) - start }
        if let b = o.loopRangeEnd { r.loopRangeEnd = place(s + b) - start }
        // Curves count from the timeline's zero for an infinite bus, from the object otherwise.
        let origin = o.automationOrigin, newOrigin = o.isInfiniteBus ? 0 : start
        for l in r.automation.indices {
            for p in r.automation[l].points.indices { r.automation[l].points[p].t = place(origin + r.automation[l].points[p].t) - newOrigin }
        }
        for m in r.markers.indices {
            let from = place(s + o.markers[m].time)
            r.markers[m].time = from - start
            if o.markers[m].duration > 0 { r.markers[m].duration = place(s + o.markers[m].endTime) - from }
        }
        return r
    }

    // MARK: The crotchets follow the seconds

    /// `o` and what it holds, read in `to` after having been counted in `from`: every note keeps its instant. `moved`: `o`
    /// already stands that much later than where it was counted. A loop take leaves its shared capture, which the others
    /// go on reading (@see absorbingMidiSequence).
    func recounted(_ o: SoundObject, from: TempoFrame, to: TempoFrame, moved: Double = 0) -> SoundObject {
        guard !Self.sameTempo(from, to), from != to || moved != 0 else { return o }
        switch o.kind {
        case .midiClip:
            var r = absorbingMidiSequence(o)
            let was = o.startTime - moved, now = o.startTime
            r.mapMidiBeats { to.beats(from: now, to: now + from.time(from: was, plus: $0) - was) }
            return r
        case .group(let children, let open):
            guard o.ownTempo == nil else { return o }        // its map went with it
            var r = o
            r.kind = .group(children: children.map { recounted($0, from: from, to: to, moved: moved) }, isExpanded: open)
            return r
        case .clip, .aux: return o
        }
    }

    /// Both hold one and the same tempo everywhere: a second is worth as many crotchets in either, wherever it is.
    static func sameTempo(_ a: TempoFrame, _ b: TempoFrame) -> Bool {
        guard let x = a.map.constantBPM, let y = b.map.constantBPM else { return false }
        return x == y
    }

    // MARK: Laid elsewhere (M-TMP-10)

    /// Where an object was counted: read by `settleTempo` once it is laid.
    struct TempoPlace { var frame: TempoFrame; var start: Double }

    /// To be called BEFORE objects move or change container.
    func rememberPlaces<S: Sequence>(_ ids: S) where S.Element == UUID {
        for id in ids { if let o = find(id: id) { tempoPlaces[id] = TempoPlace(frame: tempoFrame(of: id), start: o.startTime) } }
    }

    /// The same for a copy just made: `source` is the object, or the fragment of a zone, it was made from.
    func rememberCopy(_ id: UUID, of source: SoundObject) {
        tempoPlaces[id] = TempoPlace(frame: tempoFrame(of: source.id), start: source.startTime)
    }

    /// To be called once they are laid, before their overlaps are settled. Grid in bars: they keep their musical length
    /// where they are now, sounds excepted. Grid in seconds: their notes keep their instants. `musical`: in bars whatever
    /// the grid (a MIDI file is written in crotchets).
    func settleTempo<S: Sequence>(_ ids: S, musical: Bool? = nil) where S.Element == UUID {
        for id in ids {
            guard let was = tempoPlaces.removeValue(forKey: id), !tempoMapFollows.contains(tempoCarrier(of: id)?.id), let o = find(id: id), !o.isInfiniteBus else { continue }
            let now = tempoFrame(of: id)
            guard !Self.sameTempo(was.frame, now), was.frame != now || abs(was.start - o.startTime) > 1e-9 else { continue }
            let settled: SoundObject
            if musical ?? (gridMode == .bpm) {
                let moved = o.startTime - was.start
                let gap = now.beat(at: o.startTime) - was.frame.beat(at: was.start)
                settled = retimed(o, place: { now.time(at: was.frame.beat(at: $0 - moved) + gap) }, picture: { $0 })
            } else {
                settled = recounted(o, from: was.frame, to: now, moved: o.startTime - was.start)
            }
            guard settled != o else { continue }
            update(id: id) { $0 = settled }
            syncPosition(settled)
        }
    }

    /// The content of `o` carried by `delta` while its window stays: a looping group laid on another of its turns. The pattern
    /// has to sound as it did (M-TMP-11), whatever the grid.
    func shiftPattern(of o: inout SoundObject, by delta: Double) {
        guard delta != 0 else { return }
        o.shiftContent(by: delta)
        guard case .group(let children, let open) = o.kind, o.ownTempo == nil else { return }
        let f = tempoFrame(of: o.id)
        o.kind = .group(children: children.map { recounted($0, from: f, to: f, moved: delta) }, isExpanded: open)
    }

    // MARK: One tempo, for the engine

    /// Counted at the document's one tempo, every note and every point at the instant the map gives it (M-TMP-11, S-TMP-01).
    /// The turns of a loop are written out when they do not all last the same time. `inverse`: back to the clip's own crotchets.
    func steady(_ o: SoundObject, in f: TempoFrame) -> SoundObject {
        switch o.kind {
        case .clip, .aux: return o
        case .group(let children, let open):
            var r = o
            let inside = frame(inside: o, above: f)
            r.kind = .group(children: children.map { steady($0, in: inside) }, isExpanded: open)
            return r            // its own tempo stays: its plugins read it
        case .midiClip:
            if let bpm = f.map.constantBPM {
                guard bpm != tempo else { return o }
                var r = o
                r.midiSequence = nil
                r.scaleMidiBeats(by: tempo / bpm)
                return r
            }
            var r = unrolled(o, in: f)
            let s = o.startTime, perSecond = tempo / 60
            r.mapMidiBeats { (f.time(from: s, plus: $0) - s) * perSecond }
            r.midiSequence = nil
            return r
        }
    }

    func steady(_ list: [SoundObject]) -> [SoundObject] { list.map { steady($0, in: projectFrame) } }

    /// A clip counted at the document's tempo from its start, read in the frame of its place: what comes from a keyboard, a file.
    func counted(_ o: SoundObject, in f: TempoFrame) -> SoundObject {
        recounted(o, from: TempoFrame(map: TempoMap(bpm: tempo)), to: f)
    }

    /// A looping clip as a plain one, turn after turn, each lasting the crotchets of the pattern. The engine's own rule: the
    /// left edge plays IN, an IN before the edge starts in the middle of a turn (@see TimePass.through).
    private func unrolled(_ o: SoundObject, in f: TempoFrame) -> SoundObject {
        guard let loop = o.loopMarkerLocalRange else { return o }
        let s = o.startTime
        let lo = f.beats(from: s, to: s + loop.start), hi = f.beats(from: s, to: s + loop.end), end = f.beats(from: s, to: s + o.duration)
        let turn = hi - lo
        guard turn > 1e-4 else { return o }
        var notes: [MidiNote] = [], lanes: [MidiExpressionKind: [MidiExpressionPoint]] = [:]
        let played = MidiExpressions.played(o.midiExpressions, from: lo, to: hi)
        let first = min(0, lo)
        var k = (-first / turn + 1e-9).rounded(.down), count = 0
        while first + k * turn < end - 1e-9, count < TimePass.most {
            let by = first + k * turn - lo
            for n in o.midiNotes where n.startBeat < hi - 1e-9 && n.startBeat + n.lengthBeats > lo + 1e-9 {
                let from = max(0, max(n.startBeat, lo) + by), to = min(end, min(n.startBeat + n.lengthBeats, hi) + by)
                guard to - from > 1e-6 else { continue }
                var m = n
                m.curves.rebase(by: from - (n.startBeat + by))
                m.startBeat = from
                m.lengthBeats = to - from
                notes.append(m)
            }
            for l in MidiExpressions.shifted(played, by: -by) { lanes[l.kind, default: []] += l.points }
            k += 1; count += 1
        }
        var r = o
        r.kind = .midiClip(notes: notes, lengthBeats: max(0.01, end))
        r.midiSequence = nil
        r.midiExpressions = lanes.map { .init(kind: $0.key, points: $0.value) }.sorted { $0.kind < $1.kind }
        r.loopEnabled = false; r.loopRangeStart = nil; r.loopRangeEnd = nil
        return r
    }
}
