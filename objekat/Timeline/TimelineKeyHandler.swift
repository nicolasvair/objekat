import AppKit
import SwiftUI

extension TimelineView {

    /// The silence beyond which a wheel notch opens a NEW setting gesture (and therefore a new
    /// undo). Below it, the notches chain within the same gesture.
    static let valueScrollUndoGap: TimeInterval = 0.5

    /// A wheel event → whole automation steps (upwards positive). A NOTCH wheel gives exactly ONE
    /// step per notch, whatever acceleration macOS put on its delta: scaled, slow notches did nothing
    /// for five notches and fast ones leapt several steps at once (the vertical lane snap's own rule,
    /// one lane per notch). A trackpad keeps its continuous accumulation, 10 pt per step (the ⌥
    /// curvature wheel; a LINE's value goes through `AutomationHandTravel.wheelSteps`).
    ///
    /// `deltaY`: the vertical delta to read when the caller has normalised it (⇧ + a mouse wheel arrives
    /// sideways, @see automationWheelDeltas); nil = the event's own.
    static func automationWheelSteps(_ event: NSEvent, accumulator: inout Float,
                                     deltaY: CGFloat? = nil) -> Int {
        let dy = deltaY ?? event.scrollingDeltaY
        guard event.hasPreciseScrollingDeltas else {
            return dy > 0 ? -1 : (dy < 0 ? 1 : 0)
        }
        accumulator -= Float(dy * 0.1)
        let n = Int(accumulator.rounded())
        accumulator -= Float(n)
        return n
    }

    /// The wheel delta a Volume / Pan / Send notch reads. With ⇧ held (the fine adjustment) a MOUSE
    /// wheel reports its notch as a SIDEWAYS scroll — `scrollingDeltaY` is 0 and the notch is in
    /// `scrollingDeltaX` (macOS turns ⇧ + wheel into a horizontal scroll); a trackpad keeps its
    /// vertical delta. Without ⇧ the vertical delta is the only one read, as it always was.
    static func valueWheelDelta(_ event: NSEvent, fine: Bool) -> CGFloat {
        let dy = event.scrollingDeltaY
        if dy != 0 || !fine { return dy }
        return event.scrollingDeltaX
    }

    /// The (sideways, vertical) deltas an AUTOMATION wheel gesture reads. With ⇧ held (the fine adjustment)
    /// a MOUSE wheel reports its notch SIDEWAYS — `scrollingDeltaY` is 0, the notch is in
    /// `scrollingDeltaX` — and the axis lock would then hand the gesture to the timeline's horizontal
    /// scroll: over an editable line, curve or pencil the notch is the VALUE's. So when ⇧ is held and
    /// the vertical delta is 0, the sideways one is read as the vertical (and nothing is left sideways,
    /// so nothing scrolls). Without ⇧ the event is read as it came.
    static func automationWheelDeltas(_ event: NSEvent, fine: Bool) -> (dx: CGFloat, dy: CGFloat) {
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if fine && dy == 0 && dx != 0 { return (0, dx) }
        return (dx, dy)
    }

    /// The Volume tool's ↑/↓ step, in dB: 1 bare, ⇧ = the fine step (half a dB), ⌘ = the big step (3).
    /// ⌘ wins if both are held — the big step is the explicit ask.
    static func volumeArrowStep(_ flags: NSEvent.ModifierFlags) -> Float {
        if flags.contains(.command) { return Float(FineAdjust.dbBigStep) }
        return Float(FineAdjust.step(1, fine: flags.contains(.shift), fineStep: FineAdjust.dbFineStep))
    }

    /// The Pan tool's ↑/↓ step: a tenth bare (the detent), ⇧ = a hundredth with the detent LIFTED
    /// (`fine`), ⌘ = half the range (0.5, which sits on the tenths).
    static func panArrowStep(_ flags: NSEvent.ModifierFlags) -> (delta: Float, fine: Bool) {
        if flags.contains(.command) { return (Float(FineAdjust.panBigStep), false) }
        if flags.contains(.shift) { return (Float(FineAdjust.step(0.1, fine: true, fineStep: 0.01)), true) }
        return (0.1, false)
    }

    func registerScrollMonitor() {
        let vm       = viewModel
        let hs       = hoverState

        /// True if this notch opens a new gesture (volume/pan/send by wheel): the caller then pushes
        /// an undo BEFORE applying, as a drag does at its start.
        func opensNewValueGesture(_ event: NSEvent) -> Bool {
            let now = ProcessInfo.processInfo.systemUptime
            let isNew = event.phase.contains(.began)
                     || now - hs.lastValueScrollTime > Self.valueScrollUndoGap
            hs.lastValueScrollTime = now
            return isNew
        }

        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            // A script canvas's window has its own wheel (@see ExtensionCanvasPlotNSView): this monitor is
            // app-wide and would pan / zoom the TIMELINE from a stale hover position.
            if event.window is ExtensionCanvasPanel { return event }
            // The picture preview has no wheel either: the stale hover would zoom the timeline.
            if event.window is VideoPreviewPanel { return event }
            // The mapping window scrolls its own list: the stale hover would pan / zoom the timeline.
            if event.window is MidiMappingNSWindow { return event }
            if event.window is MidiEditorNSWindow { return event }   // its own zoom (@see MidiEditorPane)
            InputProbe.shared.observe(event)   // what `input.*` sees (@see InputProbe) — a no-op at rest
            // The anti-reentrance guard (step 4): no zoom/value-scroll while a project load owns
            // the model.
            if vm.isLoadingProject { return event }
            guard let pos = hs.position else { return event }

            // Read at EVERY event, never captured: the header grows and shrinks with the marker
            // rows shown, and a height frozen at registration would offset every lane by a row the
            // moment somebody showed one.
            let rulerH = MarkerBandGeometry.headerHeight(visibleLanes: vm.visibleMarkerLaneCount, tempoBand: vm.showsTempoBand)
            let pps = vm.pixelsPerSecond
            let bh  = vm.blockHeight
            let ls  = bh + 4.0

            // MARK: ⌘+scroll = horizontal OR vertical zoom, never both at once.
            // (It was ⇧ until 22 October 2026: ⇧ is now the fine adjustment of every value, and a
            // ⇧ + wheel on a mouse arrives as a sideways scroll, which the timeline keeps for itself.)
            // A 'logical' gesture = the active phase (fingers) AND its inertia (momentum):
            // the axis is locked for that whole span and is never decided again along the way.
            // The decision is only rearmed at the START of a new gesture (the trackpad's .began
            // phase) or after a long silence (a mouse with no usable phase).
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.command) {
                let now = ProcessInfo.processInfo.systemUptime
                // Rearming (a new trackpad gesture, or an idle gap for a mouse) and the axis decision
                // itself are `ScrollAxisLock`'s — shared with the wheel over an automation line.
                // NB: we most certainly do NOT reset on .ended, otherwise the first inertia event
                // would decide the axis again → both axes felt zooming during a single gesture.
                hs.cmdZoomLock.observe(event, now: now)

                let dx = event.scrollingDeltaX
                let dy = event.scrollingDeltaY

                // While the accumulated signal is too weak, we engage no zoom (a dead zone of a few
                // points, imperceptible).
                guard let zoomAxis = hs.cmdZoomLock.decide(event, wheelDecidesAtOnce: false) else { return nil }

                switch zoomAxis {
                case .horizontal:
                    guard dx != 0 else { return nil }
                    let mult = exp(Double(dx) * 0.01)
                    DispatchQueue.main.async { self.applyZoom(vm.pixelsPerSecond * mult) }
                case .vertical:
                    guard dy != 0 else { return nil }
                    let mult = exp(Double(dy) * 0.012)
                    DispatchQueue.main.async { self.applyVerticalZoom(vm.blockHeight * mult) }
                }
                return nil
            }

            // MARK: Tempo (the wheel over its line): one beat per minute a notch, a tenth under ⇧.
            // Held on what it took for the whole gesture, as over an automation line.
            if !flags.contains(.option), abs(event.scrollingDeltaX) <= abs(event.scrollingDeltaY) || flags.contains(.shift) {
                let held = hs.tempoWheel.flatMap {
                    ProcessInfo.processInfo.systemUptime - hs.lastValueScrollTime <= Self.valueScrollUndoGap && $0.rect.contains(pos) ? $0 : nil
                }
                if held != nil, !event.momentumPhase.isEmpty { return nil }
                if var w = held ?? self.tempoWheelHit(at: pos) {
                    let first = held == nil || w.travel == 0
                    if held == nil { hs.tempoScrollAccumulator = 0 }
                    let fine = flags.contains(.shift)
                    let steps = Self.automationWheelSteps(event, accumulator: &hs.tempoScrollAccumulator, deltaY: Self.automationWheelDeltas(event, fine: fine).dy)
                    _ = opensNewValueGesture(event)
                    if steps != 0 {
                        w.travel += FineAdjust.scaled(Double(steps), fine: fine)
                        let snap = w
                        DispatchQueue.main.async {
                            vm.raiseTempo(snap.held, on: snap.carrier, from: snap.base, by: snap.travel, first: first)
                        }
                    }
                    hs.tempoWheel = w
                    return nil
                }
            }
            hs.tempoWheel = nil

            // MARK: Live automation write (the wheel over a row's PENCIL, while playing)
            // The pencil's second door (@see AutomationWritePencil, EditViewModel+AutomationWrite):
            // each notch moves the written value by one wheel step at the playhead, notches less
            // than `valueScrollUndoGap` apart forming ONE write and ONE undo. Stopped or paused,
            // the pencil does nothing and the wheel scrolls the timeline as anywhere else. A
            // trackpad's inertia is swallowed without writing (the line wheel's rule).
            if !flags.contains(.option), !flags.contains(.command), vm.canWriteAutomation,
               let hit = self.automationPencilHit(at: pos) {
                if !event.momentumPhase.isEmpty { return nil }
                // ⇧ = fine: a notch is worth a tenth of a step (@see FineAdjust.factor).
                let fine = flags.contains(.shift)
                let steps = Self.automationWheelSteps(event, accumulator: &hs.automationWriteScrollAccumulator,
                                                      deltaY: Self.automationWheelDeltas(event, fine: fine).dy)
                if steps != 0 {
                    let amount = FineAdjust.scaled(Double(steps), fine: fine)
                    DispatchQueue.main.async {
                        vm.automationWriteWheel(objectID: hit.objectID, param: hit.param,
                                                origin: hit.origin, maxT: hit.maxT, steps: amount)
                    }
                }
                return nil
            }

            // MARK: Automation curvature (⌥ + the wheel on a segment)
            // An alternative to ⌥dragging, and the only gesture of the band that does not go through
            // SwiftUI: there is no 'wheel' gesture on SwiftUI's side, and this monitor already has the
            // hover position. Independent of the active tool: an open band is an editing surface in
            // its own right. The wheel is only swallowed on a segment that really can be bent —
            // elsewhere in the band, it goes on scrolling the timeline.
            //
            // ⌥ IS REQUIRED, exactly as the drag requires it (@see AutomationBandView.beginDrag,
            // where `option` is what tells a curvature from a segment being moved). Without it,
            // scrolling to look at the timeline BENT whatever segment the pointer happened to be
            // resting on — a destructive edit from a gesture meant to navigate, and one the hand
            // never asked for. One modifier, one meaning: ⌥ over a curve bends it, whatever the
            // hand is doing.
            if flags.contains(.option), let hit = self.automationCurveHit(at: pos) {
                // ⌥⇧ = the FINE curvature: each notch moves the knob by a tenth of its step.
                let fine = flags.contains(.shift)
                let steps = Self.automationWheelSteps(event, accumulator: &hs.automationScrollAccumulator,
                                                      deltaY: Self.automationWheelDeltas(event, fine: fine).dy)
                if steps != 0 {
                    let newGesture = opensNewValueGesture(event)
                    DispatchQueue.main.async {
                        if newGesture { vm.beginAutomationEdit() }
                        vm.adjustAutomationCurvature(objectID: hit.objectID, param: hit.param,
                                                     at: hit.pointIndex, steps: steps,
                                                     newGesture: newGesture, fine: fine)
                    }
                }
                return nil
            }

