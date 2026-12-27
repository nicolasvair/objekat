// The picture object's MODEL (plan-video §2.2): a `.clip` carrying a `VideoFacet`, written only when
// present, absent = an ordinary clip (every session before format 39), carried by `derivedCopy`
// (cut halves, copies, pastes), unreadable facet = absent (never a failed load). Plus the format
// number, its notice, and the `samples/video` folder joining the project's audio sub-folders.
//
// From `tools/`:
//
//     swiftc -parse-as-library \
//         ../objekat/SoundObject/SoundObject.swift \
//         ../objekat/Shared/EditorWindowLock.swift ../objekat/ControlMapping/CustomScriptBinding.swift \
//         ../objekat/SoundObject/SoundObject+Speed.swift ../objekat/SoundObject/SpeedWarp.swift \
//         ../objekat/Inspector/Synoptic/SynopticBranchRun.swift ../objekat/Video/VideoEffectChain.swift ../objekat/Shared/SeriesLocation.swift \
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
//         ../objekat/SoundObject/ConsolidateDefinition.swift \
//         ../objekat/SoundObject/FadeCurve.swift \
//         ../objekat/SoundObject/ComposedName.swift \
//         ../objekat/SoundObject/FXLink.swift \
//         ../objekat/SoundObject/SendPosition.swift \
//         ../objekat/SoundObject/SendMarkerAudit.swift \
//         ../objekat/Shared/ObjekatPalette.swift \
//         ../objekat/Shared/ObjectColorChoice.swift \
//         ../objekat/Shared/Localization.swift \
//         ../objekat/SoundObject/GainStage.swift \
//         ../objekat/SoundObject/LegacyGainMigration.swift \
//         ../objekat/ControlMapping/ControlMapping.swift \
//         ../objekat/ControlMapping/MappableAction.swift \
//         ../objekat/ControlMapping/ControlTargetLaw.swift \
//         ../objekat/EditViewModel/EditViewModel+Types.swift \
//         ../objekat/Export/ExportProjectPrefs.swift \
//         ../objekat/Export/ExportNameTemplate.swift \
//         ../objekat/Export/RegionExportNaming.swift \
//         ../objekat/EditViewModel/ProjectPaths.swift \
//         ../objekat/EditViewModel/SessionSchema.swift \
//         ../objekat/App/LaunchArguments.swift ../objekat/CommandAPI/JSONValue.swift \
//         ../objekat/SoundObject/RecordInputs.swift \
//         ../objekat/SoundObject/PluginIDUniqueness.swift \
//         ../objekat/SoundObject/PluginIDReport.swift \
//         ../objekat/Shared/BridgeScope.swift \
//         ../objekat/Shared/ExtensionCanvasMemory.swift \
//         ../objekat/SoundObject/ConsolidateFolders.swift \
//         ../objekat/Video/VideoFacet.swift \
//         ../objekat/SoundObject/InputChains.swift \
//         ../objekat/SoundObject/MidiExpressions.swift ../objekat/SoundObject/MidiSequenceWindow.swift \
//         ../objekat/Shared/LoopRetrim.swift \
//         ../objekat/Shared/ClipEditZone.swift \
//         ../objekat/Shared/Compat/CompatPolicy.swift \
//         ../objekat/Shared/VideoHydra.swift ../objekat/Shared/VideoCurves.swift ../objekat/Shared/VideoTimeMap.swift ../objekat/Shared/VideoTransform.swift \
//         ../objekat/Shared/WaveformShaping.swift ../objekat/SoundObject/DrawnGain.swift \
//         ../objekat/Shared/AudibilitySnapshot.swift \
//         ../objekat/Video/VideoObjectIndex+Items.swift \
//         ../objekat/Shared/LeftPanelLayout.swift \
//         ../objekat/ControlMapping/MappingCutPlanner.swift \
//         ../objekat/SoundObject/HeldLength.swift \
//         ../objekat/ControlMapping/OSCSettings.swift \
//         test_video_model.swift -o /tmp/vmodel && /tmp/vmodel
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

func fadeOutSet(_ o: inout SoundObject, _ v: Double) { o.fadeOut = v }

func clip(video: VideoFacet? = nil) -> SoundObject {
    var o = SoundObject(id: UUID(), startTime: 1, duration: 4, lane: 0,
                        kind: .clip(filePath: "/tmp/movie.mp4", sourceOffset: 0, fileDuration: 10,
                                    speedRatio: 1, isReversed: false))
    o.video = video
    return o
}

