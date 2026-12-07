import AppKit
import SwiftUI
import UniformTypeIdentifiers
import Perception

// MARK: - The relink, as a hand performs it
//
// `EditViewModel+Relink` knows HOW to mend a sound; this file is the only place that ASKS. It
// carries the two gestures' panels, the question and what is said afterwards. Two gestures: "Replace
// File…" (a sound or a picture pointed at another file — it lives in the sound list alone, @see
// addRelinkItems for why) and "Search in Folder…" (here is a folder, find what you can in it — on
// both surfaces, a row of the sound list and a block of the timeline). "Repair Link…" is gone from
// the menus: a file renamed on the disk is mended by replacing it, one by one. `repairPath` and the
// propagation by prefix stay in the model, reached by the command API alone.
//
// **THE HEADLESS RULE, and it is the reason every door here is guarded.** An `NSOpenPanel` or an
// `NSAlert.runModal()` reached from a script would put a window on the screen of whoever is
// working, and then wait for a click nobody is there to make — the exact bug `plugin.add` produced
// once by opening an editor as the SIDE EFFECT of something else. The guard is `hasInterface`, and
// following the repo's rule it sits on the FUNCTIONS THAT OPEN (`chooseFile`, `chooseFolder`) as
// well as at the entry points, not on their callers: a guard at each caller is a guard the
// next caller forgets. Nothing in this file mutates the model before that guard has been passed.
//
// **AND ONE UNDO POINT PER GESTURE.** The question ("replace the others too?") is asked BEFORE
// anything is written, through `objectsSharingSource`, which reads the model and changes NOTHING —
// then `replaceSource` is called ONCE, with the answer. Asking afterwards would mean a second call,
// hence a second undo point, hence a ⌘Z that gives back half a gesture.
//
// **WHAT A PATH LOOKS LIKE TO A HUMAN.** A full path in an alert is a wall of slashes that is read
// by nobody past about sixty characters, and the two ends are what carry the meaning: the head
// says which DISK, the tail says which SOUND. So the loud line (an `NSAlert`'s `messageText`, a
// panel's `message`) names the file and at most the folder holding it, and the full path — elided
// in the middle, never at an end — goes in the informative text, where there is room for it and
// where nobody has to read it to act.

@MainActor
enum RelinkUI {

    // MARK: - What a menu may offer

    /// The items a right click on `object` is entitled to, decided ONCE and read by the two menus
    /// that draw them (the list's SwiftUI `.contextMenu`, the timeline's `NSMenu`). The rules
    /// themselves are a pure unit, `RelinkMenuRules`, asserted alone; this struct only feeds it
    /// from the model. They are:
    ///
    /// - **Replace is always available on a sound or a picture**, missing or not: "I have re-edited
    ///   that file outside" is an edit, not an accident (@see CONTRACTS, decision 1). It is withheld
    ///   from an INSTANCE of a consolidated object, whose content is not its own — `replaceSource`
    ///   refuses one, and an item that can only fail is worse than no item. It is also the one flag
    ///   only ONE of the two menus reads: the item lives in the sound list (@see `addRelinkItems`).
    /// - **An offline volume is information, not a veto.** The drive may be in a drawer and come
    ///   back on its own at the next mount (@see `armMissingFileWatch`) — so the menu still names
    ///   it, in a disabled line that answers "why is this red?" — but it may just as well be a
    ///   drive that is never coming back, which is why the search stays offered below it.
    /// - **The folder search answers to the PROJECT** and not to the object aimed at: it mends
    ///   whatever it finds, so it shows as soon as anything at all is missing. That is also what
    ///   makes it reachable from a group's menu, where the object items say nothing.
    struct MenuPlan {
        let objectID: UUID
        let canReplace: Bool
        /// The name of the `/Volumes/<name>` that is not mounted, when that is why the file is
        /// missing. Information only: it coexists with `canSweepFolder`.
        let offlineVolume: String?
        let canSweepFolder: Bool

        var isEmpty: Bool { !canReplace && offlineVolume == nil && !canSweepFolder }

