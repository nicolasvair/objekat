// The Finder tab's colour slots — the row the hand reorders, adds to and removes from — asserted with
// no screen.
//
// `FinderSlotStore` (`Shared/FinderSlotStore.swift`): the empty start, the colour a new slot takes,
// add / rename / recolour / change of folder / remove / move by id, the slots with no folder skipped at
// reading, the active slot following its slot through a move and forgotten with it, the persistence as `finder.slots.v2` and the one-time reading
// of the first version's keys (`finder.slots` six paths + `finder.activeSlot` index). The persistence
// is exercised on an IN-MEMORY `UserDefaults` (`MemoryDefaults`, nothing reaches cfprefsd or a plist) —
// never the app's domain — and the ephemeral store (`--no-recent` / `--headless`) is checked to write
// nothing at all.
//
//     cd tools && swiftc -parse-as-library $(./perception_flags.sh) \
//         ../objekat/Shared/FinderSlotStore.swift \
//         ../objekat/Shared/PluginBrowserModel.swift \
//         ../objekat/Shared/PluginCategoryStore.swift \
//         ../objekat/App/LaunchArguments.swift \
//         test_finder_slot_store.swift -o /tmp/fss && /tmp/fss
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails: [String] = []
var total = 0

func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if ok { print("ok    " + label) }
    else { fails.append(label); print("FAIL  \(label)  \(detail)") }
}

/// A `UserDefaults` that keeps everything in a dictionary: a suite (`UserDefaults(suiteName:)`) would
/// leave a plist in ~/Library/Preferences behind it.
final class MemoryDefaults: UserDefaults {
    var store: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { store[key] }
    override func array(forKey key: String) -> [Any]? { store[key] as? [Any] }
    override func string(forKey key: String) -> String? { store[key] as? String }
    override func set(_ value: Any?, forKey key: String) { store[key] = value }
    override func set(_ value: Int, forKey key: String) { store[key] = value }
    override func removeObject(forKey key: String) { store[key] = nil }
}

