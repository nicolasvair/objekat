import Foundation
import SwiftUI

// MARK: - Project document

struct ProjectDocument: Codable {
    /// The format notice, written at the head of the file. Under the `_readme` key: the keys are
    /// sorted on encoding and '_' comes before every lowercase letter, so it places itself FIRST —
    /// a reader (human or model) meets it before anything else. Optional on decoding: a file that
    /// hasn't got it reads as before. See `SessionSchema`.
    var schemaNote: [String]? = nil
    /// Derived from `SessionSchema`: bumping the format forces you to open the file that carries
    /// the notice, and therefore to see the text you are making obsolete.
    var version: Int = SessionSchema.formatVersion
    var items: [SoundObject]
    /// What the Rust engine is told under a solo (@see EditViewModel.underListening). NEVER in a file: nil in every
    /// document that is saved, parked or read.
    var listening: RustListening? = nil
    /// What the Rust engine adds to the bends of the clips that follow the reference (@see EditViewModel.tuningForEngine). NEVER in a
    /// file either.
    var tuning: [String: [[Double]]]? = nil
    var stems: [Stem]?
    var tempo: Double?
    var timeSigNumerator: Int?
    var timeSigDenominator: Int?
    /// Written when the tempo or the time signature varies (format 61); the three keys above then say what the map opens with.
    var tempoMap: TempoMap?
    var gridMode: GridMode?
    /// Whether the snap is on, as the project was left. It is a PROJECT's setting and not a
    /// preference of the app: a session built off the grid is meant to reopen off the grid, and
    /// nobody should have to turn the snap off again on every open. nil/absent (an older file, and
    /// the app's own start) ⇒ ON, which is where a fresh project begins.
    var snapEnabled: Bool?
    /// Whether time was LOCKED (moves vertical only, @see EditViewModel.timeLocked) as the project
    /// was left. A project's setting, like the snap. Written only when on; absent ⇒ off.
    var timeLocked: Bool?
    /// The pitch grid of the MPE clips (optional, added within format 60). nil/absent ⇒ the defaults.
    var pitchGrid: PitchGridSettings?
    /// The registry of the consolidated objects referenced by `SoundObject.consolidateID` in
    /// `items`. nil/absent ⇒ none.
    var consolidateDefinitions: [ConsolidateDefinition]?
    /// The registry of the FX links (bins of shared plugins) that `items`' and `stems`' chains
    /// refer to through `ObjectPlugin.fxBlock`. nil/absent ⇒ none. See `FXLink`.
    var fxLinks: [FXLink]?
    /// The state of the timeline view at the time of saving (H zoom = px/s, V zoom = block
    /// height, scroll position). All optional: an earlier project leaves them at nil and the
    /// view keeps its default values. See `ViewportState`.
    var viewport: ViewportState?
    /// The left panel's width and active tab. Purely visual, like the viewport (changing them never marks
    /// the project modified). nil/absent ⇒ a project from before the field: the app's last used width and the
    /// default tab. See `LeftPanelState`.
    var leftPanel: LeftPanelState?
    /// The objects whose synoptic was left on Image (they have a sound too, and open on Sound otherwise). Purely
    /// visual, like the left panel. Strings, so that a bad entry never costs the project. nil/absent ⇒ none.
    /// See `SynopticSide`.
    var imageSynoptics: [String]?
    /// The rows of the marker band — named points and regions, laid on showable/hideable layers.
    /// Purely visual: nothing here reaches the engine. nil/absent ⇒ none. See `MarkerLane`.
    var markerLanes: [MarkerLane]?
    /// The free texts laid on the timeline. Beside `items` and not inside it: a comment carries no
    /// sound and has no engine object. nil/absent ⇒ none. See `TimelineComment`.
    var comments: [TimelineComment]?
    /// Settings a script canvas keeps IN THE PROJECT, keyed by the canvas's `remember` key: today the
    /// monitoring level of the spectral editor. A listening preference, so purely visual like the
    /// viewport (changing it never marks the project modified). nil/absent ⇒ none. See
    /// `CanvasProjectSettings`.
    var canvasSettings: [String: CanvasProjectSettings]?
    /// The card's recording inputs as this project knows them: the stereo pairs declared and the names
    /// given (format 33). nil/absent ⇒ none (every session written before). See `RecordInputsConfig`.
    var recordInputs: RecordInputsConfig?
    /// The FX on the card's inputs and the instruments on the MIDI inputs (docs/plan_groupes_midi.md, E9): what is HEARD of
    /// an input, never what is recorded. Added within format 36 (an older build ignores the key). nil/absent ⇒ none.
    /// See `InputChains`.
    var inputChains: InputChains?
    /// The MIDI sequences the takes of a recording through a loop look through (format 37, @see `MidiSequenceWindow`):
    /// only the ones a `midiClip`'s `midiSequence` still names. nil/absent ⇒ none (every session written before).
    var midiSequences: [MidiSequence]?
    /// The control mappings (format 40, docs/plan_midi_mapping.md): which controller (a MIDI CC or note, a key) drives which
    /// parameter, switch or action — FIXED targets (UUIDs), outside the undo. nil/absent ⇒ none (every session written
    /// before). See `ControlMapping`.
    var controlMappings: [ControlMapping]?
    /// The last settings of the export window for THIS project (format 41): scope, ticked regions, format, rates,
    /// name templates, folder… Every field optional; outside the undo and never marks the project modified.
    /// nil/absent ⇒ the project has no opinion (every session written before). See `ExportProjectPrefs`.
    var exportPrefs: ExportProjectPrefs?
    /// The project's OSC (format 46): listening on or off, the two ports. nil/absent ⇒ off, 8000 / 9000.
    var osc: OSCSettings?
    /// The project's custom-script bindings (format 47), by script folder. nil/absent ⇒ none. See `CustomScriptBinding`.
    var customScripts: [String: CustomScriptBinding]?
    /// What the extensions keep in the project (M-CTL-16), by folder: { name, tool?, panel?, data? }. Raw JSON, so that nothing
    /// an extension wrote is lost, or stops a project from opening, when it is not there. Added within format 57 (an older
    /// build ignores the key). nil/absent ⇒ none. See `EditViewModel+ExtensionParts`.
    var extensions: JSONValue?
    /// The locked editor windows (format 52), by plugin / ARA source / image effect id. nil/absent ⇒ none.
    /// See `EditorWindowLock`.
    var editorLocks: [String: EditorWindowLock]?
    /// The audio settings locked to the project (format 57): card, input, rate, buffer. nil/absent ⇒ none, the machine's
    /// own are in force. See `AudioLocks`.
    var audioLocks: AudioLocks?

