import AppKit

// MARK: - A cut and the mappings aimed at what it cuts (docs/plan_midi_mapping.md 2.10 and 2.17, section 8 — increment 3b)
//
// The PURE half — who is concerned, the four answers, what each does, how it is replayed — is `MappingCutPlanner`
// (asserted with no screen by `tools/test_mapping_cut_planner.swift`). This file is the half that has a model, an
// engine, a history and a screen:
//
//  - ONE QUESTION PER GESTURE. A gesture that is about to leave two pieces of an object a mapping is aimed at asks ONCE,
//    BEFORE anything is cut (and before the undo point, and before ⌘X puts anything on the clipboard): Esc, or the
//    "Cancel" button, means the whole gesture does not happen — nothing moves, no undo point. The answer is held in the
//    runtime (`ControlRuntime.cutChoice`) for the length of the gesture and read by the two places that really split an
//    object in two: `cutCore` and the hole-split branch of `carveTimeRange`. So the zone deletions (⌫, ⌥⌫), the ripple,
//    the multi-object cut and ⌘X all share the one door, `mappingCutGesture`, and a gesture nested in another (⌘X calls
//    the delete) reuses the answer of the outer one instead of asking twice.
//  - A CUT THAT KEEPS ONE SIDE ASKS NOTHING (the Cut tool dragged): the mappings follow the piece that survives.
//  - WHEN NOBODY CAN BE ASKED — a script (`--headless`, or a dialogue policy other than `ask`) — nothing is shown. The
//    question goes into the journal (`app.dialogs`, kind `mapping_cut`) and the answer is the session's policy
//    (`mapping.set_cut_policy`, `left` unless a script said otherwise) or, over the API, the command's own
//    `mapping_on_cut`. NEVER `NSAlert` without an interface (@see `hasInterface`).
//  - THE EFFECT IS IN THE HISTORY. The mappings stay outside the undo — except for what the cut itself did to them. The
//    effect is attached to the undo point taken before the gesture (`EditSnapshot.mappingCuts`), applied backwards by ⌘Z
//    and forwards by ⌘⇧Z, and folded into the kept point when a transaction (`singleUndoStep`, `batch`) drops the points
//    its steps pushed. It names only the mappings it touched, so a mapping added or removed by the hand since is left
//    alone. It is NOT in what `isPatchable` compares: an undo is never turned into a rebuild by it (compare the
//    `automationTouchOrder` entry of CLAUDE.md).
//  - RUNTIME COHERENCE. The router keeps, per mapping, whether its last write synced and a toggle's last answer — both
//    are relative to a TARGET. A re-aimed mapping gets them forgotten (`ControlRouter.forget`); a copy starts with none
//    (it has a new id); the physical control's position (`lastValue`) is shared by the mappings of one source, so the
//    copy and the original both read the knob where it really is.
//
// What is NOT asked, deliberately: the cut at the two bounds of a time selection (`splitAtTimeSelectionBounds`) and the
// isolation of a time selection — those make fragments of what the hand just framed, the mappings stay on the left
// piece as they always did; and a mapping aimed at a DESCENDANT of a cut group (the question is about the objects the
// gesture cuts).

/// What the last gesture that met mappings did — for the API's answers and the tests.
struct MappingCutOutcome: Equatable {
    /// A question was put to the hand (a dialogue on screen).
    var asked = false
    /// The answer used (nil: the gesture met no mapping, or was cancelled).
    var choice: MappingCutChoice? = nil
    /// The hand said no (Esc / Cancel): nothing was cut.
    var cancelled = false
    var effect = MappingCutEffect()
}

extension EditViewModel {

    // MARK: Reading what is running

    /// The answer the running gesture holds. `.left` outside one: what the model has always done.
    var mappingCutChoice: MappingCutChoice { controlRuntime.cutChoice ?? .left }

    // MARK: The door of a gesture

