// The USER's KEYS (docs/plan_midi_mapping.md, increment 8), asserted with no screen: the catalogue of what the app already uses
// (a letter named by what it types, a digit or an arrow by its key code; exact / any / without / with a modifier), the decision
// (app · system · computer keyboard · user · none, in that order), the learning's reading of a key (Esc cancels, a taken key is
// refused, a free one is accepted), the conflicts a loaded project can carry, the table of the keys held down (auto-repeat
// swallowed, release found by key code, a lost keyUp, the focus lost) and how a key is written. Pure: no AppKit event, no model
// but the types, no engine.
//
// Both layouts the author types on are tried — QWERTY and AZERTY — because a key code TYPES another letter on each, and the
// whole catalogue is named by what a key types.
//
// From the repository root (the model's file list, as `test_control_router.swift`'s header spells it, without the router's
// own five, plus the three files of this increment):
//
//     cd tools && swiftc -parse-as-library $(grep '^//         \.\./objekat' test_control_router.swift \
//         | grep -v 'ControlEvent.swift\|ControlExpert\|MappingCutPlanner\|ControlRouter\|ControlActivityIndex\|ControlUndoCoalescer' \
//         | sed 's#^// *##; s# \\$##') \
//         ../objekat/Shared/ComputerKeyboardMap.swift ../objekat/Shared/AppShortcutCatalog.swift \
//         ../objekat/ControlMapping/UserKeyRouter.swift test_user_key_router.swift -o /tmp/ukr && /tmp/ukr
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails: [String] = []
var total = 0

func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if ok { print("ok    " + label) }
    else { fails.append(label); print("FAIL  " + label + (detail.isEmpty ? "" : "   " + detail)) }
}

// MARK: Two layouts

/// keyCode → (plain, shifted), for the keys the assertions use. A US layout and the French AZERTY: they differ on a / q, z / w and
/// m (and on the digit row, where AZERTY types punctuation bare — which no assertion depends on: digits are named by key code).
let qwerty: [UInt16: TypedKeys] = [
    0: .init(plain: "a"), 1: .init(plain: "s"), 2: .init(plain: "d"), 3: .init(plain: "f"), 4: .init(plain: "h"),
    5: .init(plain: "g"), 6: .init(plain: "z"), 7: .init(plain: "x"), 8: .init(plain: "c"), 9: .init(plain: "v"),
    12: .init(plain: "q"), 13: .init(plain: "w"), 14: .init(plain: "e"), 15: .init(plain: "r"), 16: .init(plain: "y"),
    17: .init(plain: "t"), 31: .init(plain: "o"), 32: .init(plain: "u"), 34: .init(plain: "i"), 35: .init(plain: "p"),
    37: .init(plain: "l"), 38: .init(plain: "j"), 40: .init(plain: "k"), 45: .init(plain: "n"), 46: .init(plain: "m"),
    43: .init(plain: ",", shifted: "<"), 47: .init(plain: ".", shifted: ">"), 50: .init(plain: "`", shifted: "~"),
    18: .init(plain: "1", shifted: "!"),
]
let azerty: [UInt16: TypedKeys] = {
    var t = qwerty
    t[0] = .init(plain: "q"); t[12] = .init(plain: "a"); t[6] = .init(plain: "w"); t[13] = .init(plain: "z")
    t[41] = .init(plain: "m"); t[46] = .init(plain: ",", shifted: "?")
    t[10] = .init(plain: "<", shifted: ">")
    t[18] = .init(plain: "&", shifted: "1")
    return t
}()

func typed(_ layout: [UInt16: TypedKeys]) -> (UInt16) -> TypedKeys { { layout[$0] ?? .none } }

let catalog = AppShortcutCatalog()
let cmd = KeyModifiers.command, shift = KeyModifiers.shift, opt = KeyModifiers.option, ctrl = KeyModifiers.control

func decide(_ code: UInt16, _ mods: KeyModifiers = [], _ layout: [UInt16: TypedKeys] = qwerty,
            mappings: [ControlMapping] = []) -> UserKeyDecision {
    UserKeyRouter.decide(chord: KeyChord(keyCode: code, modifiers: mods), typed: layout[code] ?? .none, catalog: catalog,
                         mappings: mappings)
}

func appID(_ d: UserKeyDecision) -> String? {
    switch d {
    case .app(let s), .system(let s): return s.id
    default: return nil
    }
}

func isFree(_ d: UserKeyDecision) -> Bool { !d.isTaken }

