import Foundation
import AppKit

// MARK: - A volume that goes: let its files go, and take them back when it returns
//
// WHY. A file the engine plays is held open — and until engine patch 0054 it was MEMORY-MAPPED, so forcing a
// volume out from under it killed the process (SIGBUS on the next touch of a mapped page). 0054 removes the
// crash: outside the boot disk, files are read through ordinary descriptors, which a vanished volume turns
// into read errors. What is left is the other half of the story:
//
//   • a descriptor keeps the volume BUSY, so a normal eject is refused (and the user forces it);
//   • an object whose volume went must be SILENT and RED, and must come back when the volume does.
//
// THE INVARIANT everything here rests on: **an object whose volume is offline has no engine clip** — it is a
// ghost, exactly like an object that was opened while its drive was absent. Releasing = turning a live
// object into that ghost (`removeFromEngine`, the model keeps everything); recovering = turning the ghost
// back into a live object on the same path (`relaunchClip`, the relink's own sequence). No mechanism is new:
// the red is `missingPaths`/`.volumeOffline`, the rebuild is the repair of a link.
//
// THE THREE MOMENTS.
//   1. An eject is ASKED (DiskArbitration approval, @see VolumeUnmountGuard): `prepareVolumeForUnmount`
//      refuses if a job is reading the files and cannot be cut short (export, bake, load, recording), else
//      releases the volume's objects, makes the engine let go of the readers, waits (without blocking the
//      main thread) until the process holds no descriptor under the volume or 1.5 s have passed, then lets
//      the unmount proceed. 5 s later, if the volume is STILL mounted (another process refused it), the
//      objects are relaunched.
//   2. A volume goes WITHOUT being asked (forced, pulled, a crash of the drive): the unmount notification
//      releases whatever was still alive — nothing can crash any more, but the invariant must hold.
//   3. A volume COMES BACK: the objects whose path was offline and no longer is are relaunched — at once,
//      or, while the transport runs / a load, export or bake is under way, at the next good moment (the
//      same rule as the silent reload of changed files, @see `fileChangeBlocker`).
//
// Hors undo, projet non marqué modifié : the document did not change, the disk under it did (the same kind
// of fact as `rescanMissingFiles`, @see EditViewModel+ChangedFiles). What the live plugins held (a knob
// touched since the last save, an ARA archive) is written back into the MODEL before an object is released,
// so the ghost carries the truth — otherwise the object would come back at the state of the last save.
//
// WHAT IS NOT RELAUNCHED, and why: an object carrying an ARA source (`removeFromEngine` forgets the ARA
// document; a relaunch lays a plain file clip, which would play the file unprocessed under the retouch the
// model still describes) and an INSTANCE of a consolidated object (the relink refuses it for the same family
// of reasons: its content is the definition's, not its own). Neither has been proven safe to relaunch, so
// they stay silent until the project is reopened, and the journal says so.
//
// Not covered (and said so in the plan): a VIDEO object (no engine clip to release), a third-party plugin
// that streams its own samples from the volume, a project whose own folder is on the volume.

// MARK: - State

/// What the eject bookkeeping of ONE document remembers. A file-private table rather than stored
/// properties on `EditViewModel` (an extension cannot carry any), reset at every load.
@MainActor private final class VolumeEjectBook {
    /// volume → the objects released from it that a relaunch can bring back.
    var released: [String: [UUID]] = [:]
    /// volume → the objects released from it that stay silent until the project is reopened.
    var silenced: [String: [UUID]] = [:]
    /// path → volume it was recovered on, waiting for a good moment to relaunch.
    var pendingRestore: [String: String] = [:]
    var restoreRetryArmed = false
    var deferralLogged = false
    var last: EditViewModel.VolumeApprovalRecord?
}

@MainActor private var volumeEjectBooks: [ObjectIdentifier: VolumeEjectBook] = [:]

extension EditViewModel {

    // MARK: - Types

    /// The verdict of `prepareVolumeForUnmount`.
    enum VolumeEjectDecision {
        /// Nothing of this document is on that volume: the unmount may proceed untouched.
        case nothingToDo
        /// A job reads the files and cannot be cut short: refuse (the sentence is the reason).
        case refuse(String)
        /// The objects were released; `openFiles` is what the process still held when the wait ended.
        case released(objects: Int, openFiles: Int, milliseconds: Int)
    }

