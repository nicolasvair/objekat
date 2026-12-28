import Foundation

extension EditViewModel {

    // MARK: - Undo / Redo

    func undo() {
        guard !directExportIsRunning else { return }      // the project is locked (M-EXP-04)
        settlePluginHands()                               // a knob turned an instant ago is the first thing taken back
        // The snapshot of the LIVE state serves twice: it goes onto the redo stack, and it serves
        // as the reference `applySnapshot` compares against (rebuild only what differs).
        var live = currentSnapshot()
        dropIdleUndoPoints(live)
        guard let snapshot = undoStack.popLast() else {
            Diag.log(.undo, "undo ignoré (pile vide)")
            return
        }
        Diag.log(.undo, "undo (pile \(undoStack.count + 1) → \(undoStack.count), redo \(redoStack.count + 1))")
        // What the cut after this point did to the mappings travels with the pair of states (@see EditSnapshot.mappingCuts):
        // the redo step will find it on the snapshot the live state leaves behind.
        live.mappingCuts = snapshot.mappingCuts
        if snapshot.loop != nil { live.loop = loopState }
        redoStack.append(live)
        applySnapshot(snapshot, live: live)
        if !snapshot.mappingCuts.isEmpty { applyMappingCutEffects(snapshot.mappingCuts, reverse: true) }
        isDirty = true      // the file saved since holds the state just left
    }

    func redo() {
        guard !directExportIsRunning else { return }
        settlePluginHands()
        var live = currentSnapshot()
        dropIdleUndoPoints(live)                          // a gesture that changed nothing did not cost the redo
        guard let snapshot = redoStack.popLast() else {
            Diag.log(.undo, "redo ignoré (pile vide)")
            return
        }
        Diag.log(.undo, "redo (pile \(undoStack.count) → \(undoStack.count + 1), redo \(redoStack.count))")
        live.mappingCuts = snapshot.mappingCuts
        if snapshot.loop != nil { live.loop = loopState }
        undoStack.append(live)
        applySnapshot(snapshot, live: live)
        if !snapshot.mappingCuts.isEmpty { applyMappingCutEffects(snapshot.mappingCuts, reverse: false) }
        isDirty = true
    }

    // A gesture that changed nothing leaves no step and does not empty the redo (M-EDI-26). Most gestures push their point
    // before knowing (a click on a value, a drag that comes back): the point keeps the redo it set aside, and it is dropped
    // as soon as the state is read again and found to be its own — by the next gesture, an undo or a redo.

    /// The last point goes, its gesture having changed nothing.
    func dropUndoPoint() {
        guard let point = undoStack.popLast() else { return }
        if redoStack.isEmpty { redoStack = point.heldRedo }
    }

    private var loopState: LoopState { LoopState(region: loopRegion, enabled: loopModeEnabled) }

    /// Before the gesture under way moves the loop: ⌘Z will give it back.
    func noteLoopInUndo() {
        guard let last = undoStack.indices.last, undoStack[last].loop == nil else { return }
        undoStack[last].loop = loopState
    }

    /// For a door that asks `canUndo` / `canRedo` before it acts.
    func settleIdleUndoPoints() { settlePluginHands(); if !undoStack.isEmpty { dropIdleUndoPoints(currentSnapshot()) } }

    /// `live`: the state as it is now. Not inside a run that counts the points it pushed, nor while a recording remembers the depth of the stack.
    private func dropIdleUndoPoints(_ live: EditSnapshot) {
        guard undoTransactionDepth == 0, !isRecording else { return }
        while let last = undoStack.last, last.isSameState(as: live) { dropUndoPoint() }
    }

    /// Gives the last undo point back as if the gesture it covered had never happened: the state goes back
    /// and NO redo point is left behind (undoing would make one, and a redo of a gesture the hand
    /// withdrew itself is a ghost). For a gesture that is replaced by another before the hand has let go —
    /// the first click of a double click.
    func takeBackLastUndoPoint() {
        guard let held = undoStack.last?.heldRedo else { return }
        undo()
        _ = redoStack.popLast()
        if redoStack.isEmpty { redoStack = held }
    }

    func edit(_ action: () -> Void, from function: StaticString = #function,
              file: StaticString = #fileID, line: UInt = #line) {
        let itemsBefore = items, dirtyBefore = isDirty
        pushUndo(function, file, line)
        groupInstrumentRefusal = nil
        controlLearn.swallowed = false
        action()
        // A mute button clicked in mapping mode designated a function and changed nothing: no undo point either.
        if controlLearn.swallowed, items == itemsBefore {
            controlLearn.swallowed = false
            dropUndoPoint()
            isDirty = dirtyBefore
            return
        }
        // A gesture the rule of an instrument group turned down changed nothing: it leaves no undo point behind.
        if groupInstrumentRefusal != nil, items == itemsBefore {
            dropUndoPoint()
            isDirty = dirtyBefore
        }
    }

