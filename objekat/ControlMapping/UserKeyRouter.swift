import Foundation

// MARK: - The user's keys: the decision, the held keys, the label (docs/plan_midi_mapping.md, 2.12 — increment 8)
//
// PURE, like `ControlRouter`: no AppKit event, no view-model, no clock. The key monitor (`TimelineKeyHandler`) and the API's
// `mapping.key` both call the same functions, which is what lets a headless test prove the very decisions the hand gets.
//
// ═══ Where a user key sits in the order of the keyboard ═══
//
//     a text field → `KeyboardClaim` → the computer keyboard (as MIDI) → a plugin window → the app's shortcuts → THE USER'S KEYS
//
// The user's mapping is served LAST, and only for what the app did not take: so « taken » is decided by the catalogue
// (`AppShortcutCatalog`), never by trying the key and seeing. A mapping on a taken key is IN CONFLICT: inert, flagged, and
// left in the file (it works again if the app ever gives the key back).
//
// ═══ What a key is, as a source ═══
//
// A BUTTON (plan 2.6): the press is the rising edge, the release the falling one, never any takeover. What this file adds to
// the router's own edge detector is the PHYSICAL half of a keyboard:
//
//  - the AUTO-REPEAT of a held key is swallowed, with no effect (a toggle must not flip thirty times a second);
//  - the release is found by KEY CODE, not by the chord: the modifier may well be let go before the key, and the chord that
//    was pressed is the one to release (otherwise a momentary mapping stays engaged for ever);
//  - a key that arrives as a fresh press while the table says it is still down means its keyUp was LOST (a window that took the
//    focus, a ⌘-Tab): the old press is released first, then the new one is made;
//  - `releaseAll` is what losing the focus does.

// MARK: - The decision

/// What a combination of keys is, for the user's mappings.
enum UserKeyDecision: Equatable {
    /// The app (its code or its menu) already uses it.
    case app(AppShortcut)
    /// macOS does.
    case system(AppShortcut)
    /// The computer keyboard keeps it for notes and octaves (a letter, bare).
    case reservedComputerKeyboard
    /// A mapping serves it: the first one in the project's order.
    case user(UUID)
    /// Nothing: a key the app leaves alone and nobody mapped.
    case none

    /// Short word for the API and the logs.
    var word: String {
        switch self {
        case .app:                      return "app"
        case .system:                   return "system"
        case .reservedComputerKeyboard: return "reserved"
        case .user:                     return "user"
        case .none:                     return "none"
        }
    }

    /// Whether the key is NOT the user's to map: the app, the system or the computer keyboard has it.
    var isTaken: Bool {
        switch self {
        case .app, .system, .reservedComputerKeyboard: return true
        case .user, .none:                              return false
        }
    }
}

/// What the learning does with a key that arrives while a function is pending.
enum UserKeyLearnDecision: Equatable {
    /// A bare Esc: forget the function being waited for (and nothing else).
    case cancelPending
    /// The key is not the user's to map: say why, act on nothing.
    case refused(UserKeyDecision)
    /// A free key: it becomes the mapping.
    case accept
}

enum UserKeyRouter {

    /// What one combination is. `mappings` are the project's: the answer `.user(id)` is the first whose source is this key
    /// (a conflict never gets that far: taken keys are answered before the mappings are read).
    static func decide(chord: KeyChord, typed: TypedKeys, catalog: AppShortcutCatalog,
                       mappings: [ControlMapping]) -> UserKeyDecision {
        if let taken = catalog.taken(by: chord, typed: typed) {
            return taken.kind == .system ? .system(taken) : .app(taken)
        }
        if AppShortcutCatalog.isReservedByComputerKeyboard(chord) { return .reservedComputerKeyboard }
        for m in mappings {
            if case .key(let c) = m.source, c == chord { return .user(m.id) }
        }
        return .none
    }

    /// Whether a key may be MAPPED at all: the app, the system and the computer keyboard keep theirs.
    static func isFree(chord: KeyChord, typed: TypedKeys, catalog: AppShortcutCatalog) -> Bool {
        !decide(chord: chord, typed: typed, catalog: catalog, mappings: []).isTaken
    }

    /// The learning's reading of a key (plan 2.11): Esc cancels the wait, a taken key is refused with its reason, a free one is
    /// accepted. Modifier-only changes never reach here (they are not keyDowns).
    static func learnDecision(chord: KeyChord, typed: TypedKeys, catalog: AppShortcutCatalog) -> UserKeyLearnDecision {
        if chord.keyCode == 53, chord.modifiers.isEmpty { return .cancelPending }
        let d = decide(chord: chord, typed: typed, catalog: catalog, mappings: [])
        return d.isTaken ? .refused(d) : .accept
    }

