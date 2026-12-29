import SwiftUI
import AppKit

extension TimelineView {

    func handleCanvasTap(at point: CGPoint) {
        // A hand back in the timeline takes the keyboard back from the signal view: ⌫ ⌘C ⌘V ⌘D
        // stop aiming at plugin cards and aim at objects again. It is the OTHER half of the claim
        // made in `setPluginSelection`, and it lives at the door of the gesture rather than in the
        // dozen branches below — a single one of them forgetting it would leave ⌫ deleting a
        // plugin while the hand was pointing at a clip.
        viewModel.clearPluginSelection()
        KeyboardClaim.shared.revoke()

        // ... and it leaves any inline rename open elsewhere. Clicking away is how one normally
        // leaves a field, and the ONE rename nothing else closes is a marker ROW's name: the
        // annotation selection carries the others out with it (@see EditViewModel.selectedAnnotation),
        // but a row is not an annotation and its field stayed open under every later click. Here
        // rather than in the dozen branches below, and BEFORE them: the marker band's own double
        // click sets it again a few lines down. Leaving is not cancelling — what was typed is
        // committed on the way out (@see MarkerRenameField).
        viewModel.renamingID = nil
        viewModel.renamingInput = nil

        // ... and it lets go of a SELECTED marker row, which is the same reasoning: any left click
        // that is not on a row's label deselects it, and the click on a label takes it back a few
        // lines down (@see handleMarkerBandTap). Held here, at the door, for the same reason as the
        // rename above — one branch forgetting it would leave a row lit under a click elsewhere.
        viewModel.selectedMarkerLaneID = nil

        // "Choose object" armed (a plugin editor's Sidechain strip): a click on an object sets the
        // key, a click anywhere else leaves the mode. It takes priority over every other reading.
        if viewModel.routePick != nil {
            if !rulerBandContains(point), let id = stemPaintHitTest(at: point) {
                viewModel.commitRoutePick(objectID: id)
            } else {
                viewModel.endRoutePick()
            }
            return
        }

        // The time ruler: it moves the cursor and changes nothing else. It takes priority over
        // everything — whatever the active tool, the ruler does not edit the content.
        if rulerBandContains(point) {
            moveCursorFromRuler(atX: point.x)
            return
        }

        // The marker band, under the ruler. It has its own gestures and none of the canvas's: no
        // caret, no time selection, no tool. Even the Cut tool leaves it alone — a marker names an
        // instant, and there is nothing there to cut.
        if markerBandContains(point) {
            handleMarkerBandTap(at: point)
            return
        }

        // With 's' held: a click on an object's BODY (the lower half of its block) no longer selects,
        // it composes what is heard — the object aimed at (a clip, a group, an aux, a child of an
        // open group, an infinite bus) goes into or out of the solo. The selection does not move,
        // and s + ⏎ then freezes the result. It takes priority over any other reading of a click in
        // the lanes.
        // The UPPER half of a block, and a lane with nothing on it, are TIME, as everywhere else on
        // the canvas: the click only lays the cursor and the caret's line there (the caret being
        // what the arrows and ⌘V start from, and what the eye follows) — no solo, no selection, no
        // range (⇧ and ⌘ are not read: they would build a selection). An open piano roll or
        // automation band keeps answering by itself, as it does out of this mode.
        if viewModel.soloKeyHeld {
            if openPianoRollBandContains(point) || openAutomationBandContains(point) { return }
            if let hit = soloHitTest(at: point), hit.inBody {
                viewModel.toggleHeldSolo(objectID: hit.id)
            } else if point.y > rulerHeight {
                let lane = max(0, Int((point.y - rulerHeight) / laneStep))
                let time = viewModel.snapTime(max(0, point.x / pixelsPerSecond))
                viewModel.handleTimeSelectionClick(lane: lane, time: time, shift: false, cmd: false,
                                                   allowsRange: false,
                                                   onMoveCursor: { onMoveCursor($0) })
                onMoveCursor(time)
            }
            return
        }

        // The 'assign stem' tool: the click assigns the object aimed at to the target stem
        // (with priority over any other canvas interaction). We climb up to the top-level
        // ancestor because a child has no stem of its own (it follows its group).
        if viewModel.activeTool == .toolStemAssign,
           let n = viewModel.stemAssignIndex, n >= 1, n <= viewModel.stems.count {
            if let hitID = stemPaintHitTest(at: point) {
                var targetID = hitID
                while let parent = viewModel.parentGroup(for: targetID) { targetID = parent.id }
                let stemID = viewModel.stems[n - 1].id
                viewModel.edit { viewModel.assignStem(objectID: targetID, stemID: stemID) }
            }
            return
        }

        let now = Date()
        let isDoubleTap = now.timeIntervalSince(lastTapInfo.time) < 0.35
            && hypot(point.x - lastTapInfo.location.x, point.y - lastTapInfo.location.y) < 20
        lastTapInfo = (now, point)

        // The [ o ] of a recording zone arms / disarms it (the Selection tool only: the others own the
        // click). It sits at the CENTRE of the block, where a double click to open the group also
        // lands: the second click of a double tap that began on the [ o ] gives the first one back
        // and goes on to open the group, so that opening a zone never leaves it armed by accident.
        //
        // On a zone that belongs to the SELECTION the click acts on every selected zone that can take it,
        // in the state the clicked one goes to (`armTargets`); on a zone outside it, on that zone alone and
        // the selection does not move. The second click of a double tap gives back to each target the
        // state it had before the first. The speaker beside it (monitoring) follows the same rules.
        if viewModel.activeTool == .toolSelection, let (zone, button) = recordIconHit(at: point) {
            if isDoubleTap, recordIconTapID == zone, recordIconTapButton == button {
                for (id, was) in recordIconTapBefore { setRecordButton(button, ids: [id], on: was) }
                recordIconTapBefore = [:]
                recordIconTapID = nil
            } else {
                let on = !isRecordButtonOn(button, zone)
                let targets = viewModel.armTargets(clicked: zone)
                recordIconTapBefore = Dictionary(uniqueKeysWithValues: targets.map { ($0, isRecordButtonOn(button, $0)) })
                setRecordButton(button, ids: targets, on: on)
                recordIconTapID = zone
                recordIconTapButton = button
                return
            }
        } else {
            // The click stays the block's; the reason is said beside it.
            if viewModel.activeTool == .toolSelection, !isDoubleTap, absentRecordIconHit(at: point) {
                viewModel.refuse(L("transport.record.failed.absentInput"))
            }
            recordIconTapID = nil
        }

        // The 'objects / automations' hem of an object that has both to show. Resolved BEFORE the
        // band guards: on an infinite bus the band covers the whole timeline and the hem falls
        // inside it — the guard would have swallowed it.
        if viewModel.activeTool == .toolSelection, let b = automationBezelHit(at: point) {
            viewModel.timeSelection = nil
            viewModel.applyAutomationSelector(b.hit, id: b.id)
            return
        }

        // Clicks inside an open piano roll are handled by PianoRollView: do not lay a caret
        // there or move the cursor through the canvas.
        if openPianoRollBandContains(point) { return }
        // The automation bands are owned by AutomationBandView: the canvas lays neither a caret nor a
        // selection there. It answers the click itself — it selects its object and moves the
        // cursor (@see AutomationBandView.handleTap) — which is why nothing here has to.
        if openAutomationBandContains(point) { return }
        // Past that guard the click is OUTSIDE every band, and that is the only place the automation
        // point selection may be let go of. NOT at the door with `clearPluginSelection` above,
        // deliberately: the bands own their clicks but nothing guarantees the order in which
        // SwiftUI delivers a band's tap and the canvas's, so a purge laid before the guard could
        // wipe, one frame later, the very selection the band had just made.
        viewModel.clearAutomationPointSelection()
        // A real click in the timeline → we leave the piano-roll context (⌘A goes back to selecting
        // clips).
        viewModel.focusedMidiClipID = nil
        // ...and the notes that were selected there: left selected they would keep ⌘V / ⌫ / ⌘C on the
        // notes, with the hand now on the timeline.
        if !viewModel.selectedMidiNoteIDs.isEmpty { viewModel.selectedMidiNoteIDs.removeAll() }

        if viewModel.activeTool == .toolCut {
            handleCutTap(at: point)
            return
        }
        if viewModel.activeTool == .toolVolume {
            handleVolumeTap(at: point, isDoubleTap: isDoubleTap)
            return
        }
        if viewModel.activeTool == .toolPan {
            handlePanTap(at: point, isDoubleTap: isDoubleTap)
            return
        }
        if viewModel.activeTool == .toolAux {
            handleSendTap(at: point, isDoubleTap: isDoubleTap)
            return
        }
        // FX: the mini signal view drawn inside the block (@see FXStripLayout) — its power buttons
        // and the double click that opens a plugin's window; anywhere else a click selects the block.
        if viewModel.activeTool == .toolFX {
            handleFXTap(at: point, isDoubleTap: isDoubleTap)
            return
        }
        // An extension's tool: its program is launched on what was clicked (M-CTL-15).
        if case .toolExtension = viewModel.activeTool {
            guard point.y > rulerHeight else { return }
            if let refusal = viewModel.clickExtensionTool(clicked: stemPaintHitTest(at: point),
                                                          time: viewModel.snapTime(max(0, point.x / pixelsPerSecond)),
                                                          lane: Int((point.y - rulerHeight) / laneStep)) {
                viewModel.refuse(refusal)
            }
            return
        }
        guard viewModel.activeTool == .toolSelection else { return }
        guard point.y > rulerHeight else { return }

        // The ✓ / ↩︎ buttons of the open consolidated object: the top-right zone of the placement
        // being edited. The block being pure presentation, the click is resolved geometrically
        // here (with priority over the selection). See SoundBlockView/GroupBlockView (`isEditing`).
        if let pid = viewModel.editingPlacementID,
           let e = viewModel.laneEntries.first(where: { $0.item.id == pid }) {
            let bx = e.absStart * pixelsPerSecond
            let bw = max(e.item.duration * pixelsPerSecond, 2)
            let by = rulerHeight + Double(e.displayLane) * laneStep
            switch EditingConsolidateButtons.hit(at: point, blockMaxX: bx + bw, blockMinY: by) {
            case .cancel?:   viewModel.askThenCancelConsolidateEdit(); return
            case .validate?: viewModel.closeConsolidate(force: true); return
            case nil:        break
            }
        }

        // The annotations laid over the lanes: a comment, then a marker carried by an object. They
        // are asked BEFORE the fades and the blocks, because they are drawn ON TOP of them and a
        // mark one can see but not click is a mark one can never delete. Neither costs the block
        // much: a marker only takes the top strip of it, and a comment is a thing one puts where
        // there is room to read it.
        //
        // Double click = rename here as everywhere: the same gesture on a marker's name, on a
        // comment's text and on an object's name.
        if let hit = commentHit(at: point) ?? objectMarkerHit(at: point) {
            // The same picking as the band's (⌘ toggles, ⇧ adds), with no cursor: these marks sit
            // on the lanes, where a click has always meant 'select this', not 'go there'.
            let flags = NSEvent.modifierFlags
            let shift = flags.contains(.shift), cmd = flags.contains(.command)
            // The upper half of a COMMENT is time, as an object's: the click lays the cursor and the
            // caret, ⇧ / ⌘ make a range — the lane's own click. (A double click renames from anywhere.)
            if !isDoubleTap, let z = commentZone(at: point), z.part == nil {
                let probe = lanePointProbe(at: point, rulerHeight: rulerHeight)
                viewModel.handleLaneClick(LaneClickHit(entry: nil, zone: nil, lane: probe.lane, time: probe.time),
                                          shift: shift, cmd: cmd, option: flags.contains(.option),
                                          isDoubleTap: false, isPlaying: isPlaying,
                                          onMoveCursor: { onMoveCursor($0) })
                return
            }
            viewModel.handleMarkBandClick(hit: hit, shift: shift, cmd: cmd)
            if isDoubleTap, !shift, !cmd, viewModel.selectedAnnotations == [hit] {
                viewModel.renamingID = hit.markerID
            }
            return
        }

        // A double click inside a CROSSFADE zone resets the zone, before the fade below can claim
        // it: the zone IS two fade triangles, and letting the fade branch have it would erase one
        // side and leave the other lying over its neighbour.
        // ⌥ + double click is the automation band's, everywhere and on every object: it is left
        // alone here rather than swallowed by the zone.
        if isDoubleTap, !NSEvent.modifierFlags.contains(.option),
           handleCrossfadeDoubleTap(at: point) { return }

        // A double click on a fade (its handle or its triangle) → the fade is reset. The counterpart
        // of the gesture: you pull to set a fade, you double-click to erase it.
        //
        // The SHAPE goes with the length, and that is the whole point of it being here: a bend is
        // laid down by a hand that leaves the row and moved from where it already was
        // (@see FadeDragState.curve(for:)), so nothing in the drag ever brings a curve back to the
        // straight line except crossing it from the other side. Wiping the length while leaving
        // the bend would also leave it lying in wait, ready to reappear the next time the fade is
        // pulled out of an edge one had just cleared. One double click, one fade, gone whole.
        if isDoubleTap, let (hover, item) = selectionZoneHover(at: point),
           hover.zone == .fadeIn || hover.zone == .fadeOut,
           // A consolidated object's double click (open / close) still takes priority.
           !item.isConsolidateInstance, viewModel.editingPlacementID != item.id {
            viewModel.edit {
                if hover.zone == .fadeIn {
                    viewModel.updateFadeIn(id: hover.id, fadeIn: 0)
                    viewModel.updateFadeCurve(id: hover.id, fadeIn: .linear)
                } else {
                    viewModel.updateFadeOut(id: hover.id, fadeOut: 0)
                    viewModel.updateFadeCurve(id: hover.id, fadeOut: .linear)
                }
            }
            // The hover was resolved on the OLD triangle: with no mouse to refresh it, the veil
            // would stay laid on a fade that no longer exists. We replay it on the same point,
            // once the model is up to date — the zone aimed at becomes the handle.
            DispatchQueue.main.async {
                hoverStore.setEditZoneHover(selectionZoneHover(at: point)?.hover)
            }
            return
        }

        // A plain click on the BODY of a crossfade (its bare bottom triangle) selects the zone —
        // the thing itself, not its two objects — which is what gives ⌫ something to take. The
        // other three parts fall through: they are gestures, and a click that merely lands on one
        // has asked for nothing.
        if let hit = crossfadeHit(at: point), hit.part == .move {
            // ⌘ toggles, ⇧ extends — the objects' rule (@see selectCrossfade).
            let flags = NSEvent.modifierFlags
            viewModel.selectCrossfade(left: hit.zone.leftID, right: hit.zone.rightID,
                                      toggle: flags.contains(.command), extend: flags.contains(.shift))
            return
        }

        // A plain click on a FADE falls THROUGH, deliberately, and it took a wrong turn to learn
        // why. A fade handle sits in the block's upper half, which is time like any other: a click
        // there is a click on the timeline, and it lays the cursor where it was aimed. Swallowing
        // it (16 September, on the reading that "a click landing on a gesture is not an order")
        // took away the one thing a click means everywhere else on the canvas, over a strip of
        // pixels nothing announces as special. The gesture is safe without that: the fade drag is
        // a `DragGesture(minimumDistance: 3)` and the click a short drag sends along with it is
        // swallowed (@see ClickAfterDrag) — so PULLING a fade never moves the cursor, and only a hand that
        // changed nothing gets the plain click's answer. The crossfade's parts above are a
        // different case and keep their return: they carry a SELECTION of their own.

        // The object under the hand, found ONCE and at any depth (@see lanePointProbe), then ONE
        // rule for the click (@see EditViewModel.handleLaneClick): the caret, ⇧ and ⌘ on time, the
        // double clicks (consolidated object, piano roll, automation band, group), the selection
        // by ⌘ / ⇧ / plain. A top-level object and a child of an open group take the very same
        // path — what this file used to do in three parallel branches (clip, group, child).
        let flags = NSEvent.modifierFlags
        let hit = lanePointProbe(at: point, rulerHeight: rulerHeight)
        viewModel.handleLaneClick(hit,
                                  shift: flags.contains(.shift), cmd: flags.contains(.command),
                                  option: flags.contains(.option),
                                  isDoubleTap: isDoubleTap, isPlaying: isPlaying,
                                  onMoveCursor: { onMoveCursor($0) })
    }

