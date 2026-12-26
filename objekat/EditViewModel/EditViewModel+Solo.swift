import Foundation

// MARK: - Solo at the clip level
//
// An "object" solo, the counterpart of the bus mute (EditViewModel+Stems) but at the level of individual
// sound objects. Two layers, which ADD UP — a single rule: what is heard is the union.
//
//     audible = closure(soloedIDs ∪ tempSoloRoots) ∪ the members of the soloed stems
//               ∪ the AUXES fed by the above (an aux that is fed feeds the next one, to the end of the chain)
//
// plus, for an aux soloed DIRECTLY, what is SENT to it: its senders that the above leaves silent are
// heard through their sends to it and through nothing else — their direct sound is cut at the tail of
// their chain, their sends to any other aux gated (@see EditViewModel.wetListening). Since an aux may send
// (format 42) that holds for the whole chain that ends in it: the auxes that feed it, and their senders.
//
//  1. A CONFIRMED solo (the "solo on" attribute): persistent until it is turned off (Esc, ⇧⌫,
//     s+⏎ on what is already confirmed). Carried by `soloedIDs` (objects confirmed one by one) and
//     `soloedStemIDs` (stems confirmed wholesale: N held, then s).
//  2. A TEMPORARY solo: tied to the "s" key being HELD (keyboard or toolbar button), and to the
//     clicks and digits that compose it while it is held (`toggleHeldSolo`, `toggleHeldStemSolo`). Writes nothing persistent:
//     `tempSoloRoots` is armed for the length of the hold and emptied on release. It does NOT OUST
//     the confirmed one, it adds to it: "s" makes the selection heard ON TOP of what is already
//     soloed, and releasing it gives back the listening as it was.
//
// Invariant: `tempSoloRoots != nil ⟺ heldSoloActive`. There is only ONE owner of the temporary
// layer — the held "s" — so every layer that exists has exactly one way to be lifted:
// `endHeldSolo()` (the key's release, ⌘-Tab, or the toolbar button) or `clearAllSolo()` (Esc).
//
// For as long as "s" is held, a click on an object brings it into or out of the listening
// (`toggleHeldSolo`): you compose by ear, then s + ⏎ freezes the result into the confirmed layer — without
// anything changing in the sound, since the two layers already add up.
//
// THE SEPARATION THAT MATTERS: solo FILTERS the listening, it does not PILOT the transport. Space
// is always play/stop and ⌥space is always pause/resume, whatever solo is active — playback starts
// at `cursorPosition` and runs to the stop, the caret or a traced zone making no difference. This
// used to be different: an "audition" (⇧+space, later s+space) seeked to a selection's start,
// played, and stopped automatically at its end. It was removed because a single key meaning two
// things — space plays / space auditions a zone — made the transport unpredictable, and because
// stopping at the zone's end is exactly wrong when what one wants to hear is what comes AFTER what
// was soloed.
//
// That removal decided what a time selection MEANS to solo, and it is the one rule to keep in mind
// here: since playback is no longer bounded by the zone, neither is the listening. A zone is read
// for its ROWS and never for its span — everything on a row it touches is soloed, whether or not a
// block of that row falls inside it, and a row it crosses while holding nothing is soloed just the
// same (@see objectIDs(onLanes:)). Solo therefore has no time filter anywhere, which is also what
// keeps "s" then space from ever playing into silence: with no zone and no selection, the caret's
// own row answers.
//
// The engine has no notion of solo: it is emulated by pushing -96 dB onto the objects that have to be
// silenced. What "have to" means is NOT decided here: solo is only one of the layers of
// listening, composed with the mutes by EditViewModel+Audibility — that is where to read why
// a direct solo beats a mute and an inherited solo does not, and why it also beats the WINDOW of
// the groups it goes through (a child soloed past its group's edge is heard, not cut: the solo
// holds the engine's window open for as long as it lasts). `soloedIDs` lives outside the `items`
// model (session state, not persisted, outside undo) — like the bus mute, solo is a transient
// listening state.