            // MARK: Automation line by value (the wheel over a HIGHLIGHTED line)
            // Another way into the drag's own operation: the grab (`automationLineGrab`) and the
            // carry (`shiftAutomationLine`) are the model's, shared with AutomationBandView, so the
            // detent, the clamp, the selection's semantics and the push cannot drift. The wheel is
            // swallowed ONLY where the line would light up under the hand; elsewhere in the band
            // it scrolls the timeline as before. ⌥ keeps its meaning (curvature, above).
            //
            // A wheel gesture = notches less than `valueScrollUndoGap` apart: ONE undo point, and
            // the grab stays FROZEN for its duration, since raising the line carries it away from
            // the pointer and a hover re-test would let go of it at the second notch (a drag holds
            // its grab the same way). The steps are the TOTAL since the grab, applied from the
            // anchors. A trackpad's inertia does not edit: it is swallowed while a gesture is held.
            //
            // AXIS LOCK, as ⌘-zoom has (`ScrollAxisLock`, ONE implementation for both): over a line,
            // the gesture's axis is decided from its first events and never again. VERTICAL = the
            // value: the horizontal component of every event of that gesture, momentum included, is
            // swallowed so the timeline does not drift sideways while one adjusts. HORIZONTAL = the
            // timeline's: the event goes through untouched for the whole gesture and the value is
            // not edited. A trackpad decides after the 3 pt dead zone; a notch wheel on its single
            // event (a dead zone would eat notches). The lock rearms at the next gesture only.
            if !flags.contains(.option) {
                let now = ProcessInfo.processInfo.systemUptime
                hs.automationLineWheelLock.observe(event, now: now)
                if hs.automationLineWheelLock.axis == nil { hs.automationLineWheelEngaged = false }
                if hs.automationLineWheelLock.axis != .horizontal {
                    let held: AutomationLineWheel? = {
                        guard let w = hs.automationLineWheel,
                              now - hs.lastValueScrollTime <= Self.valueScrollUndoGap,
                              !event.phase.contains(.began), w.bandRect.contains(pos) else { return nil }
                        return w
                    }()
                    if (held != nil || hs.automationLineWheelEngaged), !event.momentumPhase.isEmpty { return nil }
                    if let w = held ?? self.automationLineWheelHit(at: pos) {
                        // ⇧ = fine; a mouse's ⇧ + wheel arrives SIDEWAYS and is read as the value's
                        // (@see automationWheelDeltas) — otherwise the lock would give it to the scroll.
                        let fine = flags.contains(.shift)
                        let wd = Self.automationWheelDeltas(event, fine: fine)
                        guard let axis = hs.automationLineWheelLock.decide(
                            dx: wd.dx, dy: wd.dy, precise: event.hasPreciseScrollingDeltas,
                            wheelDecidesAtOnce: true)
                        else { return nil }   // inside the dead zone: nothing moves yet
                        if axis == .vertical {
                            hs.automationLineWheelEngaged = true
                            if held == nil { hs.automationLineScrollAccumulator = 0; hs.automationLineWheelTravel = 0 }
                            hs.automationLineWheel = w
                            // A line's value: the most common edit is ONE or two dB. A notch wheel
                            // gives one step per notch; precise deltas go through the fine start
                            // (@see AutomationHandTravel.wheelSteps), read off the gesture's TOTAL
                            // travel since the grab — a flat rate either needed a hard push or sat
                            // still and then ran off (read off the hand, 4 October 2026).
                            let n: Int
                            if event.hasPreciseScrollingDeltas {
                                hs.automationLineWheelTravel -= Double(wd.dy)
                                // Every event of the gesture keeps it held, not only those that
                                // step: at 8 pt per step a slow finger can go half a second between
                                // two, and the hold would lapse into a fresh grab and a second undo.
                                hs.lastValueScrollTime = now
                                n = AutomationHandTravel.wheelStepDelta(
                                    travel: hs.automationLineWheelTravel, applied: w.steps)
                            } else {
                                n = Self.automationWheelSteps(event, accumulator: &hs.automationLineScrollAccumulator,
                                                              deltaY: wd.dy)
                            }
                            if n != 0 {
                                _ = opensNewValueGesture(event)     // only to keep the gesture's clock
                                hs.automationLineWheel?.steps += n  // up = raise, like the volume wheel
                                // What the line is carried by: each step weighs what ⇧ says AT ITS NOTCH
                                // (a tenth under ⇧), so flipping ⇧ mid-gesture changes the slope and never
                                // moves the line (a wheel notch has no travel to re-anchor).
                                hs.automationLineWheel?.effectiveSteps += FineAdjust.scaled(Double(n), fine: fine)
                                let needsUndo = !(hs.automationLineWheel?.undoPushed ?? true)
                                hs.automationLineWheel?.undoPushed = true
                                let snap = hs.automationLineWheel!
                                DispatchQueue.main.async {
                                    if needsUndo {
                                        // As `beginDrag` opens a line drag: select, then one undo point.
                                        vm.select(snap.objectID, additive: false)
                                        vm.beginAutomationEdit()
                                    }
                                    vm.wheelShiftAutomationLine(snap.grab, objectID: snap.objectID,
                                                                param: snap.param, row: snap.row,
                                                                steps: snap.effectiveSteps, geo: snap.geo)
                                }
                            }
                            return nil   // vertical-locked: the sideways component never reaches the timeline
                        }
                        // Horizontal gesture: the timeline's, falls through to the cleanup below.
                    } else if hs.automationLineWheelEngaged {
                        // A vertical gesture already owns this wheel, but its line is no longer
                        // under the pointer (raised away, grab lapsed mid-gesture): still swallowed.
                        return nil
                    }
                }
                hs.automationLineWheel = nil
                hs.automationLineWheelEngaged = false
                // The wheel left the line (or the band): its figure goes with it.
                if vm.automationLineWheelReadout != nil { vm.automationLineWheelReadout = nil }
            }

            // MARK: Volume scroll (deltaY, the level zone: right of the pad's second divider)
            if vm.activeTool == .toolVolume {
                guard let entry = vm.laneEntries.first(where: { e in
                    let bx = e.absStart * pps
                    let bw = max(e.item.duration * pps, 2)
                    let by = rulerH + Double(e.displayLane) * ls
                    return pos.x >= bx && pos.x <= bx + bw && pos.y >= by && pos.y <= by + bh
                        && e.isUnmasked(atX: pos.x, pixelsPerSecond: pps)
                }) else { return event }
                let item = entry.item
                let bx   = entry.absStart * pps
                let bw   = max(item.duration * pps, 2)
                // The level zone, out to the block's VISIBLE right edge — the very zone the
                // drawing, the click and the drag read (@see ToolOverlayGeometry.volumeZone).
                let span = visibleSpan(blockX: bx, blockWidth: bw,
                                       scrollOffsetX: scrollOffsetX, viewportWidth: viewportWidth)
                guard ToolOverlayGeometry.volumeZone(localX: pos.x - span.x, spanWidth: span.width,
                                                     muteOnly: GroupInstrumentRule.isEmptyClip(item)) == .drag
                else { return event }

                // ⇧ = fine: one notch is a tenth of a dB (@see FineAdjust). A mouse's ⇧ + wheel
                // arrives as a SIDEWAYS scroll (deltaY 0): read the delta that carries the notch.
                let fine = flags.contains(.shift)
                let wheelDelta = Self.valueWheelDelta(event, fine: fine)
                hs.scrollAccumulator -= Float(wheelDelta * 0.1)
                let steps = Int(hs.scrollAccumulator.rounded())
                if steps != 0 {
                    hs.scrollAccumulator -= Float(steps)
                    let newGesture = opensNewValueGesture(event)
                    DispatchQueue.main.async {
                        if newGesture { vm.pushUndo() }
                        if !vm.selectedIDs.contains(item.id) {
                            vm.select(item.id, additive: false)
                        }
                        vm.adjustVolumeDB(Float(FineAdjust.scaled(Double(steps), fine: fine)))
                    }
                }
                return nil
            }

            // MARK: Pan scroll (deltaY, the whole item)
            // Vertical like the volume and the sends: since pan is shown as a knob, it is the
            // same wheel gesture everywhere (up = to the right).
            if vm.activeTool == .toolPan {
                let fine = flags.contains(.shift)   // ⇧ = fine, and the tenth detent is lifted
                let wheelDelta = Self.valueWheelDelta(event, fine: fine)
                guard wheelDelta != 0 else { return event }

                guard let entry = vm.laneEntries.first(where: { e in
                    let bx = e.absStart * pps
                    let bw = max(e.item.duration * pps, 2)
                    let by = rulerH + Double(e.displayLane) * ls
                    return pos.x >= bx && pos.x <= bx + bw && pos.y >= by && pos.y <= by + bh
                        && e.isUnmasked(atX: pos.x, pixelsPerSecond: pps)
                }) else { return event }
                let item = entry.item

                hs.panScrollAccumulator -= Float(wheelDelta * 0.1)
                let steps = Int(hs.panScrollAccumulator.rounded())
                if steps != 0 {
                    hs.panScrollAccumulator -= Float(steps)
                    let newGesture = opensNewValueGesture(event)
                    DispatchQueue.main.async {
                        if newGesture { vm.pushUndo() }
                        if !vm.selectedIDs.contains(item.id) {
                            vm.select(item.id, additive: false)
                        }
                        vm.adjustPanSelected(Float(FineAdjust.scaled(Double(steps) * 0.1, fine: fine)), fine: fine)
                    }
                }
                return nil
            }

            // MARK: Send scroll (deltaY over the knob column under the cursor, the aux tool)
            // An alternative to the drag: each notch ≈ 1 dB of send towards that aux, applied to the
            // whole selection overlapping the aux (like the drag). ⇧ = fine (a tenth of a dB a notch).
            if vm.activeTool == .toolAux {
                guard let hit = self.sendRowHit(at: pos) else { return event }
                let fine = flags.contains(.shift)
                hs.sendScrollAccumulator -= Float(Self.valueWheelDelta(event, fine: fine) * 0.1)
                let steps = Int(hs.sendScrollAccumulator.rounded())
                if steps != 0 {
                    hs.sendScrollAccumulator -= Float(steps)
                    let newGesture = opensNewValueGesture(event)
                    DispatchQueue.main.async {
                        if newGesture { vm.pushUndo() }
                        if !vm.selectedIDs.contains(hit.clipID) {
                            vm.select(hit.clipID, additive: false)
                        }
                        vm.sendToolFocus = SendFocus(objectID: hit.clipID, auxID: hit.auxID)
                        vm.adjustSendLevelSelected(toAux: hit.auxID,
                                                   deltaDb: Float(FineAdjust.scaled(Double(steps), fine: fine)))
                    }
                }
                return nil
            }

            // MARK: Vertical lane snap (D6 of plan_vertical_lane_snap.md). Once a lane's block
            // passes 70 % of the available height, plain vertical scrolling snaps lane to lane
            // instead of scrolling continuously — placed LAST, after ⌘-zoom, ⌥-curve and the
            // three tools above, which all keep priority (a Volume-tool wheel over a block stays
            // a volume wheel even in this mode).
            if flags.intersection(Self.heldModifiers).isEmpty, self.verticalSnapActive {
                let dx = event.scrollingDeltaX
                let dy = event.scrollingDeltaY
                let hasPhase = !event.phase.isEmpty || !event.momentumPhase.isEmpty
                let now = ProcessInfo.processInfo.systemUptime

                // Rearming: a new trackpad gesture (.began) or, failing a phase (a mouse), an
                // idle gap — the same rule ⌘-zoom's own axis lock uses, just above.
                let newGesture = event.phase.contains(.began)
                              || (!hasPhase && now - hs.vSnapLastEventTime > 0.4)
                if newGesture {
                    hs.vSnapAxis = nil
                    hs.vSnapAccumX = 0
                    hs.vSnapAccumY = 0
                    hs.vSnapStepAccum = 0
                    hs.vSnapStepped = false
                    hs.vSnapWheelTargetLane = nil
                }
                hs.vSnapLastEventTime = now

                // Axis lock, decided once for the whole gesture. A trackpad gets the 3 pt dead
                // zone ⌘-zoom uses (a diagonal swipe's first few events are ambiguous). A WHEEL's
                // notch already IS the unit — a mouse wheel is single-axis by construction, and
                // holding it to the trackpad's dead zone would EAT real notches deciding the
                // axis, which a continuous zoom can shrug off but a discrete lane count cannot
                // (found by `tools/scenario_vertical_snap.py`: 3 notches landed only 1 lane).
                if hs.vSnapAxis == nil {
                    if event.hasPreciseScrollingDeltas {
                        hs.vSnapAccumX += dx
                        hs.vSnapAccumY += dy
                        let ax = abs(hs.vSnapAccumX), ay = abs(hs.vSnapAccumY)
                        guard max(ax, ay) >= 3 else { return nil }
                        hs.vSnapAxis = ax >= ay ? .horizontal : .vertical
                    } else {
                        guard dx != 0 || dy != 0 else { return event }
                        hs.vSnapAxis = abs(dx) >= abs(dy) ? .horizontal : .vertical
                    }
                }
                // Horizontal-dominant: NSScrollView's own predominant-axis scrolling keeps y
                // still — let it through untouched for the whole gesture.
                guard hs.vSnapAxis == .vertical else { return event }

                if event.hasPreciseScrollingDeltas {
                    // Trackpad / Magic Mouse: ONE lane per gesture, fired as soon as the
                    // threshold is crossed — everything after it, momentum included, is swallowed.
                    guard !hs.vSnapStepped else { return nil }
                    hs.vSnapStepAccum += Double(dy)
                    if abs(hs.vSnapStepAccum) >= VerticalLaneSnap.trackpadStepThreshold {
                        hs.vSnapStepped = true
                        // AppKit: a positive Y reveals what is ABOVE → the previous lane.
                        let direction = dy > 0 ? -1 : 1
                        DispatchQueue.main.async { self.stepFramedLane(by: direction) }
                    }
                    return nil
                } else {
                    // Wheel: ONE lane per notch, accumulating onto the step animation's own
                    // running target so a fast spin keeps advancing instead of losing notches to
                    // an animation still in flight.
                    guard dy != 0 else { return event }
                    let direction = dy > 0 ? -1 : 1
                    DispatchQueue.main.async {
                        let base = hs.vSnapWheelTargetLane ?? self.currentFramedLane()
                        guard let next = self.neighbourLane(of: base, direction: direction) else { return }
                        hs.vSnapWheelTargetLane = next
                        self.frameLane(next, animated: true)
                    }
                    return nil
                }
            }