    /// The last approval, as the test command reports it.
    struct VolumeApprovalRecord {
        let volume: String
        let decision: String          // "nothing_to_do" | "refused" | "released"
        let reason: String?
        let milliseconds: Int
    }

    /// What `debug.volume_eject_state` reads.
    struct VolumeEjectSnapshot {
        let released: [UUID]
        let silenced: [UUID]
        let pendingRestore: [String]
        let last: VolumeApprovalRecord?
    }

    /// How long the engine is given to let go of a volume's descriptors before the unmount goes ahead anyway.
    private static let volumeReleaseCeiling: TimeInterval = 1.5
    /// How long after an approval the volume is looked at again, to tell an eject that happened from one that did not.
    private static let volumeEjectCheckDelay: TimeInterval = 5
    private static let volumeRestoreRetryDelay: TimeInterval = 1

    private var ejectBook: VolumeEjectBook {
        let key = ObjectIdentifier(self)
        if let book = volumeEjectBooks[key] { return book }
        let book = VolumeEjectBook()
        volumeEjectBooks[key] = book
        return book
    }

    // MARK: - Arming

    /// Registers OBJEKAT's approval of unmounts (once for the app; @see `VolumeUnmountGuard`). Called with the
    /// mount observers (`armMissingFileWatch`).
    func armVolumeUnmountGuard() {
        VolumeUnmountGuard.shared.start { [weak self] volume, done in
            guard let self else { done(.approve); return }
            self.prepareVolumeForUnmount(volume) { decision in
                switch decision {
                case .refuse(let reason): done(.dissent("OBJEKAT : " + reason))
                case .nothingToDo, .released: done(.approve)
                }
            }
        }
    }

    func disarmVolumeUnmountGuard() { VolumeUnmountGuard.shared.stop() }

    /// A new document (a load, a tab coming back, a new project): the table describes the one that left.
    func resetVolumeEject() {
        volumeEjectBooks[ObjectIdentifier(self)] = nil
    }

    // MARK: - Reading

    /// `path` is the volume's mount point itself or lies under it. Component boundary: `/Volumes/A` is not
    /// `/Volumes/AB`.
    nonisolated static func path(_ path: String, isUnder volume: String) -> Bool {
        let root = volume.count > 1 && volume.hasSuffix("/") ? String(volume.dropLast()) : volume
        return path == root || path.hasPrefix(root + "/")
    }

    /// The clips (never a picture) whose file lies on `volume`, by their path as written AND by the path the
    /// file system resolves it to — a project can reach a drive through a symlink (`~/Music/SSD → /Volumes/…`).
    /// One resolution per DISTINCT path. Ids and paths only are meant to be read from the result: `allClips`
    /// hands back copies.
    private func clipsOnVolume(_ volume: String) -> [SoundObject] {
        let resolvedVolume = URL(fileURLWithPath: volume).resolvingSymlinksInPath().path
        var verdict: [String: Bool] = [:]
        return allClips.filter { clip in
            guard case .clip(let path, _, _, _, _) = clip.kind, !path.isEmpty, !clip.isPicture else { return false }
            if let known = verdict[path] { return known }
            var on = Self.path(path, isUnder: volume)
            if !on { on = Self.path(URL(fileURLWithPath: path).resolvingSymlinksInPath().path, isUnder: resolvedVolume) }
            verdict[path] = on
            return on
        }
    }

    /// Descriptors this process holds on files under `volume` (under its resolved spelling too).
    private func openFileCount(under volume: String) -> Int {
        let resolved = URL(fileURLWithPath: volume).resolvingSymlinksInPath().path
        var count = OpenFileProbe.count(under: volume)
        if resolved != volume { count += OpenFileProbe.count(under: resolved) }
        return count
    }

