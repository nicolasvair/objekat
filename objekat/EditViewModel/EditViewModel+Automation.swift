import Foundation

// The automation project — the foundation (step 1) + editing the points (step 2).
//
// This file OPENS, NAMES and EDITS: toggling an object's automation band, composing the
// label of each of its rows, and mutating its points under the band's gestures
// (@see AutomationBandView). Every mutation ends with a `pushAutomation` — the push to the
// engine, written DIRECTLY into the parameter curves (not through `AutomationCurveModifier`),
// which lives in EditViewModel+AutomationEngine, where the relative time → edit time conversion
// and the composition with the listening silence are also held.
extension EditViewModel {

    // MARK: - Opening the band

    /// Unfolds/folds an object's automation band, under it, like an expanded group or a
    /// piano roll (@see SoundObject.expandedSpan). Pure UI: no engine call, only the open
    /// state is persisted — the same contract as `togglePianoRoll`.
    ///
    /// For a GROUP, opening the band hides its children without folding them: `isExpanded` is
    /// left as it is and the content comes back on closing (@see SoundObject.showsChildrenInline).
    func toggleAutomation(id: UUID) {
        setAutomationOpen(id: id, !(find(id: id)?.automationOpen ?? false))
    }

    /// Sets the automation band's open state. Used by the timeline's "content / automation"
    /// selector, which wants to set a value rather than toggle the other one.
    func setAutomationOpen(id: UUID, _ open: Bool) {
        update(id: id) { obj in obj.automationOpen = open }
        // An explicit choice about the band supersedes "folded from the curves".
        groupsFoldedFromAutomation.remove(id)
        isDirty = true
    }

    /// True if this object offers a CHOICE between seeing its content and seeing its curves — hence
    /// if the selector has any reason to exist. An audio clip or an aux has no content to unfold: its
    /// band can only show automations, and the selector would have a single button.
    func hasAutomationSelector(_ object: SoundObject) -> Bool {
        object.isGroup || object.isMIDI
    }

    /// Applies one zone of the "objects / automations" hem (@see AutomationSelectorBezel.swift).
    /// A single entry point, because the three zones compose the SAME calls in different
    /// orders, and the order is a trap: `toggleGroupExpansion` and `togglePianoRoll`
    /// return early when the automation band is open (they give the content back
    /// first) — so the band must ALWAYS be closed first, otherwise their call toggles the
    /// unfolding instead of setting it.
    func applyAutomationSelector(_ hit: AutomationBezel.Hit, id: UUID) {
        guard let obj = find(id: id) else { return }
        switch hit {
        case .automations:
            setAutomationOpen(id: id, true)
        case .objects:
            setAutomationOpen(id: id, false)
            if obj.isGroup, !isGroupExpanded(id)   { toggleGroupExpansion(id: id, restoringAutomation: false) }
            if obj.isMIDI,  !obj.pianoRollOpen     { togglePianoRoll(id: id) }
        case .collapse:
            if obj.expandedSpan > 0 {
                setAutomationOpen(id: id, false)
                if obj.isGroup, isGroupExpanded(id) { toggleGroupExpansion(id: id) }
                if obj.isMIDI,  obj.pianoRollOpen   { togglePianoRoll(id: id) }
            } else {
                applyAutomationSelector(.objects, id: id)
            }
        }
    }

    // MARK: - Row labels

