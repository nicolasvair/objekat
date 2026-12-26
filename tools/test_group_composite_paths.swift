// `SoundObject.compositeAudioPaths` — "which audio files does a folded group's composite need?" —
// asserted with no screen and no engine. It reproduces the scope of `GroupWaveformDrawing.expand`
// (every descendant clip at any depth, minus pictures, empty paths and anything muted) without the
// time window; the bug it pins: a group holding only groups used to ask for NO file, so its
// composite stayed empty until it was opened and closed.
//
//     swiftc -parse-as-library \
//         ../objekat/SoundObject/InputChains.swift \
//         ../objekat/Shared/ClipEditZone.swift \
//         ../objekat/Shared/LeftPanelLayout.swift \
//         ../objekat/Shared/LoopRetrim.swift \
//         ../objekat/SoundObject/MidiExpressions.swift ../objekat/SoundObject/MidiSequenceWindow.swift \
//         ../objekat/SoundObject/SoundObject.swift \
//         ../objekat/SoundObject/GroupComments.swift \
//         ../objekat/Video/VideoFacet.swift \
//         ../objekat/SoundObject/RecordInputs.swift \
//         ../objekat/Inspector/Synoptic/SynopticGraph.swift \
//         ../objekat/Inspector/Synoptic/SynopticWidthFlow.swift \
//         ../objekat/SoundObject/ChannelPick.swift \
//         ../objekat/Shared/SendChain.swift \
//         ../objekat/SoundObject/Automation.swift \
//         ../objekat/SoundObject/AutomationCurveMath.swift \
//         ../objekat/SoundObject/AutomationCurveShape.swift \
//         ../objekat/SoundObject/Marker.swift \
//         ../objekat/SoundObject/ChannelMode.swift \
//         ../objekat/Shared/LaneEntryIndex.swift \
//         ../objekat/Timeline/ClipEditZonesOverlay.swift \
//         ../objekat/Shared/Compat/CompatPolicy.swift \
//         ../objekat/SoundObject/ConsolidateDefinition.swift \
//         ../objekat/SoundObject/ConsolidateContentRoot.swift \
//         ../objekat/SoundObject/FadeCurve.swift \
//         ../objekat/SoundObject/ComposedName.swift \
//         ../objekat/SoundObject/FXLink.swift \
//         ../objekat/SoundObject/SendPosition.swift \
//         ../objekat/SoundObject/SendMarkerAudit.swift \
//         ../objekat/Shared/ObjekatPalette.swift \
//         ../objekat/Shared/ObjectColorChoice.swift \
//         ../objekat/Shared/Localization.swift \
//         ../objekat/SoundObject/GainStage.swift ../objekat/SoundObject/DrawnGain.swift \
//         ../objekat/SoundObject/LegacyGainMigration.swift \
//         ../objekat/ControlMapping/ControlMapping.swift \
//         ../objekat/ControlMapping/MappableAction.swift \
//         ../objekat/ControlMapping/ControlTargetLaw.swift \
//         ../objekat/ControlMapping/MappingCutPlanner.swift \
//         ../objekat/EditViewModel/EditViewModel+Types.swift \
//         ../objekat/Export/ExportProjectPrefs.swift \
//         ../objekat/Export/ExportNameTemplate.swift \
//         ../objekat/Export/RegionExportNaming.swift \
//         ../objekat/EditViewModel/ProjectPaths.swift \
//         ../objekat/SoundObject/ConsolidateFolders.swift \
//         ../objekat/EditViewModel/SessionSchema.swift \
//         ../objekat/App/LaunchArguments.swift \
//         ../objekat/SoundObject/CrossProjectImport.swift \
//         ../objekat/SoundObject/PluginIDUniqueness.swift \
//         ../objekat/SoundObject/PluginIDReport.swift \
//         ../objekat/Shared/BridgeScope.swift \
//         ../objekat/Shared/ExtensionCanvasMemory.swift \
//         test_group_composite_paths.swift \
//         -o /tmp/group_composite_paths && /tmp/group_composite_paths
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