    /// The volume is mounted AT this path right now (its mount point, not a directory left behind).
    private nonisolated static func isMountPoint(_ volume: String) -> Bool {
        var info = statfs()
        guard statfs(volume, &info) == 0 else { return false }
        let mountedOn = withUnsafePointer(to: &info.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        let a = URL(fileURLWithPath: mountedOn).resolvingSymlinksInPath().path
        let b = URL(fileURLWithPath: volume).resolvingSymlinksInPath().path
        return a == b
    }

    /// The objects that gave their file back to a volume that leaves or left: silent, their engine clip gone.
    var objectsWithoutTheirFile: Set<UUID> { Set(ejectBook.released.values.joined()).union(ejectBook.silenced.values.joined()) }

    /// For the test command (Debug).
    func volumeEjectSnapshot(for volume: String) -> VolumeEjectSnapshot {
        let book = ejectBook
        return VolumeEjectSnapshot(released: book.released[volume] ?? [],
                                   silenced: book.silenced[volume] ?? [],
                                   pendingRestore: book.pendingRestore.filter { Self.path($0.key, isUnder: volume) }.keys.sorted(),
                                   last: book.last)
    }

    /// Descriptors under `volume`, for the test command.
    func volumeOpenFileCount(_ volume: String) -> Int { openFileCount(under: volume) }

    // MARK: - 1. An eject is asked

    /// Why letting go of the volume's files now would cut a job short, or nil.
    private var volumeEjectRefusal: String? {
        if isLoadingProject { return "chargement du projet en cours" }
        if exportJob?.isRunning == true || liveExportBatchIsActive || (engine?.isExporting() ?? false) {
            return "export en cours"
        }
        if !bakingIDs.isEmpty || !recomputingConsolidateIDs.isEmpty || isCascadingRebake {
            return "consolidation ou rendu en cours"
        }
        if isRecording || (engine?.isRecordingNow() ?? false) { return "enregistrement en cours" }
        if fileChanges.documentParked { return "changement d'onglet en cours" }
        return nil
    }

    /// DiskArbitration is about to unmount `volume`. Main thread. `completion` is called ONCE, on the main
    /// thread: at once for `nothingToDo` and `refuse`, after the wait for `released`.
    func prepareVolumeForUnmount(_ volume: String, completion: @escaping @MainActor (VolumeEjectDecision) -> Void) {
        let started = CFAbsoluteTimeGetCurrent()
        let book = ejectBook
        let alreadyLetGo = Set((book.released[volume] ?? []) + (book.silenced[volume] ?? []))
        let affected = clipsOnVolume(volume).filter {
            !alreadyLetGo.contains($0.id) && missingReason(for: $0) == nil
        }
        guard !affected.isEmpty else {
            book.last = VolumeApprovalRecord(volume: volume, decision: "nothing_to_do", reason: nil, milliseconds: 0)
            completion(.nothingToDo)
            return
        }
        if let reason = volumeEjectRefusal {
            Diag.log(.proj, "volume \(volume) : éjection refusée : \(reason)")
            book.last = VolumeApprovalRecord(volume: volume, decision: "refused", reason: reason, milliseconds: 0)
            completion(.refuse(reason))
            return
        }

        let letGo = releaseObjects(affected, onVolume: volume)
        let deadline = Date().addingTimeInterval(Self.volumeReleaseCeiling)
        awaitDescriptorsClosed(under: volume, deadline: deadline) { [weak self] stillOpen in
            guard let self else { completion(.nothingToDo); return }
            let ms = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            Diag.log(.proj, "volume \(volume) : éjection demandée — \(letGo) objets lâchés, "
                     + "\(stillOpen) fichiers encore ouverts, \(ms) ms")
            self.ejectBook.last = VolumeApprovalRecord(volume: volume, decision: "released", reason: nil, milliseconds: ms)
            self.armEjectCancelledCheck(volume: volume, epoch: self.fileChanges.epoch)
            completion(.released(objects: letGo, openFiles: stillOpen, milliseconds: ms))
        }
    }

    /// Polls the process's descriptors without blocking the main thread (the unmount is waiting on the
    /// DiskArbitration queue, not on this one). Calls `then` with what is still open.
    private func awaitDescriptorsClosed(under volume: String, deadline: Date,
                                        then: @escaping @MainActor (Int) -> Void) {
        var open = openFileCount(under: volume)
        if open > 0 {
            // The graph a rebuild replaced lingers in the player's lock-free slot until the audio thread has
            // swapped to the new one and somebody frees it (engine patch 0054): try again at every tick.
            engine?.releaseStalePlaybackGraph()
            open = openFileCount(under: volume)
        }
        if open == 0 || Date() >= deadline { then(open); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { then(open); return }
                self.awaitDescriptorsClosed(under: volume, deadline: deadline, then: then)
            }
        }
    }

