import Foundation

// The export QUEUE — the arithmetic of "several exports, one after the other, prepared now and rendered
// later", with nothing behind it: no engine, no view-model, no localisation, no clock but the one it is
// handed. It is the half of the feature that depends on nothing, so it compiles alone and is asserted
// with no screen. @see tools/test_export_queue.swift. The machinery that runs it (freezing the project,
// starting the next element, hooking the end of a render) is `EditViewModel+ExportQueue`.
//
// An ELEMENT is what one press of "add to the queue" froze: the settings, the files it will write, and
// (the generic `Payload`, opaque here) whatever the runner needs to render it later. A batch of regions
// is ONE element with several files. Elements run strictly one after the other, first in first out;
// only the ones still waiting can be reordered or removed, and a running one is only ever cancelled.
//
// Four rules that are not obvious:
//   • COLLISIONS between elements are renamed, not refused: two elements aimed at the same file would
//     overwrite each other, so the second takes ` (2)`, ` (3)`… — tested on the whole path, case-
//     insensitively and on the canonical Unicode form (APFS ignores both), against every element that
//     has not ended and against what a render outside the queue is writing. The rename is announced
//     (`renamed`), it is never silent.
//   • PAUSE keeps the elements and stops the next from starting. A running element is not stopped by
//     it. `isActive` (something is running, or something waits and nothing holds it) is what the rest
//     of the app asks — a paused queue with waiting elements is NOT active, so it blocks nothing.
//   • FINISHED elements stay in the list (the history of the session) until removed or cleared; their
//     failures are reported ONCE, in a single summary at the end of the queue, not one alert each.
//   • `clear(cancelRunning:)` never deletes the running element out from under its render: it flags it,
//     and the element goes the moment it ends.

struct ExportQueue<Payload> {

    enum State: Equatable {
        case pending
        case running
        case done
        case failed(String)
        case cancelled

        var isFinished: Bool {
            switch self {
            case .pending, .running: return false
            default: return true
            }
        }
    }

    /// How an element ended (what `finish` takes).
    enum Outcome: Equatable {
        case done
        case failed(String)
        case cancelled

        var state: State {
            switch self {
            case .done: return .done
            case .failed(let m): return .failed(m)
            case .cancelled: return .cancelled
            }
        }
    }

    /// A file that was renamed to avoid another element's: what was asked, what it became.
    struct Renamed: Equatable {
        var from: String
        var to: String
    }

    /// One line of a batch element: a region's file and what became of it. Frozen at the end.
    struct RegionOutcome: Equatable {
        var name: String
        var file: URL
        var state: State
    }

    struct Item: Identifiable {
        let id: UUID
        var projectName: String
        /// What the user sees in the list: the file's name, or "n regions".
        var label: String
        /// Every file the element will write (several for a batch of regions), after collision renames.
        var plannedFiles: [URL]
        var renamed: [Renamed]
        var state: State
        var regionOutcomes: [RegionOutcome]
        /// The files really written, in order (filled at the end).
        var writtenURLs: [URL]
        /// A non-fatal remark (a source file changed since the freeze…). Failures live in `state`.
        var warnings: [String]
        var addedAt: Date
        var startedAt: Date?
        var endedAt: Date?
        var payload: Payload
        /// Its failure was already told (in a summary): never told twice.
        var reported: Bool = false
        /// `clear(cancelRunning: true)` flagged it: it leaves the list the moment its render ends.
        var discardWhenFinished: Bool = false

        var failureMessage: String? {
            if case .failed(let m) = state { return m }
            return nil
        }
    }

    private(set) var items: [Item] = []
    /// Nothing new starts while paused; a running element carries on.
    var paused: Bool = false

    init() {}

    // MARK: Reading

    var running: Item? { items.first { $0.state == .running } }
    var pending: [Item] { items.filter { $0.state == .pending } }
    var hasRunning: Bool { items.contains { $0.state == .running } }
    var hasPending: Bool { items.contains { $0.state == .pending } }

    /// Something is running, or something waits and nothing holds it back. What "the queue is working"
    /// means for everything else (a manual export is refused, the scripts wait, the quit is asked).
    var isActive: Bool { hasRunning || (!paused && hasPending) }

