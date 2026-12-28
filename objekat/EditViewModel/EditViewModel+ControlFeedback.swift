import Foundation

// MARK: - Feedback to the controllers (MIDI mapping, step 2) — @see ControlFeedback.swift for the rules
//
// A 20 Hz tick on the main thread reads, for every MIDI control that has a mapping with `feedback` on, what its target is
// worth NOW and sends it when the 7-bit value changed. Polling rather than hooks on every writer: the value moves through
// a dozen doors (a controller, a hand, the automation under a rolling head, an undo, a load, a tab), and one reader that
// compares catches them all. The cost is a few dictionary reads per feedback mapping; nothing runs when none has feedback.

extension EditViewModel {

    /// Starts the feedback tick (idempotent). Called once the session has lent its hooks.
    func startControlFeedback() {
        guard controlFeedbackTimer == nil else { return }
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.controlFeedbackTick() }
        }
        RunLoop.main.add(t, forMode: .common)
        controlFeedbackTimer = t
    }

    /// What a target is worth now, in its own units — the curve's value under the head when an automation rules it (and no
    /// controller holds it), the static value otherwise; a plugin parameter is read on the engine (curve included).
    func controlFeedbackUnits(_ target: ControlTarget, at t: Double) -> Float? {
        guard case .param(let id, let ref) = target else { return controlCurrentUnits(target) }
        if case .plugin = ref { return controlCurrentUnits(target) }      // read on the engine, curve included
        if let o = find(id: id),
           let lane = o.automation.first(where: { $0.param == ref && !$0.points.isEmpty }),
           !controlRuntime.automationOverrides.contains(ControlAutomationOverride(objectID: id, ref: ref)) {
            return AutomationCurveMath.value(at: t - o.automationOrigin, in: lane.sortedPoints, default: ref.neutralValue)
        }
        return controlCurrentUnits(target)
    }

    /// The value one mapping sends for its target now (0…127), or nil when it has nothing to show.
    func controlFeedbackValue(_ m: ControlMapping, at t: Double) -> Int? {
        if case .action(let a) = m.target {
            return controlRuntime.actionState?(a).map(ControlFeedbackMath.buttonValue(on:))
        }
        if case .objectSwitch(let id, .mute) = m.target {
            guard let o = find(id: id) else { return nil }
            return ControlFeedbackMath.buttonValue(on: o.isMuted)
        }
        if case .objectSwitch(let id, .solo) = m.target {
            return find(id: id) == nil ? nil : ControlFeedbackMath.buttonValue(on: soloedIDs.contains(id))
        }
        guard let units = controlFeedbackUnits(m.target, at: t) else { return nil }
        if ControlRouter.isButton(m) {
            return ControlFeedbackMath.buttonIsOn(units: units, mapping: m).map(ControlFeedbackMath.buttonValue(on:))
        }
        return ControlFeedbackMath.continuousValue(units: units, mapping: m)
    }

    /// One pass: every MIDI control with feedback, its value, sent if it changed.
    func controlFeedbackTick() {
        let rt = controlRuntime
        rt.feedback.ticks &+= 1
        if rt.feedback.seenLoadToken != projectLoadToken {
            rt.feedback.seenLoadToken = projectLoadToken
            rt.feedback.lastSent = [:]
        }
        guard !isLoadingProject else { return }
        let withFeedback = controlMappings.filter { $0.feedback && (ControlFeedbackMath.device(of: $0.source) != nil
                                                                    || $0.source.isOSC)
                                                    && !controlMappingClaimedByScript($0) }   // its LEDs are the script's
        guard !withFeedback.isEmpty else { return }

        let now = ProcessInfo.processInfo.systemUptime
        if now - rt.feedback.outputsReadAt > 2, let engine {
            let outs = engine.midiOutputDevices().compactMap { d -> (identifier: String, name: String)? in
                guard let i = d["identifier"], let n = d["name"] else { return nil }
                return (i, n)
            }
            if outs.map(\.identifier) != rt.feedback.outputs.map(\.identifier) { rt.feedback.lastSent = [:] }
            rt.feedback.outputs = outs
            rt.feedback.outputsReadAt = now
        }

        let t = controlPosition().time
        let index = controlActivityIndex()
        // One control, its mappings in their order.
        var order: [ControlSource] = []
        var bySource: [ControlSource: [ControlMapping]] = [:]
        for m in withFeedback {
            if bySource[m.source] == nil { order.append(m.source) }
            bySource[m.source, default: []].append(m)
        }
        for source in order {
            // OSC: the value (0…1) back to the address, to the last sender on the project's reply port.
            if case .osc(let address) = source {
                let mappings = bySource[source] ?? []
                let speaker = mappings.first { controlTargetIsActive($0.target, at: t, index: index) }
                let value = speaker.flatMap { controlFeedbackValue($0, at: t) } ?? 0
                let slot = "osc|\(address)"
                if rt.feedback.lastSent[slot] == value { continue }
                let delivered = OSCBridge.shared.send(address: address, args: [Float(value) / 127])
                guard delivered || rt.feedback.testSink else { continue }   // nowhere to send yet: tried again next tick
                rt.feedback.lastSent[slot] = value
                rt.feedback.sent += 1
                rt.feedback.log.append(ControlFeedbackRecord(mappingID: speaker?.id, device: "OSC " + address,
                                                             output: OSCBridge.shared.lastSender, status: 0, data1: 0,
                                                             data2: value, delivered: delivered, time: now))
                if rt.feedback.log.count > ControlFeedbackState.logCapacity {
                    rt.feedback.log.removeFirst(rt.feedback.log.count - ControlFeedbackState.logCapacity)
                }
                if delivered, let key = controlKey(of: source) { rt.router.controllerSet(key, to: Float(value) / 127) }
                continue
            }
            guard let device = ControlFeedbackMath.device(of: source) else { continue }
            let mappings = bySource[source] ?? []
            let speaker = mappings.first { controlTargetIsActive($0.target, at: t, index: index) }
            let value = speaker.flatMap { controlFeedbackValue($0, at: t) } ?? 0
            guard let msg = ControlFeedbackMath.message(for: source, value: value) else { continue }
            let output = ControlFeedbackMath.outputIdentifier(forDeviceNamed: device.name, in: rt.feedback.outputs)
            let slot = "\(output ?? "∅" + device.name)|\(msg.status)|\(msg.data1)"
            if rt.feedback.lastSent[slot] == msg.data2 { continue }
            rt.feedback.lastSent[slot] = msg.data2

            var delivered = false
            if let output, let engine {
                delivered = engine.sendMidi(toOutput: output, status: Int32(msg.status),
                                            data1: Int32(msg.data1), data2: Int32(msg.data2))
            } else if output == nil, rt.feedback.testSink {
                delivered = true
            }
            if delivered { rt.feedback.sent += 1 } else { rt.feedback.undelivered += 1 }
            rt.feedback.log.append(ControlFeedbackRecord(mappingID: speaker?.id, device: device.name, output: output,
                                                         status: msg.status, data1: msg.data1, data2: msg.data2,
                                                         delivered: delivered, time: now))
            if rt.feedback.log.count > ControlFeedbackState.logCapacity {
                rt.feedback.log.removeFirst(rt.feedback.log.count - ControlFeedbackState.logCapacity)
            }
            // The knob now stands where it was told to: a CC's next message moves on from there.
            if delivered, case .midiCC = source, let key = controlKey(of: source) {
                rt.router.controllerSet(key, to: Float(msg.data2) / 127)
            }
        }
    }
}
