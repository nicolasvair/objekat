// Q-U6: what becomes of the sends that tap inside a chain when it is baked (SendBakePolicy, PURE).
//
//     cd tools && swiftc -parse-as-library \
//         ../objekat/SoundObject/SoundObject.swift \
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
//         ../objekat/EditViewModel/SessionSchema.swift \
//         ../objekat/App/LaunchArguments.swift \
//         ../objekat/Shared/BridgeScope.swift \
//         ../objekat/Shared/ExtensionCanvasMemory.swift \
//         ../objekat/Shared/SendBakePolicy.swift \
//         ../objekat/Shared/LoopRetrim.swift \
//         ../objekat/SoundObject/MidiExpressions.swift ../objekat/SoundObject/MidiSequenceWindow.swift \
//         ../objekat/Shared/ClipEditZone.swift \
//         ../objekat/Shared/Compat/CompatPolicy.swift \
//         ../objekat/Export/ExportProjectPrefs.swift \
//         ../objekat/SoundObject/InputChains.swift \
//         ../objekat/Shared/LeftPanelLayout.swift \
//         ../objekat/ControlMapping/MappingCutPlanner.swift \
//         ../objekat/Export/ExportNameTemplate.swift \
//         ../objekat/EditViewModel/ProjectPaths.swift \
//         ../objekat/Export/RegionExportNaming.swift \
//         ../objekat/SoundObject/ConsolidateFolders.swift \
//         ../objekat/Shared/VideoTimeMap.swift ../objekat/Shared/VideoTransform.swift \
//         ../objekat/SoundObject/SoundObject+Speed.swift \
//         ../objekat/Video/VideoEffectChain.swift \
//         ../objekat/SoundObject/SpeedWarp.swift \
//         ../objekat/ControlMapping/CustomScriptBinding.swift \
//         ../objekat/Shared/EditorWindowLock.swift \
//         ../objekat/Shared/VideoCurves.swift \
//         ../objekat/Shared/VideoHydra.swift \
//         ../objekat/Shared/WaveformShaping.swift ../objekat/SoundObject/DrawnGain.swift \
//         ../objekat/Inspector/Synoptic/SynopticBranchRun.swift \
//         ../objekat/Shared/SeriesLocation.swift \
//         ../objekat/ControlMapping/OSCSettings.swift \
//         test_send_bake_policy.swift \
//         -o /tmp/test_send_bake_policy && /tmp/test_send_bake_policy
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
enum SendBakePolicyTest {
    static func main() {
        func plugin(_ name: String) -> ObjectPlugin {
            ObjectPlugin(id: UUID(), name: name, manufacturer: "Objekat", identifier: name,
                         formatName: "TracktionInternal")
        }
        func clip(plugins: [ObjectPlugin], sends: [AuxSend],
                  automation: [AutomationLane] = []) -> SoundObject {
            var o = SoundObject(id: UUID(), startTime: 0, duration: 4, lane: 0, plugins: plugins, sends: sends,
                                kind: .clip(filePath: "a.wav", sourceOffset: 0, fileDuration: 4,
                                            speedRatio: 1, isReversed: false))
            o.automation = automation
            return o
        }
        let auxA = UUID(), auxB = UUID(), auxC = UUID(), auxD = UUID()
        let g1 = plugin("G1"), g2 = plugin("G2")

        // A: post (default), B: input, C: chain(1), D: pre-fader
        var o = clip(plugins: [g1, g2],
                     sends: [AuxSend(auxID: auxA, levelDb: -3), AuxSend(auxID: auxB, levelDb: -6),
                             AuxSend(auxID: auxC, levelDb: -9), AuxSend(auxID: auxD, levelDb: -12)],
                     automation: [AutomationLane(param: .send(auxID: auxB)), AutomationLane(param: .send(auxID: auxC)),
                                  AutomationLane(param: .send(auxID: auxD))])
        o = o.settingSendPosition(auxID: auxB, .input)
             .settingSendPosition(auxID: auxC, .chain(1))
             .settingSendPosition(auxID: auxD, .preFader)

        let c = SendBakePolicy.concerned(in: o)
        check("concerned: every send but the post-fader one",
              Set(c.map(\.auxID)) == [auxB, auxC, auxD] && c.count == 3 && !c.contains(where: \.isLost), "\(c)")
        check("concerned: positions are reported", c.first(where: { $0.auxID == auxB })?.position == .input
              && c.first(where: { $0.auxID == auxC })?.position == .chain(1))
        check("isConcerned names the four positions",
              SendBakePolicy.isConcerned(.input) && SendBakePolicy.isConcerned(.chain(0))
              && SendBakePolicy.isConcerned(.preFader) && !SendBakePolicy.isConcerned(.postFader))

        // refuse
        check("refuse changes nothing", SendBakePolicy.resolve(o, choice: .refuse) == o)

        // fold
        let f = SendBakePolicy.resolve(o, choice: .fold)
        check("fold: the input send is post-fader", f.sendPosition(auxID: auxB) == .postFader)
        check("fold: the chain send is post-fader and its marker is gone",
              f.sendPosition(auxID: auxC) == .postFader && ObjectPlugin.topLevelSendMarkers(in: f.plugins).isEmpty)
        check("fold: the plugins are the real ones, in order", f.plugins.map(\.id) == [g1.id, g2.id])
        check("fold: levels are kept", f.sends.map(\.levelDb) == [-3, -6, -9, -12])
        check("fold: the pre-fader send is post-fader", f.sendPosition(auxID: auxD) == .postFader)
        check("fold: the curves are kept", f.automation.count == 3)
        check("fold: nothing left that is concerned", SendBakePolicy.concerned(in: f).isEmpty)
        check("fold is idempotent", SendBakePolicy.resolve(f, choice: .fold) == f)
        check("fold leaves a clean audit", SendMarkerAudit.violations(items: [f], stems: []).isEmpty)

        // remove
        let r = SendBakePolicy.resolve(o, choice: .remove)
        check("remove: the concerned sends are gone, the others stay",
              r.sends.map(\.auxID) == [auxA], "\(r.sends.map(\.auxID))")
        check("remove: no marker is left", ObjectPlugin.topLevelSendMarkers(in: r.plugins).isEmpty)
        check("remove: the curves aimed at them go",
              r.automation.isEmpty, "\(r.automation.map(\.param))")
        check("remove leaves a clean audit", SendMarkerAudit.violations(items: [r], stems: []).isEmpty)
        check("remove is idempotent", SendBakePolicy.resolve(r, choice: .remove) == r)

        // nothing concerned: every choice is the identity
        let plain = clip(plugins: [g1], sends: [AuxSend(auxID: auxA)])
        check("nothing concerned: fold and remove are the identity",
              SendBakePolicy.resolve(plain, choice: .fold) == plain && SendBakePolicy.resolve(plain, choice: .remove) == plain)

        // an aux never sends: nothing to ask
        let aux = SoundObject(id: UUID(), startTime: 0, duration: 4, lane: 1, plugins: [], sends: [AuxSend(auxID: auxA)],
                              kind: .aux)
        check("an aux has no concerned send", SendBakePolicy.concerned(in: aux).isEmpty)

        // a group: its own sends, and what its children send outside it (lost, whatever their position)
        let child = clip(plugins: [g1], sends: [AuxSend(auxID: auxA)]).settingSendPosition(auxID: auxA, .input)
        let post = clip(plugins: [], sends: [AuxSend(auxID: auxC)])
        let innerAux = SoundObject(id: auxC, startTime: 0, duration: 4, lane: 1, plugins: [], sends: [AuxSend(auxID: auxD)], kind: .aux)
        let sub = SoundObject(id: UUID(), startTime: 0, duration: 4, lane: 0, sends: [AuxSend(auxID: auxA)], kind: .group(children: [post], isExpanded: false))
        var grp = SoundObject(id: UUID(), startTime: 0, duration: 4, lane: 0,
                              kind: .group(children: [child, sub, innerAux], isExpanded: false))
        grp.sends = [AuxSend(auxID: auxB)]
        let gone = SendBakePolicy.concerned(in: grp)
        check("a group: the sends that leave it are lost, at any depth, an aux's too; the one towards its own aux is not",
              gone.map(\.objectID) == [child.id, sub.id, auxC] && gone.map(\.auxID) == [auxA, auxA, auxD] && gone.allSatisfy(\.isLost), "\(gone)")
        check("a group with only lost sends: no choice rewrites it", SendBakePolicy.resolve(grp, choice: .remove) == grp)
        grp = grp.settingSendPosition(auxID: auxB, .input)
        check("a group: its own input send is concerned", SendBakePolicy.concerned(in: grp).filter { !$0.isLost }.map(\.auxID) == [auxB])
        let rg = SendBakePolicy.resolve(grp, choice: .fold)
        if case .group(let kids, _) = rg.kind {
            check("a group: folding leaves the children alone", kids == [child, sub, innerAux])
        } else { check("a group stays a group", false) }

        var inst = o
        inst.consolidateID = UUID()
        check("a placement that is already an instance is not baked: nothing is concerned", SendBakePolicy.concerned(in: inst).isEmpty)

        check("the choices carry the API's names",
              SendBakePolicy.Choice.allCases.map(\.rawValue) == ["refuse", "fold", "remove"])

        // The plugins ON a send (INC 3)
        do {
            let lp = plugin("lp"), sat = plugin("sat")
            func lane(_ p: ParamRef) -> AutomationLane { AutomationLane(param: p, points: [AutomationPoint(t: 0, v: 1)]) }
            let src = clip(plugins: [g1, g2], sends: [AuxSend(auxID: auxB, levelDb: -6, plugins: [lp, sat])],
                           automation: [lane(.plugin(pluginKey: sat.id, paramID: "p")), lane(.send(auxID: auxB)),
                                        lane(.plugin(pluginKey: g1.id, paramID: "p"))])
                .settingSendPosition(auxID: auxB, .chain(1))
            check("a chain send WITH plugins is concerned like any other", SendBakePolicy.concerned(in: src).map(\.auxID) == [auxB])
            let folded = SendBakePolicy.resolve(src, choice: .fold)
            check("fold: the send goes post-fader and KEEPS its plugins",
                  folded.sendPosition(auxID: auxB) == .postFader && folded.sends[0].plugins == [lp, sat])
            check("fold: every lane stays (the send's plugins live on)", folded.automation == src.automation)
            let removed = SendBakePolicy.resolve(src, choice: .remove)
            check("remove: the send goes with its plugins, their lanes and its level's lane",
                  removed.sends.isEmpty && !ObjectPlugin.containsSendMarker(in: removed.plugins, where: { _ in true })
                  && removed.automation.map(\.param) == [.plugin(pluginKey: g1.id, paramID: "p")])
            check("refuse: nothing changes", SendBakePolicy.resolve(src, choice: .refuse) == src)
            let pre = clip(plugins: [g1], sends: [AuxSend(auxID: auxD, plugins: [lp])]).settingSendPosition(auxID: auxD, .preFader)
            check("a pre-fader send WITH plugins folds with them",
                  SendBakePolicy.resolve(pre, choice: .fold).sends[0].plugins == [lp] && SendBakePolicy.resolve(pre, choice: .fold).sendPosition(auxID: auxD) == .postFader)
            let post = clip(plugins: [g1], sends: [AuxSend(auxID: auxA, plugins: [lp])])
            check("a post-fader send with plugins: not concerned",
                  SendBakePolicy.concerned(in: post).isEmpty)
        }

        print("\n\(total - fails.count)/\(total) passed")
        if !fails.isEmpty { print("FAILED: \(fails)"); exit(1) }
    }
}