    // MARK: - Listening on click ('s' held): hit-testing

    /// The visible object under the point, for the click-to-solo. Like `stemPaintHitTest`, but an
    /// infinite bus (an aux) answers over its WHOLE lane — that is how it is aimed at everywhere else.
    /// `inBody` says whether the point is on the block's LOWER half (the body, where a click chooses
    /// what is heard) as opposed to its upper half (time — the same 50 % line as the selection's).
    func soloHitTest(at point: CGPoint) -> (id: UUID, inBody: Bool)? {
        guard point.y > rulerHeight else { return nil }
        for e in viewModel.laneEntries {
            let by = rulerHeight + Double(e.displayLane) * laneStep
            guard point.y >= by && point.y <= by + blockHeight else { continue }
            let inBody = (point.y - by) >= blockHeight * 0.50
            if e.item.isInfiniteBus {
                if point.x >= 0 && point.x <= contentWidth { return (e.item.id, inBody) }
                continue
            }
            let bx = e.absStart * pixelsPerSecond
            let bw = max(e.item.duration * pixelsPerSecond, 2)
            if point.x >= bx && point.x <= bx + bw,
               e.isUnmasked(atX: point.x, pixelsPerSecond: pixelsPerSecond) { return (e.item.id, inBody) }
        }
        return nil
    }

