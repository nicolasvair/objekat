import Foundation

// MARK: - What stays of an extension: a tool, a panel, its data in the project (M-CTL-15, M-CTL-16)
//
// A manifest may declare ONE tool and ONE permanent panel. Both are still the extension's own PROCESS, launched by the
// registry like a menu entry (@see ExtensionRegistry.start), with a TOKEN in its environment that says whose it is:
//
//  - the TOOL is a button of the bar. One click on the timeline = one launch; while it works, another click is refused and
//    Esc stops it. Its key is served LAST, after the app's keys and the user's (@see ExtensionToolKeys);
//  - the PANEL runs for as long as it is open. Its window is the app's: it is there, greyed, before the process has declared
//    anything and after it died. Not launched again by itself: closing and opening it does;
//  - the DATA is what the extension keeps in the project, by folder name. It goes through the undo with the objects. The rest
//    (the name, the tool's title, whether the panel is open) is what a project says of an extension that is not there.
//
// A project never says WHAT to launch: only the name of a folder, looked up among the extensions installed. When the
// document changes, every process launched here is stopped, its token is void and its connections are cut: a late write
// cannot land in another project.

/// A process launched for a tool's click or for a panel.
final class ExtensionJob {
    enum Part { case tool, panel }
    let token = UUID().uuidString
    let folder: String
    let part: Part
    fileprivate(set) var process: Process?
    fileprivate(set) var stopping = false
    /// The connections it showed its token on: they go with it.
    fileprivate var connections: Set<UUID> = []
    init(folder: String, part: Part) { self.folder = folder; self.part = part }
}

/// An open permanent panel. `id` is the panel's in `ExtensionPanelStore` once its process has declared it.
struct ExtensionPanelSlot: Equatable {
    enum State: String { case running, stopped, absent }
    let id: UUID
    let title: String
    let name: String
    var token: String?
    var state: State
    /// Why there is nothing to show in it (stopped, absent).
    var reason = ""
}

/// A button of the timeline's bar, whether its extension is there or not.
struct ExtensionToolItem: Identifiable, Equatable {
    let folder: String
    let title: String
    let name: String
    let key: ExtensionToolKey
    /// A control mapping of the project sits on its key, and wins.
    var keyMapped = false
    /// Why it cannot be taken in hand (nil = it can).
    var reason: String?
    var id: String { folder }
    var letter: Character? { if case .mine(let c) = key, !keyMapped { return c }; return nil }
    /// Why it has not the key it asks for.
    var keyReason: String? {
        switch key {
        case .none: return nil
        case .mine(let c): return keyMapped ? L("extension.key.mapped", c.uppercased()) : nil
        case .invalid(let raw): return L("extension.key.invalid", raw)
        case .app(let c, let used): return L("extension.key.app", c.uppercased(), used.literalLabel ?? L(used.labelKey))
        case .other(let c, let folder):
            return L("extension.key.other", c.uppercased(), ExtensionRegistry.shared.plugin(named: folder)?.displayName ?? folder)
        }
    }
    var help: String {
        let head = letter.map { "\(title) (\($0.uppercased())) — \(name)" } ?? "\(title) — \(name)"
        return ([head] + [reason, keyReason].compactMap { $0 }).joined(separator: "\n")
    }
}

extension EditViewModel {

    // MARK: The project's file

    static let extensionDataBytes = 1_000_000
    /// Beyond some 500 levels a file cannot be read back at all.
    static let extensionDataDepth = 32

    func takeExtensions(from doc: ProjectDocument?) {
        var info = doc?.extensions?.objectValue ?? [:]
        var data: [String: JSONValue] = [:]
        for (folder, entry) in info {
            guard case .object(var known) = entry, let kept = known.removeValue(forKey: "data") else { continue }
            data[folder] = kept
            info[folder] = .object(known)
        }
        extensionInfo = info
        extensionData = data
    }

    /// Written back as it was read, whatever it holds. Only the entry of an extension that is there, and that keeps nothing
    /// any more, goes.
    func extensionsForDocument() -> JSONValue? {
        var out: [String: JSONValue] = [:]
        for folder in Set(extensionInfo.keys).union(extensionData.keys) {
            let info = extensionInfo[folder] ?? .object([:])
            guard case .object(var entry) = info else { out[folder] = info; continue }
            if let data = extensionData[folder] {
                entry["data"] = data
            } else if ExtensionRegistry.shared.plugin(named: folder) != nil, !isExtensionPanelOpen(folder),
                      Set(entry.keys).isSubset(of: ["name", "tool", "panel"]) { continue }
            out[folder] = .object(entry)
        }
        return out.isEmpty ? nil : .object(out)
    }

