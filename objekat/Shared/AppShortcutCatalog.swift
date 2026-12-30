import Foundation

// MARK: - The keys the app already uses (docs/plan_midi_mapping.md, 2.12 — increment 8)
//
// The app's shortcuts live IN CODE, scattered: the big `switch` of `TimelineKeyHandler.handleKeyDown`, the menu's
// `.keyboardShortcut`s, the system's. A USER mapping of a key (« this key drives that fader ») may only sit on a key the app
// does not already use, and nothing in the code can answer « which keys are taken? » — so this file DECLARES them, once, as
// data. It is read by:
//
//  - the LEARNING (a taken key is refused, with the name of what it already does: « déjà pris : Couper (C) »),
//  - the ROUTER (a loaded mapping whose key has become taken is marked « in conflict » and is inert),
//  - the window's row and the API (`mapping.shortcuts`, `mapping.key`, `mapping.add` / `update`).
//
// The catalogue DECLARES, it does not enforce: the code of the shortcuts is untouched (that is the whole rule of the
// increment — « no existing shortcut changes »). What keeps the declaration honest is `tools/test_app_shortcut_catalog.py`
// (static: every `case` of the monitor's switch and every `.keyboardShortcut` is accounted for) and, on the user's request
// only, `tools/scenario_shortcut_catalog_ui.py` (the real keys through `input.*`, a foreground window).
//
// ═══ The rules the entries carry ═══
//
//  - A key is named the way the MONITOR reads it (CLAUDE.md, « what a key MEANS and what it TYPES are two different
//    questions »): a LETTER by the character it types WITHOUT modifiers, punctuation by the character it types, a digit, an
//    arrow, space, ⏎, ⌫, Home… by its PHYSICAL key code. A mapping, for its part, names a PHYSICAL key (`KeyChord`), so the
//    two are met through the keyboard layout (`TypedKeys`): AZERTY or QWERTY, the same key code gives its character.
//  - The modifier rule says WHICH combinations are taken: exactly one, any, any that does not hold some modifier, any that
//    holds some. It is CONSERVATIVE on purpose: the monitor's final `return event` is not « nobody used this » (⌫, Esc, the
//    arrows, `m` act asynchronously and then fall through), so a key that acts for ANY modifiers is declared for any.
//  - The computer keyboard used as a MIDI input (its letters and `w` / `x`) is reserved BARE only: the same letter with ⌘ ⌥ ⌃
//    or ⇧ is free again, unless the app uses that combination itself (decided).
//
// Pure Foundation + the model's `KeyChord` / `KeyModifiers` + `ComputerKeyboardMap`'s table: the file compiles alone
// (tools/test_user_key_router.swift).

/// What a key types, per physical key code, in the current layout: the character without modifiers and the one with ⇧,
/// both lowercased; nil where the layout gives none (a function key, an arrow…).
struct TypedKeys: Equatable {
    var plain: String? = nil
    var shifted: String? = nil

    static let none = TypedKeys()

    init(plain: String? = nil, shifted: String? = nil) {
        self.plain = plain?.lowercased()
        self.shifted = shifted?.lowercased()
    }
}

/// One entry of the catalogue: a key (or a family of combinations) the app, the menu or the system already uses.
struct AppShortcut: Equatable {

    enum Key: Hashable {
        /// A character: a letter read WITHOUT modifiers, punctuation WITH them — the monitor's own rule.
        case char(Character)
        /// A physical key code: the digits, the arrows, space, ⏎, ⌫, Esc, Home, Tab…
        case keyCode(UInt16)
    }

    /// Which modifier combinations the entry covers (the held ones only: ⌘ ⇧ ⌥ ⌃).
    enum ModifierRule: Equatable {
        /// Exactly this set.
        case exact(KeyModifiers)
        /// Whatever is held.
        case any
        /// Every combination that holds NONE of these (`m` « without ⌘ » is m, ⇧m, ⌥m, ⌃m).
        case without(KeyModifiers)
        /// Every combination that holds ALL of these (and possibly more).
        case with(KeyModifiers)
    }

    /// Who owns it: the app's own code, the main menu, or macOS.
    enum Kind: String, Equatable {
        case app, menu, system
    }