func clip(_ path: String, muted: Bool = false, picture: Bool = false) -> SoundObject {
    var o = SoundObject(startTime: 0, duration: 1, lane: 0, isMuted: muted,
                        kind: .clip(filePath: path, sourceOffset: 0, fileDuration: 1,
                                    speedRatio: 1, isReversed: false))
    if picture { o.video = VideoFacet(pixelSize: VideoSize(width: 16, height: 9), nominalFPS: 25) }
    return o
}
func group(_ kids: [SoundObject], muted: Bool = false, expanded: Bool = false) -> SoundObject {
    SoundObject(startTime: 0, duration: 1, lane: 0, isMuted: muted,
                kind: .group(children: kids, isExpanded: expanded))
}
func kids(_ g: SoundObject) -> [SoundObject] {
    if case .group(let c, _) = g.kind { return c }
    return []
}
func paths(_ g: SoundObject) -> [String] { SoundObject.compositeAudioPaths(kids(g)) }

@main
enum GroupCompositePathsTest {
    static func main() {
        // Simple group of clips: their paths, in order.
        check("simple group: the clips' paths, in order",
              paths(group([clip("a"), clip("b"), clip("c")])) == ["a", "b", "c"])
        check("empty group: nothing", paths(group([])) == [])

        // THE BUG: a group of groups used to ask for nothing.
        let f1 = group([group([clip("a"), clip("b")]), group([clip("c")])])
        check("group of groups (2 levels): NOT empty, every file", paths(f1) == ["a", "b", "c"], "\(paths(f1))")

        // 3 levels.
        let f3 = group([group([group([clip("e")])])])
        check("3 levels: the deepest file", paths(f3) == ["e"], "\(paths(f3))")

        // Mixed: a direct clip and a subgroup.
        let mixed = group([clip("x"), group([group([clip("e")])])])
        check("mixed (direct clip + nested subgroup): both", paths(mixed) == ["x", "e"], "\(paths(mixed))")

        // Muted.
        check("a muted clip is left out",
              paths(group([clip("a"), clip("d", muted: true)])) == ["a"])
        check("a muted subgroup is left out WITH its whole descendance",
              paths(group([clip("a"), group([clip("g"), group([clip("h")])], muted: true)])) == ["a"])
        check("an unmuted grandchild under a muted subgroup is left out",
              paths(group([group([group([clip("h")])], muted: true)])) == [])
        check("a muted clip inside an unmuted subgroup is left out, its sibling stays",
              paths(group([group([clip("a"), clip("b", muted: true)])])) == ["a"])

        // The root is not filtered on its own mute: the caller passes its children.
        let mutedRoot = group([clip("a"), group([clip("b")])], muted: true)
        check("a muted ROOT group: its children are still listed (the function never sees the root)",
              paths(mutedRoot) == ["a", "b"], "\(paths(mutedRoot))")

        // What is not sound.
        let midi = SoundObject(startTime: 0, duration: 1, lane: 0,
                               kind: .midiClip(notes: [], lengthBeats: 4))
        let aux = SoundObject(startTime: 0, duration: 1, lane: 0, kind: .aux)
        check("a MIDI clip and an aux are ignored", paths(group([midi, aux, clip("a")])) == ["a"])
        check("a picture (clip with a video facet) is excluded",
              paths(group([clip("movie.mov", picture: true), clip("a")])) == ["a"])
        check("an empty path is excluded", paths(group([clip(""), clip("a")])) == ["a"])

        // De-duplication, order of first appearance.
        let dup = group([group([clip("a"), clip("b")]), group([clip("b"), clip("a"), clip("c")]), clip("a")])
        check("the same file in two subgroups: one occurrence, order of first appearance",
              paths(dup) == ["a", "b", "c"], "\(paths(dup))")

        // isExpanded has no effect.
        let open = group([group([clip("a")], expanded: true), clip("b")], expanded: true)
        let shut = group([group([clip("a")], expanded: false), clip("b")], expanded: false)
        check("isExpanded true/false: same result", paths(open) == paths(shut) && paths(open) == ["a", "b"])

        // The plan's fixture (lot F), as the scenario builds it.
        let F1 = group([group([clip("a"), clip("b")]),
                        group([clip("c"), clip("d", muted: true)]),
                        group([clip("g")], muted: true)])
        let F3 = group([clip("x"), group([group([clip("e")])])])
        let B  = group([group([clip("f")])])
        let all = [F1, F3, B].flatMap { paths($0) }
        check("lot F fixture: a b c | x e | f (d and g left out)",
              all == ["a", "b", "c", "x", "e", "f"], "\(all)")

        print("\n\(total - fails.count)/\(total) passed")
        exit(fails.isEmpty ? 0 : 1)
    }
}
