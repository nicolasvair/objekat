import Foundation

extension EditViewModel {

    // MARK: - A clip seen through another window

    /// Puts the edges of `obj` at `start` and `start + duration`, its matter staying where it is: the curves and the marks,
    /// told from its start, are told again from the new one, and the file is read from the place that belongs there — the
    /// loop, the reversal and the speed curve together (@see ClipReading.window). No fade, no engine. A clip only.
    static func retrim(_ obj: inout SoundObject, start: Double, duration: Double) {
        let whole = obj.reading
        let delta = start - obj.startTime
        obj.startTime = start
        obj.duration = duration
        obj.automation = obj.automation.shiftedInTime(by: -delta)
        obj.markers = obj.markers.shiftedInTime(by: -delta)
        obj.takeMatter(of: whole, from: delta)
    }

    /// Pushes a clip's position, its length and what it reads, without the rest of `syncPosition` (curves, lane).
    func pushWindow(_ obj: SoundObject) {
        guard case .clip(_, let so, _, _, _) = obj.kind else { return }
        let bounds = clipLoopFileBounds(obj)
        engine?.updatePosition(obj.startTime, duration: obj.duration,
                               sourceOffset: so, loopEnabled: obj.loopEnabled,
                               loopRangeStart: bounds.start, loopRangeEnd: bounds.end,
                               forID: obj.id.uuidString)
    }

    /// For the pieces of a clip just cut, whose engine clip was created or reduced without the loop (@see OBJEngineCore
    /// splitSoundObjectWithID:) — nothing else would lay the loop range and its phase on them. A no-op for a clip that
    /// does not loop.
    func pushLoopWindow(_ obj: SoundObject) {
        if obj.loopEnabled { pushWindow(obj) }
    }
}