    /// `function`/`file`/`line` are the CALLER's (defaults), only for the diagnostic journal: the
    /// 200-odd call sites stay untouched, and a line `EDIT moveObject EditViewModel+Move.swift:88`
    /// says which gesture pushed the point (@see Diag).
    func pushUndo(_ function: StaticString = #function, _ file: StaticString = #fileID,
                  _ line: UInt = #line) {
        Diag.log(.edit, "\(function) \(Diag.fileName(file)):\(line)")
        // A new gesture: the previous one's promises are void — except inside a `singleUndoStep`,
        // where the whole run IS one gesture and the sources an early step registered (an
        // automatic FX link waiting to adopt its original) must survive the next step's own push.
        if undoTransactionDepth == 0 { clearPendingFXSources() }
        // ...and a speed gesture whose end never arrived must not lay its origin back (@see beginSpeedGesture).
        endSpeedGesture()
        // A setting made in a plugin's window an instant ago is a step of its own, before this one (@see EditViewModel+PluginHand).
        settlePluginHands()
        // The model's Melodyne archives catch up with the engine's BEFORE the point is taken and
        // before the gesture reads any object from the model (@see EditViewModel+ARA).
        refreshARAModelArchives()
        pushUndoPoint(currentSnapshot())
        pluginHandsAreStale()
    }

    /// The point itself, whoever read it: the state before a gesture.
    func pushUndoPoint(_ taken: EditSnapshot) {
        undoPushCount &+= 1
        var point = taken
        dropIdleUndoPoints(point)
        if undoTransactionDepth == 0, let last = undoStack.indices.last { undoStack[last].heldRedo = [] }   // its gesture did change something
        point.heldRedo = redoStack
        undoStack.append(point)
        redoStack = []
        // The cap waits for the end of a `singleUndoStep`: trimming the bottom of the stack while
        // the run measures its depth from the top would put that depth off by one.
        if undoStack.count > 50, undoTransactionDepth == 0 {
            undoStack.removeFirst()
        }
        isDirty = true
    }

    /// Runs `body` as ONE undo step, whatever number of undoable primitives it chains (a cut, then
    /// a group, then a colour…): the point taken is the state BEFORE anything, and the points the
    /// primitives push in between are dropped on the way out — the same transaction the command
    /// API's `batch` makes (@see `CommandRegistry.runBatch`), for a caller that has no command
    /// bus. Returns what `body` returns.
    ///
    /// Three traps, each answered here:
    ///   • the primitives' own `pushUndo` would clear the pending FX-link sources between two
    ///     steps — it does not while a transaction runs (@see `pushUndo`);
    ///   • the stack's 50-entry cap would drop the bottom entry while the depth is measured from
    ///     the top, and the cut of the run's dropped entries would then miss — the cap is deferred
    ///     to the end (the first push, the run's own, has already enforced it);
    ///   • a primitive that finds it had nothing to do pops ITS push (`cut`: `undoStack.popLast()`
    ///     when no piece came out) — safe, since it pops the entry it pushed itself, never the
    ///     run's: the depth is measured AFTER the run's push.
    /// Nested runs are fine: only the outermost truncates.
    @discardableResult
    func singleUndoStep<T>(_ function: StaticString = #function, _ file: StaticString = #fileID,
                           _ line: UInt = #line, _ body: () -> T) -> T {
        pushUndo(function, file, line)
        let depthWithOwnEntry = undoStack.count
        undoTransactionDepth += 1
        let result = body()
        undoTransactionDepth -= 1
        if undoTransactionDepth == 0 {
            // Overwrites the intermediate points the primitives pushed: only the run's own, taken
            // before anything, must remain.
            truncateUndoStack(to: depthWithOwnEntry)
            redoStack = []
        }
        return result
    }

    /// The snapshot captures `stateXML` LIVE from the engine (items + stems): the
    /// settings made in a native plugin editor do not pass through the model, so
    /// without this capture a later action (moving a clip…) would freeze a stale
    /// stateXML and its undo would crush those settings — `applySnapshot` rebuilds the engine
    /// from the model. With the capture, undo gives back the real state at the moment of the push.
    ///
    /// This capture sweeps the WHOLE project on every undoable gesture (`pushUndo`), and an AU's
    /// `getPluginStateXML` costs a `getStateInformation` + an XML serialisation of the binary
    /// chunk + two string copies. Hence the log: it is the first suspect when an
    /// innocuous action drags in a project loaded with plugins.
    func currentSnapshot() -> EditSnapshot {
        let t0 = CFAbsoluteTimeGetCurrent()
        // Linked instances first agree with each other (a setting the host cannot see, made in
        // one member's editor, may not have reached the others yet): otherwise the snapshot would
        // freeze a group at odds with itself, and its undo would give that back.
        engine?.flushLinkedStateSync()
        pluginStateCaptureCount = 0
        engine?.resetStateCacheCounters()
        capturingForUndo = true
        defer { capturingForUndo = false }
        let snapshot = EditSnapshot(items: itemsWithCapturedPluginStates(),
                                    stems: stemsWithCapturedPluginStates(),
                                    consolidateDefinitions: consolidateDefinitions,
                                    tempo: tempo,
                                    timeSigNumerator: timeSigNumerator,
                                    timeSigDenominator: timeSigDenominator,
                                    markerLanes: markerLanes,
                                    comments: comments,
                                    fxLinks: fxLinks,
                                    inputChains: inputChainsWithCapturedPluginStates(),
                                    extensionData: extensionData,
                                    sessions: consolidateEditStack)
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        if ms >= 1 {
            NSLog("[PERF] snapshot: %d plugin state(s), %d re-read, in %.0f ms",
                  pluginStateCaptureCount, Int(engine?.stateCacheMisses ?? 0), ms)
        }
        return snapshot
    }

