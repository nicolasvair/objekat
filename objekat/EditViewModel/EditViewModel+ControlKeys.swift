import AppKit

// MARK: - The computer keyboard as a control source (docs/plan_midi_mapping.md, 2.12 — increment 8)
//
// A user mapping can name a KEY of the computer keyboard (« F5 toggles the loop », « ⌥1 mutes this object »). Three doors, one
// pure decision (`UserKeyRouter`) and the catalogue of what the app already uses (`AppShortcutCatalog`):
//
//  1. LEARNING (`learnKeyDown`). With a function pending and the filter on keys, the monitor hands every keyDown here BEFORE
//     the computer keyboard and the app's shortcuts: a taken key is REFUSED (the app does not act on it), a bare Esc forgets
//     the function, a free key becomes the mapping. With nothing pending the keyboard keeps its behaviour (plan 2.11).
//  2. USE (`userKeyDown`). After the app has declined a key, a mapped one is published on the bus as a press; the release
//     (`userKeyUp`) is found again BY KEY CODE in the table of held keys, so that a momentary mapping can never stay stuck.
//  3. LOSING THE FOCUS (`releaseAllControlKeys`): every held key is released, as a note-off for every held computer note.
//
// WHAT THE MONITOR MUST NOT DO is the whole point of the increment, and the whole reason for the catalogue: the monitor's
// `handleKeyDown` has a final `return event` that is NOT « nobody used this » (⌫, Esc, the arrows, `m`… act asynchronously and
// fall through). A key is therefore served to a user mapping only if the CATALOGUE says the app does not use it — the route
// table of the mappings leaves every mapping in conflict out (`controlKeyConflicts`), so such a key finds nothing here.
//
// Nothing in this file is saved, and nothing is in the undo: what a key WRITES goes through the router's own doors (an undo
// point for a press, none for a release), exactly as for a MIDI note.

extension KeyModifiers {
    /// The held modifiers of an event: ⌘ ⇧ ⌥ ⌃ and nothing else (caps lock, fn and the arrows' stamp are not a hand holding one).
    init(_ flags: NSEvent.ModifierFlags) {
        var set = KeyModifiers()
        if flags.contains(.command) { set.insert(.command) }
        if flags.contains(.shift)   { set.insert(.shift) }
        if flags.contains(.option)  { set.insert(.option) }
        if flags.contains(.control) { set.insert(.control) }
        self = set
    }
}

/// What a key did when it reached the user's keys (the monitor's and the API's answer).
struct UserKeyOutcome: Equatable {
    /// What was done with it, for the API and the tests:
    ///  - `learn_cancel`   a bare Esc forgot the pending function;
    ///  - `learn_refused`  a taken key was refused (see `ControlLearn.keyRefusal`);
    ///  - `learn_accepted` a free key was published as the controller of the pending function;
    ///  - `repeat`         the auto-repeat of a key we hold: swallowed;
    ///  - `user`           a mapping took the press;
    ///  - `passed`         not ours (no mapping, or mapping mode is on): the key goes on as it always did.
    var kind: String
    /// The monitor returns nil: nothing else is to see this key.
    var consumed: Bool
    /// What the chord is for the user's mappings, as decided against the project now.
    var decision: UserKeyDecision = .none
    /// The mappings the press was routed to (none for a learn).
    var mappingIDs: [UUID] = []
}

extension EditViewModel {

    // MARK: The catalogue, the layout, a chord

    /// The catalogue as it stands now: the declared entries, and — with an interface — the main menu's live items on top.
    func appShortcutCatalog() -> AppShortcutCatalog {
        let live = MenuShortcutScan.entries()
        return live.isEmpty ? AppShortcutCatalog() : AppShortcutCatalog().adding(live)
    }

    /// What a physical key types in the layout in force.
    func controlTypedKeys(_ keyCode: UInt16) -> TypedKeys {
        KeyboardLayoutWatcher.shared.typedKeys(forKeyCode: keyCode)
    }

    /// A chord with its label (« ⌥F5 ») written for the layout in force.
    func controlKeyChord(keyCode: UInt16, modifiers: KeyModifiers) -> KeyChord {
        let typed = controlTypedKeys(keyCode)
        return KeyChord(keyCode: keyCode, modifiers: modifiers,
                        display: KeyChordDisplay.string(keyCode: keyCode, modifiers: modifiers, plain: typed.plain))
    }

    /// What a key is for the user's mappings, against the project and the app now.
    func controlKeyDecision(of chord: KeyChord) -> UserKeyDecision {
        UserKeyRouter.decide(chord: chord, typed: controlTypedKeys(chord.keyCode), catalog: appShortcutCatalog(),
                             mappings: controlMappings)
    }

    /// What the app (or the system, or the computer keyboard) already uses a key for, in words: « Couper (C) ».
    func controlKeyTakenLabel(_ d: UserKeyDecision) -> String {
        switch d {
        case .app(let s), .system(let s): return s.literalLabel ?? L(s.labelKey)
        case .reservedComputerKeyboard:   return L("shortcut.reserved.computerKeyboard")
        case .user, .none:                return ""
        }
    }

    /// The mappings whose key is in conflict with the app, and with what: they are inert and flagged.
    func controlKeyConflicts() -> [UUID: UserKeyDecision] {
        guard controlMappings.contains(where: { $0.source.isKey }) else { return [:] }
        return UserKeyRouter.conflicts(in: controlMappings, typed: { controlTypedKeys($0) }, catalog: appShortcutCatalog())
    }

