import AppKit

// MARK: - The main menu's shortcuts, read live (docs/plan_midi_mapping.md, 2.12 — increment 8)
//
// `AppShortcutCatalog` declares the menu's shortcuts for the headless run; with an interface the menu itself is the authority —
// SwiftUI builds `NSApp.mainMenu` from the `.keyboardShortcut`s of `objekatApp`, plus whatever AppKit adds on its own — so it is
// READ at the moment of asking and merged on top of the declaration. A shortcut somebody adds to the menu tomorrow is then taken
// for the user's mappings the same day (and shows up in `mapping.shortcuts` as `menu_undeclared` until the catalogue says it too).
//
// Headless there is no main menu (`NSApp.mainMenu` is nil): the scan answers nothing and the declaration stands alone.

@MainActor
enum MenuShortcutScan {

    /// One item of the menu that carries a key equivalent.
    struct Item: Equatable {
        /// « File › Save ».
        var path: String
        var title: String
        var keyEquivalent: String
        var modifiers: KeyModifiers
    }

    /// Every item with a key equivalent, depth first, in menu order.
    static func items() -> [Item] {
        guard let main = NSApp?.mainMenu else { return [] }
        var out: [Item] = []
        func walk(_ menu: NSMenu, _ trail: [String]) {
            for item in menu.items where !item.isSeparatorItem {
                let here = trail + [item.title]
                if !item.keyEquivalent.isEmpty {
                    out.append(Item(path: here.filter { !$0.isEmpty }.joined(separator: " › "), title: item.title,
                                    keyEquivalent: item.keyEquivalent,
                                    modifiers: KeyModifiers(item.keyEquivalentModifierMask)))
                }
                if let sub = item.submenu { walk(sub, here) }
            }
        }
        walk(main, [])
        return out
    }

    /// The items as catalogue entries (an item whose key cannot be named — an exotic function key — is left out).
    static func entries() -> [AppShortcut] {
        items().compactMap { entry(for: $0) }
    }

    /// The catalogue's name for a menu item's key, `nil` when it has none.
    static func entry(for item: Item) -> AppShortcut? {
        var held = item.modifiers
        var equivalent = item.keyEquivalent
        // AppKit's rule: a capital letter with no ⇧ in the mask IS ⇧ + the lowercase one.
        if equivalent.count == 1, let c = equivalent.first, c.isUppercase, c.isLetter {
            held.insert(.shift)
            equivalent = equivalent.lowercased()
        }
        guard let key = key(forEquivalent: equivalent) else { return nil }
        return AppShortcut("menu.live." + item.path, key, .exact(held), label: "", context: "menu", kind: .menu,
                           literalLabel: item.title)
    }

    /// A key equivalent → the catalogue's way to name the key.
    static func key(forEquivalent s: String) -> AppShortcut.Key? {
        guard let scalar = s.unicodeScalars.first, s.unicodeScalars.count == 1 else { return nil }
        switch scalar.value {
        case 0x09:           return .keyCode(48)    // Tab
        case 0x0D:           return .keyCode(36)    // Return
        case 0x03:           return .keyCode(76)    // Enter
        case 0x20:           return .keyCode(49)    // Space
        case 0x1B:           return .keyCode(53)    // Escape
        case 0x08, 0x7F:     return .keyCode(51)    // Backspace
        case 0xF728:         return .keyCode(117)   // Forward delete
        case 0xF700:         return .keyCode(126)   // ↑
        case 0xF701:         return .keyCode(125)   // ↓
        case 0xF702:         return .keyCode(123)   // ←
        case 0xF703:         return .keyCode(124)   // →
        case 0xF729:         return .keyCode(115)   // Home
        case 0xF704...0xF70F:
            let fKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
            return .keyCode(fKeys[Int(scalar.value - 0xF704)])
        case 0xF700...0xF8FF: return nil
        default:             return .char(Character(s.lowercased()))
        }
    }

    /// The items the declaration knows nothing about — what a new `.keyboardShortcut` would be until the catalogue says it too.
    static func undeclared(in catalog: AppShortcutCatalog) -> [Item] {
        items().filter { item in
            guard let e = entry(for: item) else { return false }
            return !catalog.declaredCovers(e)
        }
    }
}
