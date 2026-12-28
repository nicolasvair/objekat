import Foundation
import AppKit

extension EditViewModel {

    // MARK: - Creating an aux

    /// Creates an AUX object (receive-only) from a time selection:
    /// its window = the selection's range, on the topmost lane of the selection.
    func createAuxFromTimeSelection(_ sel: TimeSelection) {
        let t1 = sel.timeRange.lowerBound
        let t2 = sel.timeRange.upperBound
        guard t2 > t1 else { return }
        // sel.lanes = display lanes: an open group shifts the display lanes, so the
        // aux is routed through placeClip (a top-level base lane, or a child if the display lane
        // falls inside the child range of an open group) instead of using the raw lane.
        let displayLane = sel.lanes.min() ?? 0
        let aux = SoundObject(startTime: t1, duration: t2 - t1, lane: displayLane, kind: .aux)
        // An aux is not a MIDI clip: an instrument group refuses it (E5), before any undo point.
        if refusesPlacing([aux], snapshot: laneEntries) { return }
        pushUndo()
        let placed = placeClip(aux, snapshot: laneEntries)   // model + syncAdd → engineAddAux
        selectedIDs = [placed.id]
        timeSelection = nil
        isDirty = true
    }

    // MARK: - Auxes & overlap

    /// Every AUX object in the project (top-level AND children of groups), absolute positions.
    /// CACHED until `items` next changes (@see `allAuxesCache`): the inspector's multiple selection
    /// and the Send tool read it for every sender.
    var allAuxes: [SoundObject] {
        // Read through the observable property, cache or not (@see find(id:)).
        _ = items
        if let allAuxesCache { return allAuxesCache }
        let auxes = allClips.filter(\.isAux)
        allAuxesCache = auxes
        return auxes
    }

    // MARK: - The scope of a send
    //
    // docs/plan_sends_rework.md §A.3, and ONE place for the rule: `BridgeScope` (`SendIndex` for the
    // questions per pair, `plan` for the whole). Every send goes through the audio bridge: a tap per
    // send, read by the aux's return, whatever the depth of the sender and of the aux. So the only
    // question left is the STEM: an object reaches any aux of its own stem or of the Main, in any
    // group, at any depth. What it does NOT reach:
    //   • an aux in another stem (`outOfStem`) — two sibling stems cannot see each other, which is
    //     what makes a reverb shared at the Main possible and nothing else;
    //   • an aux inside the group that SENDS (`ancestorSource`): the aux's output is already summed
    //     into the group's own — that is a loop, excluded outright;
    //   • anything that is not an aux (`hostNotAux`); a stem or the Main never sends;
    //   • for an AUX sender (format 42): an aux in a group of its own level or deeper (`auxDescends` —
    //     that group runs BEFORE the aux, always a loop). The rest is the same scope as an object's.
    // A send is also refused `cycle` when the keys already laid make the aux's return run BEFORE the
    // sender — a scheduling loop, decided by the plan, not here (@see `sendStatus`).
    // Accepted costs: the wet of an aux outside the sender's group does not obey the group's fader,
    // FX or fades (Q-U1b) — but the group's MUTE silences it (Q-U1, @see `sendIsGated`) — and a send
    // that goes UP leaves its stem (out of its meter, out of its bounce).
    // Sends out of scope stay in the model, silent. We merely stop offering them.

    /// True if a send from `objectID` towards `auxID` is within the STATIC scope (the cycle apart:
    /// @see `sendStatus`).
    func canRouteSend(from objectID: UUID, to auxID: UUID) -> Bool {
        sendScopeIndex.staticRefusal(sender: objectID, aux: auxID) == nil
    }

    /// What the bridge says about the send `objectID` → `auxID`: `off` (not alive), `active` (the plan
    /// lays it) or `refused` with why — the static rules from the model right now, the scheduling
    /// loop from the last sync's plan (or `status`, a reading computed by `sendStatusNow()`).
    func sendStatus(from objectID: UUID, to auxID: UUID,
                    using status: [SendKey: BridgeScope.Refusal]? = nil) -> SendStatus {
        guard let obj = find(id: objectID),
              let send = obj.sends.first(where: { $0.auxID == auxID }) else { return .off }
        guard isSendAlive(send, on: obj) else {
            return send.refusal.flatMap(BridgeScope.Refusal.init(rawValue:)).map { .refused($0) } ?? .off      // put off by a gesture
        }
        if let why = sendScopeIndex.staticRefusal(sender: objectID, aux: auxID) { return .refused(why) }
        if let why = (status ?? sendRouteStatus)[SendKey(sender: objectID, aux: auxID)] { return .refused(why) }
        return .active
    }

