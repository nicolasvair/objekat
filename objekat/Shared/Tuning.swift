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
                let parts = text.split(separator: "/", omittingEmptySubsequences: false).compactMap { Double($0) }
                guard parts.count == 2, parts[0] > 0, parts[1] > 0, parts.allSatisfy(\.isFinite) else { throw Failure.unreadable("\(t.id): \(text)") }
                let away = 12 * log2(parts[0] / parts[1]) - Double(i)
                // Past half a step it would be its neighbour's.
                guard abs(away) <= 0.5, i > 0 || abs(away) < 1e-9 else { throw Failure.unreadable("\(t.id): \(text)") }
                return Degree(ratio: text, deviation: away)
            })
        }
    }
}

/// The true intervals round one note (I-MID-38): above, below, and at every octave of each.
nonisolated enum JustIntervals {
    static let all: [(ratio: String, semitones: Double)] = [(6, 5), (5, 4), (4, 3), (3, 2), (8, 5), (5, 3), (7, 4), (2, 1)].map {
        ("\($0.0)/\($0.1)", 12 * log2(Double($0.0) / Double($0.1)))
    }

    /// The interval height nearest to `height`, both in semitones, counted from a note at `root`.
    static func nearest(to height: Double, from root: Double) -> Double {
        let away = abs(height - root), side: Double = height < root ? -1 : 1, octave = max(0, (away / 12).rounded(.down) * 12)
        let steps = all.flatMap { [octave + $0.semitones, octave + $0.semitones - 12] }.filter { $0 > 1e-9 }
        return root + side * (steps.min { abs($0 - away) < abs($1 - away) } ?? 12)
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