    /// What the project will say of the extension the day it is not there. Called when it begins to use it.
    private func noteExtension(_ folder: String, panelOpen: Bool? = nil) {
        guard let plugin = ExtensionRegistry.shared.plugin(named: folder) else { return }
        var entry = extensionInfo[folder]?.objectValue ?? [:]
        entry["name"] = .string(plugin.displayName)
        entry["tool"] = plugin.manifest.tool.map { tool in
            .object(["title": .string(tool.title), "key": .stringOrNull(tool.key)].filter { $0.value != .null })
        }
        if let panel = plugin.manifest.panel {
            entry["panel"] = .object(["title": .string(panel.title), "open": .bool(panelOpen ?? isExtensionPanelOpen(folder))])
        }
        if extensionInfo[folder] != .object(entry) { extensionInfo[folder] = .object(entry) }
    }

    /// The name of an extension the project uses, there or not.
    func extensionName(_ folder: String) -> String {
        ExtensionRegistry.shared.plugin(named: folder)?.displayName ?? extensionInfo[folder]?["name"]?.stringValue ?? folder
    }

    /// The extensions the project uses and that are not installed.
    var absentExtensions: [String] {
        Set(extensionInfo.keys).union(extensionData.keys)
            .filter { ExtensionRegistry.shared.plugin(named: $0) == nil }.sorted()
    }

    // MARK: The data

    func extensionDataObject(_ folder: String) -> [String: JSONValue] { extensionData[folder]?.objectValue ?? [:] }

    /// `values`: a key and its new value, null taking the key away.
    func setExtensionData(_ values: [String: JSONValue], by job: ExtensionJob) throws {
        var data = extensionDataObject(job.folder)
        for (key, value) in values {
            guard value.depth <= Self.extensionDataDepth else {
                throw CommandError(code: .bad_params, message: "'\(key)' is nested more than \(Self.extensionDataDepth) levels deep")
            }
            if value == .null { data.removeValue(forKey: key) } else { data[key] = value }     // `nil` would read as `.null`
        }
        let kept: JSONValue? = data.isEmpty ? Optional.none : .object(data)
        if let kept, let bytes = try? kept.encodedLine().count, bytes > Self.extensionDataBytes {
            throw CommandError(code: .bad_params, message: "an extension keeps at most \(Self.extensionDataBytes) bytes in a project (\(bytes) here)")
        }
        guard kept != extensionData[job.folder] else { return }
        noteExtension(job.folder)
        extensionDataWriter = job.token
        defer { extensionDataWriter = nil }
        extensionData[job.folder] = kept
    }

    // MARK: The tuning (@see Tuning)

    /// The tunings the extensions bring, by folder.
    var tunings: [(folder: String, tuning: Tuning)] {
        ExtensionRegistry.shared.plugins.filter(\.isAvailable).flatMap { p in p.tunings.map { (p.key, $0) } }
    }

    /// The true heights the piano roll shows: one tuning and one reference note for the project, kept among the data of the
    /// extension it comes from.
    var tuningGrid: TuningGrid? {
        guard !extensionData.isEmpty else { return nil }
        for (folder, t) in tunings where extensionDataObject(folder)["tuning"]?.stringValue == t.id {
            return TuningGrid(tuning: t, root: ((extensionDataObject(folder)["root"]?.intValue ?? 0) % 12 + 12) % 12)
        }
        return nil
    }

    /// The mode in force: the intervals need a tuning, else the semitones stand in.
    var pitchGridMode: PitchGridMode {
        switch pitchGridChoice {
        case .semitones?: return .semitones
        case .frequencies?: return .frequencies
        case .reference?: return hasReference ? .reference : .semitones
        case .intervals?, nil: return tuningGrid == nil ? .semitones : .intervals
        }
    }

    /// The true heights drawn, and held to by the hand.
    var shownTuning: TuningGrid? { pitchGridMode == .intervals ? tuningGrid : nil }

    /// The hand's choices; nil leaves one as it is. No undo, as for the time's grid and its snap.
    func setPitchGrid(_ mode: PitchGridMode? = nil, snap: Bool? = nil) {
        if let mode, mode != pitchGridChoice { pitchGridChoice = mode; isDirty = true }
        if let snap, snap != pitchSnapEnabled { pitchSnapEnabled = snap; isDirty = true }
    }

