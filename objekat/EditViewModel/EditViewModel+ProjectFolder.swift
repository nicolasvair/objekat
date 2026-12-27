import Foundation

// MARK: - The project follows its folder
//
// The model names its files by ABSOLUTE path, so a project folder moved or renamed in the Finder while
// the project was open left it pointing at the old place: the next Save made that folder again there,
// and the project was split in two. Each open document (the one in front and the parked tabs) holds an
// anchor on its folder (@see ProjectFolderAnchor), read at the doors where it matters: a save, a return
// to the foreground, a tab coming back.
//
// A folder that MOVED is followed: every path that named something inside it is rewritten — model,
// histories, clipboards, recent projects, engine — with no undo point and without marking the project
// modified (the document did not change, its place did). A folder that is GONE (deleted, in the Trash, disk
// unplugged) is never made again behind the user's back: the save is refused and says so, and Save As
// remains.

enum ProjectFolderState: Equatable {
    /// The folder is where `projectURL` says (or the project has none yet).
    case ready
    case missing
    /// It moved, but the document cannot be touched now (a render, a recording, a load is reading it).
    case busy(FolderMove)
}

/// Why a save wrote nothing (@see `EditViewModel.writeSession`, `announceSaveFailure`).
enum SaveFailure: Equatable {
    /// The project's folder cannot be found.
    case folderMissing
    /// A refusal that has already shown its own message; `api` is what a script is told.
    case alreadySaid(api: String)
    /// The system refused the write (disk full, protected folder…): its own words.
    case write(String)
    /// The project's file is of a newer format than this build writes: its number.
    case newerFormat(Int)

    /// Appended to the command API's error message.
    var apiSuffix: String {
        switch self {
        case .folderMissing:        return " (the project folder cannot be found)"
        case .alreadySaid(let why): return " (\(why))"
        case .write(let why):       return " (\(why))"
        case .newerFormat(let v):
            return " (the file is of format \(v), newer than this app's \(SessionSchema.formatVersion): it is never "
                 + "written over — use project.save_as with another path)"
        }
    }
}

extension EditViewModel {

    /// Creates a sub-folder of a project WITHOUT ever creating the project folder itself.
    nonisolated static func createFolder(_ folder: URL, inProject project: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: project.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: project.path])
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Called whenever `projectURL` changes. An anchor that already holds that folder is kept.
    func anchorProjectFolder() {
        guard let folder = projectFolder else { projectFolderAnchor = nil; return }
        if projectFolderAnchor?.locate(from: folder) == .here { return }
        projectFolderAnchor = ProjectFolderAnchor(folder: folder)
    }

    /// Whether the document must be left alone: a tab switch's refusals, minus the consolidated object
    /// open for editing, whose snapshots are rewritten with the rest.
    private var cannotFollowFolder: Bool {
        if fileChanges.documentParked || isImportingVideo { return true }
        guard let key = tabCloseBlocker else { return false }
        return key != "tabs.close.refused.consolidateEdit"
    }

    /// Finds the project folder again, following it if it moved.
    @discardableResult
    func followProjectFolder() -> ProjectFolderState {
        if !pendingFolderMoves.isEmpty, !cannotFollowFolder {
            let moves = pendingFolderMoves
            pendingFolderMoves = []
            moves.forEach(applyFolderMove)
        }
        guard let folder = projectFolder else { return .ready }
        if let anchor = projectFolderAnchor {
            switch anchor.locate(from: folder) {
            case .here: return .ready
            case .moved(let new):
                let move = FolderMove(from: folder, originalPath: anchor.originalPath, to: new)
                if cannotFollowFolder { return .busy(move) }
                applyFolderMove(move)
                projectFolderMovedHook?(move)
                return .ready
            case .gone: break
            }
        }
        // Not the folder that was opened, but there is one at that place (put back from a backup, a disk
        // plugged in again): it is the project's.
        projectFolderAnchor = ProjectFolderAnchor(folder: folder)
        return projectFolderAnchor == nil ? .missing : .ready
    }

    /// Where the project's file is now, even while the model cannot follow a folder that moved.
    var currentProjectURL: URL? {
        if case .busy(let move) = followProjectFolder() { return projectURL.map { move.rewriting($0) } }
        return projectURL
    }

    /// Tells the user that the last save failed, and why. EVERY save a hand asked for comes through
    /// here when it fails (spec M-PRJ-19): ⌘S, Save As, the save of a tab or of an app being closed.
    /// `name` / `failure`: a PARKED tab's (@see Workspace), otherwise the document in front's.
    func announceSaveFailure(of name: String? = nil, _ failure: SaveFailure? = nil) {
        let name = name ?? projectName
        switch failure ?? saveFailure {
        case .alreadySaid, nil:
            return
        case .folderMissing:
            notify(L("tabs.saveTab.failed.title"), L("project.folder.missing.info", name))
        case .newerFormat:
            notify(L("tabs.saveTab.failed.title"), L("project.newerFormat.noOverwrite", name))
        case .write(let reason):
            notify(L("tabs.saveTab.failed.title"), L("project.saveFailed.info", name, reason))
        }
    }

    /// The warning a project of a newer format opens with. A script reads it in `app.dialogs` and in
    /// `project.load_status`.
    func warnNewerFormat(_ doc: ProjectDocument, name: String) {
        guard doc.version > SessionSchema.formatVersion else { return }
        notify(L("project.newerFormat.title"), L("project.newerFormat.info", name))
    }

    /// A file a hand asked to open and that could not be read: the reason when it is its format.
    func announceUnreadable(_ error: Error, url: URL) {
        let info: String
        switch error as? SessionFormatError {
        case .tooOld:          info = L("project.tooOld.info", url.lastPathComponent)
        case .newerUnreadable: info = L("project.newerFormat.unreadable", url.lastPathComponent)
        case nil:              info = L("project.openFailed.info", url.lastPathComponent)
        }
        notify(L("project.openFailed.title"), info)
    }

    /// Rewrites everything of the document in front that names a file inside the folder that moved.
    /// Also called for ANOTHER tab's folder, whose files this document may read.
    func applyFolderMove(_ move: FolderMove) {
        guard !cannotFollowFolder else { pendingFolderMoves.append(move); return }
        // A scan whose stats are under way asked about the old paths.
        fileChanges.epoch &+= 1

        // Melodyne names its audio source after the file's path: its archive is read, the source taken
        // off, and set again on the new path — what reopening the project would do.
        let ara = allClips.filter { $0.araSource?.plugin.isEnabled == true && move.moved($0.filePath) != nil }
        if !ara.isEmpty {
            refreshARAModelArchives()
            for clip in ara {
                closeARAEditor(objectID: clip.id)
                engine?.removeARASource(forObjectID: clip.id.uuidString)
                araForget(clip.id)
            }
        }

        let wasDirty = isDirty
        items = move.rewriting(items)
        undoStack = undoStack.map(move.rewriting)
        redoStack = redoStack.map(move.rewriting)
        if let clips = clipboard?.clips { clipboard?.clips = move.rewriting(clips) }
        consolidateEditStack = consolidateEditStack.map { move.rewriting($0) }
        consolidateOriginFolders = consolidateOriginFolders.mapValues(move.rewriting)
        if let folder = exportProjectPrefs?.folder { exportProjectPrefs?.folder = move.rewriting(folder) }
        trashedFileUnits = trashedFileUnits.mapValues {
            TrashedFileUnit(projectFolder: move.rewriting($0.projectFolder), primary: $0.primary, files: $0.files)
        }
        fileChanges.known = move.rewritingKeys(fileChanges.known)
        FileChangeTracker.seen = move.rewritingKeys(FileChangeTracker.seen)
        moveRecentProjects(move)
        if let url = projectURL, move.moved(url.path) != nil {
            projectURL = move.rewriting(url)
            Diag.log(.proj, "dossier du projet déplacé → \(projectURL?.path ?? "")")
            Diag.setProject(name: projectName, path: projectURL?.path)
        }

        engine?.relocateSourceFiles(from: move.old, to: move.new.path)
        for clip in ara { if let moved = find(id: clip.id) { syncARASource(moved) } }

        rescanMissingFiles()
        updateWindowTitle()
        isDirty = wasDirty
        refreshDiskUsage()
    }
}