    /// Runs `body` as ONE gesture towards the mappings: if `bothSurvive` (objects the gesture is going to leave in two
    /// pieces) are aimed at by a mapping, the answer is settled FIRST — by `override` (the API's `mapping_on_cut`), by the
    /// session's policy, or by asking — and held for the length of `body`. Returns nil, WITHOUT running `body`, when the
    /// hand cancelled. Nested in another gesture, it only runs `body`: the outer one has spoken.
    ///
    /// Call it BEFORE the gesture's `pushUndo` and before it copies anything: a cancelled cut must leave no trace.
    @discardableResult
    func mappingCutGesture<T>(bothSurvive candidates: @autoclosure () -> Set<UUID>,
                              override: MappingCutChoice? = nil, _ body: () -> T) -> T? {
        let rt = controlRuntime
        if rt.cutChoice != nil { return body() }
        rt.lastCutOutcome = MappingCutOutcome()
        var chosen = override ?? .left
        if !controlMappings.isEmpty {
            let objects = candidates()
            let affected = MappingCutPlanner.affected(controlMappings, objects: objects)
            if !affected.isEmpty {
                guard let answer = settleMappingCut(affected: affected, objects: objects, override: override) else {
                    rt.lastCutOutcome.cancelled = true
                    return nil
                }
                chosen = answer
            }
        }
        rt.cutChoice = chosen
        defer { rt.cutChoice = nil }
        return body()
    }

    /// The answer for these mappings: the command's, else the session's policy, else the hand's — and, when there is nobody
    /// to ask, `left` (what the model does by itself) with the question journalled. nil = the hand cancelled.
    private func settleMappingCut(affected: [ControlMapping], objects: Set<UUID>,
                                  override: MappingCutChoice?) -> MappingCutChoice? {
        let rt = controlRuntime
        if let override { rt.lastCutOutcome.choice = override; return override }
        if case .fixed(let c) = rt.cutPolicy { rt.lastCutOutcome.choice = c; return c }
        let (title, info) = mappingCutQuestionText(affected: affected, objects: objects)
        if cannotAsk(title, info, hint: "pass mapping_on_cut, or set mapping.set_cut_policy", kind: "mapping_cut",
                     objects: objects.map(\.uuidString).sorted(), mappings: affected.map(\.id.uuidString)) { return nil }
        guard dialogPolicy == .ask else {
            // Nobody to ask: the question is KEPT (a script can see it would have been put) and answered by the model's own
            // behaviour, which is the policy's default. A `left` is not a decision made in silence — it is what is written.
            recordDialog(title, info, answer: MappingCutChoice.left.rawValue, kind: "mapping_cut",
                         objects: objects.map(\.uuidString).sorted(), mappings: affected.map(\.id.uuidString))
            rt.lastCutOutcome.choice = .left
            return .left
        }
        rt.lastCutOutcome.asked = true
        guard let answer = askMappingCutQuestion(title: title, info: info) else { return nil }
        rt.lastCutOutcome.choice = answer
        return answer
    }

    // MARK: The question

    /// One line per mapping, at most this many: an object can carry a dozen and a dialogue taller than the screen cannot
    /// be answered.
    private static let maxMappingCutLines = 6

    private func mappingCutQuestionText(affected: [ControlMapping], objects: Set<UUID>) -> (title: String, info: String) {
        var lines = affected.prefix(Self.maxMappingCutLines).map { "\u{2022} " + mappingCutLine($0) }
        if affected.count > Self.maxMappingCutLines {
            lines.append(L("mapping.cut.more", affected.count - Self.maxMappingCutLines))
        }
        return (L("mapping.cut.title"),
                Ln("mapping.cut.info", affected.count, lines.joined(separator: "\n"), affected.count))
    }