    /// The readable name of an automation row, on this object, in the language of the interface. Resolved here,
    /// where the whole project is readable: a send carries the name of its aux, a plugin parameter that of its
    /// plugin.
    func automationLabel(_ ref: ParamRef, on object: SoundObject) -> String {
        switch ref {
        case .volume:       return L("automation.label.volume")
        case .pan:          return L("automation.label.pan")
        case .chainInGain:  return L("automation.label.chainInGain")
        case .chainOutGain: return L("automation.label.chainOutGain")
        case .speed:        return L("automation.label.speed")
        case .send(let auxID):
            let name = find(id: auxID)?.displayName ?? L("automation.label.unknownAux")
            return L("automation.label.send", name)
        case .plugin(let pluginKey, let paramID):
            let name = Self.pluginName(pluginKey, in: object) ?? L("automation.label.unknownPlugin")
            // The `paramID` is an addressing key, not a name: Tracktion returns the index ("12")
            // for an AU and the internal id for a VST3. The readable name lives only in the engine
            // instance (@see pluginParamInfos); failing that, the key beats nothing.
            let param = pluginParamInfos(pluginKey)[paramID]?.name ?? paramID
            return "\(name) · \(param)"
        case .videoEffect(let effectID, let key):
            // The plugin's form: the effect's name, then its parameter's.
            guard let e = VideoEffectChain.find(effectID, in: object.videoEffects) else {
                return L("automation.label.unknownPlugin")
            }
            let param = e.params.first { $0.key == key }.map(\.label) ?? key
            return "\(e.shader.map { ShaderLanguage.name($0.languageID) } ?? L(e.kind.labelKey)) · \(param)"
        }
    }

    /// The text of the figure shown during a gesture on a row. Redirects to `ParamRef.format`,
    /// EXCEPT for a plugin parameter: the model stores it normalised 0…1 (@see
    /// EditViewModel+AutomationTargets), and "0.73" says nothing when the plugin itself speaks in
    /// hertz. So the value is given in the parameter's own unit when the engine knows it for us.
    func automationReadout(_ ref: ParamRef, value: Float, on object: SoundObject) -> String {
        guard case .plugin(let pluginKey, let paramID) = ref,
              let info = pluginParamInfos(pluginKey)[paramID],
              info.range != 0...1 else { return ref.format(value) }
        return String(format: "%.2f", denormalizedPluginValue(value, pluginKey: pluginKey,
                                                              paramID: paramID))
    }

    /// The name of the plugin of id `key` in this object's chain (parallel blocks and instruments
    /// included). nil if the plugin has been removed since — a curve can survive its plugin,
    /// and the row must then say so rather than vanish silently.
    private static func pluginName(_ key: UUID, in object: SoundObject) -> String? {
        func search(_ plugins: [ObjectPlugin]) -> String? {
            for p in plugins {
                if p.isContainer {
                    for v in p.childSeries { if let n = search(v) { return n } }
                } else if p.id == key {
                    return p.name
                }
            }
            return nil
        }
        return search(object.plugins) ?? search(object.instruments)
            ?? search(SendChain.sendPlugins(of: object))      // a plugin one of its sends carries (INC 3)
    }
}

// MARK: - Editing the points

// Points are designated by their STORAGE index, never by their rank in time: a drag
// that takes a point over its neighbour must not end up driving the other one
// halfway through. So the storage is never re-sorted (@see AutomationLane.points,
// whose comment already lays down this rule); only the display sorts, through `sortedPoints`.
extension EditViewModel {

    /// The start of a continuous gesture on a curve (dragging a point, a segment, the
    /// curvature, or the static value of an empty row): captures the undo ONCE for the whole
    /// gesture, as `beginMidiNoteEdit` does for the piano roll.
    func beginAutomationEdit() { pushUndo() }

    /// The STORED points of a parameter on this object (storage order, unsorted). Empty if that
    /// parameter is not automated.
    func automationPoints(_ objectID: UUID, _ param: ParamRef) -> [AutomationPoint] {
        find(id: objectID)?.automation.first(where: { $0.param == param })?.points ?? []
    }

