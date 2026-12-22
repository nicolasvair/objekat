import Foundation

// MARK: - The router: what a control event does to the mappings of its source
// (docs/plan_midi_mapping.md, 2.5 and 2.6 — increment 3)
//
// PURE. No model, no engine, no thread: it takes one `ControlEvent`, the mappings that listen to that source,
// two questions it cannot answer by itself (« is this target active here? », « what is its value now? ») and answers
// with the list of WRITES to make. Whoever calls it (`EditViewModel+ControlMapping`) owns everything with a side
// effect — resolving the target, the undo, the setters. That is what lets `tools/test_control_router.swift` assert
// the whole of it with no screen, and what will let it run off the main thread when the latency step asks for it.
//
// ═══ The two kinds of mapping ═══
//
//  - A CONTINUOUS mapping (a CC sweeping a parameter, mode `continuous`): the controller's value, 0…1, is inverted if
//    asked, laid on the travel `[min, max]` (linear in the target's units) and — when the target is not where the
//    controller is — brought across by the mapping's TAKEOVER:
//      · `jump`   the target takes the controller's value at once;
//      · `scaled` Ableton's « Value Scaling »: the target catches up in proportion and meets the controller at the
//                 ends of its travel (`p' = p + (c1 − c0)·(1 − p)/(1 − c0)` going up, `p − (c0 − c1)·p/c0` going down),
//                 and when the two already agree (within `syncTolerance`) it simply follows.
//    The FIRST message of a source (its position unknown) is ABSORBED: it fixes `c0` and writes nothing — for `jump`
//    and `scaled` alike. A source is remembered for as long as the router lives, whatever the tabs do: it is the
//    position of a physical knob.
//
//  - A BUTTON (everything else: a note, a key, a switch, an action, or any mode but `continuous`): there is no
//    setting « button » — `isButton` DERIVES it (plan 2.6). Pressed = a CC ≥ 0.5 (64 of 127), a note-on, a key down;
//    what acts is the RISING edge. A button has no takeover and is never absorbed (a push-button's first message
//    must act). `toggle`: a switch flips, a continuous target alternates between `max` and `min`; `momentary`:
//    pressed = `max` (a switch: on), released = `min` (off); an action runs on the rising edge, whatever its mode.
//
// ═══ What is kept ═══
//
// Per SOURCE: the last continuous value (`c0`) and whether it was pressed. Per MAPPING: whether it synced on its last
// write, the toggle's last answer, and whether a momentary press is still engaged. None of it is saved and none of it
// is ever the model's: it lives and dies with the router (`reset()`).
//
// A momentary RELEASE acts even when the target is no longer active — otherwise holding a mute while the head leaves
// the object would leave it muted for good. It acts only if the press did (`engaged`).

struct ControlRouter {

    // MARK: Sources, normalised

    /// A source as the router tells two of them apart: the LIVE device id (not the project's remembered name — a
    /// mapping and an event meet on the device that is really plugged in), channel and number; or a key chord.
    enum Key: Hashable {
        case cc(device: String, channel: Int, number: Int)
        case note(device: String, channel: Int, note: Int)
        case key(keyCode: UInt16, modifiers: KeyModifiers)
        case osc(address: String)
    }

    /// The router's key for a source. `device` says which live device a `MidiDeviceRef` stands for (nil = not there, or
    /// not a legitimate source): a mapping on a device that is absent gets no key and stays inert.
    static func key(of source: ControlSource, device: (MidiDeviceRef) -> String?) -> Key? {
        switch source {
        case .midiCC(let d, let channel, let number):
            return device(d).map { .cc(device: $0, channel: channel, number: number) }
        case .midiNote(let d, let channel, let note):
            return device(d).map { .note(device: $0, channel: channel, note: note) }
        case .key(let chord):
            return .key(keyCode: chord.keyCode, modifiers: chord.modifiers)
        case .osc(let address):
            return .osc(address: address)
        }
    }

    // MARK: What the router asks, and what it answers

    /// The two things the router cannot know.
    struct Environment {
        /// Is this target active HERE — under the head, an infinite bus, a stem, an action — and does it exist?
        var isActive: (ControlTarget) -> Bool
        /// The target's value NOW, in its own units (dB, −1…1, 0…1 for a plugin; a switch is 1 when on). nil = unknown.
        var currentUnits: (ControlTarget) -> Float?
    }

    enum Value: Equatable {
        /// A continuous target, in its own units.
        case units(Float)
        /// A switch: on (true) or off.
        case flag(Bool)
        /// An action: run it.
        case trigger
    }

