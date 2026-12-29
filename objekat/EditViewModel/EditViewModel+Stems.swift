import SwiftUI
import AppKit

extension EditViewModel {

    // MARK: - The stem of a new group

    /// The bus decision for a group being formed.
    enum GroupStemChoice {
        /// The bus chosen (nil = Main).
        case stem(UUID?)
        /// The user gave up: group nothing.
        case cancelled
    }

    /// The bus a group formed of `members` must carry.
    ///
    /// All on the SAME bus → the group joins it: grouping is a gesture of structure, it has
    /// no reason to move the sound onto another bus (the earlier behaviour sent the group
    /// back to the Main every time). MIXED buses → we ask: a group is a
    /// submix, it leaves through a single bus and all of its content follows it there — deciding on our own
    /// would move, or silence, part of the selection without saying so.
    func stemForNewGroup(from members: [SoundObject]) -> GroupStemChoice {
        let distinct = Set(members.map { $0.stemID ?? mainStemID })
        if distinct.count <= 1 {
            let sid = distinct.first ?? mainStemID
            return .stem(sid == mainStemID ? nil : sid)
        }
        return askStemForNewGroup(among: distinct)
    }

    private func askStemForNewGroup(among candidates: Set<UUID>) -> GroupStemChoice {
        // The toolbar's order (the project's order, Main at the head if it is concerned).
        let choices = stems.filter { candidates.contains($0.id) }
        guard !choices.isEmpty else { return .stem(nil) }

        // The order of the titles IS that of `choices`: the automatic policy takes the
        // first, hence the stem at the head of the toolbar (Main if it is concerned).
        if let raw = CommandQuestion.current?.params["stem"], case .string(let s) = raw, let id = UUID(uuidString: s),
           choices.contains(where: { $0.id == id }) { return .stem(id == mainStemID ? nil : id) }
        let titles = choices.map { $0.id == mainStemID ? L("stem.main.name") : $0.name }
        guard let index = choose(L("stem.choose.title"),
                                 L("stem.choose.info"),
                                 options: titles,
                                 confirmTitle: L("stem.choose.confirm"),
                                 hint: "the objects are on several stems: pass stem, one of "
                                     + choices.map { "\($0.id.uuidString) (\($0.id == mainStemID ? "Main" : $0.name))" }
                                       .joined(separator: ", "))
        else { return .cancelled }

        let picked = choices[index]
        return .stem(picked.id == mainStemID ? nil : picked.id)
    }

    /// Aligns `stemID` over a whole sub-tree. A child of a group has no bus of its own: it
    /// follows its group (the same invariant as `assignStem` and `disbandGroup`, applied here from
    /// creation / entry into a group onwards).
    static func propagatingStemID(_ sid: UUID?, in children: [SoundObject]) -> [SoundObject] {
        children.map { child in
            var c = child
            c.stemID = sid
            if case .group(let grandchildren, let isExpanded) = c.kind {
                c.kind = .group(children: propagatingStemID(sid, in: grandchildren),
                                isExpanded: isExpanded)
            }
            return c
        }
    }

    // MARK: - Stems

    func stemColor(for objectID: UUID) -> Color {
        guard let obj = find(id: objectID) else { return .cyan }
        let sid = obj.stemID ?? mainStemID
        return stems.first(where: { $0.id == sid })?.color ?? stems.first?.color ?? .cyan
    }

    func stem(for objectID: UUID) -> Stem? {
        guard let obj = find(id: objectID) else { return stems.first }
        let sid = obj.stemID ?? mainStemID
        return stems.first(where: { $0.id == sid }) ?? stems.first
    }

    // Creating, deleting, renaming, recolouring, detaching a stem: each pushes its undo. A stem has no level of its own
    // (M-MIX-11): a gain stage in its chain gives it one.
    @discardableResult
    func addStem(name: String, colorIndex: Int = 1, format: StemFormat = .stereo) -> UUID {
        pushUndo()
        let stem = Stem(id: UUID(), name: name, colorIndex: colorIndex, format: format)
        stems.append(stem)
        isDirty = true
        return stem.id
    }