    /// The release itself, shared by the approval and the unannounced unmount. Returns how many objects
    /// were turned into ghosts. No refusal here, no undo point, the project is not marked modified.
    @discardableResult
    private func releaseObjects(_ affected: [SoundObject], onVolume volume: String) -> Int {
        let book = ejectBook
        var paths = Set<String>()
        var count = 0
        for copy in affected {
            // The model's own object, not `allClips`'s copy (whose lane is flattened).
            guard let object = find(id: copy.id), case .clip(let path, _, _, _, _) = object.kind else { continue }
            // What the live plugins hold goes back into the MODEL first — the ghost must carry the truth
            // (a knob touched since the last save, an ARA archive), or the object would come back at the
            // state of the last save. The same three fields `relaunchClip(capturingLiveState:)` writes.
            let live = withCapturedPluginStates(object)
            update(id: object.id) { obj in
                obj.plugins = live.plugins
                obj.instruments = live.instruments
                obj.sends = live.sends
                if let ara = live.araSource { obj.araSource = ara }
            }
            removeFromEngine(object)
            paths.insert(path)
            if Self.canRelaunchAfterRemount(object) {
                book.released[volume, default: []].append(object.id)
            } else {
                book.silenced[volume, default: []].append(object.id)
            }
            count += 1
        }
        engine?.releaseAudioReaders(forPaths: Array(paths))
        return count
    }

    /// An object a remount may relaunch. ARA and an instance of a consolidated object are not (see the head
    /// of this file): they have not been proven safe to relaunch, and a wrong relaunch is worse than a silence
    /// the journal explains. The ONE place to widen the day they are.
    private static func canRelaunchAfterRemount(_ object: SoundObject) -> Bool {
        object.araSource == nil && object.consolidateID == nil
    }

