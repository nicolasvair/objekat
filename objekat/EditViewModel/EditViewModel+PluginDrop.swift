import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Receiving a dragged plugin, wherever it is let go of
//
// A plugin card leaves the signal view carrying a `PluginDragPayload`, and there are now TWO
// places it can land: a timeline object, and a bus's strip in the toolbar. What happens on
// arrival is the same thing in both — the same three gestures, the same single undo point, the
// same fate for the selection — so it is written ONCE here rather than at each door. The two
// callers differ only in how they name the host: the timeline resolves it from the drop's
// position, a strip already knows which bus it is.

/// The pasteboard side of it: recognising the payload, and getting it off the provider.
enum PluginDrop {

    /// A plugin payload travels as `public.plain-text` — an undeclared custom type is not
    /// instantiated by the pasteboard at all. Text and NOT a file is what identifies it before
    /// anything is decoded; the Finder's drags carry a `fileURL` beside their text.
    nonisolated static func carries(_ p: NSItemProvider) -> Bool {
        p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
            && !p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
    }

    /// What the CURSOR must say while a plugin drag hovers a target that accepts it: a bare drag
    /// MOVES, so no badge, and ⌥ COPIES, so a '+'. ⌘ means nothing here (it used to link, until
    /// 22 October 2026). One definition because the two doors must not drift — a gesture that reads
    /// '+' over a timeline object and nothing over a bus's strip is a gesture one stops trusting,
    /// and the convenience `.onDrop` answers `.copy` to everything, which is how the strip came to
    /// badge a move.
    static func operation(for flags: NSEvent.ModifierFlags) -> DropOperation {
        flags.contains(.option) ? .copy : .move
    }

    /// Reads the payload and lays it down on the host `host()` names.
    ///
    /// The modifiers are read HERE, synchronously, and carried into the closure: the provider's
    /// load is asynchronous, and by the time it answers the hand has let go of ⌥ or ⌘ — reading
    /// them on arrival would make the gesture depend on how long a pasteboard took.
    static func receive(_ provider: NSItemProvider, in viewModel: EditViewModel,
                        host: @escaping @MainActor () -> UUID?) {
        guard carries(provider) else { return }
        let flags = NSEvent.modifierFlags
        // The drop is made: the drag in flight is over (@see PluginDragSession).
        PluginDragSession.shared.end()
        provider.loadDataRepresentation(forTypeIdentifier: UTType.plainText.identifier) { data, _ in
            guard let data,
                  let payload = try? JSONDecoder().decode(PluginDragPayload.self, from: data)
            else { return }
            Task { @MainActor in
                guard let targetID = host() else { return }
                viewModel.acceptPluginDrop(payload, on: targetID, modifiers: flags)
            }
        }
    }
}

// MARK: - What a drop would DO — one resolver for the cursor, the band and the drop itself

/// Where a drop lands in the TARGET host's chain.
enum PluginDropSite: Equatable {
    /// An object under the timeline's cursor, or a bus's strip: the host as a whole — the end of
    /// its root series.
    case hostEnd
    /// A precise place of the signal view: a series (the root, a parallel branch, an FX link's
    /// block) and the index in it where the card would be inserted.
    case series(SeriesLocation, index: Int)
}