    /// Restores a complete state of the model and reconciles the engine with it.
    ///
    /// DIFFERENTIAL REBUILD — an undo used to undo a single gesture but paid for the engine
    /// rebuild of the WHOLE project: every object destroyed then recreated, hence every
    /// audio clip reopened and every AU/VST plugin re-instantiated from its `stateXML`. Hence the
    /// seconds of freeze on undoing a group creation, a MIDI clip resize or
    /// a note deletion, where the rest of the project had not moved at all.
    ///
    /// Now: any TOP-LEVEL sub-tree whose live state is identical (deep
    /// equality, `stateXML` included — captured on both sides by `currentSnapshot`) is left
    /// IN PLACE on the engine side. Only the objects that really differ (plus those that
    /// appear / disappear) are destroyed and recreated. The cost follows the size of the gesture,
    /// not that of the project.
    ///
    /// `live`: the live state ALREADY captured by the caller (undo/redo), so as not to re-read the
    /// state of every plugin twice. Absent ⇒ captured here.
    func applySnapshot(_ snapshot: EditSnapshot, live: EditSnapshot? = nil) {
        let t0 = CFAbsoluteTimeGetCurrent()
        // A file a clean-up sent to the Trash and this state reads again comes back first, before
        // anything below asks the engine to load it (@see EditViewModel+DiskCleanup).
        restoreTrashedFiles(forItems: snapshot.items, defs: snapshot.consolidateDefinitions)
        clearPendingFXSources()   // the snapshot brings back plain plugins under the same ids: never re-adopt them
        endSpeedGesture()
        let live = live ?? currentSnapshot()
        // Q1 (ARA): an undo never touches a live Melodyne retouch. The snapshot's objects wear the LIVE
        // archive of every source that still lives, so they compare equal to themselves (left in place)
        // or are recreated from the live archive (@see EditViewModel.adoptingLiveARA).
        var snapshot = snapshot
        snapshot.items = Self.adoptingLiveARA(snapshot.items, live: live.items)

        // Tempo / time signature first: the engine must have the right tempo BEFORE the clips
        // (MIDI ones in particular, whose notes are in beats) are recreated. A restoration ⇒
        // no remap: the snapshot's positions are already those of that tempo.
        isRestoringTransport = true
        if let t = snapshot.tempo { tempo = t }
        if let n = snapshot.timeSigNumerator { timeSigNumerator = n }
        if let d = snapshot.timeSigDenominator { timeSigDenominator = d }
        isRestoringTransport = false
        if let loop = snapshot.loop { loopRegion = loop.region; loopModeEnabled = loop.enabled }

        // A tempo change remaps the positions on the engine side without going through the model:
        // nothing is "untouched" there any more, so everything is pushed again.
        let tempoChanged = (snapshot.tempo ?? live.tempo) != live.tempo

        var liveTop: [UUID: SoundObject] = [:]
        for item in live.items { liveTop[item.id] = item }
        var intact: Set<UUID> = []     // identical: nothing to do on the engine side
        var patched: Set<UUID> = []    // kept: the differences get pushed in place
        if !tempoChanged {
            for item in snapshot.items {
                guard let old = liveTop[item.id] else { continue }
                if old == item { intact.insert(item.id) }
                else if Self.isPatchable(old, item) { patched.insert(item.id) }
            }
        }
        let kept = intact.union(patched)

        // The FX links' registry BEFORE anything is compiled: a block's output section and its
        // definition are read from it, so a rebuilt object must find the restored bin.
        if let snapLinks = snapshot.fxLinks { fxLinks = snapLinks }

        // What is open goes with the items, and nothing lays a mirror until both are there.
        let sessionsBefore = consolidateEditStack
        if !sessionsBefore.isEmpty || !snapshot.sessions.isEmpty { teardownLiveMirroring() }
        consolidateEditStack = snapshot.sessions

        for item in live.items where !kept.contains(item.id) { removeFromEngine(item) }
        items = snapshot.items

        // The BUSES first, the objects after: `syncAdd` assigns each object to its stem, and
        // the engine refuses an assignment towards a bus that does not exist yet. Without this, undoing
        // a stem deletion gave its objects back to the Main in silence.
        if let snapStems = snapshot.stems {
            let restoredIDs = Set(snapStems.map(\.id))
            // Buses absent from the snapshot (undoing an "add a stem"): undo them, otherwise orphan
            // FolderTracks pile up in the engine.
            for old in stems.dropFirst() where !restoredIDs.contains(old.id) {
                engine?.disbandStemBus(old.id.uuidString, memberIDs: [])
            }
            var liveStems: [UUID: Stem] = [:]
            for s in (live.stems ?? stems) { liveStems[s.id] = s }
            stems = snapStems
            for stem in stems.dropFirst() { engine?.createStemBus(stem.id.uuidString) }  // idempotent
            // INC 2: restores the bus FX chains then recompiles the stems (master included) whose
            // rack has changed — including to empty a rack whose plugins the undo removed.
            // A bus whose rack is identical keeps its own: recompiling would only rebuild
            // the graph for nothing.
            for stem in stems where liveStems[stem.id] != stem {
                // A bus whose chain differs ONLY by its plugins' states (a knob turned on the Main,
                // then undone): the chain is the same chain, so its live instances get the state
                // handed back (@see `adoptingPluginStates`) — a recompile would find every plugin
                // still in the engine's map and keep it AS IT IS, the undo giving nothing back.
                // Anything else that differs (order, bypass, links, gains…) recompiles as before.
                if let liveStem = liveStems[stem.id],
                   let adopted = Self.adoptingPluginStates(liveStem.plugins, stem.plugins) {
                    var probe = liveStem
                    probe.plugins = adopted
                    if probe == stem, Self.monoFolds(liveStem.plugins) == Self.monoFolds(stem.plugins),
                       ChannelPicks.places(in: liveStem.plugins) == ChannelPicks.places(in: stem.plugins) {
                        for change in Self.changedPluginStates(liveStem.plugins, stem.plugins) {
                            engine?.applyPluginStateXML(change.xml, forPlugin: change.id.uuidString,
                                                        forObjectID: stem.id.uuidString)
                        }
                        continue
                    }
                }
                compileRack(objectID: stem.id)
            }
            syncStemRouting()   // the buses detached from the Main: pushed back to the engine
            refreshAudibility() // bus mutes restored → recomposes the silence of every object
        }

        for item in items where !intact.contains(item.id) {
            if patched.contains(item.id) { pushPatch(item, live: liveTop[item.id]) } else { syncAdd(item) }
        }

        // The annotations: restored flat, with no engine reconciliation to do — a marker and a
        // comment have no engine object. Restored even when equal: comparing them would cost more
        // than assigning them.
        if let lanes = snapshot.markerLanes { markerLanes = lanes }
        if let cs = snapshot.comments { comments = cs }
        if let kept = snapshot.extensionData, kept != extensionData { extensionData = kept }
        pruneAnnotationSelection()
        pruneExtensionOverlays()
        // The automation points selected: dropped WHOLESALE rather than pruned. They are named by
        // STORAGE INDEX (@see AutomationPointRef), and a snapshot restores curves whose points
        // have been added, removed or reordered by the very edit being taken back — so an index
        // that survives does not name a point that no longer exists, it names SOMEBODY ELSE, which
        // is worse. Pruning would have to compare the curves point by point to know the
        // difference; letting go costs one rectangle.
        clearAutomationPointSelection()

        if let snapDefs = snapshot.consolidateDefinitions {
            consolidateDefinitions = snapDefs
        }

        // A REBUILT aux is a new clip on the engine side: the send of a KEPT sender still points at the old
        // one. `resyncAllSends` (the bridge sync) retargets it onto the new clip (`ensureBridgeSend`).
        resyncAllSends()   // every aux now exists → rewire the sends
        pushAllFXBlockOutputs()   // kept chains: the bins' outputs come back from the restored registry
        syncAllPluginTrims()      // a patched chain keeps its instances: only its trims move
        syncMidiZones()           // a zone's instrument / input may have moved with the undo
        syncGroupMonitors()
        if let snapChains = snapshot.inputChains { restoreInputChains(snapChains) }   // the inputs' chains (E9)
        refreshPassiveChains()    // a host may have come or gone with the undo: the FX below it follow (plan 2.5)
        resumeSessionsAfterHistoryStep(from: sessionsBefore)

        let rebuilt = items.count - kept.count
        pluginHandsAreStale()
        for id in builtInEditorWindows.keys { pluginStateRevision[id, default: 0] += 1 }     // an open window shows what came back
        NSLog("[UNDO] restored in %.0f ms — top-level: %d rebuilt, %d patched, %d untouched",
              (CFAbsoluteTimeGetCurrent() - t0) * 1000, rebuilt, patched.count, intact.count)
    }

