import Foundation
import Perception

// MARK: - The Finder tab's colour slots

/// One slot of the Finder tab's colour row: a colour and the folder it remembers (never none), under the
/// folder's name or the one the hand gave it. `id` is the slot's identity for its whole life — the row
/// can be REORDERED, so a position is not one — and `colour` travels with it.
struct FinderSlot: Equatable, Identifiable, Sendable {
    let id: String
    /// An index into the plugin browser's category colours (`ObjekatPalette.pluginCategory`).
    var colour: Int
    var path: String
    /// The name the hand gave it, nil = the folder's (the folder on disk is never renamed).
    var name: String? = nil

    var folderName: String { (path as NSString).lastPathComponent }
    var displayName: String { name ?? folderName }
}

/// The Finder tab's colour slots (the left panel's sound library): each remembers ONE folder, and a
/// click on its colour shows that folder. It is the APP's memory, not the project's — a folder of
/// sounds is the same folder whatever the session — kept in `UserDefaults` (the app is not
/// sandboxed, so a plain path is enough: no security-scoped bookmark).
///
/// The row starts EMPTY: the hand adds a slot with "+" (a folder is asked, the slot takes the next of
/// the plugin browser's colours), then reorders (drag), renames, recolours, moves to another folder or
/// removes it. Stored as `finder.slots.v2`, an array of `{id, colour, path, name?}`; the six-paths
/// array of the first version (`finder.slots` + the `finder.activeSlot` index) is read once if v2 is
/// absent. In both, a slot with no folder (an earlier row had empty ones) is skipped.
///
/// Also remembers WHICH slot is shown (`activeID`), so the Finder opens where it was left. A test
/// never touches the real domain: under `--no-recent` or `--headless` the slots live in this
/// process only and start empty (same discretion as `PluginCategoryStore`).
@Perceptible
final class FinderSlotStore {

    /// The one store of the app.
    static let shared = FinderSlotStore()

    static let slotsKey = "finder.slots.v2"
    static let activeKey = "finder.activeSlotID"
    /// The first version's keys (six paths, an active INDEX): read when v2 is absent, never written.
    static let legacySlotsKey = "finder.slots"
    static let legacyActiveKey = "finder.activeSlot"

    /// The colours the slots take first, in order (the plugin browser's base ones).
    static var defaultColours: [Int] { PluginCategoryPalette.base }

    /// The ordered slots.
    private(set) var slots: [FinderSlot]
    /// The slot whose folder the Finder is showing, nil = none (a folder chosen outside the slots).
    private(set) var activeID: String?

    @PerceptionIgnored private let defaults: UserDefaults
    @PerceptionIgnored private let isEphemeral: Bool

    init(defaults: UserDefaults = .standard, ephemeral: Bool = PluginCategoryStore.processIsEphemeral) {
        self.defaults = defaults
        self.isEphemeral = ephemeral
        if ephemeral {
            slots = []
            activeID = nil
            return
        }
        if let stored = defaults.array(forKey: Self.slotsKey) as? [[String: Any]] {
            var seen = Set<String>()
            slots = stored.compactMap { d in
                guard let id = d["id"] as? String, !id.isEmpty,
                      let colour = d["colour"] as? Int,
                      let path = d["path"] as? String, !path.isEmpty,
                      seen.insert(id).inserted else { return nil }
                return FinderSlot(id: id, colour: colour, path: path,
                                  name: Self.cleanedName(d["name"] as? String, path: path))
            }
            let active = defaults.string(forKey: Self.activeKey)
            activeID = slots.contains { $0.id == active } ? active : nil
        } else {
            // The first version: six paths by position, the active slot by index.
            let paths = (defaults.array(forKey: Self.legacySlotsKey) as? [String]) ?? []
            let row: [FinderSlot?] = paths.enumerated().map { i, path in
                guard !path.isEmpty, i < Self.defaultColours.count else { return nil }
                return FinderSlot(id: UUID().uuidString, colour: Self.defaultColours[i], path: path)
            }
            slots = row.compactMap { $0 }
            let index = defaults.object(forKey: Self.legacyActiveKey) as? Int
            activeID = index.flatMap { row.indices.contains($0) ? row[$0]?.id : nil }
        }
    }