@main
enum FinderSlotStoreTest {
    static func main() {
        let d = MemoryDefaults()

        // ── the empty start ──
        let fresh = FinderSlotStore(defaults: d, ephemeral: false)
        check("a fresh store has no slot", fresh.slots.isEmpty)
        check("no slot is active", fresh.activeID == nil)

        // ── next colour ──
        let base = PluginCategoryPalette.base
        check("next colour: the first default colour nobody wears", FinderSlotStore.nextColour(after: [0, 3]) == 6)
        check("next colour: a removed default colour comes back first",
              FinderSlotStore.nextColour(after: base.filter { $0 != 3 }) == 3)
        let beyond = FinderSlotStore.nextColour(after: base)
        check("next colour: past the defaults, the first palette colour nobody wears",
              beyond == 1, "\(beyond)")
        let all = Array(0..<PluginCategoryPalette.count)
        check("next colour: every colour worn → the least worn, in order (a default first)",
              FinderSlotStore.nextColour(after: all) == base[0])
        check("next colour: every colour worn, one of them twice → not that one",
              FinderSlotStore.nextColour(after: all + [base[0]]) == base[1])

        // ── add / path / active / move / remove ──
        let base2 = PluginCategoryPalette.base
        let s = FinderSlotStore(defaults: d, ephemeral: false)
        check("add: no slot without a folder", s.addSlot(path: "") == nil && s.slots.isEmpty)
        for p in ["/tmp/a", "/tmp/b", "/tmp/c"] { s.addSlot(path: p) }
        check("add: appended, in the base colours in order", s.slots.map(\.colour) == Array(base2.prefix(3)))
        check("add: ids are distinct", Set(s.slots.map(\.id)).count == 3)
        check("name: the folder's by default", s.slots.map(\.displayName) == ["a", "b", "c"])
        let first = s.slots[0].id, third = s.slots[2].id
        check("path(of:)", s.path(of: first) == "/tmp/a" && s.path(of: "nope") == nil)

        // ── rename / recolour / change of folder ──
        s.setName("  Kicks  ", for: first)
        check("rename: trimmed", s.slot(first)?.displayName == "Kicks")
        s.setName("   ", for: first)
        check("rename: blank gives the folder's name back", s.slot(first)?.name == nil && s.slot(first)?.displayName == "a")
        s.setName("a", for: first)
        check("rename: the folder's own name is no name", s.slot(first)?.name == nil)
        s.setName(String(repeating: "x", count: 80), for: first)
        check("rename: cut like a category's", s.slot(first)?.name?.count == PluginCategoryStore.maxNameLength)
        s.setName("Kicks", for: first)
        s.setColour(1, for: first)
        s.setColour(99, for: first)
        check("recolour: a palette index, nothing else", s.slot(first)?.colour == 1)
        s.setPath("/tmp/other", for: first)
        check("change of folder: colour and name kept",
              s.slot(first)?.path == "/tmp/other" && s.slot(first)?.colour == 1 && s.slot(first)?.displayName == "Kicks")
        s.setName("", for: first)
        check("change of folder: an unnamed slot follows its folder", s.slot(first)?.displayName == "other")
        s.setPath("", for: first)
        check("change of folder: never to none", s.slot(first)?.path == "/tmp/other")
        s.setName("Kicks", for: first)

        s.setActive(third)
        check("setActive", s.activeID == third)
        s.setActive("nope")
        check("an unknown id makes no slot active", s.activeID == nil)
        s.setActive(third)
        s.moveSlot(third, to: 0)
        check("move: the slot lands at the index asked", s.slots[0].id == third && s.slots[1].id == first)
        check("move: it keeps its colour and its folder", s.slots[0].colour == base2[2] && s.slots[0].path == "/tmp/c")
        check("move: the active slot follows it (by id)", s.activeID == third && s.activeSlot?.path == "/tmp/c")
        s.moveSlot(third, to: 99)
        check("move: an index past the end is clamped to the end", s.slots.last?.id == third)
        s.setActive(third)
        s.removeSlot(third)
        check("remove: the slot is gone", s.slot(third) == nil && s.slots.count == 2)
        check("remove: the active slot removed leaves none active", s.activeID == nil)
        s.removeSlot("nope")
        check("remove: an unknown id changes nothing", s.slots.count == 2)

        // ── persistence (v2) ──
        let order = s.slots.map(\.id)
        let again = FinderSlotStore(defaults: d, ephemeral: false)
        check("v2: the order is read back", again.slots.map(\.id) == order)
        check("v2: colours, paths and names are read back", again.slots == s.slots)
        let last = again.slots[0].id
        again.setPath("/tmp/z", for: last)
        again.setActive(last)
        check("v2: the active slot is read back", FinderSlotStore(defaults: d, ephemeral: false).activeID == last)
        while let id = again.slots.first?.id { again.removeSlot(id) }
        let empty = FinderSlotStore(defaults: d, ephemeral: false)
        check("v2: a row emptied by hand stays empty", empty.slots.isEmpty)

        // ── the empty slots of an earlier row are skipped, the others keep order and colour ──
        let d0 = MemoryDefaults()
        d0.set([["id": "A", "colour": 0, "path": "/s/a"], ["id": "B", "colour": 3, "path": ""],
                ["id": "C", "colour": 6, "path": "/s/c", "name": "Mine"], ["id": "D", "colour": 9, "path": "/s/d"],
                ["id": "E", "colour": 12, "path": "/s/e"]] as [[String: Any]], forKey: FinderSlotStore.slotsKey)
        d0.set("B", forKey: FinderSlotStore.activeKey)
        let old = FinderSlotStore(defaults: d0, ephemeral: false)
        check("v2: empty slots are skipped", old.slots.map(\.id) == ["A", "C", "D", "E"])
        check("v2: the others keep their colour", old.slots.map(\.colour) == [0, 6, 9, 12])
        check("v2: a stored name is read", old.slots[1].displayName == "Mine")
        check("v2: an active empty slot is none", old.activeID == nil)

        // ── the first version's keys ──
        let d1 = MemoryDefaults()
        d1.set(["/old/a", "", "/old/c", "", "", ""], forKey: FinderSlotStore.legacySlotsKey)
        d1.set(2, forKey: FinderSlotStore.legacyActiveKey)
        let mig = FinderSlotStore(defaults: d1, ephemeral: false)
        check("v1: only the filled slots, in their position's colour", mig.slots.map(\.colour) == [base[0], base[2]])
        check("v1: the paths in order", mig.slots.map(\.path) == ["/old/a", "/old/c"])
        check("v1: the active INDEX becomes that slot's id", mig.activeID == mig.slots[1].id)
        check("v1: reading does not write v2", d1.object(forKey: FinderSlotStore.slotsKey) == nil)
        mig.moveSlot(mig.slots[1].id, to: 0)
        let mig2 = FinderSlotStore(defaults: d1, ephemeral: false)
        check("v1 → v2: the first write moves the row to v2", mig2.slots.first?.path == "/old/c")

        // ── ephemeral ──
        let d2 = MemoryDefaults()
        d2.set(["/real"], forKey: FinderSlotStore.legacySlotsKey)
        let eph = FinderSlotStore(defaults: d2, ephemeral: true)
        check("ephemeral: starts empty, whatever is stored", eph.slots.isEmpty)
        let e = eph.addSlot(path: "/x")!
        eph.addSlot(path: "/y")
        eph.setName("n", for: e.id)
        eph.setColour(2, for: e.id)
        eph.setActive(e.id)
        eph.moveSlot(e.id, to: 1)
        eph.removeSlot(eph.slots[0].id)
        check("ephemeral: writes nothing",
              d2.object(forKey: FinderSlotStore.slotsKey) == nil && d2.object(forKey: FinderSlotStore.activeKey) == nil
              && (d2.array(forKey: FinderSlotStore.legacySlotsKey) as? [String]) == ["/real"])

        print("\n\(total - fails.count)/\(total) passed")
        if !fails.isEmpty { print("FAILED:"); fails.forEach { print("  - \($0)") }; exit(1) }
        print("ALL OK")
    }
}