    /// Creates a point and returns its storage index (nil if the object does not exist). Creates the
    /// curve along the way if this is the first point: that is the precise instant when "no point =
    /// no automation" tips over, and when the model's static value stops ruling alone.
    @discardableResult
    func addAutomationPoint(objectID: UUID, param: ParamRef,
                            t: Double, v: Float, c: Float = 0) -> Int? {
        var index: Int? = nil
        if param == .speed, let why = araRefusalForSpeedCurve(id: objectID) { refuse(why.localizedInfo); return nil }
        pushUndo()
        let speedBefore = find(id: objectID)
        // The point selection goes: it is addressed by STORAGE INDEX, and appending shifts nothing
        // today but removing one shifts everything behind it — so both doors are closed at once
        // rather than one of them being reasoned about and the other forgotten the day the append
        // becomes an insert (@see AutomationPointRef).
        clearAutomationPointSelection()
        let ok = update(id: objectID) { obj in
            let pt = AutomationPoint(t: max(0, t),
                                     v: v.clamped(to: param.valueRange),
                                     c: c.clamped(to: -1...1))
            if let i = obj.automation.firstIndex(where: { $0.param == param }) {
                obj.automation[i].points.append(pt)
                index = obj.automation[i].points.count - 1
            } else {
                obj.automation.append(AutomationLane(param: param, points: [pt]))
                index = 0
            }
        }
        guard ok else { return nil }
        // A send whose static level is at -∞ has no plugin on the engine side: the first
        // point of its curve brings it alive, so it has to be wired BEFORE the curve is pushed.
        if case .send(let auxID) = param { syncSendEngine(objectID: objectID, auxID: auxID) }
        reflowSpeed(objectID: objectID, before: speedBefore)
        pushAutomation(objectID)
        isDirty = true
        return index
    }

    /// Removes a point. Removing the LAST point removes the whole curve: an entry with no
    /// point does not exist (an invariant), and the row becomes a static-value row again.
    func removeAutomationPoint(objectID: UUID, param: ParamRef, at index: Int) {
        pushUndo()
        let speedBefore = find(id: objectID)
        // Every index BEHIND the one removed now names its neighbour: the selection is dropped
        // rather than renumbered (@see AutomationPointRef).
        clearAutomationPointSelection()
        update(id: objectID) { obj in
            guard let i = obj.automation.firstIndex(where: { $0.param == param }),
                  obj.automation[i].points.indices.contains(index) else { return }
            obj.automation[i].points.remove(at: index)
            if obj.automation[i].points.isEmpty { obj.automation.remove(at: i) }
        }
        // Removing the last point erases the curve on the engine side (an empty list pushed): the
        // parameter then takes its static value back on its own — and a send that falls back to -∞
        // unwires itself (symmetrical with `addAutomationPoint`).
        if case .send(let auxID) = param { syncSendEngine(objectID: objectID, auxID: auxID) }
        reflowSpeed(objectID: objectID, before: speedBefore)
        pushAutomation(objectID)
        isDirty = true
    }

    /// A live mutation of the points during a drag: no `pushUndo` (already done by
    /// `beginAutomationEdit`). The guard covers the WHOLE list — the value within the parameter's
    /// range, the curvature within -1…+1.
    ///
    /// TIME IS NOT BOUNDED HERE, and that is a correction rather than an omission. The guard used
    /// to carry `pts[k].t = max(0, pts[k].t)`, applied to every point of the row and not to the
    /// ones the gesture had touched — so moving ONE point on an object cropped at the left
    /// silently stacked onto zero every point hidden behind that edge, which is precisely the
    /// material `AutomationPoint` and `AutomationLane.shifted(by:)` declare legitimate: a negative
    /// time is matter waiting behind the edge, and reopening the edge has to bring it back. The
    /// clamp made that irreversible, and a gesture moving a whole SELECTION in time would have
    /// made it systematic.
    ///
    /// Bounding time belongs to the GESTURE and never to this primitive, for the reason that makes
    /// the rule general: only the gesture knows what the bound IS. The band's own width says it
    /// (an infinite bus has no end), and both doors a hand comes in by already bound there —
    /// `AutomationBandView.snappedT(atX:)` and `AutomationBandGeometry.t(atX:)` land in
    /// `0…maxT` by construction. What is below zero was never aimed at by a hand; it is carried.
    func updateAutomationPoints(objectID: UUID, param: ParamRef,
                                _ transform: (inout [AutomationPoint]) -> Void) {
        let base = speedFrameBase(objectID, involvesSpeed: param == .speed)
        let speedBefore = param == .speed || base.restored ? base.before : nil
        update(id: objectID) { obj in
            guard let i = obj.automation.firstIndex(where: { $0.param == param }) else { return }
            let original = obj.automation[i].points
            var pts = original
            transform(&pts)
            for k in pts.indices {
                pts[k].v = pts[k].v.clamped(to: param.valueRange)
                pts[k].c = pts[k].c.clamped(to: -1...1)
            }
            if param == .speed, let b = base.before {
                Self.holdSpeedPointsAtEnd(&pts, original: original, before: b)
            }
            obj.automation[i].points = pts
        }
        speedWarpGestureFrame = true
        defer { speedWarpGestureFrame = false }
        reflowSpeed(objectID: objectID, before: speedBefore)
        if base.restored { syncAfterSpeedFrame(objectID) }
        // During a drag: one push per frame. This is a ValueTree write, not a graph
        // rebuild — the engine recomputes the parameter's iterator only once,
        // on a deferred timer (@see AutomationCurveSource).
        pushAutomation(objectID)
        isDirty = true
    }