/// What releasing a plugin drag HERE would do. The single answer the timeline's delegate, a bus's
/// strip and the signal view's cards and cables read for the cursor (`.forbidden` or not) and for
/// the band, and that the drop itself then carries out — so what the hand is told and what happens
/// cannot drift apart.
enum PluginDropOutcome: Equatable {
    // — plain plugins, wherever they come from —
    /// The card(s) leave the source chain for the target's (or reorder inside one chain).
    case move
    /// Independent copies: new identities, no link of any kind.
    case copy
    // — a whole bin's block, grabbed by its header —
    /// The block moves: the target joins the bin and the source loses its block (a DETACHED block
    /// travels as it is, local output and all, with fresh instance ids). Within one host it is a reorder.
    case moveBlock
    /// ⌥: the target joins the bin and the source KEEPS its block — every copy of a bin is a link.
    case copyBlock
    // — plugins and FX link blocks —
    /// A plain plugin of the target host moves INTO an attached bin (its instance on this host keeps
    /// its id and becomes a member; every other member gets one).
    case adoptIntoBin(UUID)
    /// An independent copy of the plugin is added to the bin's definition (every member gets one).
    case copyIntoBin(UUID)
    /// An instance of an attached bin let go OUTSIDE it: the plugin leaves the bin for EVERY member
    /// and stays here as a plain one.
    case extractFromBin(UUID)
    /// Nothing happens, and the cursor says so. The reason is for the machine (the API's dry run).
    case refuse(String)
    // — a SEND card in the hand (INC 2, @see SendDrop): it travels through the same doors —
    /// The send is taken at the slot the line names.
    case sendTaken(SendDropBanner)
    /// A send cannot go here; the line says why (the cursor is the refusing one).
    case sendRefused(SendDropBanner)

    var isRefusal: Bool {
        switch self {
        case .refuse, .sendRefused: return true
        default: return false
        }
    }

    /// The cursor's verdict: `.forbidden` for a refusal, a bare MOVE where something is carried over
    /// or reordered, a COPY (the '+') where a copy is made.
    var operation: DropOperation {
        switch self {
        case .refuse, .sendRefused: return .forbidden
        case .sendTaken: return .move
        case .move, .moveBlock, .adoptIntoBin, .extractFromBin: return .move
        case .copy, .copyBlock, .copyIntoBin: return .copy
        }
    }

    /// The band's context for this outcome (@see PluginDropHint.Context): what a release would do, or why
    /// it would do nothing. nil when there is nothing to say (@see PluginDropRefusal).
    func hintContext() -> PluginDropHint.Context? {
        switch self {
        case .refuse(let why): return PluginDropRefusal.titleKey(reason: why).map { .refusal($0) }
        case .sendTaken(let b), .sendRefused(let b): return .send(b)
        case .move, .copy: return .host
        case .adoptIntoBin, .copyIntoBin: return .intoBin
        case .extractFromBin: return .outOfBin
        case .moveBlock, .copyBlock: return .blockMove
        }
    }

    /// Why nothing happens — for the command API's dry run; nil when something does.
    var refusalReason: String? { if case .refuse(let why) = self { return why } else { return nil } }

    /// A stable name for the command API (`plugin.drop_at`'s `outcome`).
    var apiName: String {
        switch self {
        case .move: return "move"
        case .copy: return "copy"
        case .moveBlock: return "move_block"
        case .copyBlock: return "copy_block"
        case .adoptIntoBin: return "adopt_into_bin"
        case .copyIntoBin: return "copy_into_bin"
        case .extractFromBin: return "extract_from_bin"
        case .refuse: return "refuse"
        case .sendTaken: return "send_taken"
        case .sendRefused: return "send_refused"
        }
    }
}

extension EditViewModel {

