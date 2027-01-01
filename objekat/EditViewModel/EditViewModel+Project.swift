import AppKit
import UniformTypeIdentifiers

extension EditViewModel {

    // MARK: - Recent projects

    private static let recentProjectsKey = "recentProjects"
    private static let recentProjectsMax = 10

    /// `--no-recent`: this launch does NOT TOUCH the persisted list. It still reads it (the
    /// sub-menu stays usable for opening a real project), but nothing it opens or
    /// saves goes into it, and no write goes out to `UserDefaults`. That is what lets
    /// a test open twenty throwaway projects without chasing the real projects out of the list.
    static var recordsRecentProjects: Bool { !LaunchArguments.process.noRecentProjects }

    static func loadRecentProjects() -> [URL] {
        let paths = UserDefaults.standard.stringArray(forKey: recentProjectsKey) ?? []
        return paths.map { URL(fileURLWithPath: $0) }
    }

    /// Inserts the URL at the head (de-duplicated by path), truncates to 10, persists.
    /// No effect under `--no-recent` (@see `recordsRecentProjects`).
    func recordRecentProject(_ url: URL) {
        // Every door that opens or saves a project passes through here, so this is the one place
        // that knows "the project one is looking at lives in this folder" — before the
        // `--no-recent` guard: it is the session's memory, not the persisted list.
        lastProjectFolder = url.standardizedFileURL.deletingLastPathComponent()
        guard Self.recordsRecentProjects else { return }
        let path = url.standardizedFileURL.path
        var list = recentProjects.filter { $0.standardizedFileURL.path != path }
        list.insert(url.standardizedFileURL, at: 0)
        if list.count > Self.recentProjectsMax {
            list = Array(list.prefix(Self.recentProjectsMax))
        }
        recentProjects = list
        persistRecentProjects()
    }

    func clearRecentProjects() {
        recentProjects = []
        persistRecentProjects()
    }

    /// Removes an entry (e.g. a file that cannot be found) without touching the rest.
    private func removeRecentProject(_ url: URL) {
        let path = url.standardizedFileURL.path
        recentProjects.removeAll { $0.standardizedFileURL.path == path }
        persistRecentProjects()
    }

    /// The entries that lie in a folder that moved go on naming their file (@see applyFolderMove).
    func moveRecentProjects(_ move: FolderMove) {
        lastProjectFolder = lastProjectFolder.map { move.rewriting($0) }
        guard recentProjects.contains(where: { move.moved($0.path) != nil }) else { return }
        var seen = Set<String>()
        recentProjects = recentProjects.map { move.rewriting($0) }.filter { seen.insert($0.path).inserted }
        persistRecentProjects()
    }

    private func persistRecentProjects() {
        // The last lock before `UserDefaults`: under `--no-recent` the list lives in memory for
        // the length of the session (removing a dead entry, "Clear") and the user's
        // setting comes back intact on the next launch.
        guard Self.recordsRecentProjects else { return }
        let paths = recentProjects.map { $0.path }
        UserDefaults.standard.set(paths, forKey: Self.recentProjectsKey)
    }