    // MARK: - Updating IN PLACE (instead of destroying / recreating)

    /// True if everything separating `old` (what the engine is playing) from `new` (what has to be
    /// restored) can be pushed without destroying the object: position, duration, lane, source offset,
    /// fades, volume/pan/mute, MIDI notes, and the purely visual fields. As soon as anything else
    /// differs — file, speed, playback direction, plugins, instrument, chain gains, stem,
    /// sends, consolidated link, a group's composition — `false` is returned: the object will be
    /// rebuilt as before.
    ///
    /// The method is deliberately "by subtraction": only the recoverable fields are copied into a
    /// probe, and then STRICT equality with the target is required. A field added later
    /// to `SoundObject` will therefore make the comparison fail (⇒ a rebuild, the earlier
    /// behaviour) instead of silently slipping through.
    static func isPatchable(_ old: SoundObject, _ new: SoundObject) -> Bool {
        guard old.id == new.id else { return false }
        var probe = old
        // The plugins' STATE, on the other hand, is recoverable: `applyPluginStateXML` re-applies
        // it to the live instance. Only the state — the chain's composition, its order, its ids,
        // its racks and its links are compared as before, and any difference there rebuilds
        // (@see adoptingPluginStates, which refuses as soon as the shape moves).
        guard let plugins = adoptingPluginStates(old.plugins, new.plugins) else { return false }
        probe.plugins = plugins
        // A GROUP's instrument is not the group's structure: the container keeps its children while the instrument
        // comes, goes or changes, so it never forces a rebuild. `pushPatch` puts it right (state, or a new instance).
        if old.isGroup {
            probe.instruments = new.instruments
        } else {
            guard let instruments = adoptingPluginStates(old.instruments, new.instruments) else { return false }
            probe.instruments = instruments
        }
        // A send's POSITION (docs/plan_sends_rework.md, INC 2) is recoverable: its marker is a place
        // on the trunk (ignored by `adoptingPluginStates`, `pushPatch` recompiles the chain for it)
        // and its `tap` reaches the engine with the bridge sync that closes every restore. Only the
        // `tap` — a send born, removed, retargeted or re-levelled still rebuilds, as before.
        // The STATE of the plugins a send carries (INC 3) is recoverable like the chain's: the same
        // mini-chain (same ids, same order) wearing other states is handed back to the live instances
        // by `pushPatch`. A plugin added to, removed from or reordered on a send still rebuilds.
        if old.sends.count == new.sends.count {
            var sends = old.sends
            for i in sends.indices where sends[i].auxID == new.sends[i].auxID {
                sends[i].tap = new.sends[i].tap
                sends[i].followsMix = new.sends[i].followsMix
                if let adopted = adoptingPluginStates(sends[i].plugins, new.sends[i].plugins) {
                    sends[i].plugins = adopted
                }
            }
            probe.sends = sends
        }
        probe.startTime     = new.startTime
        probe.duration      = new.duration
        probe.lane          = new.lane
        probe.volume        = new.volume
        probe.pan           = new.pan
        probe.fadeIn        = new.fadeIn
        probe.fadeOut       = new.fadeOut
        probe.isMuted       = new.isMuted
        // The channel choice is a flag of the clip's chain: `pushPatch` puts it to the engine
        // (`updateChannelMode`), which adds or removes one small plugin without touching the file.
        probe.channelMode   = new.channelMode
        probe.label         = new.label
        probe.colorIndex    = new.colorIndex
        probe.colorHex      = new.colorHex
        probe.pianoRollOpen = new.pianoRollOpen
        // Pushed with the notes (`pushPatch` → `syncMidiNotes`).
        probe.midiExpressions = new.midiExpressions
        // `automationOpen` is purely visual (like `pianoRollOpen`): opening/closing a band
        // must not rebuild the object on the engine side. `automation` (the points) has become
        // so too: a curve is pushed to the engine WHOLESALE (`pushAutomation`), so an
        // undo of an automation gesture no longer has to destroy the object and re-instantiate its plugins.
        // `pushPatch` takes care of it.
        probe.automationOpen = new.automationOpen
        probe.automation     = new.automation
        // The TOUCH memory is of the same class as `automationOpen`, and its own comment says so:
        // a trace of a gesture, persisted, that the engine knows nothing about. It is recorded
        // WITHOUT an undo point on purpose (touching a fader is not an edit) — so it moves between
        // two undo points and, left out of here, it alone made an object unrecoverable. Every
        // parameter touched between two ⌘Z was rebuilding its object, for the memory of having
        // touched it.
        probe.automationTouchOrder = new.automationTouchOrder
        // A group's COMMENTS are of the same class: a note laid in its band that the engine knows
        // nothing about. Left out of here, every undo of a gesture on a comment — or of anything that
        // carries one (a move, a cut) — would rebuild the group in the engine, plugins included.
        probe.comments = new.comments
        // The recording input of a zone is a fact of the model that the engine knows nothing about
        // (the transport's record button reads it): undoing an assignment rebuilds nothing.
        probe.recordInput = new.recordInput
        probe.recordMidiInput = new.recordMidiInput
        probe.recordTakeMode = new.recordTakeMode   // same class: a setting of the zone the engine never reads
        // Image effects: the engine never reads them (the preview re-reads the index from `items`).
        probe.videoEffects = new.videoEffects
        // Facts of the model the engine never reads (audit 2026-11-16 #2): an object's markers, the
        // tempo a sound was recorded at, the size a missing file had, the empty rows a recording zone
        // keeps. Left out of here, each of them rebuilt the whole top-level object, plugins reloaded.
        probe.markers          = new.markers
        probe.baseBPM          = new.baseBPM
        probe.fileSize         = new.fileSize
        probe.recordGhostLanes = new.recordGhostLanes
        // And facts the engine reads but that `pushPatch` already puts right, through the very doors
        // the gestures use: the fades' SHAPE (`updateFadeCurves`), the loop (`syncPosition` for a clip,
        // `syncMidiLoop` for a MIDI clip, `syncGroupWindow` for a group) and the infinite (the gate
        // `syncGroupWindow` / `syncAuxWindow` opens or closes).
        probe.fadeInCurve    = new.fadeInCurve
        probe.fadeOutCurve   = new.fadeOutCurve
        probe.loopEnabled    = new.loopEnabled
        probe.loopRangeStart = new.loopRangeStart
        probe.loopRangeEnd   = new.loopRangeEnd
        probe.isInfinite     = new.isInfinite

        switch (old.kind, new.kind) {
        case let (.clip(f0, _, fd0, sr0, rev0), .clip(f1, _, fd1, sr1, rev1)):
            // Only `sourceOffset` is recoverable (updatePosition carries it); changing the file,
            // the varispeed or the direction forces the clip to be remade.
            guard f0 == f1, fd0 == fd1, sr0 == sr1, rev0 == rev1 else { return false }
            probe.kind = new.kind
        case (.midiClip, .midiClip):
            // Notes: rewritten wholesale (setMidiNotes). `lengthBeats` is a MODEL fact —
            // the engine takes the MIDI clip's length from the container's duration.
            probe.kind = new.kind
        case (.aux, .aux):
            break
        case let (.group(c0, _), .group(c1, _)):
            guard c0.count == c1.count else { return false }
            for (a, b) in zip(c0, c1) where !isPatchable(a, b) { return false }
            probe.kind = new.kind
        default:
            return false
        }
        return probe == new
    }