        init(vm: EditViewModel, object: SoundObject) {
            objectID = object.id
            let cause: RelinkMenuRules.Cause?
            switch vm.missingReason(for: object) {
            case .some(.absent):        cause = .absent
            case .some(.volumeOffline): cause = .volumeOffline
            case .none:                 cause = nil
            }
            let items = RelinkMenuRules.items(cause: cause,
                                              isClip: object.isClip,   // a sound OR a picture (which takes a movie)
                                              isConsolidateInstance: object.consolidateID != nil,
                                              anythingMissingInProject: vm.missingFileCount > 0)
            canReplace = items.canReplace
            offlineVolume = items.showsOfflineVolumeLine
                ? RelinkUI.volumeName(of: object.filePath) : nil
            canSweepFolder = items.canSweepFolder
        }
    }

    // MARK: - Replacing the source of one sound, or of several

    /// "Replace File…": the objects NAMED pointed at another file — a sound at an audio file, a
    /// PICTURE (the image of an imported video) at another MOVIE. The deliberate gesture, and its
    /// unit is the object — what is not named does not change (@see CONTRACTS, decision 1).
    ///
    /// **It acts on ONE FILE**: the objects named must all read the same one (the menu greys the item
    /// otherwise, @see `RelinkMenuRules.targetsShareOneFile`, and this function refuses again, since
    /// a menu is built, then shown). For a picture only the IMAGE changes: the sound extracted from
    /// the old movie at the import stays where it is.
    ///
    /// **The one question it puts is about the OTHERS**, and it is the propagation's question worn
    /// by the other gesture: the same file is very often laid down in several places, and having
    /// re-edited it outside one almost always means all of them. So when objects the hand did NOT
    /// name read the same file, they are offered — counted, with the two answers spelled out —
    /// and never mentioned when there are none (a question with only one answer is not put). Sounds
    /// are offered sounds, pictures pictures.
    ///
    /// It is asked BEFORE anything is written: the answer is folded into ONE call, hence ONE undo
    /// point, where asking afterwards would give a ⌘Z that hands back half a gesture. For a movie the
    /// file is PROBED first (a refused movie — codec, unreadable picture — says so with the import's own
    /// words and changes nothing), and the question comes after the probe.
    static func replaceSource(vm: EditViewModel, objectIDs: [UUID]) {
        guard vm.hasInterface else { return }
        // Read from the MODEL at the moment of the action and not from the objects the menu was
        // built with: a menu is built, then shown, and what it was built from can have moved.
        let named = objectIDs.filter { id in
            guard let object = vm.find(id: id) else { return false }
            return object.isClip && object.consolidateID == nil && !object.filePath.isEmpty
        }
        guard let first = named.first, let firstObject = vm.find(id: first) else { return }
        // A sound is replaced by a sound, a picture by a movie: the genre of the first one rules.
        let isPicture = firstObject.isPicture
        let targets = named.filter { vm.find(id: $0)?.isPicture == isPicture }
        let paths = targets.compactMap { vm.find(id: $0)?.filePath }
        guard RelinkMenuRules.targetsShareOneFile(paths) else { return }
        let oldPath = firstObject.filePath

        // On a file that is MISSING the panel opens near the lost file (the offline volume's own
        // fallbacks included); on a file that is there, in its folder, as it always did.
        let start = vm.missingReason(for: firstObject).flatMap {
            panelStartNearLost(vm: vm, path: oldPath, reason: $0)
        } ?? nearestExistingDirectory(of: oldPath)
        // The loud line names the FILE: the objects named all read it.
        let message = L(isPicture ? "relink.panel.replace.message.picture" : "relink.panel.replace.message",
                        (oldPath as NSString).lastPathComponent)
        guard let url = chooseFile(vm: vm,
                                   title: L("relink.panel.replace.title"),
                                   message: message,
                                   prompt: L("relink.panel.replace.prompt"),
                                   types: isPicture ? movieTypes : audioTypes,
                                   startingAt: start) else { return }
        // What the panel was pointed at teaches the next one (a relink of this session).
        lastRelinkFolder = url.deletingLastPathComponent()
        // The same file chosen again is not a failure and not a change: say nothing, do nothing.
        guard url.path != oldPath else { return }

        guard isPicture else {
            let ids = targets + othersToReplace(vm: vm, targets: targets, path: oldPath, picture: false)
            if !vm.replaceSource(of: ids, with: url) { reportFailure(vm: vm, chosen: url, picture: false) }
            // Success says itself: the name, the waveform and the red all change on screen. An alert
            // for what one is already looking at is one more click for no information.
            return
        }
        Task { @MainActor in
            switch await VideoProbe.probe(url) {
            case .video(let info):
                let ids = targets + othersToReplace(vm: vm, targets: targets, path: oldPath, picture: true)
                if !vm.replacePictureSource(of: ids, with: info) {
                    reportFailure(vm: vm, chosen: url, picture: true)
                }
            case .refused(let why):
                let error = VideoImportError.refused(why, fileName: url.lastPathComponent)
                vm.notify(error.title, error.message)
            case .audioOnly:
                let error = VideoImportError.audioOnly
                vm.notify(error.title, error.message)
            }
        }
    }