    enum CodingKeys: String, CodingKey {
        case schemaNote = "_readme"
        case version, items, listening, tuning, stems, tempo, timeSigNumerator, timeSigDenominator, tempoMap
        case gridMode, snapEnabled, timeLocked, pitchGrid, viewport, leftPanel, imageSynoptics, markerLanes, comments, fxLinks, canvasSettings, recordInputs, inputChains, midiSequences, controlMappings, exportPrefs, osc, customScripts, extensions, editorLocks, audioLocks
        // The Swift identifier is "consolidated" (@see plan_consolidate.md); the JSON key stays
        // "objectDefinitions" — every session on disk already carries the registry under that
        // key (cas E7: rename the code, never the key).
        case consolidateDefinitions = "objectDefinitions"
    }

    init(items: [SoundObject], stems: [Stem]?,
         tempo: Double? = nil,
         timeSigNumerator: Int? = nil,
         timeSigDenominator: Int? = nil,
         tempoMap: TempoMap? = nil,
         gridMode: GridMode? = nil,
         snapEnabled: Bool? = nil,
         timeLocked: Bool? = nil,
         pitchGrid: PitchGridSettings? = nil,
         consolidateDefinitions: [ConsolidateDefinition]? = nil,
         viewport: ViewportState? = nil,
         leftPanel: LeftPanelState? = nil,
         imageSynoptics: [String]? = nil,
         markerLanes: [MarkerLane]? = nil,
         comments: [TimelineComment]? = nil,
         fxLinks: [FXLink]? = nil,
         canvasSettings: [String: CanvasProjectSettings]? = nil,
         recordInputs: RecordInputsConfig? = nil,
         inputChains: InputChains? = nil,
         midiSequences: [MidiSequence]? = nil,
         controlMappings: [ControlMapping]? = nil,
         exportPrefs: ExportProjectPrefs? = nil,
         osc: OSCSettings? = nil,
         customScripts: [String: CustomScriptBinding]? = nil,
         extensions: JSONValue? = nil,
         editorLocks: [String: EditorWindowLock]? = nil,
         audioLocks: AudioLocks? = nil) {
        self.schemaNote = SessionSchema.note
        self.items = items
        self.stems = stems
        self.tempo = tempo
        self.timeSigNumerator = timeSigNumerator
        self.timeSigDenominator = timeSigDenominator
        self.tempoMap = tempoMap
        self.gridMode = gridMode
        self.snapEnabled = snapEnabled
        self.timeLocked = timeLocked
        self.pitchGrid = pitchGrid
        self.consolidateDefinitions = consolidateDefinitions
        self.viewport = viewport
        self.leftPanel = leftPanel
        self.imageSynoptics = imageSynoptics
        self.markerLanes = markerLanes
        self.comments = comments
        self.fxLinks = fxLinks
        self.canvasSettings = canvasSettings
        self.recordInputs = recordInputs
        self.inputChains = inputChains
        self.midiSequences = midiSequences
        self.controlMappings = controlMappings
        self.exportPrefs = exportPrefs
        self.osc = osc
        self.customScripts = customScripts
        self.extensions = extensions
        self.editorLocks = editorLocks
        self.audioLocks = audioLocks
    }