    // MARK: - Stem assignment 'on the fly': hit-testing

    /// The visible object under the point (a clip, a group or a nested child), through the flat
    /// display list. nil if the click falls in empty space or in the ruler.
    func stemPaintHitTest(at point: CGPoint) -> UUID? {
        guard point.y > rulerHeight else { return nil }
        for e in viewModel.laneEntries {
            let bx = e.absStart * pixelsPerSecond
            let bw = max(e.item.duration * pixelsPerSecond, 2)
            let by = rulerHeight + Double(e.displayLane) * laneStep
            if point.x >= bx && point.x <= bx + bw
                && point.y >= by && point.y <= by + blockHeight
                && e.isUnmasked(atX: point.x, pixelsPerSecond: pixelsPerSecond) {
                return e.item.id
            }
        }
        return nil
    }

    // MARK: - Cut tap

    /// A plain click = a split. The hit-testing (top-level objects AND children of groups, 10 dead
    /// px at each end, a multiple selection) is shared with the drag cut gesture — see
    /// `cutTargets`.
    func handleCutTap(at point: CGPoint) {
        guard let hit = cutTargets(at: point), !hit.ids.isEmpty else { return }
        viewModel.cut(ids: hit.ids, atTime: hit.time, keeping: nil, windowOnly: true)
    }

