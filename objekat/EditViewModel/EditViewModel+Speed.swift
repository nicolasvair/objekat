import Foundation

// The AUTOMATED SPEED (@see ParamRef.speed, SpeedWarp) — the one curve that moves the object's
// geometry. Two jobs here:
//
//   • THE REFLOW. Every door that mutates automation captures the speed lane before and calls
//     `reflowSpeed(objectID:before:)` after. If the speed lane changed: the points the edit did not
//     touch follow their material (SpeedWarp.reflowed), the duration becomes the time the SAME
//     source range takes at the new speed — `D' = W_new⁻¹(W_old(D))`, bounded by the neighbour
//     (the matter is then cropped, decision of 10 December 2026) — and everything else stored in
//     the object's time (the other curves, the markers, the fades, the loop's bounds) is carried by
//     `t → W_new⁻¹(W_old(t))`, so it stays in front of what it named.
//
//   • THE ENGINE. The curve travels as a knot string (`SpeedWarp.engineString`) through
//     `setSpeedWarp:forID:` (engine patch 0055), throttled to ~10 Hz during a gesture: each new
//     curve rebuilds the clip's reader.
extension EditViewModel {

    // MARK: - The reflow

    /// Re-derives the object after a mutation of its automation. `before` = the object as it
    /// stood before the mutation. A no-op when the speed lane did not change.
    func reflowSpeed(objectID: UUID, before: SoundObject?) {
        guard let before, let after = find(id: objectID) else { return }
        let oldPts = before.speedCurvePoints
        let newPts = after.speedCurvePoints
        guard oldPts != newPts else { return }
        guard case .clip(let fp, let so, let fd, let staticSpeed, let rev) = after.kind else { return }

        let oldWarp = before.speedWarp
        let reflowed = newPts.map { SpeedWarp.reflowed(old: oldPts, new: $0, oldWarp: oldWarp) }
        let newWarp = SpeedWarp(points: reflowed ?? [], staticRate: staticSpeed)
        func carry(_ t: Double) -> Double { newWarp.time(atSource: oldWarp.source(at: t)) }

        let gap = availableDurationBeforeNext(id: objectID)
        update(id: objectID) { obj in
            if let reflowed, let i = obj.automation.firstIndex(where: { $0.param == .speed }) {
                obj.automation[i].points = reflowed
            }
            let D = before.duration
            let span = oldWarp.source(at: D)
            var D2 = newWarp.time(atSource: span)
            D2 = max(0.01, min(D2, gap))
            // The other curves, carried point by point (a bent segment stays bent: its ends move).
            for i in obj.automation.indices where obj.automation[i].param != .speed {
                for k in obj.automation[i].points.indices {
                    obj.automation[i].points[k].t = carry(obj.automation[i].points[k].t)
                }
            }
            obj.markers = obj.markers.map { m in
                var m = m
                let a = carry(m.time), b = carry(m.time + m.duration)
                m.time = a
                if m.duration > 0 { m.duration = max(0, b - a) }
                return m
            }
            var fi = min(carry(before.fadeIn), D2)
            var fo = before.fadeOut > 0 ? max(0, D2 - carry(D - before.fadeOut)) : 0
            if fi + fo > D2 { fo = max(0, D2 - fi) }
            fi = max(0, fi)
            obj.fadeIn = fi
            obj.fadeOut = fo
            obj.duration = D2
            // Reverse: the window keeps its LEFT edge, i.e. the END of its source range.
            // Looping, it may start before the file (@see ClipReading.sourceOffset).
            let entrySO = so + span - newWarp.source(at: D2)
            let newSO = rev ? (obj.loopEnabled ? entrySO : max(0, entrySO)) : so
            // The loop's bounds keep framing the same matter: the laps stay as many, each at the speed it falls on.
            obj.loopRangeStart = before.loopRangeStart.map(carry)
            obj.loopRangeEnd   = before.loopRangeEnd.map(carry)
            obj.kind = .clip(filePath: fp, sourceOffset: newSO, fileDuration: fd,
                             speedRatio: staticSpeed, isReversed: rev)
        }
        if let obj = find(id: objectID) {
            syncPosition(obj)
            engine?.updateFade(in: obj.fadeIn, fadeOut: obj.fadeOut, forID: objectID.uuidString)
        }
    }

    // MARK: - The hand's gesture

