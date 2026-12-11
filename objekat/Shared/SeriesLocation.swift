import Foundation

// MARK: - A series of a chain tree, and the per-branch settings of a parallel block
//
// Shared by EVERY chain that has the series / parallel shape: the sound's plugin chain (`ObjectPlugin`,
// @see SynopticMapping) and the picture's effect chain (`VideoEffect`, @see VideoEffectChain). Two trees,
// one vocabulary: a '+' names a place, a branch has a gain and a mute, whatever the chain carries.
//
// Compiled alone by `tools/test_video_effect_chain.swift`.

/// Locates a SERIES in the model tree, so as to target an insertion: the root (the trunk),
/// or the branch `voiceIndex` of the parallel block carried by the entry `blockID` (a plugin's rack or an
/// image effect's).
nonisolated enum SeriesLocation: Hashable {
    case root
    case voice(blockID: UUID, voiceIndex: Int)
    /// The single series of an FX link's block (`ObjectPlugin.fxBlock`): what a hand drops into is
    /// the bin's DEFINITION, so the gestures aimed here are redirected to the bin
    /// (@see EditViewModel+FXLink).
    case block(blockID: UUID)

    var key: String {
        switch self {
        case .root:                       return "root"
        case .voice(let b, let i):        return "voice-\(b.uuidString)-\(i)"
        case .block(let b):               return "block-\(b.uuidString)"
        }
    }
}

/// The per-branch settings of a parallel block, aligned on its voices. A list written short (an older file,
/// a branch just added) reads 0 dB and not muted for what it lacks.
nonisolated enum ParallelVoices {
    /// The dB gain per branch, padded / truncated to `count` at 0 dB.
    static func paddedGains(_ gains: [Float]?, count: Int) -> [Float] {
        var w = gains ?? []
        if w.count < count { w += Array(repeating: 0, count: count - w.count) }
        else if w.count > count { w = Array(w.prefix(count)) }
        return w
    }

    /// The mute per branch, padded / truncated to `count` with `false`.
    static func paddedMutes(_ mutes: [Bool]?, count: Int) -> [Bool] {
        var m = mutes ?? []
        if m.count < count { m += Array(repeating: false, count: count - m.count) }
        else if m.count > count { m = Array(m.prefix(count)) }
        return m
    }
}