    let id: String
    let key: Key
    let modifiers: ModifierRule
    /// The catalogue key of the localised name (« Couper (C) »): the view layer resolves it, this file stays pure.
    let labelKey: String
    /// A short family name, for the list the API gives back: transport, edit, tool, navigation, menu, system.
    let context: String
    let kind: Kind
    /// A label that is already text (a live menu item's title), used instead of resolving `labelKey`.
    let literalLabel: String?

    init(_ id: String, _ key: Key, _ modifiers: ModifierRule, label: String, context: String, kind: Kind = .app,
         literalLabel: String? = nil) {
        self.id = id
        self.key = key
        self.modifiers = modifiers
        self.labelKey = label
        self.context = context
        self.kind = kind
        self.literalLabel = literalLabel
    }

    /// Whether the combination held is one of those the rule covers.
    func covers(_ held: KeyModifiers) -> Bool {
        switch modifiers {
        case .any:               return true
        case .exact(let m):      return held == m
        case .without(let m):    return held.isDisjoint(with: m)
        case .with(let m):       return held.isSuperset(of: m)
        }
    }

    /// Whether this entry is what the key `keyCode` + `held` triggers, given what that key types.
    func matches(keyCode: UInt16, held: KeyModifiers, typed: TypedKeys) -> Bool {
        guard covers(held) else { return false }
        switch key {
        case .keyCode(let code):
            return code == keyCode
        case .char(let ch):
            let wanted = String(ch)
            // Punctuation is read WITH ⇧ (« < » and « > » are what ⇧ makes): with ⇧ held, the key types its SHIFTED character
            // (the monitor reads `characters`), so the plain one no longer counts. A letter is read without its modifiers.
            if !ch.isLetter, held.contains(.shift), let shifted = typed.shifted { return shifted == wanted }
            return typed.plain == wanted || (held.contains(.shift) && typed.shifted == wanted)
        }
    }
}

/// The catalogue itself: the declared entries, plus — in UI mode — what the main menu says at the moment of asking.
struct AppShortcutCatalog {

    /// Every declared entry, in the order they are looked up (the system first: what macOS takes, no app can give back).
    var entries: [AppShortcut]

    init(entries: [AppShortcut] = AppShortcutCatalog.declared) {
        self.entries = entries
    }

    /// The same catalogue with more entries after the declared ones (the menu's items, read at run time).
    func adding(_ extra: [AppShortcut]) -> AppShortcutCatalog {
        AppShortcutCatalog(entries: entries + extra)
    }

    /// What the app (the menu, the system, its own code) already does on this combination — nil when the key is free of it.
    /// The computer keyboard's reservation is a SEPARATE question (`isReservedByComputerKeyboard`): a letter of it may also
    /// be a tool, and then THIS answer names the tool, which is the better thing to tell.
    func taken(by chord: KeyChord, typed: TypedKeys) -> AppShortcut? {
        let held = chord.modifiers
        // The system first, then the entries in the order declared.
        for e in entries where e.kind == .system {
            if e.matches(keyCode: chord.keyCode, held: held, typed: typed) { return e }
        }
        for e in entries where e.kind != .system {
            if e.matches(keyCode: chord.keyCode, held: held, typed: typed) { return e }
        }
        return nil
    }

    /// Whether a (live) entry names a combination the declaration already covers — what `mapping.shortcuts` calls declared, and
    /// what makes a menu item the catalogue knows nothing about show up as `menu_undeclared`.
    func declaredCovers(_ e: AppShortcut) -> Bool {
        guard case .exact(let held) = e.modifiers else { return false }
        let declared = entries.filter { $0.literalLabel == nil }
        switch e.key {
        case .keyCode(let code):
            return declared.contains { $0.matches(keyCode: code, held: held, typed: .none) }
        case .char(let ch):
            // No key code to give: the declared entries that name a character answer by it, the others cannot.
            let typed = TypedKeys(plain: String(ch))
            return declared.contains { d in
                if case .char = d.key { return d.matches(keyCode: 0xFFFF, held: held, typed: typed) }
                return false
            }
        }
    }

    /// Whether the computer keyboard (the « Computer Keyboard » MIDI input) keeps this key for notes and octaves: its
    /// letters and `w` / `x` (by physical key code), and only with NO modifier held.
    static func isReservedByComputerKeyboard(_ chord: KeyChord) -> Bool {
        guard chord.modifiers.isEmpty else { return false }
        return ComputerKeyboardMap.noteOffsets[chord.keyCode] != nil
            || chord.keyCode == ComputerKeyboardMap.octaveDownKeyCode
            || chord.keyCode == ComputerKeyboardMap.octaveUpKeyCode
    }
}