    // MARK: - Volume tap (mute / +1dB / -1dB)

    func handleVolumeTap(at point: CGPoint, isDoubleTap: Bool = false) {
        guard point.y > rulerHeight else { return }

        var hitClip: SoundObject? = viewModel.items.first { obj in
            let bx = obj.startTime * pixelsPerSecond
            let bw = max(obj.duration * pixelsPerSecond, 2)
            let by = laneY(for: obj.lane)
            return point.x >= bx && point.x <= bx + bw
                && point.y >= by && point.y <= by + blockHeight
        }
        var hitAbsStart = hitClip?.startTime ?? 0
        var hitByY      = hitClip.map { laneY(for: $0.lane) } ?? 0

        if hitClip == nil {
            if let e = viewModel.laneEntries.first(where: { e in
                guard e.depth > 0 else { return false }
                let bx = e.absStart * pixelsPerSecond
                let bw = max(e.item.duration * pixelsPerSecond, 2)
                let by = rulerHeight + Double(e.displayLane) * laneStep
                return point.x >= bx && point.x <= bx + bw
                    && point.y >= by && point.y <= by + blockHeight
                    && e.isUnmasked(atX: point.x, pixelsPerSecond: pixelsPerSecond)   // not under the veil
            }) {
                hitClip     = e.item
                hitAbsStart = e.absStart
                hitByY      = rulerHeight + Double(e.displayLane) * laneStep
            }
        }

        guard let clip = hitClip else { return }
        if !viewModel.selectedIDs.contains(clip.id) {
            viewModel.select(clip.id, additive: false)
        }

        let bx     = hitAbsStart * pixelsPerSecond
        let bw     = max(clip.duration * pixelsPerSecond, 2)
        // The zones (mute / ± / level) bounded by the block's visible portion — aligned on
        // ToolVolumeLayer's clamped rendering (see visibleSpan).
        let span   = visibleSpan(blockX: bx, blockWidth: bw,
                                 scrollOffsetX: scrollOffsetX, viewportWidth: viewportWidth)
        let localX = point.x - span.x
        let localY = point.y - hitByY

        // The zones are the ones the dividers show, out to the visible span's edges.
        guard let zone = ToolOverlayGeometry.volumeZone(localX: localX, spanWidth: span.width,
                                                        muteOnly: GroupInstrumentRule.isEmptyClip(clip)) else { return }
        if zone == .mute {
            viewModel.edit { viewModel.toggleMuteSelected() }
            return
        }
        // Touching a parameter means GRABBING it: aiming at an object's level is enough to make it
        // its 'future automation' row, without having to knock it off its value first. The same rule
        // as the signal view's and the inspector's value boxes (@see DragValueBox.onTouch). Mute, on
        // the other hand, is not automatable: its zone names nothing.
        recordToolTouch(.volume)
        // A double click on the level zone (the one a drag moves): back to 0 dB, like ⌫ and the value boxes.
        if zone == .drag, isDoubleTap {
            viewModel.edit { viewModel.resetVolumeSelected() }
            return
        }
        if zone == .step {
            let dir = ToolOverlayGeometry.volumeStepDirection(localY: localY, blockHeight: blockHeight)
            viewModel.edit { viewModel.adjustVolumeDB(Float(dir)) }
        }
    }

