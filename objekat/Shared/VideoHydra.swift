import Foundation

// MARK: - The « Hydra » image effect: what the document holds of it (docs/spec/modele/video.md)
//
// A card holds a CODE (hydra.ojack.xyz's language) and the knobs that code declares. Pure data and pure text
// reading, here so that the resolver, the session file and their tests need neither JavaScript nor Metal
// (@see HydraScript for the compiler, HydraRender for the drawing).

nonisolated struct VideoHydra: Codable, Equatable, Hashable, Sendable {
    /// What the user wrote, valid or not.
    var code: String
    /// The last code that worked, kept only while `code` does not: it is the one drawn, everywhere, so that
    /// the preview, a still and the export agree while a mistake is being corrected.
    var working: String? = nil
    /// The knobs of the last code that worked, in its order. Their values are the effect's `values`, 0…1.
    var sliders: [Slider] = []
    /// The last code that worked does not read the entering picture (`s0`): the card is a source.
    var isSource: Bool? = nil
    /// The card's name: the model's it was laid from, or the one it was given. nil = « Hydra ».
    var name: String? = nil

    /// `slider("speed", 10, 0, 60)` in the code. The name is its identity: the value and the curve of a knob
    /// taken out of the code stay in the document, and come back with it.
    nonisolated struct Slider: Codable, Equatable, Hashable, Sendable {
        var name: String
        var value: Double
        var min: Double
        var max: Double

        /// The code's own value, on the 0…1 every image parameter is stored in.
        var normalizedDefault: Double {
            max == min ? 0 : Swift.min(Swift.max((value - min) / (max - min), 0), 1)
        }
        func real(_ normalized: Double) -> Double { min + normalized * (max - min) }
    }

    /// The text does not work as it stands.
    var isMistaken: Bool { working != nil }

    /// The code to draw.
    var drawn: String { working ?? code }

    /// A new card: the picture goes through untouched.
    static let empty = VideoHydra(code: "src(s0).out()")

    /// Steps per second of a code with a memory: Hydra's own pace, one per refresh of the screen.
    static let rate = 60.0

    // MARK: Memory

    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: Bool] = [:]

    /// The picture depends on the ones before it: the code reads one of its own outputs, or changes a
    /// variable as it goes. Read in the TEXT, since the resolver asks at every tick, and on the safe side: a
    /// code wrongly taken for one with a memory only costs its replay.
    static func remembers(_ code: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let k = known[code] { return k }
        let bare = code
            .replacingOccurrences(of: #"/\*[\s\S]*?\*/|(?<!:)//[^\n]*"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\b(out|render)\s*\(\s*o[0-3]\s*\)"#, with: "$1()", options: .regularExpression)
        let answer = bare.range(of: #"\bo[0-3]\b|\+\+|--|[-+*/%|&^]=|\bupdate\b|\bafterUpdate\b|=>\s*\(?\s*\w+\s*=[^=>]|=>\s*\{"#,
                                options: .regularExpression) != nil
        if known.count > 256 { known.removeAll() }
        known[code] = answer
        return answer
    }

    /// The Hydra cards of a chain that draw something.
    static func cards(_ chain: [VideoEffect]) -> [VideoEffect] {
        VideoEffect.leaves(chain).filter { $0.kind == .hydra && $0.isActive }
    }

    static func hasMemory(_ e: VideoEffect) -> Bool {
        e.kind == .hydra && e.isActive && remembers(e.hydra?.drawn ?? "")
    }
}
