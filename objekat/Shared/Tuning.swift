import Foundation

// MARK: - The true heights of the twelve degrees, brought by an extension (spec M-CTL-18, I-MID-31 to 33)
//
// A piano divides the octave in twelve equal steps. Two notes sound still together when their frequencies are in a simple
// ratio (3/2, 5/4…), which falls a few cents beside those steps. A tuning says the ratio of each degree to a reference
// note; the piano roll draws where that is. Nothing here changes a sound: the hand does, by bending a note (MPE).
//
// The contract of the file is in `tools/scripts/just-intervals/README.md`. Pure: `tools/test_tuning.swift`.

nonisolated struct Tuning: Equatable, Sendable {
    struct Degree: Equatable, Sendable {
        /// "5/4".
        var ratio: String
        /// Semitones from the equal degree: -0.137 for 5/4.
        var deviation: Double
    }

    /// One string, or one per language.
    struct Name: Decodable, Equatable, Sendable {
        let texts: [String: String]

        init(from d: Decoder) throws {
            let c = try d.singleValueContainer()
            if let one = try? c.decode(String.self) { texts = ["en": one] } else { texts = try c.decode([String: String].self) }
        }

        func shown(in language: String) -> String { texts[language] ?? texts["en"] ?? texts.values.sorted().first ?? "" }
    }

    enum Failure: Error, Equatable { case unreadable(String) }

    var id: String
    var name: Name
    /// Twelve, from the reference note up.
    var degrees: [Degree]

    /// "3/2" -> 1.5; nil = not a ratio.
    fileprivate static func value(_ ratio: String) -> Double? {
        let parts = ratio.split(separator: "/", omittingEmptySubsequences: false).compactMap { Double($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0, parts.allSatisfy(\.isFinite) else { return nil }
        return parts[0] / parts[1]
    }

    static func read(_ data: Data) throws -> [Tuning] {
        struct File: Decodable {
            struct One: Decodable { var id: String; var name: Name; var ratios: [String] }
            var tunings: [One]
        }
        let file: File
        do { file = try JSONDecoder().decode(File.self, from: data) } catch { throw Failure.unreadable(error.localizedDescription) }
        guard !file.tunings.isEmpty, Set(file.tunings.map(\.id)).count == file.tunings.count else { throw Failure.unreadable("tunings: ids") }
        return try file.tunings.map { t in
            guard t.ratios.count == 12 else { throw Failure.unreadable("\(t.id): 12 ratios") }
            return Tuning(id: t.id, name: t.name, degrees: try t.ratios.enumerated().map { i, text in
                guard let value = value(text) else { throw Failure.unreadable("\(t.id): \(text)") }
                let away = 12 * log2(value) - Double(i)
                // Past half a step it would be its neighbour's.
                guard abs(away) <= 0.5, i > 0 || abs(away) < 1e-9 else { throw Failure.unreadable("\(t.id): \(text)") }
                return Degree(ratio: text, deviation: away)
            })
        }
    }
}

/// A true interval an extension brings, drawn round one note, above and below (I-MID-38). Known by its ratio.
nonisolated struct JustInterval: Equatable, Sendable {
    /// "3/2".
    var ratio: String
    var name: Tuning.Name
    var semitones: Double

    /// In the order of the file, which is the selector's.
    static func read(_ data: Data) throws -> [JustInterval] {
        struct File: Decodable {
            struct One: Decodable { var name: Tuning.Name; var ratio: String }
            var intervals: [One]
        }
        let file: File
        do { file = try JSONDecoder().decode(File.self, from: data) } catch { throw Tuning.Failure.unreadable(error.localizedDescription) }
        guard !file.intervals.isEmpty, Set(file.intervals.map(\.ratio)).count == file.intervals.count else { throw Tuning.Failure.unreadable("intervals: ratios") }
        return try file.intervals.map { one in
            guard let value = Tuning.value(one.ratio), value > 1 else { throw Tuning.Failure.unreadable(one.ratio) }
            return JustInterval(ratio: one.ratio, name: one.name, semitones: 12 * log2(value))
        }
    }
}

/// What the rows of an MPE clip's piano roll are read against, and what the hand holds to (I-MID-36, 37).
nonisolated enum PitchGridMode: String, CaseIterable, Sendable {
    case semitones, intervals
    /// The chords of the project's reference, along time (I-MID-40).
    case reference
    /// The rows and the notes say their frequency; the hand holds to the semitones.
    case frequencies

    /// Equal temperament, A4 (69) at 440 Hz.
    static func hertz(pitch: Int, bend: Double = 0) -> Double { 440 * pow(2, (Double(pitch) + bend - 69) / 12) }
}

/// The project's choice, in its file: nothing written while it is the default. A mode of a later build is read as none.
nonisolated struct PitchGridSettings: Codable, Equatable, Sendable {
    /// nil = never chosen: the intervals when the project has a tuning, else the semitones.
    var mode: String? = nil
    /// Absent = on.
    var snap: Bool? = nil
    /// The ratio of the `JustInterval` drawn round the note selected. Absent = none; one no extension brings is kept, and not drawn.
    var just: String? = nil
}

/// A tuning laid on a reference note (0 = C … 11 = B).
nonisolated struct TuningGrid: Equatable, Sendable {
    var tuning: Tuning
    var root: Int

    func degree(ofPitch p: Int) -> Tuning.Degree { tuning.degrees[((p - root) % 12 + 12) % 12] }

    /// The bend that brings a note of `pitch` to the true height nearest to where `bend` has it.
    func nearest(pitch: Int, bend: Double) -> Double {
        let k = Int(bend.rounded())
        let heights: [Double] = [k - 1, k, k + 1].map { step in Double(step) + degree(ofPitch: pitch + step).deviation }
        return heights.min { abs($0 - bend) < abs($1 - bend) } ?? bend
    }
}