    /// The document as a file laid down in `projectFolder` writes it: the export window's folder
    /// relative when it lives there (in memory, and in a parked tab's document, it is absolute — the
    /// same boundary the clips' paths cross, @see `ProjectPaths`).
    /// (`encodedSession()` of an UNSAVED project passes "/" as its folder: nothing is inside "/" in the
    /// sense meant here, so the folder is left as it is.)
    func withPortableExportPrefs(projectFolder: URL) -> ProjectDocument {
        guard projectFolder.standardizedFileURL.path != "/" else { return self }
        var d = self
        d.exportPrefs = exportPrefs?.portable(projectFolder: projectFolder)
        return d
    }
}

/// The timeline's zoom and visible area, saved with the project: reopening a project finds it
/// framed as it was left. Purely visual (no effect on the audio render) — changing it therefore
/// does not mark the project "modified".
struct ViewportState: Codable, Equatable {
    var pixelsPerSecond: Double
    var blockHeight: Double
    var scrollX: Double
    var scrollY: Double
}

/// A snapshot of the vertical lane snap (@see VerticalLaneSnap), read by `view.state.vsnap` for a
/// test to verify with no screen. Purely diagnostic — nothing here is persisted, and nothing here
/// writes to the model.
struct VerticalSnapProbe {
    /// The lane area under the sticky header (`viewportHeight − rulerHeight`).
    var availableHeight: Double
    /// The 90 % cap for the current available height.
    var maxBlockHeight: Double
    /// `blockHeight + the 4 pt gap`.
    var laneStep: Double
    /// `blockHeight / availableHeight`.
    var ratio: Double
    /// Whether the snap is active (`ratio > 0.70`).
    var active: Bool
    /// The display row currently framed (nearest to the scroll position) — nil when the snap is
    /// not active, there being no one lane the view is framed on.
    var framedLane: Int?
    /// Whether the scroll position sits exactly on the framed lane's target.
    var onGrid: Bool
    /// An end-of-gesture re-frame (D7, D8) is armed and has not landed yet.
    var pendingFraming: Bool
    var rulerHeight: Double
    var viewportHeight: Double
}