    /// The conflict of one mapping (nil = none), read from the table the router uses.
    func controlKeyConflict(of id: UUID) -> UserKeyDecision? {
        _ = controlRouteTable()
        return controlRuntime.keyConflicts[id]
    }

    // MARK: Learning

    /// A keyDown while mapping mode waits for a key. nil: the learning does not want it (not in mapping mode, the filter is MIDI
    /// only, or no function is pending) — the key follows its usual path.
    func learnKeyDown(keyCode: UInt16, modifiers: KeyModifiers, isRepeat: Bool) -> UserKeyOutcome? {
        let learn = controlLearn
        guard learn.active, learn.sourceFilter.includesKeys, learn.pending != nil, !isLoadingProject else { return nil }
        let chord = controlKeyChord(keyCode: keyCode, modifiers: modifiers)
        let typed = controlTypedKeys(keyCode)
        let catalog = appShortcutCatalog()
        switch UserKeyRouter.learnDecision(chord: chord, typed: typed, catalog: catalog) {
        case .cancelPending:
            if !isRepeat { clearControlPending(); learn.keyRefusal = nil }
            return UserKeyOutcome(kind: "learn_cancel", consumed: true)

        case .refused(let why):
            if !isRepeat {
                learn.keyRefusal = keyRefusal(for: chord, why)
                learn.keyRefusals += 1
            }
            return UserKeyOutcome(kind: "learn_refused", consumed: true, decision: why)

        case .accept:
            learn.keyRefusal = nil
            let rt = controlRuntime
            let step = rt.heldKeys.keyDown(keyCode: keyCode, modifiers: modifiers, isRepeat: isRepeat,
                                           display: chord.display, isUser: { _ in true })
            publishKeyStep(step)
            return UserKeyOutcome(kind: step.press == nil ? "repeat" : "learn_accepted", consumed: true)
        }
    }

    private func keyRefusal(for chord: KeyChord, _ d: UserKeyDecision) -> ControlLearn.KeyRefusal {
        switch d {
        case .app(let s):  return .init(key: chord.display, kind: "app", label: controlKeyTakenLabel(d), shortcutID: s.id)
        case .system(let s): return .init(key: chord.display, kind: "system", label: controlKeyTakenLabel(d), shortcutID: s.id)
        default:           return .init(key: chord.display, kind: "reserved", label: "", shortcutID: "")
        }
    }

    // MARK: Use

    /// A keyDown the app declined (the monitor calls this after `handleKeyDown`, the API through `mapping.key`). True when a
    /// mapping took it: the monitor then consumes the key. Never in mapping mode (learning serves it: the router drives nothing).
    func userKeyDown(keyCode: UInt16, modifiers: KeyModifiers, isRepeat: Bool) -> UserKeyOutcome {
        guard !isLoadingProject, !controlLearn.active else { return UserKeyOutcome(kind: "passed", consumed: false) }
        let rt = controlRuntime
        let key = ControlRouter.Key.key(keyCode: keyCode, modifiers: modifiers)
        let mappings = controlRouteTable()[key] ?? []
        let claimed = controlScriptOwner(of: key) != nil       // a key a controller script holds is taken like a mapped one
        let step = rt.heldKeys.keyDown(keyCode: keyCode, modifiers: modifiers, isRepeat: isRepeat,
                                       isUser: { _ in !mappings.isEmpty || claimed })
        publishKeyStep(step)   // a press whose key was still held lets the old one go first
        if step.press == nil {
            if step.consumed { rt.keyRepeatsSwallowed += 1 }
            return UserKeyOutcome(kind: step.consumed ? "repeat" : "passed", consumed: step.consumed,
                                  mappingIDs: mappings.map(\.id))
        }
        return UserKeyOutcome(kind: "user", consumed: true, mappingIDs: mappings.map(\.id))
    }

    /// A keyUp: finds the key in the table of those held and publishes its release. True when it was one of ours.
    @discardableResult
    func userKeyUp(keyCode: UInt16) -> Bool {
        let rt = controlRuntime
        guard let chord = rt.heldKeys.keyUp(keyCode: keyCode) else { return false }
        rt.keyReleases += 1
        publishKey(chord, press: false)
        return true
    }

    /// The app lost the keyboard (⌘-Tab, a system dialogue): every key we hold is let go, so that nothing stays pressed.
    func releaseAllControlKeys() {
        let rt = controlRuntime
        for chord in rt.heldKeys.releaseAll() {
            rt.keyForcedReleases += 1
            publishKey(chord, press: false)
        }
    }

    // MARK: Publishing

    private func publishKeyStep(_ step: UserKeyState.Step) {
        let rt = controlRuntime
        for chord in step.releases {
            rt.keyForcedReleases += 1
            publishKey(chord, press: false)
        }
        if let chord = step.press {
            rt.keyPresses += 1
            publishKey(chord, press: true)
        }
    }

    private func publishKey(_ chord: KeyChord, press: Bool) {
        installControlRouting()
        let event = ControlEvent(source: .key(chord), payload: press ? .press(velocity: 1) : .release,
                                 timestamp: ProcessInfo.processInfo.systemUptime)
        controlBus.publish(event, origin: .key)
    }
}
