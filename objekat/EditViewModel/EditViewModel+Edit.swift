import AppKit
import Foundation

extension EditViewModel {

    // MARK: - CRUD

    func add(_ object: SoundObject) {
        items.append(object)
        syncAdd(object)
        isDirty = true
    }

    func remove(id: UUID) {
        guard let obj = find(id: id) else { return }
        removeFromEngine(obj)   // recursive: clip = track, group = descendants + folder
        // A child of a group (at any depth): removed through its DIRECT parent.
        if let parent = parentGroup(for: id) {
            update(id: parent.id) { p in
                guard case .group(let children, let isExpanded) = p.kind else { return }
                p.kind = .group(children: children.filter { $0.id != id }, isExpanded: isExpanded)
            }
        } else {
            removeFromItems(id: id)
        }
        selectedIDs.remove(id)
        // A group's comments need no pruning: they live in the group (`SoundObject.comments`) and
        // go with it — only a selection naming one of them has to be let go.
        pruneAnnotationSelection()
        pruneExtensionOverlays()
        isDirty = true
    }

    /// Deleting one of a crossfaded pair frees the survivor's edge: the fade it wears is the
    /// zone's, not its own, and the zone is over (@see withCrossfadeRefit — `refitCrossfade`
    /// answers for a pair one of whose members has gone). The other object is left exactly where
    /// it is, as a delete has always left it — only the fade the crossfade had lent it goes.
    func removeSelected() {
        withCrossfadeRefit(around: effectiveSelectedIDs) { removeSelectedObjects() }
    }

    private func removeSelectedObjects() {
        var childrenByGroup: [UUID: [UUID]] = [:]
        var topLevel: [UUID] = []
        // The stage and the content root of an open consolidated object stay (E7).
        var doomed = effectiveSelectedIDs.filter { !isSessionScaffold($0) }
        if doomed.count != effectiveSelectedIDs.count { refuse(Self.sessionRefusalText(.delete)) }
        // A zone being recorded, or a group holding one, stays: its take would have nowhere to land.
        let kept = doomed.filter { holdsRecordingZone($0) }
        if !kept.isEmpty {
            doomed.subtract(kept)
            refuseDeletingRecordingZone()
        }
        for id in doomed {
            if let group = parentGroup(for: id) {
                childrenByGroup[group.id, default: []].append(id)
            } else {
                topLevel.append(id)
            }
        }
        for (groupID, childIDs) in childrenByGroup {
            for childID in childIDs {
                if let obj = find(id: childID) { removeFromEngine(obj) }
            }
            update(id: groupID) { obj in
                if case .group(let children, let isExpanded) = obj.kind {
                    obj.kind = .group(children: children.filter { !childIDs.contains($0.id) },
                                      isExpanded: isExpanded)
                }
            }
        }
        for id in topLevel {
            if let obj = find(id: id) { removeFromEngine(obj) }
            removeFromItems(id: id)
        }
        selectedIDs = []
        pruneAnnotationSelection()   // @see remove(id:)
        pruneExtensionOverlays()
        isDirty = true
    }

    /// Detaches the object from the engine. Folder model: a clip = its track (removeSoundObject),
    /// a group = its descendants (recursive, bottom-up) then its FolderTrack. Independent of
    /// nesting (no more nested/top-level distinction).
    func removeFromEngine(_ obj: SoundObject) {
        if obj.araSource != nil { araForget(obj.id) }
        switch obj.kind {
        case .clip, .midiClip:
            engine?.removeSoundObject(withID: obj.id.uuidString)
        case .aux:
            sendPrunePending = true     // the sends that named it are swept by the next bridge sync (§1.7)
            engine?.removeAux(obj.id.uuidString)
        case .group(let children, _):
            for child in children { removeFromEngine(child) }
            engine?.removeGroupFolder(obj.id.uuidString)
        }
    }

    // MARK: - Position / Geometry

    /// Recursively shifts the startTime of a list of objects (sub-groups included) — and the
    /// comments each sub-group carries, which are absolute like a child's and ride with it.
    ///
    /// What it does NOT touch is the comments of the group that OWNS the list: a caller shifting
    /// the children of a group G holds G apart, so G's own comments are shifted by
    /// `SoundObject.shiftContent(by:)` (the carried group) — or by hand when G stays still while
    /// its content slides (ripple, insert time). @see SoundObject.shiftingStartTimes
    static func shiftStartTimes(_ items: inout [SoundObject], by delta: Double) {
        SoundObject.shiftingStartTimes(&items, by: delta)
    }

