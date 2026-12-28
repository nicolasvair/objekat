import Foundation

// MARK: - What the control routing remembers while the app runs (docs/plan_midi_mapping.md, 2.5 / 2.7 / 2.10)
//
// One reference-typed bag, so that the view-model carries ONE stored property for all of increment 3 instead of a dozen
// (an extension cannot add storage). Nothing here is the project's and nothing here is saved:
//
//  - the ROUTER's state (the position of each knob, the edges of each button, a toggle's last answer) — the position of
//    a physical control belongs to the session, whatever the tabs do;
//  - the ROUTING TABLE (source → its mappings), rebuilt when the mappings or the devices change;
//  - the ACTIVITY INDEX, rebuilt lazily when `items` has been written since — and NOT rebuilt for the writes the router
//    itself makes (a volume or a mute moves no window: those writes are adopted into the stamp);
//  - the UNDO COALESCER (a controller's movements, per source);
//  - the AUTOMATION OVERRIDES: the automated parameters a controller holds over, until the transport next starts rolling
//    (docs/plan_midi_mapping.md 2.9) — a state of play, like the loop: never in `items`, never in an undo snapshot;
//  - the HOOKS the session fills (where the head is, how an action runs), so the view-model needs no session.
//
// None of it is in the undo snapshot or in what `isPatchable` compares: this is the same family as the loop and the
// `automationTouchOrder`'s opposite — state that moves with NO touch of the model, hence nothing for an undo to
// rebuild an object over.

@MainActor
final class ControlRuntime {

    var router = ControlRouter()
    var undo = ControlUndoCoalescer()
    /// The same rule for a bound of a mapping being swept by a hand (key: the mapping and the bound).
    var mappingUndo = UndoCoalescer<String>()
    var busToken: Int? = nil

    // The routing table.
    var table: [ControlRouter.Key: [ControlMapping]] = [:]
    var tableEpoch = -1
    var tableDevices: [MidiInputInfo] = []

    /// The mappings whose key the app (or the system) already uses: inert, flagged (increment 8). Rebuilt with the table.
    var keyConflicts: [UUID: UserKeyDecision] = [:]
    /// What the table was last built against beyond the mappings and the devices: the keyboard layout (a key types another
    /// character on another layout, so a mapping may fall in or out of conflict).
    var tableLayoutEpoch = -1

    /// The keys the user's mappings (or the learning) took on their press, to find their release (increment 8).
    var heldKeys = UserKeyState()
    /// Counters for `mapping.state` and the tests: keys served, repeats swallowed, releases found, releases forced.
    var keyPresses = 0
    var keyRepeatsSwallowed = 0
    var keyReleases = 0
    var keyForcedReleases = 0

    // The activity index.
    var activity = ControlActivityIndex()
    var activityItemsStamp = -1
    var activityEpoch = -1

    // Counters, for `mapping.state` and the tests: what routing cost and did.
    var eventsRouted = 0
    var activityBuilds = 0
    var activityAdopted = 0
    var writesApplied = 0
    var undoPointsOpened = 0

    // The parameters a controller holds over their automation (INC 4), in the order they were taken. Lifted by
    // `ObjekatSession.willStartRolling()` and by a project load (@see EditViewModel.releaseControlAutomationOverrides).
    var automationOverrides: [ControlAutomationOverride] = []
    /// Counters for the tests: how many holds were raised and how many times the lot was lifted (whether or not it held anything).
    var overridesRaised = 0
    var overridesLifted = 0
    /// Messages heard and deliberately not obeyed because a render was under way (session counter).
    var eventsIgnoredDuringRender = 0

    // What a CUT does to the mappings aimed at what it cuts (increment 3b, @see EditViewModel+MappingCut).
    /// What the session answers by itself when a cut meets mappings: ask, or always the same answer. Session-only.
    var cutPolicy: MappingCutPolicy = .ask
    /// The answer of the gesture RUNNING now (nil outside one): the carve and the cut read it where they split.
    var cutChoice: MappingCutChoice? = nil
    /// What the last gesture that met mappings did, for the API's answers and the tests.
    var lastCutOutcome = MappingCutOutcome()

    /// An edit of Min / Max is moving its target right now (@see `rescaleControlTarget`): mapping mode must not read the
    /// setter's touch as a designation.
    var isRescaling = false

    // What the session lends.
    /// The head — and which head it is: "cursor" (stopped), "playhead" (playing), "paused".
    var position: (() -> (time: Double, kind: String))? = nil
    var runAction: ((MappableAction) -> ControlActionOutcome)? = nil
    /// Whether an action's state is ON now (playing, the loop on, recording), for the feedback of a button mapped to it;
    /// nil = the action has no state to show (a jump, a zoom).
    var actionState: ((MappableAction) -> Bool?)? = nil

    // The FEEDBACK to the controllers (step 2, @see EditViewModel+ControlFeedback).
    var feedback = ControlFeedbackState()

    init() {}
}

/// One automated parameter a controller holds over: the object and the parameter, as the model names them.
struct ControlAutomationOverride: Hashable {
    let objectID: UUID
    let ref: ParamRef
}

/// What running an action came to (@see `ObjekatSession.runControlAction`): it ran, or why it did not.
struct ControlActionOutcome: Equatable {
    var ran: Bool
    var reason: String? = nil

    static let done = ControlActionOutcome(ran: true)
    static func refused(_ reason: String) -> ControlActionOutcome { .init(ran: false, reason: reason) }
}
