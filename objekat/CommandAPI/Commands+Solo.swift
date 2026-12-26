import Foundation

// MARK: - Solo (the listening filter)

/// The `solo.*` family — the CONFIRMED solo layer, which is what the inspector's solo button
/// writes (@see EditViewModel.toggleSoloHold), and the temporary one of the HELD "s" key through
/// `solo.hold` / `solo.click` / `solo.release`, the three moments of the hand's gesture. They exist
/// so that the gesture can be asserted with no screen; a script that holds must release (or
/// `solo.clear`), nothing else lifting that layer.
///
/// Before this family nothing headless could put a solo on at all, so nothing about solo could be
/// asserted with no screen — neither what it silences nor, above all, what it lets through. The
/// answer carries `opened_windows`: the groups (and the auxes they host) whose engine window a
/// direct solo is holding open right now, the half of the rule that no fader shows
/// (@see EditViewModel.soloOpensWindow). Undo policy `.none` throughout: a solo is a listening
/// state, outside `items`, outside the undo, never saved.
extension CommandRegistry {

    /// What is soloed, what is heard, and which windows the solo holds open. The lists are sorted
    /// so that two reads of one state answer the same bytes.
    private func soloJSON(_ vm: EditViewModel) -> JSONValue {
        func ids<S: Sequence>(_ s: S) -> JSONValue where S.Element == UUID {
            .array(s.map(\.uuidString).sorted().map { .string($0) })
        }
        let opened = vm.allObjectsFlat.filter { vm.soloOpensWindow(of: $0) }.map(\.id)
        return .object([
            "active": .bool(vm.hasAnySolo),
            "confirmed": ids(vm.soloedIDs.filter { vm.find(id: $0) != nil }),
            "stems": ids(vm.stems.map(\.id).filter(vm.soloedStemIDs.contains)),
            "temporary_stems": ids(vm.tempSoloStemIDs),
            "temporary": vm.tempSoloRoots.map { ids($0) } ?? .null,
            "audible": ids(vm.soloAudibleObjectIDs),
            "opened_windows": ids(opened),
        ])
    }

    func registerSoloCommands() {

        register("solo.get",
                 summary: "The solo state: the confirmed and temporary roots, the soloed stems, "
                        + "the audible closure, and the windows a direct solo holds open.") { _ in
            let vm = try CommandContext.shared.requireViewModel()
            return self.soloJSON(vm)
        }

        register("solo.set",
                 summary: "Puts objects into the confirmed solo, or takes them out of it — the "
                        + "inspector's solo button, for several objects at once. A direct solo is "
                        + "heard whatever the mutes say, and past its groups' windows.",
                 params: [ParamSpec("ids", "array<uuid>", required: false,
                                    "Target objects; default = current selection."),
                          ParamSpec("on", "bool", required: false,
                                    "true = soloed (default), false = un-soloed.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let targets = try CommandAdapters.targetIDs(p, in: vm)
            let on = try p.bool("on", or: true)
            // Through the button's own door, one object at a time, and only for an object whose
            // CONFIRMED state differs — the temporary layer ("s" held) is not this family's to
            // touch; `solo.clear` is what empties it.
            for id in targets where vm.soloedIDs.contains(id) != on {
                vm.toggleSoloHold(objectID: id)
            }
            return self.soloJSON(vm)
        }

        register("solo.hold",
                 summary: "Presses and holds the \"s\" key: opens the click-to-solo mode and lays the "
                        + "temporary layer from the selection. Release with solo.release.",
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            vm.soloKeyHeld = true
            vm.beginHeldSolo()
            return self.soloJSON(vm)
        }

        register("solo.click",
                 summary: "A click on an object's body while \"s\" is held: brings it into or out of "
                        + "the listening. Taking the last one out leaves silence.",
                 params: [ParamSpec("id", "uuid", required: true, "The object clicked.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            guard vm.soloKeyHeld else {
                throw CommandError(code: .invalid_state,
                                   message: "\"s\" is not held (solo.hold first)")
            }
            let id = try p.uuid("id")
            guard vm.find(id: id) != nil else {
                throw CommandError(code: .not_found, message: "no object \(id.uuidString)")
            }
            vm.toggleHeldSolo(objectID: id)
            return self.soloJSON(vm)
        }

        register("solo.stem",
                 summary: "The solo of a stem. \"s\" held (solo.hold): what the digit does then, the stem is heard until "
                        + "solo.release. Otherwise the digit held, then \"s\": toggles its confirmed solo.",
                 params: [ParamSpec("id", "uuid", required: true, "The stem.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try CommandAdapters.existingStem(try p.uuid("id"), in: vm)
            if vm.soloKeyHeld { vm.toggleHeldStemSolo(id) } else { vm.toggleStemSolo(id) }
            return self.soloJSON(vm)
        }

        register("solo.release",
                 summary: "Releases the \"s\" key: lifts the temporary layer, the confirmed solo stays.",
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            vm.soloKeyHeld = false
            vm.endHeldSolo()
            return self.soloJSON(vm)
        }

        register("solo.clear",
                 summary: "Turns every solo off, confirmed and temporary (what Esc does).",
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel()
            vm.soloKeyHeld = false
            vm.clearAllSolo()
            return self.soloJSON(vm)
        }
    }
}
