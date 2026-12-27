import Foundation

// MARK: - The key of an extension's tool (M-CTL-15)

/// What came of the key an extension asks for its tool. Objekat's own keys always win; between two extensions the first by
/// folder name keeps it, whatever order they were installed in. A tool that lost its key keeps its button.
enum ExtensionToolKey: Equatable {
    case none                            // it asks for none
    case mine(Character)
    case invalid(String)                 // not one letter
    case app(Character, AppShortcut)     // Objekat's (bare, or with ⇧: ⇧ locks a tool)
    case other(Character, String)        // the folder of the extension that has it

    /// `asked`: (folder, the key as the manifest writes it), in the order of the folders.
    static func resolve(_ asked: [(folder: String, key: String?)], catalog: AppShortcutCatalog = .init()) -> [String: ExtensionToolKey] {
        var out: [String: ExtensionToolKey] = [:], holders: [Character: String] = [:]
        for (folder, key) in asked {
            guard let key, !key.isEmpty else { out[folder] = ExtensionToolKey.none; continue }
            guard let letter = letter(key) else { out[folder] = .invalid(key); continue }
            if let taken = taken(letter, catalog) { out[folder] = .app(letter, taken); continue }
            if let holder = holders[letter] { out[folder] = .other(letter, holder); continue }
            holders[letter] = folder
            out[folder] = .mine(letter)
        }
        return out
    }

    private static func letter(_ key: String) -> Character? {
        guard key.count == 1, let c = key.lowercased().first, ("a"..."z").contains(c) else { return nil }
        return c
    }

    private static func taken(_ letter: Character, _ catalog: AppShortcutCatalog) -> AppShortcut? {
        let typed = TypedKeys(plain: String(letter))
        for held in [KeyModifiers(), .shift] {
            if let hit = catalog.taken(by: KeyChord(keyCode: 0xFFFF, modifiers: held), typed: typed) { return hit }
        }
        return nil
    }
}
