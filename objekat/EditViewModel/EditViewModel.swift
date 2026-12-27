import Foundation
import AppKit
import AVFoundation
import Accelerate
import UniformTypeIdentifiers
import Perception
import SwiftUI

/// Times an interface gesture, separating the two costs that always get confused: the
/// MUTATION of the model, and the frame it triggers. The second time is a PROXY — it runs
/// until the next turn of the main thread's loop, where the SwiftUI re-evaluation has
/// normally taken place; it does not tell layout, rendering and compositing apart. Silent under 1 ms.
///
/// It is this separation that cleared SwiftUI over the opening of a consolidated object (model
/// 3019 ms against 481 ms of frame, the model being on its own an AU instantiation). To be
/// reused before accusing the view: the reflex is expensive when it is wrong.
@MainActor
enum UIPerf {
    static func measure(_ label: String, _ body: () -> Void) {
        let t0 = CFAbsoluteTimeGetCurrent()
        body()
        measureFrom(t0, label)
    }

    /// The variant for a gesture that cannot be wrapped in a block (guards, early returns):
    /// `t0` is taken by hand at the first useful point.
    static func measureFrom(_ t0: CFAbsoluteTime, _ label: String) {
        let modelMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        DispatchQueue.main.async {
            let totalMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            if totalMs >= 1 {
                NSLog("[PERF] %@: model %.0f ms, frame %.0f ms", label, modelMs, totalMs - modelMs)
            }
        }
    }
}

@MainActor
@Perceptible
final class EditViewModel {
    var items: [SoundObject] = [] {
        didSet {
            // ONE open group per lane of a container, at EVERY door (a drop, a paste, an undo, a load —
            // not only the unfold, @see collapseGroupsSharingLane): two open siblings on one lane lay
            // their children on the same band of rows, and a child sticking out of its group's window
            // is drawn on top of the neighbour's. The rewrite re-enters this didSet once, which does
            // the rest of the work.
            if !enforcingOneOpenGroupPerLane,
               let fixed = Self.oneOpenGroupPerLane(items, previous: oldValue, keep: sessionStageIDs) {
                enforcingOneOpenGroupPerLane = true
                items = fixed
                enforcingOneOpenGroupPerLane = false
                return
            }
            itemsWriteCount &+= 1
            if isRestoringTransport { settledRoutes = nil }
            if !bakeLaunchModelPrints.isEmpty { scheduleBakeContentWatch() }
            // Lazy and unconditional (batch or not): rebuilt by the next reader, never stale.
            crossfadePartnersCache = nil
            itemsExtentCache = nil
            composedNameCache.removeAll(keepingCapacity: true)
            findIndex = nil
            findsSinceMutation = 0
            parentIDCache = nil
            parentLookupsSinceMutation = 0
            allAuxesCache = nil
            sendScopeIndexCache = nil
            sendChainHostsCache = nil
            multiSelectionCache = nil
            featureBadgeMapCache = nil
            chainSilencedCache = nil
            videoObjectIndexCache = nil
            if inspectedID != nil { scheduleInspectedPrune() }
            if laneEntriesRebuildDepth == 0 { rebuildLaneEntries() }
            // The audio bridge: a route can have appeared, moved or lost its source. Coalesced to one
            // pass per run-loop turn, and an unchanged topology costs one comparison.
            scheduleBridgeSync()
        }
    }
    /// How many times `items` has been written, and how many times the lane entries have been
    /// rebuilt (O(N) each). Two counters a gesture's cost can be read off WITHOUT a screen: a drag
    /// frame that lays N writes down one at a time costs N rebuilds, and one wrapped in
    /// `batchItemsMutation` costs one (`debug.crossfade_drag`, `perf.census`) — and a gesture that
    /// only previews, as every edge drag now does, costs none.
    /// Which watch of the document is the live one (`--engine=rust` only, @see EditViewModel+RustEngine).
    @PerceptionIgnored var rustWatch = 0
    @PerceptionIgnored var photographingForRust = false
    /// True for the document that is PLAYED (not a render's): its ARA sources go without their archive, the instance holds it.
    @PerceptionIgnored var photographingForRustPlayback = false
    /// The content roots about to be rendered, when they are not the model's own object as it stands: the Rust engine
    /// reads the document and never the engine calls made around the render. Taken by the render itself.
    @PerceptionIgnored var rustRenderContent: [UUID: SoundObject] = [:]
    @PerceptionIgnored var itemsWriteCount = 0
    @PerceptionIgnored var enforcingOneOpenGroupPerLane = false
    /// The last `commitMoveDrop` was taken back because it would have overwritten an open stage (Q2).
    @PerceptionIgnored var lastDropRefusedBySession = false
    @PerceptionIgnored var laneEntriesRebuildCount = 0
    @PerceptionIgnored var undoPushCount = 0
    /// > 0 while a `singleUndoStep` runs (@see EditViewModel+UndoRedo).
    @PerceptionIgnored var undoTransactionDepth = 0
    /// @see find(id:) — `nil` = not built since the last change to `items`.
    @PerceptionIgnored var findIndex: [UUID: SoundObject]? = nil
    @PerceptionIgnored var findsSinceMutation = 0
    /// @see parentIDMap() / parentGroup(for:) — child id → parent group id, built by the next
    /// reader after a change to `items` and dropped by the same `didSet` as `findIndex`.
    @PerceptionIgnored var parentIDCache: [UUID: UUID]? = nil
    @PerceptionIgnored var parentLookupsSinceMutation = 0
    /// @see allAuxes — the flat list of auxes (absolute lanes), dropped with `items`.
    @PerceptionIgnored var allAuxesCache: [SoundObject]? = nil
    /// The send rules over the current tree (@see `sendScopeIndex`), invalidated with `items` and `stems`.
    @PerceptionIgnored var sendScopeIndexCache: BridgeScope.SendIndex? = nil
    /// Derived chain-host id → send (@see `sendChainHosts`, INC 3), invalidated with `items`.
    @PerceptionIgnored var sendChainHostsCache: [UUID: SendKey]? = nil
    /// @see multiSelectionSnapshot — everything the inspector reads about a MULTIPLE selection,
    /// computed once per (items, selectedIDs) instead of once per SwiftUI pass. Dropped by `items`,
    /// `selectedIDs` and `rebuildLaneEntries` (the lane order of the sends comes from there).
    @PerceptionIgnored var multiSelectionCache: MultiSelectionSnapshot? = nil
    /// @see crossfadePartners(of:) — `nil` = to rebuild on the next read.
    @PerceptionIgnored var crossfadePartnersCache: [UUID: CrossfadePartners]? = nil
    /// @see contentEnd / maxOccupiedLane — `nil` = to rebuild on the next read.
    @PerceptionIgnored var itemsExtentCache: (end: Double, maxLane: Int)? = nil
    /// @see visibleCrossfadeZones — the zones of `laneEntries`, indexed. Emptied wherever
    /// `laneEntries` is rebuilt (`rebuildLaneEntries`), since that is the list it is built from.
    @PerceptionIgnored var crossfadeZoneIndexCache: CrossfadeZoneIndex? = nil
    /// @see displayName(of:) — a group's composed name by group id, emptied on EVERY write to
    /// `items` (the name is a function of the group's subtree, which lives in `items`).
    @PerceptionIgnored private var composedNameCache: [UUID: String] = [:]
    /// @see featureBadgeMap — every object's feature badges by id (the badge-less left out), `nil` =
    /// to rebuild on the next read. Dropped by `items` and `stems` (the sidechain-send badge reads the
    /// stems' chains too).
    @PerceptionIgnored var featureBadgeMapCache: [UUID: [FeatureBadge]]? = nil
    /// @see chainSilencedIDs — the objects whose chain's mutes cut every path to the output, with the
    /// off-bins it was computed for. `nil` = to rebuild on the next read. Dropped by `items`.
    @PerceptionIgnored var chainSilencedCache: (offBins: Set<UUID>, ids: Set<UUID>)? = nil
    /// @see videoObjectIndex — the picture objects with their groups' windows, `nil` = to rebuild on
    /// the next read. Dropped by `items`.
    @PerceptionIgnored var videoObjectIndexCache: VideoObjectIndex? = nil
    /// The `didSet` holds the exclusivity with `selectedAnnotation` HERE rather than at each site,
    /// because selecting objects is written some twenty different ways across the drag and tap
    /// handlers (`selectedIDs = …` outright as often as through `selectIDs`). A single one of them
    /// forgetting the rule would leave a marker selected under an object selection — and ⌫, which
    /// reads the annotation first, would then delete the marker while the hand was pointing at a clip.
    var selectedIDs: Set<UUID> = [] {
        didSet {
            multiSelectionCache = nil
            // The inspector follows the selection as soon as there is one: the object it was showing
            // on its own (@see inspectedID) steps aside.
            if !selectedIDs.isEmpty && inspectedID != nil { inspectedID = nil }
            if !selectedIDs.isEmpty && !selectedAnnotations.isEmpty {
                // Exclusive, EXCEPT for the comments of a gesture that asked for the mix (@see
                // withMixedSelection): objects and comments can be held together, nothing else can.
                if keepsCommentSelection {
                    let comments = selectedAnnotations.filter { if case .comment = $0 { return true }; return false }
                    if comments.count != selectedAnnotations.count { selectedAnnotations = comments }
                } else {
                    selectedAnnotations = []
                }
            }
            if !selectedIDs.isEmpty && selectedMarkerLaneID != nil { selectedMarkerLaneID = nil }
            // The crossfades go the same way as the comments: kept by a gesture that asked for the
            // mix (⌘ / ⇧ on an object), dropped by a plain write, which means "replace everything".
            if !selectedIDs.isEmpty && !keepsCommentSelection && !selectedCrossfades.isEmpty {
                selectedCrossfades = []
            }
            if !araSynced.isEmpty { notifyARASelectionIfNeeded() }
        }
    }
    /// True while a gesture that ADDS to the selection (⇧ / ⌘ click, a rubber band, a paste that
    /// selects what it laid down) is writing `selectedIDs`: the comments already selected then stay.
    /// Transient by design and false by default — the mix is born only inside
    /// `withMixedSelection { … }`, never from one of the twenty plain `selectedIDs = …` writes
    /// (which keep meaning "replace everything").
    @PerceptionIgnored var keepsCommentSelection = false

    /// Runs `body` with the object selection allowed to coexist with selected COMMENTS.
    @discardableResult
    func withMixedSelection<T>(_ body: () -> T) -> T {
        let previous = keepsCommentSelection
        keepsCommentSelection = true
        defer { keepsCommentSelection = previous }
        return body()
    }

    /// The crossfades selected: the pairs whose shared zone was clicked (⌘ toggles, ⇧ extends, as
    /// on objects), or that a gesture has just made. Their own slot rather than a place in
    /// `selectedIDs`, because a crossfade is not an object — it is the zone two objects have in
    /// common, and putting either of them in the selection would arm every command that acts on
    /// objects (move, bake) against the wrong thing. A plain click on one replaces everything; a
    /// ⌘ / ⇧ click on one keeps the OBJECTS, and a ⌘ / ⇧ click on an object keeps the crossfades
    /// (the mix, 18 December 2026 — ⌫ then deletes the objects and closes the crossfades in one
    /// undo). A plain write of `selectedIDs` clears them (@see its didSet). @see selectCrossfade.
    ///
    /// A pair may outlive its zone (an undo, a move that pulled the two apart): readers go through
    /// `liveSelectedCrossfades`, which keeps only the pairs that are still crossfades.
    var selectedCrossfades: Set<CrossfadeGrab.Pair> = []
    /// The rows of the marker band: named points and regions, on showable/hideable layers. Purely
    /// visual — nothing here reaches the engine, and no gesture on them touches what is heard.
    /// See EditViewModel+Markers and `MarkerLane`.
    ///
    /// The `didSet` lets go of the selected ROW (@see `selectedMarkerLaneID`) when it is no longer
    /// there to be selected — deleted, hidden, or gone with an undo, a new project, a load. One hook
    /// rather than each of those doors; it costs one scan of a handful of rows, guarded by the
    /// `if let` so that nothing is read while no row is selected.
    var markerLanes: [MarkerLane] = [] {
        didSet {
            if let s = selectedMarkerLaneID,
               !markerLanes.contains(where: { $0.id == s && $0.isVisible }) {
                selectedMarkerLaneID = nil
            }
        }
    }
    /// The marker ROW selected (its label was clicked). Exclusive with every other selection of the
    /// timeline — objects, crossfade, time range, notes, automation points, marks — and TRANSIENT, like
    /// `selectedAnnotations`: not in the undo snapshot, not in the file. ⌘R renames it, after an
    /// object or a mark. ⌫ / ⌘C / ⌘V / ⌘D do nothing with it. @see selectMarkerLane
    var selectedMarkerLaneID: UUID? = nil
    /// The free texts laid over the timeline. Beside `items`, not inside it: a comment carries no
    /// sound and has no engine object (@see TimelineComment).
    var comments: [TimelineComment] = []
    /// The source paths whose file could not be found, with the reason. Keyed by PATH because that
    /// is the unit of a repair (one file gone breaks the N objects naming it, and putting it back
    /// mends all N). Written ONLY by `rescanMissingFiles()`, which is the only thing in the app
    /// allowed to ask the disk — everything that DRAWS reads this dictionary, never the file
    /// system. Stored here rather than in the extension for the usual reason: an extension cannot
    /// carry stored state. See EditViewModel+MissingFiles.
    var missingPaths: [String: MissingReason] = [:]
    /// The marks selected — markers and regions of the band, markers carried by objects, comments —
    /// in the order they were picked. Its own slot rather than a place in `selectedIDs`, exactly
    /// like `selectedCrossfades` and for the same reason. Exclusive with the two others (@see
    /// selectAnnotations).
    ///
    /// A LIST and not a set so that the order of picking survives (the first is what ⌘R and the
    /// inline field would have aimed at), but it never holds the same mark twice.
    ///
    /// The `didSet` ends the inline EDIT when what it named leaves the selection, and it lives here
    /// for the same reason the one above does: deselecting is written a dozen ways (a click in the
    /// void, ⌫, an object selected, a row deleted, an undo), and a field left open over something
    /// nothing points at any more would go on taking the keyboard from the timeline. Leaving is not
    /// cancelling: what was typed is committed on the way out (@see MarkerRenameField).
    var selectedAnnotations: [AnnotationSel] = [] {
        didSet {
            if !selectedAnnotations.isEmpty && selectedMarkerLaneID != nil { selectedMarkerLaneID = nil }
            guard !oldValue.isEmpty, oldValue != selectedAnnotations else { return }
            if let r = renamingID,
               oldValue.contains(where: { $0.markerID == r }),
               !selectedAnnotations.contains(where: { $0.markerID == r }) {
                renamingID = nil
            }
            // The ⇧ anchor is transient: it lives only as long as a selection does.
            if selectedAnnotations.isEmpty { annotationAnchor = nil }
        }
    }
    /// The mark a ⇧-click extends FROM (@see handleMarkBandClick). Set by a plain or ⌘ click, read
    /// by ⇧, and dropped the moment the selection empties or the mark goes — so it can never aim at
    /// something that no longer exists.
    @PerceptionIgnored var annotationAnchor: AnnotationSel? = nil
    /// The ONE selected mark, or nil when there are none or several — the question a caller that
    /// can only deal with a single mark (the inline rename, ⌘R) asks. Writing it REPLACES the
    /// selection, which is what the dozen historical writers (`= nil` to deselect, `= sel` to pick
    /// one) always meant. Code that must see a multiple selection reads `selectedAnnotations`.
    var selectedAnnotation: AnnotationSel? {
        get { selectedAnnotations.count == 1 ? selectedAnnotations[0] : nil }
        set {
            let new = newValue.map { [$0] } ?? []
            if selectedAnnotations != new { selectedAnnotations = new }
        }
    }
    /// The MIDI notes selected in the open piano rolls (ids of `MidiNote`, unique across every
    /// clip). Independent of `selectedIDs` (which carries the clips/groups).
    var selectedMidiNoteIDs: Set<UUID> = [] {
        didSet {
            if !selectedMidiNoteIDs.isEmpty && selectedMarkerLaneID != nil { selectedMarkerLaneID = nil }
            // Whatever selects notes, or lets go of them, lets go of the passage of expression: one thing under ⌫.
            if midiExpressionRange != nil { midiExpressionRange = nil }
        }
    }
    /// The passage of an expression selected in a piano roll (@see EditViewModel+MidiExpressions). Read through
    /// `liveMidiExpressionRange`, written through `selectMidiExpression`.
    var midiExpressionRange: MidiExpressionRange? = nil
    /// The automation points selected in the open bands. EXCLUSIVE with `selectedMidiNoteIDs`: ⌫
    /// must have exactly one thing in front of it (@see setAutomationPointSelection).
    ///
    /// It lives HERE and not in `AutomationBandView` for a reason that is not a matter of taste: a
    /// band is built under `if let r = automationBandRect(for: entry), isEntryVisible(entry)`
    /// (@see TimelineView), so a `@State` of its own is DESTROYED the moment the object leaves the
    /// viewport — a selection that evaporates on a scroll is a bug nothing can catch up with. And
    /// the keyboard monitor, which runs ahead of the responder chain, sees only the view-model
    /// (@see TimelineKeyHandler) — which is exactly why `selectedMidiNoteIDs` is here too. What
    /// stays in the view is the TRANSIENT state of the gesture: the rectangle being drawn, the
    /// original points, the frozen box.
    var selectedAutomationPoints: Set<AutomationPointRef> = [] {
        didSet { if !selectedAutomationPoints.isEmpty && selectedMarkerLaneID != nil { selectedMarkerLaneID = nil } }
    }
    /// The copied passage of automation (@see EditViewModel+AutomationClipboard). Its own
    /// clipboard rather than a case of `ClipboardContent`, like the MIDI notes': what it holds is
    /// meaningless outside an automation band, and pouring it into the general one would make ⌘V
    /// in the timeline answer with a fragment of curve.
    var automationClipboard: AutomationClipboard? = nil
    /// The last MIDI clip whose piano roll received a click: the current "piano-roll context".
    /// Lets ⌘A select every note of that clip even with no note selection
    /// active. Reset to nil as soon as a click lands elsewhere in the timeline. Pure UI.
    var focusedMidiClipID: UUID? = nil
    /// The plugin cards selected in the signal view (ids of `ObjectPlugin` LEAVES, at any depth
    /// of parallel branch). Its own slot rather than a place in `selectedIDs`, and for once NOT
    /// exclusive with it: the object selection is what SHOWS the signal view, so clearing it on
    /// selecting a card would take the chain off the screen under the hand.
    ///
    /// What it IS exclusive with is the KEYBOARD: while it is non-empty, ⌫ ⌘C ⌘V ⌘D act on the
    /// cards and not on the objects. That claim needs no separate focus flag — the selection IS
    /// the claim — and it is given back the moment a click lands in the timeline
    /// (@see clearPluginSelection).
    var selectedPluginIDs: Set<UUID> = []
    /// The chain the plugin selection belongs to — a sound object OR a stem/master bus. A
    /// selection never spans two hosts: the signal view shows ONE chain at a time, and every
    /// batch operation reads its order from that chain.
    var selectedPluginHostID: UUID? = nil
    /// The cards selected are those of the host's IMAGE chain (the signal view in Image mode).
    var selectionIsImage = false
    /// What ⌘C put aside from a chain: plugins deep-copied WITH the state read back off their
    /// live instances. Beside the objects' clipboard, not inside it — a chain fragment is not an
    /// object, and ⌘V has to know which of the two it is pasting.
    var pluginClipboard: [ObjectPlugin] = []
    /// The send CARDS selected in the signal view (their aux ids) and the object they leave (the one the
    /// view shows). Exclusive with the plugin selection, and for the same reason it is not with `selectedIDs`:
    /// the object selection is what SHOWS the cards. While `selectedSendSenderID` is set the cards hold the
    /// keyboard (⌫ ⌘C ⌘V), and the first click back in the timeline gives it back
    /// (@see clearPluginSelection, which lets go of this one too). @see EditViewModel+SendClipboard
    var selectedSendAuxIDs: Set<UUID> = []
    var selectedSendSenderID: UUID? = nil
    /// What ⌘C put aside from a send's cards: level, switch, position, mini-chain and level curve.
    /// Kept on the view-model, like the other clipboards, so that it survives a change of tab.
    var sendClipboard: SendClipboard? = nil
    /// True while the SENDS are the last thing copied (every other copy puts it back to false): what lets a
    /// ⌘V in the timeline, over several selected objects, land the sends on all of them — and, while the
    /// signal view holds the keyboard for an inspected object's chain, win over a plugin card chosen there
    /// ("the last copy wins", @see performPasteShortcut).
    var sendClipboardIsLive = false
    /// The objects whose BAKE (a background render) is UNDER WAY: a soft lock. The sub-tree
    /// stays live and playable, but creating/opening/detaching/dissolving is blocked while
    /// the render runs. Emptied in the render's completion. See EditViewModel+Bake.
    /// The `didSet` arms (or stops) the poll that fills the render's circle — here rather than at
    /// each insert/remove, which are spread over the bake's several entry points and completions.
    /// @see EditViewModel+RenderProgress
    var bakingIDs: Set<UUID> {
        get { work.bakingIDs }
        set { work.bakingIDs = newValue; updateRenderProgressPolling() }
    }
    /// What this document has under way, taken along when its tab leaves the front (@see DocumentWork). The
    /// properties below that only read and write it keep their place here, where their role is described.
    var work = DocumentWork()
    /// The document being loaded is a tab coming back with a consolidated object open: its stages stay open.
    @PerceptionIgnored var openStagesComeBack = false
    /// Set by `Workspace`: the work of the documents whose tab is not in front.
    @PerceptionIgnored var parkedWorkHook: (() -> [DocumentWork])?
    /// A consolidation's object as its render started, from the MODEL alone (no engine read): watched
    /// on every write of `items`, so a content edit stops the render at once. @see EditViewModel+ConsolidateDuringRender
    var bakeLaunchModelPrints: [UUID: RenderLaunchPrint] { get { work.bakeLaunchModelPrints } set { work.bakeLaunchModelPrints = newValue } }
    /// Consolidations interrupted by that watch: id → true when the user must be told (content edited),
    /// false when the object simply went (deleted, undone away). Read by `finishConsolidate`.
    var cancelledBakes: [UUID: Bool] { get { work.cancelledBakes } set { work.cancelledBakes = newValue } }
    @PerceptionIgnored var bakeWatchScheduled = false
    /// Video imports under way (@see EditViewModel+VideoImport): the audio of a movie is extracted OFF
    /// the model, and laid once its document is in front (`DocumentWork.land`, `Quiescence`). The cancel switches are kept by job so that `video.import_cancel` stops them all.
    var videoImportsInFlight: Int { work.videoImportsInFlight }
    /// Width decisions waiting for a freshly inserted plugin to finish loading (@see EditViewModel+InsertionWidth);
    /// `Quiescence` reports them so a script's `wait_idle` covers the decision.
    var insertionWidthsPending = 0
    var videoImportCancels: [UUID: VideoImportCancel] { work.videoImportCancels }
    /// What the timeline shows of them: one veiled block per import, where the video will land
    /// (@see VideoImportOverlay). How far each has got lives in `videoImportProgress`, keyed by the
    /// job's id, for the reason `renderProgress` is a store of its own.
    var videoImportJobs: [VideoImportJob] { work.videoImportJobs }
    let videoImportProgress = RenderProgressStore()
    /// The dialogue policy: what the view-model does when it has to ask a question or
    /// report something. `.ask` (the default) = the historical behaviour, the modal shows.
    /// External driving switches it for the length of a command. See EditViewModel+Dialogs.
    var dialogPolicy: DialogPolicy = .ask
    /// The format number of the project's file when it is NEWER than this build's: opened after a warning, and the
    /// file is never written over (M-PRJ-09). nil for every other project; a Save As elsewhere clears it.
    @PerceptionIgnored var newerFormatVersion: Int?
    /// @see EditViewModel+RecordRefusals: the last look at the disk, and what ends the take (the session's punch-out).
    @PerceptionIgnored var recordDiskLookedAt = Date.distantPast
    @PerceptionIgnored var onRecordDiskFull: (() -> Void)?
    /// What the policy settled without showing it — otherwise removing the modals would come to
    /// replacing a freeze with a silence. Bounded, purgeable. See EditViewModel+Dialogs.
    var dialogJournal: [DialogRecord] = []
    /// The project's consolidated registry: an instance (`SoundObject.consolidateID`)
    /// resolves its content through this UID. See EditViewModel+Consolidate.
    var consolidateDefinitions: [UUID: ConsolidateDefinition] = [:]
    /// The images being written by a bake, by the id that wears the circle (@see EditViewModel+ConsolidatePicture).
    var pictureBakes: [UUID: PictureBake] { work.pictureBakes }
    /// The images just written, by the name of their wave, until their definition is recorded.
    var bakedPictures: [String: VideoFacet] { get { work.bakedPictures } set { work.bakedPictures = newValue } }
    /// The project's FX links (bins of shared plugins). A chain's `fxBlock` entry names its bin
    /// through `linkID`; the definition, the common on/off and the output section live HERE.
    /// See `FXLink` and EditViewModel+FXLink.
    var fxLinks: [FXLink] = []
    /// What `copiedPlugins` promised for the plain plugins of an object it copied: to be adopted into
    /// their bin by the end of the gesture (@see EditViewModel+FXLinkAuto). Transient, never saved.
    @PerceptionIgnored var fxPendingSources: [UUID: [FXPendingSource]] = [:]
    /// What the running gesture does with the plugins of its copies (@see EditViewModel+CopiedPlugins). nil = links.
    @PerceptionIgnored var copiedPluginsGesture: CopiedPluginsGesture? = nil
    /// Fragments are being made for later (the clipboard, a zone taken with ⌥): their plugins keep the ids of the
    /// original's, and it is the paste, or the release, that copies them.
    @PerceptionIgnored var fragmentsKeepPlugins = false
    /// The definitions whose AUTOMATIC re-bake (a transitive cascade after a dependency has
    /// changed) is UNDER WAY in the background. Drives a "recomputing" indicator on their
    /// instances, replacing the manual "Refresh" action. See
    /// EditViewModel+Consolidate (`cascadeRebakeStaleFixpoint`).
    /// The same `didSet` as `bakingIDs`, for the same circle. @see EditViewModel+RenderProgress
    var recomputingConsolidateIDs: Set<UUID> {
        get { work.recomputingConsolidateIDs }
        set { work.recomputingConsolidateIDs = newValue; updateRenderProgressPolling() }
    }
    /// For each definition being re-baked automatically, the id of the ENGINE TEMPORARY that is
    /// actually rendered (`rebakeConsolidateInBackground` instantiates the sidecar under fresh
    /// ids): the indicator is keyed by the definition, the engine knows only the temporary.
    /// Laid before the render, removed in its completion. @see pollRenderProgress
    var recomputeRenderKeys: [UUID: UUID] { get { work.recomputeRenderKeys } set { work.recomputeRenderKeys = newValue } }
    /// For a bake whose veil is worn by one object and whose render runs under ANOTHER id: the
    /// closing of an editing session renders the content root, while the circle sits on the open
    /// placement (the stage). Laid before the render, removed in its completion. @see pollRenderProgress
    var bakeRenderKeys: [UUID: UUID] { get { work.bakeRenderKeys } set { work.bakeRenderKeys = newValue } }
    /// How far each consolidated render on screen has got, read by the filling circle on the
    /// blocks. A `let` holding its OWN observable object, so that the ten ticks a second reach the
    /// circles and not the timeline's body. @see RenderProgressStore
    let renderProgress = RenderProgressStore()
    /// What a third-party script shows over the objects. @see ExtensionOverlayStore
    let scriptOverlays = ExtensionOverlayStore()
    /// The windows scripts declare. @see ExtensionPanelStore
    let scriptPanels: ExtensionPanelStore = {
        let s = ExtensionPanelStore()
        ExtensionPanelWindows.attach(to: s)   // the windows: opened only with an interface
        return s
    }()
    /// The canvases scripts declare (@see ExtensionCanvasStore). Starting one's playback stops the
    /// PROJECT's transport; the windows (and the audio) come with an interface.
    let scriptCanvases: ExtensionCanvasStore = {
        let s = ExtensionCanvasStore()
        s.stopProjectTransport = { if let x = CommandContext.shared.session, x.isPlaying { x.stop() } }
        // A remembering canvas's monitoring level belongs to the PROJECT (@see CanvasProjectSettings).
        s.monitorChanged = { key, db in
            guard let vm = CommandContext.shared.viewModel else { return }
            vm.canvasSettings = CanvasProjectSettings.updating(vm.canvasSettings, key: key, monitorDB: db)
        }
        ExtensionCanvasWindows.attach(to: s)   // the windows: opened only with an interface
        return s
    }()
    /// The timer reading the engine's render progress while `bakingIDs` or
    /// `recomputingConsolidateIDs` is non-empty. @see updateRenderProgressPolling
    @PerceptionIgnored var renderProgressTimer: Timer? = nil
    /// The definitions one of whose instances has just been RESYNCHRONISED (a re-bake finished: a
    /// transitive cascade or a closing propagated to the other instances). Drives a transient ✓
    /// (~15 s) on their instances, taking over from the recomputing spinner. See
    /// EditViewModel+Consolidate (`markConsolidateResynced`).
    var recentlyResyncedConsolidateIDs: Set<UUID> = []
    /// The ✓'s clearing deadline per definition: guarantees a full duration even if several
    /// re-bakes overlap (each marking pushes the deadline back; the clearing only happens
    /// if the current deadline is reached). See `markConsolidateResynced`.
    @PerceptionIgnored var resyncedBadgeDeadline: [UUID: Date] = [:]
    /// The stack of NESTED consolidated openings: opening a consolidated object B located INSIDE a
    /// consolidated object A already open stacks a child session on the parent. The top = the "current"
    /// session (the one closing/cancelling resolves, whose content is materialised
    /// and watched). Empty = no object open. See EditViewModel+Consolidate.
    var consolidateEditStack: [ConsolidateEditSession] = []