    /// A speed point MOVED by the hand is held at the END OF THE SOUND: past it there is no
    /// matter for the point to sit on. The end is measured in SOURCE, under the curve the move
    /// MAKES — the instant the window's material runs out (@see speedDuration) — and not at the
    /// length the object had before the move: that length is re-derived from the very curve
    /// being drawn, so a bound read off it let the point land past the new end and be pulled
    /// back on the next frame, the point hopping on the edge. Only the points the gesture moved,
    /// matched by storage index — a frame that adds or removes points is left alone. They are
    /// capped TOGETHER at one instant `c`, the latest at which every one of them still sits on
    /// matter, found by bisection (the end moves with `c`, so there is no closed form).
    static func holdSpeedPointsAtEnd(_ pts: inout [AutomationPoint],
                                     original: [AutomationPoint], before: SoundObject) {
        guard pts.count == original.count else { return }
        let moved = pts.indices.filter { pts[$0].t != original[$0].t }
        guard let hi = moved.map({ pts[$0].t }).max(), hi > 0 else { return }
        let asked = pts
        func capped(_ c: Double) -> [AutomationPoint] {
            var out = asked
            for k in moved where out[k].t > c { out[k].t = c }
            return out
        }
        func fits(_ c: Double) -> Bool {
            let cand = capped(c)
            let end = speedDuration(of: cand, before: before)
            return moved.allSatisfy { cand[$0].t <= end + 1e-9 }
        }
        guard !fits(hi) else { return }
        var lo = 0.0, top = hi
        for _ in 0..<48 {
            let mid = (lo + top) / 2
            if fits(mid) { lo = mid } else { top = mid }
        }
        pts = capped(lo)
    }

    /// SEVERAL rows mutated under ONE gesture frame, with ONE engine push — the batch form of
    /// `updateAutomationPoints`, and the only one a multi-row gesture may use.
    ///
    /// It is NOT a comfort. `pushAutomation(objectID)` pushes EVERY curve of the object, not the
    /// one just touched: calling `updateAutomationPoints` row by row therefore costs N × M engine
    /// writes per frame on a gesture that runs at screen rate (N rows selected, M curves on the
    /// object). Going through here it is M, once, whatever N is.
    ///
    /// The transform receives the object's WHOLE `automation` array, so it can address its rows by
    /// `param` and write several of them; the same per-point guard as above is applied afterwards,
    /// row by row and with the same deliberate silence about time. A row emptied by the transform
    /// is dropped: 'no point = no automation' (@see AutomationLane).
    /// `holdSpeedAtEnd`: the HAND's rule (@see holdSpeedPointsAtEnd); a script laying a whole
    /// curve down (`automation.set_points`) passes false and gets exactly what it asked for.
    func updateAutomationRows(objectID: UUID, holdSpeedAtEnd: Bool = true,
                              _ transform: (inout [AutomationLane]) -> Void) {
        let base = speedFrameBase(objectID, involvesSpeed: find(id: objectID)?.hasSpeedCurve ?? false)
        let speedBefore = base.before
        update(id: objectID) { obj in
            let originalSpeed = obj.automation.first(where: { $0.param == .speed })?.points
            var lanes = obj.automation
            transform(&lanes)
            for i in lanes.indices {
                let range = lanes[i].param.valueRange
                for k in lanes[i].points.indices {
                    lanes[i].points[k].v = lanes[i].points[k].v.clamped(to: range)
                    lanes[i].points[k].c = lanes[i].points[k].c.clamped(to: -1...1)
                }
                if holdSpeedAtEnd, lanes[i].param == .speed, let originalSpeed, let b = speedBefore {
                    Self.holdSpeedPointsAtEnd(&lanes[i].points, original: originalSpeed, before: b)
                }
            }
            obj.automation = lanes.filter { !$0.points.isEmpty }
        }
        reflowSpeed(objectID: objectID, before: speedBefore)
        if base.restored { syncAfterSpeedFrame(objectID) }
        pushAutomation(objectID)
        isDirty = true
    }