    /// Opens a recent project from the menu: confirms any loss,
    /// purges the entry and alerts if the file has gone.
    func openRecentProject(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            removeRecentProject(url)
            notify(L("project.notFound.title"),
                   L("project.notFound.info", url.lastPathComponent))
            return
        }
        guard !refuseWhileExportPins() else { return }
        guard confirmDiscardIfDirty() else { return }
        loadProject(from: url)
    }

    /// The breathing twin of `openRecentProject(_:)` — the menu's own entry point, so the overlay
    /// shows for a recent project exactly as it does for a freshly browsed one.
    func openRecentProjectAsync(_ url: URL) async {
        guard FileManager.default.fileExists(atPath: url.path) else {
            removeRecentProject(url)
            notify(L("project.notFound.title"),
                   L("project.notFound.info", url.lastPathComponent))
            return
        }
        guard !refuseWhileExportPins() else { return }
        guard confirmDiscardIfDirty() else { return }
        await loadProjectAsync(from: url)
    }

    // MARK: - Saving / loading a project

    /// The current project folder: the parent of the active version file.
    var projectFolder: URL? { projectURL?.deletingLastPathComponent() }

    /// The project's `waveforms/` folder (nil as long as the project has not been saved).
    var waveformsFolder: URL? { projectFolder.map { waveformsDir(in: $0) } }

    private static func waveformsDir(in folder: URL) -> URL {
        folder.appendingPathComponent("waveforms", isDirectory: true)
    }
    private static func samplesDir(in folder: URL) -> URL {
        folder.appendingPathComponent("samples", isDirectory: true)
    }
    private func waveformsDir(in folder: URL) -> URL { Self.waveformsDir(in: folder) }
    private func samplesDir(in folder: URL) -> URL { Self.samplesDir(in: folder) }

    /// The display name of a version file: strips the manifest's extension.
    private func displayName(for fileURL: URL) -> String {
        Self.projectDisplayName(for: fileURL)
    }

    /// The NAME of a project as it is shown and typed: with no ".objekat" (nor the legacy
    /// ".json") — the extension is an internal matter of the manifest, never something the user
    /// names. Strips THOSE suffixes and no other, in particular never a path extension of its own
    /// making: "Mix 1.2" is a name, not a file with a ".2" extension. One suffix at most, and in
    /// any case (the Finder matches an extension regardless of case, so "Mix.OBJEKAT" is a
    /// session too): a project somebody called "p.objekat" and saved as "p.objekat.json" keeps
    /// the name it was given.
    /// Shared by the window title, the panel and the "Recent projects" menu, so that one
    /// project has one name everywhere. @see SessionFile
    static func projectDisplayName(for url: URL) -> String {
        let name = url.lastPathComponent
        for ext in SessionFile.strippedExtensions {
            guard let suffix = name.range(of: ".\(ext)",
                                          options: [.anchored, .backwards, .caseInsensitive])
            else { continue }
            let base = String(name[..<suffix.lowerBound])
            return base.isEmpty ? name : base
        }
        return name
    }

    /// Saves into the active version if there is one, otherwise "Save as".
    /// It writes where it read, and does not rename a file under the user's feet.
    func save() {
        // A file of a newer format is never written over: ⌘S asks where to write (M-PRJ-09).
        if let url = projectURL, newerFormatVersion == nil {
            if !writeSession(to: url) { announceSaveFailure() }
        } else {
            saveAs()
        }
    }

    /// Save as: the user chooses the NAME + the location of the project.
    /// A project is a FOLDER, so what is typed here is a plain name — "My Project", never
    /// "My Project.objekat": no content type is imposed on the panel, and the ".objekat" of the
    /// manifest is laid by `saveAs(to:)`, which is the only one to know about it.
    /// If the destination is already an Objekat project folder → only the manifest is written there
    /// (several versions can live side by side, sharing samples/ and waveforms/).
    /// Otherwise → a project folder named after what was typed is created and written into.
    func saveAs() {
        let panel = Self.makeSaveAsPanel(projectURL: projectURL, projectName: projectName,
                                         startingAt: saveAsStartFolder(for: projectURL))
        panel.begin { [weak self] response in
            guard let self, response == .OK, let chosen = panel.url else { return }
            // The panel is sent away FIRST: as long as it is on screen the document window is not
            // "main" any more, and the title the save lays would land nowhere (@see
            // updateWindowTitle).
            panel.orderOut(nil)
            saveAs(to: chosen)
            updateWindowTitle()
        }
    }

    /// The heart of "Save as", without AppKit: this is where an existing project folder or a
    /// folder to create gets decided. Separated from the panel so that external driving takes
    /// EXACTLY the same path as the menu — a single naming rule, so no drift is
    /// possible between what the interface does and what a script does.
    @discardableResult
    func saveAs(to chosen: URL) -> Bool {
        let fileURL = Self.saveAsFileURL(for: chosen)
        // Tabs (INC1): writing over a file another tab already has open would silently orphan
        // whatever that tab still holds in memory the next time IT saves — refused here, before a
        // single byte is written, rather than diagnosed after the fact.
        if saveAsURLConflictCheck?(fileURL) == true {
            notify(L("tabs.saveAs.alreadyOpen.title"), L("tabs.saveAs.alreadyOpen.message"))
            return false
        }
        guard writeSession(to: fileURL, asNew: true) else {
            announceSaveFailure()
            return false
        }
        return true
    }

    /// The "Save as" panel, as the menu shows it — title, suggested name, folder creation. Static
    /// so the one other door that has to ask for a path, the save a CLOSING tab owes when it never
    /// had a file (`Workspace.settleUnsavedChanges`, which may be saving a tab that is not the
    /// active one, hence not `self`'s own name), shows the very same panel rather than a copy of it.
    static func makeSaveAsPanel(projectURL: URL?, projectName: String,
                                startingAt: URL? = nil) -> NSSavePanel {
        let panel = NSSavePanel()
        panel.title = L("project.saveAs.title")
        // Nil leaves AppKit's own default; the rule is `SaveAsStartFolder`'s.
        if let startingAt { panel.directoryURL = startingAt }
        panel.nameFieldStringValue = projectURL.map { projectDisplayName(for: $0) }
            ?? (projectName == L("project.untitled") ? L("project.defaultName") : projectName)
        panel.canCreateDirectories = true
        return panel
    }

    /// The folder the Save As panel opens on for a project whose file is `projectURL` (nil for an
    /// untitled one — which may be a PARKED tab's, hence the parameter and not `self.projectURL`).
    /// The head of "Recent projects" stands in for the session's memory on a fresh launch.
    func saveAsStartFolder(for projectURL: URL?) -> URL? {
        SaveAsStartFolder.resolve(projectURL: projectURL,
                                  lastProjectFolder: lastProjectFolder
                                    ?? recentProjects.first?.deletingLastPathComponent())
    }

    /// Where "Save as" writes for what the panel handed back — the naming rule, alone, so the
    /// active tab (`saveAs(to:)`) and a parked one (`Workspace`) cannot name a project two ways.
    static func saveAsFileURL(for chosen: URL) -> URL {
        let parent = chosen.deletingLastPathComponent()
        // What was chosen is a NAME, the panel imposing nothing: a project called "test" gives
        // `test/test.objekat`, the manifest bearing the project's name and nothing else. A NEW
        // name always takes the current extension — Save As on a legacy `test.json` writes
        // `test.objekat` beside it and leaves the old file alone (@see SessionFile).
        let base = projectDisplayName(for: chosen)
        let fileName = SessionFile.fileName(for: base)
        if isObjekatProjectFolder(parent) {
            return parent.appendingPathComponent(fileName)
        }
        return parent.appendingPathComponent(base, isDirectory: true)
            .appendingPathComponent(fileName)
    }

    /// A folder is an Objekat project if it holds `waveforms/`, which `writeSession` lays for
    /// every project — so the test catches them all, legacy `.json` projects included. A bare
    /// `*.json` is deliberately NOT a sign: any folder holding some `package.json` would then pass
    /// for a project, and "Save as" would write into it instead of making the folder.
    private static func isObjekatProjectFolder(_ folder: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: waveformsDir(in: folder).path,
                                              isDirectory: &isDir) && isDir.boolValue
    }

    /// Serialises the current session, as it would be written into a version file
    /// laid in the current project folder. This is what `project.get_state` returns: ONE SINGLE
    /// definition of the format, so the API and the file cannot diverge. With no saved
    /// project there is no reference folder and the paths stay absolute.
    func encodedSession() throws -> Data {
        guard let folder = projectFolder else {
            return try encodedSession(projectFolder: URL(fileURLWithPath: "/"), foldingSessions: false)
        }
        return try encodedSession(projectFolder: folder, foldingSessions: false)
    }

    /// THE session document, for every writer (a save, `project.get_state`, "Save a copy"): only
    /// the items and the definitions differ from one writer to the other (paths rewritten, registry
    /// filtered), and they are the only parameters. Everything else — tempo, grid, snap, viewport,
    /// annotations — is read HERE, once: "Save a copy" used to build its own document and silently
    /// dropped the snap and the viewport (the initialiser's defaults are nil), and a field added
    /// later would have been dropped the same way.
    func projectDocument(items: [SoundObject],
                         consolidateDefinitions defs: [ConsolidateDefinition]) -> ProjectDocument {
        // The bus chains (Main included) carry their plugins' state in the ENGINE, as the objects'
        // do: a plugin freshly added to a bus has `stateXML == nil` in the model, and one tweaked
        // in its own editor never passes through it. Captured HERE, once, for every writer (save,
        // `project.get_state`, "Save a copy", parking a tab) — a writer that passed `stems` raw
        // silently dropped every bus plugin's settings from the file.
        let capturedStems = stemsWithCapturedPluginStates()
        return ProjectDocument(items: items,
                        stems: capturedStems,
                        tempo: tempo,
                        timeSigNumerator: timeSigNumerator,
                        timeSigDenominator: timeSigDenominator,
                        tempoMap: tempoMap.isSimple ? nil : tempoMap,
                        gridMode: gridMode,
                        snapEnabled: snapEnabled,
                        timeLocked: timeLocked ? true : nil,
                        pitchGrid: pitchGridSettings,
                        consolidateDefinitions: defs.isEmpty ? nil : defs,
                        viewport: currentViewport,
                        leftPanel: currentLeftPanel,
                        imageSynoptics: imageSynopticsForDocument(items: items),
                        markerLanes: markerLanes.isEmpty ? nil : markerLanes,
                        comments: comments.isEmpty ? nil : comments,
                        fxLinks: fxLinksDoc(for: items, stems: capturedStems),
                        canvasSettings: canvasSettings.isEmpty ? nil : canvasSettings,
                        recordInputs: recordInputs.isEmpty ? nil : recordInputs,
                        inputChains: inputChainsForDocument(),
                        midiSequences: midiSequencesForDocument(items: items),
                        controlMappings: controlMappings.isEmpty ? nil : controlMappings,
                        exportPrefs: exportPrefsForDocument(),
                        osc: oscSettings == OSCSettings() ? nil : oscSettings,
                        customScripts: customScriptBindings.isEmpty ? nil : customScriptBindings,
                        extensions: extensionsForDocument(),
                        editorLocks: editorLocksForDocument(),
                        audioLocks: audioLocks.isEmpty ? nil : audioLocks)
    }

    /// What the document keeps of the export window's settings: the stored prefs, with the boxes the
    /// panel has UNTICKED right now (`exportRegionsDeselected`, the live truth) merged in — restricted
    /// to regions that still exist, and sorted so the file does not change between two saves. nil when
    /// nothing is worth writing (the key is then absent). The folder stays ABSOLUTE here, as everywhere
    /// in memory, the parked document of an inactive tab included; the writers make it relative
    /// (@see `ExportProjectPrefs.portable`).
    func exportPrefsForDocument() -> ExportProjectPrefs? {
        var prefs = exportProjectPrefs ?? ExportProjectPrefs()
        let existing = Set(exportRegions.map(\.id))
        let unticked = exportRegionsDeselected.intersection(existing).sorted { $0.uuidString < $1.uuidString }
        prefs.deselectedRegions = unticked.isEmpty ? nil : unticked
        return prefs.isEmpty ? nil : prefs
    }

    /// The objects left on Image that `items` still holds, whatever their depth.
    func imageSynopticsForDocument(items: [SoundObject]) -> [String]? {
        guard !imageSynopticIDs.isEmpty else { return nil }
        var existing = Set<UUID>()
        func walk(_ list: [SoundObject]) {
            for o in list {
                existing.insert(o.id)
                if case .group(let children, _) = o.kind { walk(children) }
            }
        }
        walk(items)
        return SynopticSide.persisted(imageSynopticIDs, existing: existing)?.map(\.uuidString)
    }

    /// The sequences a document keeps: the ones a clip of `items` still names (a take that was edited, or a
    /// sequence nobody looks through any more, leaves nothing behind in the file). Sorted by id — a file does not
    /// change from one save to the next.
    func midiSequencesForDocument(items: [SoundObject]) -> [MidiSequence]? {
        guard !midiSequences.isEmpty else { return nil }
        var wanted = Set<UUID>()
        func walk(_ list: [SoundObject]) {
            for o in list {
                if let ref = o.liveMidiSequence { wanted.insert(ref.id) }
                if case .group(let children, _) = o.kind { walk(children) }
            }
        }
        walk(items)
        let kept = wanted.compactMap { midiSequences[$0] }.sorted { $0.id.uuidString < $1.id.uuidString }
        return kept.isEmpty ? nil : kept
    }

    /// The registry as written for `items`: the bins their blocks still refer to. The bus chains
    /// (`stems`) count as referrers too, so a bin used on a bus only is not thrown away.
    private func fxLinksDoc(for items: [SoundObject], stems: [Stem]) -> [FXLink]? {
        if photographingForRust { return fxLinks.isEmpty ? nil : fxLinks }
        let links = fxLinksForPersistence(items: items, stems: stems)
        adoptPersistedDefinitionStates(links)
        return links.isEmpty ? nil : links
    }

    /// What a save wrote as a definition's state goes back into the REGISTRY too. The written state
    /// comes from the member that carried the bin's last real edit (`linkGroupAuthority`), a fact
    /// the engine only holds at runtime: left in the document alone, the registry kept the state of
    /// the bin's birth, and the next save made after that fact was gone (every member rebuilt at
    /// once, the edited member deleted) wrote the OLD state back — a bin whose 13 members all sound
    /// the new EQ, with a definition holding the old one, flagged as divergent at the next opening
    /// (1 December 2026). Written only where it differs: the registry is observed.
    private func adoptPersistedDefinitionStates(_ links: [FXLink]) {
        for link in links {
            guard let i = fxLinkIndex(link.id) else { continue }
            // At any depth (the branches of a parallel block of the bin, format 50).
            let current = Dictionary(fxLinks[i].definitionLeaves.map { ($0.id, $0.stateXML) },
                                     uniquingKeysWith: { a, _ in a })
            var byDef: [UUID: String] = [:]
            for d in link.definitionLeaves {
                guard let s = d.stateXML, !s.isEmpty, let cur = current[d.id], cur != s else { continue }
                byDef[d.id] = s
            }
            if !byDef.isEmpty { fxLinks[i].plugins = Self.settingDefinitionStates(byDef, in: fxLinks[i].plugins) }
        }
    }

    /// Serialises the current session (with refreshed plugin states) into JSON. The paths of the
    /// files that live in the project folder are written RELATIVE to `folder` (the folder
    /// this version file lands in): moving the folder breaks no link.
    /// See `ProjectPaths`.
    ///
    /// `foldingSessions`: a FILE never holds an open consolidated object as the group it is on screen —
    /// each stage goes back to the closed instance it opens from, each mirror to its snapshot
    /// (@see itemsFoldingOpenSessions). `project.get_state` (the no-argument form) shows what is on
    /// screen instead.
    ///
    /// `move`: the folder moved and the model could not follow yet — only what is WRITTEN is rewritten.
    func encodedSession(projectFolder folder: URL, foldingSessions: Bool = true,
                        move: FolderMove? = nil) throws -> Data {
        let captured = itemsWithCapturedPluginStates()
        let folded = foldingSessions ? itemsFoldingOpenSessions(captured) : captured
        var doc = projectDocument(items: folded, consolidateDefinitions: Array(consolidateDefinitions.values))
        if let move { doc = move.rewriting(doc) }
        doc.items = portableItems(doc.items, projectFolder: folder)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(doc.withPortableExportPrefs(projectFolder: folder))
    }

    /// Writes a version file: guarantees the project folder's tree
    /// (samples/, waveforms/) then writes the JSON. `fileURL` becomes the active version.
    /// Internal (and not private): this is the AppKit-free heart `project.save` /
    /// `project.save_as` plug into, with `saveAs()` keeping the choice of path through a panel.
    ///
    /// `asNew`: a "Save as" — the folder is created if need be. A plain save never creates it: the
    /// project follows its folder if it moved, and the save is refused if it is gone
    /// (@see EditViewModel+ProjectFolder).
    ///
    /// false = nothing was written, and `saveFailure` says why: the caller owes the user that answer
    /// (`announceSaveFailure`), or the script (its error message).
    func writeSession(to requested: URL, asNew: Bool = false) -> Bool {
        settlePluginHands()      // or its step would come after, and call the file out of date
        saveFailure = nil
        ShaderWriting.flushAll()   // a code being typed is saved as it stands
        let isCurrent = requested == projectURL
        if let v = newerFormatVersion, let origin = projectURL, isCurrent || FolderIdentity.same(origin, requested) {
            Diag.log(.proj, "enregistrement refusé : fichier d'un format plus récent (\(v))")
            saveFailure = .newerFormat(v)
            return false
        }
        let state = followProjectFolder()
        if !asNew {
            if state == .missing {
                Diag.log(.proj, "enregistrement refusé : dossier du projet introuvable")
                saveFailure = .folderMissing
                return false
            }
            if case .busy(let move) = state { return writeMovedSession(move) }
        } else if case .busy = state {
            // The paths in memory still name the old place: a copy elsewhere would keep them.
            notify(L("tabs.saveTab.failed.title"), L("project.folder.busy.info"))
            saveFailure = .alreadySaid(api: "the project folder was moved while a render, an export or a recording is running")
            return false
        }
        let fileURL = isCurrent && !asNew ? (projectURL ?? requested) : requested
        // A Save As into ANOTHER folder waits for the consolidation render (@see EditViewModel+ConsolidateDuringRender).
        if refusesSaveAsDuringRender(to: fileURL) {
            saveFailure = .alreadySaid(api: "a consolidation render is still writing into the current project folder")
            return false
        }
        Diag.log(.proj, "enregistrement → \(fileURL.path) (objets=\(items.count))")
        do {
            let folder = fileURL.deletingLastPathComponent()
            if asNew { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            try Self.createProjectTree(in: folder)
            try encodedSession(projectFolder: folder).write(to: fileURL, options: .atomic)
            projectURL = fileURL
            newerFormatVersion = nil   // a file of this build's own from here on
            projectName = displayName(for: fileURL)
            isDirty = false
            recordRecentProject(fileURL)
            refreshDiskUsage()
            Diag.log(.proj, "enregistré \(projectName)")
            Diag.setProject(name: projectName, path: fileURL.path)
            return true
        } catch {
            Diag.log(.proj, "enregistrement ÉCHOUÉ : \(error.localizedDescription)")
            saveFailure = .write(error.localizedDescription)
            return false
        }
    }

    /// The save of a project whose folder moved while a render, a recording or an export holds the
    /// document: the file is written at the folder's new place, the model follows later.
    private func writeMovedSession(_ move: FolderMove) -> Bool {
        guard let url = projectURL.map({ move.rewriting($0) }) else {
            saveFailure = .folderMissing
            return false
        }
        do {
            try encodedSession(projectFolder: move.new, move: move).write(to: url, options: .atomic)
            isDirty = false
            Diag.log(.proj, "enregistré dans le dossier déplacé → \(url.path)")
            return true
        } catch {
            Diag.log(.proj, "enregistrement ÉCHOUÉ : \(error.localizedDescription)")
            saveFailure = .write(error.localizedDescription)
            return false
        }
    }

    /// Guarantees the tree inside a project folder that EXISTS (`waveforms/`, `samples/`) — the half of
    /// `writeSession` that has nothing to do with the view-model's own state, shared with
    /// `writeDocument`.
    private static func createProjectTree(in folder: URL) throws {
        try createFolder(waveformsDir(in: folder), inProject: folder)
        try createFolder(samplesDir(in: folder), inProject: folder)
    }

    /// Writes an ALREADY-BUILT document to disk (the project tree, then the JSON) with NO effect
    /// on any view-model's state — the door used to save a PARKED tab (Workspace, tabs INC1) that
    /// is not the active project: `writeSession` stays the door for the active one (it also
    /// updates `projectURL`/`projectName`/`isDirty`, none of which make sense for a tab nobody is
    /// looking at). Same tree, same JSON shape (pretty, sorted keys) — one definition either way.
    static func writeDocument(_ doc: ProjectDocument, to fileURL: URL, projectFolder folder: URL) throws {
        try createProjectTree(in: folder)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(doc.withPortableExportPrefs(projectFolder: folder))
        try data.write(to: fileURL, options: .atomic)
    }

    /// Empties the current project and starts again from a new one.
    func newProject() {
        guard !refuseWhileExportPins() else { return }
        guard confirmDiscardIfDirty() else { return }
        newProjectDiscardingChanges()
    }

    /// The heart of "new project", WITHOUT a confirmation dialogue — the same split as
    /// `loadProject()` / `loadProject(from:)`. This is what the `project.new` command calls:
    /// a script cannot answer a modal, and the caller has `app.info` to know whether the
    /// project is modified before deciding.
    /// - Parameter preservingClipboard: true for a NEW TAB (`Workspace.newTab`): ⌘T leaves the
    ///   document behind exactly as a tab switch does, so it follows the switch's doctrine — what
    ///   was copied survives, and the paste into the blank tab goes through `CrossProjectImport`
    ///   (the hoisted record always has another origin tab there, so the raw ids are never read).
    ///   `project.new` / the New menu replace the document of the SAME tab and keep clearing it.
    func newProjectDiscardingChanges(preservingClipboard: Bool = false) {
        // A direct render reads the live Edit, which this is about to empty. The API's `project.new`
        // answers `invalid_state` BEFORE getting here; this is the net for every other caller.
        guard !exportPinsActiveDocument else { return }
        Diag.log(.proj, "nouveau projet (objets avant=\(items.count))")
        defer { Diag.setProject(name: nil, path: nil) }
        // An empty document has no source files and goes through no load: whatever the previous
        // one knew about its files is gone, and a tab parked just before (`newTab`) must not leave
        // the detection waiting for a load that will never come.
        // @see EditViewModel+ChangedFiles
        fileChanges.epoch &+= 1
        fileChanges.documentParked = false
        fileChanges.rescanWanted = false
        fileChanges.carried = nil
        fileChanges.known = [:]
        resetVolumeEject()          // @see EditViewModel+VolumeEject
        engine?.stop()
        for stem in stems where stem.id != mainStemID {
            let memberIDs = allClips.filter { $0.stemID == stem.id }.map { $0.id.uuidString }
            engine?.disbandStemBus(stem.id.uuidString, memberIDs: memberIDs)
        }
        for item in items { removeFromEngine(item) }
        items = []
        stems = [Stem(id: UUID(), name: "Main", colorIndex: 0, format: .stereo)]
        engine?.setMasterStemKey(mainStemID.uuidString)   // purges the old master rack + a new key
        selectedIDs = []
        inspectedID = nil
        clearInputsAndStemTransientState()   // the Inputs selection and the stem popover belong to the document replaced
        undoStack = []
        redoStack = []
        consolidateDefinitions = [:]
        fxLinks = []
        clearPendingFXSources()
        markerLanes = []
        comments = []
        canvasSettings = [:]        // another project starts the editors at their defaults
        exportProjectPrefs = nil    // ... and the export window at the app's own preferences (format 41)
        setRecordInputs(RecordInputsConfig())   // ... and the card's inputs unpaired, unnamed
        setInputChains(InputChains())           // ... and their FX and instruments forgotten
        setControlMappings([])                  // ... and no controller drives anything (format 40)
        oscSettings = OSCSettings()             // ... and no OSC listened to (format 46)
        customScriptBindings = [:]              // ... and no custom script on (format 47)
        takeExtensions(from: nil)               // ... and no extension keeps anything
        setEditorLocks(nil)                     // ... and no window locked (format 52)
        showAudioLocks(AudioLocks())            // ... and the machine's own audio settings (format 57)
        consolidateEditStack.removeAll()
        resetTransientSessionState(preservingClipboard: preservingClipboard)
        // The selections of the objects just emptied (plugin cards, send, crossfade…) name nothing
        // in the blank document: left standing, they took ⌘C / ⌘V into a `plugins` branch aimed at
        // a host that no longer exists (a new tab, or `project.new` in the same one).
        clearObjectBoundTransientState()
        timeSelection = nil
        loopModeEnabled = false
        loopRegion = nil
        cursorPosition = 0
        caretLane = nil
        timeSelectionOrigin = nil    // the point ⇧ extends from: another project's, hence nobody's
        isRestoringTransport = true
        tempoMap = TempoMap(bpm: 120)
        isRestoringTransport = false
        gridMode = .time
        snapEnabled = true          // a fresh project is on the grid — @see ProjectDocument.snapEnabled
        timeLocked = false          // and free in time — @see ProjectDocument.timeLocked
        pitchGridChoice = nil
        pitchSnapEnabled = true
        justRatio = nil
        projectURL = nil
        newerFormatVersion = nil
        projectName = L("project.untitled")
        isDirty = false
        projectLoadToken &+= 1   // the canvas rearmed on emptiness (@see projectLoadToken)
        refreshDiskUsage()       // no folder any more: clears the gauge
        pendingViewRestore = nil
        showsTempoBand = false
        pendingNewProjectFrame = true
        // The left panel: the width the hand last gave it, on the default tab (@see LeftPanelLayout).
        imageSynopticIDs = []
        applyLeftPanel(LeftPanelLayout.resolved(saved: nil, appWidth: ObjekatPreferences.shared.leftPanelWidth))
        // Empties the missing-file verdict with the rest: the paths of the project just closed
        // belong to nothing any more, and a stale entry would have `project.missing_files` report
        // broken files in an empty project. Costs nothing here — there are no clips left to ask
        // about. See EditViewModel+MissingFiles.
        rescanMissingFiles()
    }

    /// Opens a version file: you navigate into the project folder and
    /// pick the "<project> V<n>.objekat" wanted — or a legacy "….json", which still opens.
    func loadProject() {
        guard !refuseWhileExportPins() else { return }
        guard confirmDiscardIfDirty() else { return }
        let panel = NSOpenPanel()
        panel.title = L("project.open.title")
        panel.allowedContentTypes = SessionFile.openableContentTypes
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            loadProject(from: url)
        }
    }

    /// The breathing twin of `loadProject()` — the menu's "Open…" entry point, so opening from the
    /// panel shows the same overlay as opening a recent project or through `project.open`.
    func loadProjectAsyncFromPanel() async {
        guard !refuseWhileExportPins() else { return }
        guard confirmDiscardIfDirty() else { return }
        let panel = NSOpenPanel()
        panel.title = L("project.open.title")
        panel.allowedContentTypes = SessionFile.openableContentTypes
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let url: URL? = await withCheckedContinuation { continuation in
            panel.begin { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
        }
        guard let url else { return }
        await loadProjectAsync(from: url)
    }

    /// The fully SYNCHRONOUS path: no run loop is breathed on, so this is the only one safe to call
    /// before `app.run()` (HeadlessRunner's `--project`, which has none yet to breathe on) — and
    /// the one every other caller reaches for when it does not need the progress overlay either
    /// (a script's `project.open {"async": false}`, which is also the DEFAULT — the contract stays
    /// unchanged). See `loadProjectAsync(from:)` for the breathing twin the menu and an
    /// `async: true` open use instead.
    /// Reads and decodes a version file, resolving its internal paths (samples/consolidate, the
    /// legacy samples/objects, samples/sources) ABSOLUTE in the project's own folder — the half of
    /// `loadProject(from:)` / `loadProjectAsync(from:)` with no view-model state and no engine
    /// apply, so a caller can decode a candidate file BEFORE deciding anything about it (the
    /// Workspace, tabs INC1, decodes before parking the current tab — a decode failure this way
    /// never touches the tab already open). See `ProjectPaths.resolved`.
    func decodeProjectDocument(at url: URL) throws -> ProjectDocument {
        let data = try Data(contentsOf: url)
        // The format first: a file too old, or too new, may not decode at all (@see SessionFormatGate).
        let verdict = SessionFormatGate.version(of: data)
            .map { SessionFormatGate.verdict(version: $0, current: SessionSchema.formatVersion) } ?? .current
        if case .tooOld(let v) = verdict { throw SessionFormatError.tooOld(v) }
        var doc: ProjectDocument
        do {
            doc = try JSONDecoder().decode(ProjectDocument.self, from: data)
        } catch {
            if case .newer(let v) = verdict { throw SessionFormatError.newerUnreadable(v) }
            throw error
        }
        doc.items = resolvedItems(doc.items, projectFolder: url.deletingLastPathComponent())
        // The export window's folder is written relative to the project folder when it lies inside it: absolute in memory.
        doc.exportPrefs = doc.exportPrefs?.resolved(projectFolder: url.deletingLastPathComponent())
        return doc
    }

    ///
    /// Never asks about duplicated plugin ids and never repairs them (@see `PluginIDRepairChoice.keep`):
    /// this door has no run loop to show an alert on (`HeadlessRunner --project`), and no hand.
    @discardableResult
    func loadProject(from url: URL) -> Bool {
        guard !exportPinsActiveDocument else { return false }
        let started = CFAbsoluteTimeGetCurrent()
        Diag.log(.proj, "ouverture début \(url.path)")
        do {
            let doc = try decodeProjectDocument(at: url)
            applyProjectDocument(doc, displayName: Self.projectDisplayName(for: url))
            warnNewerFormat(doc, name: displayName(for: url))
            lastProjectLoad?.path = url.path
            projectURL = url
            projectName = displayName(for: url)
            settleDirtyAfterLoad()   // clean, unless the load re-keyed plugin ids
            recordRecentProject(url)
            Diag.log(.proj, String(format: "ouverture fin %@ objets=%d durée=%.0f ms", projectName,
                                   items.count, (CFAbsoluteTimeGetCurrent() - started) * 1000))
            Diag.setProject(name: projectName, path: url.path)
            return true
        } catch {
            Diag.log(.proj, "ouverture ÉCHOUÉE : \(error)")
            return false
        }
    }

    /// The breathing twin of `loadProject(from:)`: same reading and the same result, but the
    /// document is applied through `applyProjectDocumentAsync`, which yields the run loop between
    /// phases (and, in the plugin phase, between every compile) so `ProjectLoadOverlay` can be
    /// drawn and `project.load_status` answered while it runs. Only safe where the run loop is
    /// confirmed alive — the menu (a window is open) and `project.open {"async": true}` /
    /// the plain awaited path once the command server is serving (both imply `app.run()` has
    /// already been entered). NEVER call this from `HeadlessRunner`'s pre-`app.run()` opening.
    ///
    /// `pluginIDRepair` says what to do about plugin ids duplicated across hosts, settled right after
    /// the file is decoded and BEFORE anything is torn down (@see `resolvePluginIDRepair`).
    @discardableResult
    func loadProjectAsync(from url: URL, pluginIDRepair: PluginIDRepairChoice = .ask) async -> Bool {
        guard !exportPinsActiveDocument else { return false }
        let started = CFAbsoluteTimeGetCurrent()
        Diag.log(.proj, "ouverture début (async) \(url.path)")
        do {
            let doc = try decodeProjectDocument(at: url)
            warnNewerFormat(doc, name: displayName(for: url))
            let repair = resolvePluginIDRepair(pluginIDRepair, doc: doc, url: url)
            let ok = await applyProjectDocumentAsync(doc, displayName: Self.projectDisplayName(for: url),
                                                     repairPluginIDs: repair)
            lastProjectLoad?.path = url.path
            guard ok else {
                Diag.log(.proj, "ouverture async interrompue ou ÉCHOUÉE \(url.lastPathComponent)")
                return false
            }
            projectURL = url
            projectName = displayName(for: url)
            settleDirtyAfterLoad()   // clean, unless the load re-keyed plugin ids
            recordRecentProject(url)
            Diag.log(.proj, String(format: "ouverture fin %@ objets=%d durée=%.0f ms", projectName,
                                   items.count, (CFAbsoluteTimeGetCurrent() - started) * 1000))
            Diag.setProject(name: projectName, path: url.path)
            if pluginIDRepair == .ask { offerFXLinkDivergenceRepair() }
            return true
        } catch {
            // Clears `loadState` even though `applyProjectDocumentAsync` was never reached: the
            // `async: true` API path sets a PLACEHOLDER `loadState` synchronously before this
            // function is even scheduled (@see project.open), and a decode failure here must not
            // leave `isLoadingProject` stuck true forever.
            Diag.log(.proj, "ouverture ÉCHOUÉE (lecture) : \(error)")
            loadState = nil
            lastProjectLoad = ProjectLoadOutcome(path: url.path, success: false,
                                                 errorMessage: String(describing: error), durationMs: 0)
            if pluginIDRepair == .ask { announceUnreadable(error, url: url) }   // a hand's opening
            return false
        }
    }

    /// TRANSIENT session state to purge when changing project (a new project or a
    /// load): the clipboard (pasting across projects would insert objects with dangling stemID /
    /// auxID / consolidateID), the note selection, the bakes under way (their
    /// completions find the object gone and give up cleanly) and the UI states of the
    /// piano rolls (keys = UUIDs of the old project).
    /// `preservingClipboard`: tabs INC2 — a tab SWITCH reloads this same VM's state underneath the
    /// hand exactly like a load does, but it is not a change of project as far as the LOCAL
    /// clipboard goes: `Workspace.restoreParkedProject` passes `true` here so that switching away
    /// and back still finds what was copied. `CrossProjectImport` is what makes this safe now —
    /// a paste into a DIFFERENT tab never trusts these ids as they stand, it remaps them
    /// (@see EditViewModel+CrossProjectPaste.swift). Every other caller (a genuine New/Open)
    /// leaves this false, and the danger the original comment names is exactly why: pasting the
    /// OLD document's ids into a truly different one, with no remap, is the corruption this reset
    /// exists to prevent.
    func resetTransientSessionState(preservingClipboard: Bool = false) {
        // A controller's hold over an automation belongs to the document it was taken in (docs/plan_midi_mapping.md 2.9).
        releaseControlAutomationOverrides()
        selectedAnnotation = nil
        pluginPresetStatus = [:]          // a preset's name is this document's history
        presetTouchQuietUntil = [:]
        resetExtensionSessionState()
        clearAutomationPointSelection()
        if !preservingClipboard {
            clipboard = nil
            midiNotesClipboard = nil
        }
        selectedMidiNoteIDs = []
        focusedMidiClipID = nil
        midiEditor = nil
        // What was under way belongs to the document replaced. (A parked tab has already taken its own along.)
        let left = work
        for id in Array(left.engineCopies.keys) { dropEngineCopy(id, of: left) }
        left.abandon()
        work = DocumentWork()
        updateRenderProgressPolling()
        // The audio bridge's cache goes with the engine's: a new document or a tab switch must never
        // start from the previous one's topology, plan or "the engine holds taps" belief.
        bridgeLastTopology = nil
        bridgeHasRoutes = false
        bridgePlan = BridgeScope.Plan()
        bridgeRouteStatus = [:]
        sendRouteStatus = [:]
        bridgeLaidSends = []
        sendScopeIndexCache = nil
        // Solo (session state, not persisted): starts again from nothing on a new project / an opening,
        // otherwise orphan IDs would remain. No engine apply here (the graph is rebuilt).
        soloedIDs = []
        soloedStemIDs = []
        tempSoloRoots = nil
        tempSoloStemIDs = []
        heldSoloActive = false
        soloKeyHeld = false
        soloAudibleObjectIDs = []
        audibility = AudibilitySnapshot()   // otherwise solo roots from the previous project
                                            // would survive in the silence rule
        resetConsolidateEditSession()   // stops the listening on the params + the re-mirroring pending
        pianoRollBasePitchByClip = [:]
        pianoRollCropByClip = [:]
        pianoRollCropOffsetByClip = [:]
        midiEditorTopByClip = [:]
        midiEditorCropTopByClip = [:]
        midiExpressionShownByClip = [:]
        groupsFoldedFromAutomation = []
        exportRegionsDeselected = []   // the export panel's ticks belong to the session, not to the next project
        armedGroupIDs = []             // an armed zone belongs to the document it was armed in
        monitoredGroupIDs = []         // and so does a monitored one
        recordDropGhosts = []
    }

    /// Returns true if it is safe to carry on straight away (a clean project, or
    /// the user accepts losing the changes). On "Save", it only carries on
    /// if the file is known (a synchronous write); otherwise it opens the panel and
    /// gives up the current operation (return false) to avoid any data loss.
    /// The quit entry point (Cmd+Q / closing the app): the same guard as New/Open.
    /// true = safe to quit (a clean project, saved, or the loss accepted).
    func confirmSaveBeforeQuit() -> Bool { confirmDiscardIfDirty(titleKey: "dialog.dirty.title.quit") }

    /// Internal (not private) since tabs INC1: the Workspace's `replaceActive(with:)` (Cmd+O) goes
    /// through the SAME guard as New/Open, one definition either way.
    func confirmDiscardIfDirty(titleKey: String = "dialog.dirty.title.continue",
                               infoKey: String = "dialog.dirty.info") -> Bool {
        guard isDirty else { return true }
        switch askDirtyDecision(titleKey: titleKey, infoKey: infoKey) {
        case .save:
            // A known file → a synchronous write, and we carry on. Otherwise the panel has to be
            // gone through, and it is asynchronous: we give up the current operation (false) rather
            // than risk seeing it run before the user has chosen where to write.
            // And a write that FAILS is not a save: carrying on behind it would throw away exactly
            // the changes the user just asked to keep.
            if let url = projectURL {
                guard writeSession(to: url) else {
                    announceSaveFailure()
                    return false
                }
                return true
            }
            saveAs()
            return false
        case .discard:
            return true
        case .cancel:
            return false
        }
    }

    /// Returns a copy of an object (recursive over the children) where every plugin has
    /// its `stateXML` refreshed from the engine (params + binary state), WITHOUT
    /// changing the UUIDs. Used to freeze the state before a copy/cut (the clipboard)
    /// or when saving. Does not mutate the model.
    func withCapturedPluginStates(_ obj: SoundObject) -> SoundObject {
        // Linked instances agree with each other BEFORE their states are frozen (@see
        // `currentSnapshot`). Once here, and not in the recursion below.
        engine?.flushLinkedStateSync()
        return capturedPluginStates(obj)
    }

    private func capturedPluginStates(_ obj: SoundObject) -> SoundObject {
        var o = obj
        if !obj.plugins.isEmpty {
            o.plugins = capturingPluginStates(obj.plugins)
        }
        if !obj.instruments.isEmpty {
            o.instruments = capturingPluginStates(obj.instruments)
        }
        // The plugins its sends carry (INC 3): the third root, or a save would write stale states.
        for i in o.sends.indices where !o.sends[i].plugins.isEmpty {
            o.sends[i].plugins = capturingPluginStates(o.sends[i].plugins)
        }
        // The ARA source's archive is read live (a retouch lives only in the engine's plugin).
        if let ara = obj.araSource {
            o.araSource = capturingARA(obj.id, ara)
        }
        if case .group(let children, let isExpanded) = obj.kind {
            o.kind = .group(children: children.map { capturedPluginStates($0) },
                            isExpanded: isExpanded)
        }
        return o
    }

    /// Refreshes `stateXML` from the engine for every plugin leaf, descending
    /// recursively into the voices of a parallel block (`rack`). A rack block has no
    /// state of its own — only its leaves have.
    func capturingPluginStates(_ plugins: [ObjectPlugin]) -> [ObjectPlugin] {
        // The Rust engine's photograph: its plugins hold their own states, the document lays none.
        if photographingForRust { return plugins }
        return plugins.map { plug in
            var p = plug
            if plug.isContainer {
                p = plug.mappingChildSeries { capturingPluginStates($0) }
            } else if !absentPluginIDs.contains(plug.id) {   // absent: what the file said stays (M-PLG-12)
                pluginStateCaptureCount += 1
                // The undo snapshot reads through the engine's cache (@see currentSnapshot);
                // every other capture (save, copy, consolidation) reads the plugin itself.
                let key = plug.id.uuidString
                let read = capturingForUndo ? engine?.getPluginStateXMLForUndo(key)
                                            : engine?.getPluginStateXML(key)
                if let xml = read, !xml.isEmpty {
                    p.stateXML = xml
                }
            }
            return p
        }
    }

    /// Returns a copy of `items` where every plugin has its `stateXML` refreshed
    /// from the engine, for a complete persistence. Does not mutate `items`.
    func itemsWithCapturedPluginStates() -> [SoundObject] {
        engine?.flushLinkedStateSync()   // once for the whole sweep (@see `withCapturedPluginStates`)
        return items.map { capturedPluginStates($0) }
    }

    /// The same for the bus FX chains carried by `stems` (INC 2). Does not mutate `stems`.
    func stemsWithCapturedPluginStates() -> [Stem] {
        engine?.flushLinkedStateSync()
        return stems.map { stem in
            var s = stem
            if !stem.plugins.isEmpty { s.plugins = capturingPluginStates(stem.plugins) }
            return s
        }
    }

    /// The synchronous façade this always was — UNCHANGED in contract for every existing caller.
    /// The body now lives in `EditViewModel+ProjectLoad.swift` (`runProjectLoad`), split into
    /// phases with a fixed progress weighting, the FX/instrument compiles DEFERRED to their own
    /// phase, and the engine's graph reallocation inhibited for the whole of it. `displayName` is
    /// what `ProjectLoadOverlay` and `project.load_status` show WHILE it runs — `loadProject(from:)`
    /// knows it before the document is even decoded, `applyProjectDocument`/`project.get_state`'s
    /// other, name-less callers fall back on the current `projectName`.
    ///
    /// `repairPluginIDs`: re-key the plugin ids more than one entry carries (@see `PluginIDUniqueness`).
    /// False by default — a load always DETECTS them (`lastProjectLoad.duplicatePluginIDs`) and never
    /// repairs on its own: the decision is the user's, taken by the caller before this is reached.
    func applyProjectDocument(_ doc: ProjectDocument, displayName: String? = nil,
                              repairPluginIDs: Bool = false) {
        runProjectLoad(doc, displayName: displayName, repairPluginIDs: repairPluginIDs)
    }

    /// The breathing twin: same phases, same result on the model, but yields the run loop between
    /// them (and between every plugin compile) so the overlay can be drawn and `project.load_status`
    /// answered while it runs. See `EditViewModel+ProjectLoad.swift`.
    @discardableResult
    func applyProjectDocumentAsync(_ doc: ProjectDocument, displayName: String? = nil,
                                   cancellable: Bool = true,
                                   preservingClipboard: Bool = false,
                                   repairPluginIDs: Bool = false) async -> Bool {
        await runProjectLoadAsync(doc, displayName: displayName, cancellable: cancellable,
                                  preservingClipboard: preservingClipboard,
                                  repairPluginIDs: repairPluginIDs)
    }

    /// Shows a confirmation listing the plugins the engine could not load during
    /// the opening (the user has not installed them). They stay in the project, off (M-PLG-12).
    func reportMissingPlugins(_ names: Set<String>) {
        let sorted = names.sorted()
        // Deferred: lets the project's window refresh before the modal (loading is often
        // triggered from the completion of an NSOpenPanel).
        DispatchQueue.main.async {
            self.notify(L("plugins.missing.title"),
                        L("plugins.missing.onOpen.info", self.projectName,
                          sorted.map { "• \($0)" }.joined(separator: "\n")))
        }
    }
}
