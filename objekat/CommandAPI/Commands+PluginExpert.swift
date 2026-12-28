import Foundation

// MARK: - A plugin's expert bar: its trims, its gain match

/// The machine's doors onto what the editor bar of a plugin shows (@see PluginExpertBar):
/// `plugin.trims` / `plugin.set_trims` / `plugin.nudge_trims` are the gains around a plugin (engine patch 0045);
/// `plugin.measure_loudness`, `plugin.loudness` and `plugin.gain_match` are the gain match, which
/// reads what was PLAYED (the transport must run, the measurement must be on — the bar switches it
/// on while it is shown, a script does it here).
extension CommandRegistry {

    private func trimError(_ e: Error) -> CommandError {
        switch e as? EditViewModel.TrimError {
        case .unknownPlugin?:           return CommandError(code: .not_found, message: "unknown plugin")
        case .notPlaying?:              return CommandError(code: .invalid_state, message: "the gain match reads what is played: start the transport")
        case .notEnoughSignal(let b)?:  return CommandError(code: .invalid_state, message: "not enough signal above the gate (\(b) of \(EditViewModel.gainMatchMinimumBlocks) blocks of 100 ms)")
        case nil:                       return CommandError(code: .engine_error, message: String(describing: e))
        }
    }

    private func trimsJSON(_ vm: EditViewModel, _ id: UUID) throws -> JSONValue {
        guard let t = vm.pluginTrims(id) else { throw trimError(EditViewModel.TrimError.unknownPlugin) }
        return .object(["plugin": .string(id.uuidString),
                        "input_db": .number(Double(t.input)), "output_db": .number(Double(t.output)),
                        "compensation_db": .number(Double(vm.pluginCompensation(id) ?? 0))])
    }

    private func lufsJSON(_ v: Double) -> JSONValue { v.isFinite ? .number(v) : .null }

    func registerPluginExpertCommands() {

        register("plugin.trims",
                 summary: "A plugin's input and output trims and its compensation (the gain match's, after the output trim), in dB.",
                 params: [ParamSpec("plugin", "uuid", "A live plugin.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            return try self.trimsJSON(vm, try p.uuid("plugin"))
        }

        register("plugin.set_trims",
                 summary: "Sets a plugin's trims and compensation (dB, clamped to ±24; an absent one is kept), on it and on every instance actively linked to it. One undo point.",
                 params: [ParamSpec("plugin", "uuid", "A live plugin."),
                          ParamSpec("input", "number", required: false, "Input trim, dB."),
                          ParamSpec("output", "number", required: false, "Output trim, dB."),
                          ParamSpec("compensation", "number", required: false, "Compensation, dB (after the output trim).")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("plugin")
            guard let cur = vm.pluginTrims(id) else { throw self.trimError(EditViewModel.TrimError.unknownPlugin) }
            let i = try p.optionalDouble("input").map(Float.init) ?? cur.input
            let o = try p.optionalDouble("output").map(Float.init) ?? cur.output
            let c = try p.optionalDouble("compensation").map(Float.init)
            do { try vm.setPluginTrims(pluginID: id, input: i, output: o, compensation: c) } catch { throw self.trimError(error) }
            if let now = vm.pluginTrims(id) {
                CommandQuestion.noteLimit("input", asked: Double(i), kept: Double(now.input))
                CommandQuestion.noteLimit("output", asked: Double(o), kept: Double(now.output))
            }
            if let c { CommandQuestion.noteLimit("compensation", asked: Double(c), kept: Double(EditViewModel.clampTrim(c))) }
            return try self.trimsJSON(vm, id)
        }

        register("plugin.nudge_trims",
                 summary: "The coupled gesture: +delta dB on the input trim, -delta on the output (cut so neither leaves ±24); the compensation stays. One undo point.",
                 params: [ParamSpec("plugin", "uuid", "A live plugin."),
                          ParamSpec("delta", "number", "dB.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("plugin")
            do { try vm.nudgeCoupledTrims(pluginID: id, deltaDb: Float(try p.double("delta"))) } catch { throw self.trimError(error) }
            return try self.trimsJSON(vm, id)
        }

        register("plugin.measure_loudness",
                 summary: "Switches the K-weighted measurement of a plugin's input and output on or off (the gain match reads it).",
                 params: [ParamSpec("plugin", "uuid", "A live plugin."),
                          ParamSpec("on", "bool", "true = measure.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("plugin")
            guard vm.presetTarget(id) != nil else { throw self.trimError(EditViewModel.TrimError.unknownPlugin) }
            vm.setGainMatchMeasuring(pluginID: id, try p.bool("on"))
            return .object(["on": .bool(try p.bool("on"))])
        }

        register("plugin.loudness",
                 summary: "What the measurement read over the last `seconds` (default 5) of moments the plugin REALLY processed (never while bypassed, by OBJEKAT or by its own bypass parameter): K-weighted LUFS entering the plugin (before its input trim) and leaving it (after its output trim, before the compensation), gated at -70 LUFS. `total` = 100 ms blocks ever measured; `plugin_bypassed` = its own bypass parameter is on (re-read by this call).",
                 params: [ParamSpec("plugin", "uuid", "A live plugin."),
                          ParamSpec("seconds", "number", required: false, "Window, 0.1..12 s.")],
                 undo: .none) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("plugin")
            guard vm.presetTarget(id) != nil else { throw self.trimError(EditViewModel.TrimError.unknownPlugin) }
            let secs = try p.double("seconds", or: EditViewModel.gainMatchWindowSeconds)
            let selfBypassed = vm.refreshGainMatchBypass(pluginID: id)
            guard let r = vm.pluginLoudness(pluginID: id, seconds: secs) else {
                return .object(["blocks": .number(0), "total": .number(0), "input_lufs": .null, "output_lufs": .null,
                                "plugin_bypassed": .bool(selfBypassed)])
            }
            return .object(["blocks": .number(Double(r.blocks)), "total": .number(Double(r.total)),
                            "input_lufs": self.lufsJSON(r.input), "output_lufs": self.lufsJSON(r.output),
                            "plugin_bypassed": .bool(selfBypassed)])
        }

        register("plugin.gain_match",
                 summary: "Sets the plugin's COMPENSATION (only: the trims stay) so that what leaves it is as loud (K-weighted) as what enters it, over the last 5 s played. Needs the transport running and the measurement on. One undo point.",
                 params: [ParamSpec("plugin", "uuid", "A live plugin.")],
                 undo: .handled) { p in
            let vm = try CommandContext.shared.requireViewModel()
            let id = try p.uuid("plugin")
            do { try vm.gainMatch(pluginID: id) } catch { throw self.trimError(error) }
            return try self.trimsJSON(vm, id)
        }
    }
}