    // MARK: - Tooltip of the hovered tool zone

    /// What the zone under the pointer says, or nil if there is nothing to say. The Volume tool's
    /// three zones are the SAME as `handleVolumeTap`'s and the drag's (the borders at 40 % and 60 %
    /// of a pad of at most 240 px centred in the visible span, the outer zones reaching its edges)
    /// — hence sharing `visibleSpan`.
    ///
    /// Resolved geometrically, like everything else: no sublayer of the timeline is hit-testable
    /// (everything is `allowsHitTesting(false)`), so a `.help` laid on a block layer would never
    /// show. It is the canvas that carries the tooltip, and its text follows the hover.
    ///
    func toolZoneHelp(at point: CGPoint) -> String? {
        let tool = viewModel.activeTool
        // The speaker of a group: the delay it is heard with (I-AUD-13).
        if tool == .toolSelection, !rulerBandContains(point), !markerBandContains(point),
           let hit = recordIconHit(at: point), hit.button == .monitor {
            return viewModel.monitorDelay(ofGroup: hit.zone)?.text
        }
        guard tool == .toolVolume || tool == .toolPan || tool == .toolCut,
              point.y > rulerHeight else { return nil }
        guard let e = blockEntry(at: point) else { return nil }

        // Cut: two zones only, the dead band at the edges and everything else. The 10 px are
        // those of `cutTargets`, in the block's ABSOLUTE coordinates (not the visible portion).
        if tool == .toolCut {
            let bx = e.absStart * pixelsPerSecond
            let bw = max(e.item.duration * pixelsPerSecond, 2)
            let dx = point.x - bx
            if dx < 10 || dx > bw - 10 {
                return L("help.cut.impossible")
            }
            return L("help.cut.zone")
        }

        // Pan has no zones: drag and mouse wheel act anywhere on the block.
        if tool == .toolPan {
            return L("help.pan.zone")
        }

        let span = visibleSpan(blockX: e.absStart * pixelsPerSecond,
                               blockWidth: max(e.item.duration * pixelsPerSecond, 2),
                               scrollOffsetX: scrollOffsetX, viewportWidth: viewportWidth)
        let localX = point.x - span.x
        switch ToolOverlayGeometry.volumeZone(localX: localX, spanWidth: span.width,
                                              muteOnly: GroupInstrumentRule.isEmptyClip(e.item)) {
        case .mute?: return L("help.mute.zone")
        case .step?: return L("help.volume.clickZone")
        case .drag?: return L("help.volume.dragZone")
        case nil: return nil
        }
    }

