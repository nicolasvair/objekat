import Foundation

// WHAT THE HAND MAY DO WHILE A CONSOLIDATION RENDERS.
//
// A consolidation is asynchronous: the engine renders a CLONE of the Edit taken at the launch, and the
// completion swaps the object for an instance. The interface stays live in between, so the completion
// must cope with what the hand did meanwhile (tools/scenario_consolidate_during_render.py):
//
//   • moving the WHOLE object (time, lane), renaming, recolouring it: fine — the instance takes the
//     object's place as it is at the end;
//   • editing its CONTENT (a child moved, a volume, a plugin, a trim of the window…): the wave would
//     hold the old content → the render is STOPPED at once (the model is watched on every write of
//     `items`, `scheduleBakeContentWatch`), the object left as the hand made it, the user told. What
//     the model cannot see (a knob turned in a plugin's own window) is caught by the same comparison
//     at the end of the render, with the engine's states (`RenderLaunchPrint`);
//   • deleting it, undoing it away: the render is stopped the same way, silently, and its wave removed;
//   • saving into the same folder: fine; a Save As into ANOTHER folder: refused for the length of the
//     render (`refusesSaveAsDuringRender`) — the wave being written belongs to the folder being left;
//   • replacing the document (New / Open / Recent): REFUSED for the length of the render
//     (`consolidateRenderRunning`, read by `exportPinsActiveDocument`);
//   • switching tab: fine, the render goes on and its result waits for the tab to be back
//     (@see DocumentWork); closing that tab is refused until then.

/// What a consolidation's object looked like when its render started: the CONTENT (as the sidecar
/// holds it, brought back to time 0 and lane 0, without name or colour) and the object's window
/// relative to that content. Equal at the end = nothing the wave depends on has moved.
struct RenderLaunchPrint: Equatable {
    var content: Data?
    var windowOffset: Double
    var duration: Double

    static func == (a: Self, b: Self) -> Bool {
        // A failed encoding never compares equal: on the safe side, the render is given up.
        guard let ca = a.content, let cb = b.content, ca == cb else { return false }
        return abs(a.windowOffset - b.windowOffset) < 1e-9 && abs(a.duration - b.duration) < 1e-9
    }
}

extension EditViewModel {

    /// A render of a consolidated object (creation, closing of an edit, re-bake cascade) is running.
    var consolidateRenderRunning: Bool { work.isRendering }

    /// Takes a render's own copy out of the engine, once: a tab switch may have done it already.
    func dropEngineCopy(_ id: UUID, of work: DocumentWork) {
        if let copy = work.engineCopies.removeValue(forKey: id) { removeFromEngine(copy) }
    }

    /// True while another version of this project, in another tab, renders the object of the same id: the engine
    /// names a render by the object, and could not tell them apart.
    func isBakingInAnotherTab(_ id: UUID) -> Bool {
        parkedWorkHook?().contains { $0.bakingIDs.contains(id) } ?? false
    }

    func refusesTwinBake(_ id: UUID) -> Bool {
        guard isBakingInAnotherTab(id) else { return false }
        bakeAlert(L("consolidate.refused.twin.title"), L("consolidate.refused.twin.info"))
        return true
    }

    func renderLaunchPrints(of ids: [UUID]) -> [UUID: RenderLaunchPrint] {
        var out: [UUID: RenderLaunchPrint] = [:]
        for id in ids { if let o = find(id: id) { out[id] = renderLaunchPrint(of: o) } }
        return out
    }

    /// `capturingPluginStates`: read the live plugin states from the engine (the end of a render),
    /// or take the model's as they stand (the watch, which runs on every write and reads no engine).
    func renderLaunchPrint(of object: SoundObject, capturingPluginStates: Bool = true) -> RenderLaunchPrint {
        let neutral = ConsolidateDefinition(id: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
                                            name: "", wave: "", rootIsContent: false)
        var root = SoundObject.contentRoot(
            fromSidecar: capturingPluginStates ? withCapturedPluginStates(object) : object, def: neutral)
        let zero = root.startTime
        root = Self.shiftingStarts(root, by: -zero)
        root.lane = 0
        root.stemID = nil
        root.label = nil
        root.colorIndex = nil
        root.colorHex = nil
        return RenderLaunchPrint(content: subtreeSignature(root),
                                 windowOffset: object.startTime - zero, duration: object.duration)
    }

