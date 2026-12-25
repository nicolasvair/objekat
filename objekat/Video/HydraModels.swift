import Foundation

// MARK: - Hydra models: codes ready to use, with their knobs (docs/spec/modele/video.md, M-HYD-10, -11)
//
// What lets one make and treat images WITHOUT writing: a model is laid from the effect picker, moved by its
// knobs, automated like any effect. Laying one copies its code into the card, which owes the model nothing
// afterwards. The shipped ones are here; the user's are files, common to all projects (@see HydraModelStore).

nonisolated struct HydraModel: Identifiable, Hashable, Sendable {
    /// Its place in the picker: Hydra's own functions, one a card, to be put one after the other (@see
    /// VideoHydra.joined), then the ready-made images and treatments.
    enum Group: String, CaseIterable, Sendable {
        case generator, geometry, color, combine, source, effect
        var titleKey: String { "video.fx.hydra.group.\(rawValue)" }
    }

    /// The shipped ones: their key. The user's: "mine:" and their name.
    var id: String
    var name: String
    var code: String
    /// Makes an image out of nothing; otherwise treats the one it receives.
    var isSource: Bool
    var group: Group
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

    // MARK: The shipped ones

    /// In the interface's language: `"{speed}"` in the codes below is a knob whose name is in the catalogue. Once
    /// laid, a card keeps the names it was given: they are what its values and its curves go by.
    static var shipped: [HydraModel] {
        func named(_ code: String) -> String {
            knobKeys.reduce(code) { $0.replacingOccurrences(of: "\"{\($1)}\"", with: "\"" + L("video.fx.hydra.knob.\($1)") + "\"") }
        }
        let blocks = functions.map { f in
            HydraModel(id: f.id, name: f.name, code: named((f.group == .generator ? "" : "src(s0)\n  .") + f.code + "\n  .out()"),
                       isSource: f.group == .generator, group: f.group)
        }
        return blocks + (sources.map { ($0, true) } + effects.map { ($0, false) }).map { m, isSource in
            HydraModel(id: m.id, name: L("video.fx.hydra.model.\(m.id)"), code: named(m.code), isSource: isSource,
                       group: isSource ? .source : .effect)
        }
    }

    static let knobKeys = ["amount", "angle", "blue", "color", "columns", "contrast", "count", "density", "gamma", "green",
                           "height", "hue", "levels", "offset", "offsetX", "offsetY", "positionX", "positionY", "red", "rows",
                           "sides", "size", "softness", "speed", "speedX", "speedY", "threshold", "turn",
                           "width", "zoom"]

    /// Hydra's functions. Their names are the language's: the same in the code, on the card and in every language.
    private static let functions: [(id: String, name: String, group: Group, code: String)] = [
        ("osc", "osc", .generator, #"osc(slider("{density}", 20, 1, 120), slider("{speed}", 0.1, -1, 1), slider("{color}", 0.8, 0, 3))"#),
        ("noise", "noise", .generator, #"noise(slider("{size}", 5, 0.5, 40), slider("{speed}", 0.2, 0, 2))"#),
        ("voronoi", "voronoi", .generator, #"voronoi(slider("{density}", 6, 1, 40), slider("{speed}", 0.3, 0, 2), slider("{softness}", 0.3, 0, 1))"#),
        ("shape", "shape", .generator, #"shape(slider("{sides}", 4, 3, 24, 1), slider("{size}", 0.4, 0.02, 1), slider("{softness}", 0.02, 0.001, 0.8))"#),
        ("gradient", "gradient", .generator, #"gradient(slider("{speed}", 0.3, 0, 2))"#),
        ("solid", "solid", .generator, #"solid(slider("{red}", 1, 0, 1), slider("{green}", 0.5, 0, 1), slider("{blue}", 0, 0, 1))"#),

        ("rotate", "rotate", .geometry, #"rotate(slider("{angle}", 0.8, -3.14, 3.14), slider("{turn}", 0, -2, 2))"#),
        ("scale", "scale", .geometry, #"scale(slider("{zoom}", 1.5, 0.1, 5), slider("{width}", 1, 0.1, 3), slider("{height}", 1, 0.1, 3))"#),
        ("scroll", "scroll", .geometry, #"scroll(slider("{positionX}", 0.2, -1, 1), slider("{positionY}", 0, -1, 1), slider("{speedX}", 0, -1, 1), slider("{speedY}", 0, -1, 1))"#),
        ("repeat", "repeat", .geometry, #"repeat(slider("{columns}", 3, 1, 24, 1), slider("{rows}", 3, 1, 24, 1), slider("{offsetX}", 0, 0, 1), slider("{offsetY}", 0, 0, 1))"#),
        ("kaleid", "kaleid", .geometry, #"kaleid(slider("{sides}", 4, 1, 24, 1))"#),
        ("pixelate", "pixelate", .geometry, #"pixelate(slider("{columns}", 32, 1, 200, 1), slider("{rows}", 18, 1, 200, 1))"#),

        ("color", "color", .color, #"color(slider("{red}", 1, -1, 3), slider("{green}", 0.5, -1, 3), slider("{blue}", 1, -1, 3))"#),
        ("hue", "hue", .color, #"hue(slider("{hue}", 0.4, 0, 1))"#),
        ("saturate", "saturate", .color, #"saturate(slider("{amount}", 2, 0, 5))"#),
        ("brightness", "brightness", .color, #"brightness(slider("{amount}", 0.3, -1, 1))"#),
        ("contrast", "contrast", .color, #"contrast(slider("{amount}", 1.6, 0, 5))"#),
        ("invert", "invert", .color, #"invert(slider("{amount}", 1, 0, 1))"#),
        ("posterize", "posterize", .color, #"posterize(slider("{levels}", 3, 2, 16, 1), slider("{gamma}", 0.6, 0.2, 2))"#),
        ("thresh", "thresh", .color, #"thresh(slider("{threshold}", 0.5, 0, 1), slider("{softness}", 0.04, 0.001, 0.5))"#),
        ("luma", "luma", .color, #"luma(slider("{threshold}", 0.5, 0, 1), slider("{softness}", 0.1, 0.001, 0.5))"#),
        ("colorama", "colorama", .color, #"colorama(slider("{amount}", 0.05, 0, 1))"#),
        ("shift", "shift", .color, #"shift(slider("{red}", 0.5, 0, 1), slider("{green}", 0, 0, 1), slider("{blue}", 0, 0, 1))"#),

        ("modulateOsc", "modulate · osc", .combine, #"modulate(osc(slider("{density}", 10, 1, 120), slider("{speed}", 0.1, -1, 1)), slider("{amount}", 0.1, 0, 1))"#),
        ("modulateNoise", "modulate · noise", .combine, #"modulate(noise(slider("{size}", 3, 0.5, 40), slider("{speed}", 0.2, 0, 2)), slider("{amount}", 0.1, 0, 1))"#),
        ("modulateVoronoi", "modulate · voronoi", .combine, #"modulate(voronoi(slider("{density}", 6, 1, 40), slider("{speed}", 0.3, 0, 2)), slider("{amount}", 0.1, 0, 1))"#),
        ("blendOsc", "blend · osc", .combine, #"blend(osc(slider("{density}", 20, 1, 120), slider("{speed}", 0.1, -1, 1), slider("{color}", 0.8, 0, 3)), slider("{amount}", 0.5, 0, 1))"#),
        ("addOsc", "add · osc", .combine, #"add(osc(slider("{density}", 20, 1, 120), slider("{speed}", 0.1, -1, 1), slider("{color}", 0.8, 0, 3)), slider("{amount}", 0.5, 0, 1))"#),
        ("multOsc", "mult · osc", .combine, #"mult(osc(slider("{density}", 20, 1, 120), slider("{speed}", 0.1, -1, 1), slider("{color}", 0.8, 0, 3)), slider("{amount}", 1, 0, 1))"#),
        ("diffOsc", "diff · osc", .combine, #"diff(osc(slider("{density}", 20, 1, 120), slider("{speed}", 0.1, -1, 1), slider("{color}", 0.8, 0, 3)))"#),
    ]

    private static let sources: [(id: String, code: String)] = [
        ("stripes", """
        osc(slider("{density}", 20, 2, 120), slider("{speed}", 0.1, 0, 1), slider("{color}", 0.8, 0, 3))
          .rotate(slider("{angle}", 0, 0, 3.14))
          .out()
        """),
        ("rosette", """
        osc(slider("{density}", 12, 2, 60), slider("{speed}", 0.1, 0, 1), slider("{color}", 1.2, 0, 3))
          .kaleid(slider("{sides}", 6, 2, 16))
          .rotate(0, slider("{turn}", 0.1, -1, 1))
          .scale(1, ({ resolution }) => resolution[1] / resolution[0])
          .out()
        """),
        ("rings", """
        osc(slider("{density}", 40, 4, 160), slider("{speed}", 0.1, -1, 1), slider("{color}", 0.6, 0, 3))
          .kaleid(200)
          .scale(1, ({ resolution }) => resolution[1] / resolution[0])
          .out()
        """),
        ("liquid", """
        osc(slider("{density}", 15, 1, 60), 0.1, slider("{color}", 1.3, 0, 3))
          .modulate(noise(slider("{size}", 3, 1, 12), slider("{speed}", 0.2, 0, 1)), slider("{amount}", 0.3, 0, 1))
          .out()
        """),
        ("clouds", """
        noise(slider("{size}", 3, 0.5, 12), slider("{speed}", 0.2, 0, 1))
          .brightness(0.5)
          .contrast(slider("{contrast}", 1, 0.2, 4))
          .mult(solid(0.75, 0.88, 1))
          .add(solid(0.05, 0.12, 0.3))
          .hue(slider("{hue}", 0, 0, 1))
          .out()
        """),
        ("cells", """
        voronoi(slider("{density}", 8, 2, 40), slider("{speed}", 0.3, 0, 2), slider("{softness}", 0.3, 0, 1))
          .mult(osc(6, 0.1, slider("{color}", 1.2, 0, 3)), 0.8)
          .out()
        """),
        ("polygon", """
        // As wide as it is high, whatever the image.
        shape(slider("{sides}", 4, 3, 12), slider("{size}", 0.4, 0.05, 1), slider("{softness}", 0.02, 0.001, 0.6))
          .rotate(0, slider("{turn}", 0.2, -2, 2))
          .scale(1, ({ resolution }) => resolution[1] / resolution[0])
          .mult(gradient(slider("{speed}", 0.3, 0, 2)))
          .out()
        """),
        ("dots", """
        shape(60, slider("{size}", 0.4, 0.05, 1), slider("{softness}", 0.05, 0.001, 0.8))
          .repeat(slider("{count}", 16, 1, 60),
                  ({ resolution }) => slider("{count}", 16, 1, 60) * resolution[1] / resolution[0])
          .modulate(noise(2, slider("{speed}", 0.2, 0, 1)), slider("{amount}", 0.05, 0, 0.5))
          .out()
        """),
        ("checker", """
        osc(slider("{density}", 60, 6, 300), 0).thresh(0.5, 0.02)
          .diff(osc(slider("{density}", 60, 6, 300), 0).thresh(0.5, 0.02).rotate(1.5708))
          .rotate(slider("{angle}", 0, 0, 3.14), slider("{turn}", 0.05, -1, 1))
          .out()
        """),
        ("colorGradient", """
        gradient(slider("{speed}", 0.3, 0, 2))
          .hue(slider("{hue}", 0, 0, 1))
          .saturate(slider("{color}", 1, 0, 3))
          .out()
        """),
        ("tunnel", """
        // Each image is laid on the one before, a little larger.
        src(o0)
          .scale(slider("{zoom}", 1.03, 1, 1.15))
          .rotate(slider("{turn}", 0.02, -0.1, 0.1))
          .layer(osc(8, 0.2, slider("{color}", 1.4, 0, 3)).mask(
            shape(slider("{sides}", 4, 3, 12), 0.25, 0.02).scale(1, ({ resolution }) => resolution[1] / resolution[0])))
          .out()
        """),
        ("flash", """
        // One flash per beat, transparent in between.
        const flash = () => Math.pow(1 - (time * bpm / 60) % 1, slider("{contrast}", 3, 0.5, 12)) * slider("{amount}", 1, 0, 1)
        solid(flash, flash, flash, flash).out()
        """),
    ]

    private static let effects: [(id: String, code: String)] = [
        ("mandala", """
        src(s0)
          .kaleid(slider("{sides}", 6, 2, 16))
          .rotate(slider("{angle}", 0, 0, 6.28), slider("{turn}", 0, -1, 1))
          .out()
        """),
        ("echo", """
        // The image keeps a share of the one before.
        src(s0)
          .blend(src(o0).scale(slider("{zoom}", 1.02, 0.9, 1.1)).rotate(slider("{turn}", 0, -0.1, 0.1)),
                 slider("{amount}", 0.85, 0, 0.98))
          .out()
        """),
        ("ripple", """
        src(s0)
          .modulate(noise(slider("{size}", 3, 1, 12), slider("{speed}", 0.3, 0, 2)), slider("{amount}", 0.1, 0, 0.5))
          .out()
        """),
        ("waves", """
        src(s0)
          .modulate(osc(slider("{density}", 20, 2, 80), slider("{speed}", 0.2, 0, 1)).brightness(-0.5),
                    slider("{amount}", 0.05, 0, 0.3))
          .out()
        """),
        ("shards", """
        src(s0)
          .modulate(voronoi(slider("{density}", 10, 2, 40), slider("{speed}", 0.2, 0, 2), 0), slider("{amount}", 0.08, 0, 0.5))
          .out()
        """),
        ("tiles", """
        src(s0)
          .repeat(slider("{count}", 3, 1, 12), slider("{count}", 3, 1, 12), slider("{offset}", 0, 0, 1))
          .out()
        """),
        ("split", """
        // Red to one side, blue to the other.
        src(s0).color(1, 0, 0).scrollX(slider("{offset}", 0.01, 0, 0.1))
          .add(src(s0).color(0, 1, 0))
          .add(src(s0).color(0, 0, 1).scrollX(() => -slider("{offset}", 0.01, 0, 0.1)))
          .out()
        """),
        ("pulse", """
        // The image jumps at each beat.
        src(s0)
          .scale(() => 1 + slider("{amount}", 0.15, 0, 1) * Math.pow(1 - (time * bpm / 60) % 1, 3))
          .out()
        """),
        ("edges", """
        src(s0)
          .diff(src(s0)
            .scrollX(({ resolution }) => Math.max(slider("{size}", 0.003, 0.001, 0.02), 1.01 / resolution[0]))
            .scrollY(({ resolution }) => Math.max(slider("{size}", 0.003, 0.001, 0.02), 1.01 / resolution[1])))
          .color(slider("{contrast}", 4, 1, 12), slider("{contrast}", 4, 1, 12), slider("{contrast}", 4, 1, 12))
          .out()
        """),
        ("poster", """
        src(s0)
          .posterize(slider("{levels}", 4, 2, 16), slider("{gamma}", 0.6, 0.2, 2))
          .out()
        """),
        ("acid", """
        src(s0)
          .colorama(slider("{amount}", 0.1, 0, 1))
          .out()
        """),
        ("rainbow", """
        src(s0)
          .hue(() => slider("{hue}", 0, 0, 1) + time * slider("{speed}", 0.2, 0, 2))
          .out()
        """),
        ("veil", """
        src(s0)
          .mult(osc(slider("{density}", 4, 1, 30), slider("{speed}", 0.1, 0, 1), slider("{color}", 1, 0, 3)), slider("{amount}", 0.7, 0, 1))
          .out()
        """),
    ]
}

/// The user's models: one JSON file each, in a folder of the preset library — so a test process has a library
/// of its own, as for the plugins' presets (@see PluginPresetLibrary.shared).
nonisolated final class HydraModelStore: @unchecked Sendable {
    static let shared = HydraModelStore(folder: PluginPresetLibrary.shared.root.appendingPathComponent("Hydra", isDirectory: true))

    let folder: URL
    static let fileExtension = "objhydra"

    init(folder: URL) { self.folder = folder }

    private struct File: Codable {
        var format = 1
        var name: String
        var code: String
        var isSource: Bool
        var values: [String: Double]
    }

    private func url(_ name: String) -> URL {
        folder.appendingPathComponent(PluginPresetLibrary.fileStem(name) + "." + Self.fileExtension)
    }

    /// Sorted by name. A file that cannot be read is left alone, and out of the list.
    var models: [HydraModel] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == Self.fileExtension }
            .compactMap { try? JSONDecoder().decode(File.self, from: Data(contentsOf: $0)) }
            .map { HydraModel(id: "mine:" + $0.name, name: $0.name, code: $0.code, isSource: $0.isSource,
                              group: $0.isSource ? .source : .effect, values: $0.values, isMine: true) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The user's and the shipped ones.
    var all: [HydraModel] { models + HydraModel.shipped }

    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url(name).path) }

    /// Writes a model, over the one of that name if there is one.
    func save(_ rawName: String, code: String, isSource: Bool, values: [String: Double]) throws -> HydraModel {
        guard let name = PluginPresetLibrary.normalisedName(rawName) else { throw PluginPresetLibrary.LibraryError.emptyName }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try enc.encode(File(name: name, code: code, isSource: isSource, values: values)).write(to: url(name), options: .atomic)
        } catch { throw PluginPresetLibrary.LibraryError.io(error.localizedDescription) }
        return HydraModel(id: "mine:" + name, name: name, code: code, isSource: isSource,
                          group: isSource ? .source : .effect, values: values, isMine: true)
    }

    func delete(_ name: String) throws {
        guard exists(name) else { throw PluginPresetLibrary.LibraryError.notFound(name) }
        do { try FileManager.default.removeItem(at: url(name)) }
        catch { throw PluginPresetLibrary.LibraryError.io(error.localizedDescription) }
    }
}
