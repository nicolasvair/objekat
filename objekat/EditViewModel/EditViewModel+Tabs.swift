import Foundation

/// Multi-project tabs (INC 1) — ONE engine, ONE view-model, several project documents taking
/// turns being "the one in front". See `project_multi_project_tabs_plan` (memory): the design
/// deliberately rules out a per-tab engine (`OBJEngineCore`'s callbacks are
/// `__unsafe_unretained`, so a second instance — or destroying/recreating the one there is — is
/// off the table). A tab switch is therefore PARK the current document (capture everything that
/// is not already inside `ProjectDocument`, tear the engine's state down) then RESTORE the target
/// one through the very same `applyProjectDocumentAsync` a project opening uses, only
/// non-cancellable (@see `ProjectLoadState.cancellable`).
///
/// What a document has under way (a consolidation's render, a video import, a consolidated object open for
/// editing) does not hold its tab: it goes on, or waits, and is laid in its own document at the return
/// (M-PRJ-20, @see DocumentWork).

/// Everything a parked (inactive) tab needs to come back exactly as it was left — the document
/// itself PLUS the pieces of state that live outside `ProjectDocument` (undo history, the
/// selection, the transport's stopped position, the per-tab view). Captured by `parkProject()`,
/// consumed once by `restoreParkedProject(_:)`.
struct ParkedProject {
    var doc: ProjectDocument
    var projectURL: URL?
    var projectName: String
    var isDirty: Bool

    var undoStack: [EditSnapshot]
    var redoStack: [EditSnapshot]

    var selectedIDs: Set<UUID>
    var cursorPosition: Double
    var caretLane: Int?
    var timeSelection: TimeSelection?
    var loopModeEnabled: Bool
    var loopRegion: ClosedRange<Double>?
    var viewport: ViewportState
    /// What the file-change detection knew of this tab's source files when it left
    /// (@see EditViewModel+ChangedFiles) — so a file rewritten while the tab was parked is caught
    /// against what the tab last saw, not against nothing.
    var fileIdentities: [String: SourceFileIdentity] = [:]
    /// The hold on this tab's project folder (@see EditViewModel+ProjectFolder).
    var folderAnchor: ProjectFolderAnchor? = nil
    /// The tab's file is of a newer format: never written over (@see EditViewModel.newerFormatVersion).
    var newerFormatVersion: Int? = nil

    /// What was under way when the tab left, and goes on without it (@see DocumentWork).
    var work = DocumentWork()
    /// The objects whose consolidation render still holds what they are: told apart here, since the load of the
    /// return rewrites every plugin state.
    var unchangedBakes: Set<UUID> = []
    /// The consolidated objects open for editing: found open again at the return.
    var editStack: [ConsolidateEditSession] = []
    /// The items as a FILE holds them while such an object is open (@see itemsFoldingOpenSessions); nil when none is.
    var fileItems: [SoundObject]? = nil

    /// @see EditViewModel.tabCloseBlocker
    var closeBlocker: String? {
        work.closeBlocker ?? (editStack.isEmpty ? nil : "tabs.close.refused.consolidateEdit")
    }
}

extension EditViewModel {

    // MARK: - Blocking a switch

    /// nil = free to switch. Otherwise an i18n key naming what is still running — read by
    /// `Workspace.select`/`newTab`/`close` BEFORE anything is touched, so a switch either goes
    /// through whole or not at all (never half-parked). The list mirrors `Quiescence.inFlight()`
    /// (CommandAPI/Quiescence.swift), which is the authority on "is the model still working" — kept
    /// as a separate, UI-facing check (an i18n key rather than a free-text reason) since a tab
    /// switch is refused with a message in the tab bar, not diagnosed like `wait_idle`.
    var tabSwitchBlocker: String? {
        if isLoadingProject { return "tabs.switch.refused.loading" }
        // A recording lives in the Edit and in the document's armed zones: neither can leave under it.
        if isRecording { return "tabs.switch.refused.recording" }
        // Not every export: a render on a COPY has its own Edit once it is under way, and the hand
        // can go and work in another tab meanwhile (the whole point of rendering in the background).
        // Only a DIRECT render (it reads the live Edit) and the clone being made (`.preparing`)
        // need the document in front to stay put. @see ExportJob.pinsActiveDocument
        if exportJob?.pinsActiveDocument == true || liveExportBatchIsActive {
            // A DIRECT regions batch pins the document for its whole length, the gaps between two regions
            // included. One in the background renders from a copy frozen once at the launch and pins
            // nothing. @see EditViewModel+ExportRegions, runRegionsExport
            // The sentence must say WHICH case it is: "only a direct export blocks this" read over a
            // background render whose clone is being made contradicts itself.
            if let job = exportJob, job.isRunning, job.settings.renderInBackground {
                return "tabs.switch.refused.exportPreparing"
            }
            return "tabs.switch.refused.export"
        }
        return nil
    }