    /// The definition/instance of the CURRENT session (the top of the stack), or nil if no object is
    /// open — they drive the closing/cancelling UI and the mirror indicator.
    var editingConsolidateID: UUID? { consolidateEditStack.last?.defID }
    var editingPlacementID: UUID? { consolidateEditStack.last?.placementID }
    /// The CONTENT ROOT of the current session: the one child of the open placement (the stage),
    /// the only thing a closing renders and a signature watches.
    var editingContentRootID: UUID? { consolidateEditStack.last?.contentRootID }
    /// A snapshot of the EXACT instance before materialisation (the current session) — restored as it is by
    /// `cancelConsolidateEdit`, independently of the other edits made in the meantime elsewhere
    /// in the project (unlike a generic undo).
    var editingOriginalPlacement: SoundObject? {
        get { consolidateEditStack.last?.originalPlacement }
        set { if !consolidateEditStack.isEmpty { consolidateEditStack[consolidateEditStack.count - 1].originalPlacement = newValue } }
    }

    // MARK: A consolidated object's live mirror
    //
    // A CLOSED consolidated object is baked: all of its instances read one wave. OPEN it is LIVE:
    // the content is materialised on the instance opened and the OTHERS become mirrors of it,
    // put back in their own place — they all refer to the same origin, with no render at all.
    // Every mutation of the sub-tree being edited (structure, fades, gain, speed, plugins, live knob
    // params) arms the debounced re-mirroring. See EditViewModel+Consolidate
    // (`scheduleLiveMirror`). The driving state is below (@PerceptionIgnored: purely
    // mechanical, it must not invalidate the views).

    /// True when at least one other instance follows the open object live — drives the indicator
    /// carried by the origin.
    var hasLiveMirrors: Bool { !(consolidateEditStack.last?.mirrorSnapshots.isEmpty ?? true) }
    /// The pending debounce before laying the mirrors again.
    @PerceptionIgnored var liveMirrorWorkItem: DispatchWorkItem? = nil
    /// Suspends the arming of the re-mirroring (a session opening, a closing/cancel under way).
    @PerceptionIgnored var liveMirrorSuppressed: Bool = false
    /// True while a transitive re-bake cascade is running (a re-entrance guard). See
    /// EditViewModel+Consolidate (`cascadeRebakeStaleFixpoint`).
    var isCascadingRebake: Bool { get { work.isCascadingRebake } set { work.isCascadingRebake = newValue } }
    /// The definitions whose re-bake FAILED during the current cascade: excluded from the selection
    /// so as not to pick them again in a loop (they stay out of date). Reset at every
    /// new cascade.
    var cascadeFailedDefs: Set<UUID> { get { work.cascadeFailedDefs } set { work.cascadeFailedDefs = newValue } }
    /// The number of re-bakes done in the current cascade: a safety ceiling against loops
    /// (abnormal cyclic dependencies). Reset at every new cascade.
    var cascadeRebakeCount: Int { get { work.cascadeRebakeCount } set { work.cascadeRebakeCount = newValue } }
    var renamingID: UUID? = nil
    /// The Inputs tab's row being renamed, if any. Same doors as `renamingID` (a click on the canvas, a tab
    /// switch, a click on another row or on the panel's void close it) and the same rule: leaving
    /// commits what was typed (@see MarkerRenameField). Session state, not the project's.
    var renamingInput: InputRef? = nil
    /// The Inputs tab's selected rows (@see ListClickSelection). Session state, like `renamingInput`: it
    /// lives HERE and not in the view so that ⌘R (@see RenameShortcutRoute) and the `input.select` /
    /// `input.selection` commands read the one selection the hand sees. Cleared with the rename at a tab
    /// switch, and purged of the inputs a pairing change swallowed (@see `purgeRecordInputSelection`).
    var selectedRecordInputs: Set<InputRef> = []
    /// The MIDI rows selected in the same tab (Tracktion's device ids; @see MidiInputsSection).
    var selectedMidiInputs: Set<String> = []
    /// The stem whose FX popover is open in the toolbar (nil = none; the Main counts, it is a stem too).
    /// Held by the model, not by the toolbar's @State, so that ⌘R knows whether a popover is open.
    var openStemPopoverID: UUID? = nil {
        // A popover that closes takes the name field it carried with it (what was typed is committed by the
        // field's own disappearance, @see MarkerRenameField).
        didSet { if openStemPopoverID != oldValue, renamingStemID != nil { renamingStemID = nil } }
    }
    /// The stem whose name is being typed in its popover (⌘R), if any. Vanishes with the popover.
    var renamingStemID: UUID? = nil
    /// The object whose name is being typed in its row of the SOUND LIST (⌘R while the list holds the keyboard),
    /// apart from `renamingID`, which puts the field on the timeline's block.
    var renamingListID: UUID? = nil
    /// The input (audio or MIDI) whose popup is open in the Inputs tab: the synoptic of its chain, like a stem's. Held by
    /// the model so that ⌘R and `input.strip` know it. Its `didSet` is the one door that holds the input's chain MOUNTED
    /// while the popup is open and lets it go when it closes (@see `syncOpenInputStripHost`), and takes the name field
    /// of a closed popup with it. Closed by a new project, a tab switch and the panel disappearing.
    var openInputStrip: RecordSource? = nil {
        didSet {
            guard openInputStrip != oldValue else { return }
            if case .audio(let ref)? = oldValue, renamingInput == ref { renamingInput = nil }
            syncOpenInputStripHost()
        }
    }
    /// The host `openInputStrip` holds open (so that the next change knows what to let go of).
    @PerceptionIgnored var openInputStripHost: UUID? = nil
    var activeTool: ActiveTool = .toolSelection
    var isToolPermanent: Bool = true
    var heldToolKeyCode: UInt16? = nil
    /// The target stem (a 1-based index: 1 = Main, 2 = the 2nd stem…) when `activeTool == .toolStemAssign`.
    /// The mode arms by holding a digit, or locks with ⇧ (`isToolPermanent`),
    /// exactly like C/V/P/S. Drives the assignment on click, the Enter commit and the HUD.
    var stemAssignIndex: Int? = nil
    /// "Choose object" armed from a plugin editor's Sidechain strip: the next click on an object of
    /// the timeline becomes that plugin's key. nil = not armed. @see EditViewModel+SidechainStrip
    var routePick: RoutePick? = nil
    /// The host each native editor was opened FOR — the engine names a plugin by its key alone, and
    /// the Sidechain strip it asks for at the window's creation needs the host.
    @PerceptionIgnored var nativeEditorHosts: [UUID: UUID] = [:]
    /// The send brought forward by the Send tool (a drag/hover on a knob) — drives the visual accent.
    var sendToolFocus: SendFocus? = nil
    /// The last click of the Send tool on a knob column (@see SendToolTap). Not observed: no view draws it.
    @PerceptionIgnored var sendToolLastTap: SendToolTap? = nil
    /// The cheatsheet shown (a tool key or a modifier held ~0.6 s); nil = hidden.
    /// See ShortcutCheatsheet / CheatsheetHold.
    var cheatsheet: CheatsheetContext? = nil
    var stems: [Stem] = [Stem(id: UUID(), name: "Main", colorIndex: 0, format: .stereo)] {
        didSet {
            sendScopeIndexCache = nil       // a send's scope reads the stems
            featureBadgeMapCache = nil      // a stem's plugin can be keyed by an object (sidechain-send badge)
            scheduleBridgeSync()            // a stem can be a key's source or host (audio bridge)
        }
    }

    // MARK: - Audio bridge (sidechain) — @see EditViewModel+Bridge
    //
    // What the last sync derived, for the UI and the API. DERIVED, never saved, never in an undo
    // snapshot: `BridgeScope.plan` recomputes it from the model at every sync.

    /// The scope / cycle / rank plan of the current model.
    var bridgePlan = BridgeScope.Plan()
    /// Plugin id → why its key is refused. Absent = the key is active (or there is none).
    var bridgeRouteStatus: [UUID: BridgeScope.Refusal] = [:]
    /// Send (sender, aux) → why the bridge refuses it. Absent = laid, or not alive. Written only on change.
    var sendRouteStatus: [SendKey: BridgeScope.Refusal] = [:]
    /// The sends the last sync laid in the engine (alive, accepted by the plan AND confirmed by the
    /// engine): what the knob's per-frame path compares a send's alive-state with.
    @PerceptionIgnored var bridgeLaidSends: Set<SendKey> = []
    /// The objects whose volume and pan a send reads from the model (@see EditViewModel+SendFollow).
    @PerceptionIgnored var followMixKeys: Set<UUID> = []
    /// When the hand last beeped for a refused send (@see handMayCreateSend).
    @PerceptionIgnored var lastSendRefusalBeep: CFAbsoluteTime = 0
    /// An aux went from the engine: the next bridge sync sweeps the sends that named it (@see pruneOrphanSends).
    @PerceptionIgnored var sendPrunePending = false
    @PerceptionIgnored var bridgeSyncScheduled = false
    /// @see EditViewModel+RouteSettling. nil = the project was just read or undone: taken as it is.
    @PerceptionIgnored var settledRoutes: SettledRoutes? = nil
    @PerceptionIgnored var isSettlingRoutes = false
    @PerceptionIgnored var routeSettlingScheduled = false
    /// Commands that may write the model, running now: each settles the routes itself, at its end.
    @PerceptionIgnored var commandsEditing = 0
    /// The engine holds taps OR sends laid by a previous sync: a sync with no route must still run
    /// once, to take them away.
    @PerceptionIgnored var bridgeEngineHasTaps = false
    /// The topology the last sync laid down and the plan it gave: an equal topology reuses the plan
    /// (the engine is pushed all the same, @see syncBridge).
    @PerceptionIgnored var bridgeLastTopology: (nodes: [BridgeScope.Node], routes: [BridgeScope.Route],
                                                 plan: BridgeScope.Plan)? = nil

    var mainStemID: UUID { stems.first?.id ?? UUID() }
    /// The Main's colour (stems[0] is the Main): the tint of the Inputs tab's strips, which follows a change of it.
    var mainStemColor: Color { stems.first?.color ?? ObjekatPalette.stem(0) }

    // MARK: - Solo at the clip level (see EditViewModel+Solo)
    //
    // Session state (not persisted, outside undo, like the bus mute): the engine having no
    // notion of solo, it is emulated by pushing -96 dB onto the inaudible leaves.

    /// The objects soloed "one by one" (a confirmed "solo on" attribute).
    var soloedIDs: Set<UUID> = []
    /// The stems soloed wholesale (the s + N shortcut, combinable).
    var soloedStemIDs: Set<UUID> = []
    /// The roots of the TEMPORARY solo, tied to the "s" key being HELD; nil otherwise.
    var tempSoloRoots: Set<UUID>? = nil
    /// The stems of that temporary layer (S held, then N): lifted with it.
    var tempSoloStemIDs: Set<UUID> = []
    /// True while the temporary solo is armed: drives its HUD, which invites you to release "s" to
    /// go back to normal listening. Invariant: `tempSoloRoots != nil ⟺ heldSoloActive` — the two
    /// are set and cleared together, everywhere (@see EditViewModel+Solo's header comment).
    var heldSoloActive: Bool = false
    /// True while "s" is physically held down (set/lifted by the keyboard monitor). Opens the
    /// "click = enter/leave the listening" mode in the timeline — independent of `heldSoloActive`,
    /// which assumes a layer already armed (hence a selection at the moment of the "s").
    var soloKeyHeld: Bool = false
    /// The cached set of the objects currently audible (leaves + ancestor groups) — drives the
    /// dimming. Rebuilt by `refreshSolo` (EditViewModel+Solo) at every change of solo.
    var soloAudibleObjectIDs: Set<UUID> = []
    /// Up while an export reads the project: its file ignores the solo. @see liftSoloForExport
    @PerceptionIgnored var soloLiftedForExport = false
    #if DEBUG
    /// Tests only (`debug.export_keeps_solo`): what the solo makes heard is read back from a file.
    @PerceptionIgnored var exportsKeepSolo = false
    #endif
    /// The listening state frozen into values (solo + bus mutes), the single source of the silence rule.
    /// Rebuilt by `refreshAudibility` (EditViewModel+Audibility); readable from a context
    /// not MainActor-isolated, which a call to the view model would not be.
    var audibility = AudibilitySnapshot() {
        // The picture follows the listening like a sound does (solo, stem mute, mute): the index of the
        // pictures (@see `videoObjectIndex`) is rebuilt on the next read, and the preview is told.
        didSet {
            videoObjectIndexCache = nil
            videoAudibilityRevision &+= 1
        }
    }
    /// Bumped each time `audibility` is replaced: what the preview's 10 Hz watch compares, beside
    /// `itemsWriteCount`, to know the picture index must be carried across again.
    @PerceptionIgnored var videoAudibilityRevision = 0
    /// Where the picture preview receives the index of a fade BEING DRAGGED (@see `previewFade`): installed
    /// by `VideoPreviewController` while its window is open, nil otherwise. The revision above, bumped by
    /// `endFadePreview`, makes the controller carry the model's own index across again.
    @PerceptionIgnored var videoFadePreviewSink: ((VideoObjectIndex) -> Void)? = nil

    /// The volume whose movies must be let go of, or read again: they are leaving with it, or back
    /// (@see EditViewModel+VolumeEject). Installed by `VideoPreviewController`.
    @PerceptionIgnored var videoFilesHook: ((String) -> Void)? = nil

