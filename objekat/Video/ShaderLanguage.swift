import Foundation
import JavaScriptCore

// MARK: - The language of a coded image effect, brought by an extension (docs/spec/modele/controle.md, M-CTL-17)
//
// An extension's folder holds a COMPILER, one JavaScript file that turns a code into fragment shaders, and the models
// that go with it. The app does everything else: the cards, their knobs and curves, the drawing, the export. The
// contract is written in `tools/scripts/hydra/README.md`; in short, the compiler leaves an object `__objekat`:
//
//     begin()  describe(trial)  frame(json)     one world per card (@see ShaderScript)
//     read(code)  join(codes)  mix(code, …)     what the text says, optional (@see ShaderReader)
//
// The text is read in ONE world, kept, where no user's code ever runs.

/// A text in the interface's languages, or the same in all.
nonisolated struct ShaderText: Decodable, Equatable, Sendable {
    let texts: [String: String]

    init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if let one = try? c.decode(String.self) { texts = ["en": one] } else { texts = try c.decode([String: String].self) }
    }

    func shown(in language: String) -> String { texts[language] ?? texts["en"] ?? texts.values.sorted().first ?? "" }
}

/// `models.json`.
nonisolated struct ShaderCatalogue: Decodable, Equatable, Sendable {
    /// A part of the picker. The user's own models go in `source` and `effect`.
    struct Group: Decodable, Equatable, Sendable {
        var id: String
        /// Its models make an image out of nothing; otherwise they treat the one they receive.
        var source: Bool
        var title: ShaderText
    }
    struct Model: Decodable, Equatable, Sendable {
        var id: String
        var group: String
        var name: ShaderText
        /// Line by line. `"{speed}"` is a knob whose name is in `knobs`.
        var code: [String]
    }
    var empty = ""
    var about: ShaderText?
    /// The language's own words for a mistake (@see ShaderError.Reason).
    var errors: [String: ShaderText]?
    var groups: [Group] = []
    var knobs: [String: ShaderText] = [:]
    var models: [Model] = []
}

nonisolated final class ShaderLanguage: ShaderReader, @unchecked Sendable {
    let id: String
    let name: String
    let compiler: String
    let catalogue: ShaderCatalogue
    /// Tells this reading of the extension from the next: what was compiled by one is not the other's.
    let stamp = UUID()

    var emptyCode: String { catalogue.empty }

    private let lock = NSLock()
    private let context: JSContext
    private let host: JSValue
    private var readings: [String: ShaderReading] = [:]
    private var written: [String: String?] = [:]

    init(id: String, name: String, compiler: URL, models: URL?) throws {
        self.id = id; self.name = name
        do {
            self.compiler = try String(contentsOf: compiler, encoding: .utf8)
            catalogue = try models.map { try JSONDecoder().decode(ShaderCatalogue.self, from: Data(contentsOf: $0)) } ?? ShaderCatalogue()
        } catch { throw ShaderError(message: error.localizedDescription, line: nil) }
        (context, host) = try ShaderScript.world(self.compiler)
    }

    /// The same extension read again gives the same thing: what is compiled and drawn goes on.
    func isSame(as o: ShaderLanguage) -> Bool {
        id == o.id && name == o.name && compiler == o.compiler && catalogue == o.catalogue
    }

    // MARK: What a text says

    func reading(_ code: String) -> ShaderReading {
        lock.lock(); defer { lock.unlock() }
        if let k = readings[code] { return k }
        var answer = ShaderReading()
        if let text = ask("read", [code]), let r = try? JSONDecoder().decode(ShaderReading.self, from: Data(text.utf8)) { answer = r }
        if readings.count > 256 { readings.removeAll() }
        readings[code] = answer
        return answer
    }

    func joined(_ codes: [String]) -> String? { write("join", [codes], key: codes.joined(separator: "\u{0}")) }

    func mixed(_ code: String, _ mix: VideoShader.Mix, knob: String) -> String? {
        write("mix", [code, mix.rawValue, knob], key: mix.rawValue + "\u{1}" + code)
    }

    /// Asked for at every frame: kept.
    private func write(_ function: String, _ arguments: [Any], key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let k = written[key] { return k }
        let answer = ask(function, arguments)
        if written.count > 256 { written.removeAll() }
        written[key] = .some(answer)
        return answer
    }

    /// Under the lock. nil: the compiler has no such function, or it failed.
    private func ask(_ function: String, _ arguments: [Any]) -> String? {
        guard host.hasProperty(function) else { return nil }
        let answer = host.invokeMethod(function, withArguments: arguments)
        defer { context.exception = nil }
        guard context.exception == nil, let answer, answer.isString else { return nil }
        return answer.toString()
    }
}
