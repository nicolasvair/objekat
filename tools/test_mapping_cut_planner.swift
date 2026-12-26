// What a cut does to the mappings aimed at the object it cuts (docs/plan_midi_mapping.md, 2.17, increment 3b), asserted
// with no screen: who is concerned, the four answers (left / right / both / remove), the one-piece cut (the mapping follows
// the survivor), the plugin parameters that follow the CLONE the right piece carries (and the ones that cannot), and the
// replay of the effect forward and back — the part ⌘Z relies on, including a mapping the hand removed in between.
// Same model dependencies as `test_control_mapping_codable.swift`, plus the planner; run from `tools/`:
//
//     cd tools && swiftc -parse-as-library \
//         ../objekat/ControlMapping/MappingCutPlanner.swift \
//         ../objekat/ControlMapping/ControlMapping.swift \
//         ../objekat/ControlMapping/MappableAction.swift \
//         ../objekat/ControlMapping/ControlTargetLaw.swift \
//         ../objekat/SoundObject/SoundObject.swift \
//         ../objekat/SoundObject/MidiExpressions.swift ../objekat/SoundObject/MidiSequenceWindow.swift \
//         ../objekat/Shared/LoopRetrim.swift \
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
//         ../objekat/Shared/ClipEditZone.swift \
//         ../objekat/Shared/Compat/CompatPolicy.swift \
//         ../objekat/SoundObject/InputChains.swift \
//         ../objekat/Shared/LeftPanelLayout.swift \
//         ../objekat/SoundObject/ConsolidateDefinition.swift \
//         ../objekat/SoundObject/FadeCurve.swift \
//         ../objekat/SoundObject/ComposedName.swift \
//         ../objekat/SoundObject/FXLink.swift \
//         ../objekat/SoundObject/SendPosition.swift \
//         ../objekat/Shared/ObjekatPalette.swift \
//         ../objekat/Shared/ObjectColorChoice.swift \
//         ../objekat/Shared/Localization.swift \
//         ../objekat/SoundObject/GainStage.swift ../objekat/SoundObject/DrawnGain.swift \
//         ../objekat/SoundObject/LegacyGainMigration.swift \
//         ../objekat/EditViewModel/EditViewModel+Types.swift \
//         ../objekat/Export/ExportProjectPrefs.swift \
//         ../objekat/Export/ExportNameTemplate.swift \
//         ../objekat/Export/RegionExportNaming.swift \
//         ../objekat/EditViewModel/ProjectPaths.swift \
//         ../objekat/SoundObject/ConsolidateFolders.swift \
//         ../objekat/EditViewModel/SessionSchema.swift \
//         ../objekat/App/LaunchArguments.swift \
//         ../objekat/Shared/BridgeScope.swift \
//         ../objekat/Shared/ExtensionCanvasMemory.swift \
//         ../objekat/SoundObject/PluginIDUniqueness.swift \
//         test_mapping_cut_planner.swift \
//         -o /tmp/cutplan && /tmp/cutplan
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
enum MappingCutPlannerTest {
    static func main() {
        let dev = MidiDeviceRef(id: "midiin_1", name: "Twister")
        func cc(_ n: Int) -> ControlSource { .midiCC(device: dev, channel: 1, number: n) }

        let obj = UUID(), right = UUID(), other = UUID()
        let plugA = UUID(), plugAL = UUID(), plugAR = UUID()
        let aux = UUID()

        let vol = ControlMapping(source: cc(1), target: .param(objectID: obj, ref: .volume))
        let pan = ControlMapping(source: cc(2), target: .param(objectID: obj, ref: .pan), takeover: .jump, invert: true,
                                 minValue: -0.5, maxValue: 0.5, feedback: true)
        let mute = ControlMapping(source: .midiNote(device: dev, channel: 1, note: 36),
                                  target: .objectSwitch(objectID: obj, kind: .mute), mode: .toggle)
        let plug = ControlMapping(source: cc(3), target: .param(objectID: obj, ref: .plugin(pluginKey: plugA, paramID: "cutoff")))
        let send = ControlMapping(source: cc(4), target: .param(objectID: obj, ref: .send(auxID: aux)))
        let elsewhere = ControlMapping(source: cc(5), target: .param(objectID: other, ref: .volume))
        let act = ControlMapping(source: cc(6), target: .action(.transportPlayStop))
        let all = [vol, elsewhere, pan, mute, plug, act, send]

        // MARK: 1. Who is concerned

        do {
            let a = MappingCutPlanner.affected(all, objects: [obj])
            check("affected: the five mappings aimed at the object, in the list's order",
                  a.map(\.id) == [vol.id, pan.id, mute.id, plug.id, send.id])
            check("affected: an object nobody maps asks nothing",
                  !MappingCutPlanner.needsQuestion(all, bothSurvive: [UUID()]))
            check("affected: an action is never concerned", !MappingCutPlanner.affected(all, objects: [obj, other]).contains { $0.id == act.id })
            check("affected: two objects at once", MappingCutPlanner.affected(all, objects: [obj, other]).count == 6)
            check("needsQuestion: yes when one is aimed at the cut object", MappingCutPlanner.needsQuestion(all, bothSurvive: [obj]))
            check("needsQuestion: no mapping at all", !MappingCutPlanner.needsQuestion([], bothSurvive: [obj]))
        }

        // MARK: 2. Two pieces survive

        let split = MappingCutPieces(original: obj, right: right, leftRemap: [:], rightRemap: [plugA: plugAR])

        do {
            let e = MappingCutPlanner.plan(all, split: split, choice: .left)
            check("left: nothing changes (the left piece keeps the id)", e.isEmpty && e.unresolved.isEmpty)
            check("left: the list is untouched", e.applied(to: all, reverse: false) == all)
        }
        do {
            let e = MappingCutPlanner.plan(all, split: split, choice: .right)
            check("right: the five mappings are re-aimed", e.retargeted.count == 5 && e.added.isEmpty && e.removed.isEmpty)
            let out = e.applied(to: all, reverse: false)
            check("right: volume follows the new id", out.first { $0.id == vol.id }?.target == .param(objectID: right, ref: .volume))
            check("right: the mute switch follows", out.first { $0.id == mute.id }?.target == .objectSwitch(objectID: right, kind: .mute))
            check("right: the send follows with its aux", out.first { $0.id == send.id }?.target == .param(objectID: right, ref: .send(auxID: aux)))
            check("right: a plugin parameter follows the CLONE's id",
                  out.first { $0.id == plug.id }?.target == .param(objectID: right, ref: .plugin(pluginKey: plugAR, paramID: "cutoff")))
            check("right: another object's mapping and the action are untouched",
                  out.first { $0.id == elsewhere.id } == elsewhere && out.first { $0.id == act.id } == act)
            check("right: the settings of a mapping are kept", { let p = out.first { $0.id == pan.id }!
                return p.takeover == .jump && p.invert && p.minValue == -0.5 && p.maxValue == 0.5 && p.feedback && p.source == pan.source }())
            check("right: undo gives the list back exactly", e.applied(to: out, reverse: true) == all)
            check("right: nothing unresolved", e.unresolved.isEmpty)
        }
        do {
            let fresh = UUID()
            let e = MappingCutPlanner.plan(all, split: split, choice: .both, makeID: { fresh })
            check("both: one copy per affected mapping, none moved", e.added.count == 5 && e.retargeted.isEmpty && e.removed.isEmpty)
            var ids: [UUID] = []
            var n = 0
            let e2 = MappingCutPlanner.plan(all, split: split, choice: .both, makeID: { n += 1; let u = UUID(); ids.append(u); return u })
            check("both: each copy has its own id", Set(ids).count == 5 && n == 5 && e2.added.map(\.mapping.id) == ids)
            let out = e2.applied(to: all, reverse: false)
            check("both: the list grows by five", out.count == all.count + 5)
            let vi = out.firstIndex { $0.id == vol.id }!
            check("both: a copy sits right after its original", out[vi + 1].id == e2.added[0].mapping.id
                  && out[vi + 1].target == .param(objectID: right, ref: .volume))
            check("both: the original stays on the left piece", out[vi] == vol)
            check("both: the copy is independent (same source, same settings, another id)",
                  out[vi + 1].source == vol.source && out[vi + 1].id != vol.id)
            let pi = out.firstIndex { $0.id == pan.id }!
            let pc = out[pi + 1]
            check("both: the copy carries the original's options",
                  pc.takeover == .jump && pc.invert && pc.minValue == -0.5 && pc.maxValue == 0.5 && pc.feedback && pc.mode == pan.mode)
            check("both: the copy of a plugin parameter aims at the clone",
                  out.first { $0.target == .param(objectID: right, ref: .plugin(pluginKey: plugAR, paramID: "cutoff")) } != nil)
            check("both: undo removes the copies and nothing else", e2.applied(to: out, reverse: true) == all)
            _ = e; _ = fresh
        }
        do {
            let e = MappingCutPlanner.plan(all, split: split, choice: .remove)
            check("remove: the five go, the rest stays", e.removed.count == 5)
            let out = e.applied(to: all, reverse: false)
            check("remove: only the unrelated ones remain", out.map(\.id) == [elsewhere.id, act.id])
            check("remove: undo brings them back at their places", e.applied(to: out, reverse: true) == all)
        }

        // MARK: 3. Plugins that cannot follow

        do {
            let noClone = MappingCutPieces(original: obj, right: right, leftRemap: [:], rightRemap: [:])
            let e = MappingCutPlanner.plan(all, split: noClone, choice: .right)
            check("no counterpart: the plugin parameter stays on the left piece, reported unresolved",
                  e.unresolved == [plug.id] && e.retargeted.count == 4 && !e.retargeted.contains { $0.mapping == plug.id })
            let b = MappingCutPlanner.plan(all, split: noClone, choice: .both)
            check("no counterpart + both: no copy is invented for it", b.added.count == 4 && b.unresolved == [plug.id])
        }
        do {
            // A group's left piece is a clone too: staying left re-keys the plugin, whatever the answer.
            let g = MappingCutPieces(original: obj, right: right, leftRemap: [plugA: plugAL], rightRemap: [plugA: plugAR])
            let l = MappingCutPlanner.plan(all, split: g, choice: .left)
            check("group, left: only the plugin parameter is re-keyed, onto the left clone",
                  l.retargeted.count == 1 && l.retargeted[0].to == .param(objectID: obj, ref: .plugin(pluginKey: plugAL, paramID: "cutoff")))
            let b = MappingCutPlanner.plan(all, split: g, choice: .both)
            check("group, both: the original is re-keyed on the left and its copy aims at the right clone",
                  b.retargeted.count == 1 && b.added.count == 5)
            let out = b.applied(to: all, reverse: false)
            check("group, both: left and right clones are two different keys",
                  out.filter { if case .param(_, .plugin(let k, _)) = $0.target { return k == plugAL || k == plugAR }; return false }.count == 2)
            check("group, both: undo restores the original key", b.applied(to: out, reverse: true) == all)
        }

        // MARK: 4. One piece survives

        do {
            let keepLeft = MappingCutPlanner.plan(all, survivor: MappingCutSurvivor(original: obj, survivor: obj))
            check("keep left: nothing to do", keepLeft.isEmpty && keepLeft.unresolved.isEmpty)
            let keepLeftGroup = MappingCutPlanner.plan(all, survivor: MappingCutSurvivor(original: obj, survivor: obj, remap: [plugA: plugAL]))
            check("keep left on a group: its plugin parameter is re-keyed on the left clone",
                  keepLeftGroup.retargeted.count == 1)
            let keepRight = MappingCutPlanner.plan(all, survivor: MappingCutSurvivor(original: obj, survivor: right, remap: [plugA: plugAR]))
            check("keep right: all five follow the survivor, no question", keepRight.retargeted.count == 5 && keepRight.removed.isEmpty)
            let out = keepRight.applied(to: all, reverse: false)
            check("keep right: nothing is left on the removed original", MappingCutPlanner.affected(out, objects: [obj]).isEmpty)
            check("keep right: the plugin follows its clone",
                  out.first { $0.id == plug.id }?.target == .param(objectID: right, ref: .plugin(pluginKey: plugAR, paramID: "cutoff")))
            let lost = MappingCutPlanner.plan(all, survivor: MappingCutSurvivor(original: obj, survivor: right, remap: [:]))
            check("keep right, plugin without a counterpart: reported, the mapping is left alone",
                  lost.unresolved == [plug.id] && lost.retargeted.count == 4)
        }

        // MARK: 5. Replaying the effect (⌘Z and ⌘⇧Z)

        do {
            let e = MappingCutPlanner.plan(all, split: split, choice: .both)
            let forward = e.applied(to: all, reverse: false)
            check("replay: forward twice is idempotent", e.applied(to: forward, reverse: false) == forward)
            check("replay: back twice is idempotent", e.applied(to: e.applied(to: forward, reverse: true), reverse: true) == all)

            // The hand removed a mapping the cut had retargeted: undoing the cut must not resurrect it.
            let r = MappingCutPlanner.plan(all, split: split, choice: .right)
            var moved = r.applied(to: all, reverse: false)
            moved.removeAll { $0.id == vol.id }
            let back = r.applied(to: moved, reverse: true)
            check("replay: a mapping the hand removed since stays removed", !back.contains { $0.id == vol.id } && back.count == all.count - 1)
            // The hand added one since: it is left alone.
            var plus = e.applied(to: all, reverse: false)
            let mine = ControlMapping(source: cc(9), target: .param(objectID: right, ref: .volume))
            plus.append(mine)
            check("replay: a mapping added since survives the undo", e.applied(to: plus, reverse: true).contains { $0.id == mine.id })
            // Removal then a hand-added mapping: the restored one comes back at its index.
            let rm = MappingCutPlanner.plan(all, split: split, choice: .remove)
            var after = rm.applied(to: all, reverse: false)
            after.append(mine)
            let restored = rm.applied(to: after, reverse: true)
            check("replay: restoring removed mappings keeps the one added since", restored.contains { $0.id == mine.id } && restored.count == all.count + 1)
            check("replay: restored mappings are back at their indices", restored.prefix(all.count).map(\.id) == all.map(\.id))
        }
        do {
            // What a hand does to one mapping: made, changed, removed.
            let mine = ControlMapping(source: cc(9), target: .param(objectID: right, ref: .volume))
            let made = MappingCutEffect(added: [.init(mapping: mine, after: nil)])
            check("hand: a mapping made goes at the end, and back", made.applied(to: all, reverse: false) == all + [mine]
                  && made.applied(to: all + [mine], reverse: true) == all)
            var next = vol; next.invert = true
            let change = MappingCutEffect(changed: [.init(before: vol, after: next)])
            let out = change.applied(to: all, reverse: false)
            check("hand: a change is laid in place, and taken back", out.first { $0.id == vol.id } == next
                  && out.map(\.id) == all.map(\.id) && change.applied(to: out, reverse: true) == all)
            check("hand: an effect names what it touched", change.touched == [vol.id] && made.touched == [mine.id] && !change.isEmpty)
        }
        do {
            // Two effects of one gesture (a multi-object cut) replay in order and back.
            let obj2 = UUID(), right2 = UUID()
            let m2 = ControlMapping(source: cc(11), target: .param(objectID: obj2, ref: .volume))
            let list = all + [m2]
            let e1 = MappingCutPlanner.plan(list, split: split, choice: .right)
            let e2 = MappingCutPlanner.plan(list, split: MappingCutPieces(original: obj2, right: right2), choice: .right)
            let effects = [e1, e2]
            let fwd = effects.applied(to: list, reverse: false)
            check("gesture: both objects' mappings moved", fwd.first { $0.id == m2.id }?.target == .param(objectID: right2, ref: .volume)
                  && fwd.first { $0.id == vol.id }?.target == .param(objectID: right, ref: .volume))
            check("gesture: undo of the whole gesture", effects.applied(to: fwd, reverse: true) == list)
            var merged = e1; merged.merge(e2)
            check("gesture: merge keeps both", merged.retargeted.count == e1.retargeted.count + e2.retargeted.count
                  && merged.applied(to: list, reverse: false) == fwd)
        }

        // MARK: 6. Policy names

        do {
            check("policy: ask", MappingCutPolicy(name: "ask") == .ask)
            check("policy: the four answers", MappingCutChoice.allCases.allSatisfy { MappingCutPolicy(name: $0.rawValue) == .fixed($0) })
            check("policy: an unknown word is refused", MappingCutPolicy(name: "both_ways") == nil)
            check("policy: names round trip", (["ask"] + MappingCutChoice.allCases.map(\.rawValue)).allSatisfy { MappingCutPolicy(name: $0)?.name == $0 })
        }

        print("\n\(total - fails.count)/\(total) assertions pass")
        if !fails.isEmpty { print("FAILED: \(fails)"); exit(1) }
    }
}