/// What the timeline's hover has resolved, read by `view.state.hover` for a test to verify with no
/// screen (and for a bench to know that a synthetic `input.hover` landed on a block). Purely
/// diagnostic: a copy of state the canvas already keeps for the pointer, nothing here writes.
struct TimelineHoverProbe {
    /// The pointer, in the timeline's CANVAS coordinates; nil = it is not over the timeline.
    var position: CGPoint?
    /// The block aimed at under the Volume / Pan / Stem tools (`toolHoveredID`).
    var toolHoveredID: UUID?
    /// The block aimed at under the selection tool, and the zone of it (`editZoneHover`).
    var editZoneID: UUID?
    var editZone: ClipEditZone?
    /// The cut position under the Cut tool (`cutHover`).
    var cutHoverID: UUID?
    var cutHoverLocalX: Double?
    /// The tool-zone help line shown for the pointer (`toolZoneHelpText`).
    var helpText: String?
    /// The object whose strip the FX tool shows (`FXStripHoverStore`).
    var fxStripID: UUID? = nil
}

// MARK: - Snapshot for undo/redo

struct EditSnapshot {
    var items: [SoundObject]
    // INC 2: a bus's FX chain lives on Stem.plugins → included in the undo. Optional = the
    // snapshots from before this field (none in practice, in-memory) restore the current stems.
    var stems: [Stem]? = nil
    // The consolidated registry: without it, undoing the creation of a consolidated object or a
    // closing (with the revision bumped) left the registry out of step with the restored instances.
    var consolidateDefinitions: [UUID: ConsolidateDefinition]? = nil
    // Tempo / time signature: without them, undoing a tempo change in BPM mode restored the
    // positions from BEFORE the remap while leaving the new tempo — model and grid out of tune.
    var tempoMap = TempoMap(bpm: 120)
    // The marker rows and the comments: they live beside `items`, so nothing else in the snapshot
    // carries them. Restoring them costs nothing on the engine's side — they have no engine object
    // — but leaving them out would make undo silently drop a marker created just before an
    // unrelated gesture. Optional = the snapshots from before this field (in-memory only).
    var markerLanes: [MarkerLane]? = nil
    var comments: [TimelineComment]? = nil
    // The FX links' registry: a bin's output section and definition are read from it when a chain
    // is compiled, so an undo that restored the chains without it would leave the blocks playing
    // the bin as it was AFTER the gesture. Optional = the snapshots from before this field.
    var fxLinks: [FXLink]? = nil
    // The chains of the inputs (plan_groupes_midi.md, E9). Optional = the snapshots that do not carry them leave the live ones.
    var inputChains: InputChains? = nil
    // What the extensions keep in the project (M-CTL-16): theirs is undone with what they did to the objects.
    var extensionData: [String: JSONValue]? = nil
    // What the gesture that FOLLOWS this point did to the mappings (docs/plan_midi_mapping.md 2.17): a cut re-aims, copies or
    // removes the ones aimed at the object it cuts, a hand makes, changes or removes one, and ⌘Z must give them back. Carried by the point TAKEN BEFORE the gesture, applied backwards
    // by an undo and forwards by a redo (the live snapshot a step leaves behind carries the same list, so the opposite
    // step finds it). Empty for every other gesture, hence for almost every snapshot. It is NOT part of what `isPatchable`
    // compares (that is the objects alone): an undo is never turned into a rebuild by it.
    var mappingCuts: [MappingCutEffect] = []
    // The playback loop is outside the history (M-AUD-06), unless the gesture after this point carried it along with
    // time or with the tempo: then the point holds it as it was.
    var loop: LoopState? = nil
    // The consolidated objects OPEN at that moment, the current one last: what `items` shows of them (a stage, mirrors) means
    // nothing without them. A step back or forward restores both, so it can cross an opening or a closing (I-EDI-12).
    var sessions: [ConsolidateEditSession] = []
    // The redo steps this point set aside when it was taken: given back if its gesture changes nothing (M-EDI-26).
    var heldRedo: [EditSnapshot] = []