extension EditViewModel {

    // MARK: Derived state

    /// True if a confirmed solo (object or stem) is active.
    var soloActive: Bool { soloedObjectCount > 0 || soloedStemCount > 0 }

    /// What a confirmed solo names and that still EXISTS. An object or a stem deleted keeps its place in the stored
    /// sets — undoing the deletion brings it back soloed (M-MIX-34) — but filters nothing meanwhile.
    var soloedObjectCount: Int { soloedIDs.reduce(0) { find(id: $1) == nil ? $0 : $0 + 1 } }
    var soloedStemCount: Int { stems.reduce(0) { soloedStemIDs.contains($1.id) ? $0 + 1 : $0 } }
    /// Something is stored, alive or not: the listening may have to be recomposed when the tree changes.
    var soloIsStored: Bool { !soloedIDs.isEmpty || !soloedStemIDs.isEmpty || tempSoloRoots != nil }

    /// True if any solo (confirmed OR temporary) is currently filtering the listening → drives the
    /// dimming of inaudible objects.
    var hasAnySolo: Bool { soloActive || tempSoloRoots != nil }

    /// True if the object `id` must be shown "almost transparent": a solo is active and this
    /// object (or all of its descendants) is not audible. An O(1) read on the cached set.
    func isSoloDimmed(_ id: UUID) -> Bool {
        hasAnySolo && !soloAudibleObjectIDs.contains(id)
    }

    // MARK: The confirmed solo (a persistent attribute)

    /// s + Enter: freezes into the confirmed layer what is being listened to temporarily — the "s"
    /// layer if it is armed (the starting selection, retouched by clicks), otherwise the current
    /// selection, read by the same rule `beginHeldSolo` reads it with (a time selection → the
    /// whole of its ROWS, never a span of time). The two must agree: committing is meant to keep
    /// exactly what one is hearing, and a fallback of its own would freeze something else.
    ///
    /// Since the two layers add up, confirming changes NOTHING in the sound: it simply makes
    /// permanent what is being heard. The usual collective convention (as with mute): if everything is
    /// already confirmed, ⏎ unconfirms it — and removes it from the temporary layer too, otherwise the removal
    /// would only be heard on releasing "s".
    func toggleSoloForCurrentSelection() {
        // An EMPTY layer ("s" held, everything clicked out → silence) is read as such, and nothing is
        // frozen: falling back on the selection would confirm what one has just taken out.
        let roots: Set<UUID>, buses = tempSoloStemIDs
        if let temp = tempSoloRoots        { roots = temp }
        else if let sel = timeSelection            { roots = objectIDs(onLanes: sel.lanes) }
        else                                       { roots = selectedIDs }
        guard !roots.isEmpty || !buses.isEmpty else { return }

        if roots.isSubset(of: soloedIDs), buses.isSubset(of: soloedStemIDs) {
            soloedIDs.subtract(roots)
            soloedStemIDs.subtract(buses)
            tempSoloStemIDs = []
            if var temp = tempSoloRoots {
                temp.subtract(roots)
                settleTempLayer(temp)
            }
        } else {
            soloedIDs.formUnion(roots)
            soloedStemIDs.formUnion(buses)
        }
        refreshSolo()
    }

    /// Toggles the "hold" solo of ONE object, outside any keyboard chord — this is the inspector's
    /// solo button. Writes into the CONFIRMED layer, and never into the temporary one: an inspector
    /// click is not backed by any hold of "s", so it has nothing to release it, and
    /// a temporary layer laid there would evaporate at the first Esc with nothing to bring it back.
    ///
    /// The same convention as s+⏎ on a single object: un-holding removes it from the temporary layer TOO, otherwise
    /// the click would have no audible effect for as long as "s" stayed held down.
    func toggleSoloHold(objectID id: UUID) {
        // Mapping mode: the button designates its function and toggles nothing, like the mute's.
        if controlLearn.active { learnTouched(.objectSwitch(objectID: id, kind: .solo)); return }
        setSoloHold(objectID: id, !soloedIDs.contains(id))
    }

