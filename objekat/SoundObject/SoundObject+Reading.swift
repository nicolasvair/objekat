import Foundation

// What an audio clip reads, seen from the object (@see ClipReading for the arithmetic).
extension SoundObject {

    /// What this audio clip reads (nil for anything else). `loopEnabled` false = read without its stored bounds.
    var reading: ClipReading? {
        guard case .clip(_, let so, let fd, _, let rev) = kind else { return nil }
        let loops = loopEnabled && loopRangeStart != nil
        return ClipReading(sourceOffset: so, duration: duration, fileDuration: fd, warp: speedWarp, isReversed: rev,
                           loopStart: loops ? loopRangeStart : nil, loopEnd: loops ? (loopRangeEnd ?? duration) : nil)
    }

    /// Makes this clip the piece of `whole` that opens `delta` seconds after its left edge: its offset and its loop's
    /// bounds. Called once the piece has ITS length and ITS curves (@see AutomationLane.splitInTime, shiftedInTime).
    /// The one door for a trim, a cut, a deletion, an overwrite, a copied zone. A no-op on anything but a clip.
    mutating func takeMatter(of whole: ClipReading?, from delta: Double) {
        guard let whole, isClip else { return }
        let w = whole.window(movedBy: delta, duration: duration, warp: speedWarp)
        sourceOffset = w.sourceOffset
        if w.loopStart != nil { loopRangeStart = w.loopStart; loopRangeEnd = w.loopEnd }
    }
}