    /// The same question before the document GOES (its tab closed, its file read again): what it has under way
    /// would be lost with it.
    var tabCloseBlocker: String? {
        tabSwitchBlocker ?? work.closeBlocker
            ?? (consolidateEditStack.isEmpty ? nil : "tabs.close.refused.consolidateEdit")
    }

    /// True while an export needs the active document untouched — the same condition as a tab
    /// switch's, but read by the doors that REPLACE the active document in place (New, Open,
    /// Recent): they tear the Edit down exactly as a switch does, and a direct render is reading it.
    /// A consolidated object's render pins it too: its completion swaps an object of THIS document,
    /// and found in another (a V2 sharing its ids) it would consolidate the wrong project.
    /// @see EditViewModel+ConsolidateDuringRender
    var exportPinsActiveDocument: Bool {
        exportJob?.pinsActiveDocument == true || liveExportBatchIsActive || isRecording
            || consolidateRenderRunning
    }

    /// The tab-switch reason key matching `exportPinsActiveDocument`'s cause.
    var documentPinReasonKey: String {
        if isRecording { return "tabs.switch.refused.recording" }
        if consolidateRenderRunning, exportJob?.pinsActiveDocument != true, !liveExportBatchIsActive {
            return "tabs.close.refused.render"
        }
        return "tabs.switch.refused.export"
    }

    /// A regions batch reading the project in front is under way (a DIRECT one). One of the export QUEUE, or
    /// one in the background, renders from a copy frozen beforehand, so it pins nothing.
    var liveExportBatchIsActive: Bool {
        guard let b = exportBatch, b.isActive else { return false }
        return !b.source.isSnapshot
    }

    /// The refusal a hand sees when one of those doors is used while `exportPinsActiveDocument`.
    /// Returns true when it refused (so callers write `guard !refuseWhileExportPins() else { return }`).
    /// A script never reaches it: the API doors check the flag themselves and answer `invalid_state`.
    @discardableResult
    func refuseWhileExportPins() -> Bool {
        guard exportPinsActiveDocument else { return false }
        let info: String
        switch documentPinReasonKey {
        case "tabs.switch.refused.recording": info = "project.refused.recording.info"
        case "tabs.close.refused.render":     info = "project.refused.render.info"
        default:                              info = "project.refused.export.info"
        }
        refuse(L(info), title: L("project.refused.export.title"))
        return true
    }

    // MARK: - Plugin editors

