import AppKit
import Foundation

// MARK: - The computer keyboard as a control source: `mapping.shortcuts`, `mapping.key` (docs/plan_midi_mapping.md, INC 8)

/// `mapping.shortcuts` lists what the app, its menu and the system already use (the catalogue a USER key may not take);
/// `mapping.key` presses or releases ONE physical key as the key monitor would for the user's keys — the very decisions
/// (`UserKeyRouter`, `UserKeyState`), headless. It does NOT run the app's own shortcut for a key the catalogue declares taken (that
/// is the monitor's `handleKeyDown`, which needs a window): it says who has the key, and leaves it there. The real keys, through
/// the real monitor, are `input.key` (a foreground window), whose answer carries `monitor_outcome` and `user_mapping`.
extension CommandRegistry {

    // MARK: Shared with `mapping.add` / `mapping.update`

    /// Refuses a key the app, the system or the computer keyboard already has: `invalid_state`, with `details.taken_by`
    /// ({id, label, kind}) for the first two and `details.reserved` for the third. Only the caller that writes a SOURCE asks.
    static func refuseTakenKey(_ chord: KeyChord, in vm: EditViewModel) throws {
        let shown = KeyChordDisplay.string(keyCode: chord.keyCode, modifiers: chord.modifiers,
                                           plain: vm.controlTypedKeys(chord.keyCode).plain)
        switch vm.controlKeyDecision(of: chord) {
        case .app(let s), .system(let s):
            let label = vm.controlKeyTakenLabel(.app(s))
            throw CommandError(code: .invalid_state,
                               message: "the key \(shown) is already used (\(label)): pick another key",
                               details: .object(["taken_by": .object(["id": .string(s.id), "label": .string(label),
                                                                      "kind": .string(s.kind.rawValue)])]))
        case .reservedComputerKeyboard:
            throw CommandError(code: .invalid_state,
                               message: "the key \(shown) plays a note when the Computer Keyboard is on: add ⌘, ⌥, ⌃ or ⇧, or pick another key",
                               details: .object(["reserved": .object(["by": "computer_keyboard",
                                                                      "hint": "with a modifier the same letter is free (unless the app uses that combination)"])]))
        case .user, .none:
            return
        }
    }

    private static func keyParams(_ message: String) -> CommandError {
        CommandError(code: .bad_params, message: message)
    }

    /// `modifiers` as the sources spell them: a list (or one string) of alt, cmd, ctrl, shift.
    private static func keyModifiers(_ p: CommandParams) throws -> KeyModifiers {
        guard let m = p.raw["modifiers"] else { return [] }
        var names: [String]?
        if let single = m.stringValue {
            names = [single]
        } else if let list = m.arrayValue {
            let strings = list.compactMap(\.stringValue)
            names = strings.count == list.count ? strings : nil
        }
        guard let names, let set = KeyModifiers(names: names) else {
            throw keyParams("'modifiers' must be a list of alt, cmd, ctrl, shift")
        }
        return set
    }

    private static func shortcutKeyJSON(_ k: AppShortcut.Key) -> JSONValue {
        switch k {
        case .char(let c):     return .object(["char": .string(String(c))])
        case .keyCode(let n):  return .object(["key_code": .int(Int(n))])
        }
    }

    private static func shortcutRuleJSON(_ r: AppShortcut.ModifierRule) -> JSONValue {
        func names(_ m: KeyModifiers) -> JSONValue { .array(m.names.map { .string($0) }) }
        switch r {
        case .any:             return .object(["rule": "any"])
        case .exact(let m):    return .object(["rule": "exact", "modifiers": names(m)])
        case .without(let m):  return .object(["rule": "without", "modifiers": names(m)])
        case .with(let m):     return .object(["rule": "with", "modifiers": names(m)])
        }
    }

