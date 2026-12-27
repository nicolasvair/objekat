// The key of an extension's tool (objekat/Shared/ExtensionToolKeys.swift): Objekat's own keys always win, the first extension by
// folder name wins over the next, and whoever loses knows why. Pure.
//
//     cd tools && swiftc -parse-as-library @sound_object.files ../objekat/Shared/AppShortcutCatalog.swift \
//         ../objekat/Shared/ComputerKeyboardMap.swift ../objekat/Shared/ExtensionToolKeys.swift \
//         test_extension_tool_keys.swift -o /tmp/etk && /tmp/etk
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails = 0
func check(_ label: String, _ ok: Bool) { print((ok ? "ok    " : "FAIL  ") + label); if !ok { fails += 1 } }

@main struct Main {
    static func main() {
        func one(_ key: String?) -> ExtensionToolKey { ExtensionToolKey.resolve([("x", key)])["x"]! }
        // Every letter: free, or named as Objekat's — and the bare tools and navigation keys among them, whatever else changes.
        let taken = (UInt8(ascii: "a")...UInt8(ascii: "z")).map { String(UnicodeScalar($0)) }.filter { if case .mine = one($0) { return false }; return true }
        check("Objekat's letters: \(taken.joined())", Set("acefmprstv l".filter { $0 != " " }.map(String.init)).isSubset(of: taken))
        for l in taken { if case .app = one(l) { continue }; check("\(l): taken by the app and nothing else", false) }
        check("n, b, g, k are free", ["n", "b", "g", "k"].allSatisfy { !taken.contains($0) })
        check("a capital is its letter", one("N") == .mine("n"))
        check("nothing asked for", one(nil) == ExtensionToolKey.none && one("") == ExtensionToolKey.none)
        for bad in ["nn", "4", "é", "/", " ", "⌘n", "\u{1B}", "ß", "😀"] { check("\(bad.debugDescription) refused", one(bad) == .invalid(bad)) }
        let r = ExtensionToolKey.resolve([("a", "c"), ("b", "n"), ("c", "N"), ("d", "n"), ("e", "b"), ("f", nil)])
        check("the first has it", r["b"] == .mine("n"))
        check("the others are told who", r["c"] == .other("n", "b") && r["d"] == .other("n", "b"))
        check("one that was refused holds nothing", r["e"] == .mine("b") && r["f"] == ExtensionToolKey.none)
        let menu = AppShortcutCatalog().adding([AppShortcut("m", .char("n"), .exact([]), label: "", context: "menu", kind: .menu, literalLabel: "New")])
        check("a key the menu takes is the app's", ExtensionToolKey.resolve([("x", "n")], catalog: menu)["x"] != .mine("n"))
        print(fails == 0 ? "ALL GOOD" : "\(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }
}