    /// "CC 20 ch 1 → Volume — Kick": the source, then what it drives, then whose.
    private func mappingCutLine(_ m: ControlMapping) -> String {
        let source: String
        switch m.source {
        case .midiCC(_, let channel, let number):   source = "CC \(number) ch \(channel)"
        case .midiNote(_, let channel, let note):   source = "Note \(note) ch \(channel)"
        case .key(let chord):                       source = chord.display.isEmpty ? "key \(chord.keyCode)" : chord.display
        case .osc(let address):                     source = "OSC \(address)"
        }
        let what: String
        switch m.target {
        case .param(_, let ref):
            switch ref {
            case .volume:                           what = L("mapping.cut.param.volume")
            case .pan:                              what = L("mapping.cut.param.pan")
            case .send:                             what = L("mapping.cut.param.send")
            case .plugin(_, let paramID):           what = L("mapping.cut.param.plugin", paramID)
            case .chainInGain, .chainOutGain, .speed:       what = L("mapping.cut.param.gain")
            case .videoEffect(_, let key):          what = L("mapping.cut.param.plugin", key)
            }
        case .objectSwitch(_, .mute):               what = L("mapping.cut.param.mute")
        case .objectSwitch(_, .solo):               what = L("mapping.target.solo")
        case .stemPlugin(_, _, let paramID):        what = L("mapping.cut.param.plugin", paramID)
        case .action:                               what = ""
        }
        let owner = m.target.objectID.flatMap { find(id: $0) }.map { displayName(of: $0) } ?? ""
        return [source + " \u{2192} " + what, owner].filter { !$0.isEmpty }.joined(separator: " \u{2014} ")
    }