    /// What `payload`, released over `targetID` at `site` with `flags` held, would do. A pure READING —
    /// it changes nothing, so it can be asked on every mouse movement (the cursor and the band) and by a
    /// dry run of the API, and the drop then carries out exactly what it answered.
    ///
    /// The rules, from the decisions on the FX link rework and the modifiers rework (⌘ means nothing
    /// to a plugin drop any more — it used to link, a job that belongs to the FX link alone):
    ///  • a PLAIN plugin: nothing = move, ⌥ = independent copy. Aimed INSIDE an attached bin: nothing =
    ///    adopt it into the bin (only a plain plugin not already in a block), ⌥ = an independent copy
    ///    added to the bin;
    ///  • an INSTANCE of an attached bin: inside its own bin a move reorders the definition; outside it
    ///    (same host), nothing = it leaves the bin for every member and stays here, ⌥ = an independent
    ///    copy; onto ANOTHER host, nothing = refused (a move would empty the bin for this host alone),
    ///    ⌥ = an independent copy;
    ///  • a whole BLOCK: nothing (or ⌘) = it moves (the target joins the bin, the source loses it),
    ///    ⌥ = the target joins and the source keeps its own; refused if the target already holds the
    ///    bin, if it is the source itself (⌥ on the same host), or aimed inside another block (a bin
    ///    does not hold a bin);
    ///  • an INSTRUMENT: its slot, on another MIDI clip or on a group the instrument rule accepts (E5), nothing = move,
    ///    ⌥ = copy; the source is an object's slot or a MIDI input's.
    func pluginDropOutcome(_ payload: PluginDragPayload, toHost targetID: UUID,
                           at site: PluginDropSite = .hostEnd,
                           flags: NSEvent.ModifierFlags) -> PluginDropOutcome {
        let sourceID = payload.sourceObjectID
        let alt = flags.contains(.option)
        guard let targetChain = chainPlugins(targetID) else { return .refuse("unknown target host") }
        // A SEND's mini-chain (INC 3) on either side: plain plugins only, in ONE series, never linked.
        let targetIsSend = isSendChainHost(targetID) && find(id: targetID) == nil
        let sourceIsSend = isSendChainHost(sourceID) && find(id: sourceID) == nil
        if targetIsSend {
            if isInstrument(payload.pluginID, of: sourceID) { return .refuse(SendChain.Refusal.leavesOnly.rawValue) }
            switch site {
            case .hostEnd, .series(.root, _): break
            default: return .refuse(SendChain.Refusal.leavesOnly.rawValue)
            }
        }

        // An INPUT's chain (the Inputs tab's rectangles): nothing during a recording, nothing on an input that is not
        // there now, no FX link bin; an audio input takes no instrument.
        let targetInput = inputHostKind(targetID)
        if targetInput != nil, let why = inputHostDropRefusal(targetID) { return .refuse(why) }

        // AN INSTRUMENT lives in its object's slot, not in a chain.
        if isInstrument(payload.pluginID, of: sourceID) {
            guard case .hostEnd = site else { return .refuse("an instrument only goes to an object's instrument slot") }
            guard sourceID != targetID else { return .refuse("source and target are the same object") }
            // A MIDI input takes it, replacing the one it has (its FX stay behind); an audio input has no slot.
            if let kind = targetInput {
                guard case .midi = kind else { return .refuse("an audio input takes no instrument") }
                return alt ? .copy : .move
            }
            // A MIDI clip or a group takes it (a bus, an audio clip, an input of the card do not); the group rule
            // is asked as a SILENT read, so that the cursor says what the drop will do before the hand lets go.
            guard let target = find(id: targetID), target.isMIDI || target.isGroup else {
                return .refuse("the target has no instrument slot")
            }
            // A MOVE is judged on the tree as it will be (the instance gone from its source): group → own child and back.
            let moved = alt ? nil : (pluginID: payload.pluginID, from: sourceID)
            if let why = instrumentRefusal(on: targetID, moving: moved) { return .refuse(Self.refusalText(why)) }
            return alt ? .copy : .move
        }
        guard let sourceChain = chainPlugins(sourceID) else { return .refuse("unknown source host") }
        let sameHost = sourceID == targetID

        // Where the site lands, as far as bins are concerned.
        enum BinSite { case outside, attached(UUID), detachedBlock, unknown }
        let binSite: BinSite = {
            // A branch of a parallel block that sits INSIDE an attached bin (format 50) is the bin's, like its
            // block's own series: what lands there lands in the definition, for every member.
            if case .series(let loc, _) = site, case .voice = loc,
               let r = fxDefinitionRack(of: loc, on: targetID) { return .attached(r.linkID) }
            guard case .series(.block(let blockID), _) = site else { return .outside }
            guard let b = Self.findBlock(blockID, in: targetChain), let fb = b.fxBlock else { return .unknown }
            return fb.isDetached ? .detachedBlock : .attached(fb.linkID)
        }()
        if case .unknown = binSite { return .refuse("unknown block at the drop site") }

        // A WHOLE BLOCK, grabbed by its header.
        if let block = Self.findBlock(payload.pluginID, in: sourceChain), let fb = block.fxBlock {
            if targetIsSend { return .refuse(SendChain.Refusal.leavesOnly.rawValue) }     // no bin on a send
            if targetInput != nil { return .refuse("an FX link does not go on an input") }
            guard payload.ids.count == 1 else { return .refuse("a block travels alone") }
            switch binSite {
            case .outside: break
            default: return .refuse("a bin does not hold a bin")
            }
            if sameHost {
                if alt { return .refuse("this host already holds the FX link") }
                guard case .series = site else { return .refuse("source and target are the same host") }
                return .moveBlock
            }
            if Self.fxBlocks(in: targetChain).contains(where: { $0.fxBlock?.linkID == fb.linkID }) {
                return .refuse("the target already holds this FX link")
            }
            guard fxLink(fb.linkID) != nil else { return .refuse("the FX link is no longer in the registry") }
            return alt ? .copyBlock : .moveBlock
        }

        // CARDS: leaves of the source chain.
        let leaves = Self.flattenLeaves(sourceChain)
        let found = payload.ids.compactMap { id in leaves.first { $0.id == id } }
        guard !found.isEmpty, found.count == payload.ids.count else { return .refuse("unknown plugin") }
        let definitions = payload.ids.map { fxDefinition(ofInstance: $0, on: sourceID) }
        let binned = definitions.compactMap { $0 }
        // A parallel block's carrier never enters a send (its leaves may, one by one).
        if targetIsSend {
            if found.contains(where: { !SendChain.accepts($0) }) { return .refuse(SendChain.Refusal.leavesOnly.rawValue) }
            // An FX link's instance: only its independent copy (⌥).
            if !binned.isEmpty { return alt ? sendCapacity(found.count, targetID) ?? .copy
                                                    : .refuse("an FX link's plugin does not move to a send (⌥ copies it)") }
        }

        // — instances of an ATTACHED bin —
        if !binned.isEmpty {
            guard binned.count == payload.ids.count else {
                return .refuse("a drag cannot mix an FX link's plugins with plain ones")
            }
            let links = Set(binned.map(\.linkID))
            guard links.count == 1, let linkID = links.first else {
                return .refuse("the plugins belong to different FX links")
            }
            switch binSite {
            case .attached(let siteLink):
                if siteLink == linkID && sameHost { return alt ? .copyIntoBin(siteLink) : .move }   // reordering its own bin
                if alt { return .copyIntoBin(siteLink) }
                return .refuse("a plugin does not move from one FX link to another")
            case .outside, .detachedBlock:
                if sameHost {
                    if alt { return .copy }
                    guard case .series = site else { return .refuse("source and target are the same host") }
                    return .extractFromBin(linkID)
                }
                if alt { return .copy }
                return .refuse("an FX link's plugin does not move to another host (⌥ copies it)")
            case .unknown:
                return .refuse("unknown block at the drop site")
            }
        }

        // — plain plugins (possibly the instances of a DETACHED block, which are plain ones) —
        if case .attached(let siteLink) = binSite {
            if alt { return .copyIntoBin(siteLink) }
            guard found.allSatisfy(Self.isFXLinkEligible),
                  found.allSatisfy({ Self.enclosingFXBlock(of: $0.id, in: sourceChain) == nil }) else {
                return .refuse("a linked plugin, or one already in a block, cannot join an FX link")
            }
            return .adoptIntoBin(siteLink)
        }
        if sameHost {
            if alt { return sendCapacity(found.count, targetID) ?? .copy }
            guard case .series = site else { return .refuse("source and target are the same host") }
            return .move
        }
        if targetIsSend || sourceIsSend {
            return sendCapacity(found.count, targetID) ?? (alt ? .copy : .move)
        }
        return alt ? .copy : .move
    }