    private static func shortcutJSON(_ s: AppShortcut, vm: EditViewModel, live: Bool) -> JSONValue {
        .object(["id": .string(s.id), "key": shortcutKeyJSON(s.key), "modifiers": shortcutRuleJSON(s.modifiers),
                 "label": .string(s.literalLabel ?? L(s.labelKey)),
                 "label_key": s.literalLabel == nil ? .string(s.labelKey) : .null,
                 "context": .string(s.context), "kind": .string(s.kind.rawValue), "live": .bool(live)])
    }

    // MARK: Commands

    func registerMappingKeyCommands() {

        register("mapping.shortcuts",
                 summary: """
                 The catalogue of the keys the app already uses — the ones a USER key mapping may not take (learning refuses them, \
                 `mapping.add` / `update` refuse them with `invalid_state` and `details.taken_by`, and a loaded mapping on one is \
                 `conflict`, inert). `shortcuts`: `{id, key: {char} | {key_code}, modifiers: {rule: exact|any|without|with, \
                 modifiers?}, label, label_key, context (transport|edit|tool|navigation|menu|system), kind (app|menu|system), \
                 live}` — a letter is named by what it types WITHOUT modifiers, a digit, an arrow, space… by its physical key code; \
                 `any` = whatever is held, `without` = every combination holding none of these, `with` = every one holding all of \
                 them. `include_menu` (default true) keeps the main menu's entries. With an interface the main menu's items are \
                 read live and merged (`live: true`), and `menu_undeclared` lists the menu items the declaration does not know (a \
                 shortcut added to the menu and not to the catalogue); headless there is no menu: `has_menu: false`. \
                 `reserved_computer_keyboard`: the physical key codes the Computer Keyboard input keeps for notes and octaves, \
                 taken BARE only. `layout` is the keyboard layout in force (a letter's key code depends on it). Outside the undo.
                 """,
                 params: [ParamSpec("include_menu", "bool", required: false, "List the menu's entries too (default true).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let includeMenu = try p.bool("include_menu", or: true)
            let declared = AppShortcutCatalog()
            let live = MenuShortcutScan.entries()
            var list = declared.entries.filter { includeMenu || $0.kind != .menu }
                .map { Self.shortcutJSON($0, vm: vm, live: false) }
            if includeMenu { list += live.map { Self.shortcutJSON($0, vm: vm, live: true) } }
            let undeclared = MenuShortcutScan.undeclared(in: declared).map { item -> JSONValue in
                .object(["path": .string(item.path), "title": .string(item.title),
                         "key_equivalent": .string(item.keyEquivalent),
                         "modifiers": .array(item.modifiers.names.map { .string($0) })])
            }
            let reserved = (Array(ComputerKeyboardMap.noteOffsets.keys)
                            + [ComputerKeyboardMap.octaveDownKeyCode, ComputerKeyboardMap.octaveUpKeyCode]).sorted()
            return .object(["shortcuts": .array(list), "count": .int(list.count),
                            "has_menu": .bool(!live.isEmpty), "menu_undeclared": .array(undeclared),
                            "reserved_computer_keyboard": .array(reserved.map { .int(Int($0)) }),
                            "layout": KeyboardLayoutWatcher.shared.name.map { JSONValue.string($0) } ?? .null])
        }

        register("mapping.key",
                 summary: """
                 Presses or releases ONE physical key the way the key monitor serves the USER's keys — the same pure router and the \
                 same table of held keys, headless. `key_code` is the PHYSICAL code; `modifiers`: alt, cmd, ctrl, shift; `down` \
                 (default true); `repeat` (an auto-repeat of a key down, default false). Answers `display` (« ⌥F5 »), `decision` (what \
                 the key IS for the project's mappings: app | system | reserved | user | none), `taken_by` ({id, label, kind} for \
                 app / system, null otherwise), and `outcome`: `learn_accepted` / `learn_refused` / `learn_cancel` (mapping mode \
                 was waiting for a key: a free key became the controller, a taken one was refused — `mapping.learn.status`'s \
                 `key_refusal` says why — a bare Esc forgot the function), `user` (a mapping took the press and published it on \
                 the bus, `mapping_ids` names them), `extension_tool` (nobody wanted it but the tool of an extension: it is in \
                 hand, for the hold or with shift locked), `repeat` (the auto-repeat of a key held, swallowed), `released` / `no_hold` \
                 for a key up (a held key's release is published; `no_hold` = the key was not held by a mapping), or `app` / \
                 `system` / `reserved` / `passed` (the key is the app's — NOT run from here — or nobody's). `consumed`: the monitor \
                 would swallow the key. Mapped keys are served like MIDI notes: a press is the rising edge, a momentary mapping \
                 releases on the key up, nothing is ever stuck. NOT covered: the monitor's own early exits (a text field, a value \
                 box, a plugin window's text, the plugin browser) and the app's shortcut itself — `input.key` (foreground window) is \
                 the test of those. Outside the undo (what a mapping writes lays its own point).
                 """,
                 params: [ParamSpec("key_code", "int", "The physical key code."),
                          ParamSpec("modifiers", "array<string>", required: false, "Held modifiers: alt, cmd, ctrl, shift."),
                          ParamSpec("down", "bool", required: false, "true = key down (default), false = key up."),
                          ParamSpec("repeat", "bool", required: false, "An auto-repeat of a key down (default false).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let code = try p.int("key_code")
            guard (0...0xFFFF).contains(code) else { throw Self.keyParams("'key_code' out of range") }
            let keyCode = UInt16(code)
            let modifiers = try Self.keyModifiers(p)
            let chord = vm.controlKeyChord(keyCode: keyCode, modifiers: modifiers)
            let decision = vm.controlKeyDecision(of: chord)
            var o: [String: JSONValue] = [
                "key_code": .int(code), "modifiers": .array(modifiers.names.map { .string($0) }),
                "display": .string(chord.display), "decision": .string(decision.word), "taken_by": .null,
            ]
            switch decision {
            case .app(let s), .system(let s):
                o["taken_by"] = .object(["id": .string(s.id), "label": .string(vm.controlKeyTakenLabel(decision)),
                                         "kind": .string(s.kind.rawValue)])
            default: break
            }
            if try p.bool("down", or: true) {
                let isRepeat = try p.bool("repeat", or: false)
                if let learned = vm.learnKeyDown(keyCode: keyCode, modifiers: modifiers, isRepeat: isRepeat) {
                    o["outcome"] = .string(learned.kind); o["consumed"] = .bool(learned.consumed)
                } else if decision.isTaken {
                    // The app's (or the system's, or the computer keyboard's) own: not run from here.
                    o["outcome"] = .string(decision.word); o["consumed"] = .bool(false)
                } else {
                    let served = vm.userKeyDown(keyCode: keyCode, modifiers: modifiers, isRepeat: isRepeat)
                    o["outcome"] = .string(served.kind); o["consumed"] = .bool(served.consumed)
                    o["mapping_ids"] = .array(served.mappingIDs.map { .string($0.uuidString) })
                    // Nobody's: the tools of the extensions, last of all, as the monitor does.
                    if !served.consumed, vm.extensionToolKeyDown(keyCode: keyCode, modifiers: modifiers, isRepeat: isRepeat) {
                        o["outcome"] = "extension_tool"; o["consumed"] = true
                    }
                }
            } else {
                let tool = vm.releaseHeldTool(keyCode: keyCode)
                let released = vm.userKeyUp(keyCode: keyCode) || tool
                o["outcome"] = .string(released ? "released" : "no_hold"); o["consumed"] = .bool(released)
            }
            o["held"] = .array(vm.controlRuntime.heldKeys.chords.map { Self.controlSourceJSON(.key($0)) })
            return .object(o)
        }
    }
}