    /// The question about the OTHERS, and its answer: the objects of the same genre that read `path`
    /// and were not named, when the hand says "replace them too" — nothing when there are none (no
    /// question is put) or when it says "this one only".
    private static func othersToReplace(vm: EditViewModel, targets: [UUID], path: String,
                                        picture: Bool) -> [UUID] {
        let others = vm.objectsSharingSource([path], excluding: Set(targets))
            .filter { vm.find(id: $0)?.isPicture == picture }
        guard !others.isEmpty else { return [] }
        // The count and nothing else.
        let yes = vm.confirm(L(picture ? "relink.replaceOthers.title.picture" : "relink.replaceOthers.title"),
                             Ln(picture ? "relink.replaceOthers.info.picture" : "relink.replaceOthers.info",
                                others.count, others.count),
                             yes: L("relink.replaceOthers.yes"),
                             no: Ln("relink.replaceOthers.no", targets.count),
                             style: .informational)
        return yes ? others : []
    }

    // MARK: - Where a panel opens (what the last search taught)

    /// The folder the last relink of this SESSION was pointed at (the file's folder for a repair,
    /// the folder itself for a sweep). Memory of the process only, never persisted: files that went
    /// missing together tend to come back together, and it is where a panel for a file on a drive
    /// that is not mounted should open (@see `RelinkMenuRules.panelStart`).
    private static var lastRelinkFolder: URL?

    /// `url` if it is a folder that exists right now, else nil. A panel handed a folder that has
    /// since gone would fall back on its own default, so the check is made at the gesture's door.
    private static func existingDirectory(_ url: URL) -> URL? {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue ? url : nil
    }

    /// Where a panel opens when it is about a file that is LOST (absent, or on a volume that is not
    /// mounted): the nearest folder of that file that still exists — or, on an offline volume where
    /// the walk up would stop at `/Volumes`, the last relink folder of the session, then the
    /// project's folder (@see `RelinkMenuRules.panelStart`, which ranks; this only resolves the
    /// three candidates against the disk, which is why it lives at a gesture's door).
    private static func panelStartNearLost(vm: EditViewModel, path: String,
                                           reason: EditViewModel.MissingReason) -> URL? {
        let cause: RelinkMenuRules.Cause = reason == .volumeOffline ? .volumeOffline : .absent
        return RelinkMenuRules.panelStart(
            cause: cause,
            nearestExisting: cause == .volumeOffline ? nil : nearestExistingDirectory(of: path),
            lastRelinkFolder: lastRelinkFolder.flatMap(existingDirectory),
            projectFolder: vm.projectURL.map { $0.deletingLastPathComponent() }.flatMap(existingDirectory))
    }

    // MARK: - Sweeping a folder