    var engine: OBJEngineCore? = nil {
        didSet {
            guard engine != nil else { return }
            loadCachedPlugins()
            engine?.setTempo(tempo)
            engine?.setTimeSig(timeSigNumerator, denominator: timeSigDenominator)
            // INC 2: declares the Main bus as the FX chain host (master) for the new session.
            engine?.setMasterStemKey(mainStemID.uuidString)
            engine?.onEditorVisibilityChanged = { [weak self] key, isOpen in
                let id = UUID(uuidString: key)
                DispatchQueue.main.async {
                    guard let self else { return }
                    if isOpen { self.openEditorPluginID = id; if let id { self.placeTiledEditor(id); self.lockedEditorDidAppear(id); if self.pluginHands[id] != nil { self.beginPluginParamTouchWatch(id) } } }
                    else if self.openEditorPluginID == id { self.openEditorPluginID = nil }
                    // An editor window that closes by itself (the ✕ button) goes back through
                    // no Swift call: it is here, and nowhere else, that the parameter-touch
                    // listening is given back (@see EditViewModel+AutomationTargets).
                    if let id, !isOpen { self.endPluginParamTouchWatch(id); self.editorDidClose(plugin: id) }
                }
            }
            // A setting the host cannot see, made in one member of an FX link and now laid on the
            // others (@see OBJEngineCore `syncLinkedStateFrom:force:`): the project changed with
            // no gesture of the model to say so. The states themselves are read live at every
            // snapshot and save, so the flag is all there is to set.
            // The Sidechain strip under a native editor: asked for when its window is created, the
            // instance being loaded by then (which is what `pluginCanSidechain` needs).
            // The preset menu at the right of a native editor's title bar (@see PluginPresetMenu).
            engine?.setPluginEditorTitleAccessoryProvider { [weak self] key in
                MainActor.assumeIsolated {
                    guard let self, let plugin = UUID(uuidString: key),
                          self.nativeEditorHosts[plugin] != nil else { return nil }
                    return PluginPresetMenu.titleBarView(viewModel: self, plugin: plugin)
                }
            }
            wireEditorFrameMemory()
            engine?.setPluginEditorAccessoryProvider { [weak self] key in
                MainActor.assumeIsolated {
                    guard let self, let plugin = UUID(uuidString: key),
                          let host = self.nativeEditorHosts[plugin] else { return nil }
                    // The bar under the editor, sidechain controls included (@see PluginExpertBar).
                    return self.editorBottomBandView(host: host, plugin: plugin)
                }
            }
            engine?.onPluginHand = { [weak self] key, event, parameter in
                guard let self, let id = UUID(uuidString: key), let event = PluginHandEvent(rawValue: event) else { return }
                self.pluginHandSaid(id, event, parameter: parameter)
            }
            engine?.onLinkedPluginStateSynced = { [weak self] _, _ in
                DispatchQueue.main.async { self?.isDirty = true }
            }
            // A knob turned in the native GUI of an AU/VST does not cross the model: this is the
            // only path by which it becomes its object's "automation to come" row.
            // The VALUE travels with the touch: the engine has it to hand at that instant, and
            // it is the only way of showing it live without questioning the plugin on every
            // render frame (@see pluginParamValues).
            engine?.onPluginParamTouched = { [weak self] key, paramID, value in
                guard let pluginKey = UUID(uuidString: key) else { return }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.pluginParamValues[.plugin(pluginKey: pluginKey, paramID: paramID)] =
                        value.clamped(to: 0...1)
                    self.recordPluginParamTouch(pluginKey: pluginKey, paramID: paramID)
                    self.notePresetParamTouched(pluginKey)
                }
            }
        }
    }

    /// The plugin whose editor is currently open (a native one through the engine, or a built-in through
    /// its own NSWindow). Drives the link overlay in the timeline (lines + highlighting).
    var openEditorPluginID: UUID? = nil

    /// The editor windows open for Tracktion built-in plugins, by plugin id.
    /// The counterpart of `_editorWindows` on the JUCE side (@see openBuiltInPluginEditor).
    var builtInEditorWindows: [UUID: BuiltInPluginEditorWindowController] = [:]

    /// The editors put away by the F + Esc chord (@see togglePluginEditorsVisibility): the native
    /// ones by key (their `ObjectPlugin.id` string), the built-in ones by plugin id. Both are still OPEN,
    /// only off the screen. Empty = nothing is hidden by the chord.
    @PerceptionIgnored var chordHiddenNativeEditors: [String] = []
    @PerceptionIgnored var chordHiddenBuiltInEditors: [UUID] = []

    /// The placement under way of several editors opened TOGETHER (a double click on a multiple
    /// selection), native and built-in alike. Each window is laid as it appears — a native one only
    /// exists once its instance is loaded, so its size is not known before. nil = no batch: a
    /// single editor opens where it always did (@see openPluginEditors).
    @PerceptionIgnored var editorTiling: EditorTiling? = nil

    /// Where each plugin editor window was when it last closed: the TOP-LEFT corner, in screen
    /// coordinates. Outside observation (nothing draws it) and outside the document (it is the
    /// working session's layout, not the project's), gone with the process. @see EditViewModel+EditorFrames.
    @PerceptionIgnored var editorTopLefts: [UUID: CGPoint] = [:]

    /// The LOCKED editor windows (format 52), by plugin / ARA source / image effect id: where each one lives.
    /// Outside the undo. @see EditViewModel+EditorLocks.
    var editorLocks: [UUID: EditorWindowLock] = [:]
    /// The audio settings locked to this project (@see EditViewModel+AudioLocks).
    var audioLocks = AudioLocks()
    /// The locked editors that count as open although no window says so: closed by a tab switch, or read
    /// open in the file and not back yet (never back with `--headless`).
    @PerceptionIgnored var lockedEditorsHeldOpen: Set<UUID> = []
    /// Where the app itself just laid a locked window: that move is not the hand's.
    @PerceptionIgnored var editorPlacedTopLefts: [UUID: CGPoint] = [:]
    /// The locked editors reopening with the project: they must not take the keyboard from the timeline.
    @PerceptionIgnored var lockedEditorsReopening: Set<UUID> = []
    /// The screen each editor was asked for from (a native window is born later, once its instance is loaded).
    @PerceptionIgnored var editorBirthAreas: [UUID: CGRect] = [:]
    @PerceptionIgnored var editorMoveObservers: [NSObjectProtocol] = []

    /// The names and ranges of the automatable parameters, by plugin (@see pluginParamInfos). A PURE cache:
    /// outside observation, because it fills lazily FROM the rendering — an automation
    /// band drawing a plugin parameter's row asks for its name in the middle of `body`.
    /// Observing it would have the view invalidated by its own read.
    @PerceptionIgnored var pluginParamInfoCache: [UUID: [String: PluginParamInfo]] = [:]

    /// A plugin parameter's last KNOWN value, normalised 0…1 (the model's convention,
    /// @see ParamRef.valueRange). Fed by the bridge at every touch while an editor is
    /// open, and by a one-off read when the automation band needs a value
    /// it has never seen (@see EditViewModel.automationDisplayValue).
    ///
    /// OBSERVED, unlike `pluginParamInfoCache`: it is a value that MOVES, and the "automation
    /// to come" row must follow the knob being turned. It is never written from
    /// a render — only from the bridge or an `onChange` — so no invalidation loop.
    var pluginParamValues: [ParamRef: Float] = [:]

    /// The plugins whose window is open, and what a hand is doing there (@see EditViewModel+PluginHand).
    @PerceptionIgnored var pluginHands: [UUID: PluginHandWatch] = [:]
    @PerceptionIgnored var pluginHandMonitor: Any?
    /// The last editor a hand was seen in.
    @PerceptionIgnored var lastPluginHand: UUID?

    /// What each plugin editor's title bar says about its preset (@see EditViewModel+Presets).
    /// Transient: not saved, not in the undo snapshot.
    var pluginPresetStatus: [UUID: PluginPresetStatus] = [:]
    /// Until when a plugin's parameter touches are a preset being laid, not the hand.
    @PerceptionIgnored var presetTouchQuietUntil: [UUID: Date] = [:]
    /// Bumped each time a state is laid on a plugin from outside its editor (a preset, a program):
    /// what a built-in's SwiftUI editor watches to re-read its parameters.
    var pluginStateRevision: [UUID: Int] = [:]

    /// What the CURVES of the selected objects are worth at the playback position — the value
    /// the engine is playing right now, per object then per parameter. Refreshed by the playhead
    /// tick (@see refreshLiveAutomation) and read by the inspector: an automated fader has to
    /// move before your eyes, otherwise the figure shown lies throughout the playback.
    ///
    /// Bounded to the SELECTION, the only thing the inspector shows: computing it for the whole
    /// project would cost twenty times a second what nobody is looking at.
    var liveAutomationValues: [UUID: [ParamRef: Float]] = [:]

    /// The value an automation LINE was just given by the mouse wheel, shown in the band's readout
    /// while the hand is wheeling (the wheel has no pointer movement to hang a hover readout on).
    /// Kept until the pointer travels, leaves the band or another gesture starts — never on a
    /// timer. @see wheelShiftAutomationLine
    var automationLineWheelReadout: (objectID: UUID, param: ParamRef, value: Float)? = nil

    /// The ⌥-wheel's curvature gesture under way: the segment, the curvature it STARTED on and
    /// the knob travel since — the wheel goes through the straight-line detent from this anchor,
    /// never notch by notch (@see adjustAutomationCurvature, AutomationCurveShape.detented).
    /// `written` is the last curvature it laid: anything else found there (an undo, another
    /// gesture) re-anchors. Outside observation: nothing draws it.
    @PerceptionIgnored var automationCurveWheelAnchor: AutomationCurveWheelAnchor? = nil

    /// The PLUGIN PARAMETER curves already pushed to the engine, per object. A session memory, outside
    /// observation: it serves only to know what to ERASE when a row disappears from the model
    /// (@see pushAutomation, which explains why those targets are not swept on every
    /// push the way the fader or the sends are).
    @PerceptionIgnored var pushedPluginParams: [UUID: Set<ParamRef>] = [:]

    /// The speed curves already handed to the engine (their knot string, @see SpeedWarp), and the
    /// instant of the last hand-over: a gesture on the speed rebuilds the clip's reader, so it is
    /// throttled to ~10 Hz (@see EditViewModel+Speed).
    @PerceptionIgnored var pushedSpeedWarps: [UUID: String] = [:]
    @PerceptionIgnored var speedWarpPushTimes: [UUID: Date] = [:]
    @PerceptionIgnored var pendingSpeedWarpPushes: Set<UUID> = []
    /// True while a drag frame mutates a curve: the only time the speed hand-over is throttled.
    @PerceptionIgnored var speedWarpGestureFrame = false
    /// A band drag is under way (@see beginSpeedGesture): each frame of it re-derives the speed
    /// from the object as it stood at the gesture's first frame, never from the previous frame.
    @PerceptionIgnored var speedGestureActive = false
    @PerceptionIgnored var speedGestureOrigins: [UUID: SoundObject] = [:]

    /// The live automation write in progress (the band's pencil, @see EditViewModel+AutomationWrite).
    /// Outside observation: it is driven at 30 Hz.
    @PerceptionIgnored var automationWrite: AutomationWriteSession? = nil

    /// The row the pencil is writing, if any — the one observed slice of the live write, read by
    /// the band to light its pencil.
    var automationWriteTarget: AutomationWriteTarget? = nil

    // MARK: - Dropping several files (banner + mode)

    /// How to lay down several files dropped at once onto the timeline.
    /// It is the ONLY choice the gesture leaves, and it bears only on the layout: the files
    /// all arrive, whatever the mode (before, only the last survived — they were all
    /// laid at the same instant on the same lane and chased one another away through `resolveOverlaps`).
    enum FileDropMode: Equatable {
        /// The default: the same starting instant, one lane each. It is the layout that preserves
        /// the time relationship of several takes of one scene (they start together).
        case stacked
        /// ⌥: a single lane, end to end in the order of the selection.
        case sequential

        var title: String { self == .stacked ? L("drop.mode.stacked") : L("drop.mode.sequential") }
        var detail: String {
            self == .stacked
                ? L("drop.mode.stacked.detail")
                : L("drop.mode.sequential.detail")
        }
    }

    /// A hovered file, as the preview knows it: its name and its duration. The duration stays
    /// `nil` for as long as it takes to read it (an asynchronous file read) — the preview rectangle then
    /// takes a waiting width rather than showing nothing.
    struct FileDropPreview: Equatable {
        var name: String
        var duration: Double?
        /// A dropped FOLDER (it becomes one group, @see FolderImport): `duration` is then its span
        /// laid out stacked, `sequentialDuration` its span laid out end to end (⌥), and `fileCount`
        /// the audio files it holds. All nil while they are being read — and they stay nil for a
        /// folder too big to be measured on the way (the rectangle keeps the waiting width).
        var isFolder = false
        var fileCount: Int? = nil
        var sequentialDuration: Double? = nil

        /// The width to draw for `mode`, nil while it is unknown.
        func duration(for mode: FileDropMode) -> Double? {
            isFolder && mode == .sequential ? sequentialDuration : duration
        }
    }

    /// The waiting width, in seconds, of a rectangle whose duration has not been read yet.
    static let fileDropPlaceholderDuration: Double = 4.0

    /// A file's place in the batch: its lane and its instant. Produced by `fileDropLayout`.
    struct FileDropSlot: Equatable, Identifiable {
        var index: Int
        var startTime: Double
        var duration: Double
        var lane: Int
        var id: Int { index }
    }

    /// The batch's layout, in the order of the selection. Shared by the real placement and by
    /// the ghost preview of the hover: the two MUST say the same thing, otherwise the drop belies
    /// what was shown a second earlier.
    static func fileDropLayout(durations: [Double], mode: FileDropMode,
                               baseLane: Int, baseStart: Double) -> [FileDropSlot] {
        var cursor = baseStart
        return durations.enumerated().map { index, duration in
            let slot: FileDropSlot
            switch mode {
            case .stacked:
                // Stacked: the same start, one lane each — the time relationship between the
                // files is preserved, as is the case for takes of one scene.
                slot = FileDropSlot(index: index, startTime: baseStart,
                                    duration: duration, lane: baseLane + index)
            case .sequential:
                // End to end: a single lane, one after another. The cursor advances by the duration
                // WANTED, not by the one that will survive `resolveOverlaps` — otherwise a clip already
                // in place would shift all the rest of the batch.
                slot = FileDropSlot(index: index, startTime: cursor,
                                    duration: duration, lane: baseLane)
            }
            cursor += duration
            return slot
        }
    }

    /// A file drag under way over the timeline (nil otherwise): feeds the explanatory banner
    /// at the bottom, the ghost preview on the lanes, and decides the layout at the drop.
    struct FileDropHint: Equatable {
        var count: Int
        var mode: FileDropMode
        /// The cursor's position in the timeline canvas — it is what lays the
        /// preview rectangles. nil until a hover update has arrived.
        var location: CGPoint? = nil
        /// The batch's files, in the order of the selection. Empty until the providers are
        /// resolved: the rectangles are then drawn at the waiting width.
        var previews: [FileDropPreview] = []
        /// The GAP between two rows the cursor is on, as "before display row B" (@see
        /// LaneInsertion.boundaryRow(pointerRow:)); nil = the cursor is on a lane, not between two.
        /// Independent of the layout mode: only the cursor decides it.
        var boundaryRow: Int? = nil
        /// What dropping HERE would do, when it inserts the files between two lanes instead of
        /// laying them on one (@see fileDropInsertionPlan). nil = the normal drop. It depends on the
        /// gap AND on how many lanes the layout takes, so it follows ⌥ as well as the cursor.
        var insertion: LaneInsertion.Plan? = nil
        /// What `insertion` was computed for: it is asked again only when this changes, not on every
        /// pixel of the cursor's travel.
        var insertionProbe: InsertionProbe? = nil
        /// Whether the drop would SNAP, as the keyboard says it NOW (the project's snap inverted by ⌘,
        /// @see FileDropModifiers.fileDropSnapOn). Part of the hint so that a ⌘ pressed or released
        /// without a mouse move rewrites it, and the ghost is drawn again on the grid or off it.
        var snapOn: Bool = true

        struct InsertionProbe: Equatable {
            var row: Int
            var laneCount: Int
        }

        /// The durations to draw: the real one as soon as it is known, the waiting one otherwise. Always
        /// `count` values, so that the rectangles appear as soon as the hover begins.
        var previewDurations: [Double] {
            (0..<max(count, 0)).map { i in
                (i < previews.count ? previews[i].duration(for: mode) : nil)
                    ?? EditViewModel.fileDropPlaceholderDuration
            }
        }
    }

    var fileDropHint: FileDropHint? = nil

    /// How many LANES a batch of `count` files takes: one each when stacked, a single one when laid
    /// end to end. A dropped folder is one entry like a file (it becomes one group on one lane).
    static func fileDropLaneCount(count: Int, mode: FileDropMode) -> Int {
        guard count > 0 else { return 0 }
        return mode == .sequential ? 1 : count
    }

    /// Brings the hint's insertion up to date with its gap, its count and its mode. Asked again only
    /// when what the plan depends on has changed (the model does not change under a hover).
    private func refreshFileDropInsertion(_ hint: inout FileDropHint) {
        guard let row = hint.boundaryRow else {
            hint.insertion = nil
            hint.insertionProbe = nil
            return
        }
        let probe = FileDropHint.InsertionProbe(
            row: row, laneCount: Self.fileDropLaneCount(count: hint.count, mode: hint.mode))
        guard hint.insertionProbe != probe else { return }
        hint.insertion = fileDropInsertionPlan(row: row, laneCount: probe.laneCount)
        hint.insertionProbe = probe
    }

    /// Reads the drop mode from the current state of the modifiers. ⌥ = end to end.
    static func fileDropMode(for flags: NSEvent.ModifierFlags) -> FileDropMode {
        flags.contains(.option) ? .sequential : .stacked
    }

    /// Reads the keyboard NOW into the hint: the drop mode (⌥) and whether the drop snaps (⌘ inverts
    /// the snap), and keeps `cmdKeyHeld` — what `effectiveSnapEnabled`, hence the ghost and the drop's
    /// snap, read — in step with it. A drag session under way (the Finder's included) starves the
    /// `flagsChanged` monitor that normally feeds it, which left ⌘ deaf during a drop.
    private func syncFileDropModifiers(_ hint: inout FileDropHint) {
        let flags = NSEvent.modifierFlags
        let cmd = flags.contains(.command)
        if cmdKeyHeld != cmd { cmdKeyHeld = cmd }   // only on a change: a write notifies the observers
        hint.mode   = Self.fileDropMode(for: flags)
        hint.snapOn = FileDropModifiers.fileDropSnapOn(snapEnabled: snapEnabled, flags: flags)
    }

    /// A probe that follows ⌥ and ⌘ during the hover. `dropUpdated` is only called on a MOUSE
    /// MOVE: without it, pressing ⌥ without moving would change nothing on screen — yet that is
    /// exactly the expected gesture (you arrive over the timeline, you read the banner, you
    /// press ⌥). An ordinary `Timer` would not do: the drag loop runs in
    /// `NSEventTrackingRunLoopMode`, where a timer in `.default` mode never fires; the
    /// resumptions of `Task.sleep`, on the other hand, go through the main queue, served in every mode.
    @PerceptionIgnored private var fileDropModifierWatch: Task<Void, Never>? = nil

    /// Opens (or updates) the banner for `count` files and arms the ⌥ tracking.
    /// `location` is the cursor's position in the canvas: it lays the ghost preview.
    ///
    /// `rulerHeight` and `laneStep` are the canvas's: they say which GAP between two rows the cursor
    /// is on (the drop then INSERTS the files there, @see LaneInsertion). Without them (0), the
    /// hint never proposes an insertion.
    func beginFileDropHint(count: Int, location: CGPoint, rulerHeight: Double = 0, laneStep: Double = 0) {
        // An update IN PLACE rather than a replacement: `dropUpdated` calls this method again on
        // every mouse move, and starting from a fresh hint would throw away the previews already
        // resolved (their durations) at every pixel travelled.
        var hint = fileDropHint ?? FileDropHint(count: count, mode: .stacked)
        hint.count    = count
        syncFileDropModifiers(&hint)
        hint.location = location
        hint.boundaryRow = laneStep > 0
            ? LaneInsertion.boundaryRow(pointerRow: (Double(location.y) - rulerHeight) / laneStep,
                                        halfBand: LaneInsertion.halfBand(laneStep: laneStep))
            : nil
        refreshFileDropInsertion(&hint)
        // Reassigned only if it changes: rewriting the same value would invalidate the view for nothing.
        if fileDropHint != hint { fileDropHint = hint }
        guard fileDropModifierWatch == nil else { return }
        fileDropModifierWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 40_000_000)
                guard let self, var h = self.fileDropHint else { return }
                let before = h
                self.syncFileDropModifiers(&h)
                // The mode changes how many lanes the batch takes, hence the insertion.
                self.refreshFileDropInsertion(&h)
                if h != before { self.fileDropHint = h }
            }
        }
    }

    /// The instant a file drop lets go at, from the cursor's time `t`: snapped (⌘ inverts the snap, @see
    /// `FileDropModifiers`) and never before zero. THE one door of the ghost, the real drop and
    /// `debug.file_drop`'s `snap`: what the preview shows is what the release lays down.
    func fileDropStart(atTime t: Double) -> Double { max(0, snappedTimePure(t)) }

    /// The mode kept for the drop under way (`stacked` by default outside a hover).
    var fileDropMode: FileDropMode { fileDropHint?.mode ?? .stacked }

    /// True once per hover only. Resolving the previews costs one file read
    /// per element: it is armed on entry, not on every mouse move.
    @PerceptionIgnored private var fileDropPreviewClaimed = false

    func claimFileDropPreviewLoad() -> Bool {
        guard !fileDropPreviewClaimed else { return false }
        fileDropPreviewClaimed = true
        return true
    }

    /// Fills in the names and durations of the hovered files (ignored if the hover has ended in the
    /// meantime — the rectangles no longer have any reason to be).
    func setFileDropPreviews(_ previews: [FileDropPreview]) {
        guard fileDropHint != nil else { return }
        fileDropHint?.previews = previews
    }

    /// Closes the banner and disarms the tracking (leaving the hover, the drop done, or a cancel).
    func endFileDropHint() {
        fileDropModifierWatch?.cancel()
        fileDropModifierWatch = nil
        fileDropPreviewClaimed = false
        fileDropHint = nil
        // The drag session swallowed the modifier changes made during it: a ⌘ released mid-drag would
        // stay "held" for good. Back to what the keyboard says now (the monitor takes over from here).
        let flags = NSEvent.modifierFlags
        if cmdKeyHeld != flags.contains(.command) { cmdKeyHeld = flags.contains(.command) }
        if optKeyHeld != flags.contains(.option) { optKeyHeld = flags.contains(.option) }
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var timeSelection: TimeSelection? = nil {
        // THE ONE HOOK that keeps the automation band in step. An automation row IS a display lane
        // (@see EditViewModel+AutomationZone), so the timeline's own selection reaches it — and
        // every way it can move, from a traced zone to ↑ / ↓ to an undo, passes through here.
        // Written as a `didSet` rather than called from each of those: one of them would be
        // forgotten, and the symptom is points staying lit under a frame that has left them.
        didSet {
            // Any write that is not the ruler's own drops the ruler origin (@see
            // `timeSelectionFromRuler`): the timeline's rubber band, ⇧-click, ↑ / ↓, an undo, a
            // load, a tab switch, Esc and the API all pass through here.
            if !rulerWriteInProgress { timeSelectionFromRuler = false }
            if timeSelection != nil { syncAutomationSelectionToTimeSelection() }
            if timeSelection != nil && selectedMarkerLaneID != nil { selectedMarkerLaneID = nil }
        }
    }

    /// True when the current `timeSelection` was traced by a drag in the time RULER (the
    /// all-lanes selection), which is the only one the ruler header draws as a band. Transient:
    /// not saved, not in the undo snapshot. Reset by `timeSelection`'s `didSet` on every write
    /// that is not the ruler's own — so ↑ / ↓ on a ruler selection, which writes the property,
    /// hands it back to the timeline (the simplest rule: only the ruler's own writes keep it).
    private(set) var timeSelectionFromRuler: Bool = false
    private var rulerWriteInProgress: Bool = false

    /// The ruler drag's way of writing the selection: the only door that sets the ruler origin.
    /// `nil` clears the selection (and the origin with it).
    ///
    /// It lets go of the selected MARKS (markers, regions, comments), always — whether the range
    /// encloses an object or not. Before, they went only when an enclosed object got selected
    /// (through `selectedIDs`' didSet), so a range over nothing left a marker selected beside it
    /// and ⌫ / ⌥⌫ took the marker instead of the passage. The ruler's plain click does the same
    /// (@see TimelineView.moveCursorFromRuler).
    func setTimeSelectionFromRuler(_ selection: TimeSelection?) {
        if !selectedAnnotations.isEmpty { selectedAnnotations = [] }
        rulerWriteInProgress = true
        timeSelection = selection
        rulerWriteInProgress = false
        timeSelectionFromRuler = selection != nil
    }

    /// The span the ruler header draws as a band, or nil (a selection not traced in the ruler).
    var rulerBandRange: ClosedRange<Double>? {
        timeSelectionFromRuler ? timeSelection?.timeRange : nil
    }

    /// The loop is the user's intent; the engine follows through `loopRelay` (set by `ObjekatSession.start`, so that it
    /// works headless too, where no view's `.onChange` exists). A drag of a ruler marker (`loopRegionDragging`) is
    /// applied to the engine once, on release, while recording (@see `ObjekatSession.loopRegionChanged`).
    var loopModeEnabled: Bool = false {
        didSet { if loopModeEnabled != oldValue { loopRelay?(.mode) } }
    }
    var loopRegion: ClosedRange<Double>? = nil {
        didSet { if loopRegion != oldValue { loopRelay?(.region) } }
    }
    enum LoopChange { case mode, region }
    @PerceptionIgnored var loopRelay: ((LoopChange) -> Void)? = nil
    @PerceptionIgnored var loopRegionDragging = false

    /// The hand let go of a loop marker: what the drag held back goes to the engine.
    func endLoopRegionDrag() {
        guard loopRegionDragging else { return }
        loopRegionDragging = false
        loopRelay?(.region)
    }

    /// The time the selected objects AND comments cover (a comment loops like an object, 11 December 2026);
    /// nil for nothing selected or a span of no length. A RECURSIVE search: the selection may bear on a clip,
    /// a group or a comment nested inside a group (their startTimes are absolute at any depth).
    func selectionTimeSpan() -> ClosedRange<Double>? {
        var spans = selectedIDs.compactMap { find(id: $0) }.map { ($0.startTime, $0.startTime + $0.duration) }
        spans += selectedCommentIDs.compactMap { commentLocation(id: $0)?.comment }
            .map { ($0.startTime, $0.startTime + $0.duration) }
        guard let lo = spans.map(\.0).min(), let hi = spans.map(\.1).max(), hi > lo else { return nil }
        return lo...hi
    }

    func toggleLoopMode() {
        if loopModeEnabled { loopModeEnabled = false; return }
        if let ts = timeSelection {
            loopRegion = ts.timeRange
        } else if let span = selectionTimeSpan() {
            loopRegion = span
        }
        guard loopRegion != nil else { return }
        loopModeEnabled = true
    }

    /// ⌘L: sets the TRANSPORT's loop region on the selection and arms the loop. Not a
    /// toggle — the gesture is "loop THAT", and doing it again on another selection must
    /// move the region again, not turn the loop off (that is the transport bar's
    /// button, `toggleLoopMode`). With nothing selected, it leaves everything as it is.
    func setLoopRegionFromSelection() {
        var region: ClosedRange<Double>? = nil
        if let ts = timeSelection {
            region = ts.timeRange
        } else {
            region = selectionTimeSpan()
        }
        guard let region else { return }
        loopRegion = region
        loopModeEnabled = true
    }

    // MARK: - Export (the File ▸ Export… window)
    //
    // The render runs on the engine's own thread and the app stays usable. What follows is only
    // the visible state — the settings being edited, the live job, the progress timer, the peaks
    // of what is being made and the listening laid over them. The machinery is in
    // EditViewModel+Export.

    /// The export window open (a modal sheet of ContentView).
    var exportPanelPresented: Bool = false
    /// The settings being edited in the window, remade at every opening
    /// (`makeExportSettings`) from the project and the last format choices kept.
    var exportSettings = ExportSettings()
    /// The export under way, or finished a short while ago (the progress banner shows it for a few
    /// seconds before it disappears). nil = nothing to show.
    var exportJob: ExportJob? = nil
    /// The REGIONS export under way (one render per region), or finished a short while ago with its
    /// per-region results. nil for every other scope. Cleared with `exportJob`.
    /// Groups folded by a double click WHILE their automation band was open: reopening one gives the
    /// band back (@see toggleGroupExpansion). Transient on purpose — a view habit, not content: not
    /// saved, not in the undo snapshot (folding pushes no undo point either), emptied on a load and
    /// a tab switch (both go through `resetTransientSessionState`), dropped by any explicit band
    /// choice (`setAutomationOpen`) or other fold. A stale id is harmless: it only acts on an unfold.
    var groupsFoldedFromAutomation: Set<UUID> = []
    /// @see EditViewModel+ExportRegions
    var exportBatch: ExportBatch? = nil
    /// The picture of the VIDEO being rendered from a frozen copy (a queue element, a regions batch in the background).
    @PerceptionIgnored var frozenExportPictures: VideoExportSource? = nil
    /// The EXPORT QUEUE (@see EditViewModel+ExportQueue): exports prepared now, each from a copy of its
    /// project FROZEN at the moment it was added, rendered one after the other. It lives on the view-model,
    /// not in a document: it outlives tab switches, and it is never saved — a relaunch starts empty.
    var exportQueue = ExportQueue<ExportQueuePayload>()
    /// The queue's last summary (the failures told once, when it emptied), kept for `export.queue.list`
    /// until the next element is added.
    var exportQueueSummary: String? = nil
    /// Why the last render of the queue was refused before it started (no job exists to carry it).
    @PerceptionIgnored var exportQueueRefusal: String? = nil
    /// A pump of the queue is already posted.
    @PerceptionIgnored var exportQueuePumpScheduled = false
    /// The regions the export panel has UNTICKED. Stored as the exception and not as the selection:
    /// a region laid after the panel was first opened is ticked by default (nobody has said no to
    /// it), and "all selected the first time" needs no initialisation. LIVE state, the one the
    /// panel reads and writes: it is written into the project file (`exportPrefs.deselectedRegions`,
    /// filtered on the regions that still exist) and read back at every load — which first empties
    /// it, then gives it the stored ids that still name a region.
    var exportRegionsDeselected: Set<UUID> = []
    /// The last settings of the export window for THIS project (format 41, @see ExportProjectPrefs),
    /// the folder absolute. The ticked boxes are NOT kept here but merged from the live
    /// `exportRegionsDeselected` when the document is built. NO isDirty and NO undo, like the
    /// viewport and `canvasSettings`: how the window was left is not an edit of the sound.
    var exportProjectPrefs: ExportProjectPrefs? = nil
    /// The peaks of the render in progress, min/max interleaved, one pair per bucket already
    /// filled — so its LENGTH says how far the render has got. Read from the engine's tap by the
    /// same timer that reads the progress. @see OBJEngineCore `exportPeaks`, ExportWaveformView.
    var exportPeaks: [Float] = []
    /// The loudness (BS.1770-4 / EBU R128) of the render in progress, built up from the 100 ms
    /// sub-blocks the engine's tap has measured so far — momentary, short-term and integrated
    /// curves, loudness range, true peak. Read INCREMENTALLY by the same timer as the peaks.
    /// @see EditViewModel+Export `readExportLoudness`, LoudnessAnalysis.
    var exportLoudness = LoudnessAnalysis()
    /// Listening to the file while it is being written. @see ExportAudition.
    let exportAudition = ExportAudition()
    /// The timer reading the engine's progress during the render phase.
    @PerceptionIgnored var exportProgressTimer: Timer? = nil
    /// The cancel flag consulted by the MP3 encoder, which runs on a background queue: it cannot
    /// read the view-model's state (isolated to the main actor), hence this locked box.
    @PerceptionIgnored var exportCancelFlag: ExportCancelFlag? = nil
    /// The deferred clearing of the banner after an export has finished.
    @PerceptionIgnored var exportStatusClearWork: DispatchWorkItem? = nil

    /// The time range the timeline must REVEAL (zoom + scroll to show it in
    /// full), laid down by the export window when the I/O markers are set. The TimelineView
    /// applies it then sets it back to nil — the same protocol as `pendingViewRestore`.
    var pendingRangeReveal: ClosedRange<Double>? = nil
    /// A NEW project: the timeline frames exactly its first `newProjectSpan` seconds, from the
    /// start, whatever zoom and scroll the previous project left behind. Applied by the view,
    /// then set back to false — the same protocol as `pendingViewRestore`.
    var pendingNewProjectFrame: Bool = false
    /// What a new project shows, and the length its timeline starts at.
    static let newProjectSpan: Double = 60
    /// The numerical floor of the horizontal zoom, and nothing more: it is NOT the zoom-out limit
    /// (that one is the session's own length, @see TimelineView.minZoom) — it only keeps a
    /// division from meeting zero, on an absurdly long session or a window not laid out yet.
    /// It used to be 1 px/s, which capped the view at ~10 min on a 600 px window whatever the
    /// session lasted. Every door that writes a zoom reads THIS one.
    static let minPixelsPerSecond: Double = 1e-4

    /// The DISPLAY row the timeline must bring into view: the caret or the time selection has just
    /// walked onto it under ↑ / ↓ (@see stepCaretLane, stepTimeSelectionLanes), and a point of
    /// insertion pushed out of the window is a point one has lost sight of. The TimelineView
    /// scrolls the LEAST it takes and sets it back to nil — the same protocol as
    /// `pendingRangeReveal`.
    var pendingLaneReveal: Int? = nil

    /// The sound list asking the timeline to show a selection (@see `revealInTimeline`). Same
    /// protocol as `pendingLaneReveal`: the view applies it and sets it back to nil.
    var timelineRevealRequest: TimelineRevealRequest? = nil
    @PerceptionIgnored var timelineRevealSerial = 0
    /// Bumped by every EXPLICIT selection of a single object (`select`, `selectIDs`), wherever it
    /// comes from. The sound list observes `(row, token)`, not the row alone: clicking again the
    /// object that is already the only one selected changes nothing in `selectedIDs`, and a list
    /// scrolled away by hand in the meantime would never come back to it.
    var listRevealToken = 0

    /// A request to STOP playback issued by the model: an export in direct render takes the Edit
    /// out of the device manager for the length of the render, and the view's transport state (which lives in
    /// ContentView) has to know, otherwise the button stays on "stop" and the playhead freezes
    /// while claiming to play. The view applies it then sets it back to false — the same protocol as
    /// `pendingRangeReveal`.
    var pendingPlaybackStop: Bool = false

    var filterText: String = ""
    var pixelsPerSecond: Double = 100
    var blockHeight: Double = 121.5
    var waveformDisplayDB: Double = 0

    // MARK: - The timeline's visible area (persisted with the project)
    //
    // The scroll position lives in the TimelineView (ScrollPosition); it is copied here
    // at every change so that it can be saved. `@PerceptionIgnored`: a plain scroll
    // must invalidate no view.

    @PerceptionIgnored var viewScrollX: Double = 0
    @PerceptionIgnored var viewScrollY: Double = 0

    /// The view to restore after loading a project — the TimelineView observes it, applies the
    /// scroll then sets it back to nil. nil = nothing to restore.
    var pendingViewRestore: ViewportState? = nil

    /// Incremented when `items` has just been REPLACED wholesale (a new project, an opening) and not
    /// simply edited. The TimelineView uses it to rearm the length of its canvas on the
    /// real content: without this signal, a short project opened after a long one kept the length of the
    /// previous one (the "sticky" mechanism that protects editing gestures has no reason to
    /// apply from one project to another). Neither `projectURL` nor `items` is enough: the URL changes
    /// before the content is in place, and a project can be reopened on the same URL.
    var projectLoadToken: Int = 0

    // MARK: - The left panel (persisted with the project)
    //
    // Its width and its active tab. A plain stored pair, NOT a project edit: nothing here marks the project
    // modified (it is the viewport's own doctrine), and the width is written by the divider's drag and read
    // by the panel's fixed-width column — a split view used to keep it to itself, where nothing could read
    // or save it (@see Shared/LeftPanelLayout).

    var leftPanelWidth: Double = LeftPanelLayout.resolved(
        saved: nil, appWidth: ObjekatPreferences.shared.leftPanelWidth).width
    var leftPanelTab: LeftPanelTabID = LeftPanelLayout.defaultTab

    /// The selection a tab switch has just put back. Selecting an object brings the inspector forward, which
    /// must not happen for a selection that merely RETURNS with its document: the tab the panel was left on
    /// is the one that comes back. Compared and consumed by the view's `onChange` on `selectedIDs`, like the
    /// list's own selection (@see ContentView.listMadeSelection) — equal to the current selection when
    /// nothing changed, so it cannot go stale.
    @PerceptionIgnored var selectionRestoredByTabSwitch: Set<UUID>? = nil

    /// Counts the clicks that ask for the inspector to come forward even though the SELECTION did not change.
    /// The panel brings the "Object" tab forward when the selection becomes a new, non-empty set
    /// (@see ContentView) — which a click on an object inside a time selection that already enclosed it
    /// does not: the range had selected it, the click selects the same set, nothing changes and the panel
    /// stays on whatever tab it was left on. The click bumps this instead, and the view reacts to it.
    var inspectorRequests: Int = 0

    /// The click on an object (a body click) while a time selection existed asks to see that object.
    func requestInspector() { inspectorRequests &+= 1 }

    /// The object the inspector shows while NOTHING is selected: the one a click on the TIME half of
    /// its block was aimed at. That click keeps its own meaning (the caret, the range gone, the head
    /// moved, the selection empty) and merely names the object it landed on, so the inspector can show
    /// it without the object being selected — ⌫, ⌘C, ⌘X, ⌘D, ⌘V and ↑ / ↓ stay the caret's.
    ///
    /// It is a RESIDUE of a click, never a second selection: any non-empty selection erases it
    /// (`selectedIDs.didSet`), so does a click in an empty lane (`clearSelection`), a project change
    /// (`performTeardown`, `parkProject`, a new project) and the object leaving the model
    /// (`scheduleInspectedPrune`, which `items.didSet` arms). Only the click on the time half sets it
    /// (`handleLaneClick`), and what READS it is `inspectorTargetIDs` — ONE door, never this field.
    var inspectedID: UUID? = nil

    /// Armed by `items.didSet` while an object is inspected; one pass per run-loop turn.
    @PerceptionIgnored var inspectedPrunePending = false

    /// A snapshot of the left panel, written into the project document.
    var currentLeftPanel: LeftPanelState { LeftPanelState(width: leftPanelWidth, tab: leftPanelTab) }

    /// Puts a (resolved) state on the panel — a load, a tab switch, a new project. Never marks the project
    /// modified.
    func applyLeftPanel(_ state: LeftPanelState) {
        if leftPanelWidth != state.width { leftPanelWidth = state.width }
        if leftPanelTab != state.tab { leftPanelTab = state.tab }
    }

    /// A snapshot of the current view, written into the project document.
    var currentViewport: ViewportState {
        ViewportState(pixelsPerSecond: pixelsPerSecond, blockHeight: blockHeight,
                      scrollX: viewScrollX, scrollY: viewScrollY)
    }

    /// True during an `applySnapshot` (undo/redo) or the application of a project document:
    /// the tempo and time signature are then RESTORED data, not user actions.
    /// They are pushed to the engine WITH NO remap (the restored model is already the authority on the positions)
    /// and without marking the project modified.
    @PerceptionIgnored var isRestoringTransport = false

    /// Changes the tempo as a user ACTION: undoable (the snapshot captures the old
    /// tempo, since `pushUndo` precedes the write) and marks the project modified. Every
    /// UI entry point (the BPM field, the ↑/↓ arrows) goes through here; writing to
    /// `tempo` directly stays reserved for loading and for restoring a snapshot.
    /// `continuing`: the next value of a gesture that already laid its undo point (@see TempoScrub).
    func applyTempo(_ bpm: Double, continuing: Bool = false) {
        let clamped = TempoText.rounded(max(20, min(300, bpm)))
        guard clamped != tempo else { return }
        if !continuing { pushUndo() }
        // The loop follows the tempo in bars: ⌘Z gives it back with the rest (M-AUD-05).
        if gridMode == .bpm { noteLoopInUndo() }
        tempo = clamped
    }

    /// The tempo under a hand that drags or wheels over its figure. One undo step for the whole gesture.
    func scrubTempo(_ scrub: inout TempoScrub, travel: Double, fine: Bool) {
        guard let value = scrub.value(travel: travel, fine: fine) else { return }
        let before = tempo
        applyTempo(value, continuing: scrub.moved)
        if tempo != before { scrub.moved = true }
    }

    /// The same for the time signature (undoable + marks it modified).
    func applyTimeSig(numerator: Int, denominator: Int) {
        guard numerator != timeSigNumerator || denominator != timeSigDenominator else { return }
        pushUndo()
        timeSigNumerator   = numerator
        timeSigDenominator = denominator
    }

    /// The pictures' index carries the musical grid (@see VideoMosh.Reset): rebuilt, and the preview told.
    private func videoGridDidChange() {
        videoObjectIndexCache = nil
        videoAudibilityRevision &+= 1
    }

    var tempo: Double = 120.0 {
        didSet {
            guard tempo != oldValue else { return }
            videoGridDidChange()
            // A restoration (undo / opening a project): no remap, no "modified".
            guard !isRestoringTransport else {
                engine?.setTempo(tempo, remap: false)
                return
            }
            isDirty = true
            let remap = gridMode == .bpm
            engine?.setTempo(tempo, remap: remap)
            guard remap else {
                recountMidiBeats(by: tempo / oldValue)
                return
            }
            let ratio = oldValue / tempo
            if let lr = loopRegion, ratio.isFinite, ratio > 0, ratio != 1.0 {
                loopRegion = (lr.lowerBound * ratio)...(lr.upperBound * ratio)
            }
            if let ts = timeSelection, ratio.isFinite, ratio > 0, ratio != 1.0 {
                let lo = ts.timeRange.lowerBound * ratio
                let hi = ts.timeRange.upperBound * ratio
                if hi > lo { timeSelection = TimeSelection(timeRange: lo...hi, lanes: ts.lanes) }
            }
            resyncPositionsFromTracktion(remapRatio: ratio)
        }
    }
    var timeSigNumerator: Int = 4 {
        didSet {
            engine?.setTimeSig(timeSigNumerator, denominator: timeSigDenominator)
            if timeSigNumerator != oldValue && !isRestoringTransport { isDirty = true }
            if timeSigNumerator != oldValue { videoGridDidChange() }
        }
    }
    var timeSigDenominator: Int = 4 {
        didSet {
            engine?.setTimeSig(timeSigNumerator, denominator: timeSigDenominator)
            if timeSigDenominator != oldValue && !isRestoringTransport { isDirty = true }
        }
    }

    @PerceptionIgnored var applyHorizontalZoom: ((Double) -> Void)?
    /// Scrolls the timeline sideways by a fraction of the viewport (+ right, − left): the `nav.scroll*` actions. nil with no view.
    @PerceptionIgnored var scrollHorizontallyByViewport: ((Double) -> Void)?
    @PerceptionIgnored var applyVerticalZoom: ((Double) -> Void)?
    @PerceptionIgnored var beginHorizontalZoomDrag: (() -> Void)?
    @PerceptionIgnored var endHorizontalZoomDrag: (() -> Void)?
    @PerceptionIgnored var beginVerticalZoomDrag: (() -> Void)?
    @PerceptionIgnored var endVerticalZoomDrag: (() -> Void)?
    /// The vertical lane snap's current state, read by `view.state.vsnap`. nil with no interface
    /// or before the timeline has appeared (@see VerticalSnapProbe).
    @PerceptionIgnored var verticalSnapProbe: (() -> VerticalSnapProbe)?
    /// The horizontal zoom's current bounds, read by `view.state.min_pps` / `max_pps`. nil with
    /// no interface or before the timeline has appeared.
    @PerceptionIgnored var zoomBoundsProbe: (() -> (min: Double, max: Double))?
    /// What the timeline's hover has resolved, read by `view.state.hover`. nil with no interface
    /// or before the timeline has appeared (@see TimelineHoverProbe).
    @PerceptionIgnored var hoverProbe: (() -> TimelineHoverProbe)?

    /// Asks the timeline to compute the waveforms of these files now, whether or not their
    /// blocks are on screen. The ONLY door a script has onto the peaks: `ensureWaveformsLoaded`
    /// is driven by what the Canvas draws, so nothing headless — and nothing that is merely
    /// scrolled elsewhere — would ever trigger it. nil when there is no interface (@see
    /// `waveform.preload`, whose `available: false` in `--headless` is the guard that keeps
    /// a script from measuring an empty cache and concluding there is nothing to fix).
    @PerceptionIgnored var preloadWaveforms: (([String]) -> Void)?

    /// Forgets the waveform of these files (peaks, overview levels, decoded regions, the `.wfc`)
    /// and reads them again — the view side of a source file rewritten on disk. Same shape and
    /// same reason as `preloadWaveforms`: the cache lives in the timeline view (absent in
    /// `--headless`), so the view model reaches it through a closure. nil with no interface.
    /// @see EditViewModel+ChangedFiles
    @PerceptionIgnored var invalidateWaveforms: (([String]) -> Void)?
    /// The identity (size + mtime) each path had when the memory waveform cache decoded it, for
    /// the paths it holds — what this PROCESS has already read, whatever document it was for.
    /// nil with no interface. @see EditViewModel+ChangedFiles
    @PerceptionIgnored var waveformStamps: (([String]) -> [String: SourceFileIdentity])?

    /// True while the transport is RUNNING (set by `ObjekatSession.isPlaying`'s `didSet`). A source
    /// file that changed under a playing engine is reloaded at the stop, not under the hand that
    /// is listening. Paused is not running: the engine is stopped. OBSERVED (20 October 2026): a view that
    /// greys a control while playing (a card's Channels menu, @see channelMenuState) must be told of the stop,
    /// otherwise it keeps the menu it built during playback, greyed for ever. Written only when it changes.
    var isTransportRunning = false

    /// Everything the file-change detection remembers (@see EditViewModel+ChangedFiles). One
    /// reference so the stored state stays in one place — an extension cannot carry any — and
    /// invisible to the observation: no view draws it.
    @PerceptionIgnored let fileChanges = FileChangeTracker()


    var clipboard: ClipboardContent? = nil
    /// A clipboard dedicated to MIDI notes (independent of `clipboard`, which carries clips/groups).
    /// See EditViewModel+MIDINotes.
    var midiNotesClipboard: MidiNotesClipboard? = nil
    /// The visible pitch window (the bottom pitch) of each piano roll, by MIDI clip id. nil ⇒
    /// the default window (C3=48 → C5). Adjusted by the octave shift so as to "follow" the notes.
    /// Pure UI, not persisted (reopening the project starts again from the default window).
    var pianoRollBasePitchByClip: [UUID: Int] = [:]

    /// The height (in px) of a note row in the piano rolls, set by the zoom +/- at the bottom of the
    /// piano roll. GLOBAL (shared by every clip). Decoupled from the vertical zoom (blockHeight):
    /// ⌥R/⌥T enlarges the band → more rows visible, the height per note stays fixed.
    /// Pure UI, not persisted. See `pianoRollZoom`.
    var pianoRollRowHeight: Double = 10

    /// The per-clip "crop" mode: shows only the rows of the pitches actually present in the
    /// clip (skipping the unused pitches). The note height is unchanged. Pure UI, not persisted.
    var pianoRollCropByClip: [UUID: Bool] = [:]
    /// The scroll offset (an index into the sorted list of the pitches in use) in crop mode, per
    /// clip. Driven by oct +/- when crop is active. Bounded on reading. Pure UI, not persisted.
    var pianoRollCropOffsetByClip: [UUID: Int] = [:]
    /// The expression each piano roll shows under its notes (`MidiExpressionKind.code`; "" = hidden; absent = the first the
    /// clip holds). Pure UI, not persisted. @see `shownMidiExpression`.
    var midiExpressionShownByClip: [UUID: String] = [:]
    /// The pencil of the expression bands: a drag draws instead of selecting. Global, not persisted.
    var midiExpressionPencil = false

    var seekRequest: Double? = nil
    var cursorPosition: Double = 0
    var caretLane: Int? = nil   // the display lane of the last click; nil = no caret
    /// Where a ⇧-click extends a TIME SELECTION from — the point the last plain click laid the
    /// caret at, its row AND its instant. The caret alone could not serve as the origin: it keeps
    /// the row, and its instant is the cursor, which the extension itself then moves onto the
    /// range's left edge. Held through the extensions so that a SECOND ⇧-click re-extends from the
    /// same point rather than from the range the first one made — a text selection's rule, the
    /// anchor stays and only the other end travels — which is also what lets a range be made
    /// SHORTER, something a union of the two ends can never do.
    /// Read through `timeSelectionExtendOrigin()`, which alone says when it is still to be trusted.
    var timeSelectionOrigin: (lane: Int, time: Double)? = nil

    // The clips flattened with absolute positions (for the list and certain operations)
    var allClips: [SoundObject] {
        var result: [SoundObject] = []
        func collect(_ arr: [SoundObject], laneOffset: Int) {
            for item in arr {
                switch item.kind {
                case .clip, .aux, .midiClip:
                    var abs = item
                    abs.lane += laneOffset
                    result.append(abs)
                case .group(let children, _):
                    collect(children, laneOffset: item.lane + laneOffset)
                }
            }
        }
        collect(items, laneOffset: 0)
        return result
    }

    /// Every audio file this project names — groups walked recursively, folded ones included,
    /// exactly as `allClips` already reaches them (@see `EditViewModel+MissingFiles.rescanMissingFiles`,
    /// which reads the disk by the same walk). What `waveform.preload` hands the cache, so a
    /// script can compute every peak the project will ever draw without a Canvas on screen — and,
    /// since C3, what `WaveformCache` asks before writing a `.wfc` into the CURRENT project's
    /// folder (@see `WaveformCache.referencedPaths`), which is what keeps that folder from
    /// receiving another project's peaks.
    /// CACHED: asked once per completed mipmap (a write, or a decision not to write) and once
    /// per project change, not worth walking `items` again for every one of those — invalidated
    /// wherever `laneEntries` is (@see `items.didSet` → `rebuildLaneEntries`), the same walk both
    /// caches are built from.
    private var referencedAudioPathsCache: Set<String>?
    var referencedAudioPaths: Set<String> {
        if let cached = referencedAudioPathsCache { return cached }
        // A picture's path is a MOVIE, not audio: left out (the cache would decode it as sound).
        let paths = Set(allClips.compactMap { $0.filePath.isEmpty || $0.isPicture ? nil : $0.filePath })
        referencedAudioPathsCache = paths
        return paths
    }

    /// The flattening of the objects into display rows. CACHED: rebuilt only
    /// when `items` changes (didSet), not on every access. Read in ~64 sites (including per
    /// drag/scroll frame) → the cache removes an O(N²) repeated on the main thread.
    private(set) var laneEntries: [LaneEntry] = []
    private var laneEntriesRebuildDepth = 0
    /// @see EditViewModel+LaneEntryIndex — the spatial index over `laneEntries`, built lazily by the
    /// first hit-test and DROPPED in `rebuildLaneEntries`, in the same breath as the list itself.
    @PerceptionIgnored var laneEntryIndexCache: LaneEntryIndex? = nil

    func rebuildLaneEntries() {
        laneEntriesRebuildCount &+= 1
        laneEntryIndexCache = nil
        multiSelectionCache = nil
        laneEntries = Self.buildLaneEntries(items, parentID: nil, depth: 0, displayLaneOffset: 0)
        // The total of the rows the open objects reserve: the timeline's `canvasHeight` reads it
        // some fifteen times per pass, and it used to be an `expandedSpan` sum (an `occupiedLanes`
        // sort per open group) every time. The top-level entries are the ones that carry the
        // spans already computed by the build.
        totalExtraLanes = laneEntries.reduce(0) { $1.depth == 0 ? $0 + $1.expandedSpan : $0 }
        // The open objects alone (an unfolded group, an open piano roll, an open automation band):
        // what the layers that only concern them — the piano rolls' tints, the out-of-range masks —
        // iterate, instead of filtering every entry of the timeline on each pass.
        expandedLaneEntries = laneEntries.filter { $0.expandedSpan > 0 }
        crossfadeZoneIndexCache = nil
        referencedAudioPathsCache = nil
    }

    /// The entries of `laneEntries` that reserve rows under themselves (`expandedSpan > 0`), in the
    /// same order. Rebuilt with `laneEntries` (the same funnel, so as stale as it is during a
    /// coalesced mutation, and no more). Usually a handful, whatever the project holds.
    private(set) var expandedLaneEntries: [LaneEntry] = []

    /// Σ `expandedSpan` over the TOP-LEVEL objects — what the timeline adds to its lane count for
    /// the rows open groups / piano rolls / automation bands take. Rebuilt with `laneEntries`
    /// (the same funnel, so as stale as it is during a coalesced mutation, and no more).
    private(set) var totalExtraLanes: Int = 0

    /// The name to DRAW for `item`. For everything but an unnamed group it is `item.displayName`
    /// untouched; for an unnamed group (`composedGroupName`: a sort of its children and one
    /// string per child, recursive through sub-groups) it is memoised per group id until `items`
    /// next changes. ⚠️ Only for an item TAKEN FROM `items` / `laneEntries` — the cache is keyed
    /// by id alone and a modified copy of a group would be handed the original's name.
    func displayName(of item: SoundObject) -> String {
        // A recording zone nobody named is called after its input (and follows its renaming): not
        // memoised, `recordInputs` is not `items` and nothing here would empty the cache for it.
        if item.label == nil, item.isGroup, let ref = item.recordInput { return inputName(ref) }
        if item.label == nil, item.isGroup, let ref = item.recordMidiInput { return midiInputName(ref) }
        guard item.label == nil, item.isGroup else { return item.displayName }
        if let cached = composedNameCache[item.id] { return cached }
        var name = item.displayName
        // An image made by a card is named after it, alone when the group holds nothing.
        if let source = Self.sourceCardName(item) {
            if case .group(let children, _) = item.kind, children.isEmpty { name = source } else { name += " · " + source }
        }
        composedNameCache[item.id] = name
        return name
    }

    /// Grouped mutations of `items`: a single rebuild of laneEntries at the end instead
    /// of one per write (drags AND multi-object mix settings: pan, volume, mute). ⚠️ DO NOT read `laneEntries` inside (the cache is frozen until
    /// it returns). Re-entrant (depth).
    func batchItemsMutation(_ body: () -> Void) {
        beginCoalescedItemsMutation()
        defer { endCoalescedItemsMutation() }
        body()
    }

    /// The same bounds as `batchItemsMutation`, but OPEN: indispensable when the sequence to
    /// cover is asynchronous (a batch of API commands), which a synchronous closure cannot
    /// express. Every `begin` must have its `end`, otherwise the lane cache stays
    /// frozen for good.
    func beginCoalescedItemsMutation() {
        laneEntriesRebuildDepth += 1
    }

    func endCoalescedItemsMutation() {
        laneEntriesRebuildDepth -= 1
        if laneEntriesRebuildDepth == 0 { rebuildLaneEntries() }
    }

    private static func buildLaneEntries(
        _ items: [SoundObject],
        parentID: UUID?,
        depth: Int,
        displayLaneOffset: Int,
        clip: LaneClip.Window = LaneClip.open
    ) -> [LaneEntry] {
        // The prefix sum of expandedSpan by lane → extraAbove in O(N) instead of O(N²).
        // prefixBelowLane[L] = Σ expandedSpan of the items of a lane strictly < L (identical
        // to the old `items.filter { $0.lane < item.lane }.reduce(...)`).
        // Each span is asked of its item ONCE (it is an `occupiedLanes` sort for an open group),
        // kept for the prefix sum AND for the entry that carries it.
        let spans = items.map { $0.expandedSpan }
        var spanByLane: [Int: Int] = [:]
        for (i, it) in items.enumerated() { spanByLane[it.lane, default: 0] += spans[i] }
        var prefixBelowLane: [Int: Int] = [:]
        var running = 0
        for lane in spanByLane.keys.sorted() {
            prefixBelowLane[lane] = running
            running += spanByLane[lane]!
        }

        var result: [LaneEntry] = []
        result.reserveCapacity(items.count)
        for (i, item) in items.enumerated() {
            let extraAbove = prefixBelowLane[item.lane] ?? 0
            let dl = displayLaneOffset + item.lane + extraAbove

            result.append(LaneEntry(
                displayLane: dl,
                item:        item,
                absStart:    item.startTime,
                depth:       depth,
                parentID:    parentID,
                expandedSpan: spans[i],
                clipLo:      clip.lo,
                clipHi:      clip.hi
            ))

            // `showsChildrenInline` and not `isExpanded`: a group in automation mode keeps
            // its unfolding but its band shows curves, not its children. Not emitting them
            // here removes them at a stroke from ALL the geometry — rendering, hover, tap, drag,
            // keyboard, cut — which resolves on `laneEntries`.
            if item.showsChildrenInline, case .group(let children, _) = item.kind {
                result += buildLaneEntries(
                    children,
                    parentID:          item.id,
                    depth:             depth + 1,
                    displayLaneOffset: dl + 1,
                    // The out-of-range veil is only a DIM: the part of a child sticking out of its
                    // group's window stays grabbable (hover, click, drag, trims, fades). The window is
                    // therefore NOT narrowed while `LaneClip.veilIsInert` is false — `clip` stays open
                    // all the way down. The same switch governs the comments of a group (@see
                    // PlacedComment.window).
                    clip: LaneClip.veilIsInert
                        ? LaneClip.narrowed(clip, groupStart: item.startTime,
                                            groupDuration: item.duration, infinite: item.isInfiniteBus)
                        : clip
                )
            }
        }
        // Sorted by display lane, ties kept in build order (what the stable `sorted` on the entries
        // gave). The KEYS are sorted, not the entries: a `LaneEntry` carries its whole `SoundObject`,
        // and moving those through the sort was most of a rebuild (audit perf 2026-11-16, item 4).
        let keys = result.map(\.displayLane)
        if zip(keys, keys.dropFirst()).allSatisfy({ $0 <= $1 }) { return result }
        let order = keys.indices.sorted { keys[$0] != keys[$1] ? keys[$0] < keys[$1] : $0 < $1 }
        return order.map { result[$0] }
    }

    var snapEnabled: Bool = true
    /// Time locked (the toolbar's padlock): a MOVE no longer travels in time — the drag, a carried
    /// time selection and their script doors (`debug.move_drop`, `object.move`'s `start`) keep the
    /// objects' starts, only their row changes (entering / leaving a group included). Every other
    /// gesture on time (trim, fades, cut, insert / delete time, paste) is untouched. The PROJECT's
    /// setting like the snap: saved with the file, off in a fresh project (@see ProjectDocument.timeLocked).
    var timeLocked: Bool = false
    /// The MIDI sequences the takes of a recording made through a loop look through (format 37, @see
    /// `MidiSequenceWindow`). IMMUTABLE once recorded, outside the undo (a snapshot's clip may name a sequence the
    /// live model no longer uses: it stays here until the project closes). Replaced on every load; the file keeps
    /// only the ones a clip still names (@see `projectDocument`).
    @PerceptionIgnored var midiSequences: [UUID: MidiSequence] = [:]
    /// What the script canvases keep in THIS project, by `remember` key (the spectral editor's monitoring
    /// level). Written into the project document, replaced on every load, emptied by a new project.
    var canvasSettings: [String: CanvasProjectSettings] = [:]
    /// The names and stereo pairs of the sound card's recording inputs, kept IN THE PROJECT (format 33).
    /// Outside the undo: a name or a pairing is a setting of the session, not an edit of the matter.
    /// Written through `setRecordInputs` / `editRecordInputs` (@see EditViewModel+Record), which also
    /// tell the engine which pairs to describe.
    var recordInputs = RecordInputsConfig()
    /// The control mappings of THIS project (format 40, docs/plan_midi_mapping.md): which controller key, note or CC
    /// drives which parameter, switch or action. Outside the undo — a mapping is a setting of the session, not an edit of
    /// the matter — but a change marks the project modified. Replaced on every load, emptied by a new project. Read and
    /// written through `EditViewModel+ControlMapping`.
    /// The project's OSC (format 46, @see OSCBridge): the bridge follows every change (a load, a tab, the window).
    /// The project's custom-script bindings, by script folder (format 47, @see CustomScriptBinding). Outside the undo.
    var customScriptBindings: [String: CustomScriptBinding] = [:] {
        didSet {
            guard customScriptBindings != oldValue else { return }
            recompileControlMidiSnapshot()
            CustomScripts.shared.reconcile()
        }
    }

    /// What the extensions keep in the project (M-CTL-16): their data, undone with the objects; and what the project says of
    /// each (its name, its tool, whether its panel is open), outside the undo. @see EditViewModel+ExtensionParts
    var extensionData: [String: JSONValue] = [:] { didSet { extensionDataChanged(from: oldValue) } }
    var extensionInfo: [String: JSONValue] = [:]
    /// The permanent panels open now, by folder.
    var extensionPanelSlots: [String: ExtensionPanelSlot] = [:]
    @PerceptionIgnored var extensionJobs: [String: ExtensionJob] = [:]          // token → process
    @PerceptionIgnored var extensionDataRevs: [String: Int] = [:]
    @PerceptionIgnored var extensionDataWriter: String?

    var oscSettings = OSCSettings() {
        didSet {
            guard oscSettings != oldValue else { return }
            OSCBridge.shared.apply(oscSettings)
            CustomScripts.shared.reconcile()          // an OSC binding is an input only while OSC listens
        }
    }

    var controlMappings: [ControlMapping] = [] {
        // The engine's MIDI filter must follow (@see `recompileControlMidiSnapshot`): a load, a tab restored and every
        // add / update / remove pass through here.
        didSet {
            if controlMappings != oldValue {
                controlMappingsEpoch &+= 1
                recompileControlMidiSnapshot()
            }
        }
    }
    /// Bumped whenever the mappings change: what the routing table and the activity index were built from.
    @PerceptionIgnored var controlMappingsEpoch = 0
    /// The router, its table, the activity index and the undo coalescer (@see `ControlRuntime`): session state, never saved.
    @PerceptionIgnored let controlRuntime = ControlRuntime()
    /// The 20 Hz tick that sends the mappings' values back to the controllers (@see EditViewModel+ControlFeedback).
    @PerceptionIgnored var controlFeedbackTimer: Timer? = nil
    /// Where every control event — a MIDI message the engine consumed, an injected one — is published and read
    /// (@see `ControlEventBus`). The session's, not the project's: nothing here is saved.
    let controlBus = ControlEventBus()
    /// « Consume everything that comes from a device »: the state learning will put the filter in. Session-only (never
    /// saved, dropped when a project loads); for now armed by `mapping.midi_filter {learning}` alone.
    @PerceptionIgnored var controlMidiLearning = false
    /// Mapping mode (docs/plan_midi_mapping.md, 2.11): the function waiting for a controller, the filter on sources, what the
    /// last controller did. Session-only, like `controlMidiLearning` — and what the « MIDI mapping » window shows.
    let controlLearn = ControlLearn()
    /// What the engine's filter was last told, so that an unchanged snapshot is not sent again.
    @PerceptionIgnored var lastControlMidiSnapshot: ControlMidiSnapshot? = nil
    /// The FX on the card's inputs and the instruments on the MIDI inputs, kept IN THE PROJECT and in the undo
    /// (docs/plan_groupes_midi.md, E9). Read and written through `EditViewModel+InputChains`.
    var inputChains = InputChains()
    /// Input hosts registered with the engine (their plugins live there) — SESSION state, see `syncInputChains`.
    @PerceptionIgnored var mountedInputHosts: Set<UUID> = []
    /// Of those, the ones whose chain has been compiled while the input was live.
    @PerceptionIgnored var compiledInputHosts: Set<UUID> = []
    /// The MIDI device each mounted MIDI host was registered on (it may resolve to another id after a hot-plug).
    @PerceptionIgnored var inputHostDevice: [UUID: String] = [:]
    /// Hosts held mounted although nothing is heard through them: an editor or a popover is open, or a script asked.
    var openInputHosts: Set<UUID> = []
    /// The MIDI hosts whose speaker a person switched OFF. A MIDI input with an instrument is heard by default, so
    /// only the refusals are kept. SESSION state, not in the project file.
    @PerceptionIgnored var mutedMidiHosts: Set<UUID> = []
    /// What the zones of the LAST `dropRecordSources` took from their input, by zone id (E11; read by `rec.drop`).
    @PerceptionIgnored var lastDropInheritance: [UUID: InheritedInput] = [:]
    /// The editors asked for on a plugin of an input host (plugin → host): the host stays mounted until that editor closes.
    @PerceptionIgnored var editorHeldInputHosts: [UUID: UUID] = [:]
    /// The recording zones (groups with an input) armed to record. SESSION state: not in the project
    /// file, not in the undo (like the playback loop), forgotten by a new project / an opening.
    /// Read through `armedRecordZones`, which keeps only the ones still able to record
    /// (@see EditViewModel+RecordZones).
    var armedGroupIDs: Set<UUID> = [] {
        didSet {
            guard armedGroupIDs != oldValue else { return }
            syncArmedInputs(); syncMidiZones()   // the engine readies their tracks
            noteArmingWhileRecording()           // under a recording: the zones stop / resume taking
        }
    }
    /// The zones whose input is played LIVE through the group's own chain (the speaker beside the [ o ]). SESSION state,
    /// like the arming, and independent of it. Read through `monitoredRecordZones` (@see EditViewModel+GroupMonitor).
    var monitoredGroupIDs: Set<UUID> = [] {
        didSet { if monitoredGroupIDs != oldValue { syncGroupMonitors() } }
    }
    /// A recording is under way (session state, like the arming). It pins the document: no tab switch,
    /// no New / Open until it ends (@see `tabSwitchBlocker`, `exportPinsActiveDocument`).
    var isRecording = false
    /// The zones the recording in flight was started for, and what the last one gave them
    /// (@see EditViewModel+Recording).
    var recordingZones: [RecordingZone] = []
    /// The refusal of the last gesture that the rule of an instrument group turned down, until the command bus (or
    /// `edit { }`) reads it (@see EditViewModel+GroupInstrument). Session state, never saved.
    @PerceptionIgnored var groupInstrumentRefusal: GroupInstrumentRefusal? = nil
    /// The objects whose FX chain was last compiled PASSIVE (disabled on the engine side, plan 2.5): what
    /// `refreshPassiveChains` compares against. Session state, never saved.
    @PerceptionIgnored var passiveChainIDs: Set<UUID> = []
    /// The MIDI inputs the engine offers right now (rec3-midi): refreshed when the engine says the list
    /// changed (@see EditViewModel+RecordMidi). Session state, never saved.
    var midiInputs: [MidiInputInfo] = []
    /// The computer keyboard as a MIDI input (@see EditViewModel+ComputerKeyboard): whether its keys are
    /// notes right now, and the MIDI note under the `q` key. Session state — never saved, not in the undo,
    /// it survives a tab switch (one view-model for every tab).
    var computerKeyboardOn = false
    var computerKeyboardOctave = ComputerKeyboardMap.defaultOctave
    /// The notes sounding, by the PHYSICAL key that started them (fixed at the press, so that an octave
    /// change cannot hang a note). Read by the key monitor on every event: not observed.
    @PerceptionIgnored var computerKeyboardHeld: [UInt16: Int] = [:]
    /// The instant of the timeline the recording in flight was pressed at (nil when not recording), and what
    /// was muted at that moment (@see EditViewModel+Recording). The red block of a zone grows from it.
    var recordingStartTime: Double? = nil
    @PerceptionIgnored var recordingMuteLog = RecordingMuteLog()
    /// The recording in flight's 30 Hz tick (@see `recordingTick`): the laps of a recording through a loop, which push the
    /// zone's previous takes one lane further down and leave a ghost of the pass behind. Session state, never saved.
    @PerceptionIgnored var recordingTimer: Timer? = nil
    /// The finished passes of each zone that crossed its window, as spans of the timeline (the ghosts the overlay draws).
    /// One entry per pass; several spans when the zone was disarmed during it.
    @PerceptionIgnored var recordingDoneSpans: [UUID: [[RecordProgress.Span]]] = [:]
    /// Over which stretches of the recording clock each recording zone was armed (@see RecordArming).
    @PerceptionIgnored var recordingArming: [UUID: RecordArming] = [:]
    /// How many laps the tick has already handled.
    @PerceptionIgnored var recordingSeenLaps = 0
    /// What each recording zone has shown of itself so far (L11): the notes played on its MIDI input / the loudness of
    /// its audio input over time, fed by the same tick at 30 Hz (@see `RecordLiveCapture`). A picture, not the
    /// recording. Not observed: the overlay is the only reader and redraws on `recordingLiveRevision`.
    @PerceptionIgnored var recordingLive: [UUID: RecordLiveCapture] = [:]
    /// Bumped by every tick that fed `recordingLive`; observed, read by the recording overlay only.
    var recordingLiveRevision = 0
    var lastRecordingTakes: [RecordTakeReport] = []
    /// What releasing the input drag in flight HERE would do — the ghosts under the cursor (one per input
    /// carried, on consecutive lanes), written by the timeline's drop delegate and read by
    /// `RecordDropGhostOverlay` only (a separate view, so that the cursor's movement does not invalidate
    /// the timeline). Empty = no input drag over the timeline.
    var recordDropGhosts: [RecordDropGhost] = []
    var cmdKeyHeld: Bool = false
    var effectiveSnapEnabled: Bool { snapEnabled != cmdKeyHeld }
    /// ⌥ held at this instant. The counterpart of `cmdKeyHeld` above, and for the same reason:
    /// a drag under way only re-reads the modifiers on each frame, hence never while
    /// the mouse does not move. Pressing ⌥ WITHOUT moving did not switch the move to
    /// a copy — the gesture seemed deaf. The `flagsChanged` monitor feeds this flag, and the
    /// timeline follows it (@see TimelineView.onChange).
    var optKeyHeld: Bool = false
    // The grid mode is saved in the document → changing it modifies the project.
    // (Restored by the loading, which sets `isDirty = false` again just afterwards.)
    var gridMode: GridMode = .time {
        didSet { if gridMode != oldValue { isDirty = true } }
    }
    /// Where the guide line stands during a gesture, and whether the value LANDED on something.
    ///
    /// It exists because an alignment one cannot SEE is an alignment one does not trust: the line
    /// is drawn for the whole of a move / crop / trim, not only when it has something to say. Its
    /// COLOUR is what says which of the two happened — grey while the edge is merely following the
    /// hand or the grid, white the moment it lands on a mark (an object's edge, a marker, a
    /// region's bound). So one reads at a glance whether one is aligned, and with what.
    struct SnapGuide: Equatable {
        let time: Double
        /// true = the value came from a MARK. false = from the grid, or from nothing (snap off).
        let onTarget: Bool
    }
    var snapGuide: SnapGuide? = nil

    var gridLevels: [GridLevel] {
        if gridMode == .bpm {
            let spb      = 60.0 / max(1.0, tempo)
            let spBar    = spb * Double(timeSigNumerator)
            let bpx      = spb * pixelsPerSecond
            let barPx    = spBar * pixelsPerSecond
            let showBeat = bpx > bpmGridThresholdPx
            // The bar is no longer the widest marker: when it falls below the threshold,
            // the anchor rises by itself to 4, 8, 16… bars (see BarLadder). At the current zoom
            // anchor = major = 1 bar → strictly the earlier behaviour.
            let anchor = BarLadder.anchor(barWidthPx: barPx, minPx: bpmGridThresholdPx)
            let major  = BarLadder.anchor(barWidthPx: barPx, minPx: gridMajorThresholdPx)

            var levels: [GridLevel] = []
            if major > anchor {
                levels.append(GridLevel(interval: spBar * major, opacity: 0.16, kind: .barGroup))
            }
            levels.append(GridLevel(interval: spBar * anchor,
                                    opacity: major > anchor ? 0.10 : 0.16,
                                    kind: anchor > 1 ? .barGroup : .bar))
            // Individual bars fallen below the anchor: kept as ghosts for as long as they
            // stay legible, otherwise the density would jump by a factor of 4 from one step to the next.
            if anchor > 1 && barPx >= barGhostThresholdPx {
                levels.append(GridLevel(interval: spBar, opacity: 0.05, kind: .bar))
            }
            if !showBeat && timeSigNumerator >= 4 && spBar / 2.0 * pixelsPerSecond > bpmGridThresholdPx {
                levels.append(GridLevel(interval: spBar / 2.0, opacity: 0.08, kind: .halfBar))
            }
            if showBeat                          { levels.append(GridLevel(interval: spb,     opacity: 0.16,  kind: .beat))        }
            if bpx / 2.0 > bpmGridThresholdPx   { levels.append(GridLevel(interval: spb / 2, opacity: 0.08, kind: .halfBeat))    }
            if bpx / 4.0 > bpmGridThresholdPx   { levels.append(GridLevel(interval: spb / 4, opacity: 0.04, kind: .quarterBeat)) }
            return levels
        } else {
            let fine  = TimeLadder.interval(pixelsPerSecond: pixelsPerSecond, minPx: bpmGridThresholdPx)
            let major = TimeLadder.interval(pixelsPerSecond: pixelsPerSecond, minPx: gridMajorThresholdPx)
            if major == fine { return [GridLevel(interval: fine, opacity: 0.16, kind: .fine)] }
            return [GridLevel(interval: major, opacity: 0.12, kind: .major),
                    GridLevel(interval: fine,  opacity: 0.08, kind: .fine)]
        }
    }

    var effectiveSnapGrid: Double { gridLevels.last?.interval ?? 1.0 }

    /// Every instant a gesture can LAND on, the grid aside: the two edges of each top-level
    /// object, and the MARKS — a point marker's instant, a region's two bounds, and the marks an
    /// object carries, converted into edit time.
    ///
    /// The marks are here because that is what one puts them there FOR: a mark names an instant in
    /// the piece, and an edge one has to eyeball onto it is a mark doing half its job. Only the
    /// VISIBLE rows count — a hidden row keeps its content but has stopped saying anything, and an
    /// edge jumping onto something nobody can see reads as a fault.
    ///
    /// The objects are those one SEES: the top level, and the children of an open group — the part of their
    /// edges its window shows. An infinite one has no edge (the window it stores means nothing).
    ///
    /// `excluding` holds ids, and they may be an OBJECT's or a MARK's — the ids are unique across
    /// both. A mark has to be able to exclude itself for one reason that only shows once a mark is
    /// dragged: the band's drag writes into the model on every frame, so the mark stands where the
    /// hand last put it, and left in this list it would be its own target. Well within the
    /// tolerance, it would win every time, and the mark would stick to its own previous
    /// position until the hand tore it away — a magnet with nothing on the other end.
    /// The same reason objects are excluded, and it went unnoticed only because a mark had no
    /// gesture that snapped it.
    ///
    /// `includeCaret`: the caret's instant is one more target (@see CaretSnap). Only the gestures that
    /// carry or trim an OBJECT's edge ask for it — the move and the two trims; a click, the ruler,
    /// the loop, a mark or a crossfade do not.
    func snapTargets(excluding: Set<UUID> = [], includeCaret: Bool = false) -> SnapTargets {
        var out = SnapTargets()
        var windows: [UUID: ClosedRange<Double>] = [:]          // what each open group shows, a parent coming first
        for lane in markerLanes where lane.isVisible {
            for m in lane.markers where !excluding.contains(m.id) {
                out.marks.append(m.time)
                if m.isRegion { out.marks.append(m.endTime) }
            }
        }
        for e in laneEntries {
            let shown = e.parentID.flatMap { windows[$0] } ?? (-Double.infinity ... .infinity)
            let end = e.absStart + e.item.duration
            if e.item.showsChildrenInline {
                let lo = max(shown.lowerBound, e.absStart), hi = min(shown.upperBound, end)
                windows[e.item.id] = e.item.isInfiniteBus ? shown : lo...max(lo, hi)
            }
            guard !excluding.contains(e.item.id) else { continue }
            if !e.item.isInfiniteBus {
                for edge in [e.absStart, end] where shown.contains(edge) { out.edges.append(edge) }
            }
            // Behind an edge: kept in the model, not drawn, hence not a target either — the same
            // bound `ObjectMarkersOverlay` draws by. A mark waiting for a trim to be reopened
            // must not pull an edge onto a place nothing shows (@see Array where Element == Marker).
            for m in e.item.markers where !excluding.contains(m.id)
                                       && e.item.showsMarker(at: m.time) {
                out.marks.append(e.absStart + m.time)
            }
        }
        // The edges of the comments ON SCREEN (Q-I5): a comment is a box of the timeline like an
        // object, and what one lays against it is aligned by eye on its edges. The ones a gesture
        // carries are `excluding` (its own ids): the model still holds them where they were.
        if CommentRules.commentsAreSnapTargets {
            for p in visibleComments where !excluding.contains(p.id) {
                out.edges.append(p.absStart)
                out.edges.append(p.absEnd)
            }
        }
        if includeCaret,
           let c = CaretSnap.target(cursor: cursorPosition, caretLane: caretLane,
                                    hasTimeSelection: timeSelection != nil) {
            out.marks.append(c)
        }
        // An edge (or a mark) before 0 is not drawn, so nothing may land on it (@see ZeroFloor, R9).
        return out.filtered(ZeroFloor.isSnapTarget)
    }

    /// A pure snap (the grid + the marks), with NO side effect. Usable on every
    /// mouse move (a cut preview) without mutating `snapGuide`.
    ///
    /// `onTarget` is what the guide's colour reads: true when the value came from a mark rather
    /// than from the grid. A grid line that happens to FALL on a mark counts as landing on it —
    /// the eye sees an alignment there, and a guide that stayed grey over it would be lying.
    func snappedTime(_ t: Double, excluding: Set<UUID> = [],
                     includeCaret: Bool = false) -> (time: Double, onTarget: Bool) {
        Self.snappedTime(t, in: snapFrame(excluding: excluding, includeCaret: includeCaret))
    }

    /// Everything a snap reads, taken ONCE: whether it is on, the grid, the tolerance, and the marks
    /// it can land on. A gesture that snaps on every frame while it leaves the model alone (a
    /// crossfade drag) freezes it at the start — `snapTargets` walks every object, and the answer
    /// cannot change under a hand that writes nothing.
    struct SnapFrame {
        let enabled: Bool
        let grid: Double
        let threshold: Double
        let eps: Double
        let targets: SnapTargets
    }

    func snapFrame(excluding: Set<UUID> = [], includeCaret: Bool = false) -> SnapFrame {
        guard effectiveSnapEnabled else {
            return SnapFrame(enabled: false, grid: 0, threshold: 0, eps: 0, targets: SnapTargets())
        }
        return SnapFrame(enabled: true, grid: effectiveSnapGrid,
                         threshold: SnapReach.pixels / pixelsPerSecond,
                         // The grid won — but it may have won ON a mark. Half a pixel of tolerance:
                         // the two are computed by different routes and an exact equality would
                         // almost never hold.
                         eps: 0.5 / max(Self.minPixelsPerSecond, pixelsPerSecond),
                         targets: snapTargets(excluding: excluding, includeCaret: includeCaret))
    }

    static func snappedTime(_ t: Double, in f: SnapFrame) -> (time: Double, onTarget: Bool) {
        guard f.enabled else { return (t, false) }
        let onGrid = SnapReach.gridPoint(near: t, interval: f.grid)
        if let target = SnapReach.target(near: t, in: f.targets, tolerance: f.threshold,
                                         gridTravel: f.grid > 0 ? abs(onGrid - t) : nil) { return (target, true) }
        return (onGrid, f.targets.contains(onGrid, within: f.eps))
    }

    /// `snapTime` on a frame taken earlier, writing the guide ONLY when it changes: the guide is an
    /// observed property, and a write of the same value still notifies every view reading it.
    func snapTime(_ t: Double, in f: SnapFrame) -> Double {
        let r = Self.snappedTime(t, in: f)
        let guide = SnapGuide(time: r.time, onTarget: r.onTarget)
        if snapGuide != guide { snapGuide = guide }
        return r.time
    }

    func snappedTimePure(_ t: Double, excluding: Set<UUID> = []) -> Double {
        snappedTime(t, excluding: excluding).time
    }

    /// Re-pins the guide onto the value the gesture actually KEPT, once the caller has clamped it.
    ///
    /// `snapTime` answers the hand, and every edge-moving gesture then clamps that answer — the
    /// end of the source material, t = 0, a minimum length, the far end of a region. The line was
    /// left at the unclamped value, so the moment an edge hit its stop the edge froze and the
    /// line went on travelling with the pointer: a reference mark that says an instant the edge
    /// is not at is worse than none. The line stands where the EDGE stands.
    ///
    /// Grey, always: the value no longer comes from a mark it landed on — it comes from a wall.
    func pinSnapGuide(to t: Double) {
        guard let g = snapGuide, abs(g.time - t) > 1e-9 else { return }
        snapGuide = SnapGuide(time: t, onTarget: false)
    }

    /// The snap, PLUS the guide line it leaves behind. The line stands wherever the value landed,
    /// whether or not anything was there to catch it: with the snap off, or on a plain stretch of
    /// grid, it simply follows the edge, in grey.
    func snapTime(_ t: Double, excluding: Set<UUID> = [], includeCaret: Bool = false) -> Double {
        let r = snappedTime(t, excluding: excluding, includeCaret: includeCaret)
        snapGuide = SnapGuide(time: r.time, onTarget: r.onTarget)
        return r.time
    }

    /// Written ONLY when it changes. Every model write ends with `isDirty = true`, and a gesture
    /// that writes the model live (a crossfade drag: six writes per frame) used to pay, per write,
    /// an Observation notification to every view reading the flag AND a window-title pass
    /// (`window.title`, the proxy URL, the device label's title-bar walk) — measured at 2.3 % of
    /// the main thread under the drag (Release, `xctrace`, 2 October 2026) for a title that had not
    /// changed. The stored flag is observed; this door filters the no-op writes out.
    var isDirty: Bool {
        get { dirtyFlag }
        set {
            if newValue != dirtyFlag {
                dirtyFlag = newValue
                updateWindowTitle()
            }
            // The central way through: almost every audio mutation ends with `isDirty =
            // true`. While a consolidated object is open, this arms the re-mirroring of the other
            // instances — on EVERY write, changed or not. LIVE knob movements (outside the model)
            // are caught as well through the engine's parameter listening. See
            // EditViewModel+Consolidate.
            if editingConsolidateID != nil { scheduleLiveMirror() }
        }
    }
    /// The storage behind `isDirty` (observed). Never written directly — go through `isDirty`.
    private var dirtyFlag: Bool = false
    var projectName: String = L("project.untitled") {
        didSet { updateWindowTitle() }
    }
    /// The URL of the current project file (nil for as long as it has never been saved).
    /// Tells "Save" (writes here) from "Save as" (opens a panel).
    var projectURL: URL? = nil {
        didSet { if projectURL != oldValue { anchorProjectFolder() } }
    }
    /// The hold on the project's folder, whatever becomes of its path (@see EditViewModel+ProjectFolder).
    @PerceptionIgnored var projectFolderAnchor: ProjectFolderAnchor? = nil

    /// Why the last `writeSession` wrote nothing; nil after one that did (@see announceSaveFailure).
    @PerceptionIgnored var saveFailure: SaveFailure? = nil
    /// Moves of another tab's folder that arrived while this document could not be touched.
    @PerceptionIgnored var pendingFolderMoves: [FolderMove] = []
    /// Set by `Workspace`: finds the folders of ALL the open projects again.
    @PerceptionIgnored var followFoldersHook: (() -> Void)? = nil
    /// Set by `Workspace`: the active project's folder moved, for the parked tabs and the clipboard.
    @PerceptionIgnored var projectFolderMovedHook: ((FolderMove) -> Void)? = nil

    /// The last 10 projects opened/saved (most-recent-first), persisted
    /// in UserDefaults. Observed so that the "Recent projects" sub-menu
    /// rebuilds itself automatically.
    var recentProjects: [URL] = EditViewModel.loadRecentProjects()

    /// The folder of the last project opened or saved in this process, whatever the door (menu,
    /// recent projects, Finder, tab, reload, Save As). It is what an UNTITLED project's Save As
    /// panel starts beside (@see SaveAsStartFolder). Kept even under `--no-recent`: it is memory
    /// of the session, written nowhere.
    @PerceptionIgnored var lastProjectFolder: URL? = nil

    var undoStack: [EditSnapshot] = []
    var redoStack: [EditSnapshot] = []

    var availablePlugins: [AvailablePlugin] = []
    var isScanning: Bool = false {
        didSet { if !isScanning { scanProgress = nil } }
    }
    /// The plugin the scan is reading, and how far it is (I-SYS-27). nil out of a scan.
    var scanProgress: PluginScanProgress?

    /// The plugin browser's sheet is up. Read LIVE by the app-wide key monitor (@see
    /// `TimelineKeyHandler.registerKeyMonitor`): while it is true the keys belong to the sheet, whatever
    /// holds the focus in it — otherwise ⌫ / space / digits go to the timeline the moment the focus leaves
    /// the search field (and ⌫ deletes the selected object). A class member on purpose: a copy captured
    /// from a View struct would be frozen. Set by `PluginBrowserView` (appear / disappear).
    @PerceptionIgnored var pluginBrowserOpen: Bool = false

    /// The plugins of the model the engine has no instance of, because this machine has not got them. They stay in
    /// the project, off, with everything they carry (M-PLG-12). Derived at each compile, never written.
    var absentPluginIDs: Set<UUID> = []

    /// An accumulator of the plugins that could not be found during a LOAD (a project or an object).
    /// `compileRack` drops into it the name of the plugins the engine could not resolve for as long as it is
    /// non-nil; `applyProjectDocument` arms it at the start and shows a summary at the end. Outside
    /// a load it stays nil → normal editing (adding a plugin) does not alert here.
    var missingPluginCapture: Set<String>? = nil

    /// `nil` outside a project load — every `scheduleChainCompile` call then falls straight
    /// through to the immediate, synchronous compile, UNCHANGED from before this queue existed.
    /// Only `EditViewModel+ProjectLoad` sets it to `[]` for the duration of the structure phase and
    /// drains it itself in the plugin phase, calling `rewireLinkGroups()` ONCE at the end of the
    /// whole file rather than after every individual compile. @see EditViewModel+Plugins.swift,
    /// EditViewModel+ProjectLoad.swift
    var deferredChainCompiles: [DeferredChainCompile]? = nil

    /// Progress of a project load in flight — `nil` = not loading. Read by `ProjectLoadOverlay`
    /// and by `project.load_status`; PER SESSION (an instance property, not a singleton), so a
    /// future multi-project-tabs session gets one each. @see EditViewModel+ProjectLoad.swift
    var loadState: ProjectLoadState? = nil {
        // While a project loads nothing is consumed and learning is dropped; when it is done the filter is told what
        // the new project maps (@see `recompileControlMidiSnapshot`, plan 2.14).
        didSet {
            guard (oldValue == nil) != (loadState == nil) else { return }
            if loadState != nil { controlMidiLearning = false; controlLearn.reset() }
            recompileControlMidiSnapshot()
            if loadState == nil { CustomScripts.shared.reconcile() }
        }
    }

    /// The anti-reentrance guard (step 4 of project_load_progress_plan): true for exactly the
    /// span `loadState` is non-nil. Read by the keyboard/scroll/pinch handlers, the File menu, the
    /// transport (`ObjekatSession.play`/`togglePause`), `applicationShouldTerminate` and
    /// `CommandRegistry.execute` before acting.
    var isLoadingProject: Bool { loadState != nil }

    /// The last load's outcome (nil before the first one this session) — read by
    /// `project.load_status` once `loadState` has gone back to nil, so a caller driving
    /// `project.open {"async": true}` can tell success from failure/cancellation without racing
    /// the moment `loadState` disappears.
    var lastProjectLoad: ProjectLoadOutcome? = nil

    /// Set by `ObjekatSession.start()`: called right before a load tears the previous project's
    /// engine state down. Exists to fix a bug the plan flagged — `engine?.stop()` alone stops the
    /// ENGINE, but only `ObjekatSession.stop()` also clears `session.isPlaying`, so a project
    /// reopened while playing kept showing ▶ although the sound had actually stopped.
    var projectLoadWillBeginHook: (() -> Void)? = nil

    /// Set by `Workspace` (tabs INC1): true if the candidate URL is already the file of an OTHER
    /// tab — `saveAs(to:)` refuses rather than write, which would silently orphan whatever that
    /// tab still has in memory the next time IT saves. `EditViewModel` knows nothing about tabs
    /// itself, hence a hook rather than an import.
    var saveAsURLConflictCheck: ((URL) -> Bool)? = nil

    /// Tabs INC2 (cross-project paste, @see `EditViewModel+CrossProjectPaste.swift`). `Workspace`
    /// owns the actual cross-project clipboard (hoisted out of this tab's local one, with its
    /// origin tab/project/tempo attached) — `EditViewModel` knows nothing about tabs, hence hooks
    /// rather than an import, exactly like `saveAsURLConflictCheck` above.
    /// Called at the END of every copy, once its clipboard has just been set — `.objects` by
    /// `copySelected()` AND `copyTimeSelection()` (⌘C / ⌘X on a zone), the four others by their own
    /// copy: lets `Workspace` note which tab the clipboard came from, and, for the objects, snapshot
    /// it with its origin context into its own cross-project record.
    var clipboardDidChangeHook: ((ClipboardKind) -> Void)? = nil
    /// Asked at PASTE time by the clipboards that carry references into the document they were
    /// copied from (a plugin card's sidechain key, a send's mini-chain keys, the clip a note copy
    /// came from): true when the clipboard `kind` was filled in ANOTHER tab (or in a document since
    /// replaced). nil / false = the ordinary case, the copy is this document's own.
    var clipboardIsForeignHook: ((ClipboardKind) -> Bool)? = nil
    /// Called at the TOP of `paste()`, before it ever looks at the LOCAL `clipboard` — returns
    /// `true` when it fully handled the paste itself (the active tab differs from the clipboard's
    /// origin tab), in which case `paste()` does nothing more; `false`/`nil` lets `paste()` go on
    /// exactly as it always has (the ordinary, same-tab case, UNCHANGED).
    var crossProjectPasteHook: (() -> Bool)? = nil
    /// Read-only twin of `crossProjectPasteHook`: true when a paste WOULD be taken by it (a hoisted
    /// record exists and its origin is another tab) — what the API's `clipboard.paste` asks before
    /// refusing a nil local `clipboard` (the copy may have been dropped here by a document
    /// replacement while the hoisted record still stands).
    var crossProjectPastePendingHook: (() -> Bool)? = nil
    /// Disk-usage gauge (@see `EditViewModel+DiskUsage.swift`). The latest scan of the project
    /// folder (nil = none yet, or the project was never saved, so there is no folder to speak of).
    var diskUsage: DiskUsageResult? = nil
    /// True while a background scan runs.
    var isComputingDiskUsage = false
    /// True while the WAVs of the project folder are being converted to FLAC
    /// (@see `EditViewModel+FlacArchive`): the clean-up refuses to run meanwhile.
    var isArchivingToFlac = false
    /// Where the running conversion stands (nil when none runs): the popover's bar and the
    /// footer's count read it. @see `FlacArchiveProgress`.
    var flacArchiveProgress: FlacArchiveProgress? = nil
    /// The last pass's final state (for a script: `project.flac_progress`).
    var lastFlacArchiveProgress: FlacArchiveProgress? = nil
    /// The run the progress belongs to: a late report of an older run is dropped.
    @PerceptionIgnored var flacArchiveRunID: UUID? = nil
    /// What stopped the last scan from being computed (an i18n key), nil if it was. Read by the
    /// popover so the figures on display are never mistaken for current ones.
    var diskUsageBlockedKey: String? = nil
    /// Set by `Workspace`: what the OTHER open projects (parked tabs) and the cross-project
    /// clipboard still read from disk. `EditViewModel` knows nothing about tabs, hence a hook, like
    /// `saveAsURLConflictCheck`. Pure values: the scan runs off the main thread.
    var diskUsageExtraRootsHook: (() -> [DiskUsageRoots])? = nil
    /// Drops the answer of a scan that a newer one has overtaken.
    @PerceptionIgnored var diskUsageGeneration = 0
    /// What a clean-up sent to the Trash, by the folder-relative path of each unit's primary file,
    /// so that an undo / redo (or a paste) that puts such a file back in play can fetch it back
    /// BEFORE the engine loads it (@see `EditViewModel+DiskCleanup.swift`). Session-long, never
    /// persisted: a Trash that was emptied simply leaves the usual missing-file path to act.
    @PerceptionIgnored var trashedFileUnits: [String: TrashedFileUnit] = [:]
    /// Cross-project paste (tabs INC2) fallback folders for a consolidated object's wave, keyed by
    /// the FRESH `consolidateID` a paste just minted — @see `ConsolidateFolders.resolve(extraDirs:)`
    /// and `consolidateFallbackDirs`. Transient, never persisted: media stays at its ORIGIN
    /// project's folder, never copied, so a reload of the pasted-into project could not resolve it
    /// from `projectFolder` alone.
    var consolidateOriginFolders: [UUID: URL] = [:]

    /// A load just finished with plugins the engine could not resolve — held here rather than
    /// alerted straight away, so `ProjectLoadOverlay` can flush it once it has actually faded out
    /// (the plan: "l'alerte plugins manquants apparaît APRÈS disparition du voile"). A 0.5 s
    /// fallback in `performFinalize` flushes it on its own if nothing observes the overlay
    /// (headless, no window, or a load too fast to ever show one).
    var pendingMissingPluginsReport: Set<String>? = nil

    /// A perf note: the number of plugin states re-read from the engine during the capture under way.
    /// Reset by `currentSnapshot`, which journals it with the time spent — an AU's `getState`
    /// (a binary chunk + XML + string copies) is not free, and the capture sweeps
    /// the WHOLE project on every undoable gesture. @see EditViewModel+UndoRedo.
    @PerceptionIgnored var pluginStateCaptureCount = 0
    /// True only while `currentSnapshot` captures: plugin states are then read through the engine's
    /// undo cache (audit perf, item 2). @see capturingPluginStates
    @PerceptionIgnored var capturingForUndo = false

    // MARK: ARA (Melodyne) — session memory, see EditViewModel+ARA.swift
    /// The freshest archive known per object, as last read from (or handed to) the engine. The MODEL
    /// may lag behind it by the debounce of `scheduleARAModelRefresh`; every consumer that needs the
    /// truth asks `liveARAArchive(for:fallback:)`, which reads this before going back to the engine.
    @PerceptionIgnored var araArchiveCache: [UUID: ARAArchive] = [:]
    /// Objects whose ARA source has been pushed to the engine (successfully or not).
    @PerceptionIgnored var araSynced: Set<UUID> = []
    /// Why an object's source is NOT playing (plugin missing, engine refusal): the object sounds dry,
    /// its model and archive stay intact. Machine reason of `OBJEngineCore.setARASource`.
    var araSyncFailures: [UUID: String] = [:]
    /// VST3 identifiers the "+" offered as ARA candidates and that, once loaded, turned out NOT to
    /// declare ARA (a false positive of the pre-filter: RX, Ozone...). Session memory: the picker
    /// stops offering them as a source. @see `confirmedARASource`.
    var araDisprovedIdentifiers: Set<String> = []
    @PerceptionIgnored var araRefreshWork: DispatchWorkItem? = nil
    /// Timings of the last captures, for `debug.ara_report` and the cost measurements (section O).
    @PerceptionIgnored var araCaptureStats: (count: Int, totalMs: Double, lastMs: Double, bytes: Int) = (0, 0, 0, 0)

    // MARK: - Selection

    var selectedID: UUID? { selectedIDs.first }

    var selectedObject: SoundObject? {
        guard let id = selectedIDs.first else { return nil }
        return find(id: id)
    }

    func isSelected(_ id: UUID) -> Bool { selectedIDs.contains(id) }

    /// Renames an object. For a SHARED object, the name is SYNCHRONISED across every placement
    /// of the same definition (the same logic as the custom colour, see
    /// EditViewModel+ObjectColor) — a linked object keeps a consistent name everywhere it appears.
    func renameObject(id: UUID, label: String) {
        pushUndo()
        applyObjectRename(id: id, label: label)
    }

    /// `renameObject` without its undo point: the batch rename lays ONE point for all of them.
    func applyObjectRename(id: UUID, label: String) {
        let newLabel = label.isEmpty ? nil : label
        var targets: Set<UUID> = [id]
        let defID = find(id: id)?.consolidateID
        if let defID {
            targets.formUnion(placementIDs(forConsolidate: defID))
        }
        for tid in targets {
            update(id: tid) { $0.label = newLabel }
        }
        // The DEFINITION's name follows too (it stayed frozen until the next re-bake).
        if let defID, let newLabel { consolidateDefinitions[defID]?.name = newLabel }
        // The FX link bins made from this object take its new name — same undo point (B.9).
        if let shown = find(id: id).map({ displayName(of: $0) }) { followRename(of: targets, to: shown) }
        isDirty = true
    }

    /// An object carrying an ARA source (Melodyne) cannot be reversed: refused with the reason, the
    /// model untouched (@see ARAEligibility).
    @discardableResult
    func updateReversed(id: UUID, reversed: Bool) -> ARARefusal? {
        if let refusal = araRefusalForReverse(id: id, reversed: reversed) { return refusal }
        applyReversed(id: id, reversed: reversed)
        return nil
    }

    private func applyReversed(id: UUID, reversed: Bool) {
        update(id: id) { obj in
            guard case .clip(let fp, let so, let fd, let sr, let was) = obj.kind else { return }
            guard was != reversed else { return }
            // LOOPING: each lap is heard backwards in its own place (@see ClipReading.reversedInPlace). Nothing turns
            // inside the window: its curves and its marks were laid on the laps, which have not moved.
            if let turned = obj.reading?.reversedInPlace() {
                obj.kind = .clip(filePath: fp, sourceOffset: turned.sourceOffset, fileDuration: fd,
                                 speedRatio: sr, isReversed: reversed)
                obj.loopRangeStart = turned.loopStart
                obj.loopRangeEnd   = turned.loopEnd
                return
            }
            obj.kind = .clip(filePath: fp, sourceOffset: so, fileDuration: fd,
                             speedRatio: sr, isReversed: reversed)
            // The bounds of a loop that is OFF go with the matter they frame.
            if let a = obj.loopRangeStart, let b = obj.loopRangeEnd {
                obj.loopRangeStart = obj.duration - b
                obj.loopRangeEnd   = obj.duration - a
            }
            // The matter turns round inside the window: what was heard at `t` is now
            // heard at `duration - t`. The curves follow, curvature included (@see
            // AutomationLane.mirrored) — otherwise a fade drawn on the end of a sound would
            // end up on its attack.
            obj.automation = obj.automation.mirroredInTime(over: obj.duration)
            // The markers name places IN that matter: they turn round with it.
            obj.markers = obj.markers.mirroredInTime(over: obj.duration)
        }
        engine?.updateIsReversed(reversed, forID: id.uuidString)
        // Turning the playback round changes the offset CONVENTION on the engine side (Tracktion then reads a
        // reversed proxy, and recomputes the offset in its own way in reverseLoopPoints): the model's
        // geometry is laid over it so that IT is the authority — otherwise a varispeeded clip
        // shifted inside its file at the moment of the turn.
        // `syncPosition` pushes the turned curves along the way (@see mirroredInTime).
        if let obj = find(id: id) { syncPosition(obj) }
        isDirty = true
    }

    /// Toggles an object's loop: its content (the IN/OUT bounds, @see SoundObject.loopRangeStart)
    /// repeats for as long as the object's window overruns it, instead of leaving silence
    /// (@see SoundObject.canLoop, [[loop-item-plan]]). The first activation: the bounds are laid
    /// on the size current AT THAT MOMENT (`[0, duration]`) then stay frozen for the following
    /// activations — turning it off and on again does not lose an IN/OUT setting already made.
    @discardableResult
    func updateLoopEnabled(id: UUID, enabled: Bool) -> ARARefusal? {
        // Loops are refused in v1 on a Melodyne object and on a group holding one.
        if let refusal = araRefusalForLoop(id: id, enabled: enabled) { return refusal }
        applyLoopEnabled(id: id, enabled: enabled)
        return nil
    }

    private func applyLoopEnabled(id: UUID, enabled: Bool) {
        guard find(id: id)?.canLoop == true else { return }
        var cropped = false
        update(id: id) { obj in
            let wasLooping = obj.loopEnabled
            obj.loopEnabled = enabled
            if enabled, obj.loopRangeStart == nil {
                obj.loopRangeStart = 0
                obj.loopRangeEnd   = obj.duration
            }
            // An AUDIO clip that STOPS looping: its window, which the loop let run beyond the file,
            // falls back onto the matter it has — the left edge and the offset stay where they are,
            // what lay beyond the end of the file goes (the loop was what filled it). Without this
            // the clip kept its length and played silence past the file's end. The duration goes
            // through `applyDuration`, as the crop of the right edge does (fades recalled), in the
            // one undo step of the toggle. A group or a MIDI clip keeps its window.
            // Reversed, that matter lies BEFORE the entry in the file.
            if wasLooping, !enabled, let r = obj.reading {
                let matter = r.warp.time(atSource: r.isReversed ? r.entry : r.fileDuration - r.entry)
                if matter > 0.01, obj.duration > matter + 1e-9 {
                    applyDuration(to: &obj, duration: matter)
                    cropped = true
                }
                obj.sourceOffset = max(0, obj.sourceOffset)   // negative only while a reversed clip loops
            }
        }
        guard let obj = find(id: id) else { return }
        switch obj.kind {
        case .clip:
            syncPosition(obj)
            if cropped { engine?.updateFade(in: obj.fadeIn, fadeOut: obj.fadeOut, forID: id.uuidString) }
        case .group:    syncGroupWindow(obj)
        case .midiClip: syncMidiNotes(obj); syncMidiLoop(obj)   // the pattern's frame depends on the bounds
        case .aux:      break
        }
        isDirty = true
    }

    /// Moves the IN/OUT bounds of an already active loop (dragging the markers, or
    /// `object.set_loop_range`) — in SECONDS LOCAL TO THE OBJECT, @see SoundObject.loopRangeStart.
    func updateLoopRange(id: UUID, start: Double, end: Double) {
        guard let obj0 = find(id: id), obj0.canLoop, obj0.loopEnabled, end > start else { return }
        update(id: id) { $0.loopRangeStart = start; $0.loopRangeEnd = end }
        guard let obj = find(id: id) else { return }
        switch obj.kind {
        case .clip:     syncPosition(obj)
        case .group:    syncGroupWindow(obj)
        case .midiClip: syncMidiNotes(obj); syncMidiLoop(obj)   // the pattern's frame depends on the bounds
        case .aux:      break
        }
        isDirty = true
    }

    /// Pushes the MIDI loop to the engine, the IN/OUT bounds converted SECONDS → BEATS through the current
    /// tempo (`te::MidiClip` loops in beats, @see OBJEngineCore.mm setMidiLoop:).
    ///
    /// An IN BEFORE the left edge (what a trim or a cut leaves, the pattern staying anchored) cannot be given as it
    /// is, the engine's range starting at 0 at the least: the pattern is handed over in its own frame, with the
    /// PHASE it is at on the left edge (@see MidiContentWindow.engineLoop; `syncMidiNotes` lifts the notes alike).
    func syncMidiLoop(_ obj: SoundObject) {
        guard case .midiClip = obj.kind else { return }
        guard obj.loopEnabled, let s = obj.loopRangeStart, let e = obj.loopRangeEnd, e > s else {
            engine?.setMidiLoop(false, startBeats: 0, endBeats: 0, phaseBeats: 0, forID: obj.id.uuidString)
            return
        }
        let w = MidiContentWindow.engineLoop(loopIn: beatsFromSeconds(s), loopOut: beatsFromSeconds(e))
        engine?.setMidiLoop(true, startBeats: w.start, endBeats: w.end, phaseBeats: w.phase,
                            forID: obj.id.uuidString)
    }

    /// The IN/OUT bounds of a looping audio clip, converted from the LOCAL frame (object seconds,
    /// @see SoundObject.loopRangeStart) to the FILE frame the engine expects — through
    /// the clip's reading (@see ClipReading.fileSlice), speed curve and reversal included. It can overrun
    /// `[0, duration]` (a sampler-style loop point, @see [[loop-item-plan]]); bounded to
    /// `[0, fileDuration]`.
    func clipLoopFileBounds(_ obj: SoundObject) -> (start: Double, end: Double) {
        guard var r = obj.reading else { return (0, 0) }
        r.loopStart = obj.loopRangeStart ?? 0
        r.loopEnd   = obj.loopRangeEnd ?? obj.duration
        return r.fileSlice ?? (0, 0)
    }

    /// The maximum duration of a clip before it touches the next clip/group on its lane
    /// (.infinity if there is nothing after). Handles top-level and a child of a group.
    func availableDurationBeforeNext(id: UUID) -> Double {
        guard let obj = find(id: id) else { return .infinity }
        let siblings: [SoundObject]
        if let parent = parentGroup(for: id), case .group(let kids, _) = parent.kind {
            siblings = kids
        } else {
            siblings = items
        }
        let nextStart = siblings
            .filter { $0.id != id && $0.lane == obj.lane && $0.startTime > obj.startTime }
            .map(\.startTime)
            .min()
        guard let ns = nextStart else { return .infinity }
        return max(0.01, ns - obj.startTime)
    }

    /// An object carrying an ARA source (Melodyne) keeps speed 1: refused with the reason, the model
    /// untouched (@see ARAEligibility). The clamp is applied first, so a ratio that CLAMPS to 1 is accepted.
    @discardableResult
    func updateSpeed(id: UUID, ratio: Double) -> ARARefusal? {
        let clamped = max(0.0625, min(16.0, ratio))
        if let refusal = araRefusalForSpeedChange(id: id, to: clamped) { return refusal }
        withCrossfadeRefit(around: [id]) { applySpeed(id: id, ratio: ratio) }
        return nil
    }

    private func applySpeed(id: UUID, ratio: Double) {
        // A speed CURVE is the authority (@see ParamRef.speed): the static speed is not heard.
        if find(id: id)?.hasSpeedCurve == true { return }
        let newSpeed = max(0.0625, min(16.0, ratio))  // ±48 semitones (2^±4)
        // The lengthening stops at the next clip (M-GRP-28); the one it is crossfaded with is met already.
        let gap = max(availableDurationBeforeNext(id: id),
                      crossfadePartners(of: id)?.right == nil ? 0 : find(id: id)?.duration ?? 0)
        update(id: id) { obj in
            guard case .clip(let fp, let so, let fd, let oldSpeed, let rev) = obj.kind else { return }
            // Varispeed: the source content is preserved → the timeline duration varies as 1/speed
            // (speeding up shortens the clip). Never beyond the content available.
            let oldSourceSpan = obj.duration * oldSpeed      // the source range taken up, before
            // What a slower speed had made it give up comes back (@see HeldLength).
            let held = obj.heldLength.flatMap {
                $0.stillHolds(duration: obj.duration, speed: oldSpeed, sourceOffset: so) ? $0 : nil }
            let wanted = held?.span ?? oldSourceSpan
            var D = wanted / newSpeed
            // The content available from the entry point: played forwards, what follows `so`;
            // in reverse the playback goes back up the range, hence what PRECEDES its end.
            let available = rev ? (so + oldSourceSpan) : max(0, fd - so)
            // A LOOPING clip is longer than its material on purpose (the pattern repeats, @see
            // SoundObject.contentRoomAfter = .infinity): the material bound does not apply, the
            // NUMBER of repetitions is kept (D = duration × oldSpeed / newSpeed, only the
            // neighbour and the floor bound it).
            if fd > 0 && !obj.loopEnabled { D = min(D, available / newSpeed) }
            let whole = D
            D = max(0.01, min(D, gap))
            // The fades follow the matter, like the curves and the markers below (M-GRP-27).
            let (fiSource, foSource) = held?.fades(current: obj.fadeIn, obj.fadeOut, speed: oldSpeed)
                ?? (obj.fadeIn * oldSpeed, obj.fadeOut * oldSpeed)
            var fi = fiSource / newSpeed, fo = foSource / newSpeed
            if D < fi { fi = D; fo = 0 } else if D < fi + fo { fo = D - fi }
            obj.duration = D
            obj.fadeIn   = fi
            obj.fadeOut  = fo
            // The window keeps its LEFT edge: the content heard at the clip's entry does not
            // move. Played forwards that is the offset itself; in reverse, the entry is the END
            // of the source range, which therefore has to be held by moving the offset back by as much as
            // the range lengthens (@see ClipReading.entry).
            // Looping, that range may start before the file: it only names the entry (@see ClipReading.sourceOffset).
            let entrySO = so + oldSourceSpan - D * newSpeed
            let newSO = rev ? (obj.loopEnabled ? entrySO : max(0, entrySO)) : so
            obj.kind = .clip(filePath: fp, sourceOffset: newSO, fileDuration: fd,
                             speedRatio: newSpeed, isReversed: rev)
            // Timeline time stretches by `oldSpeed / newSpeed` in front of the same source
            // matter: the automation points rescale by the same factor to
            // stay in front of what they modulate. It is taken from the SPEEDS and not from the
            // durations: the duration may have been trimmed by the content available or by the neighbour
            // (D is bounded above), and a curve must not compress for that
            // reason — the points that overrun stay stored, as after a trim.
            obj.heldLength = D < whole - 1e-6
                ? HeldLength(span: whole * newSpeed, fadeIn: fiSource, fadeOut: foSource, duration: D, speed: newSpeed,
                             sourceOffset: newSO, laidFadeIn: fi, laidFadeOut: fo)
                : nil
            obj.automation = obj.automation.timeScaled(by: oldSpeed / newSpeed)
            obj.markers    = obj.markers.timeScaled(by: oldSpeed / newSpeed)
            // The loop's IN/OUT bounds are in LOCAL timeline seconds: they scale like the
            // automation, so that they keep framing the same source matter
            // (@see clipLoopFileBounds: file = offset + local × speed).
            let k = oldSpeed / newSpeed
            if let s = obj.loopRangeStart { obj.loopRangeStart = s * k }
            if let e = obj.loopRangeEnd   { obj.loopRangeEnd   = e * k }
        }
        engine?.updateSpeedRatio(newSpeed, forID: id.uuidString)
        if let obj = find(id: id) {
            syncPosition(obj)
            engine?.updateFade(in: obj.fadeIn, fadeOut: obj.fadeOut, forID: id.uuidString)
        }
        isDirty = true
    }

    func updateBaseBPM(id: UUID, bpm: Double?) {
        update(id: id) { obj in obj.baseBPM = bpm }
        isDirty = true
    }

    // MARK: - Recursive helpers

    /// A walk of the tree, O(N) — until the same `items` has been searched a few times in a row;
    /// from then on an index answers in O(1) until the next change. The timeline asks for every
    /// block on every render (`stemColor(for:)`…), which made a render O(N²): ~200 ms of frozen
    /// window after a cut on a 1 250-object project. The threshold keeps the old cost where
    /// `find` alternates with mutations (a loop of `update` + `find`), which would otherwise
    /// rebuild an index per iteration for a single read.
    func find(id: UUID) -> SoundObject? {
        // Read through the observable property, index or not: a view that finds its object here
        // must keep depending on `items` (the index itself is @PerceptionIgnored).
        let roots = items
        if let findIndex { return findIndex[id] }
        findsSinceMutation += 1
        if findsSinceMutation > 8 {
            var index: [UUID: SoundObject] = [:]
            func add(_ arr: [SoundObject]) {
                for item in arr {
                    index[item.id] = item
                    if case .group(let children, _) = item.kind { add(children) }
                }
            }
            add(roots)
            findIndex = index
            return index[id]
        }
        func search(in arr: [SoundObject]) -> SoundObject? {
            for item in arr {
                if item.id == id { return item }
                if case .group(let children, _) = item.kind,
                   let found = search(in: children) { return found }
            }
            return nil
        }
        return search(in: roots)
    }

    @discardableResult
    func update(id: UUID, transform: (inout SoundObject) -> Void) -> Bool {
        func apply(in arr: inout [SoundObject]) -> Bool {
            for i in arr.indices {
                if arr[i].id == id { transform(&arr[i]); return true }
                if case .group(var children, let isExpanded) = arr[i].kind {
                    if apply(in: &children) {
                        arr[i].kind = .group(children: children, isExpanded: isExpanded)
                        return true
                    }
                }
            }
            return false
        }
        return apply(in: &items)
    }

    /// `update(id:)` for a SET of objects: ONE traversal of the tree and ONE write of `items`
    /// (hence ONE `didSet`), where K calls of `update(id:)` walk the tree K times and, for a child
    /// of a nested group, copy each enclosing `children` array K times (O(K·N)). Returns how many
    /// objects were transformed; an id that no longer exists is skipped. `transform` runs on a
    /// group AND on its descendants when both are in `ids`. Nothing here reads `laneEntries`, and
    /// nothing else is written: the caller pushes to the engine and propagates AFTER, in one pass.
    @discardableResult
    func updateMany(_ ids: Set<UUID>, transform: (inout SoundObject) -> Void) -> Int {
        guard !ids.isEmpty else { return 0 }
        func apply(in arr: inout [SoundObject]) -> Int {
            var count = 0
            for i in arr.indices {
                if ids.contains(arr[i].id) { transform(&arr[i]); count += 1 }
                if case .group(var children, let isExpanded) = arr[i].kind {
                    let inner = apply(in: &children)
                    if inner > 0 {
                        arr[i].kind = .group(children: children, isExpanded: isExpanded)
                        count += inner
                    }
                }
            }
            return count
        }
        return apply(in: &items)
    }

    // MARK: - Internal helpers

    /// The document window, remembered. It is NOT `NSApp.mainWindow`: that one is nil while a
    /// panel is on screen (a "Save as…" above all), where the title would land nowhere and only
    /// catch up at the NEXT save — and it is a PLUGIN'S EDITOR as soon as a knob has been
    /// touched (JUCE's `OBJPluginEditorWindow`, or ours @see
    /// `BuiltInPluginEditorWindowController`), which would then wear the project's name and its
    /// proxy icon.
    @PerceptionIgnored weak var titledWindow: NSWindow? = nil

    /// The identifier SwiftUI gave that window, READ and never written (it is what SwiftUI
    /// restores frames by). Only there to find the window again if the weak reference has gone.
    @PerceptionIgnored private var documentWindowIdentifier: NSUserInterfaceItemIdentifier? = nil

    /// The window to title: the one remembered, or the one bearing the identifier noted at the
    /// time of adoption. Nil before the adoption — and with no window at all (`--headless`).
    private var documentWindow: NSWindow? {
        if let window = titledWindow { return window }
        guard let id = documentWindowIdentifier else { return nil }
        titledWindow = NSApp.windows.first { $0.identifier == id }
        return titledWindow
    }

    /// Remembers the window the `WindowGroup` opened. Called at the first `onAppear`: at that
    /// moment the app has that window and no other — no plugin editor can exist yet — which is
    /// what makes the identification safe. The window may not be there at the very first pass,
    /// hence the few attempts (the same pattern as `ContentView.releaseInitialTextFocus`).
    func adoptDocumentWindow(attempt: Int = 0) {
        if let window = NSApp.windows.first(where: {
            $0.styleMask.contains(.titled) && $0.contentView != nil && !($0 is NSPanel)
        }) {
            titledWindow = window
            documentWindowIdentifier = window.identifier
            updateWindowTitle()
            updateWindowSubtitle()
            return
        }
        guard attempt < 10 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.adoptDocumentWindow(attempt: attempt + 1)
        }
    }

    func updateWindowTitle() {
        guard let window = documentWindow else { return }
        window.title = isDirty ? "\(projectName) •" : projectName
        // The project's file, which is what earns the window the proxy icon macOS gives a
        // document for free: ⌘-click (and right-click) on the title drops down the folders
        // holding the project, and choosing one opens it in the Finder. Nil as long as nothing
        // has been saved — there is no place to show yet.
        window.representedURL = projectURL
        // Re-asserted here too: a title change (a tab switch, a Save As) does not itself touch
        // the subtitle, but AppKit's own redraw of the title area is what makes this the moment
        // to make sure it still agrees.
        updateWindowSubtitle()
    }

    /// The one owner of the grey device label (@see `TitleBarDeviceLabel`) for this window's
    /// whole life — a document has exactly one titled window (@see `titledWindow`), so one
    /// instance is all this ever needs.
    @PerceptionIgnored private let audioDeviceLabel = TitleBarDeviceLabel()

    /// The audio device really in use, in grey, beside the title (`TitleBarDeviceLabel`, a
    /// SECOND text field laid by hand — @see plan_titlebar_audio_device.md §4a/4b: measured
    /// that `NSWindow.subtitle` fuses onto the title's own field, one colour for both, which is
    /// why the audio text no longer lives there). Read from `AudioDeviceStatus.shared`, the SAME
    /// object `audio.status` answers from: the title can never say something the API does not.
    func updateWindowSubtitle() {
        guard let window = documentWindow else { return }   // nil headless: nothing to do
        // Never anything but empty here again — 4a's inline fusion is exactly what made it
        // ungreyable on its own.
        if window.subtitle != "" { window.subtitle = "" }
        audioDeviceLabel.attach(to: window)
        audioDeviceLabel.setText(AudioDeviceStatus.shared.text)
    }

    /// What the grey label ACTUALLY shows right now — `nil` when nothing is (no title field
    /// found, or the window too narrow to fit even a truncated word of it). This is what
    /// `audio.status`'s `window_subtitle` answers: never the text that was asked for, if the
    /// hand would see nothing of it.
    var displayedAudioDeviceText: String? { audioDeviceLabel.displayedText }

    #if DEBUG
    /// DEBUG/SPIKE ONLY (@see plan_titlebar_audio_device.md §4a): every `NSTextField` in the
    /// window's title-bar chrome (its `NSThemeFrame`, walked whole EXCEPT `contentView` — the
    /// SwiftUI content, which is not what this is measuring), with its frame converted to WINDOW
    /// coordinates. Answers whether `NSWindow.subtitle` draws inline to the right of the title
    /// (one text field's frame beside the other's, same y) or stacked below it (different y) —
    /// measured rather than guessed, on this exact toolbar-less `WindowGroup` window.
    func debugTitlebarTextFields() -> [(value: String, x: Double, y: Double, width: Double, height: Double)] {
        guard let window = documentWindow, let content = window.contentView,
              let themeFrame = content.superview else { return [] }
        var found: [(String, Double, Double, Double, Double)] = []
        func walk(_ view: NSView) {
            if view === content { return }
            if let field = view as? NSTextField {
                let frame = field.convert(field.bounds, to: nil)
                found.append((field.stringValue, frame.origin.x, frame.origin.y,
                              frame.width, frame.height))
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(themeFrame)
        return found
    }

    /// DEBUG/measurement only, @see `TitleBarDeviceLabel.debugInfo()`: the grey label's own
    /// frame, colour and hidden state, plus the title field's frame it is laid beside.
    func debugAudioDeviceLabel() -> TitleBarDeviceLabel.DebugInfo {
        audioDeviceLabel.debugInfo()
    }
    #endif

    /// Adds a `.clip` object to the engine at its ABSOLUTE position, on its own track.
    /// Includes volume/pan/fades/speed/reverse/plugins. Does NOT handle membership of a
    /// group or a stem (the routing — assignObject:toGroupFolder: / assignObjects:toStemID:
    /// — is laid by the caller). Reused for top-level clips AND for children of groups
    /// (a child = a top-level clip + an assign into the folder).
    /// `lane` forces the engine lane (the carrying track): used for a child of a group, whose
    /// model lane is relative to the group — it is then born on the group's lane before
    /// being moved into its ContainerClip.
    func engineAddClip(_ object: SoundObject, lane: Int? = nil) {
        guard let engine,
              case .clip(let filePath, let sourceOffset, _, let speedRatio, let isReversed) = object.kind
        else { return }
        // A PICTURE (an imported video's image) never reaches the engine: it makes no sound, and the
        // engine would read the movie's audio or refuse the format. It lives in the model alone — the
        // engine-side twin of a missing file's ghost, which every site already tolerates.
        guard !object.isPicture else { return }
        let data = OBJSoundObjectData()
        data.lane         = lane ?? object.lane
        data.filePath     = filePath
        data.startTime    = object.startTime
        data.duration     = object.duration
        data.volume       = engineVolume(for: object)
        data.pan          = object.pan
        data.fadeIn       = object.fadeIn
        data.fadeOut      = object.fadeOut
        data.sourceOffset = sourceOffset
        // The channel choice of a stereo clip is born WITH the clip: every path that recreates one
        // (an undo that rebuilds, a paste, a project load, a relink) goes through here, so none of
        // them has to remember to push it afterwards. @see EditViewModel+ChannelMode
        data.channelMode  = object.channelMode.engineCode
        engine.addSoundObject(data, withID: object.id.uuidString)
        if isReversed      { engine.updateIsReversed(true, forID: object.id.uuidString) }
        if speedRatio != 1.0 { engine.updateSpeedRatio(speedRatio, forID: object.id.uuidString) }
        // Reverse: the offset laid by `addSoundObject` has been turned round by Tracktion according to ITS
        // rule (and even before knowing the speed). The model's is laid again, converted
        // into the reversed convention — otherwise a reversed clip reloaded did not enter its
        // file at the right place. A no-op for clips played forwards, hence the test.
        // Loop: `addSoundObject` never lays the loop range — only `updatePosition`
        // does — so an object freshly created with the loop already active needs this
        // same corrective pass.
        // A start BELOW ZERO: `addSoundObject` lays the position itself, and Tracktion clamps a
        // negative start while keeping the offset — the clip then plays the head of its file at
        // t=0 (@see OBJEngineCore `_headCutMap`). `updatePosition` is where that is translated
        // into a source offset, and it runs here AFTER the speed and the reverse, which it needs.
        // It is the ordinary state of a child whose group was cropped then brought back to 0,
        // so it is also the state a project RELOADS in.
        // A fresh engine clip knows no curve yet, whatever was handed to the one before it.
        pushedSpeedWarps[object.id] = nil
        if object.hasSpeedCurve { syncSpeedWarpToEngine(object, immediately: true) }
        if isReversed || object.loopEnabled || object.startTime < 0 || object.hasSpeedCurve {
            let loopBounds = clipLoopFileBounds(object)
            engine.updatePosition(object.startTime, duration: object.duration,
                                  sourceOffset: sourceOffset, loopEnabled: object.loopEnabled,
                                  loopRangeStart: loopBounds.start, loopRangeEnd: loopBounds.end,
                                  forID: object.id.uuidString)
        }
        // An ARA source (Melodyne) plays THROUGH the clip: set before the chain is compiled, so the
        // FX come after it. A project load queues it (the expensive phase), anything else sets it now.
        if object.araSource != nil { scheduleChainCompile(.ara(object)) }
        // Compiles as well when the chain holds ONLY trim gains (with no plugin):
        // otherwise the synoptic's trims were never reapplied on loading/pasting.
        if object.needsChainCompile { scheduleChainCompile(.plugins(object)) }
    }

    /// Adds a `.midiClip` object to the engine: ContainerClip + a child MIDI clip + the instrument
    /// (index 0 of the container's chain) + the notes + the FX. The same contract as `engineAddClip` (no
    /// group/stem routing; laid by the caller), `lane` included.
    /// See [[project_midi_integration]].
    func engineAddMidiClip(_ object: SoundObject, lane: Int? = nil) {
        guard let engine, case .midiClip = object.kind else { return }
        let data = OBJSoundObjectData()
        data.lane         = lane ?? object.lane
        data.filePath     = ""
        data.startTime    = object.startTime
        data.duration     = object.duration
        data.volume       = engineVolume(for: object)
        data.pan          = object.pan
        data.fadeIn       = object.fadeIn
        data.fadeOut      = object.fadeOut
        data.sourceOffset = 0
        engine.addMidiClip(data, withID: object.id.uuidString)
        // The native mute of an empty clip follows the listening state from the very first block
        // (a reload, a paste into a muted group): `refreshAudibility` re-pushes it for everyone later.
        pushNativeMidiMute(of: object)
        scheduleChainCompile(.instrument(object))
        syncMidiNotes(object)
        // An object freshly created with the loop already active (paste/duplication): `addMidiClip`
        // never lays the loop range, only `updateLoopEnabled`/`updateLoopRange` normally
        // do. @see [[loop-item-plan]]
        syncMidiLoop(object)
        // A start BELOW ZERO, exactly as in `engineAddClip`: `addMidiClip` lays the position
        // itself and Tracktion clamps it, which would carry every note forward by the cut.
        // `updatePosition` translates it into the clip's offset (the notes are read relative to
        // its start). @see OBJEngineCore `_headCutMap`
        if object.startTime < 0 {
            engine.updatePosition(object.startTime, duration: object.duration,
                                  sourceOffset: 0, loopEnabled: false,
                                  loopRangeStart: 0, loopRangeEnd: 0,
                                  forID: object.id.uuidString)
        }
        if object.needsChainCompile { scheduleChainCompile(.plugins(object)) }
    }

    /// (Re)pushes the MIDI clip's notes to the engine (replacing the MidiList). Timing in BEATS.
    func syncMidiNotes(_ object: SoundObject) {
        guard let engine, case .midiClip = object.kind else { return }
        // `startBeat < 0` = a note masked by the left trim (it still lives in the model,
        // reopening the edge gives it back). It is not pushed: the engine has nothing to do with a
        // negative beat position, and the DAW convention has it that a note whose attack is
        // trimmed is not re-triggered at the edge. Nor is one lying on the clip's very END (within the
        // float's noise): it belongs to what follows, and a rounding would let a blip of it through.
        // A DISABLED note is not pushed either: kept in the model, silent everywhere the engine
        // renders (playback, export, consolidation).
        // A LOOPING clip: the pattern in its own frame (@see syncMidiLoop), whatever its window shows.
        let playing: [MidiNote]
        if let r = object.loopMarkerLocalRange {
            playing = MidiContentWindow.patternNotes(object.midiNotes, loopIn: beatsFromSeconds(r.start),
                                                     loopOut: beatsFromSeconds(r.end))
        } else {
            let end = beatsFromSeconds(object.duration)
            playing = object.midiNotes.filter { $0.startBeat >= 0 && abs($0.startBeat - end) > 1e-6 }
        }
        let notes: [[String: Any]] = playing.filter { !$0.disabled }.map { n in
            ["pitch": n.pitch, "start": n.startBeat, "length": n.lengthBeats, "velocity": n.velocity]
        }
        // The expressions over what the engine plays of the clip: its window, or the pattern its loop repeats
        // (in the same frame as the pattern's notes, @see MidiContentWindow.engineLoop).
        var played: [MidiExpressionLane]
        if let r = object.loopMarkerLocalRange {
            let loopIn = beatsFromSeconds(r.start), loopOut = beatsFromSeconds(r.end)
            played = MidiExpressions.played(object.midiExpressions, from: loopIn, to: loopOut)
            played = MidiExpressions.shifted(played, by: -MidiContentWindow.engineLoop(loopIn: loopIn, loopOut: loopOut).lift)
        } else {
            played = MidiExpressions.played(object.midiExpressions, from: 0, to: beatsFromSeconds(object.duration))
        }
        let expressions: [[String: Any]] = played.map { l in
            var d: [String: Any] = ["points": l.points.flatMap { [$0.beat, Double($0.value)] }]
            switch l.kind {
            case .controller(let n): d["type"] = n
            case .pitchBend: d["type"] = 0x1005
            case .channelPressure: d["type"] = 0x1007
            case .polyPressure(let p): d["type"] = 0x1004; d["note"] = p
            }
            return d
        }
        engine.setMidiNotes(notes, expressions: expressions, forID: object.id.uuidString)
    }

    /// Adds an `.aux` object to the engine: a ContainerClip marked as an aux bus + fader + FX. Like
    /// `engineAddClip`, it does not handle group/stem membership (laid by the caller).
    /// `lane`: the aux's if it is top-level, the GROUP's if it enters one — in the
    /// latter case it only passes through the track before assignObject moves it.
    func engineAddAux(_ object: SoundObject, lane: Int? = nil) {
        guard let engine, case .aux = object.kind else { return }
        engine.createAux(object.id.uuidString, lane: lane ?? object.lane)
        engine.updateVolume(engineVolume(for: object), pan: object.pan,
                            forID: object.id.uuidString)
        syncAuxWindow(object)
        if object.needsChainCompile { scheduleChainCompile(.plugins(object)) }
    }

    /// The "infinite" window end pushed to the engine for an infinite bus: a very large value (s)
    /// → the gate stays open over the whole practical length of a project.
    static let infiniteWindowEnd: Double = 1_000_000_000

    /// Pushes the aux's bounds (window) + fades: fadeIn = the entry gate, fadeOut = the tail (exit).
    /// An aux marked INFINITE ignores start/end: a [0, ∞) window, with no fades → a bus always active.
    /// So does an aux hosted by a group a direct solo is holding open, for as long as it holds it:
    /// the soloed child is heard WITH its send (@see soloOpensWindow).
    func syncAuxWindow(_ object: SoundObject) {
        guard case .aux = object.kind else { return }
        if object.isInfinite || soloOpensWindow(of: object) {
            engine?.updateAuxWindow(object.id.uuidString,
                                    start: 0, end: Self.infiniteWindowEnd,
                                    fadeIn: 0, fadeOut: 0)
        } else {
            engine?.updateAuxWindow(object.id.uuidString,
                                    start: object.startTime, end: object.startTime + object.duration,
                                    fadeIn: object.fadeIn, fadeOut: object.fadeOut)
        }
    }

    /// (Re)pushes to the engine the sends of a sender towards its auxes. They are part of the bridge
    /// plan, laid by the coalesced `syncBridge` (one pass for the lot, the plan deciding what is
    /// accepted); an object with no send costs nothing.
    func syncSends(_ object: SoundObject) {
        guard !object.sends.isEmpty else { return }
        scheduleBridgeSync()
    }

    func syncAdd(_ object: SoundObject) {
        guard let engine else { return }
        switch object.kind {
        case .clip where object.isPicture:
            break   // a picture has no engine object (@see engineAddClip)
        case .clip:
            engineAddClip(object)
            if let sid = object.stemID {
                engine.assignObjects([object.id.uuidString], toStemID: sid.uuidString)
            }
            syncSends(object)
        case .midiClip:
            engineAddMidiClip(object)
            if let sid = object.stemID {
                engine.assignObjects([object.id.uuidString], toStemID: sid.uuidString)
            }
            syncSends(object)
        case .aux:
            engineAddAux(object)
            if let sid = object.stemID {
                engine.assignObjects([object.id.uuidString], toStemID: sid.uuidString)
            }
        case .group(let children, _):
            syncAddGroup(object, children: children, parentGroupID: nil, absoluteParentStart: 0)
        }
        // The plugins carrying the curves have just been born: push again from the model.
        // (The sends of an aux not created yet will be caught up by `resyncAllSends`.)
        pushAutomationTree(object)
        pushFadeCurveTree(object)
    }

    /// Pushes the SHAPE of the two fades, for the object and every descendant. It travels beside
    /// `pushAutomationTree` and for the same reason: a shape lives in the ObjWindowFade plugin,
    /// which is reborn with the object, and every site that lays a fade LENGTH (`setWindowForKey:`)
    /// says nothing of the shape. Re-pushing from the model systematically, here and after each
    /// geometry change, is what keeps the two from drifting apart. Two families and two bends:
    /// cheap enough to do without asking whether it was needed.
    func pushFadeCurveTree(_ object: SoundObject) {
        engine?.updateFadeCurves(in: object.fadeInCurve.shape.engineCode,
                                 amountIn: Float(object.fadeInCurve.amount),
                                 out: object.fadeOutCurve.shape.engineCode,
                                 amountOut: Float(object.fadeOutCurve.amount),
                                 forID: object.id.uuidString)
        if case .group(let children, _) = object.kind {
            for child in children { pushFadeCurveTree(child) }
        }
    }

    func syncPosition(_ object: SoundObject) {
        switch object.kind {
        case .clip(_, let sourceOffset, _, _, _):
            // The speed curve first: the bridge reads it to lay the offset (@see EditViewModel+Speed).
            syncSpeedWarpToEngine(object)
            // An ABSOLUTE position, including for a child of a group (its ContainerClip has a
            // null offset → local time = edit time).
            let loopBounds = clipLoopFileBounds(object)
            engine?.updatePosition(object.startTime, duration: object.duration,
                                   sourceOffset: sourceOffset, loopEnabled: object.loopEnabled,
                                   loopRangeStart: loopBounds.start, loopRangeEnd: loopBounds.end,
                                   forID: object.id.uuidString)
            // A lane = a track: changing lane moves the clip to another carrying track.
            // A no-op on the engine side if the lane has not moved, or if the object lives inside a group.
            engine?.setLane(object.lane, forID: object.id.uuidString)
        case .midiClip:
            // A MIDI object = a ContainerClip + a child MIDI clip; no source offset. The engine
            // realigns the container's span on the clip that was moved.
            engine?.updatePosition(object.startTime, duration: object.duration,
                                   sourceOffset: 0, loopEnabled: false,
                                   loopRangeStart: 0, loopRangeEnd: 0, forID: object.id.uuidString)
            // Its loop with it: the bounds follow the left edge (a trim, a cut, an undo), and the phase
            // is laid on the offset the position has just written.
            syncMidiLoop(object)
            // And its lane moves it to another carrying track, like an audio clip (a no-op if it is
            // the child of a group: it then lives in the group's container).
            engine?.setLane(object.lane, forID: object.id.uuidString)
        case .aux:
            // An aux's "position" is its window — that is what bounds its return.
            syncAuxWindow(object)
            // And its lane is pushed to the engine as for any top-level object: it only serves
            // the track allocation there (a no-op if it is the child of a group — it then lives in the
            // container, which has no track of its own).
            engine?.setLane(object.lane, forID: object.id.uuidString)
        case .group(let children, _):
            // A group's folder has NO timeline position (a double identity: the position
            // is a pure model fact). Moving a group = repositioning its descendant clips,
            // whose absolute startTime has already been updated in the model (shiftStartTimes).
            repositionDescendantClips(children)
            // The group's ContainerClip follows its lane (its children travel with it).
            engine?.setLane(object.lane, forID: object.id.uuidString)
            // The group's bounds (window) have moved → update the window+fade plugin.
            syncGroupWindow(object)
        }
        // The points are stored in RELATIVE time: moving or trimming the object does not touch them,
        // but changes their EDIT time. Hence the systematic push again, here and nowhere else —
        // `syncPosition` is the one way through for every geometry change (a move, a trim, a lane,
        // entering/leaving a group). The whole tree for a group: its children have moved with it.
        pushAutomationTree(object)
        // The fades' SHAPES take the same road, and for the same reason: every geometry change
        // relays the window's bounds and its two fade LENGTHS to the engine, and none of them
        // carries the shape.
        pushFadeCurveTree(object)
    }

    /// Pushes to the engine the absolute position of every descendant clip (sub-groups included).
    func repositionDescendantClips(_ children: [SoundObject]) {
        for child in children {
            switch child.kind {
            case .clip(_, let so, _, _, _):
                let loopBounds = clipLoopFileBounds(child)
                engine?.updatePosition(child.startTime, duration: child.duration,
                                       sourceOffset: so, loopEnabled: child.loopEnabled,
                                       loopRangeStart: loopBounds.start, loopRangeEnd: loopBounds.end,
                                       forID: child.id.uuidString)
            case .midiClip:
                engine?.updatePosition(child.startTime, duration: child.duration,
                                       sourceOffset: 0, loopEnabled: false,
                                       loopRangeStart: 0, loopRangeEnd: 0, forID: child.id.uuidString)
            case .aux:
                syncAuxWindow(child)
            case .group(let grandchildren, _):
                repositionDescendantClips(grandchildren)
                // The window (gate) of a SUB-group is in seconds: without this push it stayed
                // on the bounds from BEFORE the parent's move (or the tempo remap), and the
                // engine cut the sub-group's inside at the old bounds — invisible on
                // screen (the model, for its part, is right) and "repaired" by a plain reload,
                // which goes through syncAddGroup again.
                syncGroupWindow(child)
            }
        }
    }

    /// Realigns the model on the engine after a tempo remap (BPM mode).
    ///
    /// `remapRatio` = the old tempo / the new tempo, that is the time-stretching factor.
    /// - An audio / MIDI clip: its position re-read from the engine (the truth), which has remapped the tracks.
    /// - A MIDI clip: its LENGTH is musical (notes in beats) → its duration in seconds follows
    ///   the ratio, otherwise the block keeps its earlier dimensions while the notes move.
    /// - An aux: its window is a pure MODEL fact (no engine clip) → stretched by the ratio.
    /// - The curves and the marks of those two and of a group, held in seconds from the object, stretch
    ///   with it (audit 2026-11-16 #3). An AUDIO clip's do not: its matter keeps its length.
    /// - A group: its START is a musical anchor (stretched by the ratio), but its END realigns
    ///   on the real end of its content when the window already matched it — an audio clip
    ///   keeps its length (autoTempo off), so an end simply stretched would cut its tail
    ///   when the tempo goes up. A deliberately wider window ⇒ the stretching is kept.
    /// The windows pushed to the engine (ObjWindowFade, in seconds) do not follow the remap:
    /// they are all pushed again at the end of the pass.
    func resyncPositionsFromTracktion(remapRatio: Double = 1.0) {
        guard let engine else { return }
        let scale = (remapRatio.isFinite && remapRatio > 0) ? remapRatio : 1.0
        // The tolerance for judging that a window "matches" its content (floating-point rounding).
        let hugEps = 0.001
        // A clip's start after the remap. The engine's clip is the authority — except for a clip that
        // starts BELOW zero (a child of a cropped group): the engine holds it brought up to 0 with
        // its head cut, so the remap cannot move it and reading it back gives the old start. Its
        // true start is stretched here like every other time (audit 2026-11-16 #6), and the
        // `syncPosition` below hands the engine the new head cut. -1 = no engine clip (a ghost).
        func remappedStart(_ o: SoundObject) -> Double {
            // The Rust engine holds no clip to read back: it plays the document, and the document is remapped here.
            if o.startTime < 0 || (OBJRustEngine.current() != nil && !o.isPicture) { return o.startTime * scale }
            let t = engine.getClipStartTime(forID: o.id.uuidString)
            return t >= 0 ? t : o.startTime
        }
        func resync(in arr: inout [SoundObject]) {
            for i in arr.indices {
                switch arr[i].kind {
                case .clip:
                    arr[i].startTime = remappedStart(arr[i])
                case .midiClip:
                    arr[i].startTime = remappedStart(arr[i])
                    if scale != 1 {
                        arr[i].duration = max(0.01, arr[i].duration * scale)
                        // The loop is musical too (the engine keeps it in beats): its bounds, in
                        // local seconds, stretch with the block or they would name another place.
                        arr[i].scaleLoopRange(by: scale)
                        arr[i].scaleCurvesAndMarkers(by: scale)
                    }
                case .aux:
                    if scale != 1 {
                        arr[i].startTime *= scale
                        arr[i].duration = max(0.01, arr[i].duration * scale)
                        arr[i].scaleCurvesAndMarkers(by: scale)
                    }
                case .group(var children, let isExpanded):
                    // The bounds BEFORE the remap: they say whether the window matched its content exactly.
                    let oldStart = arr[i].startTime
                    let oldEnd   = oldStart + arr[i].duration
                    let oldHi    = children.map { $0.startTime + $0.duration }.max()
                    // Descending first: the end realigns on children ALREADY remapped.
                    resync(in: &children)
                    arr[i].kind = .group(children: children, isExpanded: isExpanded)
                    guard scale != 1 else { break }
                    let newStart = oldStart * scale
                    var newEnd   = newStart + arr[i].duration * scale
                    if let oldHi, let newHi = children.map({ $0.startTime + $0.duration }).max(),
                       abs(oldEnd - oldHi) <= hugEps {
                        newEnd = newHi
                    }
                    arr[i].startTime = newStart
                    arr[i].duration  = max(0.01, newEnd - newStart)
                    // A looping group's IN/OUT bounds are LOCAL seconds (0 = its start): its content
                    // has been stretched by the ratio, so they follow, or the period `syncGroupWindow`
                    // hands the engine stayed the old one — the loop kept its old length over a
                    // content that had moved apart.
                    arr[i].scaleLoopRange(by: scale)
                    arr[i].scaleCurvesAndMarkers(by: scale)
                }
            }
        }
        batchItemsMutation { resync(in: &items) }
        // The engine gates/windows are in seconds: they stay on the old bounds
        // after the remap → push the positions + windows again (recursive over the groups).
        if scale != 1 {
            for obj in items { syncPosition(obj) }
        }
    }

    /// Time mode: the tempo changes and NOTHING moves in seconds (M-MID-02). A MIDI clip's content is counted in
    /// beats, on the engine side as on the model side: it is counted again at the new tempo, so that every note
    /// keeps its second. The clip, its length, its loop and its curves are in seconds and stay as they are.
    ///
    /// A loop take stops looking at its shared capture, which the other takes and the undo still read at the
    /// earlier tempo: it keeps all of it, masked on either side of its window (@see absorbingMidiSequence).
    func recountMidiBeats(by ratio: Double) {
        guard ratio.isFinite, ratio > 0, ratio != 1 else { return }
        var touched: [SoundObject] = []
        func recount(in arr: inout [SoundObject]) {
            for i in arr.indices {
                switch arr[i].kind {
                case .midiClip:
                    arr[i] = absorbingMidiSequence(arr[i])
                    arr[i].scaleMidiBeats(by: ratio)
                    touched.append(arr[i])
                case .group(var children, let isExpanded):
                    recount(in: &children)
                    arr[i].kind = .group(children: children, isExpanded: isExpanded)
                case .clip, .aux:
                    break
                }
            }
        }
        batchItemsMutation { recount(in: &items) }
        // The engine holds the notes in beats and the clip's own window with them: both are laid again.
        for obj in touched {
            syncMidiNotes(obj)
            syncMidiLoop(obj)
            engine?.updatePosition(obj.startTime, duration: obj.duration,
                                   sourceOffset: 0, loopEnabled: false,
                                   loopRangeStart: 0, loopRangeEnd: 0, forID: obj.id.uuidString)
        }
    }
}