    // MARK: - Pan tap (grabbing the parameter)

    /// A click with the PAN tool: it changes nothing (pan is set by a vertical drag), it NAMES.
    /// The object aimed at goes into the selection and its pan becomes the 'future automation' row
    /// — exactly what a click on the signal view's knob does.
    func handlePanTap(at point: CGPoint, isDoubleTap: Bool = false) {
        guard point.y > rulerHeight else { return }
        guard let entry = viewModel.laneEntries.first(where: { e in
            let bx = e.absStart * pixelsPerSecond
            let bw = max(e.item.duration * pixelsPerSecond, 2)
            let by = rulerHeight + Double(e.displayLane) * laneStep
            return point.x >= bx && point.x <= bx + bw && point.y >= by && point.y <= by + blockHeight
                && e.isUnmasked(atX: point.x, pixelsPerSecond: pixelsPerSecond)
        }) else { return }

        if !viewModel.selectedIDs.contains(entry.item.id) {
            viewModel.select(entry.item.id, additive: false)
        }
        recordToolTouch(.pan)
        // A double click anywhere on the block: back to the centre, like ⌫ and the value boxes.
        if isDoubleTap { viewModel.edit { viewModel.resetPanSelected() } }
    }

    /// Remembers a parameter being touched over the WHOLE selection: the volume / pan tools act on
    /// all of it, so the row offered has to open on each of its objects.
    func recordToolTouch(_ ref: ParamRef) {
        viewModel.batchItemsMutation {
            for id in viewModel.selectedIDs { viewModel.recordAutomationTouch(id, ref) }
        }
    }