    /// A band drag starts / ends (@see AutomationBandView.beginDrag). In between, every frame
    /// that mutates a curve of an object carrying a speed curve is re-derived from the object as
    /// it stood at the gesture's FIRST frame (@see speedFrameBase) — never from the previous
    /// frame. Chained frame on frame, the reflow made the gesture depend on the PATH the hand
    /// took: a point taken out and brought back did not give the same length back, a neighbour
    /// crossed and uncrossed stayed where the crossing had left it, a crop by the next object
    /// was kept for good. From the origin, one hand position is one result.
    func beginSpeedGesture() {
        speedGestureActive = true
        speedGestureOrigins = [:]
    }

    func endSpeedGesture() {
        speedGestureActive = false
        speedGestureOrigins = [:]
    }

    /// The object a frame re-derives from, and whether it was laid back onto the model first.
    /// Outside a gesture (or for an object with no speed in play): the object as it stands. Inside
    /// one: the object at the gesture's first frame — captured on that frame, so a point the
    /// click itself created belongs to it — restored onto the model before the transform runs.
    /// Only the fields the reflow derives are laid back: the transforms of a gesture all write
    /// from their own originals, so they find exactly what they started from.
    func speedFrameBase(_ objectID: UUID, involvesSpeed: Bool) -> (before: SoundObject?, restored: Bool) {
        guard let current = find(id: objectID) else { return (nil, false) }
        guard speedGestureActive, current.isClip else { return (current, false) }
        let origin = speedGestureOrigins[objectID] ?? current
        guard involvesSpeed else { return (current, false) }
        if speedGestureOrigins[objectID] == nil { speedGestureOrigins[objectID] = current }
        update(id: objectID) { obj in
            obj.automation = origin.automation
            obj.duration = origin.duration
            obj.markers = origin.markers
            obj.fadeIn = origin.fadeIn
            obj.fadeOut = origin.fadeOut
            obj.kind = origin.kind
            obj.loopRangeStart = origin.loopRangeStart
            obj.loopRangeEnd = origin.loopRangeEnd
        }
        return (origin, true)
    }

    /// After a restored frame: the reflow is a no-op when the curve came back to the origin's,
    /// and the engine must still hear the origin's geometry again.
    func syncAfterSpeedFrame(_ objectID: UUID) {
        guard let obj = find(id: objectID) else { return }
        syncPosition(obj)
        engine?.updateFade(in: obj.fadeIn, fadeOut: obj.fadeOut, forID: objectID.uuidString)
    }

    /// The length the window would take under `pts` — the reflow's `D' = W_new⁻¹(W_old(D))`,
    /// without the neighbour's bound — `before` being the object the frame derives from.
    static func speedDuration(of pts: [AutomationPoint], before: SoundObject) -> Double {
        let oldWarp = before.speedWarp
        let reflowed = SpeedWarp.reflowed(old: before.speedCurvePoints, new: pts, oldWarp: oldWarp)
        let newWarp = SpeedWarp(points: reflowed, staticRate: before.speedRatio)
        return newWarp.time(atSource: oldWarp.source(at: before.duration))
    }

    /// Runs a mutation of `objectID`'s automation with the speed reflow around it.
    func withSpeedReflow(_ objectID: UUID, _ body: () -> Void) {
        let before = find(id: objectID)
        body()
        reflowSpeed(objectID: objectID, before: before)
    }

    // MARK: - The engine

    /// Hands the object's speed curve to the engine if it changed since the last hand-over — at
    /// most every 0.1 s unless `immediately` (a clip being created, a load). Without a curve the
    /// static speed is laid back. Called from `syncPosition`, BEFORE the position, which reads it.
    @discardableResult
    func syncSpeedWarpToEngine(_ object: SoundObject, immediately: Bool = false) -> Bool {
        guard let engine, object.isClip, !object.isPicture else { return false }
        let knots = object.speedCurveWarp?.engineString ?? ""
        let id = object.id
        guard pushedSpeedWarps[id, default: ""] != knots else { return false }
        let now = Date()
        // Throttled only inside a DRAG frame (@see updateAutomationPoints): any other door is one
        // gesture, and what follows it (an export, a play) must find the curve already there.
        if !immediately, speedWarpGestureFrame,
           let last = speedWarpPushTimes[id], now.timeIntervalSince(last) < 0.1 {
            guard !pendingSpeedWarpPushes.contains(id) else { return false }
            pendingSpeedWarpPushes.insert(id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self else { return }
                self.pendingSpeedWarpPushes.remove(id)
                if let obj = self.find(id: id) { self.syncPosition(obj) }
            }
            return false
        }
        speedWarpPushTimes[id] = now
        pushedSpeedWarps[id] = knots
        engine.setSpeedWarp(knots.isEmpty ? nil : knots, forID: id.uuidString)
        if knots.isEmpty { engine.updateSpeedRatio(object.speedRatio, forID: id.uuidString) }
        return true
    }
}