    /// True if the plan has not refused the send (`sendRouteStatus` holds the last sync's verdicts — the
    /// scheduling loops) AND the static scope allows it. What the readers of "who actually feeds this aux"
    /// ask (`activeSenders`, the solo closure): the same answer as the wires drawn on the timeline.
    func sendIsAcceptedByPlan(from objectID: UUID, to auxID: UUID) -> Bool {
        guard canRouteSend(from: objectID, to: auxID) else { return false }
        return sendRouteStatus[SendKey(sender: objectID, aux: auxID)] == nil
    }

    /// The reasons the bridge would refuse a send from `sender` towards each of `auxIDs` — the static
    /// rules AND a scheduling loop with the keys already laid — as if it were appended last (an alive
    /// send to the same aux answers nil unless it IS the loop). One construction of the plan's graphs
    /// for the lot. Only the refused ones have an entry.
    func sendRefusals(from sender: UUID, among auxIDs: Set<UUID>) -> [UUID: BridgeScope.Refusal] {
        guard !auxIDs.isEmpty else { return [:] }
        let topology = bridgeTopology()
        var out: [UUID: BridgeScope.Refusal] = [:]
        for entry in BridgeScope.sendCandidates(sender: sender, nodes: topology.nodes, routes: topology.routes,
                                                among: auxIDs) {
            if let why = entry.refusal { out[entry.id] = why }
        }
        return out
    }

    /// Would a send from `objectID` towards `auxID` be refused if it were created now? nil = no. A send
    /// that is already alive is never "created": it is accepted or refused by the plan, and says so
    /// in `sendStatus`. What the doors of the HAND ask before laying a NEW send (Q-U10).
    func sendCreationRefusal(from objectID: UUID, to auxID: UUID) -> BridgeScope.Refusal? {
        if let why = sendScopeIndex.staticRefusal(sender: objectID, aux: auxID) { return why }
        if let obj = find(id: objectID), let send = obj.sends.first(where: { $0.auxID == auxID }),
           isSendAlive(send, on: obj) { return nil }
        return sendRefusals(from: objectID, among: [auxID])[auxID]
    }

    /// The hand's check before it LAYS a send (Q-U10): true = go ahead. A refused creation beeps (at
    /// most every half second: a drag asks on every frame) and the model is left untouched; the reason
    /// is what the greyed row says (`SendRow.refusal`, the signal view's tooltip).
    @discardableResult
    func handMayCreateSend(from objectID: UUID, to auxID: UUID) -> Bool {
        guard sendCreationRefusal(from: objectID, to: auxID) != nil else { return true }
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastSendRefusalBeep > 0.5 { NSSound.beep(); lastSendRefusalBeep = now }
        return false
    }

    /// The offer's order (Q-U3): the auxes of the sender's own group first, then the other auxes of its
    /// stem, then those of the Main. @see `BridgeScope.SendIndex.offerTier`.
    private func stableByOfferTier(_ auxes: [SoundObject], sender: SoundObject) -> [SoundObject] {
        guard auxes.count > 1 else { return auxes }
        let index = sendScopeIndex
        var keyed: [(tier: Int, offset: Int, aux: SoundObject)] = []
        keyed.reserveCapacity(auxes.count)
        for (offset, aux) in auxes.enumerated() {
            keyed.append((tier: index.offerTier(sender: sender.id, aux: aux.id), offset: offset, aux: aux))
        }
        keyed.sort { l, r in
            if l.tier != r.tier { return l.tier < r.tier }
            return l.offset < r.offset
        }
        return keyed.map { $0.aux }
    }

    /// The auxes whose window overlaps the object `objectID` in time AND that are within its
    /// scope — they are the only ones a send makes sense towards (the toggle is shown
    /// only for them). @see canRouteSend
    func overlappingAuxes(for objectID: UUID) -> [SoundObject] {
        guard let obj = find(id: objectID) else { return [] }
        return sendScope(forSenders: [obj])[objectID] ?? []
    }

