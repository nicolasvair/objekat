import Foundation
import Perception

// The engine knows no gesture: it receives the document and finds what changed by itself
// (docs/branchement_moteur_rust.md). Here the main thread only PHOTOGRAPHS the document (value types: a copy on
// write); writing it, reading it back and turning it into a graph happen on `RustDocumentFeed.queue`.
// No gesture calls this: the model is OBSERVED, whole, so a gesture written tomorrow is heard too.

/// The one document waiting to be read: a newer photograph replaces it, a drag never queues up.
private final class RustDocumentFeed: @unchecked Sendable {
    static let shared = RustDocumentFeed()
    private let queue = DispatchQueue(label: "objekat.rust.document", qos: .userInitiated)
    private let lock = NSLock()
    private var waiting: (doc: ProjectDocument, folder: String)?
    private var reading = 0                                     // handed over, not adopted by the player yet

    var isBusy: Bool { lock.lock(); defer { lock.unlock() }; return waiting != nil || reading > 0 }

    func post(_ doc: ProjectDocument, folder: String, to rust: OBJEngineCore) {
        lock.lock(); let busy = waiting != nil; waiting = (doc, folder); lock.unlock()
        if busy { return }
        queue.async { [self] in
            lock.lock(); let next = waiting; waiting = nil; reading += 1; lock.unlock()
            // The engine adopts it on the main thread: this comes right behind.
            defer { DispatchQueue.main.async { [self] in lock.lock(); reading -= 1; lock.unlock() } }
            guard let next else { return }
            do { rust.openDocument(try JSONEncoder().encode(next.doc), folder: next.folder) }
            catch { NSLog("[RUST] document non écrit : \(error)") }
        }
    }
}

extension EditViewModel {

    /// A document on its way to the Rust engine: what it plays is still the previous one (`wait_idle`).
    var rustDocumentInFlight: Bool { RustDocumentFeed.shared.isBusy || engine?.isDocumentAsked == true }

    /// The document as it is HEARD: a solo is a listening state, never written in the model, and the Rust engine knows
    /// the document only. The rule stays the one of `AudibilitySnapshot`; here it is laid on a copy.
    /// `inFile`: an export, which ignores the solo (S-EXP-04).
    private func underListening(_ asked: ProjectDocument, inFile: Bool = false) -> ProjectDocument {
        var doc = withoutLetGoFiles(withoutRefusedRoutes(asked))
        doc.items = steady(doc.items)         // the engine counts the notes at one tempo: each at its instant on the map
        doc.tempoMap = nil
        doc.heardTempo = heardTempo(projectFrame)
        doc.tuning = tuningForEngine(doc.items)
        var inFile = inFile
        #if DEBUG
        if exportsKeepSolo { inFile = false }
        #endif
        guard audibility.soloActive, !inFile else { return doc }        // the plain mutes: the engine reads them itself
        func walk(_ list: [SoundObject], ancestors: [SoundObject]) -> [SoundObject] {
            list.map { o in
                var r = o
                r.isMuted = GroupInstrumentRule.isEmptyClip(o) ? midiSilence(of: o, ancestors: ancestors) : audibility.isSilenced(o)
                for i in r.sends.indices where r.sends[i].enabled && sendIsGated(sender: o.id, aux: r.sends[i].auxID) { r.sends[i].enabled = false }
                if soloOpensWindow(of: o) {                     // an infinite bus: no edge, and its curves count from the project's zero
                    r.automation = o.automation.shiftedInTime(by: o.automationOrigin)
                    r.isInfinite = true; r.fadeIn = 0; r.fadeOut = 0
                }
                if case .group(let children, let open) = o.kind { r.kind = .group(children: walk(children, ancestors: [o] + ancestors), isExpanded: open) }
                return r
            }
        }
        var heard = doc
        heard.items = walk(doc.items, ancestors: [])
        heard.stems = doc.stems?.map { var s = $0; if s.id != mainStemID { s.muted = false }; return s }   // laid on each object above
        heard.listening = RustListening(wetOnly: Array(audibility.wetOnlySenders), shutKeys: Array(shutKeySources))
        return heard
    }

    /// nil where the project's one tempo and its one signature say it all: the document's own keys do.
    private func heardTempo(_ f: TempoFrame) -> RustTempo? {
        f == projectFrame && tempoMap.isSimple ? nil : RustTempo(map: f.map, origin: f.origin)
    }

    /// An object whose volume leaves has no engine clip any more, but the model keeps its path: here it loses it, so that
    /// the file closes (an open one holds the disk back). A file found missing loses it too: the engine may still have it
    /// open from the project before, and would go on playing it (S-EDI-04).
    private func withoutLetGoFiles(_ doc: ProjectDocument) -> ProjectDocument {
        let gone = objectsWithoutTheirFile
        guard !gone.isEmpty || !missingPaths.isEmpty else { return doc }
        func walk(_ list: [SoundObject]) -> [SoundObject] {
            list.map { o in
                var r = o
                switch o.kind {
                case .clip(let path, let offset, let length, let speed, let reversed) where gone.contains(o.id) || missingPaths[path] != nil:
                    r.kind = .clip(filePath: "", sourceOffset: offset, fileDuration: length, speedRatio: speed, isReversed: reversed)
                case .group(let children, let open): r.kind = .group(children: walk(children), isExpanded: open)
                default: break
                }
                return r
            }
        }
        var left = doc
        left.items = walk(doc.items)
        return left
    }