    /// One wheel notch of CURVATURE on a segment (an alternative to ⌥drag). `steps` is
    /// counted UPWARDS, like the volume / pan / send notches of the same monitor.
    ///
    /// The sign follows the segment's direction: in the engine's model, a positive `c` hollows
    /// a rising segment but bulges a falling one. It is compensated so that the gesture keeps
    /// a single promise — the curve rises when you go up (@see AutomationBandView.curveDelta,
    /// which applies the same rule to the drag, with the mouse's inverted vertical axis).
    ///
    /// The notches go through the straight-line DETENT, counted in notches (@see
    /// AutomationCurveShape.wheelStep): the notch that reaches or crosses straight lands on it,
    /// the next one the same way is held there. The detent's state is carried from notch to notch
    /// (`automationCurveWheelAnchor`) for as long as the curve is the one the wheel last laid on
    /// that segment — a pause in the wheel opens a new undo point (`newGesture`), not a new
    /// detent; anything else that moved the curve meanwhile re-reads it.
    ///
    /// `fine` (⌥⇧ + the wheel): each notch moves the knob by `FineAdjust.factor` of its step.
    func adjustAutomationCurvature(objectID: UUID, param: ParamRef, at index: Int, steps: Int,
                                   newGesture: Bool = true, fine: Bool = false) {
        let pts = automationPoints(objectID, param)
        guard pts.indices.contains(index) else { return }
        // The segment's right-hand end = the next point in TIME, not in storage.
        guard let right = pts.filter({ $0.t > pts[index].t }).min(by: { $0.t < $1.t }) else { return }
        let sign = right.v > pts[index].v ? -1 : 1
        let current = pts[index].c
        var a: AutomationCurveWheelAnchor
        if let old = automationCurveWheelAnchor, old.objectID == objectID, old.param == param,
           old.index == index, old.written == current {
            a = old
        } else {
            a = AutomationCurveWheelAnchor(
                objectID: objectID, param: param, index: index,
                detent: AutomationCurveShape.WheelDetent(
                    knob: AutomationCurveShape.knob(forCurvature: Double(current))),
                written: current)
        }
        // A notch moves the KNOB, not `c` (@see AutomationCurveShape.knob): even steps to the
        // eye, fine near the straight line, the near-step only at the end of the travel.
        a.detent = AutomationCurveShape.wheelStep(a.detent, notches: steps * sign,
                                                  step: FineAdjust.step(Self.automationCurveScrollStep, fine: fine))
        let raw = a.detent.knob == 0 ? 0 : AutomationCurveShape.curvature(forKnob: a.detent.knob)
        let c: Float = abs(raw) < 1e-6 ? 0 : Float(raw)
        updateAutomationPoints(objectID: objectID, param: param) { p in
            guard p.indices.contains(index) else { return }
            p[index].c = c
        }
        let after = automationPoints(objectID, param)
        a.written = after.indices.contains(index) ? after[index].c : c
        automationCurveWheelAnchor = a
    }

    // MARK: - Straightening

