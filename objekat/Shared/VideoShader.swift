import Foundation

// MARK: - A coded image effect: what the document holds of it (docs/spec/modele/video.md)
//
// A card holds a CODE and the knobs that code declares. The app draws it; what the code is written in, a LANGUAGE,
// comes from an extension (@see ShaderReader, ShaderLanguage). Hydra is the first of them, and the only one so far.
// Pure data, here so that the resolver, the session file and their tests need neither JavaScript nor Metal
// (@see ShaderScript for the compiling, ShaderRender for the drawing).

/// What the text of a code says without running it, as its language reads it.
nonisolated struct ShaderReading: Decodable, Equatable, Sendable {
    /// The picture depends on the ones before it. Read in the TEXT, since the resolver asks at every tick, and on
    /// the safe side: a code wrongly taken for one with a memory only costs its replay.
    var memory = true
    /// It is one plain chain, which may be joined or mixed (@see VideoShader.joined).
    var chain = false
    /// That chain goes on from the entering picture alone: it may be hung on the card before it.
    var follows = false
}

/// A language, as the document's side needs it: its extension is installed. Any thread; the same text always gives
/// the same answer.
nonisolated protocol ShaderReader: AnyObject, Sendable {
    /// What the documents call it.
    var id: String { get }
    var name: String { get }
    /// A new card's code: the picture goes through untouched.
    var emptyCode: String { get }
    func reading(_ code: String) -> ShaderReading
    /// Chains that follow each other as ONE code. The knob « Angle » of the second is then named « 1|Angle ».
    func joined(_ codes: [String]) -> String?
    /// A source mixed with the entering picture, by an amount that is the knob `knob`.
    func mixed(_ code: String, _ mix: VideoShader.Mix, knob: String) -> String?
}

/// The languages installed (@see ExtensionRegistry.reload).
nonisolated enum ShaderLanguages {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [any ShaderReader] = []

    static var all: [any ShaderReader] { lock.lock(); defer { lock.unlock() }; return known }
    static func reader(_ id: String) -> (any ShaderReader)? { all.first { $0.id == id } }
    static func install(_ languages: [any ShaderReader]) { lock.lock(); known = languages; lock.unlock() }
}