            return event
        }
    }

    /// A trackpad pinch = horizontal zoom, by the SAME path as ⇧wheel and the pills:
    /// multiplicative notches on `applyZoom`, inside a session held open from the first to the
    /// last event (hence ONE anchor for the whole gesture).
    ///
    /// It used to be a SwiftUI `MagnificationGesture`, whose value is CUMULATIVE from the start of
    /// the gesture. So the starting zoom had to be remembered and `base × factor` recomputed on
    /// every event — and above all that computation had to be redone in `onEnded`, whose final
    /// value is not reliable on a trackpad: it went back to 1, and the zoom jumped at once to its
    /// starting value at the end of the pinch. `NSEvent.magnification` is a DELTA per event:
    /// nothing left to remember, and the end of the gesture merely closes the session.
    func registerMagnifyMonitor() {
        let vm = viewModel
        let hs = hoverState

        magnifyMonitor = NSEvent.addLocalMonitorForEvents(matching: .magnify) { event in
            if event.window is ExtensionCanvasPanel { return event }   // the canvas has its own pinch
            if event.window is VideoPreviewPanel { return event }   // nothing to pinch in a picture
            if event.window is MidiMappingNSWindow { return event } // nor in a list of mappings
            if event.window is MidiEditorNSWindow { return event }  // its own pinch
            // The anti-reentrance guard (step 4): no pinch-zoom while a project load owns the model.
            if vm.isLoadingProject { return event }
            // Like the wheel: only a pinch over the timeline zooms it.
            guard hs.position != nil else { return event }

            if event.phase.contains(.began) {
                DispatchQueue.main.async { vm.beginHorizontalZoomDrag?() }
            }
            if event.magnification != 0 {
                let mult = 1 + Double(event.magnification)
                DispatchQueue.main.async { vm.applyHorizontalZoom?(vm.pixelsPerSecond * mult) }
            }
            if !event.phase.intersection([.ended, .cancelled]).isEmpty {
                DispatchQueue.main.async { vm.endHorizontalZoomDrag?() }
            }
            return nil
        }
    }

    /// Text is being typed somewhere in the app: the keys belong to it, and the monitor has to let
    /// them through untouched. Three worlds to ask:
    ///  - AppKit: our SwiftUI fields and the plugins' native Cocoa views (an NSTextField
    ///    delegates its typing to its field editor, which is an NSTextView);
    ///  - JUCE: a JUCE plugin's GUI is a single NSView, and no native field has focus in it —
    ///    the engine has to be asked which JUCE component holds it (@see isEditingTextInPluginEditor).
    ///    Without that test, typing a preset's name in an AU triggered the tool shortcuts;
    ///  - OUT OF PROCESS: the key window may be ours only by its frame (@see
    ///    isSystemPanelKey).
    func isTextInputActive() -> Bool {
        guard let key = NSApp.keyWindow else {
            return viewModel.engine?.isEditingTextInPluginEditor() ?? false
        }
        if key.firstResponder is NSTextView { return true }
        if Self.isSystemPanelKey(key) { return true }
        return viewModel.engine?.isEditingTextInPluginEditor() ?? false
    }

    /// True if the key window is a SYSTEM panel whose content lives in ANOTHER process — 'Save
    /// As…', 'Open…', share sheets: their inside is an `NSRemoteView`, a mere porthole onto a UI
    /// that is not ours.
    ///
    /// The field editor test can see NOTHING there: the 'Name' field does not exist in our memory
    /// space, so `firstResponder` stays the panel itself and never an NSTextView.
    /// Our monitor, on the other hand, sees the event first — ⌘C/⌘V/⌘X while one was naming a
    /// file therefore applied to the session's OBJECTS instead of the name being edited
    /// (and ⌘A, ⌘Z and Delete with them).
    ///
    /// NB: the panel is out of process even outside the sandbox — checked by inspecting its
    /// `contentView`, which is an `NSRemoteView` from its creation.
    static func isSystemPanelKey(_ window: NSWindow) -> Bool {
        if window is NSSavePanel { return true }          // NSOpenPanel inherits from it
        guard let remoteClass = NSClassFromString("NSRemoteView"),
              let content = window.contentView else { return false }
        // A short sweep: the remote view is the panel's content, or just under it.
        return content.isKind(of: remoteClass)
            || content.subviews.contains { $0.isKind(of: remoteClass) }
    }

    func registerKeyMonitor() {
        let vm = viewModel
        let isTextInput = isTextInputActive
        let togglePlayback = onTogglePlayback
        let togglePause = onTogglePause
        let toggleRecord = onToggleRecord
        let returnToZero = onReturnToZero
        // Synchronous tracking of the physically held 's' key: it arms the solo chords
        // (s+Return, s+N, s+⌫). It lives in the monitor's closure (the same thread as the
        // events) → readable with no latency by the switch's other cases.
        let chord = SoloChordState()
        // Holding a key → the cheat sheet (see ShortcutCheatsheet). The same lifetime as the
        // solo chord: the monitor's closure.
        let cheat = CheatsheetHold()

        // ⌘-Tab: the app loses focus while ⌘ is DOWN, and its release goes to the next
        // application — the monitor below is LOCAL, it never sees it. So ⌘ stayed 'held' on the
        // way back (an inverted snap, an armed cheat sheet), and likewise for the tool key or the
        // solo 's' held at the moment of the switch. The rule: with no focus, no key is held any
        // more; on coming back, we reread the keyboard's real state.
        let center = NotificationCenter.default
        focusObservers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification,
                               object: nil, queue: .main) { _ in
                cheat.schedule(nil, in: vm)
                chord.keyCode = nil
                chord.fKeyCode = nil
                chord.digit = nil
                MainActor.assumeIsolated {
                    vm.cmdKeyHeld = false
                    vm.optKeyHeld = false
                    vm.soloKeyHeld = false
                    // The computer keyboard's notes: their keyUp goes to the next application too.
                    vm.allNotesOff()
                    // The same for the user's keys (a momentary mapping must never stay engaged).
                    vm.releaseAllControlKeys()
                    // ⌘-Tab away in the middle of holding 's' lifts the temporary solo, exactly as
                    // a plain release would — the rule stated above (no other owner exists any
                    // more for a temporary layer) now holds with NO exception.
                    vm.endHeldSolo()
                    if vm.heldToolKeyCode != nil {
                        vm.heldToolKeyCode = nil
                        if !vm.isToolPermanent {
                            vm.activeTool = .toolSelection
                            vm.isToolPermanent = true
                        }
                    }
                }
            },
            center.addObserver(forName: NSApplication.didBecomeActiveNotification,
                               object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    vm.cmdKeyHeld = NSEvent.modifierFlags.contains(.command)
                    vm.optKeyHeld = NSEvent.modifierFlags.contains(.option)
                }
            }
        ]

        // The body of keyDown, taken out of the monitor so as to be callable by TWO paths:
        //  - the monitor below, when a window of ours has keyboard focus;
        //  - the end-of-chain relay of a plugin window (@see setPluginKeyFallback),
        //    for the keys the plugin did NOT consume.
        let handleKeyDown: (NSEvent) -> NSEvent? = { event in
            // The anti-reentrance guard (step 4): a project load owns the model for its whole
            // duration — letting the key through untouched rather than swallowing it, so a
            // keystroke meant for nothing in particular (Cmd+Z on an empty-looking timeline, say)
            // does not read as consumed either.
            if vm.isLoadingProject { return event }
            if isTextInput() { return event }
            // Let a LEFT-HAND PANEL or a value box handle its own keys when it holds the claim.
            // This monitor runs inside `NSApp.sendEvent`, ahead of the responder chain, so a
            // focused SwiftUI view's `.onKeyPress` would never see the key unless it is let
            // through here (@see `KeyboardClaim`).
            if KeyboardClaim.shared.owns(event) { return event }
            // A keystroke (outside auto-repeat) cancels the hold under way: the modifiers' cheat
            // sheet must not open behind a ⌘Z. The TOOL keys then restart their own hold, below.
            //
            if !event.isARepeat { cheat.schedule(nil, in: vm) }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            switch event.keyCode {
            case 49:  // Space
                // No chord here any more, deliberately: space is ALWAYS play/stop, even with 's'
                // held. Solo only FILTERS what is heard — it does not get a say over the transport.
                // (There used to be a s+space "audition" that seeked to the selection and stopped
                // at its end; removed on purpose — @see EditViewModel+Solo's header comment. Do not
                // reintroduce a chord here.)
                // ⌥space = pause / resume IN THE SAME PLACE (bare space, for its part, goes back to the cursor).
                // (⇧space until 22 October 2026: ⇧ is the fine adjustment of every value now.)
                if flags.contains(.option) {
                    DispatchQueue.main.async { togglePause() }
                    return nil
                }
                DispatchQueue.main.async { togglePlayback() }
                return nil
            case 51, 117:  // Backspace / Forward Delete
                // s + ⌫: turns every toggled solo off (like Esc).
                if chord.keyCode != nil {
                    DispatchQueue.main.async { vm.clearAllSolo() }
                    return nil
                }
                // The SIGNAL VIEW holds the keyboard as soon as a card, or even its empty space,
                // has been clicked — and it keeps it until a click lands back in the timeline
                // (@see setPluginSelection). It comes first among the surfaces for that reason:
                // the claim is the most recent gesture, and nothing else can be true at the same
                // time. With the view holding it and no card chosen, ⌫ does NOTHING: a dead key
                // is the price of never deleting an OBJECT while the hand is plainly elsewhere.
                if vm.pluginSurfaceHasKeyboard {
                    DispatchQueue.main.async { vm.removeSelectedPlugins() }   // internal undo push
                }
                // The same claim for the SEND cards of the signal view (exclusive with the plugin cards'):
                // ⌫ takes the sends selected, in ONE undo step — and a dead key when none is chosen.
                else if vm.sendSurfaceHasKeyboard {
                    DispatchQueue.main.async { vm.removeSelectedSends() }     // internal undo push
                }
                // A « Tempo » band: the points taken, or the change of signature, never an object.
                else if vm.tempoHasKeyboard {
                    DispatchQueue.main.async { vm.deleteTempoPick() }         // internal undo push
                }
                // An AUTOMATION band: points selected ⇒ ⌫ takes the points, not the object. Its
                // place relative to the MIDI branch below is never arbitrated in practice — the
                // two selections are held exclusive by `setAutomationPointSelection`, so both can
                // never be non-empty at once — but it has to be WRITTEN somewhere all the same,
                // and here beside its neighbour is where one will look.
                // `automationSurfaceHasKeyboard` and not the point set: a selection lying on
                // automation rows SWALLOWS ⌫ even when it holds no point. Letting it fall through
                // would hand those lanes to the object deletion, which resolves a display lane
                // back to a base lane — and the base lane of a row inside a band is the band's
                // OWNER. An empty passage would delete the object it belongs to.
                else if vm.automationSurfaceHasKeyboard {
                    DispatchQueue.main.async { vm.deleteSelectedAutomationPoints() }  // internal undo push
                }
                // The band under the notes: ⌫ takes the points of the passage traced, and is swallowed with none.
                else if vm.midiExpressionHasKeyboard {
                    DispatchQueue.main.async { vm.deleteSelectedMidiExpression() }  // internal undo push
                }
                // The notes' curves: ⌫ takes the points selected, never a note, and is swallowed with none.
                else if vm.midiCurvesHaveKeyboard {
                    DispatchQueue.main.async { vm.deleteSelectedMidiCurvePoints() }  // internal undo push
                }
                // The piano roll: if notes are selected, we delete them (NOT the clip).
                // That is the 'we are in the piano roll' signal on the keyboard's side.
                else if vm.midiNotesHaveKeyboard {
                    DispatchQueue.main.async { vm.deleteSelectedMidiNotes() }  // internal undo push
                } else if vm.focusedMidiEditorClipID != nil {
                    // The detached editor has the keys, with nothing taken in it: never the clip it shows.
                    return nil
                } else if !vm.selectedAnnotations.isEmpty && !vm.zoneOwnsDeleteKey {
                    // Markers, regions, comments: ⌫ takes the ANNOTATIONS and nothing else — all of
                    // them, in ONE undo. It can afford to come first because the selection is
                    // exclusive — selecting one clears the objects, and selecting an object clears
                    // them (@see selectedIDs) — with ONE exception: comments and objects can be
                    // held together (a ⇧ / ⌘ click adds them, @see withMixedSelection).
                    // What it does with each kind of selection is ONE function, which the command
                    // API runs too (@see performDeleteKeyOnAnnotations).
                    let option = flags.contains(.option)
                    DispatchQueue.main.async { vm.performDeleteKeyOnAnnotations(option: option) }  // internal undo push
                } else if !vm.liveSelectedCrossfades.isEmpty {
                    // Selected CROSSFADES: ⌫ takes the zones, not their objects. Each pair comes
                    // back onto the middle of its zone and each loses its fade — the two are cut
                    // clean at the point where they were handing over. The objects selected WITH
                    // them (⌘ / ⇧, the mix) are deleted in the same undo.
                    DispatchQueue.main.async { vm.deleteSelectedCrossfadesAndObjects() }
                } else if vm.timeSelection != nil {
                    // ⌥ = RIPPLE: the passage goes AND the time it took goes with it, the scope
                    // closing up behind. Bounded by the container — inside a group, only that
                    // group's objects move (@see EditViewModel+Ripple).
                    if flags.contains(.option) {
                        DispatchQueue.main.async { vm.rippleDeleteTimeSelection() }  // internal undo push
                    } else {
                        DispatchQueue.main.async { vm.deleteTimeSelection() }  // internal undo push
                    }
                } else if flags.contains(.option), !vm.selectedIDs.isEmpty {
                    // ⌥ + a selection of OBJECTS, no range traced: the same ripple, the objects'
                    // own spans standing in for the passage. ⌥ wins over the tools below — the
                    // modifier is an explicit demand, whereas resetting a volume is what the BARE
                    // ⌫ means.
                    DispatchQueue.main.async { vm.rippleDeleteSelectedObjects() }  // internal undo push
                } else if vm.activeTool == .toolVolume {
                    DispatchQueue.main.async { vm.edit { vm.resetVolumeSelected() } }
                } else if vm.activeTool == .toolPan {
                    DispatchQueue.main.async { vm.edit { vm.resetPanSelected() } }
                } else if vm.activeTool == .toolAux {
                    // The Send tool: ⌫ puts every send of the selected objects back to -∞ (the objects stay).
                    DispatchQueue.main.async { vm.resetSelectedObjectsSends() }   // internal undo push
                } else {
                    DispatchQueue.main.async { vm.edit { vm.removeSelected() } }
                }
            case 53:  // Escape
                // The HELD-KEY chords come first, ahead of every other branch of Esc: holding a key
                // while pressing Esc is an explicit combination, whereas the branches below answer a
                // bare Esc by what the app happens to be in the middle of. In particular the
                // cancellation of a consolidated object's edit rolls back, which is not something to
                // do by the side of a chord meant for the solo or the plugin windows.
                // 's' held + Esc = leaves the solo and does NOTHING else (like s + ⌫: no selection
                // reset, no tool reset, no plugin window closed). A chord only fires on the first
                // press, never on key repeat. (f + Esc moved to f + H on 12 December 2026: a bare Esc
                // now CLOSES the plugin windows, so the same key held with F must not mean 'hide'.)
                if chord.keyCode != nil {
                    if !event.isARepeat { DispatchQueue.main.async { vm.clearAllSolo() } }
                    return nil
                }
                // "Choose object" armed (the Sidechain strip): Esc leaves THAT mode and nothing else.
                if vm.routePick != nil {
                    DispatchQueue.main.async { vm.endRoutePick() }
                    return nil
                }
                // An open consolidated object → Esc = cancel with a rollback (a design decision),
                // with priority over resetting the selection/tool.
                if vm.isEditingConsolidate {
                    DispatchQueue.main.async { vm.askThenCancelConsolidateEdit() }
                    return nil
                }
                // The detached MIDI editor has the keys: Esc lets go of what is taken in it, and of nothing else.
                // Plugin windows in the way go first, as everywhere.
                if !vm.isAnyPluginWindowOpen, vm.escapeMidiEditor() { return nil }
                // Read NOW: a panel in front closes itself on the very same key, and the deferred call would then
                // find no window, hence deselect the object as well.
                let windowsOpen = vm.isAnyPluginWindowOpen
                DispatchQueue.main.async { vm.performBareEscape(windowsOpen: windowsOpen) }
                // An image effect's panel leaves its closing to the line above, which knows the solo and the locks.
                if VideoEffectEditorWindow.owns(event.window) { return nil }
            case 36, 76:  // Return / numpad Enter
                // 's' held → freezes into the committed solo what one is hearing temporarily (the starting
                // selection plus click adjustments). Nothing to clear first: the two layers add up, so
                // committing does not change the sound.
                if chord.keyCode != nil {
                    DispatchQueue.main.async { vm.toggleSoloForCurrentSelection() }
                    return nil
                }
                // The Cut tool active (C held or locked): Return cuts AT THE CARET (the black cursor)
                // — the object selection, otherwise the range's lanes, otherwise the caret's lane.
                if vm.activeTool == .toolCut {
                    DispatchQueue.main.async { vm.splitAtCaret() }
                    return nil
                }
                // The 'assign stem' tool active (a digit held OR locked with ⇧):
                // Return assigns the whole selection to that stem (instead of returning to zero).
                if vm.activeTool == .toolStemAssign, let n = vm.stemAssignIndex,
                   n >= 1, n <= vm.stems.count, !vm.selectedIDs.isEmpty {
                    let stemID = vm.stems[n - 1].id
                    DispatchQueue.main.async { vm.edit { vm.assignStemSelected(stemID: stemID) } }
                    return nil
                }
                DispatchQueue.main.async { returnToZero() }
                return nil
            case 115:  // Home
                DispatchQueue.main.async { returnToZero() }
                return nil
            // ← / → no longer move the playhead (± 1 s, ⌘ = start/end) and no longer serve pan
            // (moved to ↑/↓, like the knob and the inspector). The keys are still swallowed
            // (no beep and no stray scrolling).
            case 123, 124:  // ← / →
                return nil
            case 125:  // ↓
                // The piano roll: notes selected → transposition. ↓ = a semitone (⇧ too: a semitone is
                // already the finest step), ⌘↓ = an octave (the visible window follows the octave
                // shift). ⇧ was the octave until 22 October 2026: ⇧ is the fine adjustment now, and
                // ⌘ the big step, of every arrow.
                if vm.midiNotesHaveKeyboard {
                    DispatchQueue.main.async {
                        if flags.contains(.command) { vm.shiftSelectedMidiNotesByOctave(-1) }
                        else { vm.transposeSelectedMidiNotes(bySemitones: -1) }
                    }
                    return nil
                }
                if vm.focusedMidiEditorClipID != nil { return nil }   // the detached editor has the arrows
                // Volume: ↓ = -1 dB, ⇧ = -0.5 dB (fine), ⌘ = -3 dB (big step).
                if vm.activeTool == .toolVolume {
                    let db = Self.volumeArrowStep(flags)
                    DispatchQueue.main.async { vm.edit { vm.adjustVolumeDB(-db) } }
                    return nil
                }
                // Pan: ↓ = to the left. Vertical like the knob, the wheel and the inspector's box —
                // pan is never set with ← / → any more. ⇧ = a hundredth with the tenth detent lifted,
                // ⌘ = half the range.
                if vm.activeTool == .toolPan {
                    let step = Self.panArrowStep(flags)
                    DispatchQueue.main.async { vm.edit { vm.adjustPanSelected(-step.delta, fine: step.fine) } }
                    return nil
                }
                // Bare ↓ with a TIME SELECTION — or with OBJECTS selected, whose frame is then
                // adopted: the passage slides one row down, the frame travels and the matter does
                // not (@see stepTimeSelectionLanes). THIS SERVES AUTOMATION TOO, and needs nothing
                // added for it: a curve's row IS a display lane, so the frame walks onto it, takes
                // what it holds and walks off again (@see EditViewModel+AutomationZone). There was
                // briefly a second branch here for a selection of its own, and two frames answering
                // one key differently is worse than either. Last of the branches, so the tools and the
                // piano roll keep the key they already had; with a modifier it is left alone,
                // since ⇧ and ⌥ are where extending and the other readings will go.
                //
                // "BARE" IS NOT `flags.isEmpty` FOR AN ARROW. macOS stamps every arrow key with
                // .function AND .numericPad (0xA00000), so `isEmpty` is never true and the key fell
                // through every branch — AppKit then BEEPS, the same symptom as the ⌥+letter trap.
                // What is asked here is that no modifier one HOLDS is down.
                if vm.timeSelection != nil || !vm.selectedIDs.isEmpty || !vm.selectedCommentIDs.isEmpty,
                   flags.intersection(Self.heldModifiers).isEmpty {
                    DispatchQueue.main.async { vm.stepTimeSelectionLanes(by: 1) }
                    return nil
                }
                // Nothing selected at all, just a CARET laid by a click: the point of insertion is
                // what travels (@see stepCaretLane). Below the branch above, which keeps its
                // priority: a traced range and an object selection are still read first.
                if vm.caretLane != nil, flags.intersection(Self.heldModifiers).isEmpty {
                    DispatchQueue.main.async { vm.stepCaretLane(by: 1) }
                    return nil
                }
            case 126:  // ↑
                if vm.midiNotesHaveKeyboard {
                    DispatchQueue.main.async {
                        if flags.contains(.command) { vm.shiftSelectedMidiNotesByOctave(1) }
                        else { vm.transposeSelectedMidiNotes(bySemitones: 1) }
                    }
                    return nil
                }
                if vm.focusedMidiEditorClipID != nil { return nil }
                if vm.activeTool == .toolVolume {
                    let db = Self.volumeArrowStep(flags)
                    DispatchQueue.main.async { vm.edit { vm.adjustVolumeDB(db) } }
                    return nil
                }
                if vm.activeTool == .toolPan {   // ↑ = to the right
                    let step = Self.panArrowStep(flags)
                    DispatchQueue.main.async { vm.edit { vm.adjustPanSelected(step.delta, fine: step.fine) } }
                    return nil
                }
                // @see the ↓ branch, both for the modifier reading and for why the automation
                // band is served first.
                if vm.timeSelection != nil || !vm.selectedIDs.isEmpty || !vm.selectedCommentIDs.isEmpty,
                   flags.intersection(Self.heldModifiers).isEmpty {  // one row up
                    DispatchQueue.main.async { vm.stepTimeSelectionLanes(by: -1) }
                    return nil
                }
                // @see the ↓ branch: with nothing selected, the caret alone travels.
                if vm.caretLane != nil, flags.intersection(Self.heldModifiers).isEmpty {
                    DispatchQueue.main.async { vm.stepCaretLane(by: -1) }
                    return nil
                }
            case 18, 19, 20, 21, 22, 23, 25, 26, 28,   // the digit row (the top of the keyboard)
                 83, 84, 85, 86, 87, 88, 89, 91, 92:   // the numeric keypad
                // Stem assignment: the digit N (1 = Main, 2 = the 2nd stem…) becomes the active
                // tool. We identify the key by its PHYSICAL KEYCODE, not by the character, so as
                // to stay independent of the keyboard layout (AZERTY: the digits need ⇧;
                // QWERTY: ⇧+2 gives '@'). The tool is ALWAYS temporary (a plain hold, released
                // on keyUp by the heldToolKeyCode mechanism): the
                // ⇧ lock ('⇧+3 to stay in stem 3 mode') was removed — useless, and it
                // conflicted with editing numeric values.
                guard !flags.contains(.command), !flags.contains(.option),
                      let n = Self.stemDigit(forKeyCode: event.keyCode)
                else { return event }
                guard n <= vm.stems.count else { return nil }   // no stem N → we swallow it (no beep)
                // 's' held → stem N is heard too, for as long as 's' is held (combinable: s+2+3+4). It takes priority over
                // stem assignment while 's' is down. The stem is ADDED to what is currently heard
                // (the temporary layer included): nothing has to be cleared any more.
                if chord.keyCode != nil {
                    if !event.isARepeat {
                        let stemID = vm.stems[n - 1].id
                        DispatchQueue.main.async { vm.toggleHeldStemSolo(stemID) }
                    }
                    return nil
                }
                // The digit is physically down: N + S (below, in the 's' case) toggles stem N's solo.
                chord.digit = (event.keyCode, n)
                if !event.isARepeat {
                    DispatchQueue.main.async {
                        vm.stemAssignIndex = n
                        vm.activeTool = .toolStemAssign
                        vm.isToolPermanent = false
                        vm.heldToolKeyCode = event.keyCode
                    }
                    cheat.schedule(.tool(.toolStemAssign), in: vm)
                }
                return nil
            default:
                // A LETTER is read without its modifiers, punctuation with them. ⌥ composes: on
                // most layouts ⌥C gives "ç", so reading `characters` loses every ⌥+letter
                // shortcut — the key falls through unconsumed and AppKit BEEPS, which is how the
                // Cut tool became unreachable while ⌥ was held, i.e. exactly the ripple gesture.
                // `charactersIgnoringModifiers` gives the letter back, but it also undoes ⇧ —
                // and ⇧ is what MAKES "<" and ">" on most layouts. Hence the split: letters
                // ignore the modifiers, everything else keeps them.
                let ignoring = event.charactersIgnoringModifiers?.lowercased()
                let typedKey = (ignoring?.count == 1 && ignoring!.first!.isLetter)
                             ? ignoring
                             : (event.characters?.lowercased() ?? ignoring)
                switch typedKey {
                case "z":
                    if flags.contains(.command),
                       !(NSApp.keyWindow?.firstResponder is NSTextView) {
                        DispatchQueue.main.async { vm.performUndoShortcut(redo: flags.contains(.shift)) }
                        return nil
                    }
                case "a":
                    if flags.contains(.command) {
                        DispatchQueue.main.async { vm.performSelectAllShortcut() }
                        return nil
                    }
                    // 'A' (without ⌘) = the Aux tool (formerly 'S'). ⇧ locks the tool.
                    guard !event.isARepeat else { return nil }
                    let permanent = flags.contains(.shift)
                    DispatchQueue.main.async {
                        vm.activeTool = .toolAux
                        vm.isToolPermanent = permanent
                        vm.heldToolKeyCode = permanent ? nil : event.keyCode
                    }
                    cheat.schedule(.tool(.toolAux), in: vm)
                    return nil
                case "d":
                    // ⌥⌘D over a time selection: the zone doubled, what follows pushed further
                    // (@see duplicateTimeSelectionInserting). Without a zone, the selected objects the same way.
                    // Where ⌘D serves something else (cards, notes, expressions), ⌥ is ignored.
                    if flags.contains(.command), flags.contains(.option), !vm.pluginSurfaceHasKeyboard,
                       !vm.sendSurfaceHasKeyboard,
                       vm.timeSelection != nil || (!vm.midiExpressionHasKeyboard && !vm.midiCurvesHaveKeyboard && !vm.midiNotesHaveKeyboard) {
                        DispatchQueue.main.async { vm.duplicateSelectedInserting() }  // internal undo step
                        return nil
                    }
                    if flags.contains(.command) {
                        DispatchQueue.main.async { vm.performDuplicateShortcut() }
                        return nil
                    }
                case "g":
                    if flags.contains(.command) {
                        if KeyboardClaim.shared.owner == .inputs {
                            DispatchQueue.main.async { vm.groupSelectedInputs() }
                        } else if let sel = vm.timeSelection {
                            DispatchQueue.main.async { vm.createGroupFromTimeSelection(sel) }
                        } else if !vm.selectedIDs.isEmpty {
                            DispatchQueue.main.async { vm.createGroupFromSelection(vm.selectedIDs) }
                        }
                        return nil
                    }
                // 'N' no longer toggles snapping (it is driven from the transport bar).
                // Cmd+N (New project) and Cmd+O (Open) are handled by the File menu.
                //
                // Bare J / K no longer do anything (an old 'shuttle' transport nobody ever
                // asked for: J = -1 s, K = stop and back to zero, L = +1 s). Moving the
                // playhead stays on ← / → (± 1 s, ⌘ = start/end) and Return/Home.
                //
                // L: the TRANSPORT's loop. Bare, it turns it on / off — exactly the transport
                // bar's button; with ⌘, it first sets the region on the selection (the time
                // range, otherwise the span of the selected objects) and arms it.
                case "l":
                    if flags.contains(.command) {
                        DispatchQueue.main.async { vm.setLoopRegionFromSelection() }
                        return nil
                    }
                    if flags.isDisjoint(with: [.option, .control, .shift]) {
                        DispatchQueue.main.async { vm.toggleLoopMode() }
                        return nil
                    }
                case "x":
                    if flags.contains(.command) {
                        DispatchQueue.main.async { vm.performCutShortcut() }
                        return nil
                    }
                case "c":
                    if flags.contains(.command) {
                        DispatchQueue.main.async { vm.performCopyShortcut() }
                        return nil
                    }
                    guard !event.isARepeat else { return nil }
                    let permanent = flags.contains(.shift)
                    DispatchQueue.main.async {
                        vm.activeTool = .toolCut
                        vm.isToolPermanent = permanent
                        vm.heldToolKeyCode = permanent ? nil : event.keyCode
                    }
                    cheat.schedule(.tool(.toolCut), in: vm)
                    return nil
                    // Cmd+S (Save) / Cmd+Shift+S (Save As) are handled by the File menu.
                case "r":
                    // ⌘⇧R: record / stop (⌘⌥R, the provisional one, is gone). Tested BEFORE the ⌘-only branch
                    // below, which would take it for a rename: ⌘R stays "rename", ⌥R the vertical zoom.
                    if flags.contains([.command, .shift]) && !flags.contains(.option) {
                        guard !event.isARepeat else { return nil }
                        DispatchQueue.main.async { toggleRecord() }
                        return nil
                    }
                    if flags.contains(.command) {
                        // Contextual (plan_synoptic_rework B.9; @see RenameShortcutRoute): the signal view
                        // holding the keyboard on ONE FX link bin renames the bin; a stem's popover open
                        // renames the stem; the Inputs list holding the keyboard renames its one selected
                        // row (or nothing); otherwise the object / marker as before.
                        DispatchQueue.main.async { vm.performRenameShortcut() }
                        return nil
                    }
                    if !flags.contains(.command) {
                        // The detached MIDI editor zooms itself while it has the keys (I-MID-43).
                        if vm.focusedMidiEditorClipID != nil, let zoom = vm.midiEditorZoom {
                            DispatchQueue.main.async { zoom(!flags.contains(.option), 1 / 1.5) }
                            return nil
                        }
                        // ⌥R / ⌥T = the VERTICAL zoom (⇧R / ⇧T until 22 October 2026: ⇧ is fine now).
                        if flags.contains(.option) {
                            DispatchQueue.main.async { self.applyVerticalZoom(self.blockHeight / 1.5) }
                        } else {
                            DispatchQueue.main.async { self.applyZoom(vm.pixelsPerSecond / 1.5) }
                        }
                        return nil
                    }
                case "t":
                    if !flags.contains(.command) {
                        if vm.focusedMidiEditorClipID != nil, let zoom = vm.midiEditorZoom {
                            DispatchQueue.main.async { zoom(!flags.contains(.option), 1.5) }
                            return nil
                        }
                        if flags.contains(.option) {
                            DispatchQueue.main.async { self.applyVerticalZoom(self.blockHeight * 1.5) }
                        } else {
                            DispatchQueue.main.async { self.applyZoom(vm.pixelsPerSecond * 1.5) }
                        }
                        return nil
                    }
                case "v":
                    if flags.contains(.command) {
                        DispatchQueue.main.async { vm.performPasteShortcut() }   // @see EditViewModel+EditMenu
                        return nil
                    }
                    guard !event.isARepeat else { return nil }
                    let permanent = flags.contains(.shift)
                    DispatchQueue.main.async {
                        vm.activeTool = .toolVolume
                        vm.isToolPermanent = permanent
                        vm.heldToolKeyCode = permanent ? nil : event.keyCode
                    }
                    cheat.schedule(.tool(.toolVolume), in: vm)
                    return nil
                case "h":
                    // F held + H (Hide) = hides / shows every plugin editor and does NOTHING else.
                    if chord.fKeyCode != nil, !flags.contains(.command), !flags.contains(.option) {
                        if !event.isARepeat { DispatchQueue.main.async { vm.togglePluginEditorsVisibility() } }
                        return nil
                    }
                case "f":
                    // 'F' = the FX tool: hovering an object shows its plugins (@see FXStripLayout).
                    if flags.contains(.command) || flags.contains(.option) { break }
                    chord.fKeyCode = event.keyCode   // F + H (see case "h")
                    guard !event.isARepeat else { return nil }
                    let permanent = flags.contains(.shift)
                    DispatchQueue.main.async {
                        vm.activeTool = .toolFX
                        vm.isToolPermanent = permanent
                        vm.heldToolKeyCode = permanent ? nil : event.keyCode
                    }
                    cheat.schedule(.tool(.toolFX), in: vm)
                    return nil
                case "p", "<", ">":
                    guard !event.isARepeat else { return nil }
                    let permanent = flags.contains(.shift)
                    DispatchQueue.main.async {
                        vm.activeTool = .toolPan
                        vm.isToolPermanent = permanent
                        vm.heldToolKeyCode = permanent ? nil : event.keyCode
                    }
                    cheat.schedule(.tool(.toolPan), in: vm)
                    return nil
                case "e":
                    // 'E' = the selection tool (announced by the tool palette and by Esc).
                    // ⇧ locks it, like the other tools; holding it shows its cheat sheet.
                    if flags.contains(.command) { break }
                    guard !event.isARepeat else { return nil }
                    let permanent = flags.contains(.shift)
                    DispatchQueue.main.async {
                        vm.activeTool = .toolSelection
                        vm.isToolPermanent = permanent
                        vm.heldToolKeyCode = permanent ? nil : event.keyCode
                    }
                    cheat.schedule(.tool(.toolSelection), in: vm)
                    return nil
                case "s":
                    // 'S' is no longer a tool shortcut: the Aux tool moved to 'A'.
                    if flags.contains(.command) { break }   // Cmd+S = Save (the menu)
                    // A stem digit N already held → N + S toggles stem N's CONFIRMED solo
                    // (s + N only holds it while 's' is down) and arms NOTHING else: no solo chord, no
                    // temporary solo (`beginHeldSolo`), no click-to-listen mode. The 's' keyUp then
                    // finds no chord to lift.
                    if let held = chord.digit, held.n <= vm.stems.count {
                        if !event.isARepeat {
                            let stemID = vm.stems[held.n - 1].id
                            DispatchQueue.main.async { vm.toggleStemSolo(stemID) }
                        }
                        return nil
                    }
                    // 's' held arms the solo chords (s+Return, s+N, s+⌫), independently of ⇧.
                    // The release is caught on keyUp by the same keyCode.
                    chord.keyCode = event.keyCode
                    // …and, on its own, it adds the selection to what is heard for the length of the hold
                    // (a temporary solo), while opening the 'click = come in / out of what is heard' mode.
                    if !event.isARepeat {
                        DispatchQueue.main.async {
                            vm.soloKeyHeld = true
                            vm.beginHeldSolo()
                        }
                    }
                    return nil
                case "m":
                    if !flags.contains(.command) {
                        // A stem digit held (or locked) → 'N + M' mutes that bus (the Main refuses, and says so).
                        // It takes priority over the Volume tool's item mute.
                        if vm.activeTool == .toolStemAssign, let n = vm.stemAssignIndex,
                           n >= 1, n <= vm.stems.count {
                            let stemID = vm.stems[n - 1].id
                            DispatchQueue.main.async { vm.toggleStemMute(stemID) }
                            return nil
                        }
                        if vm.activeTool == .toolVolume {
                            DispatchQueue.main.async { vm.edit { vm.toggleMuteSelected() } }
                        }
                    }
                default: break
                }
            }
            return event
        }

        // THE USER'S KEYS (docs/plan_midi_mapping.md 2.12, increment 8): served LAST — only for a key the app has just declined.
        // `afterApp` is what `handleKeyDown` answered: nil = the app took the key, nothing more to do. The `return event` it ends
        // on is NOT « nobody used this » (⌫, Esc, the arrows and `m` act asynchronously and fall through), which is why a
        // mapping on a key the app uses is in CONFLICT and absent from the route table (`AppShortcutCatalog`): such a key finds
        // no mapping here. The three early exits of `handleKeyDown` (a project loading, a text field, a claimant of the keyboard)
        // are asked again, since they answer `event` too. Shared by the monitor and by the plugin windows' relay.
        let serveUserKeys: (NSEvent, NSEvent?) -> NSEvent? = { event, afterApp in
            guard afterApp != nil, event.type == .keyDown else { return afterApp }
            if vm.isLoadingProject || isTextInput() || KeyboardClaim.shared.owns(event) { return afterApp }
            let served = vm.userKeyDown(keyCode: event.keyCode, modifiers: KeyModifiers(event.modifierFlags),
                                        isRepeat: event.isARepeat)
            if served.consumed {
                InputProbe.shared.noteUserKey(served.mappingIDs.first)
                return nil
            }
            // Then, last of all, the tools of the extensions (M-CTL-15).
            if vm.extensionToolKeyDown(keyCode: event.keyCode, modifiers: KeyModifiers(event.modifierFlags),
                                       isRepeat: event.isARepeat) { return nil }
            return afterApp
        }

        let monitorBody: (NSEvent) -> NSEvent? = { event in
            // THE COMPUTER KEYBOARD'S RELEASE comes before every early exit below: a note that was started must be
            // ended whatever window or sheet holds the keyboard by now (a plugin browser opened under a held key,
            // a script canvas…), otherwise it hangs. The note-off is read from the table filled at the press.
            if event.type == .keyUp, vm.computerKeyboardKeyUp(keyCode: event.keyCode) {
                InputProbe.shared.observe(event)
                return nil
            }
            // THE USER'S KEYS' RELEASE, for the same reason and in the same place: found by key code in the table of the keys
            // a mapping took, whatever window or sheet has the keyboard by now (a momentary mapping must never stay engaged).
            // The event is not consumed: nothing else was ever going to act on the release of a key the app does not use.
            if event.type == .keyUp { vm.userKeyUp(keyCode: event.keyCode) }
            // ⌘ appearing ends every note too: the key still down is about to be part of a shortcut, and its
            // release will be read as one.
            if event.type == .flagsChanged, event.modifierFlags.contains(.command) { vm.allNotesOff() }
            // A picture filling a screen takes a bare Esc first, ahead of the plugin windows, the text fields and
            // the timeline, when it hides the project or was the last thing clicked (@see VideoEscapeRule).
            if event.type == .keyDown, event.keyCode == 53,
               event.modifierFlags.intersection(Self.heldModifiers).isEmpty,
               VideoPreviewWindow.shared.consumesEscape(isRepeat: event.isARepeat, projectWindow: vm.titledWindow) {
                return nil
            }
            // A script canvas's window has its own keys (⌘Z walks ITS history, Space plays its audio):
            // this monitor is app-wide, and ⌘Z there would have undone the PROJECT.
            if event.window is ExtensionCanvasPanel { return event }
            // The « MIDI mapping » window's list owns ⌫ / ⌦ and the arrows: a ⌫ meant for a mapping must never delete the
            // OBJECTS selected in the project window (the other keys — space, the tools — go on serving the timeline,
            // as they do from a plugin window).
            if event.type == .keyDown, event.window is MidiMappingNSWindow,
               [51, 117, 123, 124, 125, 126].contains(event.keyCode) { return event }
            // The plugin browser is a modal sheet: its keys are its own (modifier changes still go
            // through, so that a ⌘ / ⌥ held across its opening is not left "held" in the view-model).
            if vm.pluginBrowserOpen && event.type != .flagsChanged { return event }
            InputProbe.shared.observe(event)   // what `input.*` sees (@see InputProbe) — a no-op at rest
            if event.type == .flagsChanged {
                let held = event.modifierFlags.contains(.command)
                let opt  = event.modifierFlags.contains(.option)
                DispatchQueue.main.async { vm.cmdKeyHeld = held; vm.optKeyHeld = opt }
                // Modifier(s) held → the list of the matching shortcuts. Any change of the
                // combination restarts the count (⌘ then ⌘⇧ = two lists).
                if isTextInput() {
                    cheat.schedule(nil, in: vm)
                } else {
                    let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
                    cheat.schedule(mods.isEmpty ? nil : .modifiers(mods.rawValue), in: vm)
                }
                return event
            }
            if event.type == .keyUp {
                cheat.schedule(nil, in: vm)
                if chord.keyCode == event.keyCode {
                    chord.keyCode = nil
                    // The end of the 's' hold → ALWAYS back to the previous listening, including in
                    // the middle of a playback: solo no longer pilots the transport, so there is no
                    // audition left to hand the temporary layer off to. This is (with Esc) the only
                    // gesture that lifts it.
                    DispatchQueue.main.async {
                        vm.soloKeyHeld = false   // it closes the 'click = listen' mode
                        vm.endHeldSolo()
                    }
                }
                if chord.fKeyCode == event.keyCode { chord.fKeyCode = nil }
                if chord.digit?.keyCode == event.keyCode { chord.digit = nil }
                if let held = vm.heldToolKeyCode, held == event.keyCode {
                    DispatchQueue.main.async { vm.releaseHeldTool(keyCode: held) }
                }
                return event
            }

            // MAPPING MODE WAITING FOR A KEY (plan 2.11, increment 8): with a function pending and the filter on keys, the key is
            // READ by the learning — a free one becomes the mapping, a taken one is refused with its reason, a bare Esc forgets
            // the function — and the app does NOT act on it. After the text fields and the claimants of the keyboard, and
            // ahead of the computer keyboard and the plugin windows: whatever window has the keyboard, the next key is the answer.
            // With nothing pending the keyboard keeps its behaviour.
            if event.type == .keyDown, vm.controlLearn.active, !vm.isLoadingProject, !isTextInput(),
               !KeyboardClaim.shared.owns(event),
               let learned = vm.learnKeyDown(keyCode: event.keyCode, modifiers: KeyModifiers(event.modifierFlags),
                                             isRepeat: event.isARepeat),
               learned.consumed {
                if !event.isARepeat { cheat.schedule(nil, in: vm) }
                return nil
            }
            // THE COMPUTER KEYBOARD (mode on): the note keys and `w` / `x` are taken HERE, before the plugin window
            // is served, because a plugin window in front is the usual place one plays from (a decision of the
            // plan, B2) — and ONLY those keys: everything else, ⇧ + letter included, follows the path it always
            // had. Our own text fields come first (`isTextInput` also asks a plugin editor whether it is editing
            // text), then the claimants of the keyboard; the plugin browser has already left above. Done inline,
            // with no `DispatchQueue.main.async`: a note's latency is the hand's, not a run-loop turn more.
            if event.type == .keyDown, vm.computerKeyboardOn, !vm.isLoadingProject, !isTextInput(),
               !KeyboardClaim.shared.owns(event) {
                let decision = vm.computerKeyboardKeyDown(
                    keyCode: event.keyCode, flags: event.modifierFlags.intersection(.deviceIndependentFlagsMask),
                    isRepeat: event.isARepeat)
                if decision != .passThrough {
                    if !event.isARepeat { cheat.schedule(nil, in: vm) }
                    return nil
                }
            }
            // A plugin window has keyboard focus: it serves the key FIRST, as in any host. There is
            // no way to guess from here whether the plugin is editing text — its GUI is an opaque
            // NSView handling `keyDown:` itself, with no AppKit or JUCE field to ask (that is the case
            // of the UADXs). So we let it have the key, and whatever it does not consume comes back to
            // us through `handleKeyDown` via the JUCE relay installed on the window. Typing in the
            // plugin no longer triggers a tool; a key the plugin ignores goes on driving the timeline.
            if vm.engine?.isPluginEditorWindowKey() == true {
                // The EDIT menu's keys (⌘Z ⇧⌘Z ⌘X ⌘C ⌘V ⌘A ⌘D) are menu key equivalents: AppKit offers them to the
                // main menu BEFORE the first responder's `keyDown:`, so a plugin that reads them in `keyDown:`
                // (Melodyne's ⌘A) never saw them — the timeline selected every object instead. They are handed
                // to the plugin window's own `sendEvent:` here, which goes straight to its first responder; what
                // the plugin declines comes back through the JUCE relay and reaches the menu last (below).
                if event.type == .keyDown, Self.isPluginFirstEditShortcut(event),
                   let window = NSApp.keyWindow {
                    window.sendEvent(event)
                    return nil
                }
                return event
            }
            return serveUserKeys(event, handleKeyDown(event))
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
            let passedThrough = monitorBody(event)
            InputProbe.shared.finishKey(event, consumed: passedThrough == nil)   // what `input.key` reports (a no-op at rest)
            // Below macOS 14 SwiftUI has no `.onKeyPress`: the key an event leaves alone here is
            // offered to the handlers of the focused views (@see KeyPressFallbackHub).
            if let passedThrough, passedThrough.type != .flagsChanged, Self.keyPressFallbackActive,
               KeyPressFallbackHub.shared.dispatch(passedThrough) {
                return nil
            }
            return passedThrough
        }

        // The end of the chain for plugin windows: what the plugin let through.
        vm.engine?.setPluginKeyFallback { event in
            if serveUserKeys(event, handleKeyDown(event)) == nil { return true }
            // An edit key the plugin declined (@see isPluginFirstEditShortcut): the menu has it, as it would
            // have with no plugin window in front.
            if Self.isPluginFirstEditShortcut(event) {
                return NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
            }
            return false
        }
    }

    /// The menu shortcuts a plugin window in front serves FIRST: the Edit menu's (⌘Z ⇧⌘Z ⌘X ⌘C ⌘V ⌘A ⌘D), which
    /// a plugin editor has a meaning for (its own undo, its notes' selection, its clipboard). The project's and
    /// the window's (⌘S ⌘N ⌘O ⌘T ⌘W ⌘E ⌘Q ⌃⇥ ⌘1…9) stay the app's whatever window is in front.
    static func isPluginFirstEditShortcut(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(heldModifiers)
        guard let ch = event.charactersIgnoringModifiers?.lowercased() else { return false }
        if mods == [.command] { return ["z", "x", "c", "v", "a", "d"].contains(ch) }
        if mods == [.command, .shift] { return ch == "z" }
        return false
    }

    /// The modifiers a hand actually HOLDS. It exists because `NSEvent.modifierFlags` carries more
    /// than that: an arrow key is stamped `.function` and `.numericPad` by macOS itself, a caps lock
    /// stays on — so "no modifier held" is this intersection being empty, never `flags.isEmpty`.
    static let heldModifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control]

    /// True when `.onKeyPress` is not the system's (macOS < 14), or when a DEBUG run forces the legacy
    /// paths (@see CompatPolicy). Never true on a recent system in Release.
    static var keyPressFallbackActive: Bool {
        if #available(macOS 14, *), !CompatPolicy.forceLegacy { return false }
        return true
    }

    /// The physical keyCode of a digit key → the digit 1…9 (0 unmapped: there is no stem 0).
    /// It covers the top row (layout-independent) and the numeric keypad.
    static func stemDigit(forKeyCode code: UInt16) -> Int? {
        switch code {
        case 18, 83: return 1
        case 19, 84: return 2
        case 20, 85: return 3
        case 21, 86: return 4
        case 23, 87: return 5
        case 22, 88: return 6
        case 26, 89: return 7
        case 28, 91: return 8
        case 25, 92: return 9
        default:     return nil
        }
    }

    func unregisterKeyMonitor() {
        if let m = keyMonitor        { NSEvent.removeMonitor(m); keyMonitor        = nil }
        if let m = scrollMonitor     { NSEvent.removeMonitor(m); scrollMonitor     = nil }
        if let m = magnifyMonitor    { NSEvent.removeMonitor(m); magnifyMonitor    = nil }
        if let m = rightClickMonitor { NSEvent.removeMonitor(m); rightClickMonitor = nil }
        for o in focusObservers { NotificationCenter.default.removeObserver(o) }
        focusObservers = []
        viewModel.allNotesOff()   // the monitor that would have read the keyUps is gone
        viewModel.releaseAllControlKeys()   // …and the user's keys with it
        viewModel.engine?.setPluginKeyFallback(nil)   // the relay was holding on to `handleKeyDown`
    }

    // MARK: - Right-click context menu

    func registerRightClickMonitor() {
        let vm     = viewModel
        let hs     = hoverState
        // The closure the left click calls, captured by value like the key monitor's: `self` is
        // the struct as it was at registration, and only the view-model is live inside a monitor
        // (so `isTransportPlaying`, never the stale `isPlaying` prop).
        let moveCursor = onMoveCursor

        var proxies: [MenuActionProxy] = []

        rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { event in
            // The menu is decided from WHERE THIS CLICK LANDED, read off the event, and never from
            // the last hover position: `mouseMoved` is not delivered while a context menu is being
            // tracked, so a right click made to dismiss one (or made straight after, with the
            // pointer having travelled while the menu was open) carried the point the previous
            // menu was opened from — and got that surface's menu again, until the pointer moved
            // enough to refresh the hover (the third click).
            guard let pos = MainActor.assumeIsolated({ TimelineCursorKeeper.canvasPoint(of: event) })
            else { return event }
            hs.position = pos   // the hover is brought into line, for the readers that still use it
            // Nothing is remembered from the previous menu: its action proxies die with it.
            proxies = []

            // Read at EVERY event, never captured: showing a marker row makes the header taller,
            // and a height frozen at registration would put every lane's menu one row out.
            let rulerH = MainActor.assumeIsolated {
                MarkerBandGeometry.headerHeight(visibleLanes: vm.visibleMarkerLaneCount, tempoBand: vm.showsTempoBand)
            }

            // The ruler and its band: their own menu, which is the ONLY way a marker or a region is
            // created. A click that merely lands somewhere has asked for nothing.
            //
            // The header is STICKY, and that is the question this test has to answer: it is drawn
            // at `scrollOffsetY`, so as soon as the view is scrolled it lies OVER lanes. Comparing
            // against `rulerH` alone named the top of the CONTENT and not the band under the hand,
            // so a right click in the band fell through onto whatever object the band was covering
            // — and a marker could no longer be created there. Asked through the canvas's own two
            // predicates so that the left click and the right click cannot disagree about where
            // the band is (@see TimelineView.markerBandRow, which reads the row count live too).
            let inHeader = MainActor.assumeIsolated {
                self.rulerBandContains(pos) || self.markerBandContains(pos)
            }
            let tempoMenu: NSMenu? = MainActor.assumeIsolated {
                let t = max(0, pos.x / vm.pixelsPerSecond)
                switch self.tempoTarget(at: pos, opening: true) {
                case .signature(let carrier, let rank): return buildTempoMenu(vm: vm, proxies: &proxies, carrier: carrier, time: t, rank: rank)
                case .band(let place): return buildTempoMenu(vm: vm, proxies: &proxies, carrier: place.carrier, time: t, rank: nil)
                case nil: return nil
                }
            }
            if let tempoMenu {
                if let window = NSApp.keyWindow {
                    tempoMenu.popUp(positioning: nil, at: window.convertPoint(toScreen: event.locationInWindow), in: nil)
                }
                return nil
            }
            if inHeader {
                let menu: NSMenu = MainActor.assumeIsolated {
                    // A row's LABEL, pinned at the right of the viewport (the dot and the name): its
                    // own menu — Rename…, then the palette that sets what the WHOLE row is by
                    // default. Asked first — the label lies over the band, and the band's own menu
                    // would otherwise swallow the click.
                    if let laneID = self.markerLaneLabelHit(at: pos), vm.markerLane(id: laneID) != nil {
                        return buildMarkerLaneMenu(vm: vm, proxies: &proxies, laneID: laneID)
                    }
                    let row = self.markerBandRow(at: pos)
                    let lanes = vm.visibleMarkerLanes
                    let laneID = row.flatMap { $0 < lanes.count ? lanes[$0].id : nil }
                    let t = vm.snapTime(max(0, pos.x / vm.pixelsPerSecond))
                    return buildMarkerBandMenu(vm: vm, proxies: &proxies, laneID: laneID,
                                               time: t, inRuler: self.rulerBandContains(pos), hit: self.markerBandHit(at: pos))
                }
                if let window = NSApp.keyWindow {
                    let screenPt = window.convertPoint(toScreen: event.locationInWindow)
                    menu.popUp(positioning: nil, at: screenPt, in: nil)
                }
                return nil
            }

            // A NOTE of an open piano roll: its own menu (disable / re-enable), on the note or on
            // the note selection holding it. Asked before everything laid over the lanes: the roll
            // owns its band, and a note one can see must answer the right click.
            let noteHit: (clipID: UUID, noteID: UUID)? = MainActor.assumeIsolated {
                self.openPianoRollBandContains(pos) ? self.pianoRollNoteHit(at: pos) : nil
            }
            if let noteHit {
                let menu: NSMenu = MainActor.assumeIsolated {
                    buildMidiNoteMenu(vm: vm, proxies: &proxies, noteID: noteHit.noteID)
                }
                if let window = NSApp.keyWindow {
                    let screenPt = window.convertPoint(toScreen: event.locationInWindow)
                    menu.popUp(positioning: nil, at: screenPt, in: nil)
                }
                return nil
            }

            // An annotation laid over the LANES: a comment, or a marker carried by an object.
            // Asked BEFORE the object's menu, exactly as the left click is (@see handleCanvasTap),
            // and for the same reason: these are drawn ON TOP of the blocks, and a mark one can see
            // but not right-click is a mark one can neither recolour nor delete by menu.
            let annotation: AnnotationSel? = MainActor.assumeIsolated {
                self.commentHit(at: pos) ?? self.objectMarkerHit(at: pos)
            }
            if let annotation {
                let menu: NSMenu = MainActor.assumeIsolated {
                    buildAnnotationMenu(vm: vm, proxies: &proxies, sel: annotation)
                }
                if let window = NSApp.keyWindow {
                    let screenPt = window.convertPoint(toScreen: event.locationInWindow)
                    menu.popUp(positioning: nil, at: screenPt, in: nil)
                }
                return nil
            }

            // What lies under the point, found ONCE and by the SAME probe as the left click
            // (`lanePointProbe`: the flat display list, any depth, an infinite bus over its whole
            // lane, the out-of-range veil) → it covers top-level AND nested visible objects (the
            // actions possible inside an open group). The zone is the left click's own 50 % line:
            // the upper half of a block is TIME, the lower half is the OBJECT.
            typealias Probe = (entry: LaneEntry?, zone: ContextMenuPlan.BlockZone?, lane: Int,
                               time: Double, clickedIsEditFrame: Bool, isEditingConsolidate: Bool)
            let probe: Probe = MainActor.assumeIsolated {
                let h = self.lanePointProbe(at: pos, rulerHeight: rulerH)
                return (h.entry, h.zone, h.lane, h.time,
                        h.entry.map { vm.isInConsolidateEditStack($0.item.id) } ?? false,
                        vm.isEditingConsolidate)
            }

            // An OPEN consolidated object: closing goes through the double click and cancelling through
            // Esc / the ✕ button (a design decision). So a right click on the editing frame no
            // longer offers a dedicated entry — we simply swallow the event (a right click on a
            // child that is NOT being edited falls back on its normal menu, below). It comes
            // BEFORE the selection below: a click that is swallowed changes nothing.
            if probe.isEditingConsolidate, probe.clickedIsEditFrame {
                return nil
            }

            // WHAT THIS RIGHT CLICK MEANS (@see ContextMenuPlan — the decision is pure and asserted
            // alone). Inside the time selection ON an object: the upper half (time) gives the
            // object marker and the comment alone, as it always has; the lower half (body) gives
            // the object's menu applied to the ZONE; nothing is selected either way. On NO object
            // (an empty lane, a piano roll's or an automation band's row): the same range's menu
            // whenever a time selection exists, wherever it lies; with none but clips selected,
            // 'Group the selection' alone; with neither, no menu at all, the event going on to the
            // views. Upper half of a block outside any range: time, so the annotation items and
            // NOTHING selected, the cursor left where it is. Lower half: the object — selected
            // first, as a left click would (unless it is already part of the selection, which then
            // stays whole).
            let plan: ContextMenuPlan.Decision = MainActor.assumeIsolated {
                vm.contextClickPlan(objectID: probe.entry?.item.id, displayLane: probe.lane,
                                    time: probe.time, zone: probe.zone)
            }
            if plan.layout == .nothing { return event }
            if plan.selectsObject, let e = probe.entry {
                // Synchronous, and BEFORE the snapshot below: the menu is built from the selection
                // this click has just made.
                MainActor.assumeIsolated {
                    vm.selectForContextClick(e, isPlaying: vm.isTransportPlaying,
                                             onMoveCursor: moveCursor)
                }
            }

            // The annotation items ALONE, in two cases. The upper half of a block, outside any
            // range: TIME — a marker laid inside the object at the instant aimed at, and no
            // comment, since a comment is about a range and none lies under the hand. And the upper
            // half of a block INSIDE the time selection: the object marker and the comment over the
            // range, nothing else. Neither case touches the selection (@see ContextMenuPlan:
            // `selectsObject` is false for both).
            if plan.layout == .objectTimeMenu || plan.layout == .rangeAnnotationsMenu {
                let timeMenu = NSMenu(title: "")
                timeMenu.autoenablesItems = false
                proxies = []
                MainActor.assumeIsolated {
                    if plan.offersObjectMarker, let target = probe.entry?.item {
                        let t = vm.snapTime(max(0, pos.x / vm.pixelsPerSecond), on: .object(target.id))
                        addObjectMarkerItem(menu: timeMenu, proxies: &proxies, vm: vm,
                                            objectID: target.id, atAbsoluteTime: t)
                    }
                    if plan.offersComment, let sel = vm.timeSelection {
                        if !timeMenu.items.isEmpty { timeMenu.addItem(.separator()) }
                        addCommentItem(menu: timeMenu, proxies: &proxies, vm: vm, selection: sel)
                    }
                }
                guard !timeMenu.items.isEmpty else { return event }
                if let window = NSApp.keyWindow {
                    let screenPt = window.convertPoint(toScreen: event.locationInWindow)
                    timeMenu.popUp(positioning: nil, at: screenPt, in: nil)
                }
                return nil
            }

            // The OBJECT's menu. ONE list of entries (@see EditViewModel.objectMenuEntries, which
            // the command API reads too) for the two scopes it can have: the selection (a click on
            // an object's body, or on an empty lane with clips selected) or the ZONE (a click inside
            // the time selection, on an object or on an empty lane).
            let clickedEntry = probe.entry
            let scope: ObjectActionScope? = MainActor.assumeIsolated {
                switch plan.layout {
                case .rangeMenu, .rangeObjectMenu: return vm.timeSelection.map { .zone($0) }
                default:                           return .objects(vm.selectedIDs)
                }
            }
            guard let scope else { return event }
            let clickedID = clickedEntry?.item.id
            let entries: [ObjectMenuEntry] = MainActor.assumeIsolated {
                vm.objectMenuEntries(clicked: clickedEntry, scope: scope)
            }

            let menu = NSMenu(title: "")
            menu.autoenablesItems = false   // we drive isEnabled by hand (during a bake, say)
            proxies = []

            func menuItem(_ e: ObjectMenuEntry, picked: ObjectMenuAction? = nil) -> NSMenuItem {
                let item = NSMenuItem(title: e.title, action: nil, keyEquivalent: "")
                item.isEnabled = e.isEnabled
                item.toolTip = e.toolTip
                if e.action == .baking { return item }
                let action = picked ?? e.action
                let p = MenuActionProxy {
                    Task { @MainActor in
                        await vm.performObjectMenuAction(action, clickedID: clickedID, scope: scope)
                    }
                }
                proxies.append(p)
                item.action = #selector(MenuActionProxy.run)
                item.target = p
                return item
            }

            // The primary entries (dissolve, group, consolidate…), in the model's order.
            for e in entries {
                switch e.action {
                case .runExtension, .setColor: continue
                default:
                    let item = menuItem(e)
                    item.state = e.isChecked ? .on : .off
                    menu.addItem(item)
                }
            }

            MainActor.assumeIsolated {
                // The range's menu keeps its comment, laid over the range traced — a comment is
                // about a passage, and a passage is what a range says. The object's menu has no
                // annotation: they live in a block's upper half.
                if plan.offersComment, case .zone(let sel) = scope {
                    if !menu.items.isEmpty { menu.addItem(.separator()) }
                    addCommentItem(menu: menu, proxies: &proxies, vm: vm, selection: sel)
                }
            }

            // Third-party scripts declared for an OBJECT context (@see Extensions.swift): their
            // only door. The target is the scope's objects (the pieces of the zone, or the
            // selection when the object clicked is part of it, the object alone otherwise).
            let scripts = entries.filter { if case .runExtension = $0.action { return true } else { return false } }
            if !scripts.isEmpty {
                if !menu.items.isEmpty { menu.addItem(.separator()) }
                let scriptsItem = NSMenuItem(title: L("menu.context.extensions"), action: nil, keyEquivalent: "")
                let submenu = NSMenu(title: L("menu.context.extensions"))
                for e in scripts { submenu.addItem(menuItem(e)) }
                scriptsItem.submenu = submenu
                menu.addItem(scriptsItem)
            }

            // A custom colour: a row of colours, independent of the stem, straight at the
            // menu's first level (no 'Colour' submenu): one right click is enough to see the
            // palette. It paints the scope — the whole selection if the object is part of it,
            // otherwise that object alone; the pieces inside the range in `.zone` scope.
            if let colorEntry = entries.first(where: { $0.action == .setColor(nil) }) {
                if !menu.items.isEmpty { menu.addItem(.separator()) }
                let resetItem = menuItem(colorEntry)
                resetItem.state = colorEntry.isChecked ? .on : .off
                menu.addItem(resetItem)
                // No separator between 'Stem colour' and the palette: the entry is part of the
                // colour choice (the object's own colour, or none = the stem's).
                let swatchItem = NSMenuItem()
                // The object's own palette — the app's EDITABLE list (@see `UserObjectColors`): the
                // base colours as the hand left them, the ones it added, then a "+" that opens a
                // second, small menu of hues. A pick there paints the scope AND joins the list (kept
                // in the app's preferences, for every project). ⌥ + click on a swatch REMOVES it from
                // the list — and only from the list: an object stores its own colour, none changes.
                swatchItem.view = ColorSwatchGridView(
                    objectColor: colorEntry.currentColor,
                    palette: UserObjectColors.load(),
                    onPick: { hex in
                        Task { @MainActor in
                            await vm.performObjectMenuAction(.setColor(.hex(hex)), clickedID: clickedID, scope: scope)
                        }
                    },
                    onRemove: { hex in
                        UserObjectColors.remove(hex)
                        return UserObjectColors.load()
                    },
                    onPlus: {
                        let screenPoint = NSEvent.mouseLocation
                        HueGridView.popUpLater(at: screenPoint,
                                               canRestoreDefault: !UserObjectColors.isDefault,
                                               onRestoreDefault: {
                                                   // Asked first, through the dialogue policy (journalled, never
                                                   // shown, under a script). No object changes colour either way.
                                                   guard vm.confirm(L("menu.context.color.restoreDefault.confirm.title"),
                                                                    L("menu.context.color.restoreDefault.confirm.info"),
                                                                    yes: L("menu.context.color.restoreDefault.confirm.yes"),
                                                                    no: L("common.cancel"),
                                                                    style: .informational) else { return }
                                                   UserObjectColors.resetToDefault()
                                               }) { hex in
                            Task { @MainActor in
                                UserObjectColors.add(hex)
                                await vm.performObjectMenuAction(.setColor(.hex(hex)), clickedID: clickedID, scope: scope)
                            }
                        }
                    })
                menu.addItem(swatchItem)
            }

            guard !menu.items.isEmpty else { return event }
            if let window = NSApp.keyWindow {
                let screenPt = window.convertPoint(toScreen: event.locationInWindow)
                menu.popUp(positioning: nil, at: screenPt, in: nil)
            }
            return nil
        }
    }
}

