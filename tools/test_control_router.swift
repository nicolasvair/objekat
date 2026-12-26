// The control ROUTER, the ACTIVITY INDEX and the UNDO COALESCER (docs/plan_midi_mapping.md, increment 3), asserted with
// no screen: the transformation (linear laws, invert, min > max), the takeover (jump, Value Scaling, the absorbed first
// message, the ends meeting exactly), the button rule (derived, thresholded at 64, rising edge, toggle, momentary and its
// release that outlives the activity, actions), what « active » means under a head (windows, nested groups, the fold of a
// looping group, infinite buses, a muted object, an id the index does not know), the walk that fills the index from the
// real `SoundObject`, and the 0.5 s gesture of a knob's undo — then (increment 7) the EXPERT settings the window writes: the
// travel shown normalised (`min > max` is a ticked Invert), the ends held in the limits, the defaults left out, the modes a
// pair offers, and the router reading all of it the way it reads the straight form. Pure: no model but the types, no engine,
// no clock.
//
// The Swift files are the model's (the list of `test_control_mapping_codable.swift`) plus the five of increment 3; from the
// repository root:
//
//     cd tools && swiftc -parse-as-library \
//         ../objekat/ControlMapping/ControlMapping.swift \
//         ../objekat/ControlMapping/MappableAction.swift \
//         ../objekat/ControlMapping/ControlTargetLaw.swift \
//         ../objekat/SoundObject/SoundObject.swift \
//         ../objekat/Shared/EditorWindowLock.swift ../objekat/ControlMapping/CustomScriptBinding.swift \
//         ../objekat/SoundObject/SoundObject+Speed.swift ../objekat/SoundObject/SpeedWarp.swift \
//         ../objekat/Inspector/Synoptic/SynopticBranchRun.swift ../objekat/Video/VideoEffectChain.swift ../objekat/Shared/SeriesLocation.swift \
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
//         ../objekat/SoundObject/GainStage.swift \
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
//         ../objekat/Shared/VideoHydra.swift ../objekat/Shared/VideoCurves.swift ../objekat/Shared/VideoTimeMap.swift ../objekat/Shared/VideoTransform.swift \
//         ../objekat/Shared/WaveformShaping.swift ../objekat/SoundObject/DrawnGain.swift \
//         ../objekat/ControlMapping/ControlEvent.swift \
//         ../objekat/ControlMapping/ControlExpert.swift \
//         ../objekat/ControlMapping/MappingCutPlanner.swift \
//         ../objekat/ControlMapping/ControlRouter.swift \
//         ../objekat/ControlMapping/ControlActivityIndex.swift \
//         ../objekat/ControlMapping/ControlActivityIndex+Items.swift \
//         ../objekat/ControlMapping/ControlUndoCoalescer.swift \
//         test_control_router.swift \
//         -o /tmp/ctlrouter && /tmp/ctlrouter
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

func near(_ a: Float?, _ b: Float, _ tol: Float = 1e-4) -> Bool {
    guard let a else { return false }
    return abs(a - b) <= tol
}

typealias Router = ControlRouter

/// What the project would answer: which targets are active and what each is worth now. Applying a write puts the value
/// where the setter would, so a sequence of events can be played.
final class World {
    var active = Set<ControlTarget>()
    var units: [ControlTarget: Float] = [:]
    var env: Router.Environment {
        .init(isActive: { self.active.contains($0) }, currentUnits: { self.units[$0] })
    }
    func apply(_ writes: [Router.Write]) {
        for w in writes {
            switch w.value {
            case .units(let v): units[w.target] = v
            case .flag(let on): units[w.target] = on ? 1 : 0
            case .trigger:      break
            }
        }
    }
}

let dev = MidiDeviceRef(id: "dev1", name: "Twister")
let other = MidiDeviceRef(id: "dev2", name: "Other")

func key(_ s: ControlSource) -> Router.Key { Router.key(of: s, device: { $0.id }) ?? .key(keyCode: 0, modifiers: []) }
func ccSrc(_ n: Int = 20, ch: Int = 1, d: MidiDeviceRef = dev) -> ControlSource { .midiCC(device: d, channel: ch, number: n) }
func noteSrc(_ n: Int = 60) -> ControlSource { .midiNote(device: dev, channel: 1, note: n) }
func cc(_ v: Float, _ n: Int = 20) -> ControlEvent { ControlEvent(source: ccSrc(n), payload: .value(v), timestamp: 0) }
func on(_ n: Int = 60) -> ControlEvent { ControlEvent(source: noteSrc(n), payload: .press(velocity: 1), timestamp: 0) }
func off(_ n: Int = 60) -> ControlEvent { ControlEvent(source: noteSrc(n), payload: .release, timestamp: 0) }

@discardableResult
func play(_ r: inout Router, _ e: ControlEvent, _ ms: [ControlMapping], _ w: World) -> [Router.Write] {
    let writes = r.route(e, key: key(e.source), mappings: ms, env: w.env)
    w.apply(writes)
    return writes
}

func unitsOf(_ ws: [Router.Write], _ i: Int = 0) -> Float? {
    guard i < ws.count, case .units(let v) = ws[i].value else { return nil }
    return v
}
func flagOf(_ ws: [Router.Write], _ i: Int = 0) -> Bool? {
    guard i < ws.count, case .flag(let b) = ws[i].value else { return nil }
    return b
}