    /// Would going from one to the other change anything? The held redo is not part of the state.
    func isSameState(as other: EditSnapshot) -> Bool {
        sessions.map(\.token) == other.sessions.map(\.token) && itemsWithoutMirroredContent == other.itemsWithoutMirroredContent
            && stems == other.stems && consolidateDefinitions == other.consolidateDefinitions
            && tempoMap == other.tempoMap
            && markerLanes == other.markerLanes && comments == other.comments && fxLinks == other.fxLinks
            && inputChains == other.inputChains && extensionData == other.extensionData && mappingCuts.isEmpty && other.mappingCuts.isEmpty
            && loop == nil && other.loop == nil
    }

    /// `items` without what the live mirrors hold: it is laid again some time after a gesture, with new ids, and the
    /// content it copies is compared on the open object.
    private var itemsWithoutMirroredContent: [SoundObject] {
        let mirrors = Set(sessions.flatMap { $0.mirrorSnapshots.keys })
        guard !mirrors.isEmpty else { return items }
        func strip(_ list: [SoundObject]) -> [SoundObject] {
            list.map { o in
                guard case .group(let children, let open) = o.kind else { return o }
                var n = o
                n.kind = .group(children: mirrors.contains(o.id) ? [] : strip(children), isExpanded: open)
                return n
            }
        }
        return strip(items)
    }
}

/// A consolidated editing session (an element of `EditViewModel.consolidateEditStack`). Opening a
/// nested consolidated object stacks a child session; closing/cancelling pops it and picks the parent up again.
struct ConsolidateEditSession: Identifiable {
    /// The definition being edited.
    let defID: UUID
    /// The materialised placement (its content replaces this placement in `items` for the length of the session).
    let placementID: UUID
    /// The CONTENT ROOT inside the stage: the one child of the open placement, and the only thing a
    /// closing renders. The placement itself (`placementID`) is the STAGE — the instance level
    /// (@see SoundObject.consolidateStage).
    ///
    /// A `var`: a content that is a lone clip (or MIDI clip, aux) is ENVELOPED in a new neutral group
    /// the first time a sound is added to it (@see `wrapSessionContentInGroup`), and that group is
    /// the content root from then on.
    var contentRootID: UUID
    /// The edit-time instant of the position 0 of the wave the instance read when it was opened:
    /// `startTime − sourceOffset` of the closed placement. The content root was laid to start exactly
    /// there, and a new wave's own zero is measured against it (@see SoundObject.realignedInstance).
    let oldWaveZero: Double
    /// A snapshot of the baked instance BEFORE materialisation (restored as it is by a cancel; also
    /// the undo point of a commit — the instance as it was opened).
    var originalPlacement: SoundObject?
    /// A snapshot of the CONTENT ROOT as laid at opening (its plugin state coming from the sidecar).
    /// Used to detect "no modification" at closing → the re-bake is skipped.
    var openedSubtree: SoundObject?
    /// The OTHER instances, turned into live mirrors for the length of the session: for each, the
    /// `.clip` placement from BEFORE (restored on closing as on cancelling). It is also what
    /// serves as the alignment reference on every re-mirroring — the current mirror is a group, it
    /// no longer has a sourceOffset or a speedRatio to question.
    var mirrorSnapshots: [UUID: SoundObject] = [:]
    /// Where each mirror's content root started when the mirror was laid: a mirror MOVED since carries its
    /// content with it, a mirror TRIMMED does not — the difference is how far its wave's zero travelled.
    var mirrorRootStarts: [UUID: Double] = [:]
    /// The content's signature at the last mirror laid: laying an identical mirror again would cost an
    /// engine rebuild (hence a re-instantiation of plugins) for nothing.
    var lastMirrorSignature: Data?
    /// Names this opening on the undo stack: every point taken while it was open carries the session, hence this
    /// (@see `sessionUndoDepth`). An undone opening keeps it when it is redone.
    let token = UUID()
    /// The state just BEFORE the opening, the point it pushed: what the undo of a closing gives back. Kept here
    /// because the stack drops its oldest points.
    var openingPoint: EditSnapshot?
    /// The signature the content had when an undo laid the opened one back. A plugin given its state back may write it
    /// otherwise than it did (a default value spelled out): the same setting, and nothing to ask or to render about.
    var openedAgainSignature: Data?
    /// The project's items as they were just BEFORE the opening (the stage's placement still a closed
    /// clip). What crosses the content's boundary during the session is read against it: an object that
    /// lies inside the content now and was somewhere else here ENTERED, and goes back there on a cancel
    /// or a ⌘Z of the commit (@see `sessionTraffic`). A value copy: the arrays share their storage.
    var itemsAtOpen: [SoundObject] = []
    /// The speed the instance had when it was opened (1 for a clip on its wave at speed 1). The session
    /// plays the content at speed 1 and forwards; what the closing builds goes back to this speed
    /// (@see SoundObject.closedInstance).
    var instanceSpeed: Double { originalPlacement?.speedRatio ?? 1.0 }
    /// Whether the instance played backwards when it was opened.
    var instanceReversed: Bool { originalPlacement?.isReversed ?? false }
    var id: UUID { placementID }
}