    /// `old`'s chain wearing `new`'s STATES — nil as soon as the two chains are not the same
    /// chain: a different number of plugins, an id that has moved, a rack facing a plain plugin,
    /// a rack with another number of branches. Everything else about a plugin (its name, its
    /// format, its bypass, its links, its colour) is left as `old` has it, so the strict equality
    /// `isPatchable` closes on still has to hold for all of it.
    ///
    /// Why the state deserves this, when it used to force a rebuild: a plugin's state is an
    /// opaque chunk on the model's side, so the model cannot say "put that parameter back" — but
    /// it does not have to, the engine can be handed the whole chunk for the LIVE instance
    /// (@see OBJEngineCore.applyPluginStateXML:forPlugin:). Destroying the object to get a plugin
    /// back to a former state was reloading an AU — 757 ms for a UADx Anthem Synth — to end up
    /// doing, at the end of the load, exactly the call we now make on its own.
    static func adoptingPluginStates(_ old: [ObjectPlugin],
                                     _ new: [ObjectPlugin]) -> [ObjectPlugin]? {
        // A send marker is the PLACE of a send on the trunk (INC 2) and a channel pick the choice written on
        // a cable (format 31): neither is a plugin, neither holds a state, and two chains that differ only by
        // their markers or their picks are the same chain. The answer keeps the plugins of `old` wearing
        // `new`'s states, and takes `new`'s markers and picks where `new` has them (the caller compiles
        // again when their places moved, @see ChannelPicks.places and sendMarkerPlaces).
        let realOld = old.filter { !$0.isChainMarker }
        let realNew = new.filter { !$0.isChainMarker }
        guard let adopted = adoptingRealPluginStates(realOld, realNew) else { return nil }
        var next = adopted.makeIterator()
        return new.map { $0.isChainMarker ? $0 : next.next()! }
    }