    func removeStem(id: UUID) {
        guard stems.first?.id != id else { return }  // the Main cannot be deleted
        pushUndo()

        // Every object of the stem, GROUPS INCLUDED: `allClips` flattens the groups, yet it is a
        // group itself that would be left with a dangling `stemID`. A stemID pointing at a deleted
        // stem is not cosmetic: the scope of a top-level send is read from it.
        var members: [SoundObject] = []
        func walk(_ arr: [SoundObject]) {
            for o in arr {
                if o.stemID == id { members.append(o) }
                if case .group(let children, _) = o.kind { walk(children) }
            }
        }
        walk(items)

        engine?.disbandStemBus(id.uuidString, memberIDs: members.map(\.id.uuidString))
        for m in members {
            update(id: m.id) { $0.stemID = nil }
        }
        stems.removeAll { $0.id == id }
        renumberDefaultStemNames()

        // Deleting a MUTED stem left its objects silent: the bus no longer exists, so the
        // composition has to be redone for everybody (and the snapshot purged of that stem).
        refreshAudibility()
        // With the stem gone, everybody ends up at the Main: some sends become possible again.
        resyncAllSends()
        isDirty = true
    }

    func renameStem(id: UUID, name: String) {
        guard let i = stems.firstIndex(where: { $0.id == id }) else { return }
        let newName = name.isEmpty ? "Stem" : name
        guard stems[i].name != newName else { return }
        pushUndo()
        stems[i].name = newName
        followRename(of: [id], to: newName)       // the FX link bins made from this stem (B.9)
        isDirty = true
    }

    /// Changes the stem's identity colour (a right-click on a toolbar slice).
    /// Does NOT touch the clips' custom colours: those left on "the stem's colour"
    /// (`colorIndex == nil`) repaint by themselves, and clips with a custom colour see only
    /// their stem band (the top 10%) update — it is all reactive through `stemColor(for:)`.
    /// `hex`: a FREE colour (0xRRGGBB); one of the palette's is taken as the palette's.
    func recolorStem(id: UUID, hex: Int) {
        if let k = ObjekatPalette.stemsHex.firstIndex(of: hex & 0xFFFFFF) { recolorStem(id: id, colorIndex: k) }
        else { recolorStem(id: id, colorIndex: nil, hex: hex & 0xFFFFFF) }
    }
    func recolorStem(id: UUID, colorIndex: Int) { recolorStem(id: id, colorIndex: colorIndex, hex: nil) }

    private func recolorStem(id: UUID, colorIndex: Int?, hex: Int?) {
        guard let i = stems.firstIndex(where: { $0.id == id }) else { return }
        pushUndo()
        if let colorIndex { stems[i].colorIndex = colorIndex }
        stems[i].colorHex = hex
        isDirty = true
    }

    func assignStem(objectID: UUID, stemID: UUID) {
        guard let obj = find(id: objectID), !obj.isPicture else { return }   // a picture makes no sound: no bus
        // A CHILD of a group has no stem assignment of its own: its output feeds the
        // group's submix, and it is the group (the root) that belongs to a stem. (Routing a
        // child directly to a stem while staying in the group = a future "edit group",
        // not implemented.) The UI shows "output → group" instead (GroupRoutingZoneView).
        guard parentGroup(for: objectID) == nil else { return }
        // An AUX, on the other hand, has one: the engine brings its return up into the stem that
        // carries it, so its wet goes through the bus's FX
        // and counts in its meter. That is also what defines the scope of a top-level send:
        // the objects of the same stem, plus all the others if the aux is at the Main (see `canRouteSend`)
        // — moving an aux to or out of the Main therefore widens or narrows its clientele.
        let oldStemID = obj.stemID ?? mainStemID
        guard oldStemID != stemID else { return }
        let isMain = (stemID == mainStemID)
        let newStemID: UUID? = isMain ? nil : stemID
        update(id: objectID) { $0.stemID = newStemID }
        if case .group(let children, _) = obj.kind {
            // Recursive propagation into every descendant (sub-groups included).
            func propagate(_ kids: [SoundObject]) {
                for child in kids {
                    update(id: child.id) { $0.stemID = newStemID }
                    if case .group(let grandkids, _) = child.kind {
                        propagate(grandkids)
                    }
                }
            }
            propagate(children)
        }

        // The stem takes part in composing the silence: joining a muted bus (or leaving it)
        // changes what the engine must hear, with no volume having moved. Targeted, and not
        // a global refreshAudibility: `assignStemSelected` calls this in a loop.

        // The scope of a top-level send is the stem: this move can tip it either
        // way — breaking the sends that now cross a bus, and restoring those that
        // find themselves reunited. The same reason as after a (un)grouping. @see canRouteSend
        resyncAllSends()
        isDirty = true
    }

