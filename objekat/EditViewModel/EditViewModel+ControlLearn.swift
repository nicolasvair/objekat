import Foundation

// MARK: - Learning, the project's half (docs/plan_midi_mapping.md, 2.11 — increment 5)
//
// Three doors, one state (`ControlLearn`):
//
//  1. START / STOP. Starting puts the engine's filter in « consume everything » (`setControlMidiLearning`), stopping gives
//     the unmapped messages back to the instruments. Learning is also dropped by a project load, a tab switch and the window
//     closing — never left on behind somebody's back.
//  2. DESIGNATING a function (`pickControlTarget`). The hand does it by touching what it wants to map, so the designation hangs
//     on the calls every such touch already makes — `recordAutomationTouch` (a fader, a pan, a send, a plugin parameter of an
//     object), `recordPluginParamTouch` (a plugin parameter, a stem's or the Main's included, a gain stage among them — a
//     knob grabbed in a VST's own window arrives there through the engine's gesture hook), `toggleMute` (intercepted) — plus
//     the list of actions in the window and `mapping.learn.pick` for a script. Touching a fader STILL MOVES it (decided):
//     only the mute buttons are swallowed, because a mute has no « touch » that is not a toggle.
//  3. BINDING (`learnControlEvent`). The first controller event that passes the filter makes the mapping; another controller
//     while the same function is pending REPLACES its source (Ableton's way); a pair that already exists is not duplicated.
//
// What an event does while learning: it is bound if a function is pending and ignored otherwise — and it is NOT routed to the
// mappings that already exist. The router is still shown the event (with no mapping to serve) so that its idea of where each
// knob and button stands stays true, and the first message after learning is not mistaken for a jump.

extension EditViewModel {

    // MARK: Start / stop

    /// Enters mapping mode. `sources` narrows what is learned (and what the window lists); nil keeps the last choice.
    /// Refused (false) while a project loads: the model is not stable and the filter consumes nothing then.
    @discardableResult
    func startControlLearning(sources: ControlLearn.Sources? = nil) -> Bool {
        guard !isLoadingProject else { return false }
        if let sources { controlLearn.sourceFilter = sources }
        controlLearn.pending = nil
        controlLearn.boundMappingID = nil
        controlLearn.lastResult = nil
        controlLearn.keyRefusal = nil
        controlLearn.active = true
        setControlMidiLearning(true)
        return true
    }

    /// Leaves mapping mode: the pending function is forgotten, the filter consumes only what is mapped again.
    func stopControlLearning() {
        controlLearn.reset()
        setControlMidiLearning(false)
    }

    // MARK: Designating a function

    /// Designates the function the next controller will drive. Does nothing outside mapping mode, for a function that does not
    /// exist (an orphan cannot be waited for) and for the one already pending — a fader being dragged says its name at every
    /// frame, and must not forget the controller it has just been bound to. Returns whether the function IS pending afterwards.
    @discardableResult
    func pickControlTarget(_ target: ControlTarget) -> Bool {
        guard controlLearn.active else { return false }
        guard controlTargetIsLearnable(target) else { return false }
        if controlLearn.pending == target { return true }
        controlLearn.pending = target
        controlLearn.boundMappingID = nil
        controlLearn.keyRefusal = nil
        controlLearn.picks += 1
        return true
    }

    /// Forgets the pending function (and the mapping it had just been bound to stays: it is made).
    func clearControlPending() {
        controlLearn.pending = nil
        controlLearn.boundMappingID = nil
    }

    /// What mapping mode accepts as a function: it must exist (the model's resolution) and a controller must be able to move it —
    /// not the two legacy trims, not the volume, pan, send or mute of a picture (it has no sound).
    func controlTargetIsLearnable(_ target: ControlTarget) -> Bool {
        guard controlTargetResolves(target) else { return false }
        switch target {
        case .param(let id, let ref):
            switch ref {
            case .chainInGain, .chainOutGain, .speed, .videoEffect: return false
            case .plugin: return true
            case .volume, .pan, .send: return find(id: id)?.isPicture == false
            }
        case .objectSwitch(let id, _):
            return find(id: id)?.isPicture == false
        case .stemPlugin, .action:
            return true
        }
    }