@main
enum ControlRouterTest {
    static func main() {

        let stem = UUID(), plug = UUID(), obj = UUID(), obj2 = UUID(), aux = UUID()
        // A plugin parameter of a bus: its law is 0…1, which keeps the arithmetic readable.
        let tp = ControlTarget.stemPlugin(stemID: stem, pluginKey: plug, paramID: "p")
        let tp2 = ControlTarget.stemPlugin(stemID: stem, pluginKey: plug, paramID: "q")
        let vol = ControlTarget.param(objectID: obj, ref: .volume)
        let pan = ControlTarget.param(objectID: obj, ref: .pan)
        let snd = ControlTarget.param(objectID: obj, ref: .send(auxID: aux))
        let mute = ControlTarget.objectSwitch(objectID: obj, kind: .mute)
        let playStop = ControlTarget.action(.transportPlayStop)

        func mapping(_ t: ControlTarget, mode: ControlMapping.Mode? = nil,
                     takeover: ControlMapping.Takeover = .scaled, invert: Bool = false,
                     min: Float? = nil, max: Float? = nil) -> ControlMapping {
            mapping(ccSrc(), t, mode: mode, takeover: takeover, invert: invert, min: min, max: max)
        }
        func mapping(_ s: ControlSource, _ t: ControlTarget, mode: ControlMapping.Mode? = nil,
                     takeover: ControlMapping.Takeover = .scaled, invert: Bool = false,
                     min: Float? = nil, max: Float? = nil) -> ControlMapping {
            ControlMapping(source: s, target: t,
                           mode: mode ?? ControlMapping.defaultMode(source: s, target: t),
                           takeover: takeover, invert: invert, minValue: min, maxValue: max)
        }

        // MARK: 1. Transformation — linear in the target's units

        do {
            var r = Router(); let w = World()
            let m = mapping(tp, takeover: .jump)
            w.active = [tp]; w.units[tp] = 0.9
            check("transform: the first message of a source is absorbed — nothing written, its position kept",
                  play(&r, cc(0.5), [m], w).isEmpty && near(r.lastValue[key(ccSrc())], 0.5))
            check("transform: jump lays the controller's value (plugin 0…1)", near(unitsOf(play(&r, cc(0.25), [m], w)), 0.25))
            check("transform: the end of the travel is exact", near(unitsOf(play(&r, cc(1), [m], w)), 1, 0))
            check("transform: and the other end", near(unitsOf(play(&r, cc(0), [m], w)), 0, 0))
        }
        do {
            var r = Router(); let w = World()
            let m = mapping(vol, takeover: .jump)
            w.active = [vol]; w.units[vol] = -10
            play(&r, cc(0.5), [m], w)
            check("law: a volume runs −96…0 dB by default (the middle is −48)", near(unitsOf(play(&r, cc(0.5), [m], w)), -48))
            check("law: the top is 0 dB", near(unitsOf(play(&r, cc(1), [m], w)), 0, 0))
        }
        do {
            var r = Router(); let w = World()
            let m = mapping(snd, takeover: .jump)
            w.active = [snd]; play(&r, cc(0.5), [m], w)
            check("law: a send runs sendMinDb…0 dB (the middle is −30)", near(unitsOf(play(&r, cc(0.5), [m], w)), -30))
        }
        do {
            var r = Router(); let w = World()
            let m = mapping(pan, takeover: .jump)
            w.active = [pan]; play(&r, cc(0.5), [m], w)
            check("law: a pan runs −1…1", near(unitsOf(play(&r, cc(0.25), [m], w)), -0.5))
        }
        do {
            var r = Router(); let w = World()
            let m = mapping(vol, takeover: .jump, min: -20, max: 0)
            w.active = [vol]; play(&r, cc(0), [m], w)
            check("law: the mapping's own ends win (−20…0: the middle is −10)", near(unitsOf(play(&r, cc(0.5), [m], w)), -10))
        }
        do {
            var r = Router(); let w = World()
            let m = mapping(tp, takeover: .jump, min: 1, max: 0)
            w.active = [tp]; play(&r, cc(0), [m], w)
            check("law: min > max runs the travel backwards", near(unitsOf(play(&r, cc(0.25), [m], w)), 0.75))
        }
        do {
            var r = Router(); let w = World()
            let m = mapping(tp, takeover: .jump, invert: true)
            w.active = [tp]; play(&r, cc(0), [m], w)
            check("invert: a controller at 0.25 lays 0.75", near(unitsOf(play(&r, cc(0.25), [m], w)), 0.75))
        }

        // MARK: 2. Takeover — Value Scaling

        do {
            var r = Router(); let w = World()
            let m = mapping(tp)   // scaled by default
            w.active = [tp]; w.units[tp] = 0.2
            check("scaled: the first message is absorbed too", play(&r, cc(0.5), [m], w).isEmpty)
            let up = unitsOf(play(&r, cc(0.6), [m], w))
            check("scaled up: p' = p + (c1−c0)(1−p)/(1−c0) = 0.36", near(up, 0.36), "\(String(describing: up))")
            let down = unitsOf(play(&r, cc(0.4), [m], w))
            check("scaled down: p' = p − (c0−c1)p/c0 = 0.24", near(down, 0.24), "\(String(describing: down))")
            check("scaled: the controller at 1 brings the target to EXACTLY 1", near(unitsOf(play(&r, cc(1), [m], w)), 1, 0))
            check("scaled: …and the controller at 0 to EXACTLY 0", near(unitsOf(play(&r, cc(0), [m], w)), 0, 0))
            check("scaled: reaching the end synchronises", r.synced[m.id] == true)
        }
        do {
            var r = Router(); let w = World()
            let m = mapping(tp)
            w.active = [tp]; w.units[tp] = 0.2
            play(&r, cc(0.5), [m], w)
            play(&r, cc(0.6), [m], w)
            check("scaled: away from the controller it is not synchronised", r.synced[m.id] == false)
        }
        do {
            var r = Router(); let w = World()
            let m = mapping(tp)
            w.active = [tp]; w.units[tp] = 0.7
            play(&r, cc(0.7), [m], w)
            check("scaled: already together, it simply follows", near(unitsOf(play(&r, cc(0.75), [m], w)), 0.75))
            check("scaled: and says so", r.synced[m.id] == true)
            w.units[tp] = 0.752   // one hair off: inside half a step of a 7-bit controller
            check("scaled: within half a controller step counts as together",
                  near(unitsOf(play(&r, cc(0.8), [m], w)), 0.8))
        }
        do {
            var r = Router(); let w = World()
            let m = mapping(tp, invert: true)
            w.active = [tp]; w.units[tp] = 0.2   // the controller at 0.5 would stand for 0.5 once inverted
            play(&r, cc(0.5), [m], w)
            // c 0.5 → 0.6 is n 0.5 → 0.4 : down, p' = p − (0.5−0.4)·p/0.5 = 0.16
            check("scaled + invert: the mirror image (0.16)", near(unitsOf(play(&r, cc(0.6), [m], w)), 0.16))
        }
        do {
            var r = Router(); let w = World()
            let m = mapping(tp)
            w.active = [tp]    // the target's value is unknown
            play(&r, cc(0.5), [m], w)
            check("scaled: an unknown current value falls back on a jump", near(unitsOf(play(&r, cc(0.3), [m], w)), 0.3))
        }
        do {
            // Inactive: the knob's position is kept, the target is not touched; later it is NOT « the first ».
            var r = Router(); let w = World()
            let m = mapping(tp, takeover: .jump)
            w.units[tp] = 0.5
            check("inactive: nothing is written", play(&r, cc(0.3), [m], w).isEmpty && play(&r, cc(0.4), [m], w).isEmpty)
            check("inactive: the controller's position is still followed", near(r.lastValue[key(ccSrc())], 0.4))
            w.active = [tp]
            check("inactive then active: the next message acts at once (not absorbed)",
                  near(unitsOf(play(&r, cc(0.45), [m], w)), 0.45))
        }

        // MARK: 3. One event, several targets

        do {
            var r = Router(); let w = World()
            let a = mapping(tp), b = mapping(tp2, takeover: .jump)
            w.active = [tp, tp2]; w.units[tp] = 0.2; w.units[tp2] = 0.9
            play(&r, cc(0.5), [a, b], w)
            let ws = play(&r, cc(0.6), [a, b], w)
            check("several: two active targets both move, in the project's order",
                  ws.count == 2 && ws[0].mappingID == a.id && ws[1].mappingID == b.id)
            check("several: each with its own takeover (scaled 0.36, jump 0.6)",
                  near(unitsOf(ws, 0), 0.36) && near(unitsOf(ws, 1), 0.6))
            w.active = [tp2]
            check("several: only the ACTIVE ones move", play(&r, cc(0.7), [a, b], w).count == 1)
        }
        do {
            var r = Router(); let w = World()
            let a = mapping(ccSrc(20), tp, takeover: .jump), b = mapping(ccSrc(21), tp2, takeover: .jump)
            w.active = [tp, tp2]
            play(&r, cc(0.5, 20), [a], w); play(&r, cc(0.5, 21), [b], w)
            let ws = play(&r, cc(0.8, 20), [a], w)
            check("sources are independent: another CC's knob is left alone", ws.count == 1 && w.units[tp2] == nil)
            check("sources are independent: each remembers its own position",
                  near(r.lastValue[key(ccSrc(20))], 0.8) && near(r.lastValue[key(ccSrc(21))], 0.5))
        }

        // MARK: 4. The button rule (2.6)

        do {
            check("button: a CC on a parameter, continuous, is not one", !Router.isButton(mapping(tp)))
            check("button: a CC on a parameter in toggle is", Router.isButton(mapping(tp, mode: .toggle)))
            check("button: a CC on a parameter in momentary is", Router.isButton(mapping(tp, mode: .momentary)))
            check("button: a CC on a switch is, whatever the file says",
                  Router.isButton(ControlMapping(source: ccSrc(), target: mute, mode: .continuous)))
            check("button: a CC on an action is", Router.isButton(mapping(playStop)))
            check("button: a note on a parameter is, even when the file says continuous",
                  Router.isButton(ControlMapping(source: noteSrc(), target: tp, mode: .continuous)))
            check("button: a key is",
                  Router.isButton(ControlMapping(source: .key(KeyChord(keyCode: 49)), target: tp, mode: .continuous)))
            check("pressed: 63/127 is not, 64/127 is",
                  !Router.pressed(cc(63.0 / 127)) && Router.pressed(cc(64.0 / 127)))
            check("pressed: a note-on is, a note-off is not", Router.pressed(on()) && !Router.pressed(off()))
        }
        do {
            // A mute on a CC (the Twister's push-button): toggles on the rising edge, never absorbed.
            var r = Router(); let w = World()
            let m = mapping(mute)
            w.active = [mute]; w.units[mute] = 0
            check("toggle(mute): a first message below the threshold writes nothing (and is not « absorbed »)",
                  play(&r, cc(0), [m], w).isEmpty)
            check("toggle(mute): the rising edge mutes", flagOf(play(&r, cc(1), [m], w)) == true)
            check("toggle(mute): held — no second write", play(&r, cc(1), [m], w).isEmpty && play(&r, cc(0.9), [m], w).isEmpty)
            check("toggle(mute): released — nothing", play(&r, cc(0), [m], w).isEmpty)
            check("toggle(mute): the next rising edge un-mutes", flagOf(play(&r, cc(1), [m], w)) == false)
            check("toggle(mute): the write is not a release, and is a button's",
                  w.units[mute] == 0 && !r.engaged.contains(m.id))
        }
        do {
            // A button pressed for the first time must act: no absorption.
            var r = Router(); let w = World()
            let m = mapping(noteSrc(), mute)
            w.active = [mute]; w.units[mute] = 0
            let ws = play(&r, on(), [m], w)
            check("button: the very first press acts", flagOf(ws) == true && ws[0].isButton && !ws[0].isRelease)
            check("button: the note-off does nothing in toggle", play(&r, off(), [m], w).isEmpty)
        }
        do {
            // A toggle on a continuous target alternates between max and min.
            var r = Router(); let w = World()
            let m = mapping(noteSrc(), tp, mode: .toggle, min: 0.2, max: 0.8)
            w.active = [tp]; w.units[tp] = 0.3
            check("toggle(continuous): from the low half it goes to max", near(unitsOf(play(&r, on(), [m], w)), 0.8))
            play(&r, off(), [m], w)
            check("toggle(continuous): then to min", near(unitsOf(play(&r, on(), [m], w)), 0.2))
            play(&r, off(), [m], w)
            check("toggle(continuous): and back to max", near(unitsOf(play(&r, on(), [m], w)), 0.8))
        }
        do {
            // Where the value is unknown, the toggle alternates by its own memory.
            var r = Router(); let w = World()
            let m = mapping(noteSrc(), tp, mode: .toggle)
            w.active = [tp]
            let first = unitsOf(play(&r, on(), [m], w)); w.units[tp] = nil; play(&r, off(), [m], w)
            let second = unitsOf(play(&r, on(), [m], w))
            check("toggle(continuous): value unknown — it alternates (max then min)", near(first, 1) && near(second, 0))
        }
        do {
            // Momentary on a switch: press = on, release = off, and the release outlives the activity.
            var r = Router(); let w = World()
            let m = mapping(noteSrc(), mute, mode: .momentary)
            w.active = [mute]; w.units[mute] = 0
            check("momentary(mute): press mutes", flagOf(play(&r, on(), [m], w)) == true)
            check("momentary(mute): the press engaged it", r.engaged.contains(m.id))
            w.active = []   // the head has left the object
            let rel = play(&r, off(), [m], w)
            check("momentary(mute): the release acts although the target is no longer active",
                  flagOf(rel) == false && rel[0].isRelease)
            check("momentary(mute): nothing is left engaged", r.engaged.isEmpty)
            check("momentary(mute): a release with no press does nothing", play(&r, off(), [m], w).isEmpty)
        }
        do {
            // A press while inactive does not engage, so its release does nothing either.
            var r = Router(); let w = World()
            let m = mapping(noteSrc(), mute, mode: .momentary)
            w.units[mute] = 0
            check("momentary: a press where the target is inactive writes nothing", play(&r, on(), [m], w).isEmpty)
            w.active = [mute]
            check("momentary: and its release does not un-mute anything", play(&r, off(), [m], w).isEmpty)
            check("momentary: the edge was consumed — a held key does not fire when the head arrives",
                  play(&r, on(), [m], w).count == 1)
        }
        do {
            var r = Router(); let w = World()
            let m = mapping(noteSrc(), tp, mode: .momentary, min: 0.1, max: 0.9)
            w.active = [tp]; w.units[tp] = 0.5
            check("momentary(continuous): pressed = max", near(unitsOf(play(&r, on(), [m], w)), 0.9))
            check("momentary(continuous): released = min", near(unitsOf(play(&r, off(), [m], w)), 0.1))
        }
        do {
            // Actions: the rising edge, whatever the mode, nothing on the release.
            var r = Router(); let w = World()
            let m = mapping(noteSrc(), playStop, mode: .momentary)
            w.active = [playStop]
            let ws = play(&r, on(), [m], w)
            check("action: the press triggers it", ws.count == 1 && ws[0].value == .trigger)
            check("action: held — not again; released — nothing",
                  play(&r, on(), [m], w).isEmpty && play(&r, off(), [m], w).isEmpty)
            let c = mapping(ccSrc(30), playStop)
            check("action(CC): 127 triggers, below 64 does not",
                  play(&r, cc(0, 30), [c], w).isEmpty && play(&r, cc(1, 30), [c], w).count == 1)
            check("action(CC): it fires again on the next rising edge",
                  play(&r, cc(0.2, 30), [c], w).isEmpty && play(&r, cc(0.8, 30), [c], w).count == 1)
            let key = ControlMapping(source: .key(KeyChord(keyCode: 49)), target: playStop, mode: .toggle)
            let kd = ControlEvent(source: key.source, payload: .press(velocity: 1), timestamp: 0)
            check("action(key): a key down triggers it", play(&r, kd, [key], w).count == 1)
        }
        do {
            // One source, a button AND a sweeping mapping: each reads the event its own way.
            var r = Router(); let w = World()
            let sweep = mapping(ccSrc(40), tp, takeover: .jump), btn = mapping(ccSrc(40), mute)
            w.active = [tp, mute]; w.units[mute] = 0
            play(&r, cc(0.2, 40), [sweep, btn], w)
            let ws = play(&r, cc(1, 40), [sweep, btn], w)
            check("mixed: the knob follows and the button presses, in one event",
                  ws.count == 2 && near(unitsOf(ws, 0), 1) && flagOf(ws, 1) == true && !ws[0].isButton && ws[1].isButton)
        }

        // MARK: 5. Sources, keyed on the live device

        do {
            check("key: the same CC on the same device is one source", key(ccSrc(20)) == key(ccSrc(20)))
            check("key: another number, another channel, another device are three more",
                  key(ccSrc(20)) != key(ccSrc(21)) && key(ccSrc(20)) != key(ccSrc(20, ch: 2))
                  && key(ccSrc(20)) != key(ccSrc(20, d: other)))
            check("key: a note and a CC of the same number are different sources", key(ccSrc(60)) != key(noteSrc(60)))
            check("key: a device that is not there gives no key (the mapping is inert)",
                  Router.key(of: ccSrc(), device: { _ in nil }) == nil)
            check("key: a key chord needs no device",
                  Router.key(of: .key(KeyChord(keyCode: 49)), device: { _ in nil }) != nil)
            check("key: the chord's label does not make a source",
                  Router.key(of: .key(KeyChord(keyCode: 96, modifiers: [.option], display: "⌥F5")), device: { _ in nil })
                  == Router.key(of: .key(KeyChord(keyCode: 96, modifiers: [.option], display: "")), device: { _ in nil }))
            // A mapping remembered under one id and an event under the id the device has now meet on the live id.
            let live: (MidiDeviceRef) -> String? = { _ in "live-7" }
            check("key: an old id and a new one meet on the live device",
                  Router.key(of: ccSrc(d: MidiDeviceRef(id: "old", name: "Twister")), device: live)
                  == Router.key(of: ccSrc(d: MidiDeviceRef(id: "new", name: "Twister")), device: live))
        }
        do {
            var r = Router(); let w = World()
            let m = mapping(tp, takeover: .jump), n = mapping(ccSrc(20, d: other), tp2, takeover: .jump)
            w.active = [tp, tp2]
            let table = [key(ccSrc()): [m], key(ccSrc(20, d: other)): [n]]
            func send(_ e: ControlEvent) -> [Router.Write] {
                let k = key(e.source); return r.route(e, key: k, mappings: table[k] ?? [], env: w.env)
            }
            _ = send(cc(0.5))
            _ = send(ControlEvent(source: ccSrc(20, d: other), payload: .value(0.5), timestamp: 0))
            let ws = send(cc(0.9))
            check("devices: a controller drives only the mappings of ITS source", ws.count == 1 && ws[0].mappingID == m.id)
        }

        // MARK: 6. The router's memory

        do {
            var r = Router(); let w = World()
            let m = mapping(noteSrc(), mute, mode: .momentary)
            w.active = [mute]; w.units[mute] = 0
            play(&r, on(), [m], w)
            r.prune(keeping: [])
            check("prune: what is kept for a mapping that is gone goes with it", r.engaged.isEmpty && r.synced.isEmpty)
            r.reset()
            check("reset: the router forgets the knobs and the edges", r.lastValue.isEmpty && r.pressed.isEmpty)
        }
        do {
            // INC 3b: a cut re-aims a mapping at another object — what was kept about its OLD target goes, the knob's position stays.
            var r = Router(); let w = World()
            let m = mapping(tp), t = mapping(noteSrc(), mute, mode: .toggle)
            w.active = [tp, mute]; w.units[tp] = 0.2; w.units[mute] = 0
            play(&r, cc(0.5), [m], w); play(&r, cc(0.9), [m], w)
            play(&r, on(), [t], w)
            check("forget: setup — a synced flag and a toggle answer are held", r.synced[m.id] != nil && r.toggleOn[t.id] != nil)
            let held = r.lastValue
            r.forget([m.id, t.id])
            check("forget: the synced flag and the toggle answer of the re-aimed mappings go", r.synced[m.id] == nil && r.toggleOn[t.id] == nil)
            check("forget: the physical control's position stays", r.lastValue == held && !r.lastValue.isEmpty)
            r.forget([])
            check("forget: nothing named, nothing forgotten", r.lastValue == held)
        }

        // MARK: 7. Activity — which objects are under the head

        let W = ControlActivityIndex.Window.self
        func entry(_ own: ControlActivityIndex.Window, _ ancestors: [ControlActivityIndex.Window] = []) -> ControlActivityIndex.Entry {
            .init(ancestors: ancestors, own: own)
        }
        do {
            let a = UUID(), inf = UUID()
            let idx = ControlActivityIndex(entries: [a: entry(W.init(start: 2, duration: 3, isInfinite: false)),
                                                     inf: entry(W.init(start: 0, duration: 0, isInfinite: true))])
            check("window: before its start it is not under the head", idx.isActive(a, at: 1.99) == false)
            check("window: at its start it is", idx.isActive(a, at: 2) == true)
            check("window: just before its end it is", idx.isActive(a, at: 4.999) == true)
            check("window: at its end it is not (half-open)", idx.isActive(a, at: 5) == false)
            check("infinite: always", idx.isActive(inf, at: 0) == true && idx.isActive(inf, at: 1e6) == true)
            check("unknown id: nil — the target is not found", idx.isActive(UUID(), at: 3) == nil)
        }
        do {
            // A child lives inside its group's window: both must hold.
            let c = UUID()
            let g = W.init(start: 10, duration: 10, isInfinite: false)
            let idx = ControlActivityIndex(entries: [c: entry(W.init(start: 12, duration: 2, isInfinite: false), [g])])
            check("nested: inside the child, inside the group", idx.isActive(c, at: 13) == true)
            check("nested: in the group but outside the child", idx.isActive(c, at: 11) == false)
            check("nested: a child hanging out of its group is not active out there",
                  ControlActivityIndex(entries: [c: entry(W.init(start: 18, duration: 6, isInfinite: false), [g])])
                    .isActive(c, at: 21) == false)
            let deep = UUID()
            let g2 = W.init(start: 11, duration: 5, isInfinite: false)
            let idx2 = ControlActivityIndex(entries: [deep: entry(W.init(start: 12, duration: 1, isInfinite: false), [g, g2])])
            check("nested: two groups deep", idx2.isActive(deep, at: 12.5) == true && idx2.isActive(deep, at: 16.5) == false)
            let inInfinite = UUID()
            let bus = W.init(start: 0, duration: 0, isInfinite: true)
            check("nested: under an infinite group the child's own window decides",
                  ControlActivityIndex(entries: [inInfinite: entry(W.init(start: 3, duration: 1, isInfinite: false), [bus])])
                    .isActive(inInfinite, at: 3.5) == true)
        }
        do {
            // A looping group is a porthole on a pattern: its child is active at EVERY lap.
            let c = UUID()
            let g = W.init(start: 10, duration: 30, isInfinite: false, loop: .init(start: 0, end: 10))
            let idx = ControlActivityIndex(entries: [c: entry(W.init(start: 12, duration: 2, isInfinite: false), [g])])
            check("loop: active in the first lap", idx.isActive(c, at: 13) == true)
            check("loop: active again on the next lap (23 folds onto 13)", idx.isActive(c, at: 23) == true)
            check("loop: and the one after (33)", idx.isActive(c, at: 33) == true)
            check("loop: not where the pattern has nothing (25 folds onto 15)", idx.isActive(c, at: 25) == false)
            check("loop: not past the group's window (45)", idx.isActive(c, at: 45) == false)
            check("loop: the fold is the video one's (13 → 13, 23 → 13)",
                  ControlActivityIndex.fold(23, group: g) == VideoResolver.foldGroup(23, group: VideoGroupWindow(
                        lane: 0, start: 10, duration: 30, isInfinite: false, loop: VideoLoopRange(start: 0, end: 10))))
            // IN after the group's start: the head before IN reads the pattern from its IN.
            let g2 = W.init(start: 10, duration: 30, isInfinite: false, loop: .init(start: 5, end: 15))
            let c2 = UUID()
            let idx2 = ControlActivityIndex(entries: [c2: entry(W.init(start: 17, duration: 1, isInfinite: false), [g2])])
            check("loop: IN past the start — t = 12 folds onto 17", idx2.isActive(c2, at: 12) == true)
            check("loop: IN past the start — t = 20 folds onto 15 + 10 mod 10 = 15", idx2.isActive(c2, at: 20) == false)
            let tiny = W.init(start: 0, duration: 10, isInfinite: false, loop: .init(start: 0, end: 0.01))
            let c3 = UUID()
            check("loop: a slice under 20 ms is not a loop",
                  ControlActivityIndex(entries: [c3: entry(W.init(start: 3, duration: 1, isInfinite: false), [tiny])])
                    .isActive(c3, at: 3.5) == true)
        }

        // MARK: 8. The walk over the real model

        func clip(_ id: UUID = UUID(), _ start: Double, _ dur: Double, muted: Bool = false) -> SoundObject {
            SoundObject(id: id, startTime: start, duration: dur, lane: 0, isMuted: muted,
                        kind: .clip(filePath: "x.wav", sourceOffset: 0, fileDuration: 100, speedRatio: 1, isReversed: false))
        }
        func group(_ id: UUID = UUID(), _ start: Double, _ dur: Double, _ kids: [SoundObject], infinite: Bool = false,
                   loop: (Double, Double)? = nil) -> SoundObject {
            SoundObject(id: id, startTime: start, duration: dur, lane: 0, isInfinite: infinite,
                        loopEnabled: loop != nil, loopRangeStart: loop?.0, loopRangeEnd: loop?.1,
                        kind: .group(children: kids, isExpanded: true))
        }
        do {
            let top = UUID(), muted = UUID(), kid = UUID(), grp = UUID(), loopGrp = UUID(), loopKid = UUID(),
                bus = UUID(), aux = UUID(), deepKid = UUID(), outer = UUID(), inner = UUID(), stranger = UUID()
            let items: [SoundObject] = [
                clip(top, 1, 2),
                clip(muted, 1, 2, muted: true),
                group(grp, 10, 10, [clip(kid, 12, 2)]),
                group(loopGrp, 100, 30, [clip(loopKid, 102, 2)], loop: (0, 10)),
                group(bus, 0, 0, [], infinite: true),
                SoundObject(id: aux, startTime: 0, duration: 0, lane: 1, isInfinite: true, kind: .aux),
                group(outer, 200, 50, [group(inner, 210, 20, [clip(deepKid, 212, 4)])]),
                clip(stranger, 0, 1),
            ]
            let targets: Set<UUID> = [top, muted, kid, grp, loopKid, bus, aux, deepKid, UUID()]
            let idx = ControlActivityIndex(items: items, targets: targets)
            check("walk: only the targets are kept (an id that is not in the tree is absent)",
                  idx.count == 8 && !idx.knows(stranger) && !idx.knows(outer) && !idx.knows(inner))
            check("walk: a clip is active in its window", idx.isActive(top, at: 2) == true && idx.isActive(top, at: 3) == false)
            check("walk: a MUTED object is active all the same", idx.isActive(muted, at: 2) == true)
            check("walk: a group's child needs the group too", idx.isActive(kid, at: 13) == true && idx.isActive(kid, at: 21) == false)
            check("walk: a group is active in its own window", idx.isActive(grp, at: 15) == true && idx.isActive(grp, at: 25) == false)
            check("walk: a looping group's child is active on every lap",
                  idx.isActive(loopKid, at: 103) == true && idx.isActive(loopKid, at: 113) == true
                  && idx.isActive(loopKid, at: 106) == false)
            check("walk: an infinite group is active everywhere", idx.isActive(bus, at: 9999) == true)
            check("walk: an infinite aux too", idx.isActive(aux, at: 5000) == true)
            check("walk: two groups deep", idx.isActive(deepKid, at: 213) == true && idx.isActive(deepKid, at: 218) == false
                  && idx.isActive(deepKid, at: 232) == false)
            check("walk: no target, no work", ControlActivityIndex(items: items, targets: []).count == 0)
        }

        // MARK: 9. The undo of a knob

        do {
            var c = ControlUndoCoalescer()
            let k = key(ccSrc(20)), k2 = key(ccSrc(21))
            check("undo: the first write of a source opens a point", c.opensPoint(key: k, now: 10, pushCount: 5, depth: 3))
            c.wrote(key: k, now: 10, pushCount: 6, depth: 4)
            check("undo: the next, 0.1 s later, joins it", !c.opensPoint(key: k, now: 10.1, pushCount: 6, depth: 4))
            c.wrote(key: k, now: 10.4, pushCount: 6, depth: 4)
            check("undo: a turn that goes on keeps coalescing (the gap runs from the LAST write)",
                  !c.opensPoint(key: k, now: 10.8, pushCount: 6, depth: 4))
            check("undo: past 0.5 s of rest it is a new gesture", c.opensPoint(key: k, now: 11.0, pushCount: 6, depth: 4))
            check("undo: somebody else pushed a point meanwhile", c.opensPoint(key: k, now: 10.5, pushCount: 7, depth: 5))
            check("undo: a ⌘Z passed (the stack is shallower, nothing pushed)", c.opensPoint(key: k, now: 10.5, pushCount: 6, depth: 3))
            check("undo: another source has its own gesture", c.opensPoint(key: k2, now: 10.1, pushCount: 6, depth: 4))
            c.reset()
            check("undo: reset forgets", c.opensPoint(key: k, now: 10.1, pushCount: 6, depth: 4))
        }


        // MARK: 10. Expert (increment 7): what the window writes, and the router reading it

        do {
            // `min > max` and a ticked `invert` are ONE travel: the router must answer both alike, in every mode.
            let backwards = mapping(tp, takeover: .jump, min: 0.8, max: 0.2)
            let flipped   = mapping(tp, takeover: .jump, invert: true, min: 0.2, max: 0.8)
            var ra = Router(), rb = Router(); let wa = World(), wb = World()
            wa.active = [tp]; wb.active = [tp]
            play(&ra, cc(0.5), [backwards], wa); play(&rb, cc(0.5), [flipped], wb)
            var same = true
            for v in [Float(0), 0.1, 0.25, 0.5, 0.9, 1] {
                let a = unitsOf(play(&ra, cc(v), [backwards], wa)), b = unitsOf(play(&rb, cc(v), [flipped], wb))
                if !near(a, b ?? -9, 1e-5) { same = false }
            }
            check("expert: min > max and « min < max + invert » drive the travel the same way (continuous)", same)
            check("expert: …the knob at 0 gives the HIGH end of a flipped travel", near(unitsOf(play(&rb, cc(0), [flipped], wb)), 0.8))
        }
        do {
            // The same, scaled: the takeover mirrors with the travel.
            let backwards = mapping(tp, min: 0.8, max: 0.2)
            let flipped   = mapping(tp, invert: true, min: 0.2, max: 0.8)
            var ra = Router(), rb = Router(); let wa = World(), wb = World()
            wa.active = [tp]; wb.active = [tp]
            wa.units[tp] = 0.5; wb.units[tp] = 0.5
            play(&ra, cc(0.3), [backwards], wa); play(&rb, cc(0.3), [flipped], wb)
            let a = unitsOf(play(&ra, cc(0.6), [backwards], wa)), b = unitsOf(play(&rb, cc(0.6), [flipped], wb))
            check("expert: …and under the scaled takeover", a != nil && near(a, b ?? -9, 1e-5), "\(String(describing: a)) vs \(String(describing: b))")
        }
        do {
            // Invert and a backwards travel cancel each other.
            var r = Router(); let w = World()
            let m = mapping(tp, takeover: .jump, invert: true, min: 0.8, max: 0.2)
            w.active = [tp]
            play(&r, cc(0.5), [m], w)
            check("expert: invert on a backwards travel runs it forwards again (0.25 → 0.2 + 0.25 × 0.6… mirrored twice)",
                  near(unitsOf(play(&r, cc(0.25), [m], w)), 0.35))
        }
        do {
            // Invert swaps the ends a press goes to — toggle.
            var r = Router(); let w = World()
            let m = mapping(noteSrc(), tp, mode: .toggle, invert: true, min: 0.2, max: 0.8)
            w.active = [tp]; w.units[tp] = 0.3
            check("expert: toggle + invert — from the low value it goes to the (inverted) far end, 0.8",
                  near(unitsOf(play(&r, on(), [m], w)), 0.8))
            play(&r, off(), [m], w)
            check("expert: …and back", near(unitsOf(play(&r, on(), [m], w)), 0.2))
        }
        do {
            // …and momentary: pressed = the end the inversion puts first.
            var r = Router(); let w = World()
            let m = mapping(noteSrc(), tp, mode: .momentary, invert: true, min: 0.2, max: 0.8)
            w.active = [tp]
            check("expert: momentary + invert — pressed gives min", near(unitsOf(play(&r, on(), [m], w)), 0.2))
            check("expert: …released gives max", near(unitsOf(play(&r, off(), [m], w)), 0.8))
        }
        do {
            // A backwards travel is read the same by the buttons.
            var r1 = Router(), r2 = Router(); let w1 = World(), w2 = World()
            let back = mapping(noteSrc(), tp, mode: .momentary, min: 0.8, max: 0.2)
            let flip = mapping(noteSrc(), tp, mode: .momentary, invert: true, min: 0.2, max: 0.8)
            w1.active = [tp]; w2.active = [tp]
            let p1 = unitsOf(play(&r1, on(), [back], w1)), p2 = unitsOf(play(&r2, on(), [flip], w2))
            let q1 = unitsOf(play(&r1, off(), [back], w1)), q2 = unitsOf(play(&r2, off(), [flip], w2))
            check("expert: momentary, min > max ≡ invert — pressed", p1 != nil && near(p1, p2 ?? -9))
            check("expert: …released", q1 != nil && near(q1, q2 ?? -9))
            var r3 = Router(), r4 = Router(); let w3 = World(), w4 = World()
            let tb = mapping(noteSrc(), tp, mode: .toggle, min: 0.8, max: 0.2)
            let tf = mapping(noteSrc(), tp, mode: .toggle, invert: true, min: 0.2, max: 0.8)
            w3.active = [tp]; w4.active = [tp]; w3.units[tp] = 0.5; w4.units[tp] = 0.5
            let a1 = unitsOf(play(&r3, on(), [tb], w3)), a2 = unitsOf(play(&r4, on(), [tf], w4))
            check("expert: toggle, min > max ≡ invert", a1 != nil && near(a1, a2 ?? -9))
        }
        do {
            // dB laws in the window's units: a volume mapped −24…0 dB, a send −40…−6.
            var r = Router(); let w = World()
            let v = mapping(vol, takeover: .jump, min: -24, max: 0)
            let sd = mapping(ccSrc(21), snd, takeover: .jump, min: -40, max: -6)
            w.active = [vol, snd]
            play(&r, cc(0.5), [v], w); play(&r, cc(0.5, 21), [sd], w)
            check("expert: a volume's own ends in dB (−24…0, the middle is −12)", near(unitsOf(play(&r, cc(0.5), [v], w)), -12))
            check("expert: …a send's too (−40…−6, the middle is −23)", near(unitsOf(play(&r, cc(0.5, 21), [sd], w)), -23))
        }

        // The travel as the window shows it.
        do {
            let v = mapping(vol)
            let t = ControlExpert.travel(of: v)
            check("expert/display: a volume with no ends shows the law's −96…0, not inverted",
                  t == ControlExpert.Travel(lo: -96, hi: 0, inverted: false))
            check("expert/display: a switch has no travel", ControlExpert.travel(of: mapping(mute)) == nil)
            check("expert/display: an action has none", ControlExpert.travel(of: mapping(playStop)) == nil)
            let back = mapping(pan, min: 1, max: -1)
            check("expert/display: min > max is shown as min < max + Invert",
                  ControlExpert.travel(of: back) == ControlExpert.Travel(lo: -1, hi: 1, inverted: true))
            let both = mapping(pan, invert: true, min: 1, max: -1)
            check("expert/display: …and with Invert already ticked, the two cancel",
                  ControlExpert.travel(of: both) == ControlExpert.Travel(lo: -1, hi: 1, inverted: false))
        }
        do {
            // Writing — the canonical form.
            let v = mapping(vol)
            let lo = ControlExpert.settingLo(-24, on: v)
            check("expert/write: a low end off the default is stored; the high end stays the law's (nil)",
                  lo.minValue == -24 && lo.maxValue == nil && !lo.invert)
            let hi = ControlExpert.settingHi(-6, on: lo)
            check("expert/write: both ends set", hi.minValue == -24 && hi.maxValue == -6)
            let back = ControlExpert.settingLo(-96, on: hi)
            check("expert/write: an end set back to the default is left out of the file", back.minValue == nil && back.maxValue == -6)
            let low = ControlExpert.settingLo(-3, on: hi)
            check("expert/write: the low end cannot pass the high one (held at it)", low.minValue == -6 && low.maxValue == -6)
            let high = ControlExpert.settingHi(-40, on: hi)
            check("expert/write: nor the high end go below the low one", high.minValue == -24 && high.maxValue == -24)
            let out = ControlExpert.settingHi(99, on: v)
            check("expert/write: an end is held inside the target's limits (volume tops at +40 dB)", out.maxValue == 40)
            let floor = ControlExpert.settingLo(-500, on: v)
            check("expert/write: …and at the bottom (−96 → the default, so nothing stored)", floor.minValue == nil)
            let sendLow = ControlExpert.settingLo(-500, on: mapping(snd))
            check("expert/write: a send is held at its own floor (−60: the default)", sendLow.minValue == nil)
            check("expert/write: the pan's ends are held at −1 and 1",
                  ControlExpert.settingHi(5, on: mapping(pan)).maxValue == nil && ControlExpert.settingLo(-5, on: mapping(pan)).minValue == nil)
        }
        do {
            // Invert, in both directions, whichever way the pair was written.
            let v = mapping(pan)
            let inv = ControlExpert.settingInverted(true, on: v)
            check("expert/invert: ticking it writes `invert` and nothing else", inv.invert && inv.minValue == nil && inv.maxValue == nil)
            let off = ControlExpert.settingInverted(false, on: inv)
            check("expert/invert: unticking it restores the straight mapping", off == v)
            let backwards = mapping(pan, min: 1, max: -1)          // displayed: inverted
            let straightened = ControlExpert.settingInverted(false, on: backwards)
            check("expert/invert: unticking a stored min > max rewrites it forwards (min < max, no invert)",
                  !straightened.invert && straightened.minValue == nil && straightened.maxValue == nil)
            check("expert/invert: …which drives the travel forwards",
                  ControlExpert.travel(of: straightened) == ControlExpert.Travel(lo: -1, hi: 1, inverted: false))
            let sw = mapping(mute)
            check("expert/invert: a switch has nothing to invert", ControlExpert.settingInverted(true, on: sw) == sw)
        }
        do {
            // Reset to default (double click / ⌫ in a box).
            let m = mapping(vol, min: -24, max: -6)
            let r1 = ControlExpert.resettingLo(on: m), r2 = ControlExpert.resettingHi(on: m)
            check("expert/reset: the low end goes back to the default and only it", r1.minValue == nil && r1.maxValue == -6)
            check("expert/reset: so does the high end", r2.minValue == -24 && r2.maxValue == nil)
            check("expert/reset: both resets leave the plain mapping", ControlExpert.resettingHi(on: r1).minValue == nil
                  && ControlExpert.resettingHi(on: r1).maxValue == nil)
        }
        do {
            // The modes a pair offers.
            check("expert/modes: a CC on a parameter offers all three",
                  ControlExpert.offeredModes(for: mapping(vol)) == [.continuous, .toggle, .momentary])
            check("expert/modes: a CC on a mute offers no `continuous`",
                  ControlExpert.offeredModes(for: mapping(mute)) == [.toggle, .momentary])
            check("expert/modes: a note on a parameter neither",
                  ControlExpert.offeredModes(for: mapping(noteSrc(), vol)) == [.toggle, .momentary])
            let keySrc = ControlSource.key(KeyChord(keyCode: 96, modifiers: [.option], display: "⌥F5"))
            check("expert/modes: a key neither", ControlExpert.offeredModes(for: mapping(keySrc, vol)) == [.toggle, .momentary])
            check("expert/modes: an action offers none (it runs on the rising edge)", ControlExpert.offeredModes(for: mapping(playStop)).isEmpty)
            let toggled = ControlExpert.settingMode(.toggle, on: mapping(vol))
            check("expert/modes: the mode changes", toggled.mode == .toggle)
            let nv = mapping(noteSrc(), vol), mu = mapping(mute)
            check("expert/modes: a mode the pair cannot have is refused (continuous on a note)",
                  ControlExpert.settingMode(.continuous, on: nv) == nv)
            check("expert/modes: …and on a mute", ControlExpert.settingMode(.continuous, on: mu) == mu)
            check("expert/takeover: offered to a continuous mapping only",
                  ControlExpert.offersTakeover(mapping(vol)) && !ControlExpert.offersTakeover(toggled)
                  && !ControlExpert.offersTakeover(mapping(mute)) && !ControlExpert.offersTakeover(mapping(noteSrc(), vol)))
        }
        do {
            // How a box shows an end.
            let db = ControlExpert.boxStyle(for: vol)!, pn = ControlExpert.boxStyle(for: pan)!
            check("expert/box: dB for a volume and a send, snapping to the whole dB", db.unit == " dB" && db.snaps
                  && ControlExpert.boxStyle(for: snd) == db)
            check("expert/box: a pan, a stem plugin glide, two decimals, no unit", !pn.snaps && pn.decimals == 2 && pn.unit.isEmpty
                  && ControlExpert.boxStyle(for: tp) == pn)
            check("expert/box: a switch has no box", ControlExpert.boxStyle(for: mute) == nil && ControlExpert.boxStyle(for: playStop) == nil)
            check("expert/box: the text", ControlExpert.format(-24, style: db) == "-24.0 dB" && ControlExpert.format(0.5, style: pn) == "0.50")
        }

        // MARK: A gain stage's mute is a switch, like the object's

        for (name, sm) in [("object", ControlTarget.param(objectID: obj, ref: .plugin(pluginKey: plug, paramID: "mute"))),
                           ("stem", .stemPlugin(stemID: stem, pluginKey: plug, paramID: "mute"))] {
            var r = Router(); let w = World()
            // `continuous`, with a travel: what a mapping made before the correction carries.
            let m = mapping(sm, mode: .continuous, min: 0.2, max: 0.8)
            w.active = [sm]; w.units[sm] = 0
            check("stageMute(\(name)): an old continuous mapping reads as a toggle", m.effectiveMode == .toggle && Router.isButton(m))
            check("stageMute(\(name)): no travel, no box", ControlTargetLaw.bounds(of: m) == nil && ControlExpert.boxStyle(for: sm) == nil)
            check("stageMute(\(name)): the rising edge mutes", unitsOf(play(&r, cc(1), [m], w)) == 1)
            check("stageMute(\(name)): held, released — nothing", play(&r, cc(0.9), [m], w).isEmpty && play(&r, cc(0), [m], w).isEmpty)
            check("stageMute(\(name)): the next edge opens", unitsOf(play(&r, cc(1), [m], w)) == 0)
            let mo = mapping(noteSrc(), sm, mode: .momentary)
            check("stageMute(\(name)): momentary mutes while held",
                  unitsOf(play(&r, on(), [mo], w)) == 1 && unitsOf(play(&r, off(), [mo], w)) == 0)
        }
        check("stageMute: the other parameters stay continuous", mapping(tp).effectiveMode == .continuous)

        // MARK: An edit of the travel (rescale)

        do {
            var r = Router(); let w = World()
            w.active = [tp]; w.units[tp] = 0
            var m = mapping(tp, takeover: .scaled)
            let k = key(ccSrc())
            m.maxValue = 0.5
            check("rescale: a controller that never moved moves nothing", r.rescale(m, key: k, env: w.env) == nil)
            play(&r, cc(0.9), [], w); play(&r, cc(1), [], w)
            check("rescale: the target goes where the controller stands on the new travel",
                  near(r.rescale(m, key: k, env: w.env).flatMap { unitsOf([$0]) }, 0.5))
            w.units[tp] = 0.5
            check("rescale: and the next message goes on from there", near(unitsOf(play(&r, cc(0.5), [m], w)), 0.25))
            m.invert = true
            check("rescale: invert is read", near(r.rescale(m, key: k, env: w.env).flatMap { unitsOf([$0]) }, 0.25))
            w.active = []
            check("rescale: an inactive target does not move", r.rescale(m, key: k, env: w.env) == nil)
            w.active = [tp]
            check("rescale: a button does not move", r.rescale(mapping(tp, mode: .toggle), key: k, env: w.env) == nil)
        }

        print("\n\(total - fails.count)/\(total) passed")
        if !fails.isEmpty {
            print("FAILURES:")
            for f in fails { print(" - \(f)") }
            exit(1)
        }
    }
}