// MARK: - Solo chord state (the 's' key held)

/// Remembers the 's' key's keyCode while it is physically down, so as to arm the solo chords
/// (s+Return, s+space, s+N). It lives in the keyboard monitor's closure — mutated and read
/// synchronously on the events thread, so no `DispatchQueue` latency.
final class SoloChordState {
    /// The keyCode of 's' while it is physically held down, nil otherwise. Its only remaining job
    /// is arming the solo chords (s+Return, s+N, s+⌫) — space is no longer one of them, solo no
    /// longer pilots the transport.
    var keyCode: UInt16? = nil
    /// The keyCode of 'f' while it is physically down (any 'f': a locked ⇧F too), nil otherwise. It
    /// arms F + Esc (hide / show every plugin editor). Kept HERE, synchronously, rather than read from
    /// `heldToolKeyCode` which the monitor only sets on the next main-queue turn.
    var fKeyCode: UInt16? = nil
    /// The stem digit held (its keyCode and N, 1 = Main) while it is physically down, nil otherwise.
    /// It arms N + S (solo / unsolo of stem N). Only recorded when 's' was NOT already held: S first
    /// then a digit is the older chord (s+N) and keeps its own branch.
    var digit: (keyCode: UInt16, n: Int)? = nil
}

// MARK: - Action proxy for NSMenuItem