    struct Write: Equatable {
        let mappingID: UUID
        let target: ControlTarget
        let value: Value
        /// The release of a momentary mapping (the press pushed the undo point, the release never does).
        let isRelease: Bool
        /// Written by a button (a press, a toggle) and not by a sweeping knob: a press is a gesture of its own and
        /// takes an undo point of its own, a knob's movement is coalesced (@see `ControlUndoCoalescer`).
        let isButton: Bool
    }

    // MARK: The state

    /// Two positions closer than this are the same one — half a step of a 7-bit controller, which also swallows the
    /// 0.1 dB the volume is rounded to.
    static let syncTolerance: Float = 0.5 / 127

    /// The last continuous value each source sent (0…1, as sent — before any inversion).
    private(set) var lastValue: [Key: Float] = [:]
    /// Whether each source is pressed (the edge detector).
    private(set) var pressed: [Key: Bool] = [:]
    /// Per mapping: did its last write put the target on the controller's position?
    private(set) var synced: [UUID: Bool] = [:]
    /// Per mapping: the toggle's last answer (true = went to `max` / on).
    private(set) var toggleOn: [UUID: Bool] = [:]
    /// Momentary mappings whose press acted and whose release is still to come.
    private(set) var engaged: Set<UUID> = []

    init() {}

    mutating func reset() { self = ControlRouter() }

    /// The controller was told where to stand (the feedback sent it `value`, 0…1 as a message carries it): from now on it IS
    /// there, so the next message moves on from that position — a takeover measured against the knob's old place would
    /// lurch — and a first message is no longer needed to learn where the knob is.
    mutating func controllerSet(_ key: Key, to value: Float) {
        lastValue[key] = Swift.min(Swift.max(value, 0), 1)
    }

    /// Forgets what is kept for mappings that are gone.
    mutating func prune(keeping ids: Set<UUID>) {
        synced = synced.filter { ids.contains($0.key) }
        toggleOn = toggleOn.filter { ids.contains($0.key) }
        engaged = engaged.intersection(ids)
    }

    /// Forgets what is kept about these mappings' TARGETS — whether the last write synced, the toggle's last answer — because
    /// a cut has just aimed them (or their copies) at another object (increment 3b, plan 2.17). What stays is what belongs to
    /// the PHYSICAL control and not to the target: the source's last value and pressed state (the knob is where it is), and a
    /// momentary press still held (its release must still be heard).
    mutating func forget(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        synced = synced.filter { !ids.contains($0.key) }
        toggleOn = toggleOn.filter { !ids.contains($0.key) }
    }

    // MARK: The button rule (2.6)

    /// A mapping is a button as soon as its mode is not `continuous`, or its target is a switch or an action, or its
    /// source is a note or a key. Derived, never stored (`effectiveMode` already folds the last two into the first).
    static func isButton(_ m: ControlMapping) -> Bool { m.effectiveMode != .continuous }

    /// The one boolean reading of an event: a CC at 0.5 or more (64 of 127), a note-on, a key down.
    static func pressed(_ event: ControlEvent) -> Bool {
        switch event.payload {
        case .value(let v): return v >= 0.5
        case .press:        return true
        case .release:      return false
        }
    }

    // MARK: Routing

    /// What `event` (from `key`) does to `mappings` — the mappings that listen to that source, in the project's
    /// order. Updates the state; returns the writes to make, in the same order.
    mutating func route(_ event: ControlEvent, key: Key, mappings: [ControlMapping], env: Environment) -> [Write] {
        let pressedNow = Self.pressed(event)
        let wasPressed = pressed[key] ?? false
        pressed[key] = pressedNow
        let rising = pressedNow && !wasPressed
        let falling = !pressedNow && wasPressed

        var c1: Float? = nil
        if case .value(let v) = event.payload { c1 = Swift.min(Swift.max(v, 0), 1) }
        let c0 = lastValue[key]
        if let c1 { lastValue[key] = c1 }

        var writes: [Write] = []
        for m in mappings {
            if Self.isButton(m) {
                writes += buttonWrites(m, rising: rising, falling: falling, env: env)
            } else if let c1 {
                if let w = continuousWrite(m, c0: c0, c1: c1, env: env) { writes.append(w) }
            }
        }
        return writes
    }

    // MARK: Buttons