    private static func adoptingRealPluginStates(_ old: [ObjectPlugin],
                                                 _ new: [ObjectPlugin]) -> [ObjectPlugin]? {
        guard old.count == new.count else { return nil }
        var out = old
        for i in old.indices {
            guard old[i].id == new[i].id else { return nil }
            // An FX link's block: the same block (same bin), with the same instances underneath.
            // A block facing anything else, or another bin, is another chain.
            if old[i].fxBlock != nil || new[i].fxBlock != nil {
                guard old[i].rack == nil, new[i].rack == nil,
                      let a = old[i].fxBlock, let b = new[i].fxBlock, a.linkID == b.linkID,
                      let inner = adoptingPluginStates(a.plugins, b.plugins) else { return nil }
                out[i].fxBlock?.plugins = inner
                continue
            }
            switch (old[i].rack, new[i].rack) {
            case (nil, nil):
                out[i].stateXML = new[i].stateXML
                // A sidechain key is a route, not a plugin: the engine's tap/wires are laid by the
                // bridge sync that follows every restore (EditViewModel+Bridge), so a key change
                // must not rebuild the object — and reload its AU.
                out[i].sidechain = new[i].sidechain
                // The stereo → mono fold is two service plugins the compile lays around the plugin:
                // no reload, so a change of it is patched too (`pushPatch` / the stem path compile
                // again when `monoFolds` differ).
                out[i].monoFold = new[i].monoFold
                // The trims are two gains the probe reads at every block (@see EditViewModel+Trims):
                // undoing one is a number pushed, never a rebuild.
                out[i].inputTrimDb = new[i].inputTrimDb
                out[i].outputTrimDb = new[i].outputTrimDb
                out[i].compensationDb = new[i].compensationDb
            case let (oldRack?, newRack?):
                guard oldRack.voices.count == newRack.voices.count else { return nil }
                var voices: [[ObjectPlugin]] = []
                for (a, b) in zip(oldRack.voices, newRack.voices) {
                    guard let voice = adoptingPluginStates(a, b) else { return nil }
                    voices.append(voice)
                }
                out[i].rack?.voices = voices
            default:
                return nil   // a rack facing a plugin: another chain
            }
        }
        return out
    }