/// Not `private`: reused by StemStripsToolbarView for the 'stem colour' context menu.
final class MenuActionProxy: NSObject {
    private let block: () -> Void
    init(_ block: @escaping () -> Void) { self.block = block }
    @objc func run() { block() }
}

// MARK: - Colour palette (a custom view inside an NSMenuItem)

/// A grid of swatches inside a menu. Two modes:
///
/// • the PALETTE mode — a fixed list of colours (`ObjectColorPalette` by default: 8 columns for the
///   16 hues of the markers' and comments' menus, the nine stems', the plugin browser's) and the
///   index picked comes back;
/// • the OBJECT mode (`init(objectColor:palette:…)`) — an object's colour: the app's editable
///   palette (@see `UserObjectColors`), then a "+" LAST (wrapping to the next row when the row is
///   full, @see `ObjectColorChoice.swatchLayout`). A swatch gives its 0xRRGGBB back; ⌥ + click on a
///   swatch removes it from the palette and the grid redraws in place, the menu staying open so that
///   several can go in a row; the "+" closes this menu and, on the next turn of the run loop, opens a
///   second small one (`HueGridView`) where ONE click picks a hue and a lightness.
///
/// AppKit does not fire the standard action of an NSMenuItem carrying a custom `view`: it is the
/// view itself that detects the click and closes the menu through `enclosingMenuItem` (the official
/// pattern for colour menus, as in Notes/Mail).
/// Not `private`: reused by StemStripsToolbarView for the 'stem colour' context menu.
final class ColorSwatchGridView: NSView {
    private struct Cell {
        let column: Int
        let row: Int
        /// nil = the "+".
        let fill: NSColor?
    }
    private let geometry = ObjectColorChoice.Geometry()
    private var cells: [Cell]
    /// The cell to ring as the current one.
    private var ringedCell: Int?
    private var onPickCell: (Int) -> Void
    private let onPlus: (() -> Void)?
    /// Object mode only: the colours in cell order, the current colour, and the removal (it returns
    /// the palette after the removal, which the grid is rebuilt from).
    private var objectColors: [Int] = []
    private var currentHex: Int?
    private var onRemove: ((Int) -> [Int])?
    private var onPickHex: ((Int) -> Void)?
    private var columns = ObjectColorChoice.columns
    private var plusToolTip: NSView.ToolTipTag?
    private var swatchToolTips: [NSView.ToolTipTag] = []
    /// Object mode only: the colour cell under the pointer. While ⌥ is held, its WHOLE disc turns into a
    /// trash (a click on it removes the colour — the ⌥ + click path); without ⌥ nothing shows.
    private var hoveredCell: Int?
    /// ⌥ held at this instant (polled: a menu does not deliver `flagsChanged` to its views).
    private var optionHeld = false
    private var hoverArea: NSTrackingArea?
    private var optionTimer: Timer?