    /// The same, the state named instead of flipped: the door of a controller and of the API.
    func setSoloHold(objectID id: UUID, _ on: Bool) {
        guard soloedIDs.contains(id) != on else { return }
        if soloedIDs.contains(id) {
            soloedIDs.remove(id)
            if var temp = tempSoloRoots, temp.contains(id) {
                temp.remove(id)
                settleTempLayer(temp)
            }
        } else {
            soloedIDs.insert(id)
        }
        refreshSolo()
    }

    /// The temporary layer after something left it: nothing left in it, and it is gone.
    private func settleTempLayer(_ roots: Set<UUID>) {
        let kept = !roots.isEmpty || !tempSoloStemIDs.isEmpty
        tempSoloRoots  = kept ? roots : nil
        heldSoloActive = kept
    }

    /// S held, then N: the stem comes into (or out of) what is heard for as long as S is held (combinable — s+2+3+4).
    /// A stem already confirmed leaves the confirmed solo, like the object one clicks (@see toggleHeldSolo).
    func toggleHeldStemSolo(_ stemID: UUID) {
        if soloedStemIDs.remove(stemID) != nil { tempSoloStemIDs.remove(stemID) }
        else if tempSoloStemIDs.remove(stemID) == nil { tempSoloStemIDs.insert(stemID) }
        settleHeldLayer(tempSoloRoots ?? [])
        refreshSolo()
    }

    /// N held, then S: toggles the CONFIRMED solo of every element of a stem.
    func toggleStemSolo(_ stemID: UUID) {
        if soloedStemIDs.contains(stemID) { soloedStemIDs.remove(stemID) }
        else { soloedStemIDs.insert(stemID) }
        refreshSolo()
    }

    /// Esc / ⇧⌫: turns off every solo (confirmed AND temporary).
    func clearAllSolo() {
        guard soloIsStored else { return }
        soloedIDs.removeAll()
        soloedStemIDs.removeAll()
        tempSoloRoots = nil
        tempSoloStemIDs = []
        heldSoloActive = false
        refreshSolo()
    }

    // MARK: The temporary solo (the "s" key held)

    /// "s" held: adds the current selection to the listening for the length of the hold, without
    /// starting anything or persisting anything. It ADDS to the confirmed solo — with no confirmed
    /// solo, only the selection is heard; with one, it is heard on top. The release (`endHeldSolo`)
    /// gives back the previous listening, the confirmed layer included.
    ///
    /// What one hears is chosen by ROWS or by OBJECTS, never by a span of time (@see
    /// objectIDs(onLanes:)). Three roots, tried in order, and NOT as an if/else chain — a row that
    /// holds nothing must fall through rather than stop the cascade with an empty set:
    ///   1. a traced time selection → everything on ITS ROWS, whole. The zone says which rows were
    ///      aimed at and nothing more: a row it crosses while holding no object inside it is soloed
    ///      all the same, with whatever sits on it elsewhere in time.
    ///   2. failing that, the object selection — the one root that is not a row, because pointing
    ///      at an object is pointing at it and not at its neighbours. It comes AFTER the zone and
    ///      BEFORE the caret on purpose: every plain click lays a caret down as it selects (@see
    ///      TimelineView+TapHandler), so reading the caret first would widen a one-object solo to
    ///      its whole row.
    ///   3. failing that too, the caret's own row. This is what stops "s" then space from doing
    ///      NOTHING when one has merely clicked somewhere: with no root at all the solo would have
    ///      nothing to filter and the key would read as dead.
    func beginHeldSolo() {
        var roots: Set<UUID> = []
        if let sel = timeSelection    { roots = objectIDs(onLanes: sel.lanes) }
        if roots.isEmpty              { roots = selectedIDs }
        if roots.isEmpty, let cl = caretLane { roots = objectIDs(onLanes: [cl]) }
        guard !roots.isEmpty else { return }
        tempSoloRoots  = roots
        heldSoloActive = true
        refreshSolo()
    }