    /// Closes every open plugin editor — native (a JUCE window) or built-in (an `NSWindow` of
    /// ours) — before the engine underneath them is torn down for a tab switch. Reaches the
    /// objects' plugins (`allPluginRefs()`, already flattened through parallel racks) AND the
    /// stems' bus chains (INC 2, not covered by `allPluginRefs()`, @see `Stem.plugins`), because a
    /// bus's FX editor is exactly as capable of outliving the engine state it points at as an
    /// object's.
    ///
    /// `sparingLocked`: what a bare Esc asks — the locked windows stay. Without it the document is leaving:
    /// the locked windows go too, and stay OPEN as far as the document is concerned (they come back with it).
    func closeAllPluginEditors(sparingLocked: Bool = false) {
        if !sparingLocked { holdOpenLockedEditors(); settlePluginHands() }
        defer { if !sparingLocked { dropPluginHands() } }
        func spared(_ id: UUID) -> Bool { sparingLocked && isEditorLocked(id) }
        // An ARA source's editor (Melodyne) belongs to the object's clip, not to a plugin-list: it is
        // not in `allPluginRefs()`. Closing one that is not open is a no-op.
        for o in araObjects() where !(o.araSource.map { spared($0.plugin.id) } ?? false) { closeARAEditor(objectID: o.id) }
        for ref in allPluginRefs() where !spared(ref.plugin.id) {
            if isPluginEditorOpen(plug: ref.plugin) { closePluginEditor(plug: ref.plugin) }
        }
        for stem in stems {
            for plug in Self.flattenLeaves(stem.plugins) where !spared(plug.id) {
                if isPluginEditorOpen(plug: plug) { closePluginEditor(plug: plug) }
            }
        }
        // The inputs' chains (E9): an FX on a card input, an instrument on a MIDI input.
        for plug in inputChains.allPlugins where !spared(plug.id) && isPluginEditorOpen(plug: plug) { closePluginEditor(plug: plug) }
        // The image effects' windows: plugin editors of the picture, closed with the sound's.
        VideoEffectEditorWindow.closeAll(except: sparingLocked ? Set(editorLocks.keys) : [])
    }

    // MARK: - Park / restore

    /// Captures everything the ACTIVE project needs to come back as it stands right now — called
    /// right before the engine is handed a different document. Plugin states are refreshed from
    /// the engine first (`itemsWithCapturedPluginStates`/`stemsWithCapturedPluginStates`), exactly
    /// as a save would, so a knob turned live is not lost the moment the tab leaves the screen.
    func parkProject() -> ParkedProject {
        endMidiTunings()
        // A key of the computer keyboard still down would play on into the document that comes next. (The MODE
        // itself stays as it is: one view-model for every tab, and it is not a property of a document.)
        allNotesOff()
        stopExtensionParts()      // before the photograph: nothing an extension writes from here on belongs to a document
        // Mapping mode belongs to the document on screen: it does not travel with a tab (the load that follows drops it
        // too; this is for the parked copy's sake and for a script that parks without loading).
        if controlLearn.active { stopControlLearning() }
        // `projectDocument` captures the bus chains' states itself.
        let captured = itemsWithCapturedPluginStates()
        let doc = projectDocument(items: captured, consolidateDefinitions: Array(consolidateDefinitions.values))
        let fileItems = consolidateEditStack.isEmpty ? nil : itemsFoldingOpenSessions(captured)
        checkBakeContent()   // an edit made an instant ago stops its render before the document leaves
        let unchanged = Set(work.launchPrints.filter { id, print in
            find(id: id).map { renderLaunchPrint(of: $0) == print } ?? false
        }.keys)
        teardownLiveMirroring()
        let leaving = work
        for id in Array(leaving.engineCopies.keys) { dropEngineCopy(id, of: leaving) }
        leaving.leaveFront()
        work = DocumentWork()
        updateRenderProgressPolling()
        // What the inspector was showing on its own belongs to the document leaving.
        inspectedID = nil
        // The document is leaving: a file-change scan in flight answers about it, and nothing may
        // be applied until the next load has finished (`performFinalize` lifts this).
        fileChanges.epoch &+= 1
        fileChanges.documentParked = true
        return ParkedProject(doc: doc,
                             projectURL: projectURL,
                             projectName: projectName,
                             isDirty: isDirty,
                             undoStack: undoStack,
                             redoStack: redoStack,
                             selectedIDs: selectedIDs,
                             cursorPosition: cursorPosition,
                             caretLane: caretLane,
                             timeSelection: timeSelection,
                             loopModeEnabled: loopModeEnabled,
                             loopRegion: loopRegion,
                             viewport: currentViewport,
                             fileIdentities: fileChanges.known,
                             folderAnchor: projectFolderAnchor,
                             newerFormatVersion: newerFormatVersion,
                             work: leaving,
                             unchangedBakes: unchanged,
                             editStack: consolidateEditStack,
                             fileItems: fileItems)
    }