struct LoopState: Equatable {
    var region: ClosedRange<Double>?
    var enabled: Bool
}

// MARK: - Common types

enum ActiveTool: Equatable {
    case toolSelection
    case toolCut
    case toolVolume
    case toolPan
    /// The "Aux" tool: sets an object's send levels towards the aux buses.
    /// (Formerly "Send" — renamed to lift the ambiguity with the notion of a send.)
    case toolAux
    /// Assigning a stem "on the fly": the target stem is carried by `stemAssignIndex`.
    /// Armed by holding a digit (held) or with ⇧ (locked), like the other tools.
    case toolStemAssign
    /// The "FX" tool (F): hovering an object shows its plugins as a strip of boxes — on/off and
    /// the double click that opens a plugin's window (@see FXStripLayout).
    case toolFX
    /// The tool of an extension, by its folder (@see EditViewModel+ExtensionParts): a click launches its program.
    case toolExtension(String)
}

// MARK: - The Send tool

/// The send currently "brought forward" by the Send tool (a drag or a knob hover):
/// its knob and its line towards the aux are accented (bright red + glow).
struct SendFocus: Equatable {
    let objectID: UUID
    let auxID: UUID
}

/// The last click the Send tool took on a knob column, kept for ONE reason: a double click is two clicks,
/// and the first may have already flipped the switch (an undo point pushed). The second click reads this to
/// take the first back before it resets the level (@see TimelineView.handleSendTap).
struct SendToolTap: Equatable {
    let objectID: UUID
    let auxID: UUID
    /// The click pushed an undo point.
    let pushedUndo: Bool
    /// `undoPushCount` and the stack's depth right after it: the point is still the last one only if both
    /// are unchanged.
    let pushCount: Int
    let undoDepth: Int
}

/// One send, as a pair: the sender (an object or a group) and the aux it feeds.
struct SendKey: Hashable {
    let sender: UUID
    let aux: UUID
}

/// What the bridge says about a send (docs/plan_sends_rework.md §1.5): `off` = it is not alive (cut,
/// or at -∞ with no curve), `active` = the plan lays it, `refused` = alive but the rules say no — out
/// of the sender's stem, towards a non-aux, or closing a scheduling loop with the keys already laid.
enum SendStatus: Equatable {
    case off
    case active
    case refused(BridgeScope.Refusal)
}

/// What a route of the bridge's topology is made of — a key of a plugin's sidechain input, or a send.
/// `routeOwners[i]` names the owner of `routes[i]`.
enum BridgeRouteOwner: Hashable {
    case plugin(host: UUID, plugin: UUID)
    case send(sender: UUID, aux: UUID)