extension FolderMove {
    func rewriting(_ object: SoundObject) -> SoundObject {
        ProjectPaths.rewritingClipPaths(object) { self.rewriting($0) }
    }
    func rewriting(_ objects: [SoundObject]) -> [SoundObject] { objects.map { self.rewriting($0) } }
    func rewriting(_ snapshot: EditSnapshot) -> EditSnapshot {
        var s = snapshot
        s.items = rewriting(snapshot.items)
        s.heldRedo = snapshot.heldRedo.map(rewriting)
        s.sessions = snapshot.sessions.map { self.rewriting($0) }
        return s
    }
    func rewriting(_ session: ConsolidateEditSession) -> ConsolidateEditSession {
        var s = session
        s.originalPlacement = session.originalPlacement.map { self.rewriting($0) }
        s.openedSubtree = session.openedSubtree.map { self.rewriting($0) }
        s.mirrorSnapshots = session.mirrorSnapshots.mapValues { self.rewriting($0) }
        s.itemsAtOpen = rewriting(session.itemsAtOpen)
        s.openingPoint = session.openingPoint.map { self.rewriting($0) }
        return s
    }
    func rewriting(_ doc: ProjectDocument) -> ProjectDocument {
        var d = doc
        d.items = rewriting(doc.items)
        if let folder = doc.exportPrefs?.folder { d.exportPrefs?.folder = rewriting(folder) }
        return d
    }
    func rewriting(_ parked: ParkedProject) -> ParkedProject {
        var p = parked
        p.doc = rewriting(parked.doc)
        p.projectURL = parked.projectURL.map { self.rewriting($0) }
        p.undoStack = parked.undoStack.map { self.rewriting($0) }
        p.redoStack = parked.redoStack.map { self.rewriting($0) }
        p.fileIdentities = rewritingKeys(parked.fileIdentities)
        p.fileItems = parked.fileItems.map { self.rewriting($0) }
        p.editStack = parked.editStack.map { self.rewriting($0) }
        return p
    }
    func rewritingKeys<V>(_ table: [String: V]) -> [String: V] {
        Dictionary(table.map { (rewriting($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
    }
}