    /// The leaves whose state has really moved between the live chain and the one to restore, with
    /// the state to re-apply. Empty for every gesture that does not touch a plugin — which is most
    /// of them, and the reason this is computed rather than pushing every state on every patch:
    /// re-applying a state to an AU for nothing is a `setStateInformation` for nothing, and on
    /// some plugins that is audible.
    static func changedPluginStates(_ old: SoundObject, _ new: SoundObject) -> [(id: UUID, xml: String)] {
        var out = changedPluginStates(old.plugins, new.plugins) + changedPluginStates(old.instruments, new.instruments)
        // The third root (INC 3): each send's plugins, paired by aux.
        for send in new.sends where !send.plugins.isEmpty {
            if let before = old.sends.first(where: { $0.auxID == send.auxID }) {
                out += changedPluginStates(before.plugins, send.plugins)
            }
        }
        return out
    }

    /// The same for two chains (an object's, or a bus's: @see `applySnapshot`).
    static func changedPluginStates(_ old: [ObjectPlugin], _ new: [ObjectPlugin]) -> [(id: UUID, xml: String)] {
        var out: [(id: UUID, xml: String)] = []
        func walk(_ a: [ObjectPlugin], _ b: [ObjectPlugin]) {
            // The markers and the picks are not plugins: pair the real entries only (two chains differing by
            // their markers are patchable, and a position pairing would read a marker against a plugin).
            for (x, y) in zip(a.filter { !$0.isChainMarker }, b.filter { !$0.isChainMarker }) {
                if x.isContainer, y.isContainer {
                    for (va, vb) in zip(x.childSeries, y.childSeries) { walk(va, vb) }
                } else if x.stateXML != y.stateXML, let xml = y.stateXML, !xml.isEmpty {
                    out.append((id: y.id, xml: xml))
                }
            }
        }
        walk(old, new)
        return out
    }

    /// Every leaf's CHOSEN stereo → mono fold in a chain (FX blocks and racks walked), as the engine reads it.
    /// A leaf with no choice (`monoFold == nil`, a file written before it existed) plays `MonoFold.whenUnset`
    /// (the sum); it would be ABSENT were that switch put back to the legacy graph (the engine then lays
    /// nothing for it, where an explicit `left` lays the half that cuts the right channel).
    static func monoFolds(_ plugins: [ObjectPlugin]) -> [UUID: MonoFold] {
        var out: [UUID: MonoFold] = [:]
        func walk(_ series: [ObjectPlugin]) {
            for p in series {
                if p.isContainer { p.childSeries.forEach(walk) } else if let f = MonoFold.played(p.monoFold) { out[p.id] = f }
            }
        }
        walk(plugins)
        return out
    }

    /// The folds of an object's trunk and of its sends' plugins (the roots a compile lays).
    static func monoFolds(of object: SoundObject) -> [UUID: MonoFold] {
        var out = monoFolds(object.plugins)
        for send in object.sends { out.merge(monoFolds(send.plugins)) { a, _ in a } }
        return out
    }