    var pluginID: UUID? { if case .plugin(_, let p) = self { return p } else { return nil } }
    var sendKey: SendKey? { if case .send(let s, let a) = self { return SendKey(sender: s, aux: a) } else { return nil } }
}

/// The data of one send-knob row (one aux), for the overlay on the clip.
/// The rows are ordered by the aux's lane (top → bottom).
struct SendRow: Identifiable {
    let auxID: UUID
    let label: String
    let level: Float       // dB; -∞ = sendMinDb
    let enabled: Bool
    let focused: Bool
    /// A CURVE drives this send's level: the static value is no longer heard, so the knob is shown
    /// greyed and answers no gesture. The same rule, and the same reading, as the signal view's
    /// `automationLocked` (@see SynopticSend.isAutomated).
    var automated: Bool = false
    /// Why the bridge refuses this send although it is alive (a scheduling loop with the keys already
    /// laid — Q-U10): the row is shown greyed, with this reason. nil = accepted, or not alive.
    var refusal: BridgeScope.Refusal? = nil
    /// The aux's own colour (@see EditViewModel.identityColor).
    var color: Color = .accentColor
    var id: UUID { auxID }
}

enum GridMode: String, CaseIterable, Codable {
    case time = "Time"
    case bpm  = "BPM"
}

let bpmGridThresholdPx: Double = 24.0
/// The minimum spacing of a MAJOR level: a more marked line, and the one that carries the
/// ruler's labels. Twice the normal threshold → the labels never touch.
let gridMajorThresholdPx: Double = 48.0
/// The minimum spacing of a GHOST marker: the individual bars when the anchor has
/// moved on to a multiple (4, 8, 16…). Deliberately lower than the normal threshold — just
/// enough to stay legible, so that the density does not jump by a factor of 4 at a change of
/// step (the bar fades out gradually instead of vanishing all at once).
let barGhostThresholdPx: Double = 10.0

struct GridLevel {
    enum Kind {
        case bar, halfBar, beat, halfBeat, quarterBeat
        /// A group of bars (4, 8, 16…): the marker that takes over from the bar when zooming out.
        case barGroup
        case major, fine
    }
    let interval: Double
    let opacity: Double
    let kind: Kind
}

/// The scale of the musical markers FROM the bar upwards: 1, then phrase lengths
/// (4, 8, 16, 32, 64 bars). Without it the bar stayed the widest marker whatever the
/// zoom: zoomed out, a line every 2 px instead of an adaptive grid.
/// The musical counterpart of `TimeLadder`.
enum BarLadder {
    static let multiples: [Double] = [1, 4, 8, 16, 32, 64]

    /// The smallest multiple whose spacing reaches `minPx`. Past the last step we
    /// keep 64 bars: a wide grid is better than falling back to the bar, which would
    /// hatch the screen (that was exactly the bug).
    static func anchor(barWidthPx: Double, minPx: Double) -> Double {
        multiples.first { $0 * barWidthPx >= minPx } ?? multiples.last!
    }
}

/// The scale of the time grid's intervals (in seconds). The SINGLE source: the canvas's grid,
/// the snap and the ruler's graduations all draw on it — otherwise the three diverge.
enum TimeLadder {
    static let intervals: [Double] = [0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 30, 60,
                                      120, 300, 600, 1800, 3600]

    /// The smallest interval whose spacing reaches `minPx`. The last step serves as a
    /// floor — never a fallback onto a fixed value, which would tighten the grid when zooming out.
    static func interval(pixelsPerSecond pps: Double, minPx: Double) -> Double {
        intervals.first { $0 * pps >= minPx } ?? intervals.last!
    }
}

// MARK: - Annotation selection