    /// The subtree with every start moved by `dt` (children's starts are absolute; automation, markers
    /// and loop bounds are relative to their object and stay as they are).
    static func shiftingStarts(_ o: SoundObject, by dt: Double) -> SoundObject {
        var n = o
        n.startTime += dt
        n.ownTempo?.origin += dt
        n.countedIn?.origin += dt
        if case .group(let children, let e) = o.kind {
            n.kind = .group(children: children.map { shiftingStarts($0, by: dt) }, isExpanded: e)
        }
        return n
    }

    /// Save As during a consolidation render: allowed into the SAME folder (another version beside
    /// this one, sharing samples/), refused into another — the render writes into the folder being
    /// left, and the project would then point at a wave outside itself. Returns true when refused (the
    /// user is told).
    func refusesSaveAsDuringRender(to fileURL: URL) -> Bool {
        guard consolidateRenderRunning, let current = projectFolder else { return false }
        let target = fileURL.deletingLastPathComponent()
        if FolderIdentity.same(target, current) { return false }
        refuse(L("project.refused.saveAsRender.info"), title: L("project.refused.saveAsRender.title"))
        return true
    }

    // MARK: - Stopping a render whose content changed

    /// Records what a consolidation's object looks like, from the model alone, as its render starts.
    func watchBakeContent(_ id: UUID) {
        guard let o = find(id: id) else { return }
        bakeLaunchModelPrints[id] = renderLaunchPrint(of: o, capturingPluginStates: false)
    }

    /// Coalesces the writes of a gesture (a drag writes at screen rate): one look every 0.2 s at most.
    func scheduleBakeContentWatch() {
        guard !bakeWatchScheduled else { return }
        bakeWatchScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            self.bakeWatchScheduled = false
            self.checkBakeContent()
        }
    }

    /// Stops the render of every consolidation whose object went or whose content changed.
    func checkBakeContent() {
        for (id, print) in bakeLaunchModelPrints where cancelledBakes[id] == nil {
            guard bakingIDs.contains(id) else { bakeLaunchModelPrints[id] = nil; continue }
            let tell: Bool
            if let o = find(id: id) {
                guard print != renderLaunchPrint(of: o, capturingPluginStates: false) else { continue }
                tell = true
            } else {
                tell = false
            }
            cancelledBakes[id] = tell
            NSLog("[OBJECT] consolidation of \(id): " + (tell ? "content edited" : "object gone")
                  + " during the render — render stopped")
            engine?.cancelRender(forObject: (bakeRenderKeys[id] ?? id).uuidString)
            pictureBakes[id]?.flag.cancel()
        }
    }

    /// ⌘Z or Esc while the closing of the open object is being rendered: the closing is what is given up, and the object is
    /// still open. True when it stopped one; the render's own end does the rest (@see `endCancelledBake`).
    @discardableResult
    func stopClosingRender() -> Bool {
        guard let id = editingPlacementID, isBaking(id), cancelledBakes[id] == nil else { return false }
        cancelledBakes[id] = false
        engine?.cancelRender(forObject: (bakeRenderKeys[id] ?? id).uuidString)
        pictureBakes[id]?.flag.cancel()
        return true
    }

    /// The end of a stopped render (`finishConsolidate`, before anything else): the partial wave goes,
    /// the user is told when he edited the content. True when the render had been stopped.
    func endCancelledBake(_ id: UUID, wav: URL, name: String?) -> Bool {
        bakeLaunchModelPrints[id] = nil
        guard let tell = cancelledBakes.removeValue(forKey: id) else { return false }
        discardBake(wav)
        if tell {
            bakeAlert(L("consolidate.cancelled.changed.title"),
                      L("consolidate.cancelled.changed.info", name ?? ""))
        }
        return true
    }
}
