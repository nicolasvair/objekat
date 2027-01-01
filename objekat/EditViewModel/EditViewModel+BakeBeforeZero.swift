import Foundation

// A render starts at 0 at the earliest: matter laid before zero (M-GRP-26) would be written as silence. Its render is
// made from a temporary copy, laid later by whole bars, so that nothing of it is before zero any more.

extension EditViewModel {

    /// How much later a render that starts at `start` must be laid: 0 when nothing is before zero. Whole bars, so
    /// that what follows the tempo falls on the same beats, then the nearest whole sample: a start that falls between two
    /// samples is faded in by the engine (40 samples), as a read that begins inside the sound.
    func bakeShift(from start: Double) -> Double {
        guard start < 0 else { return 0 }
        let bar = 60 / max(1, tempo) * 4 / Double(max(1, timeSigDenominator)) * Double(max(1, timeSigNumerator))
        let snap = AudioDeviceStatus.shared.snapshot
        let rate = snap.sampleRate > 0 ? snap.sampleRate : 44100
        return ((-start / bar).rounded(.up) * bar * rate).rounded(.up) / rate
    }

    /// Renders `object` (which starts before zero) through its temporary copy, on `start…end` as the timeline has them.
    /// The copy is in the engine alone, silent, and goes when the render ends. `asContent`: the render of a content
    /// root (its faders are the model's), otherwise that of a group whose tail stays on the instance.
    func renderShiftedCopy(of object: SoundObject, liveID: UUID, asContent: Bool, to wav: URL,
                           start: Double, end: Double, completion: @escaping (Bool) -> Void) {
        guard let engine else { completion(false); return }
        let shift = bakeShift(from: start)
        let place = tempoFrame(of: liveID)
        var source = steady(frozenTuning(withCapturedPluginStates(object)), in: place)      // the copy plays elsewhere on the timeline
        // Played by the group above it: the copy, which leaves that group, takes its instruments along.
        if source.instruments.isEmpty, source.isMIDI || source.isGroup,
           let host = ancestorChain(of: liveID).first(where: { $0.isGroup && !$0.instruments.isEmpty }) {
            let held = withCapturedPluginStates(host)
            source.instruments = held.instruments
            if let block = held.instrumentBlock { source.plugins.insert(block, at: 0) }
        }
        let copy = deepFreshCopy(Self.shiftingStarts(source, by: shift))
        let work = self.work
        work.engineCopies[copy.id] = copy
        syncAdd(copy)
        bakeRenderKeys[liveID] = copy.id
        rustRenderContent[copy.id] = (copy, place.shifted(by: shift))
        let done: (Bool) -> Void = { [weak self] ok in
            work.bakeRenderKeys[liveID] = nil
            self?.dropEngineCopy(copy.id, of: work)
            completion(ok)
        }
        if asContent {
            engine.renderConsolidateContent(toFileAsync: copy.id.uuidString, filePath: wav.path,
                                            start: start + shift, end: end + shift,
                                            faders: contentRenderFaders(of: copy), completion: done)
        } else {
            engine.renderGroup(toFileAsync: copy.id.uuidString, filePath: wav.path,
                               start: start + shift, end: end + shift, completion: done)
        }
    }
}

extension EditViewModel {
    /// Detaching brings the content back at normal speed: heard at another pitch when the instance has a speed of its own.
    func detachingChangesPitch(_ placement: SoundObject) -> Bool {
        abs(placement.speedRatio - 1) > 1e-6 || placement.hasSpeedCurve
    }
}