    /// - `snap`: true = the start is put on the timeline's snap (the API's `object.move`, ONE
    ///   object). A move of SEVERAL objects passes false: the gesture already snapped ONE common
    ///   travel off the grabbed object, and snapping each start again on its own pulled every
    ///   object to its nearest grid line — the gaps between them changed (5 October 2026).
    func updateStartTime(id: UUID, newStart: Double, snap: Bool = true) {
        // The stage of an open consolidated object does not move in time (E7).
        if refusedBySession(.moveInTime, ids: [id]) { return }
        // The floor at 0, at any depth (@see ZeroFloor): the object stops at 0 — unless it already
        // starts before it, in which case it is free while it stays there (a group's window is a
        // frame and its children keep an absolute start; the engine bridge translates such a head
        // into a source offset, OBJEngineCore `_headCutMap`, [[project-negative-start-convention]]).
        // A group's children follow it wherever that takes them.
        let raw = snap ? snapTime(newStart) : newStart
        guard let obj = find(id: id) else { return }
        let snapped = ZeroFloor.clampedStart(from: obj.startTime, to: raw)
        let delta = snapped - obj.startTime
        update(id: id) { item in
            item.startTime = snapped
            // The children AND the group's own comments follow it (absolute times, like a child's).
            if delta != 0 { item.shiftContent(by: delta) }
        }
        if let updated = find(id: id) { syncPosition(updated) }
    }

    func updateLane(id: UUID, lane: Int) {
        update(id: id) { $0.lane = max(0, lane) }
    }

    /// What `updateDuration` does to ONE object's value — and nothing else: no lookup, no engine, no
    /// write to `items`. It is the part a crossfade drag replays on its own copies of the objects
    /// (@see CrossfadeShadow), so that the copy and the model can never be two arithmetics.
    func applyDuration(to obj: inout SoundObject, duration: Double) {
        let D = max(0.01, duration)
        var fi = obj.fadeIn
        // A CROP DOES NOT CHANGE THE SIZE OF A FADE. This is the hand on the edge handle, and
        // there the fade is a property of the EDGE, not of the matter behind it: the window
        // moves and the fade-out keeps its LENGTH against the new end, exactly as the fade-in
        // keeps its own against the start. Shortening it here (`fadeOutAnchoredAtStart`) made
        // the two edges disagree under the same gesture, which is what was read on screen.
        // Removing matter is the OTHER gesture (@see carveTimeRange, `cut(keeping:)`), and
        // there the anchored helpers still hold. The two clamps below stay the last word: an
        // object shorter than its fades is a physical limit, not a rule of its own.
        var fo = obj.fadeOut
        if D < fi { fi = D; fo = 0 }
        else if D < fi + fo { fo = D - fi }
        // The RIGHT edge moves: played forwards the source range does not move, but in reverse
        // it is that edge which commands it (@see WaveformShaping.retrimmedSourceOffset).
        if case .clip(let fp, let so, let fd, let sr, let rev) = obj.kind, rev {
            obj.kind = .clip(filePath: fp,
                             sourceOffset: WaveformShaping.retrimmedSourceOffset(
                                so, oldStart: obj.startTime, oldDuration: obj.duration,
                                newStart: obj.startTime, newDuration: D,
                                speedRatio: sr, warp: obj.speedCurveWarp, isReversed: rev),
                             fileDuration: fd, speedRatio: sr, isReversed: rev)
        }
        obj.duration = D
        obj.fadeIn   = fi
        obj.fadeOut  = fo
        // A take of a recording through a loop looks at its sequence through a window: the end moved, so
        // what it shows resolves again (@see `resolveMidiSequenceWindow`).
        resolveMidiSequenceWindow(of: &obj, startShiftBeats: 0)
    }

