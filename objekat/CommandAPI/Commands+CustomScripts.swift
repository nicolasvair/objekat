import AppKit
import Foundation

/// Custom scripts (@see CustomScripts): the sheet's doors for a script or a test (`custom_script.*`), and what a running
/// script adds to the API, identified by the `token` it finds in `OBJEKAT_SCRIPT_TOKEN`. Nothing here is an edit: `undo:
/// .none`; a binding is project state, marks the project modified.
extension CommandRegistry {

    func registerCustomScriptCommands() {

        @MainActor func session(_ p: CommandParams) throws -> CustomScripts.Session {
            let token = try p.string("token")
            guard let s = CustomScripts.shared.session(token: token) else {
                throw CommandError(code: .not_found, message: "no running custom script with this token")
            }
            // This connection is the script's: its edits coalesce their undo like a controller's.
            CustomScripts.shared.adopt(connection: CommandCallContext.caller, token: token)
            return s
        }

        @MainActor func script(_ p: CommandParams) throws -> CustomScript {
            let name = try p.string("script")
            guard let s = CustomScripts.shared.script(name) else {
                throw CommandError(code: .not_found, message: "no custom script in folder '\(name)'")
            }
            return s
        }

        @MainActor func edit(_ folder: String, _ change: (inout CustomScriptBinding) -> Void) throws {
            let vm = try CommandContext.shared.requireViewModel()
            vm.editCustomScriptBinding(folder, change)
        }

        func eventJSON(_ item: CustomScripts.Item) -> JSONValue {
            if let d = item.device {
                return .object(["seq": .int(item.seq), "type": "device", "device": .string(d.name), "present": .bool(d.present)])
            }
            guard let e = item.event else { return .object(["seq": .int(item.seq)]) }
            var o: [String: JSONValue] = ["seq": .int(item.seq), "source": Self.controlSourceJSON(e.source),
                                          "control": .stringOrNull(item.control),
                                          "raw": e.raw.map { JSONValue.int($0) } ?? .null,
                                          "timestamp": .number(e.timestamp)]
            switch e.payload {
            case .value(let v): o["type"] = "value"; o["value"] = .number(Double(v))
            case .press(let v): o["type"] = "press"; o["value"] = .number(Double(v)); o["velocity"] = .number(Double(v))
            case .release:      o["type"] = "release"; o["value"] = .number(0)
            }
            return .object(o)
        }

        @MainActor func scriptJSON(_ s: CustomScript, vm: EditViewModel?) -> JSONValue {
            let cs = CustomScripts.shared
            let b = vm?.customScriptBindings[s.id] ?? CustomScriptBinding()
            let running = cs.runningSession(folder: s.id)
            let r = cs.records[s.id] ?? CustomScripts.Record()
            let inputs = vm.map { cs.presentInputs(of: s, binding: b, vm: $0) } ?? []
            let status: String = !s.isAvailable ? "unavailable" : !b.enabled ? "off" : running != nil ? "running"
                : r.waitsForReplug ? "crashed" : "waiting"
            var controls: [String: JSONValue] = [:]
            for name in Set(s.controlNames).union(b.controls.keys) {
                controls[name] = b.controls[name].map { Self.controlSourceJSON($0) } ?? .null
            }
            return .object(["folder": .string(s.id), "name": .string(s.displayName),
                            "description": .stringOrNull(s.manifest.description),
                            "path": .string(s.folder.path), "executable": .string(s.executableURL.path),
                            "unavailable": .stringOrNull(s.unavailableReason),
                            "enabled": .bool(b.enabled), "status": .string(status),
                            "controls": .object(controls),
                            "declared_controls": .array(s.controlNames.map { .string($0) }),
                            "devices": .array(b.devices.map { .object(["id": .string($0.id), "name": .string($0.name)]) }),
                            "osc": .array(b.oscPrefixes.map { .string($0) }),
                            "serial": .stringOrNull(s.manifest.serial),
                            "inputs": .array(inputs.sorted().map { .string($0) }),
                            "running": .bool(running != nil),
                            "pid": running.map { .int(Int($0.process.processIdentifier)) } ?? .null,
                            "delivered": .int(running?.delivered ?? 0),
                            "launches": .int(r.launches), "stops": .int(r.stops), "failures": .int(r.failures),
                            "last_exit": r.lastExit.map { .int(Int($0)) } ?? .null,
                            "waits_for_replug": .bool(r.waitsForReplug)])
        }

        register("custom_script.list",
                 summary: "The custom scripts (folder `Custom Scripts/`): each one's bindings in this project (named controls, "
                        + "whole devices, OSC prefixes), switch, status (off | waiting | running | crashed | unavailable), "
                        + "inputs present, launches / stops / failures. `learning`: the named control waiting for its learn.",
                 params: [], undo: .none) { _ in
            let cs = CustomScripts.shared
            let vm = CommandContext.shared.viewModel
            return .object(["enabled": .bool(cs.enabled), "folder": .string(CustomScripts.directory.path),
                            "scripts": .array(cs.scripts.map { scriptJSON($0, vm: vm) }),
                            "errors": .array(cs.loadErrors.map { .string($0) }),
                            "learning": cs.learnTarget.map { .object(["script": .string($0.folder), "control": .string($0.control)]) } ?? .null,
                            "unplugged": .array(cs.simulatedUnplugged.sorted().map { .string($0) }),
                            "midi_sent": .int(cs.midiSent)])
        }

        register("custom_script.reload", summary: "Rereads the folder (running scripts are stopped, then relaunched as due).",
                 params: [], undo: .none) { _ in
            CustomScripts.shared.reload()
            return .object(["count": .int(CustomScripts.shared.scripts.count)])
        }

        register("custom_script.set_enabled",
                 summary: "Switches a script on or off in this project. Either way it is (re)launched as due: switching it "
                        + "on after a crash relaunches it.",
                 params: [ParamSpec("script", "string", "Its folder name."), ParamSpec("enabled", "bool", "On.")],
                 undo: .none) { p in
            let s = try script(p)
            let on = try p.bool("enabled")
            try edit(s.id) { $0.enabled = on }
            CustomScripts.shared.restart(folder: s.id)
            return scriptJSON(s, vm: CommandContext.shared.viewModel)
        }

        register("custom_script.bind",
                 summary: "Binds a named control to a source ({type: midiCC|midiNote, device, channel, number|note} or {type: "
                        + "osc, address}), replacing its binding. `source` null unbinds it.",
                 params: [ParamSpec("script", "string", "Its folder name."), ParamSpec("control", "string", "The name."),
                          ParamSpec("source", "source", required: false, "The source; null or absent unbinds.")],
                 undo: .none) { p in
            let s = try script(p)
            let name = try p.string("control")
            guard !name.isEmpty else { throw CommandError(code: .bad_params, message: "'control' is empty") }
            var source: ControlSource? = nil
            if let raw = p.raw["source"], raw != .null {
                source = try Self.controlSource(from: raw)
                if case .key = source! { throw CommandError(code: .bad_params, message: "a custom script takes MIDI or OSC") }
            }
            try edit(s.id) { b in if let source { b.controls[name] = source } else { b.controls.removeValue(forKey: name) } }
            return scriptJSON(s, vm: CommandContext.shared.viewModel)
        }

        register("custom_script.learn",
                 summary: "Waits for the next MIDI note / CC or OSC message (anywhere) and binds it to the named control. "
                        + "`cancel: true` stops waiting. Meanwhile every MIDI message is consumed (as in mapping mode).",
                 params: [ParamSpec("script", "string", required: false, "Its folder name."),
                          ParamSpec("control", "string", required: false, "The name."),
                          ParamSpec("cancel", "bool", required: false, "Stop waiting.")],
                 undo: .none) { p in
            if try p.bool("cancel", or: false) {
                CustomScripts.shared.stopLearning()
                return .object(["learning": .null])
            }
            let s = try script(p)
            let name = try p.string("control")
            CustomScripts.shared.startLearning(folder: s.id, control: name)
            return .object(["learning": .object(["script": .string(s.id), "control": .string(name)])])
        }

        register("custom_script.set_devices",
                 summary: "The whole MIDI devices bound raw to a script: all their notes and CCs go to it. Replaces the list.",
                 params: [ParamSpec("script", "string", "Its folder name."),
                          ParamSpec("devices", "array", "[{id, name}] or names.")],
                 undo: .none) { p in
            let s = try script(p)
            let vm = try CommandContext.shared.requireViewModel()
            var refs: [MidiDeviceRef] = []
            for raw in try p.array("devices") {
                if let n = raw.stringValue {
                    let live = vm.midiInputs.first { $0.name == n }
                    refs.append(MidiDeviceRef(id: live?.id ?? n, name: n))
                } else if let o = raw.objectValue, let n = o["name"]?.stringValue {
                    refs.append(MidiDeviceRef(id: o["id"]?.stringValue ?? n, name: n))
                } else {
                    throw CommandError(code: .bad_params, message: "a device is a name or {id, name}")
                }
            }
            try edit(s.id) { $0.devices = refs }
            return scriptJSON(s, vm: vm)
        }

        register("custom_script.set_osc",
                 summary: "The OSC addresses bound raw to a script: an exact address, or a prefix ending in / or *. Replaces.",
                 params: [ParamSpec("script", "string", "Its folder name."), ParamSpec("prefixes", "array<string>", "")],
                 undo: .none) { p in
            let s = try script(p)
            let list = try p.array("prefixes").compactMap(\.stringValue)
            guard list.allSatisfy({ $0.hasPrefix("/") }) else {
                throw CommandError(code: .bad_params, message: "an OSC address starts with /")
            }
            try edit(s.id) { $0.oscPrefixes = list }
            return scriptJSON(s, vm: CommandContext.shared.viewModel)
        }

        register("custom_script.new",
                 summary: "Creates a script folder from the template (manifest + script.py) and answers it.",
                 params: [ParamSpec("name", "string", "Its name.")], undo: .none) { p in
            let folder = try CustomScripts.shared.create(named: try p.string("name"))
            return .object(["folder": .string(folder.lastPathComponent), "path": .string(folder.path)])
        }

        register("custom_script.log",
                 summary: "The last lines a script printed (stdout and stderr), with the app's own [objekat] lines.",
                 params: [ParamSpec("script", "string", "Its folder name."),
                          ParamSpec("clear", "bool", required: false, "Empty it after reading.")],
                 undo: .none) { p in
            let s = try script(p)
            let lines = CustomScripts.shared.logs[s.id] ?? []
            if try p.bool("clear", or: false) { CustomScripts.shared.clearLog(s.id) }
            return .object(["lines": .array(lines.map { .string($0) })])
        }

        register("control.events.wait",
                 summary: "Long poll for a running custom script: what its bindings received after `since` (a seq), oldest "
                        + "first — {type: value|press|release, value 0…1, control (the name, or null for a raw binding), "
                        + "source, raw} — and {type: device, device, present} when an input comes or goes. Answers as soon "
                        + "as there is one, or at the timeout with none. `dropped` counts what overflowed (1024).",
                 params: [ParamSpec("token", "string", "OBJEKAT_SCRIPT_TOKEN."),
                          ParamSpec("since", "int", required: false, "The last seq read (default 0)."),
                          ParamSpec("timeout_ms", "int", required: false, "At most 5000 (default 1000).")],
                 undo: .none) { p in
            let token = try session(p).token
            let since = try p.int("since", or: 0)
            let budget = CompatDuration.milliseconds(min(5000, max(0, try p.int("timeout_ms", or: 1000))))
            let started = CompatClock.now
            while true {
                guard let s = CustomScripts.shared.sessions[token], !s.stopping else {
                    throw CommandError(code: .not_found, message: "the custom script has ended")
                }
                let items = CustomScripts.shared.events(token: token, since: since)
                if !items.isEmpty || CompatClock.now - started >= budget {
                    return .object(["events": .array(items.map(eventJSON)), "last": .int(s.seq),
                                    "dropped": .int(s.dropped)])
                }
                try? await Task.compatSleep(.milliseconds(5))
            }
        }

        register("control.send",
                 summary: "A running custom script lights a NAMED control back: a CC gets value × 127, a note is on at ≥ 0.5, "
                        + "an OSC address gets the float. `delivered` false = unbound, or nowhere to send.",
                 params: [ParamSpec("token", "string", "OBJEKAT_SCRIPT_TOKEN."),
                          ParamSpec("control", "string", "The name."),
                          ParamSpec("value", "number", "0…1.")],
                 undo: .none) { p in
            let s = try session(p)
            let vm = try CommandContext.shared.requireViewModel()
            let name = try p.string("control")
            let asked = try p.double("value")
            let value = max(0, min(1, asked))
            CommandQuestion.noteLimit("value", asked: asked, kept: value)
            guard let source = vm.customScriptBindings[s.folder]?.controls[name] else {
                return .object(["delivered": .bool(false), "reason": "unbound"])
            }
            return .object(["delivered": .bool(vm.sendToControlSource(source, value: value))])
        }

        register("midi.out.send",
                 summary: "Sends one raw MIDI message to an output, by name (default, with a token: the script's first bound "
                        + "device). `delivered` false = no such output.",
                 params: [ParamSpec("token", "string", required: false, "OBJEKAT_SCRIPT_TOKEN (gives the default device)."),
                          ParamSpec("device", "string", required: false, "The output's name."),
                          ParamSpec("status", "int", "Status byte, 128…255."),
                          ParamSpec("data1", "int", "0…127."),
                          ParamSpec("data2", "int", required: false, "0…127 (default 0).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            var name = try p.optionalString("device")
            if name == nil, p.raw["token"] != nil {
                let s = try session(p)
                let b = vm.customScriptBindings[s.folder]
                name = b?.devices.first?.name ?? b?.controls.values.compactMap { ControlFeedbackMath.device(of: $0)?.name }.sorted().first
            }
            guard let name else { throw CommandError(code: .bad_params, message: "'device' is required (no bound device)") }
            let status = try p.int("status"), d1 = try p.int("data1"), d2 = try p.int("data2", or: 0)
            guard (128...255).contains(status), (0...127).contains(d1), (0...127).contains(d2) else {
                throw CommandError(code: .bad_params, message: "status 128…255, data1/data2 0…127")
            }
            let (output, delivered) = vm.sendMidi(toOutputNamed: name, status: status, data1: d1, data2: d2)
            CustomScripts.shared.midiSent += 1
            return .object(["output": .stringOrNull(output), "delivered": .bool(delivered)])
        }

        register("midi.virtual.plug",
                 summary: "TEST: the custom-script supervisor takes a MIDI input (or a serial port) as unplugged (connected "
                        + "false) or plugged back (true). Only the supervisor is fooled — the input itself stays open.",
                 params: [ParamSpec("device", "string", "The input's name."),
                          ParamSpec("connected", "bool", "false = unplugged.")],
                 undo: .none) { p in
            let name = try p.string("device")
            let cs = CustomScripts.shared
            if try p.bool("connected") { cs.simulatedUnplugged.remove(name) } else { cs.simulatedUnplugged.insert(name) }
            cs.reconcile()
            return .object(["unplugged": .array(cs.simulatedUnplugged.sorted().map { .string($0) })])
        }
    }
}

/// OSC (step 4): the project's settings, the helper's state, sending. @see OSCBridge.
extension CommandRegistry {

    func registerOSCCommands() {

        func status() -> JSONValue {
            let b = OSCBridge.shared, s = b.settings
            return .object(["enabled": .bool(s.enabled), "listen_port": .int(s.listenPort), "reply_port": .int(s.replyPort),
                            "running": .bool(b.running), "ready": .bool(b.ready),
                            "pid": b.pid.map { .int(Int($0)) } ?? .null,
                            "launches": .int(b.launches), "restarts": .int(b.restarts),
                            "received": .int(b.received), "sent": .int(b.sent),
                            "last_sender": .stringOrNull(b.lastSender), "error": .stringOrNull(b.lastError),
                            "recent": .object(b.recent.mapValues { .number(Double($0)) })])
        }

        register("osc.status",
                 summary: "The project's OSC settings and the helper process: running, ready (port bound), pid, launches, "
                        + "restarts after a crash, messages received / sent, the last sender (where feedback goes), the "
                        + "error (a taken port: `bind`), the last value of each address heard.",
                 params: [], undo: .none) { _ in status() }

        register("osc.settings",
                 summary: "Sets the project's OSC (saved with it, outside the undo, marks it modified): listening on/off, the "
                        + "UDP port listened to, the port values are sent back to. Answers like `osc.status`.",
                 params: [ParamSpec("enabled", "bool", required: false, "Listen."),
                          ParamSpec("listen_port", "int", required: false, "1…65535 (default 8000)."),
                          ParamSpec("reply_port", "int", required: false, "1…65535 (default 9000).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            var s = vm.oscSettings
            if p.raw["enabled"] != nil { s.enabled = try p.bool("enabled") }
            for (key, path) in [("listen_port", \OSCSettings.listenPort), ("reply_port", \OSCSettings.replyPort)] {
                guard p.raw[key] != nil else { continue }
                let v = try p.int(key)
                guard (1...65535).contains(v) else { throw CommandError(code: .bad_params, message: "'\(key)' 1…65535") }
                s[keyPath: path] = v
            }
            if s != vm.oscSettings { vm.oscSettings = s; vm.isDirty = true }
            return status()
        }

        register("osc.send",
                 summary: "Sends one OSC message from the listening socket. Arguments: numbers go as floats, strings as "
                        + "strings, {\"i\": n} as an int32. Default destination: the last sender, on the reply port. "
                        + "`delivered` false = OSC off or nobody to send to.",
                 params: [ParamSpec("address", "string", "« /1/fader1 »."),
                          ParamSpec("args", "array", required: false, "The arguments."),
                          ParamSpec("host", "string", required: false, "IPv4 (default: the last sender)."),
                          ParamSpec("port", "int", required: false, "Default: the reply port.")],
                 undo: .none) { p in
            let address = try p.string("address")
            guard address.hasPrefix("/") else { throw CommandError(code: .bad_params, message: "an OSC address starts with /") }
            let args: [Any] = (p.raw["args"]?.arrayValue ?? []).compactMap { v in
                if let n = v.doubleValue { return n }
                if let s = v.stringValue { return s }
                if let i = v.objectValue?["i"]?.intValue { return ["i": i] }
                if let b = v.boolValue { return b }
                return nil
            }
            let ok = OSCBridge.shared.send(address: address, args: args, host: try p.optionalString("host"),
                                           port: try p.optionalInt("port"))
            return .object(["delivered": .bool(ok)])
        }

        register("osc.helper_kill",
                 summary: "TEST: kills the OSC helper process (SIGKILL), as a crash would; the bridge relaunches it.",
                 params: [], undo: .none) { _ in
            OSCBridge.shared.killHelperForTest()
            return .object(["ok": .bool(true)])
        }
    }
}
