import Foundation
import Perception

// MARK: - Learning (docs/plan_midi_mapping.md, 2.11 — increment 5)
//
// « Mapping mode », Ableton's way: one POINTS at a function — touches a fader, grabs a knob in a plugin's own window, clicks a
// transport action in the mapping window — and then MOVES a controller; the first thing that comes in becomes the mapping.
//
// This file is the learning's STATE and nothing else; what it does to the project lives in `EditViewModel+ControlLearn`.
//
//  - `active`: the filter of the engine consumes EVERYTHING a device sends (a note nobody mapped included), so that nothing
//    plays or records while one is learning, and nothing mapped moves its target either (the router is not fed while one learns:
//    turning an already mapped knob to give it a second job must not also drag the first one).
//  - `pending`: the function waiting for a controller. It stays pending after it has been bound: moving ANOTHER controller
//    replaces the source of the mapping just made (plan 2.11), until another function is designated.
//  - `sourceFilter`: which sources the list shows AND which the learning listens to: MIDI, the computer keyboard (increment 8:
//    a key the app does not already use), or both.
//
// Session state: never saved, never in the undo, dropped when a project loads, a tab changes or the window closes.

@MainActor
@Perceptible
final class ControlLearn {

    /// What the window's source filter and the learning are about.
    enum Sources: String, CaseIterable {
        case midi, key, osc, all

        /// Whether a MIDI source passes the filter.
        var includesMIDI: Bool { self == .midi || self == .all }
        /// Whether a key of the computer keyboard passes the filter.
        var includesKeys: Bool { self == .key || self == .all }
        /// Whether an OSC address passes the filter.
        var includesOSC: Bool { self == .osc || self == .all }
        /// Whether a source passes the filter.
        func includes(_ source: ControlSource) -> Bool {
            source.isMIDI ? includesMIDI : source.isOSC ? includesOSC : includesKeys
        }
    }

    /// A key that was pressed while a function was pending and could not become its controller: the app, the system or the
    /// computer keyboard already has it (increment 8). Said under the top bar until the next key, the next function or the end
    /// of mapping mode.
    struct KeyRefusal: Equatable {
        /// « ⌥F5 », as the list would write it.
        var key: String
        /// "app" | "system" | "reserved".
        var kind: String
        /// What it already does (« Couper (C) »); empty for the computer keyboard's notes.
        var label: String
        /// The catalogue id of what has it (empty for the computer keyboard's notes).
        var shortcutID: String
    }

    /// What the last controller that arrived did.
    struct Result: Equatable {
        enum Kind: String {
            /// A new mapping was made.
            case created
            /// The mapping the function already had got another source.
            case replaced
            /// The pair (source, function) already existed: nothing was made, the mapping is the one named.
            case existing
        }
        var kind: Kind
        var mappingID: UUID
    }

    /// Learning is on.
    var active = false
    var sourceFilter: Sources = .all
    /// The mapping panel is shown at the bottom of the timeline (@see `MidiMappingWindow.open`). Of the running app: a project
    /// loading or a tab changing leaves it open.
    var panelOpen = false
    /// The window's « active objects » filter: only the mappings whose target is active at the head. A view filter, kept
    /// here so that the window and `mapping.window.status` read one value; it survives learning stopping.
    var activeOnly = false
    /// The window's « Expert » switch (increment 7): the columns that go beyond what learning sets up — Invert, Min, Max, Mode,
    /// and the greyed « Send back ». A VIEW setting, never in the project and never in the undo; it is remembered from one launch
    /// to the next (`UserDefaults`, written by the window) because it is a habit of whoever sits at the machine. Kept here, like
    /// `activeOnly`, so that the window and `mapping.window.status` read one value.
    var expert = UserDefaults.standard.bool(forKey: ControlLearn.expertDefaultsKey)
    static let expertDefaultsKey = "objekat.mappingWindow.expert"
    /// The function waiting for a controller (or already bound to one: @see `boundMappingID`).
    var pending: ControlTarget? = nil
    /// The mapping `pending` already owns because a controller arrived since it was designated. nil = none yet.
    var boundMappingID: UUID? = nil
    var lastResult: Result? = nil
    /// The last key refused (@see `KeyRefusal`), nil when the last key was accepted or nothing was pressed.
    var keyRefusal: KeyRefusal? = nil

    /// A mute button was clicked while learning: it designated its object and did NOT toggle it. `edit` reads it to drop the
    /// undo point it pushed for a gesture that changed nothing.
    @PerceptionIgnored var swallowed = false

    // Counters, for `mapping.learn.status` and the tests.
    var picks = 0
    var bindings = 0
    var keyRefusals = 0

    init() {}

    /// Everything back to rest (the filter keeps its choice: it is the window's).
    func reset() {
        active = false
        pending = nil
        boundMappingID = nil
        lastResult = nil
        keyRefusal = nil
    }
}