    /// Pushes to the engine the differences of an object declared recoverable by `isPatchable`.
    /// Volume / pan / mute are not there: `refreshAudibility()` already recomposes them for the
    /// WHOLE project higher up in `applySnapshot`.
    ///
    /// The automation CURVES, on the other hand, are: they follow the geometry (relative time → edit time) and
    /// the undone gesture may be the editing of the curve itself. `syncPosition` already pushes
    /// some for the cases that go through it; the final call covers the others (a group, whose
    /// children are walked by hand) and costs nothing when it duplicates one.
    ///
    /// `live` is what the engine is playing — the same object as `isPatchable` was given as `old`.
    /// It is only there to say WHICH plugin states have moved; absent, none is re-applied.
    func pushPatch(_ object: SoundObject, live: SoundObject? = nil) {
        defer { pushAutomationTree(object) }
        if let live {
            for change in Self.changedPluginStates(live, object) {
                engine?.applyPluginStateXML(change.xml, forPlugin: change.id.uuidString,
                                            forObjectID: object.id.uuidString)
            }
        }
        // A group's instrument that came, went or was replaced: one instance put right on the container, the
        // children untouched (its STATE alone travels through `changedPluginStates` above).
        if let live, object.isGroup, live.instruments.map(\.id) != object.instruments.map(\.id) {
            if object.instruments.isEmpty { engine?.removeInstrument(forObjectID: object.id.uuidString) }
            else { syncInstruments(object) }
        }
        // A stereo → mono fold that moved is compiled again the same way (the compile lays or removes
        // its halves, every plugin instance kept; it also covers moved markers).
        // The send markers moved (a position undone or redone): the chain's order tells the engine
        // where to lay each send, so the chain is compiled again — the plugins are KEPT (the compile
        // finds every one in the engine's map), only the list order changes. The `tap` positions and
        // the send plugins themselves come with the bridge sync that closes `applySnapshot`.
        // The choices of cable (a pick is a chain entry the engine lays or erases, never reloaded) that
        // moved, were born or went (@see ChannelPicks.places) are compiled again the same way.
        if let live, Self.monoFolds(of: live) != Self.monoFolds(of: object)
            || ChannelPicks.places(in: live.plugins) != ChannelPicks.places(in: object.plugins) {
            compileRack(objectID: object.id)
        } else if let live, ObjectPlugin.sendMarkerPlaces(in: live.plugins) != ObjectPlugin.sendMarkerPlaces(in: object.plugins) {
            recompileForSendMarker(object.id)
        }
        // The channel choice of a stereo clip (no-op for every other kind: the engine looks the
        // clip up and finds none). Pushed only when it moved — a plugin is added or removed for it.
        if case .clip = object.kind, live == nil || live?.channelMode != object.channelMode {
            engine?.updateChannelMode(object.channelMode.engineCode, forID: object.id.uuidString)
        }
        // The fades' SHAPE (@see isPatchable): the plugin carrying it is not reborn on a patch, and no
        // site that lays a fade LENGTH says anything of the shape. This object only — `pushPatch`
        // walks a group's children itself.
        engine?.updateFadeCurves(in: object.fadeInCurve.shape.engineCode,
                                 amountIn: Float(object.fadeInCurve.amount),
                                 out: object.fadeOutCurve.shape.engineCode,
                                 amountOut: Float(object.fadeOutCurve.amount),
                                 forID: object.id.uuidString)
        switch object.kind {
        case .clip, .midiClip:
            syncPosition(object)   // position + duration + source offset + lane (+ the loop)
            // Window/fades: AFTER the position, the engine sets them on the clip's span.
            engine?.updateFade(in: object.fadeIn, fadeOut: object.fadeOut,
                               forID: object.id.uuidString)
            if case .midiClip = object.kind {
                // Notes, then the loop: the order of the loop gestures (@see applyLoopEnabled) —
                // the pattern's frame depends on the bounds.
                syncMidiNotes(object)
                syncMidiLoop(object)
            }
        case .aux:
            syncPosition(object)   // = the aux's window + fades, then the lane
        case .group(let children, _):
            // Not `syncPosition`: it would reposition the descendants without touching their
            // fades or their notes. We walk down ourselves, then close on the group.
            // The live children are paired POSITIONALLY: `isPatchable` has already required the
            // two groups to have the same composition, in the same order.
            let liveChildren: [SoundObject] = {
                if case .group(let c, _) = live?.kind { return c }
                return []
            }()
            for (i, child) in children.enumerated() {
                pushPatch(child, live: liveChildren.indices.contains(i) ? liveChildren[i] : nil)
            }
            engine?.setLane(object.lane, forID: object.id.uuidString)
            syncGroupWindow(object)
        }
    }
}