    override var isFlipped: Bool { true }

    /// Palette mode. `palette` defaults to the 16-hue palette (`ObjectColorPalette`). `columns`
    /// defaults to 8, so 2 rows for those 16 hues; to be adjusted for a palette of another size
    /// (a marker row's, say).
    init(currentColorIndex: Int?,
         palette: [Color] = ObjectColorPalette.palette,
         columns: Int = 8,
         onPick: @escaping (Int) -> Void) {
        let cols = max(1, columns)
        self.cells = palette.enumerated().map {
            Cell(column: $0.offset % cols, row: $0.offset / cols, fill: NSColor($0.element))
        }
        self.ringedCell = currentColorIndex
        self.onPickCell = onPick
        self.onPlus = nil
        let rows = (palette.count + cols - 1) / cols
        let size = geometry.size(columns: cols, rows: rows)
        super.init(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height))
    }

    /// Object mode. `palette` is the full ordered list the menu offers (@see `UserObjectColors`);
    /// `onPick` receives a 0xRRGGBB; `onRemove` is called on ⌥ + click with the swatch's 0xRRGGBB and
    /// returns the palette as it stands afterwards; `onPlus` is called when the "+" is clicked, after
    /// this menu has been asked to close (the caller opens the second menu — @see `HueGridView.popUp`).
    init(objectColor current: ObjectColorValue?,
         palette: [Int], columns: Int = ObjectColorChoice.columns,
         onPick: @escaping (Int) -> Void,
         onRemove: ((Int) -> [Int])?,
         onPlus: @escaping () -> Void) {
        self.cells = []
        self.ringedCell = nil
        self.onPickCell = { _ in }
        self.onPlus = onPlus
        super.init(frame: .zero)
        if case .hex(let h)? = current { currentHex = h }
        onPickHex = onPick
        self.columns = columns
        self.onRemove = onRemove
        rebuildObjectCells(palette: palette)
    }

    /// Lays the object-mode cells out again from `palette` (at creation, and after a removal): the
    /// cells, the ring, the frame (the menu follows its item's view size), the "+"'s tooltip.
    private func rebuildObjectCells(palette: [Int]) {
        let layout = ObjectColorChoice.swatchLayout(base: palette, custom: [], columns: columns)
        cells = layout.cells.map { cell in
            switch cell.kind {
            case .color(let rgb):
                return Cell(column: cell.column, row: cell.row, fill: NSColor(ObjekatPalette.color(rgb: rgb)))
            case .plus:
                return Cell(column: cell.column, row: cell.row, fill: nil)
            }
        }
        let colors = layout.colors
        objectColors = colors
        ringedCell = currentHex.flatMap { colors.firstIndex(of: $0) }
        let pick = onPickHex
        onPickCell = { pick?(colors[$0]) }
        let size = geometry.size(columns: layout.columns, rows: layout.rowCount)
        setFrameSize(NSSize(width: size.width, height: size.height))
        // The "+" explains itself, and each colour says how it can be removed.
        if let tag = plusToolTip { removeToolTip(tag) }
        swatchToolTips.forEach(removeToolTip)
        swatchToolTips = !canRemove ? [] : cells.filter { $0.fill != nil }.map { addToolTip(rect(of: $0), owner: self, userData: nil) }
        let plus = layout.plusCell
        let o = geometry.origin(column: plus.column, row: plus.row)
        plusToolTip = addToolTip(NSRect(x: o.x, y: o.y, width: geometry.swatch, height: geometry.swatch),
                                 owner: self, userData: nil)
        updateHover(at: window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) })
        needsDisplay = true
    }

    // MARK: Hover trash (object mode, ⌥ held)

    /// Only the object palette's colours can be removed; the "+" and the fixed palettes never show it.
    private var canRemove: Bool { onRemove != nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        hoverArea = nil
        guard canRemove else { return }
        // `.activeAlways`: the view lives in a menu, which tracks in its own run-loop mode.
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        optionTimer?.invalidate()
        optionTimer = nil
        guard canRemove, window != nil else { return }
        // A menu delivers no `flagsChanged` to its views: ⌥ pressed or released without the pointer
        // moving is seen by this light poll (common modes, so that it also runs while the menu tracks).
        let t = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            guard let self else { return }
            let held = NSEvent.modifierFlags.contains(.option)
            if held != self.optionHeld { self.optionHeld = held; self.needsDisplay = true }
        }
        RunLoop.main.add(t, forMode: .common)
        optionTimer = t
    }

    override func mouseMoved(with event: NSEvent) { updateHover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { updateHover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { updateHover(at: nil) }

    /// The colour cell under `p`.
    private func updateHover(at p: NSPoint?) {
        var cellIndex: Int? = nil
        if canRemove, let p {
            for (i, cell) in cells.enumerated() where cell.fill != nil && objectColors.indices.contains(i) {
                if rect(of: cell).insetBy(dx: -2, dy: -2).contains(p) { cellIndex = i; break }
            }
        }
        optionHeld = NSEvent.modifierFlags.contains(.option)
        guard cellIndex != hoveredCell else { return }
        hoveredCell = cellIndex
        needsDisplay = true
    }

    private static let trashImage: NSImage? = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))

    /// The trash takes the WHOLE disc: the colour darkened (so the hue still says which one goes), the
    /// glyph large and white on it.
    private func drawTrash(for cell: Cell) {
        let b = rect(of: cell)
        NSColor.black.withAlphaComponent(0.5).setFill()
        NSBezierPath(ovalIn: b).fill()
        guard let image = Self.trashImage else { return }
        let tinted = NSImage(size: image.size, flipped: false) { r in
            image.draw(in: r)
            NSColor.white.set()
            r.fill(using: .sourceAtop)
            return true
        }
        let s = image.size
        tinted.draw(in: NSRect(x: b.midX - s.width / 2, y: b.midY - s.height / 2, width: s.width, height: s.height),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    /// NSToolTipOwner: the "+" swatch's tooltip, and the colours' (object mode only).
    @objc(view:stringForToolTip:point:userData:)
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
              userData data: UnsafeMutableRawPointer?) -> String {
        tag == plusToolTip ? L("menu.context.color.add.help") : L("menu.context.color.remove.help")
    }

    private func rect(of cell: Cell) -> NSRect {
        let o = geometry.origin(column: cell.column, row: cell.row)
        return NSRect(x: o.x, y: o.y, width: geometry.swatch, height: geometry.swatch)
    }

    override func draw(_ dirtyRect: NSRect) {
        for (i, cell) in cells.enumerated() {
            let r = rect(of: cell)
            if let fill = cell.fill {
                fill.setFill()
                NSBezierPath(ovalIn: r).fill()
                // A hairline so that white — and black on a dark menu — still reads as a swatch.
                NSColor.labelColor.withAlphaComponent(0.28).setStroke()
                let edge = NSBezierPath(ovalIn: r.insetBy(dx: 0.25, dy: 0.25))
                edge.lineWidth = 0.5
                edge.stroke()
                if ringedCell == i {
                    NSColor.labelColor.setStroke()
                    let ring = NSBezierPath(ovalIn: r.insetBy(dx: -2.5, dy: -2.5))
                    ring.lineWidth = 1.5
                    ring.stroke()
                }
            } else {
                // The "+": an empty circle with a cross.
                NSColor.secondaryLabelColor.setStroke()
                let circle = NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5))
                circle.lineWidth = 1
                circle.stroke()
                let cross = NSBezierPath()
                let c = NSPoint(x: r.midX, y: r.midY), a: CGFloat = 4
                cross.move(to: NSPoint(x: c.x - a, y: c.y)); cross.line(to: NSPoint(x: c.x + a, y: c.y))
                cross.move(to: NSPoint(x: c.x, y: c.y - a)); cross.line(to: NSPoint(x: c.x, y: c.y + a))
                cross.lineWidth = 1.2
                cross.stroke()
            }
        }
        // Over the hovered disc, only while ⌥ is held.
        if canRemove, optionHeld, let h = hoveredCell, cells.indices.contains(h), cells[h].fill != nil {
            drawTrash(for: cells[h])
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        for (i, cell) in cells.enumerated() where rect(of: cell).insetBy(dx: -2, dy: -2).contains(p) {
            // ⌥ + click on a colour of the OBJECT palette removes it from the palette; the menu stays
            // open, redrawn without it (the object keeps its colour whatever happens here).
            if cell.fill != nil, event.modifierFlags.contains(.option),
               let onRemove, objectColors.indices.contains(i) {
                rebuildObjectCells(palette: onRemove(objectColors[i]))
                return
            }
            if cell.fill == nil {
                onPlus?()
            } else {
                onPickCell(i)
            }
            enclosingMenuItem?.menu?.cancelTracking()
            return
        }
    }
}