    /// The window of a MIDI take on its shared sequence, resolved again after an edge moved: the clip's notes
    /// become the sequence's notes that begin in the new window, so pulling an edge out reveals what the capture
    /// holds there and pushing it back hides it. Reads the object AFTER `startTime` / `duration` have changed;
    /// `startShiftBeats` is how far the START edge moved (positive = in). A clip that is not a take, or whose
    /// notes were edited since (or whose sequence is gone), is DETACHED here and left to the classic rules —
    /// returns false then so that the caller does the classic work; true when the window did the work.
    @discardableResult
    func resolveMidiSequenceWindow(of obj: inout SoundObject, startShiftBeats: Double) -> Bool {
        guard obj.midiSequence != nil else { return false }
        // A LOOPING take: its window is a porthole onto a pattern, not a stretch of the capture. It becomes
        // a classic clip holding all of it, or the window closing would take the pattern away.
        if obj.loopMarkerLocalRange != nil { obj = absorbingMidiSequence(obj) }
        guard case .midiClip(let notes, _) = obj.kind,
              let ref = obj.midiSequence,
              let hit = MidiSequenceWindow.resolved(ref: ref, current: notes, sequence: midiSequences[ref.id],
                                                    shiftedByBeats: startShiftBeats,
                                                    lengthBeats: beatsFromSeconds(obj.duration), clipID: obj.id)
        else {
            obj.midiSequence = nil      // an edited clip, or a sequence that is gone: a classic clip from here on
            return false
        }
        // The clip's length follows its window, the creation rule (@see `midiLoopTakes`): a stretch to the right
        // used to leave the old length behind. Nothing on the engine side reads it (`syncMidiNotes` pushes notes).
        obj.kind = .midiClip(notes: hit.notes, lengthBeats: max(1.0, beatsFromSeconds(obj.duration)))
        obj.midiSequence = hit.ref
        obj.midiExpressions = MidiExpressions.window(midiSequences[ref.id]?.expressions ?? [],
                                                     offsetBeats: hit.ref.offsetBeats, lengthBeats: beatsFromSeconds(obj.duration))
        return true
    }

    /// What a MIDI take would show if the trim / resize gesture under way ended now: the notes of its window on the
    /// sequence, resolved for the start moved by `startShiftSeconds` (positive = in) and the new `duration`. A READ —
    /// the model, the undo and the engine are untouched — so the block can draw the matter an edge reveals while
    /// the hand is still dragging it, instead of the old notes until the release. The notes come rebased on the new
    /// start (the caller draws them with no offset). nil when the clip is not a live take (a classic clip keeps
    /// the notes it has; a reference whose notes were edited since is dead, @see `SoundObject.liveMidiSequence`).
    func previewMidiWindowNotes(of obj: SoundObject, startShiftSeconds: Double, duration: Double) -> [MidiNote]? {
        guard obj.loopMarkerLocalRange == nil,     // a looping take is a pattern, its window resolves nothing
              let ref = obj.liveMidiSequence, case .midiClip(let notes, _) = obj.kind,
              let hit = MidiSequenceWindow.resolved(ref: ref, current: notes, sequence: midiSequences[ref.id],
                                                    shiftedByBeats: beatsFromSeconds(startShiftSeconds),
                                                    lengthBeats: beatsFromSeconds(max(0.01, duration)),
                                                    clipID: obj.id)
        else { return nil }
        return hit.notes
    }

    func updateDuration(id: UUID, duration: Double) {
        update(id: id) { obj in applyDuration(to: &obj, duration: duration) }
        if let obj = find(id: id) {
            syncPosition(obj)
            if obj.isClip || obj.isMIDI {   // the same ObjWindowFade chain on the engine side
                engine?.updateFade(in: obj.fadeIn, fadeOut: obj.fadeOut, forID: id.uuidString)
            }
            // The engine's MidiList follows the window: a take's resolved again, and a note lying exactly
            // on the old end is pushed only now (@see syncMidiNotes).
            if obj.isMIDI { syncMidiNotes(obj) }
        }
        isDirty = true
    }