    // MARK: - Send tap (on/off plus focus, double click = reset)

    /// A click with the Send tool. Plain: the send is brought forward, and the BOTTOM of the column is its
    /// on/off button. DOUBLE click on a column: the send goes back to -∞ (`sendResetDb`) — the signal view's
    /// level box does the same — and the double toggle it used to make is gone: the first click of the
    /// pair may have flipped the switch, and it is taken back (its undo point withdrawn with it), so the
    /// pair leaves ONE undo point, the reset's. It acts like the drag: the objects selected that send to
    /// that aux; a send under a curve resets nothing (@see `resetSendLevelFromHand`).
    func handleSendTap(at point: CGPoint, isDoubleTap: Bool = false) {
        guard point.y > rulerHeight else { return }
        guard let hit = sendRowHit(at: point) else { return }
        viewModel.sendToolFocus = SendFocus(objectID: hit.clipID, auxID: hit.auxID)

        let previous = viewModel.sendToolLastTap
        viewModel.sendToolLastTap = nil
        if isDoubleTap, let previous, previous.objectID == hit.clipID, previous.auxID == hit.auxID {
            // The first click's own edit (a switch flipped, a send born) goes back — only if it is still
            // the last thing that happened, so that nothing else is swallowed with it.
            if previous.pushedUndo,
               viewModel.undoPushCount == previous.pushCount,
               viewModel.undoStack.count == previous.undoDepth {
                viewModel.takeBackLastUndoPoint()
            }
            viewModel.resetSendLevelFromHand(grabbed: hit.clipID, toAux: hit.auxID)
            return
        }

        let pushesBefore = viewModel.undoPushCount
        // The bottom of the column = the on/off button; elsewhere = merely focusing.
        let localY = point.y - hit.by
        if ToolOverlayGeometry.sendToggleHit(localY: localY, blockHeight: blockHeight) {
            // A clip grabbed inside a multiple selection → it flips the send of every object
            // overlapping that aux (mute-style: if one is left off, turn them all on).
            if viewModel.selectedIDs.count > 1 && viewModel.selectedIDs.contains(hit.clipID) {
                let senders = viewModel.selectedSenders(toAux: hit.auxID)
                let target = senders.contains { !viewModel.isSendEnabled(from: $0, to: hit.auxID) }
                viewModel.edit { viewModel.setSendEnabledSelected(toAux: hit.auxID, enabled: target) }
            } else {
                let on = viewModel.isSendEnabled(from: hit.clipID, to: hit.auxID)
                guard on || viewModel.handMayCreateSend(from: hit.clipID, to: hit.auxID) else { return }
                viewModel.edit { viewModel.setSendEnabled(from: hit.clipID, to: hit.auxID, enabled: !on) }
            }
        }
        viewModel.sendToolLastTap = SendToolTap(objectID: hit.clipID, auxID: hit.auxID,
                                                pushedUndo: viewModel.undoPushCount != pushesBefore,
                                                pushCount: viewModel.undoPushCount,
                                                undoDepth: viewModel.undoStack.count)
    }
}