    /// "Search in Folder…": here is a folder, find what you can in it. Bounded in depth and in
    /// directories opened by `relinkFromFolder` itself — it runs on the main thread, like every
    /// mutation of the model.
    ///
    /// The panel opens near the file that is LOST: the one of `objectID` when it is missing, else the
    /// first missing path of the project (a group, or a healthy sound, has none of its own).
    static func repairFromFolder(vm: EditViewModel, objectID: UUID?) {
        guard vm.hasInterface, vm.missingFileCount > 0 else { return }
        var reference: (path: String, reason: EditViewModel.MissingReason)?
        if let object = objectID.flatMap({ vm.find(id: $0) }), let reason = vm.missingReason(for: object) {
            reference = (object.filePath, reason)
        } else if let first = vm.missingPathsSorted.first {
            reference = (first.path, first.reason)
        }
        let start = reference.flatMap { panelStartNearLost(vm: vm, path: $0.path, reason: $0.reason) }
        guard let folder = chooseFolder(vm: vm,
                                        title: L("relink.panel.folder.title"),
                                        message: L("relink.panel.folder.message"),
                                        prompt: L("relink.panel.folder.prompt"),
                                        startingAt: start) else { return }
        lastRelinkFolder = folder

        let mended = vm.relinkFromFolder(folder)
        // Both outcomes are reported here, unlike the two gestures above, and for one reason: a
        // sweep is aimed at the PROJECT, not at anything under the pointer. Nothing on screen
        // necessarily changed where one is looking, so silence would read as "it did nothing"
        // whether it did or not.
        guard mended > 0 else {
            vm.notify(L("relink.none.title"),
                      L("relink.none.folder.info", shortPath(folder.path)),
                      style: .informational)
            return
        }
        vm.notify(L("relink.done.title"), Ln("relink.done.info", mended, mended),
                  style: .informational)
    }

    // MARK: - The panels (the functions that OPEN — hence the guard)