    /// 5 s after an approval: is the volume still there? Another process may have refused the unmount
    /// after OBJEKAT had let go — then the objects are brought back.
    private func armEjectCancelledCheck(volume: String, epoch: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.volumeEjectCheckDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.fileChanges.epoch == epoch, Self.isMountPoint(volume) else { return }
                let book = self.ejectBook
                let ids = Set(book.released[volume] ?? [])
                guard !ids.isEmpty else { return }
                let paths = self.allClips.compactMap { clip -> String? in
                    guard ids.contains(clip.id), case .clip(let p, _, _, _, _) = clip.kind else { return nil }
                    return p
                }
                Diag.log(.proj, "volume \(volume) : éjection n'a pas eu lieu — \(ids.count) objets à relancer")
                self.requestVolumeRestore(Set(paths), volume: volume)
            }
        }
    }

    // MARK: - 2. A volume went without being asked

    /// `didUnmount` : whatever of the volume's objects is still alive is released now. Nothing can crash any
    /// more (patch 0054); what has to hold is the invariant "offline ⇒ ghost", on which the remount rests.
    /// Called BEFORE the rescan that paints the red.
    func volumeDidUnmount(_ volume: String) {
        guard !isLoadingProject else { return }
        let book = ejectBook
        let alreadyLetGo = Set((book.released[volume] ?? []) + (book.silenced[volume] ?? []))
        let affected = clipsOnVolume(volume).filter {
            !alreadyLetGo.contains($0.id) && missingReason(for: $0) == nil
        }
        guard !affected.isEmpty else { return }
        let letGo = releaseObjects(affected, onVolume: volume)
        Diag.log(.proj, "volume \(volume) : démonté sans préavis — \(letGo) objets lâchés")
    }

    // MARK: - 3. A volume came back

    /// `didMount`: the paths that were offline under this volume and no longer are get their objects relaunched.
    /// Covers both kinds of ghost — those released here, and those born when a project was opened while
    /// the volume was absent (they never had an engine clip). The rescan is done here.
    func volumeDidMount(_ volume: String) {
        let wasOffline = missingPaths.compactMap { entry -> String? in
            entry.value == .volumeOffline && Self.path(entry.key, isUnder: volume) ? entry.key : nil
        }
        rescanMissingFiles()
        let recovered = Set(wasOffline.filter { missingPaths[$0] == nil })
        if !recovered.isEmpty { requestVolumeRestore(recovered, volume: volume) }
    }

    /// Asks for `paths` to be relaunched at the next good moment (now if it is one).
    private func requestVolumeRestore(_ paths: Set<String>, volume: String) {
        let book = ejectBook
        for path in paths { book.pendingRestore[path] = volume }
        applyPendingVolumeRestore()
    }

    /// Relaunches what waits, unless it is not the moment (playing, loading, exporting, baking, a tab in
    /// transit: `fileChangeBlocker`). Called at the stop of the transport (`flushPendingFileChanges`) and by a
    /// 1 s retry armed only while something waits for another reason than the transport.
    func applyPendingVolumeRestore() {
        let book = ejectBook
        guard !book.pendingRestore.isEmpty else { return }
        if let why = fileChangeBlocker {
            if !book.deferralLogged {
                book.deferralLogged = true
                Diag.log(.proj, "volume : relance reportée (\(why)) — \(book.pendingRestore.count) fichiers en attente")
            }
            if why != "transport" { armVolumeRestoreRetry() }   // the transport has its own flush at the stop
            return
        }
        book.deferralLogged = false
        let waiting = book.pendingRestore
        book.pendingRestore = [:]

        var relaunched: [String: Int] = [:]       // by volume
        var silent: [String: Int] = [:]
        var relaunchedIDs = Set<UUID>()
        let fm = FileManager.default
        for path in waiting.keys.sorted() {
            guard let volume = waiting[path] else { continue }
            // The volume may have left again in the meantime: the file is then still a ghost, and the NEXT
            // mount recovers it (its path is offline again).
            guard fm.fileExists(atPath: path) else { continue }
            let clips = allClips.filter { clip in
                guard case .clip(let p, _, _, _, _) = clip.kind, p == path else { return false }
                return !clip.isPicture
            }
            guard !clips.isEmpty else { continue }
            // Read ONCE per path however many objects share it (the repair's own rule).
            let length = audioFileDuration(URL(fileURLWithPath: path))
            let size = Self.fileSize(atPath: path)
            for clip in clips {
                if Self.canRelaunchAfterRemount(clip) {
                    if relaunchClip(id: clip.id, onFile: path, fileLength: length, size: size,
                                    capturingLiveState: false) {
                        relaunched[volume, default: 0] += 1
                        relaunchedIDs.insert(clip.id)
                    }
                } else {
                    silent[volume, default: 0] += 1
                    if !(book.silenced[volume] ?? []).contains(clip.id) {
                        book.silenced[volume, default: []].append(clip.id)
                    }
                }
            }
        }
        if !relaunchedIDs.isEmpty {
            for key in Array(book.released.keys) { book.released[key]?.removeAll { relaunchedIDs.contains($0) } }
            // The Rust engine reads the document, and nothing in it says an object has its file back.
            if OBJRustEngine.current() != nil {
                for clip in allClips where relaunchedIDs.contains(clip.id) {
                    if case .clip(let path, _, _, _, _) = clip.kind { engine?.refreshSourceFile(atPath: path) }
                }
            }
        }
        for volume in Set(relaunched.keys).union(silent.keys).sorted() {
            let muted = silent[volume] ?? 0
            Diag.log(.proj, "volume \(volume) : remonté — \(relaunched[volume] ?? 0) objets relancés, "
                     + "\(muted) laissés muets" + (muted > 0 ? " (ARA ou instance consolidée : à rouvrir le projet)" : ""))
        }
    }

    private func armVolumeRestoreRetry() {
        let book = ejectBook
        guard !book.restoreRetryArmed else { return }
        book.restoreRetryArmed = true
        let epoch = fileChanges.epoch
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.volumeRestoreRetryDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.ejectBook.restoreRetryArmed = false
                guard self.fileChanges.epoch == epoch else { return }
                self.applyPendingVolumeRestore()
            }
        }
    }
}