    /// Why nothing can be dropped on the input chain `hostID` right now — nil when something can (or when it is no input's).
    /// The same words go to the cursor, the API's dry run and the drop itself.
    func inputHostDropRefusal(_ hostID: UUID) -> String? {
        guard let kind = inputHostKind(hostID) else { return nil }
        if isRecording { return "an input's chain does not change during a recording" }
        switch kind {
        case .audio(let key):
            if InputChains.group(ofKey: key) != nil { break }          // in a group, a chain is there even with the inputs closed
            guard let ref = InputChains.inputRef(forKey: key), visibleRecordInputs.contains(ref) else {
                return "this input is not on the card now"
            }
        case .midi(let id):
            if InputChains.group(ofKey: id) != nil { break }
            guard let chain = inputChains.midi[id], resolvedMidiInput(chain.input) != nil else {
                return "this MIDI input is not here now"
            }
        }
        return nil
    }

    /// `.refuse(chainFull)` if `adding` more plugins do not fit in the send's mini-chain `hostID`
    /// names; nil for any other host, or when they fit.
    private func sendCapacity(_ adding: Int, _ hostID: UUID) -> PluginDropOutcome? {
        sendChainRefusal(adding: adding, to: hostID).map { .refuse($0.rawValue) }
    }

    /// Lays a dragged payload down on a chain HOST — a timeline object or a bus, which are the
    /// same thing to a chain (@see chainPlugins). Two gestures, as everywhere a plugin is
    /// dragged: nothing = move, ⌥ = an independent copy.
    ///
    /// @return true if something was laid down.
    @discardableResult
    func acceptPluginDrop(_ payload: PluginDragPayload, on targetID: UUID,
                          modifiers flags: NSEvent.ModifierFlags, branch: Int? = nil) -> Bool {
        // A drop on an input's rectangle whose chain was not held mounted: the chain is mounted for the edit (the compile
        // does it and leaves it in `openInputHosts`) and let go again, the plugins' live states captured.
        let wasOpen = openInputHosts.contains(targetID)
        defer { if isInputHost(targetID), !wasOpen { closeInputHost(targetID) } }
        return performPluginDrop(payload, on: targetID, at: .hostEnd, modifiers: flags, branch: branch)
    }

