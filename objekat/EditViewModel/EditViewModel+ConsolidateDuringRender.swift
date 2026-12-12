import Foundation

// WHAT THE HAND MAY DO WHILE A CONSOLIDATION RENDERS.
//
// A consolidation is asynchronous: the engine renders a CLONE of the Edit taken at the launch, and the
// completion swaps the object for an instance. The interface stays live in between, so the completion
// must cope with what the hand did meanwhile (tools/scenario_consolidate_during_render.py):
//
//   • moving the WHOLE object (time, lane), renaming, recolouring it: fine — the instance takes the
//     object's place as it is at the end;
//   • editing its CONTENT (a child moved, a volume, a plugin, a trim of the window…): the wave holds
//     the content as it was → the consolidation is CANCELLED at the end, the object left as the hand
//     made it, and the user told (`RenderLaunchPrint`);
//   • deleting it, undoing it away: the completion finds nothing and removes the wave;
//   • saving: fine; a Save As moves the project → the wave is moved into the new folder (`relocatedRender`);
//   • replacing the document (New / Open / Recent) or switching tab: REFUSED for the length of the
//     render (`consolidateRenderRunning`, read by `exportPinsActiveDocument` and `tabSwitchBlocker`).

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
    var consolidateRenderRunning: Bool {
        !bakingIDs.isEmpty || !recomputingConsolidateIDs.isEmpty || isCascadingRebake
    }

    func renderLaunchPrints(of ids: [UUID]) -> [UUID: RenderLaunchPrint] {
        var out: [UUID: RenderLaunchPrint] = [:]
        for id in ids { if let o = find(id: id) { out[id] = renderLaunchPrint(of: o) } }
        return out
    }

    func renderLaunchPrint(of object: SoundObject) -> RenderLaunchPrint {
        let neutral = ConsolidateDefinition(id: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
                                            name: "", wave: "", rootIsContent: false)
        var root = SoundObject.contentRoot(fromSidecar: withCapturedPluginStates(object), def: neutral)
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
        if case .group(let children, let e) = o.kind {
            n.kind = .group(children: children.map { shiftingStarts($0, by: dt) }, isExpanded: e)
        }
        return n
    }

    /// Where a finished render's wave must live: in the consolidate folder the project reads NOW. A
    /// Save As during the render changed it — the wave is moved there (with a fresh name if one is
    /// taken). On any failure the wave stays where it is, which the instance still reads (absolute path).
    func relocatedRender(_ wav: URL, from folder: URL) -> (URL, URL) {
        guard let current = consolidateFolder,
              current.standardizedFileURL.path != folder.standardizedFileURL.path else { return (wav, folder) }
        do {
            try ensureConsolidateFolder()
            let base = wav.deletingPathExtension().lastPathComponent
            var dest = consolidateRenderURL(base: base, in: current)
            var n = 2
            while FileManager.default.fileExists(atPath: dest.path) {
                dest = consolidateRenderURL(base: "\(base)_\(n)", in: current); n += 1
            }
            try FileManager.default.moveItem(at: wav, to: dest)
            NSLog("[OBJECT] project moved during the render — wave moved to \(dest.path)")
            return (dest, current)
        } catch {
            NSLog("[OBJECT] project moved during the render — wave left in \(folder.path): \(error.localizedDescription)")
            return (wav, folder)
        }
    }
}