    func assignStemSelected(stemID: UUID) {
        guard !selectedIDs.isEmpty else { return }
        for id in selectedIDs { assignStem(objectID: id, stemID: stemID) }
        if let why = stemRefusal(for: selectedIDs) { refuse(why) }
    }

    /// Why some of `ids` cannot choose a stem (nil = they all can): a picture has none, a child leaves through its
    /// group (M-MIX-06, M-MIX-07) — unless that group is taken along.
    func stemRefusal(for ids: Set<UUID>) -> String? {
        let objects = ids.compactMap { find(id: $0) }
        if objects.contains(where: { o in
            var up = parentGroup(for: o.id)
            guard up != nil else { return false }
            while let g = up { if ids.contains(g.id) { return false }; up = parentGroup(for: g.id) }
            return true
        }) { return L("refusal.stem.child") }
        return objects.contains(where: \.isPicture) ? L("refusal.stem.picture") : nil
    }

    // MARK: - Reordering the bar

    /// Moves a stem to `toIndex` in `stems` (the order the toolbar, the popover numbers and
    /// every "digit + N" shortcut all read straight off — @see StemReorder for the drag's own
    /// arithmetic). The Main (`stems[0]`) can neither be moved nor be a target: it is what every
    /// other rule in the app (`removeStem`, `applySnapshot`'s `dropFirst`, loading) already
    /// assumes stays first. No-op if `id` names the Main, if `toIndex` falls outside
    /// `1...stems.count - 1`, or if it names the position the stem is already at.
    func moveStem(id: UUID, toIndex: Int) {
        guard id != mainStemID,
              let from = stems.firstIndex(where: { $0.id == id }), from != 0,
              (1...(stems.count - 1)).contains(toIndex),
              from != toIndex
        else { return }
        pushUndo()
        let stem = stems.remove(at: from)
        stems.insert(stem, at: toIndex)
        renumberDefaultStemNames()
        isDirty = true
    }

    /// A stem still wearing its default name ("Stem N", given by the toolbar's "+" after its
    /// position) keeps following its position: after a reorder or a deletion it becomes
    /// "Stem <new number>". A name the user typed is never touched. The Main is out of scope.
    /// No undo push of its own: always called inside a mutation that has already pushed one.
    func renumberDefaultStemNames() {
        var renamed: [(id: UUID, name: String)] = []
        for i in stems.indices.dropFirst() where Self.isDefaultStemName(stems[i].name) {
            let name = "Stem \(i + 1)"
            if stems[i].name != name { stems[i].name = name; renamed.append((stems[i].id, name)) }
        }
        followRenames(renamed)                    // the FX link bins made from these stems (M-MIX-04)
    }

    static func isDefaultStemName(_ name: String) -> Bool {
        guard name.hasPrefix("Stem ") else { return false }
        let digits = name.dropFirst(5)
        return !digits.isEmpty && digits.allSatisfy(\.isASCII) && digits.allSatisfy(\.isNumber)
    }

    // MARK: - The meters of the stems and of the master

    /// The 0..1 (peak) level at the bus's output, to be polled for the meter. Main = the general output (master).
    func stemLevel(_ stemID: UUID) -> Float {
        guard let engine else { return 0 }
        if stemID == mainStemID { return engine.audioLevelForMaster() }
        return engine.audioLevel(forStem: stemID.uuidString)
    }

    /// The routing of a stem's output to the Main (master). false = a detached bus (no longer
    /// contributing to the main mix). Meaningless for the Main itself.
    @discardableResult
    func setStemRouteToMain(_ stemID: UUID, on: Bool) -> String? {
        guard stemID != mainStemID,
              let i = stems.firstIndex(where: { $0.id == stemID }),
              stems[i].routeToMain != on else { return nil }
        return setStemOutput(stemID, on ? .main : .none)
    }

    // MARK: - Where a bus goes, and its latency (I-AUD-12, I-AUD-14)