    /// Something has not ended (paused or not): the files it needs must not go away under it (the FLAC
    /// archive, the disk clean-up).
    var hasUnfinished: Bool { hasRunning || hasPending }

    func item(_ id: Item.ID) -> Item? { items.first { $0.id == id } }

    /// The 0-based place among the WAITING elements, or nil (unknown, running, finished).
    func position(of id: Item.ID) -> Int? {
        pending.firstIndex { $0.id == id }
    }

    /// Every destination an unfinished element is going to write.
    var reservedFiles: [URL] {
        items.filter { !$0.state.isFinished }.flatMap(\.plannedFiles)
    }

    /// The next element to start: the first one waiting — nil when paused, when one is already
    /// running (strictly sequential) or when nothing waits.
    func nextRunnable() -> Item.ID? {
        guard !paused, !hasRunning else { return nil }
        return items.first { $0.state == .pending }?.id
    }

    // MARK: Collisions

    /// What two paths are compared by: the whole path, on the canonical form, without case.
    static func pathKey(_ url: URL) -> String {
        RegionExportNaming.collisionKey(url.standardizedFileURL.path)
    }

    /// Gives every file a name no one else is going to use. `against` = what is already taken (the
    /// destinations of the unfinished elements, a render in progress outside the queue). A file whose
    /// path is taken gets ` (2)`, ` (3)`… before its extension, in the order given; the names it
    /// takes are taken in their turn, so two files of one call never end up equal either.
    static func resolveCollisions(files: [URL], against: [URL])
        -> (files: [URL], renamed: [Renamed]) {
        var taken = Set(against.map { pathKey($0) })
        var out: [URL] = []
        var renamed: [Renamed] = []
        for url in files {
            var candidate = url
            if taken.contains(pathKey(candidate)) {
                let ext = url.pathExtension
                let base = url.deletingPathExtension().lastPathComponent
                let folder = url.deletingLastPathComponent()
                var n = 1
                repeat {
                    n += 1
                    let name = "\(base) (\(n))"
                    candidate = folder.appendingPathComponent(name)
                    if !ext.isEmpty { candidate = candidate.appendingPathExtension(ext) }
                } while taken.contains(pathKey(candidate))
                renamed.append(Renamed(from: url.lastPathComponent, to: candidate.lastPathComponent))
            }
            taken.insert(pathKey(candidate))
            out.append(candidate)
        }
        return (out, renamed)
    }

    /// The same, against the queue's own unfinished elements plus `alsoAgainst`.
    func resolvingCollisions(files: [URL], alsoAgainst extra: [URL] = [])
        -> (files: [URL], renamed: [Renamed]) {
        Self.resolveCollisions(files: files, against: reservedFiles + extra)
    }

    // MARK: Writing

    /// Adds an element at the end. The files are taken as they are: run `resolvingCollisions` first.
    @discardableResult
    mutating func append(projectName: String, label: String, plannedFiles: [URL],
                         renamed: [Renamed] = [], payload: Payload, now: Date = Date()) -> Item.ID {
        let item = Item(id: UUID(), projectName: projectName, label: label, plannedFiles: plannedFiles,
                        renamed: renamed, state: .pending, regionOutcomes: [], writtenURLs: [],
                        warnings: [], addedAt: now, startedAt: nil, endedAt: nil, payload: payload)
        items.append(item)
        return item.id
    }

    /// pending → running. Refused when the element is not waiting, or when another one is running.
    @discardableResult
    mutating func start(_ id: Item.ID, now: Date = Date()) -> Bool {
        guard !hasRunning, let i = items.firstIndex(where: { $0.id == id }),
              items[i].state == .pending else { return false }
        items[i].state = .running
        items[i].startedAt = now
        return true
    }