    /// `overlappingAuxes(for:)` for MANY senders at once: per sender, the auxes whose window
    /// overlaps it in time AND that are within its scope (@see `canRouteSend`), ordered by START
    /// (ties by position in `allAuxes`, which is the project's own order). A sender with nothing to
    /// send to has no entry (an aux sends too, since format 42).
    ///
    /// The cost is the point, the same as `sendToolAuxes(forObjects:)` and for the same reasons:
    /// asked sender by sender it was O(K·A·N) — every pair paid a `find` and two `parentGroup`
    /// walks of the whole tree — which froze the inspector for 38 s on a 178-object selection of a
    /// 4 000-object project. Here the auxes are collected and sorted ONCE, the parents come from
    /// the cached `parentIDMap()`, and a pair costs a couple of comparisons.
    func sendScope(forSenders senders: [SoundObject]) -> [UUID: [SoundObject]] {
        let auxes = allAuxes
        guard !auxes.isEmpty else { return [:] }
        // By start, stably: the position in `allAuxes` settles a tie, which a bare `sorted` would
        // leave to chance.
        let ordered = auxes.enumerated().sorted { l, r in
            if l.element.startTime != r.element.startTime { return l.element.startTime < r.element.startTime }
            return l.offset < r.offset
        }.map(\.element)
        return reachableAuxes(forSenders: senders, ordered: ordered)
    }

    /// The scope test shared by `sendScope` and `sendToolAuxes(forObjects:)`: for each sender, the
    /// auxes of `ordered` it can reach (time overlap AND scope), in that order but grouped by offer
    /// tier (@see `stableByOfferTier`). @see `canRouteSend`, of which this is the batch form — the
    /// equivalence is asserted by `debug.selection_send_scope`.
    private func reachableAuxes(forSenders senders: [SoundObject], ordered: [SoundObject]) -> [UUID: [SoundObject]] {
        guard !senders.isEmpty, !ordered.isEmpty else { return [:] }
        let index = sendScopeIndex
        var result: [UUID: [SoundObject]] = [:]
        for s in senders {
            let oStart = s.startTime
            let oEnd = s.startTime + s.duration
            let reachable = ordered.filter { aux in
                guard aux.id != s.id else { return false }
                guard index.staticRefusal(sender: s.id, aux: aux.id) == nil else { return false }
                // An infinite aux: a bus always active → it overlaps any sender, and an infinite aux
                // SENDER overlaps any aux.
                if aux.isInfiniteBus || s.isInfiniteBus { return true }
                return aux.startTime < oEnd && (aux.startTime + aux.duration) > oStart
            }
            if !reachable.isEmpty { result[s.id] = stableByOfferTier(reachable, sender: s) }
        }
        return result
    }

    /// The auxes overlapping the object, ordered by vertical position (display lane) top → bottom.
    /// That is the order of the Send tool's knob rows. An aux has them only once it SENDS
    /// (`SoundObject.showsSendButtons`): see the head of `sendToolAuxes(forObjects:)`.
    func sendToolAuxes(for objectID: UUID) -> [SoundObject] {
        guard let obj = find(id: objectID) else { return [] }
        return sendToolAuxes(forObjects: [obj])[objectID] ?? []
    }

    /// The same offer for ANY sender, an aux included — what the "Send to…" menu lists (an aux sends
    /// since format 42). The Aux tool reads `sendToolAuxes`, which leaves out an aux that sends nothing
    /// yet (no send button on an aux block until a send exists, D3).
    func sendOfferAuxes(for objectID: UUID) -> [SoundObject] {
        guard let obj = find(id: objectID) else { return [] }
        return sendOfferAuxes(forObjects: [obj])[objectID] ?? []
    }

    /// `sendToolAuxes(for:)` for MANY senders at once — what the timeline asks for every block it
    /// shows under the Send tool, once per pass. Per sender the answer is the same as
    /// `overlappingAuxes(for:)` (overlap in time AND scope, @see `canRouteSend`), in the Send
    /// tool's order: display lane, then start, then the project's own order.
    ///
    /// The cost is the point. Asked sender by sender this was O(V·A·N): every pair paid a `find` and
    /// a `parentGroup` walk of the whole tree, and every sort looked its lanes up in `laneEntries`
    /// by scanning. Here the auxes are collected and sorted ONCE, the lanes come from one
    /// dictionary, the parents from one `parentIDMap()`, the main stem is read once, and a pair
    /// costs a couple of comparisons. Senders with nothing to send to have no entry in the answer.
    ///
    /// An AUX has send buttons only once it SENDS: with no send an aux block stays bare under the Aux tool
    /// (a rare use must not clutter it); the first send, made from "Send to…" in the signal view, brings
    /// its buttons (and its wire), and removing the last one takes them away (lot C, decision of 7 December).
    func sendToolAuxes(forObjects senders: [SoundObject]) -> [UUID: [SoundObject]] {
        sendOfferAuxes(forObjects: senders.filter(\.showsSendButtons))
    }

