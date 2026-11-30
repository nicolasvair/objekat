import AppKit
import SwiftUI
import Perception

// MARK: - WHO OWNS THE KEYBOARD, project-wide.
//
// `TimelineKeyHandler` reads the keyboard through an AppKit LOCAL monitor, which runs inside
// `NSApp.sendEvent` — AHEAD of the responder chain, hence ahead of any `.onKeyPress` in a
// focused SwiftUI view. A panel or a control that wants a key cannot simply take SwiftUI focus
// and wait for it: the monitor has to be told, explicitly, to let that key through before it
// ever reaches AppKit's normal dispatch. That is the whole reason this type exists.
//
// WHY THE QUESTION IS NARROW (`owns(_:)` answers for a few keys, never "does this claimant want
// the keyboard at all"): the monitor still has to run the transport, the tools, and every
// shortcut for whoever does NOT currently hold a claim. Space must still start/stop playback,
// ⌘Z must still undo, and the digit-row tools must still fire — none of that keyboard is this
// claimant's to take. Widening the question to "is someone focused" would silently kill all of
// it the moment any field or list took focus. So each claimant is asked about only the keys it
// is known to need: the four arrows for a list, the arrows/⌫/digits/punctuation for a value box.
//
// WHY IDENTITY MATTERS (`release(_:)` checks the caller IS the current owner before clearing):
// when focus moves from box A to box B, SwiftUI fires A's `.onChange(of: isFocused)` (going
// false) and B's (going true) in an order this code does not control. If A's release ran
// unconditionally AFTER B's claim, the owner would be wiped out from under B and the flag would
// die right when it is needed. Checking identity first makes a late, stale release a no-op.
@MainActor
@Perceptible
final class KeyboardClaim {
    static let shared = KeyboardClaim()

    enum Claimant: Equatable {
        case explorer
        case soundList
        /// The Inputs tab's list: ↑ / ↓ (⇧ extends) and ⌘A, nothing else. It is also the answer to « does the
        /// list hold the keyboard? » that ⌘R asks (@see RenameShortcutRoute): ⌘R is not a key the monitor lets
        /// through, the monitor runs it itself and READS this owner.
        case inputs
        /// The « MIDI mapping » window's list: ↑ / ↓ move the selection, ⌫ / ⌦ remove the mapping selected. Released when
        /// the window stops being the key one (its own list never holds the keyboard from the main window).
        case mappingList
        case valueField(UUID)
    }

    private(set) var owner: Claimant?
    /// Incremented ONLY by `revoke()`. A value box observes it to know the timeline just took
    /// the keyboard back (a click on the canvas, Escape…) even though nothing ever called this
    /// box's own `release`.
    private(set) var revocation: Int = 0

    /// What ⌘A does while `.inputs` holds the claim: the Inputs tab registers it while it is on screen.
    /// ⌘A is not a key the monitor lets through (it reaches `performSelectAllShortcut` by the monitor or by
    /// the Edit menu), so the claimant is asked THERE, not in `owns(_:)`.
    @PerceptionIgnored var inputsSelectAll: (() -> Void)?

    private init() {}

    /// ⌘A for whoever holds the claim, when it is a list that selects its own rows. True if it took it
    /// (the timeline's "select all objects" must then not run).
    func performSelectAll() -> Bool {
        guard owner == .inputs, let all = inputsSelectAll else { return false }
        all()
        return true
    }

    func claim(_ c: Claimant) {
        owner = c
    }

    func release(_ c: Claimant) {
        // Anti-race guard — see the header comment: only the CURRENT owner may clear itself.
        if owner == c { owner = nil }
    }

    func revoke() {
        guard owner != nil else { return }
        owner = nil
        revocation &+= 1
    }

    /// The ONE question the monitor asks. Placement in `TimelineKeyHandler` is unchanged: right
    /// after the text-input bail-out, before the cheatsheet is armed.
    func owns(_ event: NSEvent) -> Bool {
        switch owner {
        case .explorer, .soundList:
            // Mot pour mot l'ancien test (TimelineKeyHandler): les 4 flèches, peu importe les
            // modificateurs — ne rien changer à ces deux revendicateurs.
            return [123, 124, 125, 126].contains(event.keyCode)

        case .inputs:
            // ↑ / ↓ seulement (une liste plate : ← / → ne veulent rien dire), ⇧ compris pour étendre.
            return [125, 126].contains(event.keyCode)

        case .mappingList:
            // ↑ / ↓ (⇧ included), and ⌫ / ⌦ bare: removing a mapping must never reach the objects' deletion.
            if event.keyCode == 125 || event.keyCode == 126 { return true }
            if event.keyCode == 51 || event.keyCode == 117 {
                return event.modifierFlags.intersection(TimelineView.heldModifiers).isEmpty
            }
            return false

        case .valueField:
            // `heldModifiers` lives on `TimelineView` (the type `TimelineKeyHandler.swift`
            // extends — there is no standalone `TimelineKeyHandler` type).
            let flags = event.modifierFlags.intersection(TimelineView.heldModifiers)
            if event.keyCode == 125 || event.keyCode == 126 {   // ↓ / ↑
                // JAMAIS `flags.isEmpty` : une flèche porte toujours .function + .numericPad.
                return flags.isEmpty
            }
            if event.keyCode == 51 || event.keyCode == 117 {    // ⌫ / Suppr avant
                return flags.isEmpty
            }
            // Le CARACTÈRE, pas le keyCode — exactement ce que teste DragValueBox.onKeyPress,
            // ce qui rend le clavier AZERTY cohérent : ⇧2 = "2" (va à la case), 2 nu = "é" (reste
            // à l'outil d'affectation de stem). ⇧ est donc AUTORISÉ ; ⌘ ⌃ ⌥ ne le sont pas.
            guard !event.modifierFlags.contains(.command),
                  !event.modifierFlags.contains(.control),
                  !event.modifierFlags.contains(.option),
                  let ch = event.characters?.first else { return false }
            return ch.isNumber || ch == "-" || ch == "." || ch == ","

        case nil:
            return false
        }
    }
}