    /// Releasing "s": lifts the temporary layer and hands back to the confirmed solo (or to the full
    /// mix). What was frozen by s+⏎ stays, the rest goes out. This is now, together with Esc, the
    /// ONLY path that lifts the temporary layer — the transport never touches it any more: space
    /// and ⌥space are plain play/stop and pause/resume, whatever solo is filtering the listening.
    func endHeldSolo() {
        guard heldSoloActive else { return }
        heldSoloActive = false
        tempSoloRoots  = nil
        tempSoloStemIDs = []
        refreshSolo()
    }

    /// A click on an object (clip, group or aux) while "s" is held: brings it into or
    /// out of the listening, without touching the selection or the transport. This is how what is heard
    /// gets composed by ear, then s + ⏎ freezes the result.
    ///
    /// The click acts on the layer that makes the object audible: if it is audible because it is CONFIRMED, it
    /// leaves that layer (what is seen lit is what gets put out); if it is audible through the temporary layer, it leaves that;
    /// otherwise it joins the temporary layer. With no layer armed (no selection at the moment of the "s"), the
    /// first click brings one into being.
    ///
    /// Taking the last object out while "s" is held does NOT leave the solo: the layer stays, EMPTY, and
    /// nothing is heard until the next click or the release of "s" (@see settleHeldLayer).
    ///
    /// Three cases do not go out on a click, for want of existing in a layer of their own: an object
    /// audible because its STEM is soloed, or because an ANCESTOR GROUP is — the stem must then be
    /// un-soloed (s+N) or the group; and an AUX opened by an audible sender, which is
    /// closed by cutting the send (or by un-soloing the sender).
    func toggleHeldSolo(objectID id: UUID) {
        if soloedIDs.contains(id) {
            soloedIDs.remove(id)
            var temp = tempSoloRoots ?? []
            temp.remove(id)
            settleHeldLayer(temp)
        } else {
            var roots = tempSoloRoots ?? []
            if roots.contains(id) { roots.remove(id) } else { roots.insert(id) }
            settleHeldLayer(roots)
        }
        refreshSolo()
    }

    /// Lays down the temporary layer a click has just composed. While "s" is held, an EMPTY layer is
    /// kept — the mode stays on and, with nothing confirmed, the result is silence. A layer born of
    /// the click belongs to the hold of "s" (HUD + lifted on release): since the audition (⇧+space)
    /// was removed, it has no other possible master.
    private func settleHeldLayer(_ roots: Set<UUID>) {
        let kept = !roots.isEmpty || !tempSoloStemIDs.isEmpty || soloKeyHeld
        tempSoloRoots  = kept ? roots : nil
        heldSoloActive = kept
    }

    // MARK: Solo across a cut

    /// A cut hands the pieces it makes NEW ids (the right half of a division, the right-hand
    /// fragments of a group's content), and a solo is keyed by id: without this, cutting a soloed
    /// object left its right half out of the listening — silent under the very solo that made its
    /// twin heard. Each `to` inherits the DIRECT solo of its `from`, in whichever layer held it
    /// (confirmed and/or temporary). A group's descendants need nothing of their own when the group
    /// itself is the root: the closure over ancestors covers them, so only the roots are copied.
    ///
    /// The listening is then recomputed in every case where a solo is active, inherited or not:
    /// `soloAudibleObjectIDs` is a cache keyed by id too, and a new piece cut out of a child of a
    /// soloed group (or of a soloed stem) is audible by ancestry but absent from that cache until
    /// it is rebuilt. Called once the model AND the engine hold the new pieces, since
    /// `refreshAudibility` reads the tree. `pairs` is origin → new id.
    func inheritSolo(_ pairs: [(from: UUID, to: UUID)]) {
        guard soloIsStored else { return }
        for (from, to) in pairs {
            if soloedIDs.contains(from) { soloedIDs.insert(to) }
            if var temp = tempSoloRoots, temp.contains(from) {
                temp.insert(to)
                tempSoloRoots = temp
            }
        }
        refreshSolo()
    }