    /// `sendToolAuxes(forObjects:)` without the aux filter: the Send tool's order for any sender (a
    /// picture sends nothing and is dropped here).
    func sendOfferAuxes(forObjects senders: [SoundObject]) -> [UUID: [SoundObject]] {
        let senders = senders.filter { !$0.isPicture }
        guard !senders.isEmpty else { return [:] }
        let auxes = allAuxes
        guard !auxes.isEmpty else { return [:] }

        // The Send tool's order, once for everybody: top → bottom by display lane (the model's own
        // lane for an aux that is not on screen — it sits in a closed group, where no sender
        // that matters sees it), ties by start, then by position in `allAuxes`. This is what the
        // sort by start followed by the (stable) sort by lane gave, as one key.
        var laneOf: [UUID: Int] = [:]
        for e in laneEntries where e.item.isAux { laneOf[e.item.id] = e.displayLane }
        let ordered = auxes.enumerated().sorted { l, r in
            let ll = laneOf[l.element.id] ?? l.element.lane
            let rl = laneOf[r.element.id] ?? r.element.lane
            if ll != rl { return ll < rl }
            if l.element.startTime != r.element.startTime { return l.element.startTime < r.element.startTime }
            return l.offset < r.offset
        }.map(\.element)

        return reachableAuxes(forSenders: senders, ordered: ordered)
    }

    /// The send-knob rows for the Send tool's overlay on `objectID`.
    func sendRows(for objectID: UUID) -> [SendRow] {
        guard let obj = find(id: objectID) else { return [] }
        return sendRows(forObjects: [obj])[objectID] ?? []
    }

    /// The rows for MANY senders at once (@see `sendToolAuxes(forObjects:)`): the timeline computes
    /// them ONCE per pass for the blocks it shows, and both the partition (which blocks have
    /// columns) and the drawing (the columns themselves) read that one answer. A sender with no row
    /// has no entry.
    func sendRows(forObjects senders: [SoundObject]) -> [UUID: [SendRow]] {
        let auxesBySender = sendToolAuxes(forObjects: senders)
        guard !auxesBySender.isEmpty else { return [:] }
        let focus = sendToolFocus
        var labels: [UUID: String] = [:]
        var result: [UUID: [SendRow]] = [:]
        for s in senders {
            guard let auxes = auxesBySender[s.id] else { continue }
            var rows: [SendRow] = []
            rows.reserveCapacity(auxes.count)
            for aux in auxes {
                let label: String
                if let known = labels[aux.id] { label = known }
                else {
                    label = aux.label ?? L("aux.defaultLabel", Int(aux.startTime.rounded()))
                    labels[aux.id] = label
                }
                let e = s.sends.first { $0.auxID == aux.id }
                rows.append(SendRow(
                    auxID:   aux.id,
                    label:   label,
                    level:   e?.levelDb ?? sendMinDb,
                    enabled: e?.enabled ?? false,
                    focused: focus == SendFocus(objectID: s.id, auxID: aux.id),
                    automated: isAutomated(.send(auxID: aux.id), on: s),
                    refusal: sendRouteStatus[SendKey(sender: s.id, aux: aux.id)],
                    color: identityColor(of: aux)))
            }
            result[s.id] = rows
        }
        return result
    }

    // MARK: - Multi-selection sends
    //
    // "Send to all": a setting on the selection touches every selected (non-aux) object
    // that overlaps the target aux. If their levels differ, the edit is
    // relative (it preserves the gaps), like Volume/Pan. Objects with no send (-∞) are
    // included: a send is created/enabled on them as soon as the level goes above -∞.

    /// The auxes overlapping AT LEAST one selected (non-aux) object, de-duplicated and ordered
    /// by display lane, top→bottom. These are the rows of the inspector's "Sends" column
    /// in a multiple selection. Read off the cached `multiSelectionSnapshot` — ONE batch for the
    /// whole selection (@see `sendScope(forSenders:)`), where it used to be one scope per sender.
    func selectionSendAuxes() -> [SoundObject] {
        multiSelectionSnapshot.sendAuxes
    }

    /// The selected (non-aux) objects that overlap `auxID` → the targets of a send towards that aux.
    func selectedSenders(toAux auxID: UUID) -> [UUID] {
        multiSelectionSnapshot.sendersByAux[auxID]?.map(\.id) ?? []
    }