    /// The true intervals the extensions bring, in their order; of two with the same ratio, the first.
    var justIntervals: [JustInterval] {
        ExtensionRegistry.shared.plugins.filter(\.isAvailable).flatMap(\.intervals).reduce(into: []) { all, i in
            if !all.contains(where: { $0.ratio == i.ratio }) { all.append(i) }
        }
    }

    /// The one drawn round the note selected, and held to by the hand.
    var justInterval: JustInterval? { justRatio.flatMap { ratio in justIntervals.first { $0.ratio == ratio } } }

    /// By its ratio; nil = none. No undo, as for the grid.
    func setJustInterval(_ ratio: String?) {
        if ratio != justRatio { justRatio = ratio; isDirty = true }
    }

    var pitchGridSettings: PitchGridSettings? {
        pitchGridChoice == nil && pitchSnapEnabled && justRatio == nil ? nil
            : .init(mode: pitchGridChoice?.rawValue, snap: pitchSnapEnabled ? nil : false, just: justRatio)
    }

    /// nil = none. One undo step. Choosing one shows it.
    func setTuning(_ chosen: (folder: String, id: String)?, root: Int) {
        var data = extensionData
        for (folder, _) in tunings {
            guard case .object(var own)? = data[folder] else { continue }
            own.removeValue(forKey: "tuning")
            own.removeValue(forKey: "root")
            data[folder] = own.isEmpty ? nil : .object(own)
        }
        if let chosen {
            var own = data[chosen.folder]?.objectValue ?? [:]
            own["tuning"] = .string(chosen.id)
            own["root"] = .int(root)
            data[chosen.folder] = .object(own)
        }
        if chosen != nil { setPitchGrid(.intervals) }
        guard data != extensionData else { return }
        pushUndo()
        if let chosen { noteExtension(chosen.folder) }
        extensionData = data
    }

    /// A panel is woken by what it did not write itself: an undo, a redo, the extension's own tool.
    func extensionDataChanged(from old: [String: JSONValue]) {
        for folder in Set(old.keys).union(extensionData.keys) where old[folder] != extensionData[folder] {
            extensionDataRevs[folder, default: 0] += 1
            if let slot = extensionPanelSlots[folder], slot.token != extensionDataWriter { scriptPanels.wake(slot.id) }
        }
    }

    // MARK: The processes

    /// The extension behind a token, for as long as its process has not been stopped.
    func extensionJob(token: String) throws -> ExtensionJob {
        guard let job = extensionJobs[token], !job.stopping else {
            throw CommandError(code: .invalid_state, message: "this token is not, or no longer, one of a running tool or panel")
        }
        if let connection = CommandCallContext.connectionID { job.connections.insert(connection) }
        return job
    }

    func runningExtensionJob(_ folder: String, _ part: ExtensionJob.Part) -> ExtensionJob? {
        extensionJobs.values.first { $0.folder == folder && $0.part == part && !$0.stopping }
    }

    /// nil = launched, else why not.
    private func launch(_ job: ExtensionJob, _ plugin: AppExtension, title: String, arguments: [String]?,
                        environment: [String: String] = [:]) -> String? {
        let started = ExtensionRegistry.shared.start(
            plugin, title: title, arguments: (plugin.manifest.arguments ?? []) + (arguments ?? []),
            environment: environment.merging(["OBJEKAT_EXTENSION_TOKEN": job.token]) { $1 }) { [weak self] code, reason in
                self?.extensionJobEnded(job, title: title, code: code, reason: reason)
            }
        guard let process = started.process else { return started.error ?? "" }
        job.process = process
        extensionJobs[job.token] = job
        return nil
    }

    /// Asked to stop, made to 2 s later. Its token is void at once, and the connections it was shown on are cut.
    private func stop(_ job: ExtensionJob) {
        guard !job.stopping, let process = job.process else { return }
        job.stopping = true
        CommandServer.shared.dropConnections(job.connections)
        func signal(_ sig: Int32) {
            guard process.isRunning else { return }
            if kill(-process.processIdentifier, sig) != 0 { kill(process.processIdentifier, sig) }
        }
        signal(SIGTERM)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { signal(SIGKILL) }
    }

