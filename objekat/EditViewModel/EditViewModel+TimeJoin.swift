import AppKit
import Foundation

// MARK: - "Réunir": the zone gestures that open, close or double time without cutting the groups
//
// Insert time, delete time (⌥⌫) and duplicate time zone (⌥⌘D) cut, by default, a group the zone
// crosses: two groups come out, and the right one carries a COPY of the plugins (an automatic FX
// link). When at least one group would be cut, the user is asked whether to JOIN instead — and
// joining is not "cut, then heal": the group is simply NOT cut. The gesture goes INSIDE it, on all
// its rows, and its window follows:
//
//  • insert time at t: inside the group, what straddles t is cut (a clip, a group that cannot be
//    joined), what is at or after t slides forward, and the window grows by the blank;
//  • delete time [lo, hi]: inside the group the span is hollowed (`_cutGroupChildren`, which never
//    splits a sub-group), what follows comes back onto lo, and the window shrinks;
//  • duplicate time zone: the blank is opened inside the group at the zone's end, then the group's
//    own content of the zone is copied into it (the group gets no copy of itself).
//
// An AUX is joined the same way (2026-12-18): it has no content, so joining it is its WINDOW
// alone — it grows by the blank (`growContainer`), shrinks by the hole (`rippleShrinkContainer`),
// and a duplicated zone gives no copy of it, it just plays on. Its sends are untouched: same aux.
//
// Recursively: a sub-group (or an aux) straddling the instant is joined in turn. The group keeps its id, its
// plugins and its sends: no FX link is made for it. Refused (always cut, as before): a looping
// group (a porthole), a consolidated instance, an infinite bus, the stage of an open consolidated
// object, a group being baked.
//
// Pushes no undo of its own: the gestures that call it own the transaction.

extension EditViewModel {

    /// Two instants closer than this are the same one.
    static let joinEps: Double = 1e-6

    /// Can this object be joined rather than cut? A group, or an aux (a window and nothing in it).
    func isJoinable(_ g: SoundObject) -> Bool {
        if g.isAux { return !g.isInfiniteBus && !isSessionScaffold(g.id) }
        return g.isGroup && !g.isInfiniteBus && g.consolidateID == nil && !isLoopedGroupPorthole(g)
            && !isSessionScaffold(g.id) && !isBaking(g.id)
    }

    /// Does a blank opened at `t` open INSIDE `o`? When `o` straddles `t` — and, for a duplicated
    /// zone starting at `zoneStart`, when `o` covers the whole zone and ends exactly ON its end: the
    /// zone is then a passage of `o` like any other, and playing it twice lengthens `o` just the
    /// same (19 December 2026 — it used to lay a second group / aux against the first).
    static func blankOpensInside(_ o: SoundObject, at t: Double, zoneStart: Double?) -> Bool {
        let s = o.startTime, e = s + o.duration
        guard s < t - joinEps else { return false }
        if e > t + joinEps { return true }
        guard let zoneStart else { return false }
        return s <= zoneStart + joinEps && e >= t - joinEps
    }

    /// The joinable groups among the units of the scope that a cut at `t` would divide, plus, for a
    /// duplicated zone (`zoneStart`), those that end with it (@see blankOpensInside).
    func joinCandidates(at t: Double, container: UUID?, rows: Set<RippleRow>,
                        zoneStart: Double? = nil) -> [UUID] {
        insertionUnits(container: container, rows: rows).units.filter {
            isJoinable($0) && Self.blankOpensInside($0, at: t, zoneStart: zoneStart)
        }.map(\.id)
    }

    /// The joinable groups a ripple delete of [lo, hi] would split in TWO (a group whose window
    /// only loses its head or its tail is trimmed, not divided: nothing to join).
    func joinCandidates(removing lo: Double, _ hi: Double, container: UUID?,
                        rows: Set<RippleRow>) -> [UUID] {
        insertionUnits(container: container, rows: rows).units.filter {
            isJoinable($0) && $0.startTime < lo - Self.joinEps
                && $0.startTime + $0.duration > hi + Self.joinEps
        }.map(\.id)
    }

    // MARK: - The question