    /// The same list, minus those whose send towards that aux carries a CURVE.
    ///
    /// A curve is the authority and the static value is no longer heard (@see
    /// EditViewModel+AutomationEngine, the whole doctrine): a hand that went on lowering a send
    /// under automation would be turning a knob that changes nothing — the exact fault
    /// `automationLocked` greys the signal view out to avoid, and which the timeline's own doors
    /// were not applying. It belongs HERE, at the selection-level setters, because those are the
    /// hand's doors and nothing else calls them; `setSendLevel(from:to:)` stays exact, being the
    /// machine's door (`object.set_send_level`) and the one the automation writes its own static
    /// value through. Same split as `updatePan` / `setPanFromHand`.
    ///
    /// The on/off SWITCH is deliberately left alone: cutting a send is an explicit intention of
    /// silence and keeps the last word over any curve (@see syncSendEngine).
    func selectedSendersWithFreeLevel(toAux auxID: UUID) -> [UUID] {
        selectedSenders(toAux: auxID).filter { !isAutomated(.send(auxID: auxID), on: $0) }
    }

    /// A relative nudge of the send level towards `auxID` over the whole selection (preserves the gaps).
    func adjustSendLevelSelected(toAux auxID: UUID, deltaDb: Float) {
        for id in selectedSendersWithFreeLevel(toAux: auxID) where handMayCreateSend(from: id, to: auxID) {
            setSendLevel(from: id, to: auxID, levelDb: sendLevel(from: id, to: auxID) + deltaDb)
        }
        isDirty = true
    }

    /// Sets one identical absolute level towards `auxID` over the whole selection.
    func setSendLevelSelected(toAux auxID: UUID, levelDb: Float) {
        for id in selectedSendersWithFreeLevel(toAux: auxID) where handMayCreateSend(from: id, to: auxID) {
            setSendLevel(from: id, to: auxID, levelDb: levelDb)
        }
        isDirty = true
    }

    /// The Send tool's DOUBLE CLICK on a knob column (@see `sendResetDb`): the send goes back to -∞, the way
    /// the signal view's level box does on a double click. It acts like the DRAG does: the object grabbed
    /// joins the selection if it was not in it, and the reset applies to every selected object that sends
    /// to that aux — except those whose send is under a CURVE (the curve is what is heard; a grabbed send
    /// that is automated resets nothing at all, @see `selectedSendersWithFreeLevel`).
    ///
    /// ONE undo point, taken before the first change and withdrawn when nothing moved (a send already at
    /// -∞ and off). Returns true when something changed.
    @discardableResult
    func resetSendLevelFromHand(grabbed objectID: UUID, toAux auxID: UUID) -> Bool {
        if !selectedIDs.contains(objectID) { select(objectID, additive: false) }
        guard !isAutomated(.send(auxID: auxID), on: objectID) else { return false }
        let targets = selectedSendersWithFreeLevel(toAux: auxID).filter { id in
            guard let e = sendEntry(from: id, to: auxID) else { return false }
            return e.levelDb > sendResetDb || e.enabled
        }
        guard !targets.isEmpty else { return false }
        pushUndo()
        for id in targets { setSendLevel(from: id, to: auxID, levelDb: sendResetDb) }
        isDirty = true
        return true
    }

    /// ⌫ with the Send tool active: EVERY send of the selected objects goes back to -∞ (instead of the
    /// objects being deleted). Sends under a curve are left alone, as everywhere a hand sets a level. ONE
    /// undo point for the whole gesture, none when nothing was to be reset. Returns how many sends moved.
    @discardableResult
    func resetSelectedObjectsSends() -> Int {
        var jobs: [(sender: UUID, aux: UUID)] = []
        for id in selectedIDs {
            guard let o = find(id: id), !o.isPicture else { continue }
            for s in o.sends where (s.levelDb > sendResetDb || s.enabled)
                && !isAutomated(.send(auxID: s.auxID), on: o) {
                jobs.append((id, s.auxID))
            }
        }
        guard !jobs.isEmpty else { return 0 }
        pushUndo()
        for j in jobs { setSendLevel(from: j.sender, to: j.aux, levelDb: sendResetDb) }
        isDirty = true
        return jobs.count
    }

    /// Turns the send towards `auxID` on/off over the whole selection.
    func setSendEnabledSelected(toAux auxID: UUID, enabled: Bool) {
        for id in selectedSenders(toAux: auxID) where !enabled || handMayCreateSend(from: id, to: auxID) {
            setSendEnabled(from: id, to: auxID, enabled: enabled)
        }
        isDirty = true
    }