nonisolated struct VideoShader: Codable, Equatable, Hashable, Sendable {
    /// What the user wrote, valid or not.
    var code: String
    /// The last code that worked, kept only while `code` does not: it is the one drawn, everywhere, so that
    /// the preview, a still and the export agree while a mistake is being corrected.
    var working: String? = nil
    /// The knobs of the last code that worked, in its order. Their values are the effect's `values`, 0…1.
    var sliders: [Slider] = []
    /// The last code that worked does not read the entering picture (`s0`): the card is a source.
    var isSource: Bool? = nil
    /// What the code is written in. nil = Hydra, the only one there was when the format was set.
    var language: String? = nil
    /// The card's name: the model's it was laid from, or the one it was given. nil = its language's.
    var name: String? = nil
    /// How a source meets the picture that enters its card. nil = laid over it.
    var mix: Mix? = nil

    /// The ways of combining. The amount is the effect's value `mixKey`, 1 when never touched.
    nonisolated enum Mix: String, Codable, CaseIterable, Sendable {
        case blend, add, mult, diff, modulate
        var labelKey: String { "video.fx.shader.mix.\(rawValue)" }
    }
    /// A key of the documents: it keeps the name of the first language.
    static let mixKey = "hydra.mix"

    static let firstLanguage = "hydra"
    var languageID: String { language ?? Self.firstLanguage }
    /// nil = its extension is not there: the card lets the picture through, and keeps everything (M-HYD-26).
    var reader: (any ShaderReader)? { ShaderLanguages.reader(languageID) }

    /// The card is a source that can be mixed: its code is one plain chain.
    var canMix: Bool { isSource == true && reader?.reading(drawn).chain == true }

    /// The same card with another code.
    private func holding(_ code: String, _ sliders: [Slider]) -> VideoShader {
        VideoShader(code: code, sliders: sliders, language: language)
    }

    /// `slider("speed", 10, 0, 60)` in the code. The name is its identity: the value and the curve of a knob
    /// taken out of the code stay in the document, and come back with it.
    nonisolated struct Slider: Codable, Equatable, Hashable, Sendable {
        var name: String
        var value: Double
        var min: Double
        var max: Double
        /// It moves by this much, from `min` (a number of sides, of columns). nil = freely.
        var step: Double? = nil

        /// The code's own value, on the 0…1 every image parameter is stored in.
        var normalizedDefault: Double {
            max == min ? 0 : Swift.min(Swift.max((value - min) / (max - min), 0), 1)
        }
        func real(_ normalized: Double) -> Double {
            let v = min + normalized * (max - min)
            guard let step, step > 0 else { return v }
            return Swift.min(max, min + ((v - min) / step).rounded() * step)
        }
    }

    /// The text does not work as it stands.
    var isMistaken: Bool { working != nil }

    /// The code to draw.
    var drawn: String { working ?? code }

    /// A new card in a language that is there.
    static func fresh(_ id: String = firstLanguage) -> VideoShader? {
        ShaderLanguages.reader(id).map { VideoShader(code: $0.emptyCode, language: id == firstLanguage ? nil : id) }
    }

    /// Steps per second of a code with a memory: one per refresh of the usual screen, as in Hydra.
    static let rate = 60.0

    /// The shader cards of a chain that draw something.
    static func cards(_ chain: [VideoEffect]) -> [VideoEffect] {
        VideoEffect.leaves(chain).filter { $0.kind == .shader && $0.isActive }
    }

    // MARK: Cards that follow each other
    //
    // `osc` then `rotate`, as two cards, must give what `osc(…).rotate(…)` gives. Drawn apart they would not:
    // the second would turn a finished picture, whose edges then show, where the code turns an endless
    // pattern. So the cards that can be read as one chain are joined into ONE code when they are drawn. The
    // document keeps them apart.

    /// A source that is mixed, as the code that mixes it. One laid over at full is left as it is.
    private static func mixed(_ e: VideoEffect) -> VideoEffect {
        guard e.kind == .shader, !e.isContainer, let h = e.shader, h.canMix else { return e }
        let amount = e.value(mixKey), mix = h.mix ?? .blend
        guard mix != .blend || amount < 0.9995, let code = h.reader?.mixed(h.drawn, mix, knob: mixKey) else { return e }
        var out = e
        out.shader = h.holding(code, h.sliders + [Slider(name: mixKey, value: 1, min: 0, max: 1)])
        out.values[mixKey] = amount
        return out
    }

    /// The series with its joinable cards joined, those at rest left out. A joined card goes by the id of the
    /// last one. `canDraw`: a joined code that does not work, or not yet, leaves its cards apart.
    static func joined(_ cards: [VideoEffect], canDraw: (VideoShader) -> Bool) -> [VideoEffect] {
        let series = cards.contains { $0.kind == .shader } ? cards.map(mixed) : cards
        guard series.lazy.filter({ $0.kind == .shader && $0.isActive }).prefix(2).count == 2 else { return series }
        var out: [VideoEffect] = [], run: [(card: VideoEffect, shader: VideoShader)] = []
        func close() {
            defer { run = [] }
            guard run.count > 1, var one = run.last?.card, let code = run[0].shader.reader?.joined(run.map(\.shader.drawn))
            else { out += run.map(\.card); return }
            var values: [String: Double] = [:], sliders: [Slider] = []
            for (i, (e, shader)) in run.enumerated() {
                for s in shader.sliders {
                    values["\(i)|\(s.name)"] = e.value(s.name)
                    var n = s; n.name = "\(i)|\(s.name)"; sliders.append(n)
                }
            }
            let shader = run[0].shader.holding(code, sliders)
            guard canDraw(shader) else { out += run.map(\.card); return }
            one.shader = shader
            one.values = values
            out.append(one)
        }
        for e in series {
            guard e.isContainer || e.isActive else { continue }
            guard !e.isContainer, e.kind == .shader, let shader = e.shader, let reading = shader.reader?.reading(shader.drawn),
                  reading.chain else { close(); out.append(e); continue }
            if !reading.follows || run.last.map({ $0.shader.languageID != shader.languageID }) ?? false { close() }
            run.append((e, shader))
        }
        close()
        return out
    }

    static func hasMemory(_ e: VideoEffect) -> Bool {
        guard e.kind == .shader, e.isActive, let shader = e.shader else { return false }
        return shader.reader?.reading(shader.drawn).memory ?? false
    }

    /// The languages a chain asks for and that are not there.
    static func absentLanguages(_ chain: [VideoEffect]) -> [String] {
        var out: [String] = []
        for e in VideoEffect.leaves(chain) where e.kind == .shader && e.isEnabled {
            if let s = e.shader, s.reader == nil, !out.contains(s.languageID) { out.append(s.languageID) }
        }
        return out
    }
}