    private mutating func buttonWrites(_ m: ControlMapping, rising: Bool, falling: Bool,
                                       env: Environment) -> [Write] {
        func write(_ value: Value, release: Bool = false) -> [Write] {
            [Write(mappingID: m.id, target: m.target, value: value, isRelease: release, isButton: true)]
        }

        // A momentary release comes first: it acts if its press did, active or not.
        if falling, m.effectiveMode == .momentary, engaged.remove(m.id) != nil {
            switch m.target {
            case _ where m.target.isStageMute:
                return write(.units(0), release: true)
            case .objectSwitch:
                return write(.flag(false), release: true)
            case .param, .stemPlugin:
                guard let b = ControlTargetLaw.bounds(of: m) else { return [] }
                return write(.units(m.invert ? b.max : b.min), release: true)
            case .action:
                return []
            }
        }
        guard rising, env.isActive(m.target) else { return [] }

        switch m.target {
        case .action:
            return write(.trigger)

        case .objectSwitch:
            if m.effectiveMode == .momentary {
                engaged.insert(m.id)
                return write(.flag(true))
            }
            let on = (env.currentUnits(m.target) ?? 0) >= 0.5
            toggleOn[m.id] = !on
            return write(.flag(!on))

        // A gain stage's mute: the object's mute, written as the 0 / 1 of a plugin parameter.
        case _ where m.target.isStageMute:
            if m.effectiveMode == .momentary {
                engaged.insert(m.id)
                return write(.units(1))
            }
            let on = env.currentUnits(m.target).map { $0 >= 0.5 } ?? (toggleOn[m.id] ?? false)
            toggleOn[m.id] = !on
            return write(.units(on ? 0 : 1))

        case .param, .stemPlugin:
            guard let b = ControlTargetLaw.bounds(of: m) else { return [] }
            // « Inverser » swaps the two ends a press goes to.
            let high = m.invert ? b.min : b.max
            let low  = m.invert ? b.max : b.min
            if m.effectiveMode == .momentary {
                engaged.insert(m.id)
                return write(.units(high))
            }
            // A toggle goes to the end the target is NOT at; where it is unknown, to the other one than last time.
            let atHigh: Bool
            if let cur = env.currentUnits(m.target) {
                atHigh = ControlTargetLaw.normalized(forUnits: cur, min: low, max: high) >= 0.5
            } else {
                atHigh = toggleOn[m.id] ?? false
            }
            toggleOn[m.id] = !atHigh
            return write(.units(atHigh ? low : high))
        }
    }

    // MARK: An edit of the travel

    /// The write that lays a continuous mapping's target where the controller STANDS, on the mapping's travel as it is now: what
    /// an edit of Min or Max makes at once, without waiting for the next message. nil when the knob's position is not
    /// known (it never moved), for a button, and for a target that is not active. The takeover has nothing to say here: the
    /// target goes to the controller's position, so it is synced afterwards.
    mutating func rescale(_ m: ControlMapping, key: Key, env: Environment) -> Write? {
        guard !Self.isButton(m), let b = ControlTargetLaw.bounds(of: m), let c = lastValue[key],
              env.isActive(m.target) else { return nil }
        synced[m.id] = true
        return Write(mappingID: m.id, target: m.target,
                     value: .units(ControlTargetLaw.units(forNormalized: m.invert ? 1 - c : c, min: b.min, max: b.max)),
                     isRelease: false, isButton: false)
    }

    // MARK: Continuous

    private mutating func continuousWrite(_ m: ControlMapping, c0: Float?, c1: Float,
                                          env: Environment) -> Write? {
        // A continuous mapping always has a travel (a switch or an action is a button).
        guard let b = ControlTargetLaw.bounds(of: m) else { return nil }
        guard env.isActive(m.target) else { return nil }
        // The position of the knob is unknown: this first message only says where it is.
        guard let c0 else { return nil }

        // Inverted, everything below is the mirror image of the straight case, so the formulas stay one.
        let n1 = m.invert ? 1 - c1 : c1
        let n0 = m.invert ? 1 - c0 : c0

        var p1 = n1
        if m.takeover == .scaled, let cur = env.currentUnits(m.target) {
            let p = ControlTargetLaw.normalized(forUnits: cur, min: b.min, max: b.max)
            if abs(p - n0) >= Self.syncTolerance {
                if n1 > n0 {
                    p1 = n0 < 1 ? p + (n1 - n0) * (1 - p) / (1 - n0) : n1
                } else if n1 < n0 {
                    p1 = n0 > 0 ? p - (n0 - n1) * p / n0 : n1
                } else {
                    p1 = p
                }
            }
        }
        p1 = Swift.min(Swift.max(p1, 0), 1)
        synced[m.id] = abs(p1 - n1) < Self.syncTolerance
        return Write(mappingID: m.id, target: m.target,
                     value: .units(ControlTargetLaw.units(forNormalized: p1, min: b.min, max: b.max)),
                     isRelease: false, isButton: false)
    }
}
