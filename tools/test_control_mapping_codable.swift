// The control-mapping MODEL (docs/plan_midi_mapping.md, increment 1), asserted with no screen: the Codable round trip of
// every source / target / option, the defaults the file leaves out, the closed unions failing on an unknown `type`,
// the stable action ids (an unknown one kept verbatim), the law of a target's travel (linear, min > max inverted,
// the volume's default -96…0 dB, the send's -60…0 dB — N1 revised), the part of the button rule the model owns, the document's
// `controlMappings` key and format 40, and the remap a plugin-id repair applies to a mapping (`PluginIDUniqueness`).
// Same model dependencies as `test_plugin_id_uniqueness.swift`, plus the two ControlMapping files; run from `tools/`:
//
//     cd tools && swiftc -parse-as-library \
//         ../objekat/ControlMapping/ControlMapping.swift \
//         ../objekat/ControlMapping/MappableAction.swift \
//         ../objekat/ControlMapping/ControlTargetLaw.swift \
//         ../objekat/ControlMapping/MappingCutPlanner.swift \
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
//         test_control_mapping_codable.swift \
//         -o /tmp/ctlmap && /tmp/ctlmap
//
// (The list is the one of `test_plugin_id_uniqueness.swift` plus the six files that model has grown since its head was
// written — MidiSequenceWindow, LoopRetrim, ClipEditZone, CompatPolicy, InputChains, LeftPanelLayout. If a file is
// reported missing again, add it here: the model's dependency set grows with the model.)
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

func near(_ a: Float, _ b: Float, _ tol: Float = 0.01) -> Bool { abs(a - b) <= tol }

