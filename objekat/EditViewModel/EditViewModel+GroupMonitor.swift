import Foundation

// MARK: - Monitoring a group: its input played live through its own chain
//
// The speaker beside the [ o ] of a recording zone. The input, audio or MIDI, is played through the GROUP: its FX or its
// instrument, its volume and pan, its stem, the Main, at the session's ordinary latency. It is heard only while the
// playhead is inside the group, playing or stopped, so a set can hold one group per song and the head chooses.
//
// It is its own switch: it does not arm, it does not replace the Inputs tab's listening (both on, both are heard), it
// leaves the takes of the group playing, and what is recorded stays the raw input. Session state, like the arming: not
// saved, not in the undo. The engine side is `OBJEngineCore.setMonitoredGroups:`.

extension EditViewModel {

    /// How the speaker of a zone looks, nil when there is none: the same groups as the [ o ].
    func monitorIcon(of item: SoundObject, channels: Int) -> RecordZoneIcon.MonitorState? {
        guard let record = recordZoneIcon(of: item, channels: channels) else { return nil }
        if record == .absent { return .absent }
        return recordZones(of: item).allSatisfy { monitoredGroupIDs.contains($0.id) || armRefusal(of: $0.id) != nil } ? .on : .off
    }

    /// Switches a zone's monitoring. nil on success, otherwise why not (the refusals of the arming). Switching off is
    /// always possible.
    @discardableResult
    func setGroupMonitor(_ id: UUID, on: Bool) -> String? { setGroupMonitor(ids: [id], on: on)[id] }

    /// Several zones at once, each as `setGroupMonitor` would. Returns the refusals by id.
    @discardableResult
    func setGroupMonitor(ids: [UUID], on: Bool) -> [UUID: String] {
        var refusals: [UUID: String] = [:]
        var next = monitoredGroupIDs
        for id in ids {
            let zones = find(id: id).map { recordZones(of: $0).map(\.id) } ?? []       // itself, or the zones it holds
            if !on { next.remove(id); next.subtract(zones) }
            else if let why = armRefusal(of: id) { refusals[id] = why }
            else { next.formUnion(zones.filter { armRefusal(of: $0) == nil }) }
        }
        if next != monitoredGroupIDs { monitoredGroupIDs = next }   // one write for all
        return refusals
    }

    /// The zones monitored AND still able to be, in timeline order.
    var monitoredRecordZones: [UUID] {
        guard !monitoredGroupIDs.isEmpty else { return [] }
        return monitoredGroupIDs.filter { armRefusal(of: $0) == nil }.sorted { a, b in
            let sa = find(id: a)?.startTime ?? 0, sb = find(id: b)?.startTime ?? 0
            return sa != sb ? sa < sb : a.uuidString < b.uuidString
        }
    }

    /// Tells the engine which groups play which input. Allowed while recording: nothing the recording uses is touched.
    func syncGroupMonitors() {
        guard let engine else { return }
        engine.setMonitoredGroups(monitoredRecordZones.compactMap { id -> [String: Any]? in
            switch find(id: id)?.recordSource {
            case .audio(let ref)?:
                return ["group": id.uuidString, "first": NSNumber(value: ref.first), "count": NSNumber(value: ref.count)]
            case .midi(let ref)?:
                return resolvedMidiInput(ref).map { ["group": id.uuidString, "device": $0.id] }
            case nil: return nil
            }
        })
    }
}