    /// Brings segments back to a STRAIGHT line (c = 0 on each one's left point) — the ⌥ + double
    /// click on a segment, and `automation.straighten`. Each ref names the curvature's OWNER, the
    /// left point of its segment (@see AutomationCurveShape.segmentOwners). ONE undo point for the
    /// whole lot, and none at all when every segment named was already straight (an empty entry
    /// would be one ⌘Z spent on nothing). Indices do not move — no point is added or removed —
    /// so the point selection is kept. Returns how many segments were actually bent.
    @discardableResult
    func straightenAutomationSegments(_ refs: [AutomationPointRef]) -> Int {
        var byObject: [UUID: [ParamRef: Set<Int>]] = [:]
        var bent = 0
        for r in refs {
            let pts = automationPoints(r.objectID, r.param)
            guard pts.indices.contains(r.index), pts[r.index].c != 0 else { continue }
            if byObject[r.objectID, default: [:]][r.param, default: []].insert(r.index).inserted { bent += 1 }
        }
        guard bent > 0 else { return 0 }
        pushUndo()
        for (objectID, rows) in byObject {
            updateAutomationRows(objectID: objectID) { lanes in
                for li in lanes.indices {
                    guard let idx = rows[lanes[li].param] else { continue }
                    for i in idx where lanes[li].points.indices.contains(i) { lanes[li].points[i].c = 0 }
                }
            }
        }
        return bent
    }

    /// The KNOB travel per wheel notch: 20 notches from the straight line to the near-step.
    static let automationCurveScrollStep: Double = AutomationCurveShape.knobStepPerNotch

    // MARK: - The PLAYED value (playback)

    /// What a curve is worth at the playback position, on this object. nil if the parameter is
    /// not automated, or if playback has not been through there yet.
    func liveAutomationValue(_ ref: ParamRef, on objectID: UUID) -> Float? {
        liveAutomationValues[objectID]?[ref]
    }

    /// Recomputes the played values at `editTime`, for the SELECTED objects. Called by the
    /// playhead tick (@see ObjekatSession.tickPlayhead), hence twenty times a second: it
    /// writes only if a figure has moved, otherwise it would invalidate the inspector continuously.
    ///
    /// The same conversion as the engine push — edit time = `automationOrigin + t` (@see
    /// engineCurvePoints) — and the same interpolation function: what is shown is exactly what
    /// is heard.
    func refreshLiveAutomation(at editTime: Double) {
        var out: [UUID: [ParamRef: Float]] = [:]
        for id in selectedIDs {
            guard let o = find(id: id), !o.automation.isEmpty else { continue }
            var vals: [ParamRef: Float] = [:]
            for lane in o.automation where !lane.points.isEmpty {
                vals[lane.param] = AutomationCurveMath.value(at: editTime - o.automationOrigin,
                                                             in: lane.sortedPoints,
                                                             default: lane.param.neutralValue)
            }
            if !vals.isEmpty { out[id] = vals }
        }
        if out != liveAutomationValues { liveAutomationValues = out }
    }

    // MARK: - A parameter's static value

    /// A parameter's STATIC value — the one the inspector sets, and the one that rules as long
    /// as no point exists. It is the solid line of an empty automation row, and what a
    /// drag on that row modifies (a decision: a row with no point is a fader, it does not
    /// manufacture points — otherwise "no point = no automation" would become
    /// unrecoverable the moment the row is brushed).
    ///
    /// nil for a PLUGIN parameter: its value does not live in the model but in the
    /// plugin itself (the model keeps only its `stateXML`), and reading it would take one engine
    /// query per render frame. Its row is therefore drawn on the value at rest and does not answer
    /// a static drag — until it carries a point.
    func automationStaticValue(_ ref: ParamRef, on object: SoundObject) -> Float? {
        switch ref {
        case .volume:            return object.volume
        case .pan:               return object.pan
        case .send(let auxID):   return sendLevel(from: object.id, to: auxID)
        case .speed:             return Float(SpeedWarp.semitones(forRate: object.speedRatio))
        case .videoEffect(let effectID, let key):
            // An image effect's settings live in the model, unlike a plugin's: a row is a fader too.
            return VideoEffectChain.find(effectID, in: object.videoEffects).map { Float($0.value(key)) }
        case .plugin, .chainInGain, .chainOutGain:
            return nil   // the old trims: decodable only, never produced (format 25)
        }
    }