    /// running → done / failed / cancelled. Refused when the element is not running. Returns the
    /// element as it ended (its payload is what the caller releases) — or nil if refused. An element
    /// flagged by `clear(cancelRunning:)` leaves the list here.
    @discardableResult
    mutating func finish(_ id: Item.ID, outcome: Outcome, written: [URL] = [],
                         regionOutcomes: [RegionOutcome]? = nil, now: Date = Date()) -> Item? {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].state == .running else { return nil }
        items[i].state = outcome.state
        items[i].writtenURLs = written
        if let regionOutcomes { items[i].regionOutcomes = regionOutcomes }
        items[i].endedAt = now
        let ended = items[i]
        if ended.discardWhenFinished { items.remove(at: i) }
        return ended
    }

    /// Updates a running batch element's lines (so a list can show the regions as they end).
    mutating func setRegionOutcomes(_ outcomes: [RegionOutcome], for id: Item.ID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].regionOutcomes = outcomes
    }

    mutating func addWarning(_ text: String, to id: Item.ID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].warnings.append(text)
    }

    enum RemoveResult {
        case removed(Item)
        case notFound
        /// A running element is cancelled, never removed.
        case running
    }

    /// Takes a waiting or finished element out of the list.
    mutating func remove(_ id: Item.ID) -> RemoveResult {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return .notFound }
        if items[i].state == .running { return .running }
        return .removed(items.remove(at: i))
    }

    struct ClearResult {
        /// The payloads of every element taken out (the caller releases what they hold; releasing
        /// twice must be harmless — a finished element's was released when it ended).
        var released: [Payload]
        /// The running element was flagged and must be cancelled by the caller.
        var cancelRunning: Bool
    }

    /// Empties the list. The running element stays (its render is still going) unless
    /// `cancelRunning`, in which case it is flagged to leave the moment it ends and the caller is told
    /// to cancel it.
    mutating func clear(cancelRunning: Bool) -> ClearResult {
        var released: [Payload] = []
        var flagged = false
        var kept: [Item] = []
        for var item in items {
            if item.state == .running {
                if cancelRunning { item.discardWhenFinished = true; flagged = true }
                kept.append(item)
            } else {
                released.append(item.payload)
            }
        }
        items = kept
        return ClearResult(released: released, cancelRunning: flagged)
    }

    /// Moves a WAITING element to a place among the waiting ones (0 = next). Refused when the
    /// element is not waiting or the place is out of bounds. The running and finished elements keep
    /// their rows: only the waiting rows trade places.
    @discardableResult
    mutating func move(_ id: Item.ID, toPendingIndex target: Int) -> Bool {
        let slots = items.indices.filter { items[$0].state == .pending }
        guard let from = slots.firstIndex(where: { items[$0].id == id }),
              target >= 0, target < slots.count else { return false }
        var waiting = slots.map { items[$0] }
        let moved = waiting.remove(at: from)
        waiting.insert(moved, at: target)
        for (slot, item) in zip(slots, waiting) { items[slot] = item }
        return true
    }

    // MARK: Summary

    /// The failures not yet told: what one summary at the end of the queue reports.
    var deferredFailures: [Item] {
        items.filter { !$0.reported && $0.failureMessage != nil }
    }

    /// How the summary's sentences are made (localised by the caller): the header over `n` failures,
    /// and the line about `n` cancelled elements.
    struct SummaryText {
        var failed: (Int) -> String
        var cancelled: (Int) -> String
    }

    /// One text for the whole queue, or nil when there is nothing to tell. A summary is owed only when
    /// something FAILED: an element the user cancelled is not an error, and cancellations alone say
    /// nothing. When there are failures the cancelled count is added, since it explains the missing
    /// files. Failures already told are not told again.
    func summary(localize: SummaryText) -> String? {
        let failures = deferredFailures
        guard !failures.isEmpty else { return nil }
        var lines = [localize.failed(failures.count)]
        for item in failures {
            lines.append("• \(item.label) — \(item.failureMessage ?? "")")
        }
        let cancelled = items.filter { !$0.reported && $0.state == .cancelled }.count
        if cancelled > 0 { lines.append(localize.cancelled(cancelled)) }
        return lines.joined(separator: "\n")
    }

    /// Marks every finished element as told (after a summary, or when the user dismissed it).
    mutating func markSummarized() {
        for i in items.indices where items[i].state.isFinished { items[i].reported = true }
    }
}