    /// Brings a parked tab back to the front: loads its document through the SAME door a project
    /// opening uses (`applyProjectDocumentAsync`), non-cancellable — a tab switch is not a choice
    /// the user backs out of mid-flight the way an "Open…" is — then restores everything
    /// `ProjectDocument` does not carry.
    ///
    /// ORDER, and it is not arbitrary: the undo/redo stacks are restored AFTER the load
    /// (`performTeardown` empties them as part of any load, this one included), and `isDirty` is
    /// restored LAST (some of what the load touches on its way, through `didSet`s meant for a
    /// freshly opened file, can leave its own opinion on `isDirty` — the parked value must win).
    func restoreParkedProject(_ parked: ParkedProject) async {
        // Consumed by `performFinalize` at the end of the load below, which then runs the
        // tab-return scan against these instead of the open scan.
        fileChanges.carried = parked.fileIdentities
        openStagesComeBack = !parked.editStack.isEmpty
        defer { openStagesComeBack = false }
        _ = await applyProjectDocumentAsync(parked.doc, displayName: parked.projectName,
                                            cancellable: false, preservingClipboard: true)

        projectFolderAnchor = parked.folderAnchor
        projectURL = parked.projectURL
        newerFormatVersion = parked.newerFormatVersion
        projectName = parked.projectName

        undoStack = parked.undoStack
        redoStack = parked.redoStack

        // The selection comes back WITH its tab: the inspector must not be brought forward over the panel tab
        // this document was left on (@see `selectionRestoredByTabSwitch`).
        selectionRestoredByTabSwitch = parked.selectedIDs
        selectedIDs = parked.selectedIDs
        cursorPosition = parked.cursorPosition
        caretLane = parked.caretLane
        timeSelection = parked.timeSelection
        loopModeEnabled = parked.loopModeEnabled
        loopRegion = parked.loopRegion
        // Consumed by the timeline on its next appearance/layout pass, exactly as a project
        // opening's own restore does — @see `pendingViewRestore`.
        pendingViewRestore = parked.viewport
        showsTempoBand = parked.viewport.tempoBand ?? false

        clearObjectBoundTransientState()

        consolidateEditStack = parked.editStack
        work = parked.work
        // The load has just rewritten the plugin states: what each render started from is read again.
        for id in parked.unchangedBakes {
            if let o = find(id: id) { work.launchPrints[id] = renderLaunchPrint(of: o) }
        }
        for id in work.bakeLaunchModelPrints.keys where work.cancelledBakes[id] == nil { watchBakeContent(id) }
        updateRenderProgressPolling()
        if let placement = editingPlacementID {
            if isBaking(placement) {
                liveMirrorSuppressed = true   // as its closing left it, until the render lands
            } else {
                armConsolidateEditParamWatch()
                scheduleLiveMirror()
            }
        }

        isDirty = parked.isDirty
        work.comeBack()   // last: what finished meanwhile is laid now, and may mark the project modified
    }

    /// Selections and transient UI states that belong to the OBJECTS just replaced: holding onto a
    /// plugin selection, a crossfade pair or a rename field from the document just left would
    /// point at IDs that (may) no longer resolve to anything in the new one. A tab switch needs
    /// this, and so does re-opening a file already open (`Workspace.reopen`): the ids there are
    /// the SAME, but the objects behind them are the last save's, which may not have that plugin,
    /// that crossfade, that object at all.
    /// The Inputs tab's selection and rename, and the stem popover with its name field: session states of
    /// the document on screen. Also taken down when a new project replaces it (@see newProjectDiscardingChanges).
    func clearInputsAndStemTransientState() {
        renamingInput = nil
        selectedRecordInputs = []
        selectedMidiInputs = []
        selectedGroupSlots = []
        openInputGroups = []
        openStemPopoverID = nil
        renamingStemID = nil
        renamingListID = nil
        openInputStrip = nil
    }

    func clearObjectBoundTransientState() {
        selectedPluginIDs = []
        selectedPluginHostID = nil
        clearSendSelection()
        selectedCrossfades = []
        renamingID = nil
        clearInputsAndStemTransientState()
        pluginParamValues = [:]
        liveAutomationValues = [:]
        KeyboardClaim.shared.revoke()
    }
}