    /// The MODEL parameters that can be offered for automation on this object, those already
    /// automated aside: fader, pan, sends. Plugin parameters have their own list
    /// (@see automatablePluginParams), because they run into the hundreds and are filed by
    /// plugin — mixing them in with these would drown the menu.
    func automatableParams(for object: SoundObject) -> [ParamRef] {
        pushableAutomationTargets(of: object)
            .filter { if case .plugin = $0 { return false } else { return true } }
            .filter { !isAutomated($0, on: object) }
    }

    /// The automatable parameters of this object's plugins, grouped BY PLUGIN and in the chain's
    /// order — the shape of a menu with sub-menus, the only one tenable when a single AU brings three
    /// hundred of them. Parameters already automated are removed (their row exists), and a plugin
    /// that leaves none disappears from the menu rather than opening an empty sub-menu in it.
    ///
    /// An external plugin whose instance is still loading answers nothing: it does not appear, and
    /// will reappear by itself the next time the menu is opened (@see pluginParamInfos, which takes
    /// good care not to cache an empty list).
    func automatablePluginParams(for object: SoundObject)
        -> [(plugin: ObjectPlugin, params: [(ref: ParamRef, name: String)])] {
        let leaves = SoundObject.pluginLeaves(object.instruments)
                   + SoundObject.pluginLeaves(object.plugins)
                   + SendChain.sendPlugins(of: object)         // the plugins its sends carry (INC 3)
        return leaves.compactMap { plug in
            let params = pluginParamInfos(plug.id)
                .sorted { $0.value.index < $1.value.index }
                .map { (ref: ParamRef.plugin(pluginKey: plug.id, paramID: $0.key), name: $0.value.name) }
                .filter { !isAutomated($0.ref, on: object) }
            return params.isEmpty ? nil : (plugin: plug, params: params)
        }
    }

    /// Opens a parameter's row by laying ONE point in it, at `t` (relative), on its current
    /// STATIC value. Used by the band's context menu — the catch-up for a parameter
    /// that has not been touched recently, the normal way being to touch it (@see
    /// SoundObject.pendingAutomationParam). The first point is born on the current setting: an
    /// automation being born must start where the sound was, with no jump.
    ///
    /// A PLUGIN parameter has no static value in the model; its own is read from the
    /// engine, normalised over its range, so that its row too is born with no jump.
    func beginAutomationLane(objectID: UUID, param: ParamRef, at t: Double = 0) {
        guard let obj = find(id: objectID), !isAutomated(param, on: obj) else { return }
        var v = automationStaticValue(param, on: obj)
        if v == nil, case .plugin(let pluginKey, let paramID) = param {
            v = pluginCurrentValue(pluginKey: pluginKey, paramID: paramID)
        }
        addAutomationPoint(objectID: objectID, param: param, t: t, v: v ?? param.neutralValue)
    }

    /// Writes a parameter's static value, by the SAME paths as the inspector (hence
    /// with their engine push and their propagation to linked instances). No `pushUndo`:
    /// the gesture has already pushed one, once and for all.
    func setAutomationStaticValue(_ ref: ParamRef, on objectID: UUID, to value: Float) {
        let v = value.clamped(to: ref.valueRange)
        switch ref {
        case .volume:          updateVolume(id: objectID, volume: v)
        case .pan:             updatePan(id: objectID, pan: v)
        case .send(let auxID): setSendLevel(from: objectID, to: auxID, levelDb: v)
        case .speed:           updateSpeed(id: objectID, ratio: SpeedWarp.rate(Double(v)))
        case .videoEffect(let effectID, let key):
            setVideoEffectValue(effectID, of: objectID, key: key, value: Double(v))
        case .plugin:          break   // no static value on the model side (see above)
        case .chainInGain, .chainOutGain:
            break                      // the old trims: no target any more (format 25)
        }
        isDirty = true
    }
}