/// What is selected among the things that are NOT consolidated objects: a marker or a region on a row of
/// the band, a marker carried by an object, a comment.
///
/// ONE slot for the three, on the model of `selectedCrossfades` and for the same reason: putting
/// them in `selectedIDs` would arm every command that acts on objects (move, delete, bake, group)
/// against something that has no sound. Exclusive with `selectedIDs` AND with `selectedCrossfades`
/// — selecting one clears the others (@see selectAnnotation) — which is what lets ⌫ and ⌘R gain
/// exactly ONE branch each instead of three.
///
/// ONE EXCEPTION (Lot D): COMMENTS can be held together with objects — a ⇧ / ⌘ click, a paste that
/// selects what it laid down — so that a group, a copy, a move or a delete can take both at once
/// (@see EditViewModel.withMixedSelection, EditViewModel+MixedSelection). Markers and regions stay
/// exclusive, and any plain `selectedIDs = …` still means "replace everything".
///
/// `Hashable` because the selection is a SET of them now (@see EditViewModel.selectedAnnotations):
/// marks of the band, marks carried by objects and comments can be picked together, and ⌫ takes
/// the lot in one undo.
enum AnnotationSel: Hashable {
    /// A marker/region of the band: the row it lives on, then the marker.
    case laneMarker(lane: UUID, marker: UUID)
    /// A marker carried by an object: the object, then the marker.
    case objectMarker(object: UUID, marker: UUID)
    case comment(UUID)

    /// The identity of the annotation itself — what `renamingID` is compared against, so that
    /// renaming needs no second slot of its own.
    var markerID: UUID {
        switch self {
        case .laneMarker(_, let m):   return m
        case .objectMarker(_, let m): return m
        case .comment(let c):         return c
        }
    }
}

// MARK: - Time selection

struct TimeSelection: Equatable {
    var timeRange: ClosedRange<Double>
    var lanes: Set<Int>

    /// The selection's fill, read by the timeline's overlay (and the ruler header's band).
    static let overlayColor: Color = Color.cyan.opacity(0.18)
    /// The 1 px lines marking the bounds in the ruler header's band: the same hue, more opaque.
    static let edgeColor: Color = Color.cyan.opacity(0.85)
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

// MARK: - A flat list of display positions

struct LaneEntry: Identifiable {
    var id: UUID { item.id }
    let displayLane: Int
    let item:        SoundObject
    let absStart:    Double
    let depth:       Int
    let parentID:    UUID?
    /// `item.expandedSpan`, read ONCE when the entry is built (`buildLaneEntries` needs it anyway
    /// for its prefix sums). For an open group it is `occupiedLanes` — a sort over the children,
    /// recursive through open sub-groups — and the timeline asked the ITEM for it several times
    /// per pass; the entry carries the answer. For a group that `showsChildrenInline` it is also
    /// `childLaneCount` (the two differ only under an automation band, which hides the children).
    let expandedSpan: Int
    /// The window of the timeline (absolute seconds) this block is visible through: the intersection
    /// of the windows of its ancestor groups. Outside it the block lies under the out-of-range veil
    /// and answers nothing (hover, click, drag). Open (±∞) for a top-level entry.
    /// ⚠️ Since 19 October 2026 `buildLaneEntries` leaves it OPEN for every entry (the veil is only a
    /// dim, the part of a child sticking out of its group stays grabbable): the mechanism is kept
    /// but unused.
    /// @see LaneClip (Shared/LaneEntryIndex.swift)
    var clipLo: Double = -.infinity
    var clipHi: Double = .infinity

    /// True if the point (canvas px) is not under the veil — the condition every pointer hit-test
    /// adds to its rectangle test.
    func isUnmasked(atX x: Double, pixelsPerSecond pps: Double) -> Bool {
        LaneClip.unmasked(x: x, clipLo: clipLo, clipHi: clipHi, pixelsPerSecond: pps)
    }
}

/// A solo, as the Rust engine reads it: its presence says the mutes and the sends of the document are already composed.
struct RustListening: Codable {
    /// Heard only through what they send to a soloed aux: their direct output is cut, after their every tap.
    var wetOnly: [UUID]
    /// Their key is cut: a group above them is muted, not merely left out by the solo.
    var shutKeys: [UUID]
}