    /// The senders (clips, groups AND auxes) with an ACTIVE send (level > -∞) towards `auxID`, in
    /// time order. Used by the inspector when an aux is selected: the incoming sends are then
    /// listed so they can be adjusted straight from the aux.
    func activeSenders(toAux auxID: UUID) -> [UUID] {
        var result: [(id: UUID, start: Double)] = []
        func walk(_ arr: [SoundObject]) {
            for o in arr {
                if let s = o.sends.first(where: { $0.auxID == auxID }), s.levelDb > sendMinDb,
                   sendIsAcceptedByPlan(from: o.id, to: auxID) {   // what the plan lays, as the wires show it
                    result.append((o.id, o.startTime))
                }
                if case .group(let children, _) = o.kind { walk(children) }
            }
        }
        walk(items)
        return result.sorted { $0.start < $1.start }.map(\.id)
    }

    // MARK: - Sends
    //
    // The model: an AuxSend remembers its level (in dB) AND an `enabled` flag (the user's
    // intention, through the toggle). The send is audible/wired to the engine only if it is
    // `isRouted` = enabled && level > -∞ (sendMinDb). Auto-enabling rules:
    //   • raising the level above -∞  → enabled becomes true
    //   • lowering the level to -∞     → enabled becomes false
    // The toggle stays independent: it can cut a send while keeping its level.

    /// The send entry from `objectID` towards `auxID`, if it exists.
    func sendEntry(from objectID: UUID, to auxID: UUID) -> AuxSend? {
        find(id: objectID)?.sends.first { $0.auxID == auxID }
    }

    /// The user's intention (the toggle's state).
    func isSendEnabled(from objectID: UUID, to auxID: UUID) -> Bool {
        sendEntry(from: objectID, to: auxID)?.enabled ?? false
    }

    /// True if the send is effectively routed: alive AND accepted by the plan (@see `sendStatus`).
    func isSendRouted(from objectID: UUID, to auxID: UUID) -> Bool {
        return sendStatus(from: objectID, to: auxID) == .active
    }

    /// The remembered level; -∞ (sendMinDb) by default if there is no entry.
    func sendLevel(from objectID: UUID, to auxID: UUID) -> Float {
        sendEntry(from: objectID, to: auxID)?.levelDb ?? sendMinDb
    }

    /// The inspector's toggle: turns the send on/off while keeping its level.
    /// Enabling with no existing entry creates a silent send (-∞) until the level is raised.
    func setSendEnabled(from objectID: UUID, to auxID: UUID, enabled: Bool) {
        if find(id: objectID)?.isPicture == true { return }   // a picture makes no sound: nothing to send
        update(id: objectID) { obj in
            if let i = obj.sends.firstIndex(where: { $0.auxID == auxID }) {
                obj.sends[i].enabled = enabled
            } else if enabled {
                obj.sends.append(AuxSend(auxID: auxID, levelDb: sendMinDb, enabled: true))
            }
        }
        syncSendEngine(objectID: objectID, auxID: auxID)
        isDirty = true
    }

    /// The door a HAND comes in by when it drags a send level with no box to type in — the Send
    /// tool's knob in the timeline. The level lands on the WHOLE dB, which is the step the
    /// inspector's own box has always used and the one `ParamRef.valueStep` declares for a send
    /// curve: the knob was the only one of the three laying down 3.47 dB. Unconditional, like the
    /// pan's detent (@see EditViewModel+Pan) and for the same reason — the grid is about time, and
    /// a level has nothing to place itself against.
    ///
    /// It may only be called by a gesture working from an ANCHOR and handing over its TOTAL
    /// travel: rounding a value that is then read back and added to again throws the travel away
    /// on every frame and the knob never moves (@see EditViewModel+Pan, which paid for that once).
    /// Which is why `adjustSendLevelSelected` does NOT go through it — it reads the stored value
    /// and adds, and its callers already hand over whole steps.
    ///
    /// `fine` (⇧ held, @see FineAdjust): the level lands on the TENTH of a dB instead — the fine
    /// adjustment would otherwise be swallowed by the whole-dB rounding.
    func setSendLevelFromHand(from objectID: UUID, to auxID: UUID, levelDb: Float, fine: Bool = false) {
        guard handMayCreateSend(from: objectID, to: auxID) else { return }
        let landed = fine ? (levelDb * 10).rounded() / 10 : levelDb.rounded()
        setSendLevel(from: objectID, to: auxID, levelDb: landed)
    }