// MARK: - The marker band

extension TimelineView {

    /// A click in the band: it picks marks (@see EditViewModel.handleMarkBandClick — plain = this
    /// one alone, ⌘ = toggle, ⇧ = extend, nothing under the hand = let go), and a plain click on a
    /// marker or a region also puts the CURSOR at its start. It lays no caret and traces no range —
    /// the band is a margin, not a surface one edits. A DRAG never comes here: it moves the mark
    /// and leaves the cursor where it was.
    ///
    /// Creation is the right click's (@see markerBandMenu): a click that merely LANDS somewhere has
    /// asked for nothing, and a band that laid a marker at every click would fill with marks nobody
    /// meant. Double click renames, as everywhere else — but only ONE mark: with several selected
    /// there is no one name to type.
    func handleMarkerBandTap(at point: CGPoint) {
        let now = Date()
        let isDoubleTap = now.timeIntervalSince(lastTapInfo.time) < 0.35
            && hypot(point.x - lastTapInfo.location.x, point.y - lastTapInfo.location.y) < 20
        lastTapInfo = (now, point)

        // A row's LABEL takes the click, and it SELECTS the row — the one thing a click there does:
        // it moves no cursor, marks nothing, and ⇧ / ⌘ change nothing (one row at a time; a click on
        // the row already selected leaves it selected). It is what ⌘R then renames.
        if let laneID = markerLaneLabelHit(at: point) {
            viewModel.selectMarkerLane(laneID)
            return
        }

        let flags = NSEvent.modifierFlags
        let shift = flags.contains(.shift), cmd = flags.contains(.command)
        let hit = markerBandHit(at: point)
        viewModel.handleMarkBandClick(hit: hit, shift: shift, cmd: cmd, seek: { t in
            if !isPlaying { viewModel.seekEngineUnlessRecording(to: t) }
            onMoveCursor(t)
        })
        if isDoubleTap, !shift, !cmd, let hit, viewModel.selectedAnnotations == [hit] {
            viewModel.renamingID = hit.markerID
        }
        // An empty stretch of the band lays the cursor, as the ruler does (@see MarkerBandGesture) —
        // the marks have just been let go of above, which is what a click on nothing always did.
        if MarkerBandGesture.clickMovesCursor(hitMark: hit != nil,
                                              inHeader: markerLaneHeaderContains(point),
                                              shift: shift, command: cmd) {
            moveCursorFromRuler(atX: point.x)
        }
    }

    /// A click under the FX tool, resolved on the SAME layout the overlay draws
    /// (@see fxStripPlacement): a double click on a box opens its window, any other click selects the block.
    func handleFXTap(at point: CGPoint, isDoubleTap: Bool) {
        guard let e = blockEntry(at: point) else { return }
        let id = e.item.id
        let (_, model, lay) = fxStripPlacement(for: e)
        if let hit = FXStripLayout.hit(point, in: lay), hit.entry < model.entries.count {
            let entry = model.entries[hit.entry]
            if isDoubleTap, entry.opensEditor {
                viewModel.openFXStripEditor(objectID: id, entryID: entry.id)
                return
            }
        }
        viewModel.select(id, additive: false)
    }
}
