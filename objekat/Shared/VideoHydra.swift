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
    /// How a source meets the picture that enters its card. nil = laid over it.
    var mix: Mix? = nil

    /// The ways of combining, Hydra's own. The amount is the effect's value `mixKey`, 1 when never touched.
    nonisolated enum Mix: String, Codable, CaseIterable, Sendable {
        case blend, add, mult, diff, modulate
        var labelKey: String { "video.fx.hydra.mix.\(rawValue)" }
        fileprivate var function: String { self == .blend ? "objekatMix" : self == .diff ? "objekatDiff" : rawValue }
    }
    static let mixKey = "hydra.mix"

    /// The card is a source that can be mixed: its code is one plain chain (@see readChain).
    var canMix: Bool { isSource == true && Self.chain(drawn) != nil }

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

    // MARK: Cards that follow each other
    //
    // `osc` then `rotate`, as two cards, must give what `osc(…).rotate(…)` gives. Drawn apart they would not:
    // the second would turn a finished picture, whose edges then show, where the code turns an endless
    // pattern. So the cards that can be read as one chain are joined into ONE code when they are drawn. The
    // document keeps them apart.

    /// A code that is one plain chain ending in `.out()`: what stands before that, and whether it goes on from
    /// the entering picture alone (`src(s0)…`), so that it may be hung on the chain before it.
    private struct Chain { var body: String; var follows: Bool }
    nonisolated(unsafe) private static var chains: [String: Chain?] = [:]

    private static func chain(_ code: String) -> Chain? {
        lock.lock(); defer { lock.unlock() }
        if let k = chains[code] { return k }
        let answer = readChain(code)
        if chains.count > 256 { chains.removeAll() }
        chains[code] = .some(answer)
        return answer
    }

    private static func readChain(_ code: String) -> Chain? {
        var body = code.replacingOccurrences(of: #"/\*[\s\S]*?\*/|(?<!:)//[^\n]*"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.hasSuffix(".out()") else { return nil }
        body = String(body.dropLast(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        // Statements, other outputs, shared chance, a slider whose name is not written there: left alone.
        guard body.range(of: #"[;`]|=(?!>)|\bo[0-3]\b|\b(out|render|random|update|afterUpdate|setFunction)\b|\bslider\b(?!\(\s*["'])"#, options: .regularExpression) == nil
        else { return nil }
        // Several statements with no semicolon: at the outer level, a new line may only go on with a dot.
        var depth = 0, isNewLine = false
        for ch in body {
            if depth == 0, isNewLine, !ch.isWhitespace, ch != "." { return nil }
            if ch == "(" || ch == "[" || ch == "{" { depth += 1 } else if ch == ")" || ch == "]" || ch == "}" { depth -= 1 }
            if ch.isNewline { isNewLine = true } else if !ch.isWhitespace { isNewLine = false }
        }
        guard let head = body.range(of: #"^src\(\s*s0\s*\)"#, options: .regularExpression) else { return Chain(body: body, follows: false) }
        let rest = String(body[head.upperBound...])
        let isAlone = rest.range(of: #"\bs0\b"#, options: .regularExpression) == nil
        return Chain(body: isAlone ? rest : body, follows: isAlone)
    }

    /// A source that is mixed, as the code that mixes it: `src(s0).blend(osc(…), amount)`. One laid over at full is
    /// left as it is.
    private static func mixed(_ e: VideoEffect) -> VideoEffect {
        guard e.kind == .hydra, !e.isContainer, let h = e.hydra, h.canMix, let c = chain(h.drawn) else { return e }
        let amount = e.value(mixKey), mix = h.mix ?? .blend
        guard mix != .blend || amount < 0.9995 else { return e }
        var out = e
        out.hydra = VideoHydra(code: "src(s0)\n.\(mix.function)(\(c.body), slider(\"\(mixKey)\", 1, 0, 1))\n.out()",
                               sliders: h.sliders + [Slider(name: mixKey, value: 1, min: 0, max: 1)])
        out.values[mixKey] = amount
        return out
    }

    /// The series with its joinable cards joined, those at rest left out. A joined card goes by the id of the
    /// last one. `canDraw`: a joined code that does not work, or not
    /// yet, leaves its cards apart.
    static func joined(_ cards: [VideoEffect], canDraw: (String) -> Bool) -> [VideoEffect] {
        let series = cards.contains { $0.kind == .hydra } ? cards.map(mixed) : cards
        guard series.lazy.filter({ $0.kind == .hydra && $0.isActive }).prefix(2).count == 2 else { return series }
        var out: [VideoEffect] = [], run: [(VideoEffect, Chain)] = []
        func close() {
            defer { run = [] }
            guard run.count > 1 else { out += run.map(\.0); return }
            var code = run[0].1.follows ? "src(s0)" : "", values: [String: Double] = [:], sliders: [Slider] = []
            for (i, (e, c)) in run.enumerated() {
                // Two cards may both have an « Angle »: each keeps its own.
                code += c.body.replacingOccurrences(of: #"\bslider\(\s*(["'])"#, with: "slider($1\(i)|", options: .regularExpression)
                for s in e.hydra?.sliders ?? [] {
                    values["\(i)|\(s.name)"] = e.value(s.name)
                    var n = s; n.name = "\(i)|\(s.name)"; sliders.append(n)
                }
            }
            code += "\n.out()"
            guard canDraw(code), var one = run.last?.0 else { out += run.map(\.0); return }
            one.hydra = VideoHydra(code: code, sliders: sliders)
            one.values = values
            out.append(one)
        }
        for e in series {
            guard e.isContainer || e.isActive else { continue }
            guard !e.isContainer, e.kind == .hydra, let c = chain(e.hydra?.drawn ?? "") else { close(); out.append(e); continue }
            if !c.follows { close() }
            run.append((e, c))
        }
        close()
        return out
    }

    static func hasMemory(_ e: VideoEffect) -> Bool {
        e.kind == .hydra && e.isActive && remembers(e.hydra?.drawn ?? "")
    }
}