    /// Sets the send level (clamped -∞…+sendMaxDb) with auto enabling/disabling
    /// at the extremes. Creates the entry on the fly if it is raised above -∞.
    /// EXACT, and it stays so: it is the machine's door (`object.set_send_level`) and the one an
    /// automation writes its own static value through.
    func setSendLevel(from objectID: UUID, to auxID: UUID, levelDb: Float) {
        if find(id: objectID)?.isPicture == true { return }   // a picture makes no sound: nothing to send
        let lv = levelDb.clamped(to: sendMinDb...sendMaxDb)
        update(id: objectID) { obj in
            if let i = obj.sends.firstIndex(where: { $0.auxID == auxID }) {
                obj.sends[i].levelDb = lv
                obj.sends[i].enabled = lv > sendMinDb        // auto on/off at the extremes
            } else if lv > sendMinDb {
                obj.sends.append(AuxSend(auxID: auxID, levelDb: lv, enabled: true))
            }
        }
        recordAutomationTouch(objectID, .send(auxID: auxID))
        syncSendEngine(objectID: objectID, auxID: auxID)
        isDirty = true
    }

    /// Deletes the send entry `objectID` → `auxID` and the automation lane aimed at it. The engine side
    /// follows by itself: the bridge sync takes the plugin away.
    func removeSend(from objectID: UUID, to auxID: UUID) {
        // The send's marker goes with it, in the same model write (one undo point): a marker without
        // its send is an orphan, and the engine's recorded order would keep a token for nothing.
        let hadMarker = find(id: objectID).map { $0.sendPosition(auxID: auxID) }.map { pos -> Bool in
            if case .chain = pos { return true } else { return false }
        } ?? false
        // The plugins the send CARRIES go with it (INC 3) — and the lanes aimed at them: ONE pure
        // definition of "a send is deleted" (@see SoundObject.removingSends). Their engine instances
        // and editors are purged by the bridge sync that takes the send's plugin away; the undo point
        // the caller pushed holds their live states (@see capturedPluginStates).
        let carried = !(sendEntry(from: objectID, to: auxID)?.plugins.isEmpty ?? true)
        forgetSendPlugins(sender: objectID, aux: auxID)
        update(id: objectID) { obj in obj = obj.removingSends([auxID]) }
        // The Rust engine has no bridge to purge what the send carried: the chain is told again without it.
        if carried && OBJRustEngine.current() != nil { compileRack(objectID: objectID) }
        else if hadMarker { recompileForSendMarker(objectID) }
        // A send that was NOT alive but carried plugins was laid all the same (the materialisation
        // rule): the hot path below does not know it, the sync takes it away.
        if carried { scheduleBridgeSync() }
        syncSendEngine(objectID: objectID, auxID: auxID)
        isDirty = true
    }

    // MARK: - Where a send takes its signal (INC 2)
    //
    // The model is `SoundObject.settingSendPosition` (pure); this is the view-model's side: the write,
    // the engine, the undo point. The ENGINE places the plugin (`applySendPositionsForKey:`), told by
    // the bridge sync (a position code per send) and by the chain compile (the order of the trunk, the
    // marker as a token).

    /// Recompiles the chain so that the engine knows where the markers are — only when there is a chain
    /// to order: an object with no real plugin has nothing between its IN and its OUT, a chain send on
    /// it is the pre-fader one (the engine's fallback, same signal) and materialising a chain for it
    /// would cost a rack and a restart for nothing.
    func recompileForSendMarker(_ objectID: UUID) {
        guard let plugins = chainPlugins(objectID),
              ObjectPlugin.chainEntryCount(plugins) > 0 else { return }
        compileRack(objectID: objectID)
    }

    /// The machine's door (`send.set_position`): moves the send of `objectID` towards `auxID` to
    /// `position`. `chain(i)` is clamped to the chain. False when the object has no such send; true
    /// otherwise, including when the send was already there (no write, no engine work). Takes no undo point: the command bus (or the hand's door below) owns it.
    @discardableResult
    func setSendPosition(from objectID: UUID, to auxID: UUID, _ position: SendPosition) -> Bool {
        guard let obj = find(id: objectID),
              let current = obj.sendPosition(auxID: auxID) else { return false }
        var wanted = position
        if case .chain(let i) = position {
            wanted = .chain(min(max(0, i), ObjectPlugin.chainEntryCount(obj.plugins)))
        }
        if current == wanted { return true }

        var involvesMarker = false
        if case .chain = current { involvesMarker = true }
        if case .chain = wanted { involvesMarker = true }

        update(id: objectID) { $0 = $0.settingSendPosition(auxID: auxID, wanted) }
        if involvesMarker { recompileForSendMarker(objectID) }
        // The position code reaches the engine plugin with the sync, which also places it.
        scheduleBridgeSync()
        isDirty = true
        return true
    }

