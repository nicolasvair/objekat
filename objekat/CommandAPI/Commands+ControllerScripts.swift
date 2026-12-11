import Foundation

/// Controller scripts (@see ControllerScripts): what a script launched for its device adds to the API. Identified by the
/// `token` it finds in `OBJEKAT_SCRIPT_TOKEN`. Nothing here is an edit: `undo: .none`.
extension CommandRegistry {

    func registerControllerScriptCommands() {

        @MainActor func session(_ p: CommandParams) throws -> ControllerScripts.Session {
            let token = try p.string("token")
            guard let s = ControllerScripts.shared.session(token: token) else {
                throw CommandError(code: .not_found, message: "no running controller script with this token")
            }
            return s
        }

        func eventJSON(_ item: ControllerScripts.Item) -> JSONValue {
            let e = item.event
            var o: [String: JSONValue] = ["seq": .int(item.seq), "source": Self.controlSourceJSON(e.source),
                                          "raw": e.raw.map { JSONValue.int($0) } ?? .null,
                                          "timestamp": .number(e.timestamp)]
            switch e.payload {
            case .value(let v): o["type"] = "value"; o["value"] = .number(Double(v))
            case .press(let v): o["type"] = "press"; o["velocity"] = .number(Double(v))
            case .release:      o["type"] = "release"
            }
            return .object(o)
        }

        register("control.claim",
                 summary: "A controller script takes controls for itself: what they send is consumed by the engine's filter "
                        + "(no instrument, no recording), the user's mappings on them are set aside, their automatic LED "
                        + "feedback stops; their events queue up for `control.events.wait`. REPLACES what the script held "
                        + "(an empty list lets everything go). Released when the script ends.",
                 params: [ParamSpec("token", "string", "OBJEKAT_SCRIPT_TOKEN."),
                          ParamSpec("sources", "array<source>",
                                    "The sources, as `mapping.add` takes them ({type: midiCC|midiNote|key, …}). A MIDI "
                                  + "source with no `device` is on the script's own device.")],
                 undo: .none) { p in
            let s = try session(p)
            let vm = try CommandContext.shared.requireViewModel()
            let own = vm.midiInputs.first { $0.name == s.device }
            var sources: [ControlSource] = []
            for raw in try p.array("sources") {
                var raw = raw
                if var o = raw.objectValue, o["type"]?.stringValue?.hasPrefix("midi") == true, o["device"] == nil {
                    guard let own else { throw CommandError(code: .invalid_state, message: "the script's device is not there") }
                    o["device"] = .object(["id": .string(own.id), "name": .string(own.name)])
                    raw = .object(o)
                }
                sources.append(try Self.controlSource(from: raw))
            }
            ControllerScripts.shared.setClaims(sources, token: s.token)
            return .object(["claimed": .int(sources.count),
                            "sources": .array(sources.map { Self.controlSourceJSON($0) })])
        }

        register("control.events.wait",
                 summary: "Long poll: the events of the claimed controls after `since` (a seq), oldest first. Answers as "
                        + "soon as there is one, or at the timeout with none (no error — loop). Reading `since` = n "
                        + "forgets everything up to n. `dropped` counts what overflowed the queue (1024).",
                 params: [ParamSpec("token", "string", "OBJEKAT_SCRIPT_TOKEN."),
                          ParamSpec("since", "int", required: false, "The last seq read (default 0)."),
                          ParamSpec("timeout_ms", "int", required: false, "At most 5000 (default 1000).")],
                 undo: .none) { p in
            let token = try session(p).token
            let since = try p.int("since", or: 0)
            let budget = CompatDuration.milliseconds(min(5000, max(0, try p.int("timeout_ms", or: 1000))))
            let started = CompatClock.now
            while true {
                guard let s = ControllerScripts.shared.sessions[token], !s.stopping else {
                    throw CommandError(code: .not_found, message: "the controller script has ended")
                }
                let items = ControllerScripts.shared.events(token: token, since: since)
                if !items.isEmpty || CompatClock.now - started >= budget {
                    return .object(["events": .array(items.map(eventJSON)), "last": .int(s.seq),
                                    "dropped": .int(s.dropped)])
                }
                try? await Task.compatSleep(.milliseconds(5))
            }
        }

        register("midi.out.send",
                 summary: "Sends one MIDI message to an output (default: the output named like the script's device — "
                        + "its LEDs). `delivered` false = no such output.",
                 params: [ParamSpec("token", "string", required: false, "OBJEKAT_SCRIPT_TOKEN (gives the default device)."),
                          ParamSpec("device", "string", required: false, "The output's name (default: the script's device)."),
                          ParamSpec("status", "int", "Status byte, 128…255."),
                          ParamSpec("data1", "int", "0…127."),
                          ParamSpec("data2", "int", required: false, "0…127 (default 0).")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            var name = try p.optionalString("device")
            if name == nil, p.raw["token"] != nil { name = try session(p).device }
            guard let name else { throw CommandError(code: .bad_params, message: "'device' or 'token' is required") }
            let status = try p.int("status"), d1 = try p.int("data1"), d2 = try p.int("data2", or: 0)
            guard (128...255).contains(status), (0...127).contains(d1), (0...127).contains(d2) else {
                throw CommandError(code: .bad_params, message: "status 128…255, data1/data2 0…127")
            }
            guard let engine = vm.engine else { throw CommandError(code: .invalid_state, message: "no engine") }
            let outs = engine.midiOutputDevices().compactMap { d -> (identifier: String, name: String)? in
                guard let i = d["identifier"], let n = d["name"] else { return nil }
                return (i, n)
            }
            let output = ControlFeedbackMath.outputIdentifier(forDeviceNamed: name, in: outs)
            var delivered = false
            if let output {
                delivered = engine.sendMidi(toOutput: output, status: Int32(status), data1: Int32(d1), data2: Int32(d2))
            }
            ControllerScripts.shared.midiSent += 1
            return .object(["output": .stringOrNull(output), "delivered": .bool(delivered)])
        }

        register("controller.scripts",
                 summary: "The controller scripts: each one's device, whether it runs, its claims, launches / stops / "
                        + "failures, and whether it waits for its device to be plugged in again after a crash.",
                 params: [], undo: .none) { _ in
            let cs = ControllerScripts.shared
            let list = ScriptPluginRegistry.shared.plugins.filter { $0.manifest.isDeviceScript }.map { plugin -> JSONValue in
                let name = plugin.folder.lastPathComponent
                let running = cs.sessions.values.first { $0.folderName == name && !$0.stopping }
                let r = cs.records[name] ?? ControllerScripts.Record()
                return .object(["folder": .string(name), "name": .string(plugin.displayName),
                                "controller": .stringOrNull(plugin.manifest.controller),
                                "serial": .stringOrNull(plugin.manifest.serial),
                                "device": .stringOrNull(running?.device),
                                "running": .bool(running != nil),
                                "pid": running.map { .int(Int($0.process.processIdentifier)) } ?? .null,
                                "claims": .int(running?.claims.count ?? 0),
                                "delivered": .int(running?.delivered ?? 0),
                                "launches": .int(r.launches), "stops": .int(r.stops), "failures": .int(r.failures),
                                "last_exit": r.lastExit.map { .int(Int($0)) } ?? .null,
                                "waits_for_replug": .bool(r.waitsForReplug)])
            }
            return .object(["enabled": .bool(cs.enabled), "scripts": .array(list),
                            "unplugged": .array(cs.simulatedUnplugged.sorted().map { .string($0) }),
                            "midi_sent": .int(cs.midiSent)])
        }

        register("midi.virtual.plug",
                 summary: "TEST: the controller-script supervisor takes a MIDI input as unplugged (connected false) or "
                        + "plugged back (true). Only the supervisor is fooled — the input itself stays open.",
                 params: [ParamSpec("device", "string", "The input's name."),
                          ParamSpec("connected", "bool", "false = unplugged.")],
                 undo: .none) { p in
            let name = try p.string("device")
            let cs = ControllerScripts.shared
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
