import Foundation

// MARK: - What the relink block of a right-click menu offers
//
// The decision, with no view, no model and no disk behind it — so that the two menus that draw it
// (the sound list's SwiftUI `.contextMenu`, the timeline's `NSMenu`) read ONE answer, and so that it
// can be compiled and asserted alone (`tools/test_relink_menu_rules.swift`).
//
// **Two gestures, and the menus do not offer the same ones.** The TIMELINE's menu offers only the
// search by folder ("Search in Folder…"), plus the disabled line naming an unmounted volume when
// that is why the block is red. The sound LIST's menu offers "Replace File…" (a sound OR a picture)
// and, when anything is missing, the search by folder. "Repair Link…" is in neither: a file that was
// renamed on the disk is mended by replacing it, one by one, and the propagation by prefix lives on
// in the model and the command API (`project.relink_path`) with no menu door.
//
// **A volume that is not mounted does not take the search away.** The drive is in a drawer, the file
// is where it has always been — but it may just as well be a drive that will NEVER come back (sold,
// reformatted, a project received from someone else), and the search by folder answers to the
// PROJECT, so it is offered as soon as anything at all is missing. What the offline reason adds is
// INFORMATION: a disabled line naming the volume, kept above the search, which still answers
// "why is this red?".
//
// "Replace File…" is a different gesture (an edit, not an accident): it is available on every sound
// and every picture, missing or not, and withheld from an INSTANCE of a consolidated object, whose
// content is not its own. Where a panel opens is decided by `panelStart` below.

nonisolated enum RelinkMenuRules {

    /// Why a sound's file could not be found at the last scan — the two cases `MissingFiles`
    /// distinguishes, without the view-model's own type, to keep this file free of any dependency.
    enum Cause: Equatable {
        /// The path is reachable and there is nothing there.
        case absent
        /// The path lives on a `/Volumes/<name>` that is not mounted.
        case volumeOffline
    }

    /// The relink items a right click on one object is entitled to.
    struct Items: Equatable {
        /// "Replace File…" — a clip (a sound OR a picture) that is not an instance of a consolidated
        /// object. The LIST's item: the timeline's menu never draws it.
        let canReplace: Bool
        /// The disabled line naming the unmounted volume. Information only: it sits above the search.
        let showsOfflineVolumeLine: Bool
        /// "Search in Folder…" — answers to the PROJECT, not to the object aimed at.
        let canSweepFolder: Bool

        /// Nothing at all to draw (the replace item counted, as `MenuPlan.isEmpty` always did).
        var isEmpty: Bool { !canReplace && !showsOfflineVolumeLine && !canSweepFolder }

        /// Anything the TIMELINE's menu draws: it never offers "Replace File…" (that one lives in
        /// the list), so its emptiness is judged without it.
        var drawsTimelineBlock: Bool { showsOfflineVolumeLine || canSweepFolder }
    }

    /// - `cause`: the object's missing reason, nil when its file is there (or it names none).
    /// - `isClip`, `isConsolidateInstance`: what decides "Replace File…" (`isClip` is true for a
    ///   picture as well as for a sound).
    /// - `anythingMissingInProject`: the project-wide count is above zero.
    static func items(cause: Cause?, isClip: Bool, isConsolidateInstance: Bool,
                      anythingMissingInProject: Bool) -> Items {
        Items(canReplace: isClip && !isConsolidateInstance,
              showsOfflineVolumeLine: cause == .volumeOffline,
              canSweepFolder: anythingMissingInProject)
    }

    /// "Replace File…" acts on ONE FILE: it is greyed when the objects it would act on do not all
    /// read the same one — sounds and pictures alike (a file is never both, so a mixed selection is
    /// greyed too). An empty list, or one naming no file, is nothing to replace.
    static func targetsShareOneFile(_ paths: [String]) -> Bool {
        guard let first = paths.first, !first.isEmpty else { return false }
        return paths.allSatisfy { $0 == first }
    }

    /// Where the search / replace panel opens. The nearest folder of the missing file that still
    /// exists is the natural place — except when the file is on an OFFLINE volume: the walk up would stop at
    /// `/Volumes` itself, which is a list of drives and not a place anything was ever put. Then the
    /// folder of the last relink of the session (files that went together tend to come back
    /// together), failing that the project's folder.
    ///
    /// All three are passed in, already resolved against the disk by the caller; this only ranks.
    static func panelStart(cause: Cause?,
                           nearestExisting: URL?,
                           lastRelinkFolder: URL?,
                           projectFolder: URL?) -> URL? {
        guard cause == .volumeOffline else { return nearestExisting }
        return lastRelinkFolder ?? projectFolder
    }
}