    private func extensionJobEnded(_ job: ExtensionJob, title: String, code: Int32, reason: String) {
        extensionJobs[job.token] = nil
        guard !job.stopping else { return }
        switch job.part {
        case .tool:
            if code != 0 { ExtensionRegistry.shared.onFailure?(L("extension.run.failed", title), reason) }
        case .panel:
            guard let slot = extensionPanelSlots[job.folder], slot.token == job.token else { return }
            scriptPanels.end(slot.id, as: .closed)
            setSlot(job.folder, .stopped, code == 0 ? L("extension.panel.ended") : reason)
        }
    }

    /// The document on screen is leaving.
    func stopExtensionParts() {
        for job in extensionJobs.values { stop(job) }
        for slot in extensionPanelSlots.values { ExtensionPanelWindows.shared.closeSlot(slot.id) }
        extensionPanelSlots = [:]
    }

    /// The manifests were read again.
    func extensionsReloaded() {
        if let folder = folderInHand, !extensionTools.contains(where: { $0.folder == folder && $0.reason == nil }) {
            activeTool = .toolSelection
            isToolPermanent = true
            heldToolKeyCode = nil
        }
        stopExtensionParts()
        openExtensionPanels()
        // A coded effect may have come or gone with its language: the pictures are read again.
        videoObjectIndexCache = nil
        videoAudibilityRevision &+= 1
    }

    // MARK: The tool

    /// The bar's buttons: the tools installed, then those the project used and whose extension is not there.
    var extensionTools: [ExtensionToolItem] {
        let registry = ExtensionRegistry.shared
        let here = registry.plugins.compactMap { plugin -> ExtensionToolItem? in
            guard let tool = plugin.manifest.tool else { return nil }
            var item = ExtensionToolItem(folder: plugin.key, title: tool.title, name: plugin.displayName,
                                         key: registry.toolKeys[plugin.key] ?? .none, reason: plugin.unavailableReason)
            if let letter = item.letter {
                item.keyMapped = controlMappings.contains {
                    guard case .key(let chord) = $0.source, chord.modifiers.isEmpty else { return false }
                    return controlTypedKeys(chord.keyCode).plain == String(letter)
                }
            }
            return item
        }
        let gone = absentExtensions.compactMap { folder -> ExtensionToolItem? in
            guard extensionData[folder] != nil, let title = extensionInfo[folder]?["tool"]?["title"]?.stringValue else { return nil }
            let name = extensionName(folder)
            return ExtensionToolItem(folder: folder, title: title, name: name, key: .none, reason: L("extension.absent", name))
        }
        return here + gone
    }

    func armExtensionTool(_ folder: String, locked: Bool = true, keyCode: UInt16? = nil) {
        guard let tool = extensionTools.first(where: { $0.folder == folder }), tool.reason == nil else { return }
        activeTool = .toolExtension(folder)
        isToolPermanent = locked
        heldToolKeyCode = locked ? nil : keyCode
    }

    /// A key nobody wanted: neither the app nor a mapping of the user's. Held = for as long as it is down, ⇧ = locked, as
    /// every tool. True when it is an extension's.
    func extensionToolKeyDown(keyCode: UInt16, modifiers: KeyModifiers, isRepeat: Bool) -> Bool {
        guard !isLoadingProject, modifiers.isSubset(of: .shift), let typed = controlTypedKeys(keyCode).plain,
              let tool = extensionTools.first(where: { $0.reason == nil && $0.letter.map(String.init) == typed }) else { return false }
        switch controlKeyDecision(of: KeyChord(keyCode: keyCode, modifiers: modifiers)) {     // the menu as it is now
        case .app, .system: return false
        default: break
        }
        if !isRepeat { armExtensionTool(tool.folder, locked: modifiers.contains(.shift), keyCode: keyCode) }
        return true
    }

    /// The key that held a tool is let go: back to the selection. True when there was one.
    @discardableResult
    func releaseHeldTool(keyCode: UInt16) -> Bool {
        guard let held = heldToolKeyCode, held == keyCode else { return false }
        heldToolKeyCode = nil
        if !isToolPermanent {
            activeTool = .toolSelection
            isToolPermanent = true
        }
        return true
    }

