import Foundation

// MARK: - Models of coded effects: codes ready to use, with their knobs (docs/spec/modele/video.md, M-HYD-10, -11)
//
// What lets one make and treat images WITHOUT writing: a model is laid from the effect picker, moved by its
// knobs, automated like any effect. Laying one copies its code into the card, which owes the model nothing
// afterwards. The shipped ones come with their language (@see ShaderCatalogue); the user's are files, common to
// all projects (@see ShaderModelStore).

nonisolated struct ShaderModel: Identifiable, Hashable, Sendable {
    /// The shipped ones: their key. The user's: "mine:" and their name.
    var id: String
    /// Its language (@see VideoShader.languageID).
    var language: String
    var name: String
    var code: String
    /// Makes an image out of nothing; otherwise treats the one it receives.
    var isSource: Bool
    /// Its place in the picker (@see ShaderCatalogue.Group).
    var group: String
    /// The knobs' positions, 0…1; those left out are where the code puts them.
    var values: [String: Double] = [:]
    var isMine = false

    /// The names of its knobs, in the code's order: what the picker says of it.
    var knobs: [String] {
        guard let r = try? NSRegularExpression(pattern: #"slider\(\s*"([^"]+)""#) else { return [] }
        var out: [String] = []
        for m in r.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
            if let range = Range(m.range(at: 1), in: code), !out.contains(String(code[range])) { out.append(String(code[range])) }
        }
        return out
    }
}

nonisolated extension ShaderLanguage {
    /// The shipped models, in the interface's language. Once laid, a card keeps the names its knobs were given: they
    /// are what its values and its curves go by.
    var models: [ShaderModel] {
        let tongue = Localization.current
        let sources = Set(catalogue.groups.filter(\.source).map(\.id))
        return catalogue.models.map { m in
            let code = catalogue.knobs.reduce(m.code.joined(separator: "\n")) {
                $0.replacingOccurrences(of: "\"{\($1.key)}\"", with: "\"" + $1.value.shown(in: tongue) + "\"")
            }
            return ShaderModel(id: m.id, language: id, name: m.name.shown(in: tongue), code: code,
                               isSource: sources.contains(m.group), group: m.group)
        }
    }

    static var installed: [ShaderLanguage] { ShaderLanguages.all.compactMap { $0 as? ShaderLanguage } }

    /// The name of a language, there or not.
    static func name(_ id: String) -> String {
        ShaderLanguages.reader(id)?.name ?? (id == VideoShader.firstLanguage ? L(VideoEffect.Kind.shader.labelKey) : id)
    }
}

/// The user's models: one JSON file each, in a folder of the preset library — so a test process has a library
/// of its own, as for the plugins' presets (@see PluginPresetLibrary.shared). They outlive the extension that reads them.
nonisolated final class ShaderModelStore: @unchecked Sendable {
    private static let first = ShaderModelStore(VideoShader.firstLanguage)
    static func of(_ language: String) -> ShaderModelStore { language == first.language ? first : ShaderModelStore(language) }

    let language: String
    let folder: URL
    let fileExtension: String

    /// Hydra's folder and extension date from before the other languages.
    init(_ language: String) {
        self.language = language
        let isFirst = language == VideoShader.firstLanguage
        folder = PluginPresetLibrary.shared.root.appendingPathComponent(isFirst ? "Hydra" : "Shader-" + language, isDirectory: true)
        fileExtension = isFirst ? "objhydra" : "objshader"
    }

    private struct File: Codable {
        var format = 1
        var name: String
        var code: String
        var isSource: Bool
        var values: [String: Double]
    }

    private func url(_ name: String) -> URL {
        folder.appendingPathComponent(PluginPresetLibrary.fileStem(name) + "." + fileExtension)
    }

    /// Sorted by name. A file that cannot be read is left alone, and out of the list.
    var models: [ShaderModel] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == fileExtension }
            .compactMap { try? JSONDecoder().decode(File.self, from: Data(contentsOf: $0)) }
            .map { ShaderModel(id: "mine:" + $0.name, language: language, name: $0.name, code: $0.code, isSource: $0.isSource,
                              group: $0.isSource ? "source" : "effect", values: $0.values, isMine: true) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The user's and the shipped ones, of every language installed.
    static var all: [ShaderModel] { ShaderLanguage.installed.flatMap { of($0.id).models + $0.models } }

    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url(name).path) }

    /// Writes a model, over the one of that name if there is one.
    func save(_ rawName: String, code: String, isSource: Bool, values: [String: Double]) throws -> ShaderModel {
        guard let name = PluginPresetLibrary.normalisedName(rawName) else { throw PluginPresetLibrary.LibraryError.emptyName }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try enc.encode(File(name: name, code: code, isSource: isSource, values: values)).write(to: url(name), options: .atomic)
        } catch { throw PluginPresetLibrary.LibraryError.io(error.localizedDescription) }
        return ShaderModel(id: "mine:" + name, language: language, name: name, code: code, isSource: isSource,
                           group: isSource ? "source" : "effect", values: values, isMine: true)
    }

    func delete(_ name: String) throws {
        guard exists(name) else { throw PluginPresetLibrary.LibraryError.notFound(name) }
        do { try FileManager.default.removeItem(at: url(name)) }
        catch { throw PluginPresetLibrary.LibraryError.io(error.localizedDescription) }
    }
}