    /// Resolves the drop (@see pluginDropOutcome) and carries out what it answers: ONE undo point for
    /// the gesture, whatever it takes.
    @discardableResult
    /// `branch`: an instrument let go on the slot of one of several.
    func performPluginDrop(_ payload: PluginDragPayload, on targetID: UUID, at site: PluginDropSite,
                           modifiers flags: NSEvent.ModifierFlags, branch: Int? = nil) -> Bool {
        let outcome = pluginDropOutcome(payload, toHost: targetID, at: site, flags: flags)
        switch outcome {
        case .refuse(let why):
            if let key = PluginDropRefusal.titleKey(reason: why) { refuse(L(key)) }
            return false
        case .sendTaken, .sendRefused:
            // (a send card never comes through here: @see SendDrop)
            return false

        case .move, .copy:
            // AN INSTRUMENT (the MIDI zone): it does not join the target's FX chain — it needs MIDI at
            // its input — but its instrument SLOT. The same two gestures.
            // @see EditViewModel.transferInstrument
            if isInstrument(payload.pluginID, of: payload.sourceObjectID) {
                transferInstrument(sourceObjectID: payload.sourceObjectID,
                                   pluginID: payload.pluginID,
                                   targetObjectID: targetID,
                                   copy: outcome != .move, branch: branch)
                return true
            }
            var place: (SeriesLocation, Int)? = nil
            if case .series(let loc, let idx) = site { place = (loc, idx) }
            // Within ONE chain: a reorder (the engine instance is kept) or an independent copy laid at
            // the place, which `transferPlugins` (about two hosts) does not do.
            if payload.sourceObjectID == targetID, let (loc, idx) = place {
                if outcome == .copy {
                    return synopticCopyPlugin(objectID: targetID, pluginID: payload.pluginID, to: loc, at: idx)
                }
                return synopticReorder(objectID: targetID, pluginID: payload.pluginID, to: loc, at: idx)
            }
            // ONE card or a whole SELECTION, the same two gestures either way and the same single
            // undo point: the payload says what it carries (@see PluginDragPayload.ids), the transfer
            // says what it does.
            let mode: PluginTransferMode = outcome == .copy ? .copy : .move
            // Was it the selection itself that was taken? Asked BEFORE the transfer, which is about to
            // move the ids it names.
            let wasSelection = selectedPluginHostID == payload.sourceObjectID
                && selectedPluginIDs == Set(payload.ids)
            let placed = transferPlugins(payload.ids, from: payload.sourceObjectID,
                                         to: targetID, mode: mode, at: place)
            // A MOVE hands the cards new identities. The selection follows them into the target chain
            // when it WAS the thing dragged; otherwise it named cards that have just left, so it is
            // given up rather than left pointing at nothing — and with it the keyboard goes back to
            // the timeline.
            if mode == .move, !placed.isEmpty {
                // (a drop on an input's rectangle whose popup is closed shows nothing to select in)
                let targetShown = !isInputHost(targetID) || openInputStripHost == targetID
                if wasSelection && targetShown {
                    setPluginSelection(Set(placed), host: targetID)
                } else if selectedPluginHostID == payload.sourceObjectID {
                    clearPluginSelection()
                }
            }
            return !placed.isEmpty

        case .moveBlock:
            // Within one host: the block changes place, as one piece.
            if payload.sourceObjectID == targetID, case .series(let loc, let idx) = site {
                return synopticReorder(objectID: targetID, pluginID: payload.pluginID, to: loc, at: idx)
            }
            var place: (SeriesLocation, Int)? = nil
            if case .series(let loc, let idx) = site { place = (loc, idx) }
            let moved = transferFXBlock(blockID: payload.pluginID, from: payload.sourceObjectID, to: targetID,
                                        at: place, copy: false)
            // The block's instances have left the source chain: a selection of them points at nothing.
            if moved, selectedPluginHostID == payload.sourceObjectID { clearPluginSelection() }
            return moved

        case .copyBlock:
            var place: (SeriesLocation, Int)? = nil
            if case .series(let loc, let idx) = site { place = (loc, idx) }
            return transferFXBlock(blockID: payload.pluginID, from: payload.sourceObjectID, to: targetID,
                                   at: place, copy: true)

        case .adoptIntoBin(let linkID):
            guard case .series(_, let idx) = site else { return false }
            // From another host, the plugins first MOVE to the target's chain (new identities, one undo
            // point for the whole gesture), then join the bin there.
            pushUndo()
            var ids = payload.ids
            if payload.sourceObjectID != targetID {
                ids = transferPlugins(payload.ids, from: payload.sourceObjectID, to: targetID,
                                      mode: .move, undo: false)
                if selectedPluginHostID == payload.sourceObjectID { clearPluginSelection() }
            }
            let defs = fxAdoptPlugins(hostID: targetID, pluginIDs: ids, linkID: linkID, at: idx,
                                      voice: binVoice(site, on: targetID), undo: false)
            // Within one host the instances kept their ids, so a selection still holds; from another host
            // the selection follows the moved plugins (new ids) into the bin.
            if !defs.isEmpty, payload.sourceObjectID != targetID {
                setPluginSelection(Set(ids), host: targetID)
            }
            return !defs.isEmpty

        case .copyIntoBin(let linkID):
            guard case .series(_, let idx) = site, let source = chainPlugins(payload.sourceObjectID) else { return false }
            let leaves = Self.flattenLeaves(source)
            let found = payload.ids.compactMap { id in leaves.first { $0.id == id } }
            return !fxAddPluginCopies(linkID: linkID, of: found, at: idx, voice: binVoice(site, on: targetID)).isEmpty

        case .extractFromBin:
            guard case .series(let loc, let idx) = site else { return false }
            // The plugins keep their ids (they are plain now), so a selection of them still holds.
            return !fxExtractPlugins(hostID: targetID, pluginIDs: payload.ids, at: (loc, idx)).isEmpty
        }
    }

    /// The definition's branch a drop site stands for, when it is a branch of a parallel block of an attached
    /// bin (format 50); nil for the bin's own series (and anything else).
    private func binVoice(_ site: PluginDropSite, on hostID: UUID) -> (rackID: UUID, index: Int)? {
        guard case .series(let loc, _) = site, let r = fxDefinitionRack(of: loc, on: hostID) else { return nil }
        return (r.rackID, r.voiceIndex)
    }
}