    /// A click of the tool in hand: on the object `clicked` (with the selection it belongs to), or in the void. nil = launched,
    /// else the reason why not.
    func clickExtensionTool(clicked: UUID?, time: Double, lane: Int) -> String? {
        guard let folder = folderInHand else { return "" }                                // the callers have looked
        guard let plugin = ExtensionRegistry.shared.plugin(named: folder), let tool = plugin.manifest.tool else {
            return L("extension.absent", extensionName(folder))
        }
        guard runningExtensionJob(folder, .tool) == nil else { return L("extension.tool.busy", tool.title) }
        var environment = ["OBJEKAT_TOOL_TIME": String(format: "%.6f", time), "OBJEKAT_TOOL_LANE": String(lane)]
        if let clicked {
            let ids = selectedIDs.contains(clicked) ? selectedIDs : [clicked]
            let ordered = laneEntries.filter { ids.contains($0.item.id) }
                .sorted { ($0.absStart, $0.displayLane) < ($1.absStart, $1.displayLane) }.map(\.item.id.uuidString)
            let hidden = ids.map(\.uuidString).filter { !ordered.contains($0) }.sorted()       // inside a closed group
            environment["OBJEKAT_OBJECT_IDS"] = (ordered + hidden).joined(separator: ",")
        }
        return launch(ExtensionJob(folder: folder, part: .tool), plugin, title: tool.title, arguments: tool.arguments,
                      environment: environment)
    }

    private var folderInHand: String? { if case .toolExtension(let folder) = activeTool { return folder }; return nil }

    /// Esc: what a tool of an extension is still doing is stopped, whichever tool is in hand by now.
    func stopExtensionTools() {
        for job in extensionJobs.values where job.part == .tool { stop(job) }
    }

    // MARK: The panel

    func isExtensionPanelOpen(_ folder: String) -> Bool { extensionInfo[folder]?["panel"]?["open"]?.boolValue == true }

    /// The menu's tick, the window's ✕. Kept with the project, outside the undo, like a locked window.
    func showExtensionPanel(_ folder: String, _ shown: Bool) {
        guard shown != isExtensionPanelOpen(folder) else { return }
        noteExtension(folder, panelOpen: shown)
        if isExtensionPanelOpen(folder) != shown {          // not there: only the tick changes
            var entry = extensionInfo[folder]?.objectValue ?? [:]
            entry["panel"] = .object((entry["panel"]?.objectValue ?? [:]).merging(["open": .bool(shown)]) { $1 })
            extensionInfo[folder] = .object(entry)
        }
        isDirty = true
        if shown { openExtensionPanel(folder); return }
        guard let slot = extensionPanelSlots.removeValue(forKey: folder) else { return }
        if let job = slot.token.flatMap({ extensionJobs[$0] }) { stop(job) }
        scriptPanels.end(slot.id, as: .closed)
        ExtensionPanelWindows.shared.closeSlot(slot.id)
    }

    /// After a load: the panels the project was left with. Headless, only with a folder of the test's own: a test must never
    /// wake the user's extensions.
    func openExtensionPanels() {
        guard !isLoadingProject, hasInterface || ProcessInfo.processInfo.environment["OBJEKAT_EXTENSIONS_DIR"] != nil else { return }
        for folder in extensionInfo.keys.sorted() where isExtensionPanelOpen(folder) { openExtensionPanel(folder) }
    }

    private func openExtensionPanel(_ folder: String) {
        guard extensionPanelSlots[folder] == nil else { return }
        let plugin = ExtensionRegistry.shared.plugin(named: folder), panel = plugin?.manifest.panel, name = extensionName(folder)
        let title = panel?.title ?? extensionInfo[folder]?["panel"]?["title"]?.stringValue ?? name
        var slot = ExtensionPanelSlot(id: UUID(), title: title, name: name, state: .running)
        if let plugin, let panel {
            let job = ExtensionJob(folder: folder, part: .panel)
            if let error = launch(job, plugin, title: title, arguments: panel.arguments) {
                slot.state = .stopped
                slot.reason = error
            } else {
                slot.token = job.token
            }
        } else {
            slot.state = .absent
            slot.reason = L("extension.absent", name)
        }
        extensionPanelSlots[folder] = slot
        ExtensionPanelWindows.shared.openSlot(slot, folder: folder, viewModel: self)
    }

    private func setSlot(_ folder: String, _ state: ExtensionPanelSlot.State, _ reason: String) {
        extensionPanelSlots[folder]?.state = state
        extensionPanelSlots[folder]?.reason = reason
        if let id = extensionPanelSlots[folder]?.id { ExtensionPanelWindows.shared.refitSoon(id) }
    }
}

private extension JSONValue {
    var depth: Int {
        switch self {
        case .array(let a): return 1 + (a.map(\.depth).max() ?? 0)
        case .object(let o): return 1 + (o.values.map(\.depth).max() ?? 0)
        default: return 0
        }
    }
}