    /// Takes an object that no longer exists out of the solo roots — the half of a cut that was
    /// thrown away (@see `cut(ids:atTime:keeping:)`). A root naming nothing would keep `soloActive`
    /// true with nothing left to hear.
    func forgetSolo(_ ids: [UUID]) {
        var changed = false
        for id in ids {
            if soloedIDs.remove(id) != nil { changed = true }
            if var temp = tempSoloRoots, temp.remove(id) != nil {
                settleTempLayer(temp)
                changed = true
            }
        }
        if changed { refreshSolo() }
    }

    // MARK: The set of sound objects on a set of lanes

    /// Everything sitting on `lanes`, with NO time bound at all. The one reader of rows solo has:
    /// a traced zone hands over its `lanes`, a bare caret its own row.
    ///
    /// The absence of a time filter is the whole rule, and it is what tells solo apart from every
    /// other gesture that reads a time selection (`deleteTimeSelection`, `carveTimeRange`…). Those
    /// act on MATTER, so they take what the zone crosses. Solo acts on the LISTENING, and the
    /// listening is not bounded in time since playback stopped being windowed: it starts at
    /// `cursorPosition` and runs past the zone's end, so an object the zone does not touch WILL be
    /// heard, and anything that will be heard has to be part of what one chose to hear.
    ///
    /// Hence a zone drawn across a row holding nothing inside it still solos that row ENTIRELY: the
    /// rows are what the gesture aimed at, and asking for a row is asking for what plays on it.
    /// Anything else makes the neighbour heard or silenced depending on where its block happens to
    /// sit relative to a zone that no longer bounds the playback.
    ///
    /// What "sitting on a lane" means is the visual truth and nothing else: a folded group is
    /// itself the entry on its row, an unfolded one puts its children on rows of their own —
    /// `laneEntries` already resolves that, so what gets soloed is what the eye sees on that row.
    func objectIDs(onLanes lanes: Set<Int>) -> Set<UUID> {
        Set(laneEntries.filter { lanes.contains($0.displayLane) }.map { $0.item.id })
    }

    // MARK: Applying it to the engine + the cached audible set

    /// Recomputes the set of audible objects (leaves + ancestor groups) then hands back to
    /// the listening composition, which pushes the emulated mute to the engine. Called after every change
    /// of solo state. The order matters: the snapshot copies the closure that has just been built.
    func refreshSolo() {
        recomputeSoloAudible()
        refreshAudibility()
    }

