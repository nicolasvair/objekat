import SwiftUI
import AppKit

// MARK: - The timeline's side of the recording zones
//
// The canvas resolves WHERE (a lane, an instant, the [ o ] under a point) and hands it to the view
// model, whose planner decides WHAT (@see RecordZonePlanner, EditViewModel+RecordZones). The blocks
// stay pure drawing: the [ o ] is drawn by `GroupBlocksCanvas` and hit-tested here, on `laneEntries`.

extension TimelineView {

    /// The lane and the (snapped) instant under a drop location, with the width of the view in
    /// seconds — the same reading the file drop makes (`placeDroppedEntries`).
    private func recordDropPoint(at loc: CGPoint) -> (lane: Int, time: Double, visibleSecs: Double) {
        let lane = max(0, Int((loc.y - rulerHeight) / laneStep))
        let time = max(0, viewModel.snappedTimePure(loc.x / pixelsPerSecond, on: .row(lane)))
        return (lane, time, Double(viewportWidth) / pixelsPerSecond)
    }

    /// Inputs are hovering the timeline: lays the ghosts (one per input, on the lanes from the hand's
    /// downwards) and answers the cursor. nil when the drag in flight is not an input.
    func recordInputHover(at loc: CGPoint) -> DropOperation? {
        guard let drag = InputDragSession.shared.current else { return nil }
        let p = recordDropPoint(at: loc)
        let plans = viewModel.planInputDrag(drag, displayLane: p.lane, time: p.time,
                                            visibleSpanSecs: p.visibleSecs, pixelsPerSecond: pixelsPerSecond)
        let ghosts = viewModel.recordDropGhosts(for: plans, drag: drag, displayLane: p.lane, time: p.time)
        if viewModel.recordDropGhosts != ghosts { viewModel.recordDropGhosts = ghosts }
        // Never `.forbidden`: the system would then swallow the drop, and nothing could say why (I-MID-15).
        return RecordZonePlanner.isRefused(plans) ? .move : .copy
    }

    func endRecordInputHover() {
        if !viewModel.recordDropGhosts.isEmpty { viewModel.recordDropGhosts = [] }
    }

    /// The provider of a drop, when it carries inputs: the zones are made (or the inputs assigned) at the
    /// lane and instant of the hand — read here, synchronously — once the payload is decoded.
    func receiveInputDrop(_ provider: NSItemProvider, at loc: CGPoint) {
        let p = recordDropPoint(at: loc)
        let pps = pixelsPerSecond
        let vm = viewModel
        InputDragSession.shared.end()
        InputDragSession.read(provider) { drag in
            guard let drag else { return }
            vm.dropInputs(drag, displayLane: p.lane, time: p.time,
                                 visibleSpanSecs: p.visibleSecs, pixelsPerSecond: pps)
        }
    }

    /// The [ o ] or speaker of an ABSENT input under `point`: not a button, but its click says why.
    func absentRecordIconHit(at point: CGPoint) -> Bool {
        let channels = AudioDeviceStatus.shared.snapshot.inputChannels
        return viewModel.laneEntries.contains { e in
            guard e.item.isGroup, viewModel.recordZoneIcon(of: e.item, channels: channels) == .absent else { return false }
            let block = clipRect(for: e)
            return RecordZoneIcon.hitRect(in: block)?.contains(point) == true
                || RecordZoneIcon.monitorHitRect(in: block)?.contains(point) == true
        }
    }

    /// The zone (or the group holding zones) whose [ o ] or speaker is under `point` (canvas coordinates), when it can be clicked: the
    /// input is on the card. An absent one is not a button, the click is the block's.
    func recordIconHit(at point: CGPoint) -> (zone: UUID, button: RecordZoneIcon.Button)? {
        let channels = AudioDeviceStatus.shared.snapshot.inputChannels
        for e in viewModel.laneEntries where e.item.isGroup {
            let block = clipRect(for: e)
            guard block.contains(point), let state = viewModel.recordZoneIcon(of: e.item, channels: channels), state != .absent else { continue }
            if RecordZoneIcon.hitRect(in: block)?.contains(point) == true { return (e.item.id, .record) }
            if RecordZoneIcon.monitorHitRect(in: block)?.contains(point) == true { return (e.item.id, .monitor) }
        }
        return nil
    }

    /// Takes the zones to the state asked for: armed, or monitored.
    func setRecordButton(_ button: RecordZoneIcon.Button, ids: [UUID], on: Bool) {
        switch button {
        case .record: viewModel.setArmed(ids: ids, on: on)
        case .monitor: viewModel.setGroupMonitor(ids: ids, on: on)
        }
    }

    func isRecordButtonOn(_ button: RecordZoneIcon.Button, _ id: UUID) -> Bool {
        let item = viewModel.find(id: id), channels = AudioDeviceStatus.shared.snapshot.inputChannels
        switch button {
        case .record: return item.flatMap { viewModel.recordZoneIcon(of: $0, channels: channels) } == .armed
        case .monitor: return item.flatMap { viewModel.monitorIcon(of: $0, channels: channels) } == .on
        }
    }
}
