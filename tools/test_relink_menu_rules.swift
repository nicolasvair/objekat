// "What the relink block of a right-click menu offers" — the decision, asserted with no screen.
// `RelinkMenuRules` (`Shared/RelinkMenuRules.swift`) has no view, no model and no disk behind it,
// which is why it can be compiled and run alone, like `ContextMenuPlan` / `CutSelection`. The two
// menus that draw it (the sound list's SwiftUI one, the timeline's AppKit one) cannot be driven
// headless; WHAT THEY DECIDE can.
//
//     swiftc -parse-as-library \
//         ../objekat/Shared/RelinkMenuRules.swift test_relink_menu_rules.swift \
//         -o /tmp/relinkmenu && /tmp/relinkmenu
//
// The rule being pinned (7 December 2026): "Repair Link…" is out of every menu. The TIMELINE draws
// the search by folder ("Search in Folder…", answering to the PROJECT) and the disabled line naming an
// unmounted volume; the LIST adds "Replace File…", for any clip (a sound OR a picture) that is not an
// instance of a consolidated object, missing or not.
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

@main
enum RelinkMenuRulesTest {
  static func main() {
    typealias R = RelinkMenuRules

    func items(_ cause: R.Cause?, clip: Bool = true, instance: Bool = false,
               anythingMissing: Bool? = nil) -> R.Items {
        R.items(cause: cause, isClip: clip, isConsolidateInstance: instance,
                anythingMissingInProject: anythingMissing ?? (cause != nil))
    }

    // MARK: - The three states of a clip's file

    let absent = items(.absent)
    check("absent: no volume line", !absent.showsOfflineVolumeLine)
    check("absent: the search is offered (something is missing)", absent.canSweepFolder)
    check("absent: replace stays offered", absent.canReplace)
    check("absent: the timeline block draws (the search)", absent.drawsTimelineBlock)

    let offline = items(.volumeOffline)
    check("volumeOffline: the disabled volume line is kept", offline.showsOfflineVolumeLine)
    check("volumeOffline: the search is offered", offline.canSweepFolder)
    check("volumeOffline: replace stays offered", offline.canReplace)
    check("volumeOffline: the timeline block draws (line + search)", offline.drawsTimelineBlock)

    let present = items(nil, anythingMissing: false)
    check("not missing: no volume line", !present.showsOfflineVolumeLine)
    check("not missing, nothing missing anywhere: no search", !present.canSweepFolder)
    check("not missing: replace is still the deliberate gesture", present.canReplace)
    check("not missing: the timeline draws nothing", !present.drawsTimelineBlock)
    check("not missing: the list's menu is not empty (Replace)", !present.isEmpty)

    // MARK: - The project-wide search answers to the PROJECT, not to the object aimed at

    let healthyAmongBroken = items(nil, anythingMissing: true)
    check("a healthy clip in a project with something missing still gets the search",
          healthyAmongBroken.canSweepFolder && !healthyAmongBroken.showsOfflineVolumeLine)
    check("...and the timeline block draws for it", healthyAmongBroken.drawsTimelineBlock)

    // MARK: - Replace

    // `clip: true` is what a PICTURE passes as well since 7 December 2026 (`object.isClip`).
    let picturePresent = items(nil, clip: true, anythingMissing: false)
    check("a picture whose file is there: Replace, and nothing for the timeline",
          picturePresent.canReplace && !picturePresent.drawsTimelineBlock)

    let missingSound = items(.absent, anythingMissing: true)
    check("a missing sound: Replace + search + timeline block",
          missingSound.canReplace && missingSound.canSweepFolder && missingSound.drawsTimelineBlock)

    let presentBesideMissing = items(nil, anythingMissing: true)
    check("a present sound while another one is missing: the timeline draws, thanks to the search",
          presentBesideMissing.drawsTimelineBlock && presentBesideMissing.canSweepFolder)

    let instanceOfConsolidated = items(.absent, instance: true)
    check("an instance of a consolidated object: no Replace", !instanceOfConsolidated.canReplace)
    check("...but the search and the timeline block stay",
          instanceOfConsolidated.canSweepFolder && instanceOfConsolidated.drawsTimelineBlock)
    let instanceOffline = items(.volumeOffline, instance: true)
    check("an instance on an offline volume: no Replace, search + volume line",
          !instanceOffline.canReplace && instanceOffline.canSweepFolder
            && instanceOffline.showsOfflineVolumeLine)
    let instancePresent = items(nil, instance: true, anythingMissing: false)
    check("a consolidated instance with nothing missing: nothing at all", instancePresent.isEmpty)

    let group = items(nil, clip: false, anythingMissing: false)
    check("a group owns no file: no Replace, no search, nothing to draw", group.isEmpty)
    let groupInBrokenProject = items(nil, clip: false, anythingMissing: true)
    check("a group in a project with something missing: only the search",
          groupInBrokenProject.canSweepFolder && !groupInBrokenProject.canReplace
            && !groupInBrokenProject.showsOfflineVolumeLine)

    // MARK: - isEmpty / drawsTimelineBlock

    check("an absent clip's plan is not empty", !absent.isEmpty)
    check("an offline clip's plan is not empty", !offline.isEmpty)

    // MARK: - "Replace File…" acts on ONE file (greyed otherwise — sounds and pictures alike)

    check("one object: shares its own file", R.targetsShareOneFile(["/a/x.wav"]))
    check("three placements of one file: shared", R.targetsShareOneFile(["/a/x.wav", "/a/x.wav", "/a/x.wav"]))
    check("two different sounds: greyed", !R.targetsShareOneFile(["/a/x.wav", "/a/y.wav"]))
    check("two pictures on two movies: greyed", !R.targetsShareOneFile(["/m/a.mov", "/m/b.mov"]))
    check("a sound and a picture (never one file): greyed", !R.targetsShareOneFile(["/a/x.wav", "/m/a.mov"]))
    check("nothing to act on: greyed", !R.targetsShareOneFile([]))
    check("an object naming no file: greyed", !R.targetsShareOneFile([""]))

    // MARK: - Where the panel opens

    let near = URL(fileURLWithPath: "/Users/n/Sons", isDirectory: true)
    let last = URL(fileURLWithPath: "/Users/n/Relinked", isDirectory: true)
    let proj = URL(fileURLWithPath: "/Users/n/Projet", isDirectory: true)

    check("absent file: the nearest existing folder of the lost file",
          R.panelStart(cause: .absent, nearestExisting: near,
                       lastRelinkFolder: last, projectFolder: proj) == near)
    check("absent file, no surviving ancestor: nothing imposed",
          R.panelStart(cause: .absent, nearestExisting: nil,
                       lastRelinkFolder: last, projectFolder: proj) == nil)
    check("offline volume: the last relink folder of the session wins",
          R.panelStart(cause: .volumeOffline, nearestExisting: URL(fileURLWithPath: "/Volumes"),
                       lastRelinkFolder: last, projectFolder: proj) == last)
    check("offline volume, no relink yet: the project's folder",
          R.panelStart(cause: .volumeOffline, nearestExisting: URL(fileURLWithPath: "/Volumes"),
                       lastRelinkFolder: nil, projectFolder: proj) == proj)
    check("offline volume: never /Volumes, even with nothing else to offer",
          R.panelStart(cause: .volumeOffline, nearestExisting: URL(fileURLWithPath: "/Volumes"),
                       lastRelinkFolder: nil, projectFolder: nil) == nil)
    check("not missing (no cause): the nearest folder, unchanged",
          R.panelStart(cause: nil, nearestExisting: near,
                       lastRelinkFolder: last, projectFolder: proj) == near)

    print("\n\(total) assertions, \(fails.count) failed")
    exit(fails.isEmpty ? 0 : 1)
  }
}