    /// Join or keep cut? `override` (the API) answers without asking; with no candidate there is
    /// nothing to ask (false). nil = the user cancelled. With nobody to ask (headless), the question
    /// is journalled and answered "keep cut" — what the gestures did before the question existed.
    func settleJoinGroups(candidates: [UUID], override: Bool?) -> Bool? {
        guard !candidates.isEmpty else { return false }
        if let override { return override }
        let title = L("timejoin.question.title")
        let names = candidates.compactMap { find(id: $0)?.displayName }
        let info = String(format: L("timejoin.question.info"), names.joined(separator: ", "))
        if cannotAsk(title, info, hint: "pass join_groups: true or false", kind: "time_join",
                     objects: candidates.map(\.uuidString)) { return nil }
        guard dialogPolicy == .ask else {
            recordDialog(title, info, answer: "keep_cut", kind: "time_join",
                         objects: candidates.map(\.uuidString))
            return false
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.alertStyle = .informational
        alert.addButton(withTitle: L("timejoin.question.join"))
        alert.addButton(withTitle: L("timejoin.question.keepCut"))
        let cancel = alert.addButton(withTitle: L("common.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        Diag.log(.dlg, "question affichée : \(Diag.truncated(title, 80)) — \(Diag.truncated(info, 200))")
        let plugins = copiedPluginsAccessory()
        alert.accessoryView = plugins?.view
        switch alert.runModal() {
        case .alertFirstButtonReturn:  Diag.log(.dlg, "réponse : réunir"); plugins?.accept(); return true
        case .alertSecondButtonReturn: Diag.log(.dlg, "réponse : garder coupés"); plugins?.accept(); return false
        default:                       Diag.log(.dlg, "réponse : annuler"); return nil
        }
    }

    // MARK: - Insert time inside a group

    /// Opens a blank of `length` at `t` INSIDE the group `gid` (which straddles `t`, or ends there
    /// when a zone starting at `zoneStart` is being duplicated), and grows its window by as much. Returns the groups joined (this one and the sub-groups joined in turn).
    @discardableResult
    func joinInsertTime(group gid: UUID, at t: Double, length: Double, zoneStart: Double? = nil) -> Set<UUID> {
        // An aux: its window alone takes the blank (its curves and marks too, @see growContainer).
        if let a = find(id: gid), a.isAux {
            growContainer(gid, at: t, length: length, endIncluded: zoneStart != nil)
            return [gid]
        }
        guard let g = find(id: gid), case .group(let children, _) = g.kind else { return [] }
        var joined: Set<UUID> = [gid]
        followingOwnTempo(of: gid) { insertInside(children, at: t, length: length, zoneStart: zoneStart, joined: &joined) }
        // The group's comments are absolute: one at or after `t` slides (the START rule).
        let notes = g.comments.insertingTime(at: t, length: length)
        if notes != g.comments { update(id: gid) { $0.comments = notes } }
        growContainer(gid, at: t, length: length, endIncluded: zoneStart != nil)
        ownTempoTakes(gid, at: t, length: length, zoneStart: zoneStart)
        return joined
    }

    /// The children's share of an insertion inside a joined group (read as VALUES, acted on by id).
    private func insertInside(_ children: [SoundObject], at t: Double, length: Double, zoneStart: Double?,
                              joined: inout Set<UUID>) {
        let eps = Self.joinEps
        var movers: [UUID] = []
        for c in children {
            if c.isInfiniteBus {
                // No edge to move: its curves and marks take the blank, its finite children are children.
                insertBlank(inBus: c.id, at: t, length: length)
                if case .group(let ch, _) = c.kind { insertInside(ch, at: t, length: length, zoneStart: zoneStart, joined: &joined) }
                continue
            }
            let s = c.startTime, e = s + c.duration
            if s >= t - eps {
                movers.append(c.id)
            } else if isJoinable(c), Self.blankOpensInside(c, at: t, zoneStart: zoneStart) {
                joined.formUnion(joinInsertTime(group: c.id, at: t, length: length, zoneStart: zoneStart))
            } else if e > t + eps {
                if !cuttableIDs([c.id]).isEmpty {
                    // Cut there; the right half (laid at `t`) slides.
                    let pieces = cutCore(ids: [c.id], atTime: t, keeping: nil, windowOnly: false)
                    movers.append(contentsOf: pieces.filter { $0 != c.id && (find(id: $0)?.startTime ?? -1) >= t - eps })
                }
            }
        }
        rememberPlaces(movers)
        batchItemsMutation {
            for id in movers {
                update(id: id) { o in
                    o.startTime += length
                    o.shiftContent(by: length)
                }
            }
        }
        for id in movers { if let o = find(id: id) { syncPosition(o) } }
        settleTempo(movers)
    }

    // MARK: - Delete time inside a group

    /// Takes [lo, hi] out of the group `gid` (which straddles the whole span) and closes the gap
    /// inside it; its window shrinks by the hole.
    func joinRemoveTime(group gid: UUID, lo: Double, hi: Double) {
        guard let obj = find(id: gid) else { return }
        // An aux: its window shrinks by the hole, its curves lose the same slice.
        if obj.isAux { rippleShrinkContainer(gid, lo: lo, hi: hi); return }
        // The hollowing, at every depth — a sub-group covering the span keeps its window, with a
        // silent hole in it, which `closeHole` then closes.
        _cutGroupChildren(groupID: gid, cutLo: lo, cutHi: hi)
        followingOwnTempo(of: gid) { closeHole(group: gid, lo: lo, hi: hi) }
    }

    /// Slides back what follows the hole inside `gid`, recursively for the sub-groups spanning it,
    /// splices the group's comments and shrinks its window.
    private func closeHole(group gid: UUID, lo: Double, hi: Double) {
        guard let g = find(id: gid), case .group(let children, _) = g.kind else { return }
        let eps = Self.joinEps, hole = hi - lo
        var movers: [UUID] = []
        for c in children {
            let s = c.startTime, e = s + c.duration
            if c.isInfiniteBus {
                spliceTime(inBus: c.id, lo: lo, hi: hi)
                continue
            }
            if s >= hi - eps {
                movers.append(c.id)
            } else if c.isGroup, s < lo + eps, e > hi - eps {
                followingOwnTempo(of: c.id) { closeHole(group: c.id, lo: lo, hi: hi) }
            } else if c.isAux, isJoinable(c), s < lo + eps, e > hi - eps {
                // The hollowing leaves an aux spanning the hole whole (@see _cutGroupChildren):
                // joined, its window closes up with the rest.
                rippleShrinkContainer(c.id, lo: lo, hi: hi)
            }
        }
        rememberPlaces(movers)
        batchItemsMutation {
            for id in movers {
                update(id: id) { o in
                    o.startTime -= hole
                    o.shiftContent(by: -hole)
                }
            }
        }
        for id in movers { if let o = find(id: id) { syncPosition(o) } }
        settleTempo(movers)
        let notes = g.comments.splicedInTime(removing: lo, to: hi)
        if notes != g.comments { update(id: gid) { $0.comments = notes } }
        rippleShrinkContainer(gid, lo: lo, hi: hi)
        ownTempoLoses(gid, lo: lo, hi: hi)
        if let o = find(id: gid) { syncPosition(o) }
    }

    // MARK: - Duplicate the zone inside a group

    /// After `joinInsertTime(at: hi)`, copies the group's own content of [lo, hi] into the blank
    /// [hi, hi + (hi - lo)] — recursively into the sub-groups that were joined there too. Returns
    /// the ids of the copies laid down. An INFINITE group is served the same way (it gives no copy of
    /// itself, @see duplicateSelected); `skipping` = children the caller copies inside on its own.
    @discardableResult
    func joinCopyZone(group gid: UUID, lo: Double, hi: Double, joined: Set<UUID>,
                      skipping: Set<UUID> = []) -> [UUID] {
        guard let g = find(id: gid), case .group = g.kind else { return [] }
        let length = hi - lo
        let a = g.isInfiniteBus ? lo : max(lo, g.startTime)   // an infinite bus has no window
        guard hi - a > Self.joinEps else { return [] }
        // Plugin states captured over the whole sub-tree, as a fragment does (@see makeTimeSelectionFragmentsCapturing).
        guard case .group(let children, _) = withCapturedPluginStates(g).kind else { return [] }
        var placed: [UUID] = []
        var idMap: [UUID: UUID] = [:]
        var copies: [SoundObject] = []
        for c in children where !skipping.contains(c.id) {
            if joined.contains(c.id) {
                placed += joinCopyZone(group: c.id, lo: lo, hi: hi, joined: joined)
                continue
            }
            guard !c.isInfiniteBus else { continue }
            copies += windowedSubtree([c], from: a, to: hi, idMap: &idMap)
        }
        // What the window did not cut comes back from it as the ORIGINAL, id and plugins included: each piece is
        // then copied for good, as ⌘D does its fragments. Two objects under one id are one engine clip, hence a mute copy.
        var copyMap: [UUID: UUID] = [:]
        let fresh = copies.map { Self.remappingSends($0, using: idMap) }.map {
            makeCopy($0, startTime: $0.startTime + length, lane: $0.lane, idMap: &copyMap)
        }
        for copy in fresh.map({ Self.remappingSends($0, using: copyMap) }) {
            addChild(copy, toGroupID: gid)
            placed.append(copy.id)
            // A piece the window cut has an id of its own: what it was counted in is what the group's content follows.
            tempoPlaces[copy.id] = TempoPlace(frame: tempoFrame(of: copy.id), start: copy.startTime - length)
        }
        settleTempo(placed)
        // The group's free comments of the zone, copied into the blank under fresh ids.
        let notes = g.comments.inSpan(a, hi).withFreshIDs.shiftedInTime(by: length)
        if !notes.isEmpty, let now = find(id: gid) {
            update(id: gid) { $0.comments = now.comments + notes }
        }
        return placed
    }
}