@main
enum VideoModelTest {
    static func main() throws {
        let facet = VideoFacet(pixelSize: VideoSize(width: 1920, height: 1080), nominalFPS: 23.976)
        let enc = JSONEncoder()
        let dec = JSONDecoder()

        // Round trip
        let pic = clip(video: facet)
        check("a picture is a picture, and a clip", pic.isPicture && pic.isClip && !pic.isSoundClip)
        let back = try dec.decode(SoundObject.self, from: enc.encode(pic))
        check("round trip keeps the facet", back.video == facet)
        check("round trip keeps the clip", back.isClip && back.isPicture)

        // Written only when present
        let plain = clip()
        check("an ordinary clip is not a picture, and is a sound clip", !plain.isPicture && plain.isSoundClip)
        var dict = try JSONSerialization.jsonObject(with: enc.encode(plain)) as! [String: Any]
        check("an ordinary clip writes no `video` key", dict["video"] == nil)
        let picDict = try JSONSerialization.jsonObject(with: enc.encode(pic)) as! [String: Any]
        let v = picDict["video"] as? [String: Any]
        check("a picture writes `video` with pixelSize and nominalFPS",
              v != nil && (v?["pixelSize"] as? [String: Any])?["width"] as? Int == 1920 && v?["nominalFPS"] != nil)

        // Absent / unreadable
        dict["video"] = nil
        check("no key decodes as an ordinary clip", (try? dec.decode(SoundObject.self, from: JSONSerialization.data(withJSONObject: dict)))?.video == nil)
        dict["video"] = ["pixelSize": "wide", "nominalFPS": "fast"]
        let junk = try? dec.decode(SoundObject.self, from: JSONSerialization.data(withJSONObject: dict))
        check("an unreadable facet reads as absent, the load does not fail", junk != nil && junk?.video == nil)

        // derivedCopy
        let derived = pic.derivedCopy(startTime: 2, duration: 1, lane: 1, fadeIn: 0, fadeOut: 0, plugins: [], kind: pic.kind)
        check("derivedCopy carries the picture facet", derived.video == facet && derived.isPicture)
        let derivedPlain = plain.derivedCopy(startTime: 2, duration: 1, lane: 1, fadeIn: 0, fadeOut: 0, plugins: [], kind: plain.kind)
        check("derivedCopy of an ordinary clip stays ordinary", derivedPlain.video == nil)

        // A group is never a picture; the picture inside a group is
        var group = SoundObject(id: UUID(), startTime: 0, duration: 10, lane: 0, kind: .group(children: [pic], isExpanded: false))
        check("a group is not a picture", !group.isPicture && !group.isSoundClip)
        group.video = nil
        let gb = try dec.decode(SoundObject.self, from: enc.encode(group))
        if case .group(let kids, _) = gb.kind { check("the picture survives inside its group", kids.count == 1 && kids[0].video == facet) }
        else { check("the group decodes as a group", false) }

        // The index the resolver reads, built from the model (VideoObjectIndex+Items)
        var inner = clip(video: facet)
        inner.startTime = 2; inner.duration = 5; inner.lane = 1
        var other = clip()                                    // an ordinary clip: not in the index
        other.lane = 0
        let g = SoundObject(id: UUID(), startTime: 10, duration: 20, lane: 3,
                            kind: .group(children: [inner, other], isExpanded: true))
        var outer = SoundObject(id: UUID(), startTime: 0, duration: 100, lane: 2,
                                kind: .group(children: [g], isExpanded: true))
        var rootPic = clip(video: facet); rootPic.lane = 5
        let idx = VideoObjectIndex(items: [outer, rootPic])
        check("the index holds the two pictures and nothing else", idx.entries.count == 2)
        let deep = idx.entries.first { $0.id == inner.id }
        check("a picture carries its ancestors, root first",
              deep?.ancestors.map(\.lane) == [2, 3] && deep?.ancestors.map(\.start) == [0, 10])
        check("a picture keeps its own window", deep?.start == 2 && deep?.duration == 5 && deep?.lane == 1)
        check("a picture at the root has no ancestors", idx.entries.first { $0.id == rootPic.id }?.ancestors.isEmpty == true)
        outer.isInfinite = true
        check("an infinite group is flagged as such in the index",
              VideoObjectIndex(items: [outer]).entries.first?.ancestors.first?.isInfinite == (outer.isInfiniteBus))

        // The fades travel from the model to the index: the picture's own, and each group's
        let bend = FadeCurve(shape: .convex, amount: 0.6)
        var fadedPic = clip(video: facet)
        fadedPic.fadeIn = 1.5; fadeOutSet(&fadedPic, 0.75); fadedPic.fadeInCurve = bend
        var fadedGroup = SoundObject(id: UUID(), startTime: 0, duration: 30, lane: 0,
                                     kind: .group(children: [fadedPic], isExpanded: true))
        fadedGroup.fadeIn = 3; fadedGroup.fadeOut = 2; fadedGroup.fadeOutCurve = FadeCurve(shape: .sCurve, amount: 1)
        let fx = VideoObjectIndex(items: [fadedGroup]).entries.first
        check("a picture's fades and curves reach the index",
              fx?.fadeIn == 1.5 && fx?.fadeOut == 0.75 && fx?.fadeInCurve == bend && fx?.fadeOutCurve == .linear)
        let gw = fx?.ancestors.first
        check("a group's fades and curves reach its window",
              gw?.fadeIn == 3 && gw?.fadeOut == 2 && gw?.fadeOutCurve == FadeCurve(shape: .sCurve, amount: 1)
              && gw?.fadeInCurve == .linear)
        // The index as the preview sees it while a fade is being dragged (the model untouched).
        let base = VideoObjectIndex(items: [fadedGroup])
        let dragged = base.previewing(id: fadedPic.id, fadeIn: 2.5, fadeInCurve: .linear)
        check("previewing: the picture's dragged fade replaces its own, the other side stays",
              dragged.entries.first?.fadeIn == 2.5 && dragged.entries.first?.fadeOut == 0.75
              && dragged.entries.first?.fadeInCurve == .linear)
        let draggedGroup = base.previewing(id: fadedGroup.id, fadeOut: 99)
        check("previewing: a group's fade lands on its window, bounded by its duration",
              draggedGroup.entries.first?.ancestors.first?.fadeOut == 30
              && draggedGroup.entries.first?.ancestors.first?.fadeIn == 3)
        check("previewing: an unknown id changes nothing, and the source index is a value",
              base.previewing(id: UUID(), fadeIn: 1) == base && base.entries.first?.fadeIn == 1.5)
        // SEVERAL objects in one pass (a fade dragged over a selection): every one shows, none erases another.
        var otherPic = clip(video: facet); otherPic.startTime = 40; otherPic.fadeOut = 0.5
        let two = VideoObjectIndex(items: [fadedGroup, otherPic])
        let both = two.previewing(fades: [fadedPic.id: VideoFadePatch(fadeIn: 2.5),
                                          otherPic.id: VideoFadePatch(fadeOut: 4, fadeOutCurve: bend)])
        let bothPic = both.entries.first(where: { $0.id == fadedPic.id }), bothOther = both.entries.first(where: { $0.id == otherPic.id })
        check("previewing(fades:): two objects at once, each keeps its own patch and the sides not named",
              bothPic?.fadeIn == 2.5 && bothPic?.fadeOut == 0.75 && bothOther?.fadeOut == 4
              && bothOther?.fadeOutCurve == bend && bothOther?.fadeIn == 0)
        let oneByOne = two.previewing(id: fadedPic.id, fadeIn: 2.5).previewing(id: otherPic.id, fadeOut: 4, fadeOutCurve: bend)
        check("previewing(fades:) = the same patches applied one after the other on the result", both == oneByOne)
        check("previewing(fades:) of nothing is the index itself", two.previewing(fades: [:]) == two)
        check("through the model, the picture's opacity is group fade x object fade",
              abs((VideoResolver.layer(of: fx!, at: 1.75)?.opacity ?? -1)
                  - (1.75 / 3) * bend.gain(0.5)) < 1e-12)

        // The index as the preview sees it while a CROSSFADE is being dragged or made: objects REPLACED by
        // their edited copies. It must be what `init(items:)` builds over the edited tree — never a second
        // arithmetic — whatever the object is: a picture, the group above it, a picture with its own loop.
        func editedTree(_ items: [SoundObject], _ edit: (inout SoundObject) -> Void, ids: Set<UUID>) -> [SoundObject] {
            items.map { o in
                var c = o
                if ids.contains(o.id) { edit(&c) }
                if case .group(let kids, let e) = c.kind { c.kind = .group(children: editedTree(kids, edit, ids: ids), isExpanded: e) }
                return c
            }
        }
        func flatten(_ items: [SoundObject]) -> [SoundObject] {
            items.flatMap { o -> [SoundObject] in
                if case .group(let kids, _) = o.kind { return [o] + flatten(kids) }
                return [o]
            }
        }
        var loopedPic = clip(video: facet)
        loopedPic.startTime = 3; loopedPic.duration = 6; loopedPic.lane = 1
        loopedPic.loopEnabled = true; loopedPic.loopRangeStart = 1; loopedPic.loopRangeEnd = 3
        var sidePic = clip(video: facet); sidePic.startTime = 12; sidePic.duration = 5; sidePic.lane = 0
        let pgrp = SoundObject(id: UUID(), startTime: 0, duration: 30, lane: 2,
                               kind: .group(children: [loopedPic, sidePic], isExpanded: true))
        var rootPic2 = clip(video: facet); rootPic2.startTime = 2; rootPic2.duration = 9; rootPic2.lane = 4
        let tree2 = [pgrp, rootPic2]
        let base2 = VideoObjectIndex(items: tree2)
        func edit(_ o: inout SoundObject) {
            o.startTime += 0.75; o.duration -= 1.25; o.fadeIn = 0.5; o.fadeOut = 1.5
            o.fadeInCurve = FadeCurve(shape: .convex, amount: 0.4); o.fadeOutCurve = FadeCurve(shape: .sCurve, amount: 0.8)
            if case .clip(let f, let off, let fd, let sp, let rev) = o.kind {
                o.kind = .clip(filePath: f, sourceOffset: off + 0.5, fileDuration: fd, speedRatio: sp * 1.25, isReversed: rev)
            }
        }
        func equivalent(_ label: String, ids: Set<UUID>) {
            let edited = editedTree(tree2, edit, ids: ids)
            let want = VideoObjectIndex(items: edited)
            let got = base2.previewing(replacing: flatten(edited).filter { ids.contains($0.id) })
            check("previewing(replacing:) = the index rebuilt over the edited tree: " + label, got == want)
            check("... and it changed something (the test is not vacuous): " + label, got != base2)
        }
        equivalent("a picture at the root", ids: [rootPic2.id])
        equivalent("a picture inside a group, with its own loop", ids: [loopedPic.id])
        equivalent("the group above the pictures", ids: [pgrp.id])
        equivalent("the picture, its sibling and the group together", ids: [pgrp.id, loopedPic.id, sidePic.id])
        check("previewing(replacing:) of nothing is the index itself", base2.previewing(replacing: []) == base2)
        check("previewing(replacing:) of an unknown object changes nothing", base2.previewing(replacing: [clip(video: facet)]) == base2)
        check("previewing(replacing:) of an ordinary clip (no picture) changes nothing", base2.previewing(replacing: [clip()]) == base2)
        check("touches: a picture, a group above a picture, and a stranger",
              base2.touches([loopedPic.id]) && base2.touches([pgrp.id]) && !base2.touches([UUID()]))
        // The listening state is KEPT: the copies know nothing of the stems nor of the solo.
        let stemP = UUID()
        var stemmed = tree2; stemmed[1].stemID = stemP
        let mutedSnap = AudibilitySnapshot(mutedStemIDs: [stemP])
        let mutedBase = VideoObjectIndex(items: stemmed, audibility: mutedSnap)
        let mutedEdited = editedTree(stemmed, edit, ids: [rootPic2.id])
        let previewed = mutedBase.previewing(replacing: flatten(mutedEdited).filter { $0.id == rootPic2.id })
        check("previewing(replacing:) keeps isMuted (a half muted by its stem stays muted while it is dragged)",
              previewed.entries.first { $0.id == rootPic2.id }?.isMuted == true
              && previewed == VideoObjectIndex(items: mutedEdited, audibility: mutedSnap))

        // Silence: the picture follows the SAME rule a sound does (`AudibilitySnapshot.isSilenced`) —
        // its mute, its stem's, a solo elsewhere — and so do the groups above it.
        let stem1 = UUID()
        var pic1 = clip(video: facet); pic1.stemID = stem1          // propagated from its group, as `assignStem` does
        var aud1 = clip(); aud1.stemID = stem1
        var grp1 = SoundObject(id: UUID(), startTime: 0, duration: 10, lane: 0,
                               kind: .group(children: [pic1, aud1], isExpanded: true))
        grp1.stemID = stem1
        let pic2 = clip(video: facet)
        let grp2 = SoundObject(id: UUID(), startTime: 20, duration: 10, lane: 1,
                               kind: .group(children: [pic2], isExpanded: true))
        func silence(_ items: [SoundObject], _ snap: AudibilitySnapshot) -> (p1: Bool, g1: Bool, p2: Bool) {
            let ix = VideoObjectIndex(items: items, audibility: snap)
            return (ix.entries.first { $0.id == pic1.id }?.isMuted == true,
                    ix.entries.first { $0.id == pic1.id }?.ancestors.first?.isMuted == true,
                    ix.entries.first { $0.id == pic2.id }?.isMuted == true)
        }
        let tree = [grp1, grp2]
        var r = silence(tree, AudibilitySnapshot())
        check("silence: nothing muted, nothing hidden", !r.p1 && !r.g1 && !r.p2)
        var mutedPic = grp1; if case .group(var kids, let e) = mutedPic.kind { kids[0].isMuted = true; mutedPic.kind = .group(children: kids, isExpanded: e) }
        r = silence([mutedPic, grp2], AudibilitySnapshot())
        check("silence: the picture's own mute hides it, not its group", r.p1 && !r.g1 && !r.p2)
        var mutedGrp = grp1; mutedGrp.isMuted = true
        r = silence([mutedGrp, grp2], AudibilitySnapshot())
        check("silence: a muted group is flagged (its pictures are hidden by the resolver)", r.g1 && !r.p2)
        r = silence(tree, AudibilitySnapshot(mutedStemIDs: [stem1]))
        check("silence: a muted STEM hides the picture and its group (the picture inherits the stem)",
              r.p1 && r.g1 && !r.p2)
        r = silence(tree, AudibilitySnapshot(mutedStemIDs: [stem1]))
        check("silence: a picture on the Main is never stem-muted", !r.p2)
        r = silence(tree, AudibilitySnapshot(soloRoots: [grp1.id], soloActive: true,
                                             soloAudible: [grp1.id, pic1.id, aud1.id]))
        check("silence: the solo of a group keeps its picture, hides the other group's",
              !r.p1 && !r.g1 && r.p2)
        r = silence(tree, AudibilitySnapshot(soloRoots: [aud1.id], soloActive: true,
                                             soloAudible: [aud1.id, grp1.id]))
        check("silence: the solo of the group's AUDIO child hides its picture (a non-soloed sibling), not the group",
              r.p1 && !r.g1 && r.p2)
        r = silence(tree, AudibilitySnapshot(soloRoots: [pic1.id], soloActive: true,
                                             soloAudible: [pic1.id, grp1.id]))
        check("silence: the solo of the picture itself shows it", !r.p1 && !r.g1 && r.p2)
        r = silence([mutedPic, grp2], AudibilitySnapshot(soloRoots: [pic1.id], soloActive: true,
                                                         soloAudible: [pic1.id, grp1.id]))
        check("silence: a direct solo lifts the picture's own mute", !r.p1)
        r = silence([mutedGrp, grp2], AudibilitySnapshot(soloRoots: [pic1.id], soloActive: true,
                                                         soloAudible: [pic1.id, grp1.id],
                                                         soloRootAncestors: [grp1.id]))
        check("silence: a direct solo below a muted group reopens the group's window", !r.g1 && !r.p1)

        // Format and notice
        check("session format is 57", SessionSchema.formatVersion == 57)
        check("the notice documents the `video` key",
              SessionSchema.note.contains { $0.hasPrefix("video (format 39)") }
              && SessionSchema.note.joined().contains("samples/video/"))
        check("the notice names the current format", SessionSchema.note[0].contains("format 57"))

        // Folders
        check("samples/video is a project audio sub-folder", ConsolidateFolders.audioSubfolders.contains("samples/video"))
        let folder = ConsolidateFolders.videoFolder(projectFolder: URL(fileURLWithPath: "/p/proj"))
        check("videoFolder path", folder.path == "/p/proj/samples/video")

        print("\n\(total - fails.count)/\(total) passed")
        if !fails.isEmpty {
            print("FAILURES:")
            for f in fails { print(" - \(f)") }
            exit(1)
        }
    }
}