    /// The hook the touches call: designates `target` when mapping mode is on, costs one flag read when it is not.
    func learnTouched(_ target: ControlTarget) {
        guard controlLearn.active, !controlRuntime.isRescaling else { return }
        pickControlTarget(target)
    }

    /// A plugin parameter touched on a plugin NO object carries (`recordPluginParamTouch` found no owner): the one a BUS carries,
    /// a stem's or the Main's. An object's plugin reaches `recordAutomationTouch` instead.
    func learnTouchedPlugin(_ pluginKey: UUID, _ paramID: String) {
        guard controlLearn.active, !controlRuntime.isRescaling else { return }
        guard let stem = stems.first(where: { SoundObject.containsPlugin(pluginKey, in: $0.plugins) }) else { return }
        pickControlTarget(.stemPlugin(stemID: stem.id, pluginKey: pluginKey, paramID: paramID))
    }

    // MARK: Binding

    /// Whether two sources are the same physical control: the router's key (the live device they resolve to), the sources
    /// themselves when one of them has no live device.
    func sameControlSource(_ a: ControlSource, _ b: ControlSource) -> Bool {
        if let ka = controlKey(of: a), let kb = controlKey(of: b) { return ka == kb }
        return a == b
    }

    /// One event off the bus while mapping mode is on (@see `routeControlEvent`).
    func learnControlEvent(_ event: ControlEvent) {
        let learn = controlLearn
        // The router keeps its picture of the controls true, without serving any mapping.
        if let key = controlKey(of: event.source) {
            let env = ControlRouter.Environment(isActive: { _ in false }, currentUnits: { _ in nil })
            _ = controlRuntime.router.route(event, key: key, mappings: [], env: env)
        }
        // A control going back up never makes a mapping.
        if case .release = event.payload { return }
        // The filter says which family is listened to (a key that reaches here was found free by `learnKeyDown`).
        guard learn.sourceFilter.includes(event.source), let target = learn.pending else { return }
        let source = event.source

        // The function already has a mapping made by a controller since it was designated: another controller REPLACES that
        // source; the same one (a knob sends a hundred values on one turn) changes nothing.
        if let id = learn.boundMappingID, let bound = controlMapping(id: id) {
            if sameControlSource(bound.source, source) { return }
            if let twin = controlMappings.first(where: { $0.id != id && $0.target == target && sameControlSource($0.source, source) }) {
                // That pair is already a mapping of its own: the one just made gives way to it.
                removeControlMapping(id: id)
                controlRuntime.router.forget([id])
                learn.boundMappingID = twin.id
                learn.lastResult = .init(kind: .existing, mappingID: twin.id)
                learn.bindings += 1
                return
            }
            let wasDefault = bound.mode == ControlMapping.defaultMode(source: bound.source, target: bound.target)
            updateControlMapping(id: id) { m in
                m.source = source
                if wasDefault {
                    m.mode = ControlMapping.defaultMode(source: source, target: target)
                } else if m.mode == .continuous, !ControlMapping.allowsContinuous(source: source, target: target) {
                    m.mode = .toggle
                }
            }
            controlRuntime.router.forget([id])
            learn.lastResult = .init(kind: .replaced, mappingID: id)
            learn.bindings += 1
            return
        }

        // A first controller for this function: the pair may exist already (made in an earlier session of learning).
        if let twin = controlMappings.first(where: { $0.target == target && sameControlSource($0.source, source) }) {
            learn.boundMappingID = twin.id
            learn.lastResult = .init(kind: .existing, mappingID: twin.id)
            learn.bindings += 1
            return
        }
        let made = ControlMapping(source: source, target: target,
                                  mode: ControlMapping.defaultMode(source: source, target: target))
        addControlMapping(made)
        learn.boundMappingID = made.id
        learn.lastResult = .init(kind: .created, mappingID: made.id)
        learn.bindings += 1
    }
}