@main
enum ControlMappingCodableTest {
    static func main() {

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let decoder = JSONDecoder()

        func json<T: Encodable>(_ v: T) -> [String: Any] {
            let data = try! encoder.encode(v)
            return (try! JSONSerialization.jsonObject(with: data)) as! [String: Any]
        }
        func roundTrip<T: Codable & Equatable>(_ v: T) -> Bool {
            guard let data = try? encoder.encode(v), let back = try? decoder.decode(T.self, from: data) else { return false }
            return back == v
        }
        func decodes<T: Decodable>(_ type: T.Type, _ s: String) -> Bool {
            (try? decoder.decode(type, from: Data(s.utf8))) != nil
        }

        let twister = MidiDeviceRef(id: "midiin_1a2b", name: "Midi Fighter Twister")
        let objectID = UUID(), stemID = UUID(), pluginKey = UUID(), auxID = UUID()

        // MARK: 1. Sources

        do {
            let cc = ControlSource.midiCC(device: twister, channel: 1, number: 20)
            let note = ControlSource.midiNote(device: twister, channel: 16, note: 60)
            let chord = ControlSource.key(KeyChord(keyCode: 96, modifiers: [.option], display: "⌥F5"))
            let bare = ControlSource.key(KeyChord(keyCode: 49))
            check("source: CC round trip", roundTrip(cc))
            check("source: note round trip", roundTrip(note))
            check("source: key round trip", roundTrip(chord))
            check("source: a bare key round trip", roundTrip(bare))

            let j = json(cc)
            check("source: CC is written by `type` with device / channel / number",
                  j["type"] as? String == "midiCC" && j["channel"] as? Int == 1 && j["number"] as? Int == 20
                  && (j["device"] as? [String: Any])?["id"] as? String == "midiin_1a2b"
                  && (j["device"] as? [String: Any])?["name"] as? String == "Midi Fighter Twister")
            let k = json(chord)
            check("source: key is flat — keyCode, modifiers as names, display",
                  k["type"] as? String == "key" && k["keyCode"] as? Int == 96
                  && k["modifiers"] as? [String] == ["alt"] && k["display"] as? String == "⌥F5")
            let kb = json(bare)
            check("source: a key with no modifier and no label writes neither key",
                  kb["modifiers"] == nil && kb["display"] == nil && kb["keyCode"] as? Int == 49)
            check("source: a file without modifiers / display reads a bare key",
                  (try? decoder.decode(ControlSource.self, from: Data(#"{"type":"key","keyCode":49}"#.utf8))) == bare)

            check("key chord: the label is cosmetic — same key code and modifiers are the SAME source",
                  KeyChord(keyCode: 96, modifiers: [.option], display: "⌥F5") == KeyChord(keyCode: 96, modifiers: [.option], display: "")
                  && Set([ControlSource.key(KeyChord(keyCode: 96, modifiers: [.option], display: "a")),
                          ControlSource.key(KeyChord(keyCode: 96, modifiers: [.option], display: "b"))]).count == 1)
            check("key chord: another modifier is ANOTHER source",
                  KeyChord(keyCode: 96, modifiers: [.option]) != KeyChord(keyCode: 96, modifiers: [.command]))
            let all: KeyModifiers = [.control, .shift, .command, .option]
            check("modifiers: written in one stable alphabetical order whatever the set was built from",
                  all.names == ["alt", "cmd", "ctrl", "shift"]
                  && json(ControlSource.key(KeyChord(keyCode: 1, modifiers: all)))["modifiers"] as? [String] == ["alt", "cmd", "ctrl", "shift"])
            check("modifiers: every name reads back", KeyModifiers(names: ["shift", "alt"]) == [.shift, .option])
            check("modifiers: an unknown name is refused", KeyModifiers(names: ["hyper"]) == nil
                  && !decodes(ControlSource.self, #"{"type":"key","keyCode":1,"modifiers":["hyper"]}"#))

            check("source: an unknown type is a decoding error",
                  !decodes(ControlSource.self, #"{"type":"osc","address":"/a"}"#))
            check("source: classification",
                  !cc.isNoteOrKey && note.isNoteOrKey && chord.isNoteOrKey && cc.isMIDI && note.isMIDI && !chord.isMIDI && chord.isKey)
        }

        // MARK: 2. Targets

        do {
            let targets: [(String, ControlTarget)] = [
                ("param volume", .param(objectID: objectID, ref: .volume)),
                ("param pan", .param(objectID: objectID, ref: .pan)),
                ("param send", .param(objectID: objectID, ref: .send(auxID: auxID))),
                ("param plugin", .param(objectID: objectID, ref: .plugin(pluginKey: pluginKey, paramID: "freq1"))),
                ("stemPlugin", .stemPlugin(stemID: stemID, pluginKey: pluginKey, paramID: "gain")),
                ("objectSwitch mute", .objectSwitch(objectID: objectID, kind: .mute)),
                ("objectSwitch solo", .objectSwitch(objectID: objectID, kind: .solo)),
                ("action", .action(.transportPlayStop)),
            ]
            for (name, t) in targets { check("target: \(name) round trip", roundTrip(t)) }

            let p = json(ControlTarget.param(objectID: objectID, ref: .volume))
            check("target: param is { type, objectID, param: { type: volume } }",
                  p["type"] as? String == "param" && p["objectID"] as? String == objectID.uuidString
                  && (p["param"] as? [String: Any])?["type"] as? String == "volume")
            let s = json(ControlTarget.stemPlugin(stemID: stemID, pluginKey: pluginKey, paramID: "gain"))
            check("target: stemPlugin is { type, stemID, pluginKey, paramID }",
                  s["type"] as? String == "stemPlugin" && s["stemID"] as? String == stemID.uuidString
                  && s["pluginKey"] as? String == pluginKey.uuidString && s["paramID"] as? String == "gain")
            let a = json(ControlTarget.action(.transportPlayStop))
            check("target: an action is written by its stable catalogue id", a["action"] as? String == "transport.playStop")
            check("target: objectSwitch carries its kind",
                  json(ControlTarget.objectSwitch(objectID: objectID, kind: .mute))["kind"] as? String == "mute")

            check("target: an unknown type is a decoding error", !decodes(ControlTarget.self, #"{"type":"macro"}"#))
            check("target: an unknown ParamRef inside a param is a decoding error",
                  !decodes(ControlTarget.self, "{\"type\":\"param\",\"objectID\":\"\(objectID)\",\"param\":{\"type\":\"warp\"}}"))
            check("target: an unknown switch kind is a decoding error",
                  !decodes(ControlTarget.self, "{\"type\":\"objectSwitch\",\"objectID\":\"\(objectID)\",\"kind\":\"solo\"}"))

            check("target: objectID of a target aimed at an object",
                  ControlTarget.param(objectID: objectID, ref: .pan).objectID == objectID
                  && ControlTarget.objectSwitch(objectID: objectID, kind: .mute).objectID == objectID
                  && ControlTarget.stemPlugin(stemID: stemID, pluginKey: pluginKey, paramID: "g").objectID == nil
                  && ControlTarget.action(.transportStop).objectID == nil)
            check("target: continuous vs switch / action",
                  ControlTarget.param(objectID: objectID, ref: .volume).isContinuous
                  && ControlTarget.stemPlugin(stemID: stemID, pluginKey: pluginKey, paramID: "g").isContinuous
                  && !ControlTarget.objectSwitch(objectID: objectID, kind: .mute).isContinuous
                  && !ControlTarget.action(.transportStop).isContinuous)
        }

        // MARK: 3. Actions — stable ids, an unknown one kept

        do {
            let ids = MappableAction.catalogue.map(\.id)
            check("actions: the catalogue is the 13 ids of the plan, in order",
                  ids == ["transport.playStop", "transport.play", "transport.stop", "transport.pause", "transport.record",
                          "transport.loop", "transport.toStart", "nav.nextMarker", "nav.prevMarker", "nav.zoomIn",
                          "nav.zoomOut", "nav.scrollLeft", "nav.scrollRight"])
            check("actions: ids are unique and none is `unknown`", Set(ids).count == ids.count && MappableAction.catalogue.allSatisfy(\.isKnown))
            check("actions: every catalogue id reads back to its member",
                  MappableAction.catalogue.allSatisfy { MappableAction(id: $0.id) == $0 && MappableAction(knownID: $0.id) == $0 })
            check("actions: an id this build does not know is refused by `knownID` and kept by `id`",
                  MappableAction(knownID: "edit.cut") == nil && MappableAction(id: "edit.cut") == .unknown("edit.cut")
                  && !MappableAction(id: "edit.cut").isKnown)
            let future = #"{"id":"\#(UUID())","source":{"type":"key","keyCode":96,"modifiers":["alt"],"display":"⌥F5"},"target":{"type":"action","action":"transport.futureThing"},"mode":"toggle"}"#
            if let m = try? decoder.decode(ControlMapping.self, from: Data(future.utf8)) {
                check("actions: an unknown id in a file decodes (inert, not an error)", m.target == .action(.unknown("transport.futureThing")))
                check("actions: ... and is written back under the SAME id",
                      (json(m)["target"] as? [String: Any])?["action"] as? String == "transport.futureThing")
            } else { check("actions: an unknown id in a file decodes (inert, not an error)", false) }
        }

        // MARK: 4. The mapping — options, defaults left out

        do {
            let cc = ControlSource.midiCC(device: twister, channel: 1, number: 20)
            let vol = ControlTarget.param(objectID: objectID, ref: .volume)

            let plain = ControlMapping(source: cc, target: vol)
            let j = json(plain)
            check("mapping: a plain one writes only id, source, target",
                  Set(j.keys) == ["id", "source", "target"], "\(j.keys.sorted())")
            let plainBack = try? decoder.decode(ControlMapping.self, from: try! encoder.encode(plain))
            var defaultsOK = plainBack != nil
            if let p = plainBack {
                defaultsOK = defaultsOK && p.mode == .continuous
                defaultsOK = defaultsOK && p.takeover == .scaled
                defaultsOK = defaultsOK && !p.invert && !p.feedback
                defaultsOK = defaultsOK && p.minValue == nil && p.maxValue == nil
            }
            check("mapping: ... and reads back with every default", defaultsOK)

            let full = ControlMapping(source: cc, target: vol, mode: .momentary, takeover: .jump, invert: true,
                                      minValue: -24, maxValue: 0, feedback: true)
            let f = json(full)
            check("mapping: every option is written, `min` / `max` under those names",
                  f["mode"] as? String == "momentary" && f["takeover"] as? String == "jump" && f["invert"] as? Bool == true
                  && f["min"] as? Double == -24 && f["max"] as? Double == 0 && f["feedback"] as? Bool == true
                  && f["minValue"] == nil && f["maxValue"] == nil)
            check("mapping: full round trip", roundTrip(full))
            check("mapping: `feedback` is stored from now on (acted on at the output step)",
                  json(ControlMapping(source: cc, target: vol, feedback: true))["feedback"] as? Bool == true)
            check("mapping: scaled takeover and a false invert are NOT written",
                  json(ControlMapping(source: cc, target: vol, takeover: .scaled, invert: false))["takeover"] == nil
                  && json(ControlMapping(source: cc, target: vol))["invert"] == nil)
            check("mapping: min > max is stored as it is (it is the same as invert)",
                  roundTrip(ControlMapping(source: cc, target: vol, minValue: 0, maxValue: -24)))
            check("mapping: an unknown mode is a decoding error",
                  !decodes(ControlMapping.self, #"{"id":"\#(UUID())","source":{"type":"key","keyCode":1},"target":{"type":"action","action":"transport.play"},"mode":"latch"}"#))

            // The plan's own example (2.13): a key, an action, a mode.
            let example = """
            { "id": "\(UUID())", "source": { "type": "key", "keyCode": 96, "modifiers": ["alt"], "display": "⌥F5" },
              "target": { "type": "action", "action": "transport.playStop" }, "mode": "toggle" }
            """
            let m = try? decoder.decode(ControlMapping.self, from: Data(example.utf8))
            check("mapping: the plan's example (key → action, toggle) reads",
                  m?.mode == .toggle && m?.target == .action(.transportPlayStop)
                  && m?.source == .key(KeyChord(keyCode: 96, modifiers: [.option])))
        }

        // MARK: 5. The part of the button rule the model owns

        do {
            let cc = ControlSource.midiCC(device: twister, channel: 1, number: 20)
            let note = ControlSource.midiNote(device: twister, channel: 1, note: 60)
            let key = ControlSource.key(KeyChord(keyCode: 96))
            let vol = ControlTarget.param(objectID: objectID, ref: .volume)
            let stem = ControlTarget.stemPlugin(stemID: stemID, pluginKey: pluginKey, paramID: "gain")
            let mute = ControlTarget.objectSwitch(objectID: objectID, kind: .mute)
            let act = ControlTarget.action(.transportPlayStop)

            check("button rule: a CC on a parameter may be continuous",
                  ControlMapping.allowsContinuous(source: cc, target: vol) && ControlMapping.allowsContinuous(source: cc, target: stem))
            check("button rule: a note or a key never may",
                  !ControlMapping.allowsContinuous(source: note, target: vol) && !ControlMapping.allowsContinuous(source: key, target: stem))
            check("button rule: a switch or an action never may",
                  !ControlMapping.allowsContinuous(source: cc, target: mute) && !ControlMapping.allowsContinuous(source: cc, target: act))
            check("default mode: continuous for a CC on a parameter, toggle for everything else",
                  ControlMapping.defaultMode(source: cc, target: vol) == .continuous
                  && ControlMapping.defaultMode(source: note, target: vol) == .toggle
                  && ControlMapping.defaultMode(source: cc, target: mute) == .toggle
                  && ControlMapping.defaultMode(source: key, target: act) == .toggle)
            check("effective mode: a file saying continuous for a note is READ as toggle (and stays as written)",
                  ControlMapping(source: note, target: vol, mode: .continuous).effectiveMode == .toggle
                  && ControlMapping(source: note, target: vol, mode: .continuous).mode == .continuous
                  && ControlMapping(source: cc, target: vol, mode: .continuous).effectiveMode == .continuous
                  && ControlMapping(source: note, target: vol, mode: .momentary).effectiveMode == .momentary)
        }

        // MARK: 6. The law of a target's travel

        do {
            let vol = ControlTarget.param(objectID: objectID, ref: .volume)
            let send = ControlTarget.param(objectID: objectID, ref: .send(auxID: auxID))
            let pan = ControlTarget.param(objectID: objectID, ref: .pan)
            let plug = ControlTarget.param(objectID: objectID, ref: .plugin(pluginKey: pluginKey, paramID: "q"))
            let stem = ControlTarget.stemPlugin(stemID: stemID, pluginKey: pluginKey, paramID: "gain")
            let cc = ControlSource.midiCC(device: twister, channel: 1, number: 20)

            func range(_ t: ControlTarget) -> String {
                ControlTargetLaw.defaultRange(for: t).map { "\($0.min)…\($0.max)" } ?? "none"
            }
            check("law: the volume's default course is -96 … 0 dB", range(vol) == "-96.0…0.0", range(vol))
            check("law: the send's default course is -60 … 0 dB (N1 revised)", range(send) == "-60.0…0.0", range(send))
            check("law: pan -1 … 1, plugin and bus plugin 0 … 1",
                  range(pan) == "-1.0…1.0" && range(plug) == "0.0…1.0" && range(stem) == "0.0…1.0")
            check("law: a switch, an action and the legacy trims have no travel",
                  range(.objectSwitch(objectID: objectID, kind: .mute)) == "none" && range(.action(.transportStop)) == "none"
                  && range(.param(objectID: objectID, ref: .chainInGain)) == "none"
                  && range(.param(objectID: objectID, ref: .chainOutGain)) == "none")

            // The user's figures (plan 5.1): CC 0 → -96 dB, 64 → -47.6, 127 → 0.
            let m = ControlMapping(source: cc, target: vol)
            let b = ControlTargetLaw.bounds(of: m)!
            check("law: volume by default, CC 0 → -96 dB", near(ControlTargetLaw.units(forNormalized: 0 / 127, min: b.min, max: b.max), -96))
            check("law: volume by default, CC 64 → -47.6 dB", near(ControlTargetLaw.units(forNormalized: 64 / 127, min: b.min, max: b.max), -47.62, 0.05),
                  "\(ControlTargetLaw.units(forNormalized: 64 / 127, min: b.min, max: b.max))")
            check("law: volume by default, CC 127 → 0 dB", near(ControlTargetLaw.units(forNormalized: 127 / 127, min: b.min, max: b.max), 0))
            let sb = ControlTargetLaw.bounds(of: ControlMapping(source: cc, target: send))!
            check("law: a send by default runs from its floor -60 to 0 dB", sb.min == -60 && sb.max == 0)

            // A stated course, in the target's units.
            let ranged = ControlMapping(source: cc, target: vol, minValue: -24, maxValue: 0)
            let rb = ControlTargetLaw.bounds(of: ranged)!
            check("law: min / max -24 … 0 dB, CC 64 → -11.9", near(ControlTargetLaw.units(forNormalized: 64 / 127, min: rb.min, max: rb.max), -11.9, 0.05))
            check("law: only one end stated — the other keeps the default",
                  ControlTargetLaw.bounds(of: ControlMapping(source: cc, target: vol, minValue: -24))! == (-24, 0)
                  && ControlTargetLaw.bounds(of: ControlMapping(source: cc, target: vol, maxValue: 6))! == (-96, 6))

            // min > max runs it backwards.
            let ib = ControlTargetLaw.bounds(of: ControlMapping(source: cc, target: vol, minValue: 0, maxValue: -24))!
            check("law: min > max runs the travel backwards (0 → min, 1 → max)",
                  near(ControlTargetLaw.units(forNormalized: 0, min: ib.min, max: ib.max), 0)
                  && near(ControlTargetLaw.units(forNormalized: 1, min: ib.min, max: ib.max), -24)
                  && near(ControlTargetLaw.units(forNormalized: 0.5, min: ib.min, max: ib.max), -12))
            check("law: pan is linear, the middle is zero",
                  near(ControlTargetLaw.units(forNormalized: 0.5, min: -1, max: 1), 0) && near(ControlTargetLaw.units(forNormalized: 0.25, min: -1, max: 1), -0.5))
            check("law: the normalised input is clamped to 0 … 1",
                  ControlTargetLaw.units(forNormalized: -3, min: -96, max: 0) == -96 && ControlTargetLaw.units(forNormalized: 9, min: -96, max: 0) == 0)
            check("law: units → normalised is the inverse, clamped",
                  near(ControlTargetLaw.normalized(forUnits: -48, min: -96, max: 0), 0.5)
                  && ControlTargetLaw.normalized(forUnits: 12, min: -96, max: 0) == 1
                  && ControlTargetLaw.normalized(forUnits: -200, min: -96, max: 0) == 0
                  && near(ControlTargetLaw.normalized(forUnits: -12, min: 0, max: -24), 0.5))
            check("law: a travel with equal ends has no inverse (0)", ControlTargetLaw.normalized(forUnits: 3, min: 3, max: 3) == 0)
            var worst: Float = 0
            for c in 0...127 {
                let u = ControlTargetLaw.units(forNormalized: Float(c) / 127, min: -96, max: 0)
                worst = max(worst, abs(ControlTargetLaw.normalized(forUnits: u, min: -96, max: 0) - Float(c) / 127))
            }
            check("law: units → normalised → units is stable over a CC's 128 values", worst < 1e-5, "\(worst)")

            // What a mapping's ends may be set to.
            check("limits: volume -96 … 40, send -60 … the send's ceiling, pan -1 … 1, plugin 0 … 1",
                  ControlTargetLaw.limits(for: vol) == -96...40 && ControlTargetLaw.limits(for: send) == sendMinDb...sendMaxDb
                  && ControlTargetLaw.limits(for: pan) == -1...1 && ControlTargetLaw.limits(for: plug) == 0...1
                  && ControlTargetLaw.limits(for: stem) == 0...1)
            check("limits: the DEFAULT range is always inside the limits",
                  [vol, send, pan, plug, stem].allSatisfy { t in
                      let d = ControlTargetLaw.defaultRange(for: t)!, l = ControlTargetLaw.limits(for: t)!
                      return l.contains(d.min) && l.contains(d.max) })
            check("limits: none for a switch or an action",
                  ControlTargetLaw.limits(for: .objectSwitch(objectID: objectID, kind: .mute)) == nil
                  && ControlTargetLaw.limits(for: .action(.transportPlay)) == nil)
        }

        // MARK: 7. The document — key, format 40, absent = none

        do {
            let cc = ControlSource.midiCC(device: twister, channel: 1, number: 20)
            let mappings = [
                ControlMapping(source: cc, target: .param(objectID: objectID, ref: .volume), minValue: -24, maxValue: 0),
                ControlMapping(source: .midiCC(device: twister, channel: 2, number: 20),
                               target: .stemPlugin(stemID: stemID, pluginKey: pluginKey, paramID: "gain")),
                ControlMapping(source: .key(KeyChord(keyCode: 96, modifiers: [.option], display: "⌥F5")),
                               target: .action(.transportPlayStop), mode: .toggle),
            ]
            let doc = ProjectDocument(items: [], stems: nil, controlMappings: mappings)
            let data = try! encoder.encode(doc)
            let top = (try! JSONSerialization.jsonObject(with: data)) as! [String: Any]
            check("document: the session is format 41", SessionSchema.formatVersion == 41 && top["version"] as? Int == 41)
            check("document: the key is `controlMappings`, an array of 3", (top["controlMappings"] as? [Any])?.count == 3)
            let back = try! decoder.decode(ProjectDocument.self, from: data)
            check("document: round trip keeps every mapping, in order", back.controlMappings == mappings)
            check("document: the key survives a key's label too", {
                if case .key(let c)? = back.controlMappings?[2].source { return c.display == "⌥F5" }
                return false
            }())

            let none = try! JSONSerialization.jsonObject(with: try! encoder.encode(ProjectDocument(items: [], stems: nil))) as! [String: Any]
            check("document: no mapping writes NO key", none["controlMappings"] == nil)
            // A file written by format 39 has no key at all.
            let v39 = #"{"version":39,"items":[]}"#
            check("document: a format 39 file reads with no mappings",
                  (try? decoder.decode(ProjectDocument.self, from: Data(v39.utf8)))?.controlMappings == nil)
            check("document: the notice describes the key and the format",
                  SessionSchema.note.contains { $0.hasPrefix("controlMappings (format 40") } && SessionSchema.note[0].contains("format 41"))
        }

        // MARK: 8. A plugin-id repair moves the mappings aimed at the re-keyed plugin

        do {
            func plugin(id: UUID = UUID()) -> ObjectPlugin {
                ObjectPlugin(id: id, name: "EQ", manufacturer: "Objekat", identifier: "eq",
                             formatName: "TracktionInternal", isEnabled: true, stateXML: "<state/>",
                             linkGroupID: nil, colorIndex: 3)
            }
            func clip(id: UUID = UUID(), plugins: [ObjectPlugin]) -> SoundObject {
                SoundObject(id: id, startTime: 0, duration: 4, lane: 0, plugins: plugins,
                            kind: .clip(filePath: "a.wav", sourceOffset: 0, fileDuration: 4, speedRatio: 1, isReversed: false))
            }
            let shared = UUID()
            let a = clip(plugins: [plugin(id: shared)]), b = clip(plugins: [plugin(id: shared)])
            let busPlugin = UUID()
            let stemA = Stem(id: UUID(), name: "Bus", colorIndex: 0, format: .stereo, plugins: [plugin(id: busPlugin)])
            let stemB = Stem(id: UUID(), name: "Bus 2", colorIndex: 1, format: .stereo, plugins: [plugin(id: busPlugin)])
            let cc = ControlSource.midiCC(device: twister, channel: 1, number: 1)

            let onA = ControlMapping(source: cc, target: .param(objectID: a.id, ref: .plugin(pluginKey: shared, paramID: "freq")))
            let onB = ControlMapping(source: cc, target: .param(objectID: b.id, ref: .plugin(pluginKey: shared, paramID: "freq")))
            let onStemA = ControlMapping(source: cc, target: .stemPlugin(stemID: stemA.id, pluginKey: busPlugin, paramID: "gain"))
            let onStemB = ControlMapping(source: cc, target: .stemPlugin(stemID: stemB.id, pluginKey: busPlugin, paramID: "gain"))
            let volume = ControlMapping(source: cc, target: .param(objectID: b.id, ref: .volume))
            let mute = ControlMapping(source: cc, target: .objectSwitch(objectID: b.id, kind: .mute))
            let act = ControlMapping(source: cc, target: .action(.transportPlay))
            let all = [onA, onB, onStemA, onStemB, volume, mute, act]

            let fixed = PluginIDUniqueness.deduplicated(items: [a, b], stems: [stemA, stemB])
            check("repair: the second host of each shared id was re-keyed (two repairs)", fixed.repairs.count == 2)
            let newB = fixed.items[1].plugins[0].id, newStemB = fixed.stems[1].plugins[0].id
            check("repair: the table is host → old id → new id, only for the hosts that re-keyed",
                  fixed.hostRemaps[b.id]?[shared] == newB && fixed.hostRemaps[stemB.id]?[busPlugin] == newStemB
                  && fixed.hostRemaps[a.id] == nil && fixed.hostRemaps[stemA.id] == nil)

            let moved = PluginIDUniqueness.remapped(all, hostRemaps: fixed.hostRemaps)
            check("repair: a mapping on the host that KEPT the id does not move", moved[0] == onA && moved[2] == onStemA)
            check("repair: a plugin parameter of the re-keyed object follows to the new id",
                  moved[1].target == .param(objectID: b.id, ref: .plugin(pluginKey: newB, paramID: "freq")))
            check("repair: a plugin of the re-keyed BUS follows too",
                  moved[3].target == .stemPlugin(stemID: stemB.id, pluginKey: newStemB, paramID: "gain"))
            check("repair: everything else — volume, mute, action — is left alone",
                  moved[4] == volume && moved[5] == mute && moved[6] == act)
            check("repair: ids and sources of the moved mappings are untouched",
                  moved.map(\.id) == all.map(\.id) && moved.map(\.source) == all.map(\.source))
            check("repair: nothing to remap = the same list", PluginIDUniqueness.remapped(all, hostRemaps: [:]) == all)
            check("repair: a mapping naming ANOTHER host's plugin id is not moved by this host's table",
                  PluginIDUniqueness.remapped([ControlMapping(source: cc, target: .param(objectID: a.id, ref: .plugin(pluginKey: shared, paramID: "x")))],
                                              hostRemaps: fixed.hostRemaps)[0].target
                  == .param(objectID: a.id, ref: .plugin(pluginKey: shared, paramID: "x")))
            check("repair: a project with no duplicate yields an empty table",
                  PluginIDUniqueness.deduplicated(items: [clip(plugins: [plugin()])], stems: []).hostRemaps.isEmpty)
        }

        print("\n\(total - fails.count)/\(total) passed")
        if !fails.isEmpty {
            print("FAILURES:")
            for f in fails { print(" - \(f)") }
            exit(1)
        }
    }
}