// MARK: - The declaration

extension AppShortcutCatalog {

    // Key codes the declaration names (physical keys, layout-independent).
    private static let space: UInt16 = 49, backspace: UInt16 = 51, forwardDelete: UInt16 = 117, escape: UInt16 = 53
    private static let returnKey: UInt16 = 36, enter: UInt16 = 76, home: UInt16 = 115, tab: UInt16 = 48
    private static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126

    /// The digit row and the numeric keypad: 1…9 (there is no stem 0).
    static let digitKeyCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    static let keypadDigitKeyCodes: [UInt16] = [83, 84, 85, 86, 87, 88, 89, 91, 92]

    private typealias M = KeyModifiers
    private static let cmd = M.command, shift = M.shift, opt = M.option, ctrl = M.control

    /// What the app, its menu and macOS use. Every `case` of `TimelineKeyHandler.handleKeyDown`'s switch, every
    /// `.keyboardShortcut` of `objekatApp` and the system's own keys are accounted for here — and
    /// `tools/test_app_shortcut_catalog.py` reads both to say so.
    static let declared: [AppShortcut] = {
        var list: [AppShortcut] = []
        func add(_ id: String, _ key: AppShortcut.Key, _ rule: AppShortcut.ModifierRule, _ label: String, _ context: String,
                 kind: AppShortcut.Kind = .app) {
            list.append(AppShortcut(id, key, rule, label: label, context: context, kind: kind))
        }

        // ── macOS (⌘H, ⌥⌘H and ⌘M have no menu entry: @see AppKeyShortcut) ──────────────────────────────────────────────────────────────────────────────────────────────
        add("system.quit", .char("q"), .exact(cmd), "shortcut.system.quit", "system", kind: .system)
        add("system.hide", .char("h"), .exact(cmd), "shortcut.system.hide", "system", kind: .system)
        add("system.hideOthers", .char("h"), .exact([cmd, opt]), "shortcut.system.hideOthers", "system", kind: .system)
        add("system.minimize", .char("m"), .exact(cmd), "shortcut.system.minimize", "system", kind: .system)
        add("system.settings", .char(","), .exact(cmd), "shortcut.system.settings", "system", kind: .system)
        add("system.cycleWindows", .char("`"), .with(cmd), "shortcut.system.cycleWindows", "system", kind: .system)
        add("system.appSwitcher", .keyCode(tab), .with(cmd), "shortcut.system.appSwitcher", "system", kind: .system)

        // ── The transport ─────────────────────────────────────────────────────────────────────────────────────────
        add("transport.playStop", .keyCode(space), .without(opt), "shortcut.transport.playStop", "transport")
        add("transport.pause", .keyCode(space), .with(opt), "shortcut.transport.pause", "transport")
        add("transport.toStart", .keyCode(returnKey), .any, "shortcut.transport.toStart", "transport")
        add("transport.toStartPad", .keyCode(enter), .any, "shortcut.transport.toStart", "transport")
        add("transport.toStartHome", .keyCode(home), .any, "shortcut.transport.toStart", "transport")
        add("transport.loop", .char("l"), .exact([]), "shortcut.transport.loop", "transport")
        add("transport.loopSelection", .char("l"), .with(cmd), "shortcut.transport.loopSelection", "transport")
        add("transport.record", .char("r"), .exact([cmd, shift]), "shortcut.transport.record", "transport")

        // ── Editing ───────────────────────────────────────────────────────────────────────────────────────────────
        add("edit.delete", .keyCode(backspace), .any, "shortcut.edit.delete", "edit")
        add("edit.deleteForward", .keyCode(forwardDelete), .any, "shortcut.edit.delete", "edit")
        add("edit.undo", .char("z"), .with(cmd), "shortcut.edit.undo", "edit")
        add("edit.cut", .char("x"), .with(cmd), "shortcut.edit.cut", "edit")
        add("edit.copy", .char("c"), .with(cmd), "shortcut.edit.copy", "edit")
        add("edit.paste", .char("v"), .with(cmd), "shortcut.edit.paste", "edit")
        add("edit.selectAll", .char("a"), .with(cmd), "shortcut.edit.selectAll", "edit")
        add("edit.duplicate", .char("d"), .with(cmd), "shortcut.edit.duplicate", "edit")
        add("edit.duplicateTime", .char("d"), .exact([cmd, opt]), "shortcut.edit.duplicateTime", "edit")
        add("edit.group", .char("g"), .with(cmd), "shortcut.edit.group", "edit")
        add("edit.rename", .char("r"), .with(cmd), "shortcut.edit.rename", "edit")
        add("edit.escape", .keyCode(escape), .any, "shortcut.edit.escape", "edit")

        // ── The tools (a hold, or ⇧ to lock) ─────────────────────────────────────────────────────────────────────────
        add("tool.selection", .char("e"), .without(cmd), "shortcut.tool.selection", "tool")
        add("tool.cut", .char("c"), .without(cmd), "shortcut.tool.cut", "tool")
        add("tool.volume", .char("v"), .without(cmd), "shortcut.tool.volume", "tool")
        add("tool.pan", .char("p"), .any, "shortcut.tool.pan", "tool")
        add("tool.panLess", .char("<"), .any, "shortcut.tool.pan", "tool")
        add("tool.panMore", .char(">"), .any, "shortcut.tool.pan", "tool")
        add("tool.aux", .char("a"), .without(cmd), "shortcut.tool.aux", "tool")
        add("tool.fx", .char("f"), .without([cmd, opt]), "shortcut.tool.fx", "tool")
        add("tool.mute", .char("m"), .without(cmd), "shortcut.tool.mute", "tool")
        add("tool.solo", .char("s"), .without(cmd), "shortcut.tool.solo", "tool")
        // The stem digits: an entry per physical key (a bare digit, ⇧ or ⌃ with it; ⌘ is the menu's, ⌥ is free).
        for code in digitKeyCodes + keypadDigitKeyCodes {
            add("tool.stemAssign.\(code)", .keyCode(code), .without([cmd, opt]), "shortcut.tool.stemAssign", "tool")
        }

        // ── Navigation ───────────────────────────────────────────────────────────────────────────────────────────
        add("nav.zoomOut", .char("r"), .without(cmd), "shortcut.nav.zoomOut", "navigation")
        add("nav.zoomIn", .char("t"), .without(cmd), "shortcut.nav.zoomIn", "navigation")
        add("nav.arrowsHorizontal", .keyCode(left), .any, "shortcut.nav.arrows", "navigation")
        add("nav.arrowsHorizontalRight", .keyCode(right), .any, "shortcut.nav.arrows", "navigation")
        add("nav.arrowDown", .keyCode(down), .any, "shortcut.nav.arrows", "navigation")
        add("nav.arrowUp", .keyCode(up), .any, "shortcut.nav.arrows", "navigation")

        // ── The main menu (declared too, for the headless run; in UI mode the live menu is merged on top) ──────────
        add("menu.newProject", .char("n"), .exact(cmd), "menu.file.newProject", "menu", kind: .menu)
        add("menu.newTab", .char("t"), .exact(cmd), "menu.file.newTab", "menu", kind: .menu)
        add("menu.open", .char("o"), .exact(cmd), "menu.file.open", "menu", kind: .menu)
        add("menu.save", .char("s"), .exact(cmd), "menu.file.save", "menu", kind: .menu)
        add("menu.saveAs", .char("s"), .exact([cmd, shift]), "menu.file.saveAs", "menu", kind: .menu)
        add("menu.export", .char("e"), .exact(cmd), "menu.file.export", "menu", kind: .menu)
        add("menu.closeTab", .char("w"), .exact(cmd), "menu.file.closeTab", "menu", kind: .menu)
        add("menu.diagnosticReport", .char("i"), .exact([ctrl, opt, cmd]), "diag.menu.report", "menu", kind: .menu)
        add("menu.nextTab", .keyCode(tab), .exact(ctrl), "shortcut.tab.next", "navigation")
        add("menu.previousTab", .keyCode(tab), .exact([ctrl, shift]), "shortcut.tab.previous", "navigation")
        for code in digitKeyCodes + keypadDigitKeyCodes {
            add("menu.goToTab.\(code)", .keyCode(code), .exact(cmd), "shortcut.tab.go", "navigation")
        }
        return list
    }()
}