    /// The Main leaves by a pair, always.
    func output(of stem: Stem) -> StemOutput { stem.id == mainStemID ? .pair(stem.outputPair ?? 0) : stem.output }

    /// The pairs the card has, by what is written on it. Behind an odd last channel, nothing.
    var cardOutputPairs: Int { (engine?.outputChannelNames().count ?? 0) / 2 }

    /// The pair chosen is not on the card: the Main then plays on the first, another stem is silent (S-AUD-09).
    func outputIsAbsent(_ stem: Stem) -> Bool {
        guard case .pair(let k) = output(of: stem), AudioDeviceStatus.shared.snapshot.name != nil else { return false }
        return k > 0 && k >= cardOutputPairs
    }

    func absentOutputNote(_ stem: Stem) -> String? {
        guard outputIsAbsent(stem), case .pair(let k) = output(of: stem) else { return nil }
        return L(stem.id == mainStemID ? "stem.output.absent.main" : "stem.output.absent.stem", StemOutput.name(ofPair: k))
    }

    /// nil = done, otherwise why not, in the interface's words.
    @discardableResult
    func setStemOutput(_ stemID: UUID, _ next: StemOutput) -> String? {
        guard let i = stems.firstIndex(where: { $0.id == stemID }) else { return nil }
        let isMain = stemID == mainStemID
        if isMain { guard case .pair = next else { return nil } }
        guard output(of: stems[i]) != next else { return nil }
        if let why = audioCardLock { return why }
        pushUndo()
        if isMain, case .pair(let k) = next { stems[i].outputPair = k == 0 ? nil : k } else { stems[i].output = next }
        isDirty = true
        return nil
    }

    /// Does this bus have a latency of its own? One that goes to the Main follows the Main's.
    func hasOwnLatency(_ stem: Stem) -> Bool { if case .pair = output(of: stem) { return true } else { return false } }

    @discardableResult
    func setStemLatency(_ stemID: UUID, _ frames: Int) -> String? {
        guard let i = stems.firstIndex(where: { $0.id == stemID }), LatencyChoice.isValid(frames),
              (stems[i].latency ?? LatencyChoice.usual) != frames else { return nil }
        if let why = audioCardLock { return why }
        pushUndo()
        stems[i].latency = frames == LatencyChoice.usual ? nil : frames
        isDirty = true
        return nil
    }

    // MARK: - The bus mute (the "digit + M" shortcut)
    //
    // A stem's mute does NOT cut its bus's output: it is composed at the level of the
    // objects, which go to -96 dB (@see EditViewModel+Audibility). Two reasons for cutting at the
    // source rather than at the bus's output: an object's fader is upstream of its send tap,
    // so a muted object also stops feeding the auxes — a cut bus used to leave its reverb
    // ringing in the Main; and the state stays DERIVED from `stems[i].muted`, never copied into the
    // objects, otherwise un-muting a bus would crush the clip mutes.

    /// Toggles a stem's mute (all of its objects at once). The Main cannot be muted. The items
    /// assigned to the stem are dimmed in the timeline (see isMutedInMix).
    func toggleStemMute(_ stemID: UUID) {
        guard stemID != mainStemID else { refuse(L("refusal.stem.muteMain")); return }
        guard let i = stems.firstIndex(where: { $0.id == stemID }) else { return }
        pushUndo()
        stems[i].muted.toggle()
        refreshAudibility()
        isDirty = true
    }

    // "Is this object in a muted stem?" is not exposed here: the question never arises
    // on its own — a direct solo lifts that mute — and two functions answering the same
    // thing end up no longer saying the same thing. The answer is in `AudibilitySnapshot`,
    // which composes it with the rest (`isMutedInMix`, `isSilenced`).

    // MARK: - Per-bus FX (INC 2)

    /// Reapplies the remembered bus FX chains to the engine (stems + Main/master). To be called
    /// after loading a project, once the buses are created and the Main is declared (`setMasterStemKey`).
    /// `compileRack` reads the model's plugins + chain gains through the host primitives.
    /// needsChainCompile: a bus with plugins (gain stages included).
    func syncStemPlugins() {
        for stem in stems where stem.needsChainCompile {
            compileRack(objectID: stem.id)
        }
    }
}
