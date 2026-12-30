import Foundation

// MARK: - The audio device family

/// `audio.status` reads the SAME `AudioDeviceStatus` the window's subtitle reads (@see
/// `EditViewModel.updateWindowSubtitle`) — a script can never be told something the title bar
/// does not also show. `audio.devices` lists what the engine offers; the three `audio.set_*`
/// touch the REAL hardware through the engine's existing setters (never
/// `AudioOutputDevice.shared` — a script must not write the user's persisted choice) and wait
/// for `AudioDeviceStatus.generation` to move before answering, so a caller never reads a
/// half-applied change.
extension CommandRegistry {

    func registerAudioCommands() {

        register("audio.status",
                 summary: """
                 The audio device really in use — cached (what the title bar shows) alongside \
                 `live` (read from the engine at this instant), so a script can prove the two \
                 agree. `device: null` means no output device is OPEN (--no-audio, or the open \
                 failed) — never a lie about a device that merely isn't playing.
                 """,
                 undo: .none) { _ in
            Self.audioStatusPayload()
        }

        register("audio.devices",
                 summary: "The engine's output devices, sample rates and buffer sizes — " +
                          "re-scanned live, so a device freshly plugged in is already there.",
                 undo: .none) { _ in
            let engine = try CommandContext.shared.requireEngine()
            return .object([
                "outputs": .array(engine.availableOutputDevices().map { .string($0) }),
                "inputs": Self.inputDevicesPayload(engine),
                "sample_rates": .array(engine.availableSampleRates().map { .number($0.doubleValue) }),
                "buffer_sizes": .array(engine.availableBufferSizes().map { .int($0.intValue) }),
            ])
        }

        // The card, its rate and its buffer stay as they are during a recording (M-AUD-07).
        register("audio.set_buffer_size",
                 summary: "Sets the CURRENT device's buffer size (latency). Touches the real " +
                          "hardware. Not remembered: the next launch takes the size last chosen in the menu.",
                 params: [ParamSpec("frames", "int", "One of `audio.devices.buffer_sizes`.")],
                 undo: .none) { p in
            let engine = try CommandContext.shared.requireEngine()
            let frames = try p.int("frames")
            let available = engine.availableBufferSizes().map { $0.intValue }
            guard available.contains(frames) else {
                throw CommandError(code: .bad_params,
                                   message: "frames \(frames) not in the device's available " +
                                            "list \(available)")
            }
            let before = AudioDeviceStatus.shared.generation
            try Self.requireCardFree(.buffer)
            AudioLockKeeper.shared.noteBuffer(frames)
            engine.setBufferSize(frames)
            AudioLockKeeper.shared.chosen()
            let settled = await Self.awaitDeviceSettled(from: before)
            return Self.audioStatusPayload(settled: settled)
        }

        register("audio.set_sample_rate",
                 summary: "Sets the CURRENT device's nominal sample rate — for the WHOLE " +
                          "system (CoreAudio), not only for OBJEKAT. Touches the real hardware.",
                 params: [ParamSpec("hz", "number", "One of `audio.devices.sample_rates`.")],
                 undo: .none) { p in
            let engine = try CommandContext.shared.requireEngine()
            let hz = try p.double("hz")
            let available = engine.availableSampleRates().map { $0.doubleValue }
            guard available.contains(hz) else {
                throw CommandError(code: .bad_params,
                                   message: "hz \(hz) not in the device's available list \(available)")
            }
            let before = AudioDeviceStatus.shared.generation
            try Self.requireCardFree(.rate)
            engine.setSampleRate(hz)
            AudioLockKeeper.shared.chosen(rate: true)
            let settled = await Self.awaitDeviceSettled(from: before)
            return Self.audioStatusPayload(settled: settled)
        }

        register("audio.set_device",
                 summary: "Switches the output device. Touches the real hardware. Not " +
                          "remembered, like every choice of a script. The new card keeps the sample rate it " +
                          "already runs at (`rate_decision: adopt`); only a rate unusable for " +
                          "OBJEKAT (outside 22.05-192 kHz, or not offered by the card) is " +
                          "changed (`fallback`, `device_rate_before` says what it was).",
                 params: [ParamSpec("name", "string", "One of `audio.devices.outputs`.")],
                 undo: .none) { p in
            let engine = try CommandContext.shared.requireEngine()
            let name = try p.string("name")
            guard engine.availableOutputDevices().contains(name) else {
                throw CommandError(code: .bad_params,
                                   message: "'\(name)' not in the device's available list")
            }
            let before = AudioDeviceStatus.shared.generation
            try Self.requireCardFree(.output)
            engine.setOutputDevice(name)
            AudioLockKeeper.shared.chosen()
            let settled = await Self.awaitDeviceSettled(from: before)
            guard LaunchArguments.process.noAudio || engine.currentOutputDeviceName() == name else {
                throw CommandError(code: .invalid_state, message: "'\(name)' does not open")
            }
            return Self.audioStatusPayload(settled: settled)
        }

        register("audio.devices.inputs",
                 summary: """
                 The cards the inputs can be taken from, re-read from the system: \
                 `{uid, name, channels, same_as_output, selected}`. `same_as_output` is the output card's own \
                 entry (choosing it is choosing `null`); `selected` is the card the engine was told to use \
                 (`selected: null` on none of them = the output card's own inputs).
                 """,
                 undo: .none) { _ in
            let engine = try CommandContext.shared.requireEngine()
            return .object(["inputs": Self.inputDevicesPayload(engine),
                            "input_device": Self.inputDevicePayload()])
        }

        register("audio.set_input_device",
                 summary: """
                 Chooses the card the inputs are taken from: a UID of `audio.devices.inputs`, or `null` for the \
                 output card's own inputs. Only a choice while the inputs are closed (it takes effect when \
                 they open); if they are open they are closed and opened again on the new card. Never writes \
                 the user's remembered choice (`pref.inputDevice`) — a script must not.
                 """,
                 params: [ParamSpec("uid", "string", required: false, "A UID of `audio.devices.inputs`; null or absent = the output card.")],
                 undo: .none) { p in
            let engine = try CommandContext.shared.requireEngine()
            // `null` and an absent key both mean "the output card's own inputs".
            var uid: String? = nil
            if let v = p.raw["uid"], case .null = v { uid = nil } else if p.raw["uid"] != nil { uid = try p.string("uid") }
            try Self.requireCardFree(.input)
            let before = AudioDeviceStatus.shared.generation
            let refusal = engine.setInputDevice(uid)
            AudioDeviceStatus.shared.inputAttempt(refusal)
            AudioLockKeeper.shared.chosen()
            if let why = refusal {
                throw CommandError(code: .invalid_state, message: why)
            }
            AudioDeviceStatus.shared.refresh()
            let settled = AudioDeviceStatus.shared.generation != before
                ? true : await Self.awaitDeviceSettled(from: before, timeoutMs: 600)
            return Self.audioStatusPayload(settled: settled)
        }

        register("audio.lock",
                 summary: """
                 The padlocks of the audio menu: locks a setting to the project on what is in force now (`on: true`), or gives \
                 it back to the machine (`on: false`). A locked setting is written in the file and taken again whenever the \
                 project is in front; the others are the machine's. With no `setting`: only the answer. `awaited_output` is a \
                 locked output card that is not there (nothing plays, no other card is taken), `unmet` the locked rate or \
                 buffer the card does not offer. `machine` is what is given back.
                 """,
                 params: [ParamSpec("setting", "string", required: false, "output | input | rate | buffer | other (the « complex latency » option and the latency of the inputs, together)."),
                          ParamSpec("on", "bool", required: false, "Lock or unlock. Default true.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            if let name = try p.optionalString("setting") {
                guard let setting = AudioLocks.Setting(rawValue: name) else {
                    throw CommandError(code: .bad_params, message: "setting '\(name)': output, input, rate, buffer or other")
                }
                if let why = vm.setAudioLock(setting, try p.optionalBool("on") ?? true) {
                    throw CommandError(code: .invalid_state, message: why)
                }
            }
            return Self.audioLocksPayload(vm.audioLocks)
        }

        register("audio.set_complex_latency",
                 summary: """
                 « Complex latency »: off (the default), what is heard live is computed at the card's buffer and all the rest at 512, or \
                 the card's if it is larger. On, the inputs (`input_latency`), the Main and each stem that leaves by the card \
                 (`stem.set_latency`) have their own. The sound goes down and comes back; the place of a take and the sound of an \
                 export never change. Not remembered: only a choice in the menu is. Refused during a recording, or when the \
                 project has it locked (`audio.lock`, `other`). With no argument: only the answer.
                 """,
                 params: [ParamSpec("on", "bool", required: false, "The option. Absent = as it is."),
                          ParamSpec("input_latency", "int", required: false, "Of what is heard live, in samples: 0 (the card's), or a power of two up to 2048.")],
                 undo: .none) { p in
            let engine = try CommandContext.shared.requireEngine(), keeper = AudioLockKeeper.shared
            var next = keeper.other
            if let on = try p.optionalBool("on") { next.complexLatency = on }
            if let n = try p.optionalInt("input_latency") {
                guard LatencyChoice.isValid(n) else {
                    throw CommandError(code: .bad_params, message: "input_latency \(n): 0, or a power of two from 16 to \(LatencyChoice.largest)")
                }
                next.inputLatency = n
            }
            if next != keeper.other {
                try Self.requireCardFree(.other)
                keeper.chooseOther(next, remember: false)
            }
            return Self.otherPayload(engine)
        }

        register("audio.set_plugin_isolation",
                 summary: """
                 « Isolate plugins »: an isolated plugin lives in another process; its crash is a silence of a few tens of ms. `mode`: \
                 `off` (the default), `all`, `unmonitored` (all but what is heard live: input chains, the Main, whatever a monitored \
                 signal crosses), `chosen` (the kinds of `plugins`). ARA and built-in effects never are. Same rules as \
                 `audio.set_complex_latency`. With no argument: only the answer.
                 """,
                 params: [ParamSpec("mode", "string", required: false, "off, all, unmonitored or chosen. Absent = as it is."),
                          ParamSpec("plugins", "array", required: false, "The identifiers chosen, as `plugin.available` gives them.")],
                 undo: .none) { p in
            let engine = try CommandContext.shared.requireEngine(), keeper = AudioLockKeeper.shared
            var next = keeper.other
            if let m = try p.optionalString("mode") {
                guard let mode = AudioLocks.Other.Isolation(rawValue: m) else {
                    throw CommandError(code: .bad_params, message: "mode \(m): off, all, unmonitored or chosen")
                }
                next.isolation = mode
            }
            if p.raw["plugins"] != nil { next.isolated = Array(Set(try p.array("plugins").compactMap(\.stringValue))).sorted() }
            if next != keeper.other {
                try Self.requireCardFree(.other)
                keeper.chooseOther(next, remember: false)
            }
            return Self.otherPayload(engine)
        }

        register("plugin.isolation",
                 summary: """
                 What the isolated plugins are doing: `mode`, `hosts` (process ids), `falls` (hosts lost), `not_answering` (`request`, \
                 `name`, `seconds`), and by plugin id `isolated`, `opening`, `off`, `alive`, `silent_blocks`, `latency`. `stop`: switches off \
                 the plugin of that `request`. `restart`: another chance to one that is off.
                 """,
                 params: [ParamSpec("stop", "int", required: false, "A `request` of `not_answering`."),
                          ParamSpec("restart", "uuid", required: false, "A plugin that is off.")],
                 undo: .none) { p in
            let engine = try CommandContext.shared.requireEngine()
            if let request = try p.optionalInt("stop") { engine.stopPluginNotAnswering(request) }
            if let id = try p.optionalUUID("restart"), !engine.restartIsolatedPlugin(id.uuidString) {
                throw CommandError(code: .invalid_state, message: "\(id.uuidString) is not off")
            }
            return JSONValue.fromFoundation(engine.pluginIsolationInfo())
        }

        register("plugin.latency",
                 summary: """
                 What hovering a plugin's card says of its latency, in samples: `plugins` (`name`, `samples`, null when it is not there, \
                 `off`), one row, or the selection's when the plugin is part of it; `plugins_total` (the longest path), `buffer`, `min` \
                 (the buffer is the card's), `total`, `text`.
                 """,
                 params: [ParamSpec("host", "uuid", "The object, stem or input that carries it."), ParamSpec("plugin", "uuid", "The plugin.")],
                 undo: .none) { p in
            let id = try p.uuid("plugin")
            guard let t = try CommandContext.shared.requireViewModel().pluginLatencyTip(id, host: try p.uuid("host")) else {
                throw CommandError(code: .not_found, message: "no plugin \(id.uuidString) there")
            }
            return .object(["plugins": .array(t.rows.map { .object(["name": .string($0.name), "samples": $0.samples.map { .int($0) } ?? .null, "off": .bool($0.isOff)]) }),
                            "plugins_total": .int(t.plugins), "buffer": .int(t.buffer), "min": .bool(t.isMin), "total": .int(t.total), "text": .string(t.text)])
        }

        register("stem.latency",
                 summary: "What hovering a stem says of its latency, in samples: `plugins` (crossed to the card, the Main's too when it goes there), `buffer`, `min` (the buffer is the card's), `total`, `text`. `latency: null` = not in what plays yet.",
                 params: [ParamSpec("stem", "uuid", "The stem, or the Main.")],
                 undo: .none) { p in
            guard let t = try CommandContext.shared.requireViewModel().stemLatencyTip(try p.uuid("stem")) else { return .object(["latency": .null]) }
            return .object(["latency": .object(["plugins": .int(t.plugins), "buffer": .int(t.buffer), "min": .bool(t.isMin), "total": .int(t.total), "text": .string(t.text)])])
        }

        register("debug.isolation_menu",
                 summary: "The « Isolate » line of a plugin card's right click, `menu`: null when there is none (another mode, a built-in), else `name`, `on`, `refusal`.",
                 params: [ParamSpec("host", "uuid", "The object, stem or input that carries it."), ParamSpec("plugin", "uuid", "The plugin.")],
                 undo: .none) { p in
            let m = try CommandContext.shared.requireViewModel().pluginIsolationMenu(try p.uuid("plugin"), host: try p.uuid("host"))
            return .object(["menu": m.map { .object(["name": .string($0.name), "on": .bool($0.isOn), "refusal": $0.refusal.map { .string($0) } ?? .null]) } ?? .null])
        }

        register("debug.isolated_editor",
                 summary: """
                 The window of an isolated plugin, in its host: made but never shown without an interface. `open`: opens it (true) or closes \
                 it. `action`: what a hand does on OBJEKAT's controls there (@see EditorChromeAction, as JSON). Answers `open`, `frame`, \
                 `layout` (the last one heard, a new one being asked for: call again).
                 """,
                 params: [ParamSpec("host", "uuid", "The object, stem or input that carries it."), ParamSpec("plugin", "uuid", "An isolated plugin."),
                          ParamSpec("open", "bool", required: false, "Absent = as it is."), ParamSpec("action", "object", required: false, "One gesture.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel(), engine = try CommandContext.shared.requireEngine()
            let id = try p.uuid("plugin"), key = id.uuidString
            if let open = try p.optionalBool("open") {
                vm.nativeEditorHosts[id] = try p.uuid("host")
                if open { engine.openPluginEditor(key, colorHex: 0x808080) } else { engine.closePluginEditor(key) }
            }
            let action = try p.raw["action"].map { try JSONEncoder().encode($0) }
            let layout = engine.debugIsolatedEditor(key, plays: action), f = engine.isolatedEditorFrame(key)
            return .object(["open": .bool(engine.isPluginEditorOpen(key)), "layout": layout.map { JSONValue.fromFoundation($0) } ?? .null,
                            "frame": .array([f.minX, f.minY, f.width, f.height].map { .number(Double($0)) })])
        }

        register("debug.isolation_fault",
                 summary: "Breaks an isolated plugin's host: `crash`, `hang` (in the sound), `freeze`, `abort` (out of it, the second naming nobody), `latency` (`value` samples more), `freeze_open` (its next opening).",
                 params: [ParamSpec("plugin", "uuid", "An isolated plugin."), ParamSpec("fault", "string", "One of the above."),
                          ParamSpec("value", "int", required: false, "For `latency`.")],
                 undo: .none) { p in
            let engine = try CommandContext.shared.requireEngine()
            let id = try p.uuid("plugin")
            guard engine.debugIsolationFault(try p.string("fault"), forPlugin: id.uuidString, value: try p.optionalInt("value") ?? 0) else {
                throw CommandError(code: .invalid_state, message: "no such fault, or \(id.uuidString) is not isolated")
            }
            return .object([:])
        }

        register("audio.outputs",
                 summary: "The outputs of the card, by pair: `{pair, names, present}`, and the pairs the project goes to that the card does not have (`present: false`).",
                 undo: .none) { _ in
            let vm = try CommandContext.shared.requireViewModel(), engine = try CommandContext.shared.requireEngine()
            let names = engine.outputChannelNames(), count = names.count / 2
            var pairs = (0..<count).map { k -> JSONValue in
                .object(["pair": .string(StemOutput.name(ofPair: k)), "names": .array([.string(names[2 * k]), .string(names[2 * k + 1])]), "present": .bool(true)])
            }
            let gone = Set(vm.stems.filter(vm.outputIsAbsent).compactMap { s -> Int? in if case .pair(let k) = vm.output(of: s) { return k } else { return nil } })
            pairs += gone.sorted().map { .object(["pair": .string(StemOutput.name(ofPair: $0)), "names": .array([]), "present": .bool(false)]) }
            return .object(["pairs": .array(pairs), "open": .int(AudioDeviceStatus.shared.snapshot.outputChannels / 2)])
        }

        register("audio.monitor_delay",
                 summary: """
                 The delay an input is heard with, or would be: the card both ways, the latency chosen and the plugins crossed, \
                 `{samples, ms, card, chosen, plugins}`, and the plugin that adds the most (`worst` samples, `worst_ms`, \
                 `worst_name`; absent when none does). Exactly one of `input`, `midi`, `group`. `delay: null` = nothing to hear \
                 (inputs closed, no instrument, the group has no input).
                 """,
                 params: [ParamSpec("input", "string", required: false, "A card input, `1` or `1-2`."),
                          ParamSpec("midi", "string", required: false, "The id of a MIDI input (`midi.inputs`)."),
                          ParamSpec("group", "uuid", required: false, "A group that has an input.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let delay: MonitorDelay?
            if let key = try p.optionalString("input") {
                guard let ref = InputChains.inputRef(forKey: key) else { throw CommandError(code: .bad_params, message: "input '\(key)': 1, or 1-2") }
                delay = vm.monitorDelay(of: ref)
            } else if let id = try p.optionalString("midi") {
                delay = vm.monitorDelay(ofMidiInput: id)
            } else if let id = try p.optionalUUID("group") {
                delay = vm.monitorDelay(ofGroup: id)
            } else {
                throw CommandError(code: .bad_params, message: "input, midi or group")
            }
            guard let d = delay else { return .object(["delay": .null]) }
            var o: [String: JSONValue] = ["samples": .int(d.samples), "ms": .number(d.ms), "card": .int(d.card), "chosen": .int(d.chosen), "plugins": .int(d.plugins)]
            if try p.optionalUUID("group") == nil { o["text"] = vm.inputLatencyTip(d).map { .string($0.text) } }       // what its card says
            if let w = d.worst { o["worst"] = .int(w.samples); o["worst_ms"] = .number(w.ms); o["worst_name"] = .string(w.name) }
            return .object(["delay": .object(o)])
        }

        // MARK: The virtual card (--virtual-audio)

        register("audio.virtual.status",
                 summary: """
                 The virtual sound card (`--virtual-audio`): its configuration, what each input \
                 carries right now, `loopback_delay` — the frames between an output sample \
                 leaving the callback and coming back on a `loopback` input (two buffers plus the \
                 `input_latency` / `output_latency` of the configuration) — and \
                 `announced_input_latency` / `announced_output_latency`, what the device tells the \
                 host (the configured latency PLUS one buffer each, like CoreAudio: their sum is \
                 `loopback_delay`). `{ "active": false }` on a normal launch.
                 """,
                 undo: .none) { _ in
            let engine = try CommandContext.shared.requireEngine()
            return JSONValue.fromFoundation(engine.virtualAudioStatus())
        }

        register("audio.virtual.set_present",
                 summary: """
                 "Unplugs" (`present: false`) or "plugs back" (`true`) the virtual SECOND card (`--virtual-audio` \
                 with `in2:N`): it leaves or rejoins the list the audio system publishes, exactly like a card \
                 pulled from the machine. What the engine does about a chosen input card that is gone (judged \
                 by UID once the list has been stable for a second: the inputs close, a running recording is \
                 ended with its take kept, the choice goes back to the output card's own) is reachable with no \
                 hardware this way. Nothing switches back when the card returns. Only exists under \
                 `--virtual-audio`.
                 """,
                 params: [ParamSpec("present", "bool", "false = unplug, true = plug back."),
                          ParamSpec("card", "string", required: false, "`input` (the default) or `output`: the second OUTPUT card, `out2:N`."),
                          ParamSpec("broken", "bool", required: false, "With `card: output`: listed, and refuses to open, until the next call.")],
                 undo: .none) { p in
            let engine = try CommandContext.shared.requireEngine()
            guard OBJEngineCore.isVirtualAudio() else {
                throw CommandError(code: .invalid_state,
                                   message: "the virtual card is not active (launch with --virtual-audio)")
            }
            let present = try p.bool("present"), output = try p.optionalString("card") == "output"
            if output, try p.optionalBool("broken") == true {
                if let why = engine.breakVirtualOutputCard() { throw CommandError(code: .invalid_state, message: why) }
            } else if let why = output ? engine.setVirtualOutputCardPresent(present) : engine.setVirtualInputCardPresent(present) {
                throw CommandError(code: .invalid_state, message: why)
            }
            return JSONValue.fromFoundation(engine.virtualAudioStatus())
        }

        register("audio.virtual.capture",
                 summary: """
                 TEST HOOK: keeps what the virtual card PLAYS (`on: true`, for `seconds` at most), then writes it to `path` \
                 (`on: false`; stereo, 32-bit float). The only proof of what is heard while playing: an export renders again.
                 """,
                 params: [ParamSpec("on", "bool", "Start, or stop and write."),
                          ParamSpec("seconds", "number", required: false, "The longest it keeps. Default 30, at most 120."),
                          ParamSpec("pair", "int", required: false, "The pair of outputs to keep: 1 (the default) = 1-2, 2 = 3-4…"),
                          ParamSpec("path", "string", required: false, "The file to write, on `on: false`.")],
                 undo: .none) { p in
            let engine = try CommandContext.shared.requireEngine()
            let on = try p.bool("on")
            let path = on ? nil : try p.string("path")
            if let why = engine.captureVirtualOutput(on, pair: max(0, (try p.optionalInt("pair") ?? 1) - 1), seconds: try p.optionalDouble("seconds") ?? 30, to: path) {
                throw CommandError(code: .invalid_state, message: why)
            }
            return JSONValue.fromFoundation(engine.virtualAudioStatus())
        }

        register("audio.virtual.set_input",
                 summary: """
                 Chooses what input `channel` of the virtual card carries: `silence` (the default), \
                 `sine` (`frequency` Hz at `amplitude`, phase-continuous), `impulse` (one sample of \
                 `amplitude` every `period` seconds, the first at once) or `loopback` (the output's \
                 first channel, delayed by `audio.virtual.status.loopback_delay`). Only exists \
                 under `--virtual-audio`; the real card is never touched.
                 """,
                 params: [ParamSpec("channel", "int", "0-based input channel of the virtual card."),
                          ParamSpec("signal", "string", "silence | sine | impulse | loopback."),
                          ParamSpec("frequency", "number", required: false, "sine only, Hz. Default 440."),
                          ParamSpec("amplitude", "number", required: false, "Linear, 0...1. Default 0.5."),
                          ParamSpec("period", "number", required: false, "impulse only, seconds. Default 1.")],
                 undo: .none) { p in
            let engine = try CommandContext.shared.requireEngine()
            guard OBJEngineCore.isVirtualAudio() else {
                throw CommandError(code: .invalid_state,
                                   message: "the virtual card is not active (launch with --virtual-audio)")
            }
            let channel = try p.int("channel")
            let signal = try p.string("signal")
            let frequency = try p.double("frequency", or: 440)
            let amplitude = try p.double("amplitude", or: 0.5)
            let period = try p.double("period", or: 1)
            guard frequency > 0, frequency <= 96_000 else {
                throw CommandError(code: .bad_params, message: "frequency \(frequency) outside (0, 96000] Hz")
            }
            guard amplitude >= 0, amplitude <= 4 else {
                throw CommandError(code: .bad_params, message: "amplitude \(amplitude) outside 0...4")
            }
            guard period >= 0.001 else {
                throw CommandError(code: .bad_params, message: "period \(period) under 0.001 s")
            }
            if let why = engine.setVirtualInputChannel(channel, signal: signal, frequency: frequency,
                                                       amplitude: amplitude, period: period) {
                throw CommandError(code: .bad_params, message: why)
            }
            return JSONValue.fromFoundation(engine.virtualAudioStatus())
        }

        #if DEBUG
        register("debug.audio_load_limit",
                 summary: "DEBUG. The load above which the engine cuts the sound (0.98 without this): a tiny one cuts it for "
                        + "good, what an overloaded computer does. Only under `--virtual-audio`.",
                 params: [ParamSpec("limit", "number", "Share of a block's duration.")],
                 undo: .none) { p in
            guard OBJEngineCore.isVirtualAudio() else {
                throw CommandError(code: .invalid_state, message: "the virtual card is not active (launch with --virtual-audio)")
            }
            try CommandContext.shared.requireEngine().setOverloadLimit(try p.double("limit"))
            return .object([:])
        }

        register("debug.audio_menu", summary: "DEBUG. The audio menu opened (or closed) as its button does, for what it has to say.",
                 params: [ParamSpec("open", "bool", "Open or close.")], undo: .none) { p in
            if try p.bool("open") { AudioDeviceStatus.shared.menuIsOpen() } else { AudioDeviceStatus.shared.menuDidClose() }
            return Self.audioStatusPayload()
        }
        #endif

        register("audio.debug.broadcast_change",
                 summary: """
                 TEST: makes the audio device manager broadcast a change that changes nothing (what CoreAudio \
                 does when a device list or a MIDI list moves, or the same device restarts) — a recording must \
                 go on through it. Only under `--virtual-audio`; the real card is never touched.
                 """,
                 undo: .none) { _ in
            let engine = try CommandContext.shared.requireEngine()
            guard OBJEngineCore.isVirtualAudio() else {
                throw CommandError(code: .invalid_state,
                                   message: "the virtual card is not active (launch with --virtual-audio)")
            }
            engine.debugBroadcastAudioDeviceChange()
            return JSONValue.fromFoundation(["broadcast": true])
        }
    }

    // MARK: Shared helpers

    /// `audio.status`'s own answer, reused by every `set_*` (with `settled` added). `cached` is
    /// `AudioDeviceStatus.shared` — the exact snapshot the title bar shows; `live` is read from
    /// the engine RIGHT NOW, so a script can assert the two agree instead of taking it on trust.
    @MainActor
    static func requireCardFree(_ setting: AudioLocks.Setting) throws {
        if try CommandContext.shared.requireViewModel().audioLocks.holds(setting) {
            throw CommandError(code: .invalid_state, message: "this setting is locked to the project: open its lock first (`audio.lock`)")
        }
        if try CommandContext.shared.requireViewModel().isRecording {
            throw CommandError(code: .invalid_state, message: "a recording is running: the card, its rate and its buffer cannot change")
        }
    }

    static func otherPayload(_ o: AudioLocks.Other) -> JSONValue {
        .object(["complex_latency": .bool(o.complexLatency), "input_latency": .int(o.inputLatency),
                 "isolation": .string(o.isolation.rawValue), "isolated": .array(o.isolated.map { .string($0) })])
    }

    @MainActor
    static func otherPayload(_ engine: OBJEngineCore) -> JSONValue {
        let o = AudioLockKeeper.shared.other, card = AudioDeviceStatus.shared.snapshot.bufferSize
        return .object(["complex_latency": .bool(o.complexLatency), "input_latency": .int(o.inputLatency),
                        "input_latency_played": .int(o.complexLatency ? LatencyChoice.played(o.inputLatency, card: card) : card),
                        "isolation": .string(o.isolation.rawValue), "isolated": .array(o.isolated.map { .string($0) })])
    }

    static func audioLocksPayload(_ l: AudioLocks) -> JSONValue {
        let k = AudioLockKeeper.shared
        return .object([
            "output": .stringOrNull(l.output),
            "input": l.input.map { .object(["uid": .stringOrNull($0.uid), "name": .stringOrNull($0.name)]) } ?? .null,
            "rate": l.sampleRate.map { .number($0) } ?? .null,
            "buffer": l.bufferSize.map { .int($0) } ?? .null,
            "other": l.other.map(Self.otherPayload) ?? .null,
            "awaited_output": .stringOrNull(k.awaitedOutput),
            "awaited_input": .stringOrNull(k.awaitedInput),
            "unmet": .array(k.unmet.map(\.rawValue).sorted().map { .string($0) }),
            "machine": .object(["output": .stringOrNull(k.machine.output), "input": .stringOrNull(k.machine.input),
                                "buffer": k.machine.buffer.map { .int($0) } ?? .null, "other": Self.otherPayload(k.machine.other)]),
        ])
    }

    static func audioStatusPayload(settled: Bool? = nil) -> JSONValue {
        let status = AudioDeviceStatus.shared
        let s = status.snapshot
        var obj: [String: JSONValue] = [
            "device": .stringOrNull(s.name),
            "type": .stringOrNull(s.type),
            "sample_rate": .number(s.sampleRate),
            "buffer_size": .int(s.bufferSize),
            "output_channels": .int(s.outputChannels),
            "input_channels": .int(s.inputChannels),
            "inputs_separate": .bool(s.inputsSeparate),
            "input_device": Self.inputDevicePayload(),
            "inputs_state": .string(s.inputsState.apiName),
            "inputs_message": .stringOrNull(s.inputsMessage),
            "running": .bool(s.running),
            "notices": .object(["badge": .bool(status.notices.showsBadge), "cuts": .int(status.notices.cuts),
                                "current": .array(status.notices.current.map(\.apiName).sorted().map { .string($0) })]),
            "rate_decision": .string(s.rateDecision.apiName),
            "device_rate_before": .number(s.deviceRateBeforeDecision),
            "text": .string(status.text),
            "other": Self.otherPayload(AudioLockKeeper.shared.other),
            "locks": Self.audioLocksPayload(CommandContext.shared.viewModel?.audioLocks ?? AudioLocks()),
            "generation": .int(status.generation),
            // The grey LABEL's own displayed string (@see `TitleBarDeviceLabel`, 4b) — never
            // `window.subtitle` itself, which 4a's measurement retired to always-empty: the
            // subtitle fuses onto the title's own field with no way to grey only its own half.
            "window_subtitle": .stringOrNull(CommandContext.shared.viewModel?.displayedAudioDeviceText),
        ]
        if let engine = CommandContext.shared.engine {
            let live = engine.audioDeviceSnapshot()
            obj["live"] = .object([
                "device": .stringOrNull(live.deviceName),
                "type": .stringOrNull(live.deviceType),
                "sample_rate": .number(live.sampleRate),
                "buffer_size": .int(live.bufferSize),
                "output_channels": .int(live.outputChannels),
                "input_channels": .int(live.inputChannels),
                "inputs_separate": .bool(live.inputsSeparate),
                "inputs_state": .string(InputsState(raw: live.inputsState).apiName),
                "running": .bool(live.running),
                "rate_decision": .string(SampleRateDecision(raw: live.rateDecision).apiName),
                "device_rate_before": .number(live.deviceRateBeforeDecision),
            ])
        } else {
            obj["live"] = .null
        }
        if let settled { obj["settled"] = .bool(settled) }
        return .object(obj)
    }

    /// The chosen input card: `{uid, name}`, or null when the inputs are the output card's own.
    @MainActor
    static func inputDevicePayload() -> JSONValue {
        let s = AudioDeviceStatus.shared.snapshot
        guard let uid = s.inputDeviceUID else { return .null }
        return .object(["uid": .string(uid), "name": .stringOrNull(s.inputDeviceName)])
    }

    @MainActor
    static func inputDevicesPayload(_ engine: OBJEngineCore) -> JSONValue {
        let chosen = engine.currentInputDeviceUID()
        return .array(engine.availableInputDevices().map { d in
            .object(["uid": .string(d["uid"] as? String ?? ""),
                     "name": .string(d["name"] as? String ?? ""),
                     "channels": .int((d["channels"] as? NSNumber)?.intValue ?? 0),
                     "same_as_output": .bool((d["same_as_output"] as? NSNumber)?.boolValue ?? false),
                     "selected": .bool(chosen != nil && chosen == d["uid"] as? String)])
        })
    }

    /// Polls `AudioDeviceStatus.generation` (the same 20 ms interval as `Quiescence.waitIdle`)
    /// until it moves past `before`, up to 3 s. `false` on timeout — the caller answers with
    /// whatever the snapshot currently says rather than throwing: the device setter itself did
    /// not fail, only the confirmation took too long (a device that needs more time to restart).
    @MainActor
    static func awaitDeviceSettled(from before: Int, timeoutMs: Int = 3000) async -> Bool {
        let started = CompatClock.now
        let budget = CompatDuration.milliseconds(timeoutMs)
        while AudioDeviceStatus.shared.generation == before {
            guard CompatClock.now - started < budget else { return false }
            try? await Task.compatSleep(.milliseconds(20))
        }
        return true
    }
}