    /// (Re)builds `soloAudibleObjectIDs`: every audible leaf, plus the AUXES they
    /// feed, plus the ancestor groups of all of those (a group stays "lit" for as long
    /// as at least one of its descendants is).
    ///
    /// Soloing a clip means wanting to hear it WITH its send: closing the aux it aims at
    /// would be listening to only half the object. Only ITS share of the bus is heard, with
    /// nothing more to do — the other senders are at -96 dB and their tap is taken after
    /// their fader. That is what makes the send relevant at the clip level, and not at the bus level.
    ///
    /// An aux sends too (format 42), so the propagation is a FIXED POINT: an aux that is audible — fed by
    /// an audible sender, or soloed DIRECTLY — opens the aux it sends to, and so on down the chain.
    /// Soloing A therefore also lets B be heard when A sends to B, and what B feeds in turn (decision of
    /// 7 December: a direct solo of an aux hears what that aux goes on to feed). The solo of B itself
    /// still hears the whole chain that ENDS in it (@see `wetListening`, the upstream closure). An
    /// audible but MUTED sender opens its aux all the same: it sends nothing there, the
    /// bus turns over empty — inaudible, and no point duplicating here the silence rule, which
    /// is precisely composed only afterwards (@see refreshSolo).
    private func recomputeSoloAudible() {
        guard hasAnySolo else { soloAudibleObjectIDs = []; return }
        var audible: Set<UUID> = []
        // ONE walk of the tree for the parent of everything: `parentGroup(for:)` searches the whole
        // tree, so asking it once per leaf (and again per ancestor) was quadratic — about a second
        // in Debug for a group of 600 pieces, at every press of the solo key.
        let parents = parentIDMap()

        func closeOverAncestors() {
            for id in Array(audible) {
                var anc = parents[id]
                while let a = anc { audible.insert(a); anc = parents[a] }
            }
        }

        for leaf in allClips where isLeafAudible(leaf, parents: parents) { audible.insert(leaf.id) }
        closeOverAncestors()   // groups first: an audible group can itself send

        let flat = allObjectsFlat
        var settled = false
        while !settled {
            settled = true
            for o in flat where audible.contains(o.id) {
                for s in o.sends where s.isRouted && sendIsAcceptedByPlan(from: o.id, to: s.auxID) {
                    if audible.insert(s.auxID).inserted { settled = false }
                }
            }
            let before = audible.count
            closeOverAncestors()   // a group's aux lights its ancestors too — and an audible group can send
            if audible.count != before { settled = false }
        }

        soloAudibleObjectIDs = audible
    }

    /// The roots of the listening: the confirmed AND the temporary, added together. A single rule, no
    /// priority of one layer over the other. This is also the DIRECT solo in the sense of the listening
    /// composition — the one that beats a mute, as opposed to the solo inherited from an ancestor group
    /// or from a stem. @see AudibilitySnapshot
    var soloRootIDs: Set<UUID> {
        guard let temp = tempSoloRoots else { return soloedIDs }
        return soloedIDs.union(temp)
    }

    /// A leaf is audible if it — or an ancestor — appears in the roots (confirmed ∪
    /// temporary), or if its stem is soloed. "Audible" in the sense of solo alone: the mutes are
    /// composed on top (@see AudibilitySnapshot), they are not read here.
    private func isLeafAudible(_ leaf: SoundObject, parents: [UUID: UUID]) -> Bool {
        let sid = leaf.stemID ?? mainStemID
        if soloedStemIDs.contains(sid) || tempSoloStemIDs.contains(sid) { return true }
        return isInRootClosure(leaf.id, roots: soloRootIDs, parents: parents)
    }

    /// True if `id` — or one of its ancestors — belongs to `roots`.
    private func isInRootClosure(_ id: UUID, roots: Set<UUID>, parents: [UUID: UUID]) -> Bool {
        if roots.contains(id) { return true }
        var anc = parents[id]
        while let a = anc { if roots.contains(a) { return true }; anc = parents[a] }
        return false
    }

    /// child id → id of its IMMEDIATE parent group, for every object under a group (a top-level
    /// object has no entry). One walk, O(N), then CACHED until `items` next changes (dropped by its
    /// `didSet`, with `findIndex`): the inspector, the Send tool and `parentGroup(for:)` all ask for
    /// it, several times per pass. Internal: the Send tool's batch reads it too (@see
    /// `sendToolAuxes(forObjects:)`).
    func parentIDMap() -> [UUID: UUID] {
        // Read through the observable property, cache or not (@see find(id:)).
        let roots = items
        if let parentIDCache { return parentIDCache }
        var map: [UUID: UUID] = [:]
        func walk(_ arr: [SoundObject]) {
            for o in arr {
                guard case .group(let children, _) = o.kind else { continue }
                for c in children { map[c.id] = o.id }
                walk(children)
            }
        }
        walk(roots)
        parentIDCache = map
        return map
    }

}