    /// A name as the slot keeps it: cut like a category's (@see PluginCategoryStore.cleanedName); blank,
    /// or the folder's own, is no name at all — the slot then follows its folder.
    static func cleanedName(_ text: String?, path: String) -> String? {
        guard let text else { return nil }
        let name = PluginCategoryStore.cleanedName(text)
        let folder = (path as NSString).lastPathComponent
        return name.isEmpty || name == PluginCategoryStore.cleanedName(folder) ? nil : name
    }

    /// The colour a NEW slot takes: the first of the default colours no slot wears, then the first of
    /// the whole palette no slot wears; when every colour is worn, the one worn the fewest times
    /// (earliest in that order on a tie) — so a long row still cycles evenly.
    static func nextColour(after used: [Int], paletteCount: Int = PluginCategoryPalette.count) -> Int {
        let order = defaultColours + (0..<paletteCount).filter { !defaultColours.contains($0) }
        if let free = order.first(where: { !used.contains($0) }) { return free }
        var best = order.first ?? 0
        var bestCount = Int.max
        for c in order {
            let n = used.filter { $0 == c }.count
            if n < bestCount { best = c; bestCount = n }
        }
        return best
    }

    // MARK: Reading

    func slot(_ id: String) -> FinderSlot? { slots.first { $0.id == id } }

    /// The folder of a slot, nil when unknown.
    func path(of id: String) -> String? { slot(id)?.path }

    var activeSlot: FinderSlot? { activeID.flatMap(slot) }

    // MARK: Writing

    /// Gives a slot another folder; its colour and the name the hand gave it stay.
    func setPath(_ path: String, for id: String) {
        guard !path.isEmpty, let i = slots.firstIndex(where: { $0.id == id }), slots[i].path != path else { return }
        slots[i].path = path
        persistSlots()
    }

    /// Names a slot; a blank name gives it back the folder's.
    func setName(_ name: String, for id: String) {
        guard let i = slots.firstIndex(where: { $0.id == id }) else { return }
        let new = Self.cleanedName(name, path: slots[i].path)
        guard slots[i].name != new else { return }
        slots[i].name = new
        persistSlots()
    }

    func setColour(_ colour: Int, for id: String) {
        guard (0..<PluginCategoryPalette.count).contains(colour),
              let i = slots.firstIndex(where: { $0.id == id }), slots[i].colour != colour else { return }
        slots[i].colour = colour
        persistSlots()
    }

    func setActive(_ id: String?) {
        let valid = id.flatMap { slot($0) == nil ? nil : $0 }
        guard activeID != valid else { return }
        activeID = valid
        persistActive()
    }

    /// Appends a slot holding `path` at the end of the row, in the next colour (@see `nextColour`).
    /// nil for an empty path: there is no slot without a folder.
    @discardableResult
    func addSlot(path: String) -> FinderSlot? {
        guard !path.isEmpty else { return nil }
        let s = FinderSlot(id: UUID().uuidString, colour: Self.nextColour(after: slots.map(\.colour)), path: path)
        slots.append(s)
        persistSlots()
        return s
    }

    /// Removes a slot (its folder is only forgotten: nothing on disk is touched). The slot shown
    /// leaves the Finder on its folder, on no slot.
    func removeSlot(_ id: String) {
        guard let i = slots.firstIndex(where: { $0.id == id }) else { return }
        slots.remove(at: i)
        if activeID == id { activeID = nil; persistActive() }
        persistSlots()
    }

    /// Moves a slot so that it lands at `index` of the row AFTER the move (clamped). The drag of the
    /// row calls it with the position of the slot it was dropped on.
    func moveSlot(_ id: String, to index: Int) {
        guard let from = slots.firstIndex(where: { $0.id == id }) else { return }
        let to = max(0, min(slots.count - 1, index))
        guard from != to else { return }
        let s = slots.remove(at: from)
        slots.insert(s, at: to)
        persistSlots()
    }

    // MARK: Persistence

    private func persistSlots() {
        guard !isEphemeral else { return }
        defaults.set(slots.map { s in
            var d: [String: Any] = ["id": s.id, "colour": s.colour, "path": s.path]
            if let name = s.name { d["name"] = name }
            return d
        }, forKey: Self.slotsKey)
    }

    private func persistActive() {
        guard !isEphemeral else { return }
        if let activeID { defaults.set(activeID, forKey: Self.activeKey) }
        else { defaults.removeObject(forKey: Self.activeKey) }
    }
}