    /// The dialogue. Five buttons, the first the default (what the model did anyway), the last Esc: Left, Right, Both,
    /// Remove, Cancel. Only ever called with an interface and the `ask` policy (@see `settleMappingCut`).
    private func askMappingCutQuestion(title: String, info: String) -> MappingCutChoice? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.alertStyle = .informational
        let order: [MappingCutChoice] = [.left, .right, .both, .remove]
        for choice in order {
            // Literal keys, one per answer: `xcstrings.py orphans` reads the code for them.
            switch choice {
            case .left:   alert.addButton(withTitle: L("mapping.cut.left"))
            case .right:  alert.addButton(withTitle: L("mapping.cut.right"))
            case .both:   alert.addButton(withTitle: L("mapping.cut.both"))
            case .remove: alert.addButton(withTitle: L("mapping.cut.remove"))
            }
        }
        let cancel = alert.addButton(withTitle: L("common.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        Diag.log(.dlg, "question affichée : \(Diag.truncated(title, 80)) — \(Diag.truncated(info, 200))")
        let plugins = copiedPluginsAccessory()
        alert.accessoryView = plugins?.view
        let response = alert.runModal()
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard order.indices.contains(index) else {
            Diag.log(.dlg, "réponse : annuler")
            return nil
        }
        Diag.log(.dlg, "réponse : \(order[index].rawValue)")
        plugins?.accept()
        return order[index]
    }

    // MARK: Who a gesture is going to cut in two

    /// The objects of `ids` a cut at `t` leaves in two pieces (strictly inside them).
    func cutSplitCandidates(ids: [UUID], atTime t: Double) -> Set<UUID> {
        Set(ids.filter { id in
            guard let o = find(id: id) else { return false }
            return o.startTime < t && o.startTime + o.duration > t
        })
    }

    /// The objects hollowing [lo, hi] out of `lanes` leaves in two pieces: the ones the range falls strictly INSIDE
    /// (`carveTimeRange`'s hole-split branch). The same predicate as the carve, read from the same entries.
    func carveSplitCandidates(lo: Double, hi: Double, lanes: Set<Int>) -> Set<UUID> {
        Set(carveAffectedEntries(lo: lo, hi: hi, lanes: lanes).compactMap { e in
            e.absStart < lo && e.absStart + e.item.duration > hi ? e.item.id : nil
        })
    }

    /// The same for a ripple, which hollows out EVERY row of its scope (@see `rippleRemoveTimeRange`).
    func rippleSplitCandidates(lo: Double, hi: Double, container: UUID?, rows: Set<RippleRow>) -> Set<UUID> {
        guard hi - lo > 0.001 else { return [] }
        let scope = rippleScopeEntries(in: container)
        let onLanes = rippleOnLanes(scope: scope, rows: rows)
        guard !onLanes.isEmpty else { return [] }
        return carveSplitCandidates(lo: lo, hi: hi, lanes: onLanes)
    }

    // MARK: What a split does to the mappings

    /// The plugin ids of `old` against those of `new`, leaves paired by position (what a clone preserves) — the plugins, the
    /// instruments and the sends' chains, as `derivedCopy` pairs them.
    static func pluginRemap(from old: SoundObject, to new: SoundObject) -> [UUID: UUID] {
        var remap = SoundObject.pluginIDRemap(from: old.plugins, to: new.plugins)
        remap.merge(SoundObject.pluginIDRemap(from: old.instruments, to: new.instruments)) { a, _ in a }
        remap.merge(SendChain.pluginIDRemap(from: old.sends, to: new.sends)) { a, _ in a }
        return remap
    }

    /// An object has just been split: `id` is the LEFT piece (it kept the id), `newID` the right one, and `before` is the
    /// object as it was. `keeping` says which piece the caller is about to keep (nil = both). Re-aims, copies or removes the
    /// mappings accordingly — with the running gesture's answer for a division, and with NO question for a cut that keeps
    /// one side: the mapping follows the survivor.
    ///
    /// Call it right after `_splitInternal`, BEFORE the caller removes a piece.
    func noteMappingSplit(before: SoundObject, id: UUID, newID: UUID, keeping: CutKeepSide?) {
        guard controlMappings.contains(where: { $0.target.objectID == id }) else { return }
        let left = find(id: id), right = find(id: newID)
        let effect: MappingCutEffect
        switch keeping {
        case nil:
            guard let left, let right else { return }
            effect = MappingCutPlanner.plan(
                controlMappings,
                split: MappingCutPieces(original: id, right: newID,
                                        leftRemap: Self.pluginRemap(from: before, to: left),
                                        rightRemap: Self.pluginRemap(from: before, to: right)),
                choice: mappingCutChoice)
        case .left?:
            guard let left else { return }
            effect = MappingCutPlanner.plan(
                controlMappings,
                survivor: MappingCutSurvivor(original: id, survivor: id, remap: Self.pluginRemap(from: before, to: left)))
        case .right?:
            guard let right else { return }
            effect = MappingCutPlanner.plan(
                controlMappings,
                survivor: MappingCutSurvivor(original: id, survivor: newID, remap: Self.pluginRemap(from: before, to: right)))
        }
        applyMappingCutEffect(effect)
    }

    /// Lays an effect on the live mappings, files it with the undo point taken before the gesture, and tells the router the
    /// re-aimed mappings no longer talk about the target they had.
    private func applyMappingCutEffect(_ effect: MappingCutEffect) {
        let rt = controlRuntime
        rt.lastCutOutcome.effect.merge(effect)
        guard !effect.isEmpty else { return }
        controlMappings = effect.applied(to: controlMappings, reverse: false)
        rt.router.forget(Set(effect.retargeted.map(\.mapping)))
        // The point taken BEFORE the gesture is the last one on the stack (every caller has pushed it, and nothing pushes
        // another between the push and the split).
        if !undoStack.isEmpty { undoStack[undoStack.count - 1].mappingCuts.append(effect) }
        isDirty = true
    }

    // MARK: Undo and redo

    /// ⌘Z (`reverse`) and ⌘⇧Z of what a cut did to the mappings. Touches only the mappings the effects name.
    func applyMappingCutEffects(_ effects: [MappingCutEffect], reverse: Bool) {
        guard !effects.isEmpty else { return }
        let next = effects.applied(to: controlMappings, reverse: reverse)
        let moved = Set(effects.flatMap { $0.retargeted.map(\.mapping) })
        if next != controlMappings { controlMappings = next }
        controlRuntime.router.forget(moved)
        isDirty = true
    }

    /// Cuts the undo stack back to `depth` entries — a transaction dropping the points its steps pushed (`singleUndoStep`,
    /// `batch`, a consolidated object's session). What those steps did to the mappings must not be lost with them: the
    /// effects are returned, and (`foldingInto`) laid on the last KEPT point, the one whose transition now covers them.
    @discardableResult
    func truncateUndoStack(to depth: Int, foldingInto: Bool = true) -> [MappingCutEffect] {
        guard depth < undoStack.count else { return [] }
        let dropped = undoStack[depth...].flatMap(\.mappingCuts)
        if foldingInto, depth > 0, undoStack[depth - 1].loop == nil {
            undoStack[depth - 1].loop = undoStack[depth...].lazy.compactMap(\.loop).first
        }
        undoStack.removeSubrange(depth...)
        if foldingInto, !dropped.isEmpty, let last = undoStack.indices.last {
            undoStack[last].mappingCuts += dropped
        }
        return dropped
    }
}