    /// The audio types a replacement may be pointed at. `.audio` covers what the system knows; the
    /// repo's OWN list of extensions is added to it because that is the list the sound library and
    /// the drop path already honour, and a format OBJEKAT accepts by drag must not be greyed out
    /// in the panel that repairs it.
    private static let audioTypes: [UTType] = {
        var types: [UTType] = [.audio]
        for ext in SoundLibraryViewModel.audioExts.sorted() {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        return types
    }()

    /// What a picture may be pointed at: the two containers the video import takes (MP4, MOV).
    private static let movieTypes: [UTType] =
        VideoProbe.acceptedExtensions.sorted().compactMap { UTType(filenameExtension: $0) }

    private static func chooseFile(vm: EditViewModel, title: String, message: String,
                                   prompt: String, types: [UTType], startingAt: URL?) -> URL? {
        guard vm.hasInterface else { return nil }
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = message
        panel.prompt = prompt
        panel.allowedContentTypes = types
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let startingAt { panel.directoryURL = startingAt }
        // `runModal` and not `begin`: the propagation's question follows this answer immediately,
        // and a gesture that reads top to bottom is a gesture whose undo point is easy to count.
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    private static func chooseFolder(vm: EditViewModel, title: String, message: String,
                                     prompt: String, startingAt: URL?) -> URL? {
        guard vm.hasInterface else { return nil }
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = message
        panel.prompt = prompt
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if let startingAt { panel.directoryURL = startingAt }
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    // MARK: - Saying it went wrong

    /// One message for the failure, because there is one fact to state: the sound is still
    /// not linked. Why it failed (a format `AVAudioFile` will not open, an object that turned out
    /// to be an instance) is engine detail the log carries, and guessing at it in an alert would
    /// be telling the user something we do not know.
    private static func reportFailure(vm: EditViewModel, chosen: URL, picture: Bool) {
        // The loud line names the file, the line under it says where it was taken from.
        vm.notify(L("relink.failed.title"),
                  L(picture ? "relink.failed.info.picture" : "relink.failed.info", shortPath(chosen.path)) + "\n\n"
                      + abridgedPath(chosen.path),
                  style: .warning)
    }

    // MARK: - Paths a human can read

    /// The file and the folder holding it — what a sound is recognised by, and short enough to sit
    /// in a bold alert line without wrapping.
    static func shortPath(_ path: String) -> String {
        let components = (path as NSString).pathComponents.filter { $0 != "/" }
        guard components.count >= 2 else { return (path as NSString).lastPathComponent }
        return components.suffix(2).joined(separator: "/")
    }

    /// The whole path, elided IN THE MIDDLE when it runs long. Never at an end: the head names the
    /// disk and the tail names the sound, and a path cut at either end stops answering the
    /// question it was shown for.
    static func abridgedPath(_ path: String, limit: Int = 64) -> String {
        guard path.count > limit, path.hasPrefix("/") else { return path }
        let components = (path as NSString).pathComponents.filter { $0 != "/" }
        guard components.count > 4 else { return path }
        return "/" + components.prefix(2).joined(separator: "/")
             + "/…/" + components.suffix(2).joined(separator: "/")
    }

    /// The deepest folder of `path` that still exists, so the panel opens as close to where the
    /// file WAS as the disk allows — a panel landing in the home folder makes one navigate back to
    /// somewhere one has just been told about. nil when nothing along the way is there any more.
    ///
    /// It reads the disk, which is why it lives at a GESTURE's door and not in a view body: the
    /// whole of `MissingFiles` is built around keeping `stat()` out of the drawing pass, and an
    /// unmounted network volume can block for seconds. The walk is bounded by the path's own
    /// depth, plus a belt-and-braces counter — `deletingLastPathComponent` on a malformed path
    /// must not be able to spin.
    private static func nearestExistingDirectory(of path: String) -> URL? {
        var directory = (path as NSString).deletingLastPathComponent
        var steps = 0
        while !directory.isEmpty, directory != "/", steps < 64 {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory),
               isDirectory.boolValue {
                return URL(fileURLWithPath: directory, isDirectory: true)
            }
            directory = (directory as NSString).deletingLastPathComponent
            steps += 1
        }
        return nil
    }

    /// The name of the `/Volumes/<name>` a path lives on, for the line that says which drive to
    /// plug back in. It re-reads the path rather than asking `MissingFiles`, which keeps the
    /// REASON and has no use for the name — a display concern, and the only one here that never
    /// touches the disk.
    static func volumeName(of path: String) -> String? {
        let components = (path as NSString).pathComponents
        guard components.count >= 3, components[0] == "/", components[1] == "Volumes" else { return nil }
        return components[2]
    }
}

// MARK: - The items, for the timeline's AppKit menu

/// The relink block of the timeline's right-click menu, in the idiom of that menu's other blocks
/// (@see `addObjectMarkerItem`): an `NSMenuItem` per action, each targeting a `MenuActionProxy`
/// the caller keeps alive — an item's target is held weakly, so a proxy that went out of scope
/// would give a menu whose entries do nothing.
///
/// **The timeline offers ONE action: "Search in Folder…"**, plus the disabled line naming an
/// unmounted volume when that is why the block is red. **"Replace File…" is deliberately NOT
/// here**, and it is the one item the two menus differ by: replacing is a deliberate act on a named
/// object, it can be aimed at several at once, and the place where several objects are named is the
/// left panel's list. So it lives there and only there, and `plan.canReplace` is not read here.
@MainActor
func addRelinkItems(menu: NSMenu, proxies: inout [MenuActionProxy],
                    vm: EditViewModel, object: SoundObject) {
    let plan = RelinkUI.MenuPlan(vm: vm, object: object)
    // `isEmpty` counts the replace item this menu does not offer, so the emptiness is recomputed
    // from what is really about to be drawn: without it a sound with nothing missing would open a
    // menu holding one separator and no entry at all.
    guard plan.offlineVolume != nil || plan.canSweepFolder else { return }
    if !menu.items.isEmpty { menu.addItem(.separator()) }

    if let volume = plan.offlineVolume {
        // Disabled on purpose: it is a STATEMENT, not an action. The menu answers "why is this
        // red?" — and the search, just below, stays available for the drive that is not coming back.
        let item = NSMenuItem(title: L("menu.context.volumeOffline", volume),
                              action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }
    if plan.canSweepFolder {
        // The search is aimed at the PROJECT and not at one sound, which is why it shows for any
        // block as soon as something is missing.
        addRelinkItem(menu, &proxies, L("menu.context.repairFromFolder")) {
            RelinkUI.repairFromFolder(vm: vm, objectID: plan.objectID)
        }
    }
}

@MainActor
private func addRelinkItem(_ menu: NSMenu, _ proxies: inout [MenuActionProxy],
                           _ title: String, _ action: @escaping @MainActor () -> Void) {
    let proxy = MenuActionProxy { Task { @MainActor in action() } }
    proxies.append(proxy)
    let item = NSMenuItem(title: title, action: #selector(MenuActionProxy.run), keyEquivalent: "")
    item.target = proxy
    menu.addItem(item)
}

// MARK: - The same items, for the sound list's SwiftUI menu

/// The list's half of the same menu — plus "Replace File…", which is the list's alone (@see
/// `addRelinkItems`). Both are built from ONE `MenuPlan`, so no OTHER entry can be offered on one
/// side of the window and withheld on the other.
///
/// The search names no object and reads nothing from the selection: a right click in a list does
/// not select, and the search answers to the project anyway.
///
/// **Replacing follows the app's batch rule** (the plugin cards': a card IN the selection speaks
/// for the whole selection, one outside it speaks for itself). A right click on a row that is part
/// of a multiple selection replaces the file of the WHOLE selection — that is what makes the
/// selection worth making — and a right click anywhere else replaces that row alone. The item says
/// which of the two it is about to do.
struct RelinkContextMenuItems: View {
    var viewModel: EditViewModel
    let object: SoundObject

    /// The objects "Replace File…" is about to act on: the selection when the row is in it, this
    /// row alone otherwise.
    ///
    /// Sounds and pictures alike (a picture takes a movie); the item is greyed when they do not all
    /// read the same file.
    ///
    /// Walked through `allClips` and not through the selection set: a `Set` has no order, and the
    /// panel's own heading reads the FIRST of these (which file it names, which folder it opens
    /// in). The tree's order is the one the list shows.
    private var replaceTargets: [UUID] {
        let selected = viewModel.selectedIDs
        guard selected.count > 1, selected.contains(object.id) else { return [object.id] }
        return viewModel.allClips.compactMap { clip -> UUID? in
            guard selected.contains(clip.id), clip.isClip,
                  clip.consolidateID == nil else { return nil }
            return clip.id
        }
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        let plan = RelinkUI.MenuPlan(vm: viewModel, object: object)
        if plan.canReplace {
            let targets = replaceTargets
            // No singular form: the many-worded item is only ever drawn for two or more.
            let manyKey = object.isPicture ? "menu.context.replaceFile.many.picture"
                                           : "menu.context.replaceFile.many"
            // Greyed unless the objects it acts on all read the SAME file (sounds and pictures alike).
            let oneFile = RelinkMenuRules.targetsShareOneFile(
                targets.compactMap { viewModel.find(id: $0)?.filePath })
            Button(targets.count > 1 ? L(manyKey, targets.count) : L("menu.context.replaceFile")) {
                RelinkUI.replaceSource(vm: viewModel, objectIDs: targets)
            }
            .disabled(!oneFile)
        }
        if let volume = plan.offlineVolume {
            // Disabled: a statement of why the file is red; the search just below stays available.
            // @see addRelinkItems.
            Button(L("menu.context.volumeOffline", volume)) { }
                .disabled(true)
        }
        if plan.canSweepFolder {
            if plan.canReplace { Divider() }
            Button(L("menu.context.repairFromFolder")) {
                RelinkUI.repairFromFolder(vm: viewModel, objectID: plan.objectID)
            }
        }
    }
}