    /// The mappings of the project whose key is in conflict with the app, and with what. Inert while it lasts.
    static func conflicts(in mappings: [ControlMapping], typed: (UInt16) -> TypedKeys,
                          catalog: AppShortcutCatalog) -> [UUID: UserKeyDecision] {
        var out: [UUID: UserKeyDecision] = [:]
        for m in mappings {
            guard case .key(let c) = m.source else { continue }
            let d = decide(chord: c, typed: typed(c.keyCode), catalog: catalog, mappings: [])
            if d.isTaken { out[m.id] = d }
        }
        return out
    }
}

// MARK: - The keys held down

/// The keys the user's mappings (or the learning) took on their PRESS, so that their RELEASE is found again — by key code.
/// One instance per session; nothing here is saved.
struct UserKeyState {

    /// keyCode → the chord whose press was taken.
    private(set) var held: [UInt16: KeyChord] = [:]

    /// What a keyDown asks to be done.
    struct Step: Equatable {
        /// Chords whose release is to be published FIRST (a press that was still held: its keyUp was lost).
        var releases: [KeyChord] = []
        /// The chord whose press is to be published, if any.
        var press: KeyChord? = nil
        /// The key is consumed (the monitor returns nil): a press, a swallowed repeat.
        var consumed = false
    }

    var isEmpty: Bool { held.isEmpty }
    var chords: [KeyChord] { held.values.sorted { $0.keyCode < $1.keyCode } }

    /// A keyDown. `isUser(chord)` says whether a mapping (or the learning) wants this combination.
    mutating func keyDown(keyCode: UInt16, modifiers: KeyModifiers, isRepeat: Bool, display: String = "",
                          isUser: (KeyChord) -> Bool) -> Step {
        var step = Step()
        if let old = held[keyCode] {
            if isRepeat {
                // The auto-repeat of a key already down: nothing, and not the app's either.
                step.consumed = true
                return step
            }
            // A fresh press of a key the table says is still down: its keyUp never came. Let go of it, then start again.
            held[keyCode] = nil
            step.releases = [old]
        }
        let chord = KeyChord(keyCode: keyCode, modifiers: modifiers, display: display)
        guard isUser(chord) else {
            // An auto-repeat whose press this table never took (it was taken somewhere else, or not at all): not ours.
            return step
        }
        if isRepeat {
            // The press went elsewhere (a field had the keyboard) and the focus came back mid-hold: a repeat is no press.
            step.consumed = true
            return step
        }
        held[keyCode] = chord
        step.press = chord
        step.consumed = true
        return step
    }

    /// A keyUp: the chord to release, nil when this key was not held by us.
    mutating func keyUp(keyCode: UInt16) -> KeyChord? {
        held.removeValue(forKey: keyCode)
    }

    /// Everything let go (the app lost the keyboard): the chords to release, in key code order.
    mutating func releaseAll() -> [KeyChord] {
        let all = chords
        held.removeAll()
        return all
    }
}

// MARK: - How a key is written

enum KeyChordDisplay {

    /// The names of the keys that type nothing printable, by physical key code.
    static let names: [UInt16: String] = [
        36: "↩", 76: "⌤", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 117: "⌦",
        115: "Home", 119: "End", 116: "PgUp", 121: "PgDn", 114: "Help",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
        82: "Pad 0", 83: "Pad 1", 84: "Pad 2", 85: "Pad 3", 86: "Pad 4", 87: "Pad 5", 88: "Pad 6", 89: "Pad 7",
        91: "Pad 8", 92: "Pad 9", 65: "Pad .", 67: "Pad ×", 69: "Pad +", 75: "Pad ÷", 78: "Pad −", 81: "Pad =", 71: "Pad ⌧",
    ]

    /// « ⌃⌥⇧⌘F5 » — the order macOS writes the modifiers in. The key is its name when it has one, else what it types in capitals,
    /// else « Key 63 ».
    static func string(keyCode: UInt16, modifiers: KeyModifiers, plain: String?) -> String {
        var out = ""
        if modifiers.contains(.control) { out += "⌃" }
        if modifiers.contains(.option)  { out += "⌥" }
        if modifiers.contains(.shift)   { out += "⇧" }
        if modifiers.contains(.command) { out += "⌘" }
        if let name = names[keyCode] {
            out += name
        } else if let plain, !plain.isEmpty {
            out += plain.uppercased()
        } else {
            out += "Key \(keyCode)"
        }
        return out
    }
}