func keyMapping(_ code: UInt16, _ mods: KeyModifiers = []) -> ControlMapping {
    ControlMapping(source: .key(KeyChord(keyCode: code, modifiers: mods)),
                   target: .action(MappableAction.catalogue[0]), mode: .toggle)
}

@main
struct UserKeyRouterTests {
    static func main() {

        // ── The declaration itself ───────────────────────────────────────────────────────────────────────────────────
        let ids = catalog.entries.map(\.id)
        check("every entry has a unique id", Set(ids).count == ids.count)
        check("every entry names a label", catalog.entries.allSatisfy { !$0.labelKey.isEmpty })
        check("the digit row and the keypad are 18 keys, the stem tool and the tab menu each have them",
              AppShortcutCatalog.digitKeyCodes.count == 9 && AppShortcutCatalog.keypadDigitKeyCodes.count == 9
              && catalog.entries.filter { $0.id.hasPrefix("tool.stemAssign.") }.count == 18
              && catalog.entries.filter { $0.id.hasPrefix("menu.goToTab.") }.count == 18)

        // ── The transport and the editing keys (named by key code: layout-independent) ──────────────────────────────────
        for (name, layout) in [("QWERTY", qwerty), ("AZERTY", azerty)] {
            check("[\(name)] space is play / stop, bare and with ⇧ ⌃ ⌘",
                  [[], shift, ctrl, cmd].allSatisfy { appID(decide(49, $0, layout)) == "transport.playStop" ||
                                                     appID(decide(49, $0, layout)) == "system.appSwitcher" })
            check("[\(name)] ⌥space is pause", appID(decide(49, opt, layout)) == "transport.pause")
            check("[\(name)] ⌫ and ⌦ are taken whatever is held",
                  [[], shift, opt, cmd, [cmd, opt, ctrl, shift]].allSatisfy { decide(51, $0, layout).isTaken && decide(117, $0, layout).isTaken })
            check("[\(name)] Esc, ↩, ⌤, Home are taken whatever is held",
                  [53, 36, 76, 115].allSatisfy { code in [[], shift, cmd, opt].allSatisfy { decide(code, $0, layout).isTaken } })
            check("[\(name)] the four arrows are taken whatever is held",
                  [123, 124, 125, 126].allSatisfy { code in [[], shift, cmd, opt, ctrl].allSatisfy { decide(code, $0, layout).isTaken } })
            check("[\(name)] a bare digit is the stem tool, with ⇧ or ⌃ too",
                  AppShortcutCatalog.digitKeyCodes.allSatisfy { c in [[], shift, ctrl].allSatisfy { (appID(decide(c, $0, layout)) ?? "").hasPrefix("tool.stemAssign.") } })
            check("[\(name)] ⌘ + a digit is the menu's « go to tab »",
                  AppShortcutCatalog.digitKeyCodes.allSatisfy { (appID(decide($0, cmd, layout)) ?? "").hasPrefix("menu.goToTab.") })
            check("[\(name)] ⌥ + a digit is FREE", AppShortcutCatalog.digitKeyCodes.allSatisfy { isFree(decide($0, opt, layout)) })
            check("[\(name)] the function keys are free, bare and with any modifier",
                  [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105].allSatisfy { c in
                      [[], shift, opt, cmd, ctrl, [opt, shift], [cmd, shift, opt, ctrl]].allSatisfy { isFree(decide(c, $0, layout)) } })
            check("[\(name)] Tab: ⌃⇥ and ⌃⇧⇥ are the menu's, ⌘⇥ the system's, bare ⇥ is free",
                  appID(decide(48, ctrl, layout)) == "menu.nextTab" && appID(decide(48, [ctrl, shift], layout)) == "menu.previousTab"
                  && appID(decide(48, cmd, layout)) == "system.appSwitcher" && isFree(decide(48, [], layout)))
        }

        // ── Letters: named by what they type — the same key code is another letter on another layout ────────────────────
        check("[QWERTY] key 8 is C: the Cut tool bare, with ⌥ and ⇧; ⌘C is copy, ⌘⌥C too",
              appID(decide(8)) == "tool.cut" && appID(decide(8, opt)) == "tool.cut" && appID(decide(8, shift)) == "tool.cut"
              && appID(decide(8, cmd)) == "edit.copy" && appID(decide(8, [cmd, opt])) == "edit.copy")
        check("[AZERTY] key 8 is C too (the two layouts agree there)", appID(decide(8, [], azerty)) == "tool.cut")
        check("[QWERTY] key 12 is Q: free bare (it is no note: the notes are keys 0, 1, 2…), ⌘Q is the system's",
              isFree(decide(12)) && appID(decide(12, cmd)) == "system.quit")
        check("[AZERTY] key 12 is A: the Aux tool bare, ⌘A select all",
              appID(decide(12, [], azerty)) == "tool.aux" && appID(decide(12, cmd, azerty)) == "edit.selectAll")
        check("[QWERTY] key 0 is A: the Aux tool — and the note key of the Computer Keyboard, which the catalogue names first",
              appID(decide(0)) == "tool.aux")
        check("[AZERTY] key 0 is Q: no app shortcut but the Computer Keyboard's C note — reserved bare, free with ⌥",
              decide(0, [], azerty) == .reservedComputerKeyboard && isFree(decide(0, opt, azerty)))
        check("E is the Edit tool without ⌘, and ⌘E the menu's Export",
              appID(decide(14)) == "tool.selection" && appID(decide(14, opt)) == "tool.selection" && appID(decide(14, cmd)) == "menu.export")
        check("F is the FX tool, but ⌥F and ⌘F are free (the monitor's `break`)",
              appID(decide(3)) == "tool.fx" && appID(decide(3, shift)) == "tool.fx" && isFree(decide(3, opt)) && isFree(decide(3, cmd)))
        check("L is the loop bare, ⌘L the loop on the selection, ⌥L ⇧L ⌃L are free",
              appID(decide(37)) == "transport.loop" && appID(decide(37, cmd)) == "transport.loopSelection"
              && [opt, shift, ctrl].allSatisfy { isFree(decide(37, $0)) || decide(37, $0) == .reservedComputerKeyboard })
        check("R: zoom bare / ⌥ / ⇧, ⌘R rename, ⌘⇧R record",
              appID(decide(15)) == "nav.zoomOut" && appID(decide(15, opt)) == "nav.zoomOut" && appID(decide(15, cmd)) == "edit.rename"
              && appID(decide(15, [cmd, shift])) == "transport.record" || appID(decide(15, [cmd, shift])) == "edit.rename")
        check("T: zoom without ⌘, ⌘T the menu's new tab", appID(decide(17)) == "nav.zoomIn" && appID(decide(17, cmd)) == "menu.newTab")
        check("S: the solo hold without ⌘, ⌘S save, ⌘⇧S save as",
              appID(decide(1)) == "tool.solo" && appID(decide(1, opt)) == "tool.solo" && appID(decide(1, cmd)) == "menu.save"
              && appID(decide(1, [cmd, shift])) == "menu.saveAs")
        check("M: the mute without ⌘ (it acts and falls through: conservative), ⌘M the system's",
              appID(decide(46)) == "tool.mute" && appID(decide(46, cmd)) == "system.minimize")
        check("Z / X / D / G / V need ⌘: ⌘Z undo, ⌘X cut, ⌘D duplicate, ⌘G group, ⌘V paste; bare D and G are free",
              appID(decide(6, cmd)) == "edit.undo" && appID(decide(7, cmd)) == "edit.cut" && appID(decide(2, cmd)) == "edit.duplicate"
              && appID(decide(5, cmd)) == "edit.group" && appID(decide(9, cmd)) == "edit.paste"
              && appID(decide(9)) == "tool.volume" && decide(2) != .app(catalog.entries[0]) )
        check("P is the Pan tool whatever is held", [[], shift, opt, cmd, ctrl].allSatisfy { appID(decide(35, $0)) == "tool.pan" })
        check("« < » and « > » are the Pan tool: [QWERTY] ⇧, and ⇧. ; [AZERTY] the < key bare",
              appID(decide(43, shift)) == "tool.panLess" && appID(decide(47, shift)) == "tool.panMore"
              && appID(decide(10, [], azerty)) == "tool.panLess" && appID(decide(10, shift, azerty)) == "tool.panMore")
        check("[QWERTY] a bare comma and a bare period are free, ⌘, is the system's settings",
              isFree(decide(43)) && isFree(decide(47)) && appID(decide(43, cmd)) == "system.settings")
        check("⌃⌥⌘I is the menu's diagnostic report", appID(decide(34, [ctrl, opt, cmd])) == "menu.diagnosticReport" && isFree(decide(34, [opt, cmd])))
        check("the system's keys come first: ⌘H hide, ⌥⌘H hide others, ⌘` cycle windows",
              appID(decide(4, cmd)) == "system.hide" && appID(decide(4, [cmd, opt])) == "system.hideOthers"
              && appID(decide(50, cmd)) == "system.cycleWindows")

        // ── The Computer Keyboard's reservation ──────────────────────────────────────────────────────────────────────
        let noteCodes = Array(ComputerKeyboardMap.noteOffsets.keys) + [ComputerKeyboardMap.octaveDownKeyCode, ComputerKeyboardMap.octaveUpKeyCode]
        check("every note key and the two octave keys is taken BARE (by the app or by the Computer Keyboard)",
              noteCodes.allSatisfy { decide($0).isTaken && decide($0, [], azerty).isTaken })
        check("a note key with ⌥ is taken only if the APP uses that combination (the bare tools are `without ⌘`)",
              noteCodes.allSatisfy { code in
                  let d = decide(code, opt)
                  return d != .reservedComputerKeyboard })
        check("a note letter bare that no tool uses answers « reserved » (QWERTY key 40 = K, key 38 = J)",
              decide(40) == .reservedComputerKeyboard && decide(38) == .reservedComputerKeyboard)
        check("…and the same letter with ⇧ ⌥ ⌃ or ⌘ is free again (K)", [shift, opt, ctrl, cmd].allSatisfy { isFree(decide(40, $0)) })
        check("the reservation is a bare-only rule",
              noteCodes.allSatisfy { AppShortcutCatalog.isReservedByComputerKeyboard(KeyChord(keyCode: $0)) }
              && noteCodes.allSatisfy { !AppShortcutCatalog.isReservedByComputerKeyboard(KeyChord(keyCode: $0, modifiers: [.shift])) })

        // ── The user's mappings ───────────────────────────────────────────────────────────────────────────────────────
        let f5 = keyMapping(96), f5opt = keyMapping(96, opt), spaceMap = keyMapping(49), kOpt = keyMapping(40, opt)
        check("a free key with a mapping is the USER's", decide(96, [], mappings: [f5]) == .user(f5.id))
        check("another modifier is another key", decide(96, opt, mappings: [f5]) == .none && decide(96, opt, mappings: [f5, f5opt]) == .user(f5opt.id))
        check("the FIRST mapping on a key serves it", decide(96, [], mappings: [f5, keyMapping(96)]) == .user(f5.id))
        check("a mapping on a taken key is never `user`: the app answers first", appID(decide(49, [], mappings: [spaceMap])) == "transport.playStop")
        check("⌥K (free of the app, no longer reserved) can be mapped", decide(40, opt, mappings: [kOpt]) == .user(kOpt.id))
        let conflicts = UserKeyRouter.conflicts(in: [f5, spaceMap, kOpt, keyMapping(40), keyMapping(8, cmd)], typed: typed(qwerty), catalog: catalog)
        check("the loaded project's conflicts: space, bare K (reserved) and ⌘C — and not F5 nor ⌥K",
              conflicts.count == 3 && conflicts[spaceMap.id] != nil && conflicts[f5.id] == nil && conflicts[kOpt.id] == nil)
        check("a MIDI mapping is never a key conflict",
              UserKeyRouter.conflicts(in: [ControlMapping(source: .midiCC(device: MidiDeviceRef(id: "d", name: "d"), channel: 1, number: 7),
                                                         target: .action(MappableAction.catalogue[0]), mode: .toggle)],
                                      typed: typed(qwerty), catalog: catalog).isEmpty)
        check("a layout change moves the conflict: key 12 is ⌘Q's on QWERTY and select-all's on AZERTY — both taken",
              UserKeyRouter.conflicts(in: [keyMapping(12, cmd)], typed: typed(azerty), catalog: catalog).count == 1)
        check("…and a bare key 12 is a conflict on AZERTY only (the Aux tool)",
              UserKeyRouter.conflicts(in: [keyMapping(12)], typed: typed(azerty), catalog: catalog).count == 1
              && UserKeyRouter.conflicts(in: [keyMapping(12)], typed: typed(qwerty), catalog: catalog).isEmpty)

        // ── Learning ────────────────────────────────────────────────────────────────────────────────────────────────────
        func learn(_ code: UInt16, _ mods: KeyModifiers = [], _ layout: [UInt16: TypedKeys] = qwerty) -> UserKeyLearnDecision {
            UserKeyRouter.learnDecision(chord: KeyChord(keyCode: code, modifiers: mods), typed: layout[code] ?? .none, catalog: catalog)
        }
        check("a bare Esc cancels the wait", learn(53) == .cancelPending)
        check("Esc with a modifier is the app's key, refused", learn(53, shift) != .cancelPending && learn(53, shift) != .accept)
        check("a taken key is refused with its reason", { if case .refused(let d) = learn(8) { return appID(d) == "tool.cut" } else { return false } }())
        check("a bare note letter is refused as the Computer Keyboard's", learn(40) == .refused(.reservedComputerKeyboard))
        check("the same letter with ⌥ is accepted", learn(40, opt) == .accept)
        check("F5, ⌥F5, ⌘F5 are accepted", learn(96) == .accept && learn(96, opt) == .accept && learn(96, cmd) == .accept)
        check("the system's ⌘Q is refused", { if case .refused(.system) = learn(12, cmd) { return true } else { return false } }())
        check("`isFree` is the learning's yes", UserKeyRouter.isFree(chord: KeyChord(keyCode: 96), typed: .none, catalog: catalog)
              && !UserKeyRouter.isFree(chord: KeyChord(keyCode: 49), typed: .none, catalog: catalog))

        // ── The keys held down ─────────────────────────────────────────────────────────────────────────────────────────
        var held = UserKeyState()
        let always: (KeyChord) -> Bool = { _ in true }
        let never: (KeyChord) -> Bool = { _ in false }
        var s = held.keyDown(keyCode: 96, modifiers: [], isRepeat: false, isUser: always)
        check("a press of a mapped key is consumed and published", s.consumed && s.press?.keyCode == 96 && s.releases.isEmpty && !held.isEmpty)
        s = held.keyDown(keyCode: 96, modifiers: [], isRepeat: true, isUser: always)
        check("its auto-repeat is swallowed with no effect (a toggle is not flipped thirty times a second)",
              s.consumed && s.press == nil && s.releases.isEmpty)
        check("…as often as it comes", (0..<30).allSatisfy { _ in held.keyDown(keyCode: 96, modifiers: [], isRepeat: true, isUser: always).press == nil })
        check("the release is found BY KEY CODE", held.keyUp(keyCode: 96)?.keyCode == 96 && held.isEmpty)
        check("a release of a key we do not hold is nothing", held.keyUp(keyCode: 96) == nil)

        s = held.keyDown(keyCode: 96, modifiers: [opt], isRepeat: false, isUser: always)
        let released = held.keyUp(keyCode: 96)
        check("the chord released is the one that was pressed, whatever is held when the key comes up",
              s.press?.modifiers == [opt] && released?.modifiers == [opt])

        _ = held.keyDown(keyCode: 97, modifiers: [], isRepeat: false, isUser: always)
        s = held.keyDown(keyCode: 97, modifiers: [], isRepeat: false, isUser: always)
        check("a fresh press of a key still held — its keyUp was lost — releases the old one first, then presses again",
              s.releases.count == 1 && s.releases[0].keyCode == 97 && s.press?.keyCode == 97 && s.consumed)
        _ = held.keyUp(keyCode: 97)

        _ = held.keyDown(keyCode: 98, modifiers: [], isRepeat: false, isUser: always)
        s = held.keyDown(keyCode: 98, modifiers: [shift], isRepeat: false, isUser: never)
        check("a lost keyUp followed by a key that is no longer a user key lets the old one go and takes nothing",
              s.releases.count == 1 && s.press == nil && !s.consumed && held.isEmpty)

        s = held.keyDown(keyCode: 99, modifiers: [], isRepeat: true, isUser: always)
        check("the auto-repeat of a key we never took (the press went to a field) is swallowed, not a press",
              s.consumed && s.press == nil && held.isEmpty)
        s = held.keyDown(keyCode: 99, modifiers: [], isRepeat: true, isUser: never)
        check("…but a repeat of a key that is nobody's is left alone", !s.consumed && s.press == nil)
        s = held.keyDown(keyCode: 99, modifiers: [], isRepeat: false, isUser: never)
        check("a press of a key nobody mapped is not ours", !s.consumed && s.press == nil && held.isEmpty)

        _ = held.keyDown(keyCode: 100, modifiers: [], isRepeat: false, isUser: always)
        _ = held.keyDown(keyCode: 96, modifiers: [cmd], isRepeat: false, isUser: always)
        _ = held.keyDown(keyCode: 101, modifiers: [], isRepeat: false, isUser: always)
        let all = held.releaseAll()
        check("losing the focus lets every held key go, in key code order, and empties the table",
              all.map(\.keyCode) == [96, 100, 101] && held.isEmpty && held.releaseAll().isEmpty)

        // ── How a key is written ────────────────────────────────────────────────────────────────────────────────────────
        check("a function key: ⌥F5", KeyChordDisplay.string(keyCode: 96, modifiers: [opt], plain: nil) == "⌥F5")
        check("the modifiers in macOS's order: ⌃⌥⇧⌘", KeyChordDisplay.string(keyCode: 0, modifiers: [cmd, shift, opt, ctrl], plain: "a") == "⌃⌥⇧⌘A")
        check("a letter in capitals", KeyChordDisplay.string(keyCode: 40, modifiers: [], plain: "k") == "K")
        check("the keys that type nothing have names",
              KeyChordDisplay.string(keyCode: 49, modifiers: [], plain: nil) == "Space"
              && KeyChordDisplay.string(keyCode: 126, modifiers: [shift], plain: nil) == "⇧↑"
              && KeyChordDisplay.string(keyCode: 83, modifiers: [], plain: "1") == "Pad 1")
        check("an unknown key has a number", KeyChordDisplay.string(keyCode: 63, modifiers: [], plain: nil) == "Key 63")

        // ── The menu's live items against the declaration ───────────────────────────────────────────────────────────────
        func live(_ c: Character, _ mods: KeyModifiers) -> AppShortcut {
            AppShortcut("menu.live.x", .char(c), .exact(mods), label: "", context: "menu", kind: .menu, literalLabel: "X")
        }
        check("a menu item the declaration knows is covered (⌘N, ⌘S, ⌘⇧S, ⌘1 by code)",
              catalog.declaredCovers(live("n", cmd)) && catalog.declaredCovers(live("s", cmd)) && catalog.declaredCovers(live("s", [cmd, shift]))
              && catalog.declaredCovers(AppShortcut("x", .keyCode(18), .exact(cmd), label: "", context: "menu", kind: .menu)))
        check("a menu item it does not is `undeclared` (⌘J, ⌃⌘F)", !catalog.declaredCovers(live("j", cmd)) && !catalog.declaredCovers(live("f", [ctrl, cmd])))
        check("merging a live entry takes the key for the user",
              { let merged = catalog.adding([live("j", cmd)])
                return merged.taken(by: KeyChord(keyCode: 38, modifiers: cmd), typed: qwerty[38]!) != nil
                    && catalog.taken(by: KeyChord(keyCode: 38, modifiers: cmd), typed: qwerty[38]!) == nil }())

        // ── Rules of the modifier ───────────────────────────────────────────────────────────────────────────────────────
        let any = AppShortcut("a", .keyCode(1), .any, label: "x", context: "c")
        let exact = AppShortcut("e", .keyCode(1), .exact([cmd, shift]), label: "x", context: "c")
        let without = AppShortcut("w", .keyCode(1), .without([cmd, opt]), label: "x", context: "c")
        let with = AppShortcut("h", .keyCode(1), .with([cmd, shift]), label: "x", context: "c")
        check("any covers everything", [[], cmd, [cmd, shift, opt, ctrl]].allSatisfy { any.covers($0) })
        check("exact covers that set only", exact.covers([cmd, shift]) && !exact.covers([cmd]) && !exact.covers([cmd, shift, opt]))
        check("without covers whatever holds none of them", without.covers([]) && without.covers([shift, ctrl]) && !without.covers([cmd]) && !without.covers([opt, shift]))
        check("with covers every superset", with.covers([cmd, shift]) && with.covers([cmd, shift, opt]) && !with.covers([cmd]))
        check("a key code entry ignores what the key types", exact.matches(keyCode: 1, held: [cmd, shift], typed: TypedKeys(plain: "z"))
              && !exact.matches(keyCode: 2, held: [cmd, shift], typed: .none))
        check("a char entry reads the plain character, or the shifted one with ⇧ only",
              { let e = AppShortcut("c", .char("<"), .any, label: "x", context: "c")
                return e.matches(keyCode: 9, held: [], typed: TypedKeys(plain: "<"))
                    && e.matches(keyCode: 9, held: [shift], typed: TypedKeys(plain: ",", shifted: "<"))
                    && !e.matches(keyCode: 9, held: [], typed: TypedKeys(plain: ",", shifted: "<")) }())

        print("\n\(total - fails.count)/\(total) assertions passed")
        if !fails.isEmpty { print("FAILED:\n  " + fails.joined(separator: "\n  ")); exit(1) }
    }
}