    /// A send or a key the rules refuse stays in the model, silent, and says why (@see BridgeScope). The engine
    /// only refuses a loop: the verdict is laid on the copy it is given.
    private func withoutRefusedRoutes(_ doc: ProjectDocument) -> ProjectDocument {
        let topology = bridgeTopology()
        guard !topology.routes.isEmpty else { return doc }
        var keys: Set<UUID> = [], sends: Set<SendKey> = []
        for i in BridgeScope.plan(nodes: topology.nodes, routes: topology.routes).refused.keys where topology.routeOwners.indices.contains(i) {
            switch topology.routeOwners[i] {
            case .plugin(_, let plugin): keys.insert(plugin)
            case .send(let sender, let aux): sends.insert(SendKey(sender: sender, aux: aux))
            }
        }
        guard !keys.isEmpty || !sends.isEmpty else { return doc }
        func unkeyed(_ list: [ObjectPlugin]) -> [ObjectPlugin] {
            keys.isEmpty ? list : list.map { p in
                var r = p
                if keys.contains(p.id) { r.sidechain = nil }
                if var rack = p.rack { rack.voices = rack.voices.map(unkeyed); r.rack = rack }
                if var block = p.fxBlock { block.plugins = unkeyed(block.plugins); r.fxBlock = block }
                return r
            }
        }
        func walk(_ list: [SoundObject]) -> [SoundObject] {
            list.map { o in
                var r = o
                r.plugins = unkeyed(o.plugins); r.instruments = unkeyed(o.instruments)
                for i in r.sends.indices {
                    r.sends[i].plugins = unkeyed(o.sends[i].plugins)
                    if sends.contains(SendKey(sender: o.id, aux: o.sends[i].auxID)) { r.sends[i].enabled = false }
                }
                if case .group(let children, let open) = o.kind { r.kind = .group(children: walk(children), isExpanded: open) }
                return r
            }
        }
        var played = doc
        played.items = walk(doc.items)
        played.stems = doc.stems?.map { var s = $0; s.plugins = unkeyed(s.plugins); return s }
        return played
    }

    /// What a render reads: the document as it stands, or one object of it on its own, written only when asked
    /// (@see OBJEngineCore.onPhotograph).
    private func photographForRustRender(_ objectID: String?, neutral: Bool,
                                         _ folder: AutoreleasingUnsafeMutablePointer<NSString?>) -> (() -> Data?)? {
        photographingForRust = true
        defer { photographingForRust = false }
        var doc = projectDocument(items: items, consolidateDefinitions: Array(consolidateDefinitions.values))
        if let objectID {
            guard let id = UUID(uuidString: objectID), let (root, tempo) = rustRenderRoot(id, neutral: neutral) else { return nil }
            doc.items = [root]
            doc.tempoMap = nil
            doc.heardTempo = tempo
            doc = withoutRefusedRoutes(doc)
            doc.tuning = tuningForEngine(doc.items)
            // Nothing of the bus it goes through: the Main alone, bare.
            doc.stems = [Stem(id: mainStemID, name: "Main", colorIndex: 0, format: .stereo)]
        } else {
            doc = underListening(doc, inFile: true)
        }
        folder.pointee = (projectURL?.deletingLastPathComponent().path ?? NSTemporaryDirectory()) as NSString
        return { try? JSONEncoder().encode(doc) }
    }

    /// What the next render of `id` reads in place of the model's object: `o`, counted in `f`.
    func layRenderContent(_ o: SoundObject, id: UUID, in f: TempoFrame) { rustRenderContent[id] = (steady(o, in: f), f) }