// MARK: - The small menu of the "+" (a grid of hues, one click)

/// 8 hues × 5 lightnesses (@see `ObjectColorChoice.hueGrid`), under a one-line title. ONE click
/// picks a colour and closes the menu: the caller applies it to the object AND adds it to the list
/// of added colours.
final class HueGridView: NSView {
    private let geometry = ObjectColorChoice.Geometry()
    private let onPick: (Int) -> Void

    override var isFlipped: Bool { true }

    init(onPick: @escaping (Int) -> Void) {
        self.onPick = onPick
        let size = geometry.size(columns: ObjectColorChoice.hueColumns, rows: ObjectColorChoice.lightnessRows)
        super.init(frame: NSRect(x: 0, y: 0, width: size.width, height: size.height))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func rect(_ index: Int) -> NSRect {
        let o = geometry.origin(column: index % ObjectColorChoice.hueColumns,
                                row: index / ObjectColorChoice.hueColumns)
        return NSRect(x: o.x, y: o.y, width: geometry.swatch, height: geometry.swatch)
    }

    override func draw(_ dirtyRect: NSRect) {
        for (i, rgb) in ObjectColorChoice.hueGrid.enumerated() {
            let r = rect(i)
            NSColor(ObjekatPalette.color(rgb: rgb)).setFill()
            NSBezierPath(ovalIn: r).fill()
            NSColor.labelColor.withAlphaComponent(0.2).setStroke()
            let edge = NSBezierPath(ovalIn: r.insetBy(dx: 0.25, dy: 0.25))
            edge.lineWidth = 0.5
            edge.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        for (i, rgb) in ObjectColorChoice.hueGrid.enumerated() where rect(i).insetBy(dx: -2, dy: -2).contains(p) {
            onPick(rgb)
            enclosingMenuItem?.menu?.cancelTracking()
            return
        }
    }

    /// Opens the small menu at `screenPoint`, on the NEXT turn of the run loop: the menu that held
    /// the "+" is still tracking when the click lands, `cancelTracking()` only asks it to close, and
    /// a second `popUp` started inside the first one's event would be swallowed by it.
    ///
    /// `onRestoreDefault`, when given, adds a last entry "Restore the default colours" (disabled when
    /// `canRestoreDefault` is false — the palette is already the default one).
    static func popUpLater(at screenPoint: NSPoint,
                           canRestoreDefault: Bool = false,
                           onRestoreDefault: (() -> Void)? = nil,
                           onPick: @escaping (Int) -> Void) {
        // NOT `DispatchQueue.main.async`: the main queue is drained in the common run loop modes, and
        // menu tracking is one of them — the block ran while the first menu was still up, and the
        // second `popUp` was swallowed (the "+" seemed dead). `.default` only comes back once the
        // first menu has really closed.
        RunLoop.main.perform(inModes: [.default, .modalPanel]) {
            let menu = NSMenu(title: L("menu.context.color.add.title"))
            menu.autoenablesItems = false
            let header = NSMenuItem(title: L("menu.context.color.add.title"), action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            let item = NSMenuItem()
            item.view = HueGridView(onPick: onPick)
            menu.addItem(item)
            if let onRestoreDefault {
                menu.addItem(.separator())
                // The item holds its proxy (`representedObject` is strong, an item's target is weak).
                let proxy = MenuActionProxy(onRestoreDefault)
                let reset = NSMenuItem(title: L("menu.context.color.restoreDefault"),
                                       action: #selector(MenuActionProxy.run), keyEquivalent: "")
                reset.target = proxy
                reset.representedObject = proxy
                reset.isEnabled = canRestoreDefault
                reset.toolTip = L("menu.context.color.restoreDefault.help")
                menu.addItem(reset)
            }
            menu.popUp(positioning: nil, at: screenPoint, in: nil)
        }
    }
}