    /// What `updateTrim` does to ONE object's value (@see `applyDuration`).
    func applyTrim(to obj: inout SoundObject, newStart: Double, newDuration: Double) {
        let delta = newStart - obj.startTime
        let oldStart = obj.startTime
        let oldDuration = obj.duration
        let D = max(0.01, newDuration)
        let warpBefore = obj.speedCurveWarp   // read BEFORE the curve is rebased on the new edge
        // A LOOPING clip: the pattern is anchored (in the file and on the timeline), the edge only
        // moves the window over it. Read BEFORE the start changes — it needs the old frame
        // (@see loopAnchoredRetrim, LoopRetrim).
        let loopWindow = loopAnchoredRetrim(obj, newStart: newStart)
        // A LOOPING group: the same rule, in its own terms — its window is a porthole onto a pattern, so
        // moving the left edge CROPS INTO the loop (cycles go, or come) instead of sliding the pattern
        // along. The content and the bounds are laid on the repeat that starts at or before the new
        // edge (@see portholeRebased, LoopRetrim.porthole). Read BEFORE the start changes.
        let porthole: (shift: Double, loopStart: Double, loopEnd: Double)? =
            (isLoopedGroupPorthole(obj) && abs(delta) > 1e-12)
                ? portholeRebased(obj, at: newStart, extending: true) : nil
        // The mirror of `updateDuration`: a trim does not change the size of a fade. The
        // fade-in keeps its LENGTH and follows the start edge it is anchored to. Shortening it
        // here (`fadeInAnchoredAtEnd`) belonged to the other gesture — matter REMOVED off the
        // head (@see carveTimeRange) — and it came back through this door, which drives the
        // mouse trim, the API's `object.trim` and the crossfade's edge travel alike.
        var fi = obj.fadeIn
        var fo = obj.fadeOut
        if D < fo { fo = D; fi = 0 }
        else if D < fi + fo { fi = D - fo }
        obj.startTime = newStart
        obj.duration  = D
        obj.fadeIn    = fi
        obj.fadeOut   = fo
        // The edge moves, the CONTENT does not — so the ORIGIN of the automation points'
        // frame of reference moves under them. The same rebasing as the MIDI notes just below, and
        // the same non-destructiveness: a point left behind the new edge keeps a NEGATIVE time
        // and comes back if the edge is reopened (@see AutomationLane.shifted). Without this, a
        // curve followed the edge instead of staying in front of the matter it modulates.
        obj.automation = obj.automation.shiftedInTime(by: -delta)
        obj.markers    = obj.markers.shiftedInTime(by: -delta)
        // A trim leaves the group's comments where they are — an absolute time does not follow an
        // edge — EXCEPT here: the looped group's content is laid again on the repeat under way at
        // the new edge, and its notes sit on that content like the children do.
        if let porthole, case .group = obj.kind {
            if porthole.shift != 0 { obj.shiftContent(by: porthole.shift) }
            obj.loopRangeStart = porthole.loopStart
            obj.loopRangeEnd   = porthole.loopEnd
        }
        if let loopWindow {
            // The offset AND the IN/OUT bounds move together (the bounds are local to the edge, which
            // has just moved): what is heard at an instant that stays in the window is unchanged.
            adopt(loopWindow, in: &obj)
        } else if case .clip(let fp, let so, let fd, let sr, let rev) = obj.kind {
            // The left edge moves by `delta` on the timeline → the source advances by delta×speed.
            // In reverse it is the right edge that commands the source range: trimming the entry
            // does not touch the offset (@see WaveformShaping.retrimmedSourceOffset).
            obj.kind = .clip(filePath: fp,
                             sourceOffset: WaveformShaping.retrimmedSourceOffset(
                                so, oldStart: oldStart, oldDuration: oldDuration,
                                newStart: newStart, newDuration: D,
                                speedRatio: sr, warp: warpBefore, isReversed: rev),
                             fileDuration: fd, speedRatio: sr, isReversed: rev)
        }
        if obj.isMIDI {
            // The same gesture as for an audio clip, in beats: the edge moves, the CONTENT does
            // not. The notes keep their absolute place, so their position relative to the start
            // of the clip recedes by `delta`. Without this they followed the edge — the trim
            // shifted the clip instead of revealing / hiding its inside.
            //
            // Notes left behind the new edge are KEPT (a negative startBeat), exactly like the
            // matter outside the bounds of an audio clip: the clip masks them, pulling the edge
            // back to the left gives them again. A non-destructive trim.
            // A take of a recording through a loop resolves its window on the shared sequence instead
            // (the notes it reveals are the capture's, not a rebasing of what the clip holds).
            // A LOOPING clip keeps its pattern anchored, its bounds following the edge (@see midiPiece).
            if !resolveMidiSequenceWindow(of: &obj, startShiftBeats: beatsFromSeconds(delta)) {
                adopt(midiPiece(of: obj, from: delta, freshIDs: false), in: &obj)
            }
        }
    }

    func updateTrim(id: UUID, newStart: Double, newDuration: Double) {
        update(id: id) { obj in applyTrim(to: &obj, newStart: newStart, newDuration: newDuration) }
        if let obj = find(id: id) {
            syncPosition(obj)
            if obj.isClip || obj.isMIDI {   // the same ObjWindowFade chain on the engine side
                engine?.updateFade(in: obj.fadeIn, fadeOut: obj.fadeOut, forID: id.uuidString)
            }
            // The notes have been rebased on the new edge: the engine's MidiList follows.
            if obj.isMIDI { syncMidiNotes(obj) }
        }
        isDirty = true
    }

    // MARK: - Internal helper

    func removeFromItems(id: UUID) {
        items.removeAll { $0.id == id }
    }
}