    /// The object as a render of it alone reads it: on the Main, with none of what surrounds it. `neutral` = a bake,
    /// whose fader, window and fades stay live on the instance: they are left out, and the tail of its chain is let ring.
    /// With the map of the place it was counted at (S-TMP-06).
    private func rustRenderRoot(_ id: UUID, neutral: Bool) -> (SoundObject, RustTempo?)? {
        let given = rustRenderContent.removeValue(forKey: id)
        let place = given?.frame ?? tempoFrame(of: id)
        guard var root = given?.object ?? find(id: id).map({ steady($0, in: place) }) else { return nil }   // `given` already is
        var tempo = heardTempo(place)
        // The object alone is as audible as it is in the mix (the caller lays a solo on it otherwise). A bake and a
        // content are the model's, whatever is being listened to.
        if given == nil, !neutral, audibility.isSilenced(root) { root.isMuted = true }
        let host = ancestorChain(of: id).first { $0.isGroup && !$0.instruments.isEmpty }
        root.stemID = nil
        if neutral {
            // The very rule of a consolidated object's content, so the wave is the one this root renders.
            let sends = root.sends
            root = SoundObject.contentRoot(fromSidecar: root, def: ConsolidateDefinition(id: UUID(), name: "", wave: "", rootIsContent: false))
            root.sends = sends                       // the ones towards an aux of its own content are heard in it
            let ring = 3600.0                        // the render itself stops when the chain falls silent
            if root.loopEnabled {
                // A loop would go on past the end: its chain rings from outside it.
                var chain = root
                chain.id = UUID(); chain.instruments = []; chain.sends = []; chain.loopEnabled = false
                chain.duration += ring; chain.channelMode = .lr
                if root.ownTempo != nil, let r = root.loopMarkerLocalRange {        // its plugins' beats go on coming back
                    let s = root.startTime
                    tempo = tempo ?? RustTempo(map: place.map, origin: place.origin)
                    tempo?.turns = [chain.id.uuidString: [s, s + r.start, s + r.end]]
                }
                // The instruments and their branches are inside the loop, the common effects outside.
                chain.plugins.removeAll(where: \.isInstrumentBlock)
                root = Self.keepingInstrumentsOnly(root, automation: root.automation)
                chain.kind = .group(children: [root], isExpanded: false)
                root = chain
            } else {
                root.duration += ring
            }
        }
        // A MIDI object with no instrument of its own is played by the group above that has one: of that group, only this.
        if let host {
            var frame = host
            frame = Self.keepingInstrumentsOnly(host, automation: host.automation)
            frame.stemID = nil; frame.sends = []; frame.volume = 0; frame.pan = 0; frame.isMuted = false
            frame.fadeIn = 0; frame.fadeOut = 0; frame.loopEnabled = false; frame.channelMode = .lr
            frame.automation = frame.automation.shiftedInTime(by: host.automationOrigin)      // an infinite bus counts from the project's zero
            frame.isInfinite = true
            let inside = self.frame(inside: host, above: tempoFrame(of: host.id))
            if inside != place {                                 // a group between the two has its own, or the copy plays elsewhere
                var own = frame
                own.id = UUID(); own.instruments = []; own.plugins = []; own.automation = []; own.ownTempo = place
                own.kind = .group(children: [root], isExpanded: false)
                root = own
            }
            frame.ownTempo = inside == place ? nil : inside      // else the document's
            frame.kind = .group(children: [root], isExpanded: false)
            root = frame
        }
        return (root, tempo)
    }

    /// `o` with its instruments, their branches and their curves, and none of its common effects.
    private static func keepingInstrumentsOnly(_ o: SoundObject, automation: [AutomationLane]) -> SoundObject {
        var r = o
        r.automation = automation.filter { lane in
            if case .plugin(let key, _) = lane.param { return o.isOfInstruments(key) }
            return false
        }
        r.plugins = o.instrumentBlock.map { [$0] } ?? []
        return r
    }

    /// Hands the current document over, and listens for its next change.
    func sendDocumentToRustEngine() {
        guard let rust = engine else { return }
        rustWatch &+= 1                       // the previous watch is over: one at a time
        let mine = rustWatch
        rust.onNeedsDocument = { [weak self] in MainActor.assumeIsolated { guard let self, !self.isLoadingProject else { return }; self.sendDocumentToRustEngine() } }
        rust.isDocumentInFlight = { RustDocumentFeed.shared.isBusy }
        rust.onPhotograph = { [weak self] id, neutral, folder in
            MainActor.assumeIsolated { self?.photographForRustRender(id, neutral: neutral, folder) }
        }
        // Read BEFORE the watch is laid. The plugins' states stay where they are: the engine's instances hold them.
        photographingForRust = true; photographingForRustPlayback = true
        defer { photographingForRust = false; photographingForRustPlayback = false }
        var doc = underListening(projectDocument(items: items, consolidateDefinitions: Array(consolidateDefinitions.values)))
        doc.extensions = nil                  // nothing of it is heard
        // A pair of outputs is opened when the project goes to it: before the document, so that it plays there at once.
        rust.setOutputPairsNeeded(1 + (stems.map { if case .pair(let k) = output(of: $0) { return k } else { return 0 } }.max() ?? 0))
        // The paths are absolute in memory: the folder only serves a project that kept relative ones.
        RustDocumentFeed.shared.post(doc, folder: projectURL?.deletingLastPathComponent().path ?? NSTemporaryDirectory(), to: rust)
        withPerceptionTracking {
            _ = (items, stems, tempoMap)
            _ = (consolidateDefinitions, fxLinks, recordInputs, inputChains)
            _ = audibility
        } onChange: { [weak self] in
            // Called BEFORE the write, and once: the photograph waits for the end of the gesture's own turn.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.rustWatch == mine, !self.isLoadingProject else { return }   // a load hands its document over at its end
                    self.sendDocumentToRustEngine()
                }
            }
        }
    }
}