    /// The hand's door: an undo point BEFORE the write, popped if nothing moved (the convention).
    @discardableResult
    func setSendPositionFromHand(from objectID: UUID, to auxID: UUID, _ position: SendPosition) -> Bool {
        guard let obj = find(id: objectID), let current = obj.sendPosition(auxID: auxID) else {
            refuse(L("send.retarget.noSend"))
            return false
        }
        var wanted = position
        if case .chain(let i) = position {
            wanted = .chain(min(max(0, i), ObjectPlugin.chainEntryCount(obj.plugins)))
        }
        if current == wanted { return true }              // already there: no write, no undo point
        pushUndo()
        return setSendPosition(from: objectID, to: auxID, wanted)
    }

    /// Reconciles a send's engine state with the model (idempotent).
    ///
    /// ALIVE = enabled AND (not at -∞ OR driven by a curve). The old `isRouted` (enabled AND level >
    /// -∞) was enough as long as a send had only a static level; a level CURVE needs the send plugin to
    /// write itself into, even if the static level has stayed at -∞ (that is even the normal case: the
    /// curve is laid on a send that has never been raised by hand). The switch keeps the last word:
    /// cutting it is an explicit intention of silence.
    ///
    /// On the bridge, a send that is ALREADY laid and stays alive only changes its level: that is the
    /// knob's per-frame path, hot, no plan and no rebuild. Anything else — a send born, cut, or whose
    /// curve appeared or went — changes the topology: the coalesced bridge sync lays or removes it.
    func syncSendEngine(objectID: UUID, auxID: UUID) {
        let s = sendEntry(from: objectID, to: auxID)
        let alive = (s?.enabled ?? false)
            && (!(s?.isSilent ?? true) || isAutomated(.send(auxID: auxID), on: objectID))

        let laid = bridgeLaidSends.contains(SendKey(sender: objectID, aux: auxID))
        if let s, alive, laid {
            engine?.setSendLevel(objectID.uuidString, toAux: auxID.uuidString, levelDb: s.levelDb)
        } else if alive || laid {
            scheduleBridgeSync()
        }
    }

    /// Reconciles EVERY send in the project with the engine, both ways. To be called after a full
    /// rebuild (load / undo-redo), where a sender can be synced before the target aux, and after any
    /// change of group membership or stem, which can tip a send's scope either way. Idempotent.
    func resyncAllSends() {
        // The sends are part of the plan: ONE sync lays the keys AND the sends, and only then are the
        // curves pushed — a send laid by this sync is a brand-new plugin.
        syncBridge(pushingAutomation: false)
        pushAllAutomation()
    }

    /// Copies onto `newAuxID` every send that targeted `origAuxID`: the same level, on/off AND position
    /// (@see SoundObject.duplicatingSend — the send used to be rebuilt field by field here, and came out
    /// post-fader whatever the original's position). Used by the aux split: both halves stay fed by the
    /// same senders, taken at the same place, through COPIES of the same plugins, under the same curves
    /// (the level's and the plugins' — @see SoundObject.duplicatingSend). The curves reach the engine
    /// with the sync that lays the new send (a brand-new send plugin pushes every curve again, and the
    /// compile that fills its mini-chain pushes the sender's). No undo point of its own: the cut's.
    func duplicateSendsTarget(from origAuxID: UUID, to newAuxID: UUID) {
        func walk(_ arr: [SoundObject]) {
            for o in arr {
                if o.sends.contains(where: { $0.auxID == origAuxID }) {
                    let hadMarker = ObjectPlugin.sendMarkerChainIndex(auxID: origAuxID, in: o.plugins) != nil
                    // The plugins the send carries are COPIED for the new half: fresh ids, the live
                    // states, independent (no link on a send).
                    let copied = copiedSends(of: o).first { $0.auxID == origAuxID }?.plugins
                    update(id: o.id) { obj in obj = obj.duplicatingSend(from: origAuxID, to: newAuxID, plugins: copied) }
                    // A marker is an ordering token of the compile: a new one means a new root order.
                    // And a mini-chain is the compile's content: the new send's plugins are laid by it.
                    if copied?.isEmpty == false { compileRack(objectID: o.id) }
                    else if hadMarker { recompileForSendMarker(o.id) }
                    syncSendEngine(objectID: o.id, auxID: newAuxID)
                }
                if case .group(let children, _) = o.kind { walk(children) }
            }
        }
        walk(items)
    }
}
