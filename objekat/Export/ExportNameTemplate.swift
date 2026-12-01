import Foundation

// The NAME TEMPLATE of an export — the arithmetic, with no model behind it.
//
// A template is a string with `{keys}` in it: "{project} - {region}", "{project}_{format}_{date}".
// Same reason as `RegionExportNaming` / `ComposedName`: it is the half of the feature that depends
// on nothing (no view, no view-model, no localisation — `L()` is never called here, the labels the
// UI shows for the keys live in `ExportNameTemplate+Labels`), so it can be compiled alone and
// asserted with no screen. @see tools/test_export_name_template.swift
//
// CANONICAL KEYS are English and are what is STORED (the project file, the API): `{project}`
// `{region}` `{n:02}` `{date}` `{time}` `{format}` `{rate}` `{bits}`. What one TYPES may use the
// aliases of the three interface languages (`{projet}`, `{région}`, `{fréq}`…), case and accents
// ignored, spaces inside the braces tolerated; `canonicalized` rewrites them, so a template is
// always saved in one language and read back identically whichever language the app runs in.
// A key that is not known is NOT an error: it is kept as typed (`{foo}`), listed by `unknownKeys`
// so the UI can say so, and a stray brace is plain text.
//
// RESOLVING happens in two steps, and the order is part of the contract:
//   1. every key becomes its value — cut to a sane length each, sanitised for the file system;
//      a key with nothing to say (no region outside a regions export, no bit depth in MP3)
//      becomes empty;
//   2. the SEPARATORS the empty keys leave behind are cleaned up, so that "{project} - {region}"
//      outside a regions export gives "proj" and not "proj - ".
//      A SEPARATOR is a literal made ONLY of the characters of `separatorCharacters`; a literal
//      holding anything else — "({region})" — is never touched. Two neighbouring separators merge
//      (the LEFT one is kept), one at either end of the name goes, and the characters of that set
//      are stripped from both ends of what is left.
// The result goes through `RegionExportNaming.sanitise` last, and may be empty: the caller then
// falls back (a "Region n" for a region, the default name for a project).

enum ExportNameTemplate {

    // MARK: - The keys

    enum Key: String, CaseIterable {
        case project, region
        case n02 = "n:02"
        case date, time, format, rate, bits

        /// What may be typed between the braces, once case, accents and spaces are folded away.
        /// The canonical English name is always among them.
        fileprivate var aliases: [String] {
            switch self {
            case .project: return ["project", "projet", "proyecto"]
            case .region:  return ["region"]                // région / región fold onto it
            case .n02:     return ["n:02"]
            case .date:    return ["date", "fecha"]
            case .time:    return ["time", "heure", "hora"]
            case .format:  return ["format", "formato"]
            case .rate:    return ["rate", "freq", "frec"]
            case .bits:    return ["bits"]
            }
        }
    }

    enum Token: Equatable {
        case literal(String)
        case key(Key)
        /// A `{…}` that names nothing known. Holds what was between the braces, as typed.
        case unknown(String)
    }

    /// The template the PROJECT scope starts from (a single file, named after the project).
    static let defaultProject = "{project}"
    /// The template the PANEL's regions scope starts from. (The API's default is `{region}` alone,
    /// which is what it always wrote.)
    static let defaultRegions = "{project} - {region}"

    /// Characters kept of the project's name when it is inserted — it comes on top of the other
    /// values and of a region's own name, so it gets the smaller share.
    static let maxProjectCharacters = 50

    /// What counts as a separator between two pieces of a name (@see the head of the file).
    static let separatorCharacters: Set<Character> = [" ", "-", "_", "–", "—", ".", ",", "·"]

    // MARK: - Parsing

    /// Splits a template into literals, known keys and unknown keys. Never fails: a brace with no
    /// partner is text, and so is `{}`. Of two opening braces before a closing one, the FIRST is
    /// the stray one.
    static func parse(_ template: String) -> [Token] {
        let s = Array(template.unicodeScalars)
        var tokens: [Token] = []
        var literal = String.UnicodeScalarView()

        func flush() {
            if !literal.isEmpty { tokens.append(.literal(String(literal))); literal = .init() }
        }

        var i = 0
        while i < s.count {
            guard s[i] == "{" else { literal.append(s[i]); i += 1; continue }
            var j = i + 1
            var closed = false
            while j < s.count {
                if s[j] == "}" { closed = true; break }
                if s[j] == "{" { break }
                j += 1
            }
            guard closed else { literal.append(s[i]); i += 1; continue }
            var innerView = String.UnicodeScalarView()
            innerView.append(contentsOf: s[(i + 1)..<j])
            let inner = String(innerView)
            if let key = key(forTyped: inner) {
                flush(); tokens.append(.key(key))
            } else if inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                literal.append(contentsOf: "{\(inner)}".unicodeScalars)
            } else {
                flush(); tokens.append(.unknown(inner))
            }
            i = j + 1
        }
        flush()
        return tokens
    }

    /// The key a typed name stands for, or nil. Case, accents and every space are ignored.
    private static func key(forTyped typed: String) -> Key? {
        let folded = typed
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { !$0.isWhitespace }
        guard !folded.isEmpty else { return nil }
        return Key.allCases.first { $0.aliases.contains(folded) }
    }

    /// The same template with every alias written as its canonical key. Idempotent.
    static func canonicalized(_ template: String) -> String {
        parse(template).map { token -> String in
            switch token {
            case .literal(let s): return s
            case .key(let k):     return "{\(k.rawValue)}"
            case .unknown(let s): return "{\(s)}"
            }
        }.joined()
    }

    /// The `{…}` of the template that name nothing known, in order of appearance, each once, as
    /// typed (trimmed) and without the braces. For the UI to flag them.
    static func unknownKeys(_ template: String) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for case .unknown(let raw) in parse(template) {
            let k = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if seen.insert(k).inserted { out.append(k) }
        }
        return out
    }

    // MARK: - Resolving

    /// What the keys are worth for one file. The date is INJECTED (with its time zone), never read
    /// here: a batch resolves every file against the SAME instant, and a test is deterministic.
    struct Context {
        /// The project's name, as it is (cut and sanitised on insertion).
        var project: String
        /// The region's name — nil outside a regions export (the key is then empty).
        var region: String? = nil
        /// The region's number — nil outside a regions export.
        var number: Int? = nil
        var date: Date
        var timeZone: TimeZone = .current
        /// The format's label: "WAV", "MP3", "FLAC" (upper-cased here anyway).
        var format: String
        var sampleRate: Double
        /// nil where there is none to speak of. MP3 has none whatever is passed.
        var bitDepth: Int? = nil
    }

    /// The name, extension excluded: the template resolved, cleaned and sanitised. MAY BE EMPTY.
    static func resolve(_ template: String, context: Context) -> String {
        enum Piece { case text(String), separator(String) }
        var pieces: [Piece] = []

        for token in parse(template) {
            switch token {
            case .literal(let s):
                pieces.append(!s.isEmpty && s.allSatisfy(separatorCharacters.contains)
                              ? .separator(s) : .text(s))
            case .unknown(let raw):
                pieces.append(.text("{\(raw)}"))
            case .key(let k):
                let v = value(of: k, context)
                if !v.isEmpty { pieces.append(.text(v)) }      // an empty key just disappears
            }
        }

        // Two neighbouring separators become one — the left one — and none stays at either end.
        var joined = ""
        var previousWasSeparator = true     // true at the start: a leading separator is dropped
        var pendingSeparator: String? = nil
        for piece in pieces {
            switch piece {
            case .separator(let s):
                if !previousWasSeparator { pendingSeparator = s; previousWasSeparator = true }
            case .text(let t):
                if let sep = pendingSeparator { joined += sep; pendingSeparator = nil }
                joined += t
                previousWasSeparator = false
            }
        }
        // (a separator still pending here is the trailing one: dropped)

        let trimmed = trimSeparators(joined)
        let clean = trimSeparators(RegionExportNaming.sanitise(trimmed))
        return clean
    }

    private static func trimSeparators(_ s: String) -> String {
        var chars = Substring(s)
        while let f = chars.first, separatorCharacters.contains(f) { chars = chars.dropFirst() }
        while let l = chars.last, separatorCharacters.contains(l) { chars = chars.dropLast() }
        return String(chars)
    }

    /// One key's value, cut to size and safe to sit in a file name. "" = nothing to say.
    private static func value(of key: Key, _ c: Context) -> String {
        switch key {
        case .project:
            return String(RegionExportNaming.sanitise(c.project).prefix(maxProjectCharacters))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        case .region:
            guard let r = c.region else { return "" }
            return RegionExportNaming.sanitise(r)
        case .n02:
            return c.number.map { String(format: "%02d", $0) } ?? ""
        case .date:
            return formatted(c, "yyyy-MM-dd")
        case .time:
            return formatted(c, "HH-mm")
        case .format:
            return c.format.uppercased()
        case .rate:
            return rateLabel(c.sampleRate)
        case .bits:
            guard c.format.uppercased() != "MP3", let b = c.bitDepth else { return "" }
            return String(b)
        }
    }

    /// "44.1k", "48k", "88.2k", "96k". No locale: a file name does not change with the system's.
    static func rateLabel(_ hz: Double) -> String {
        let k = (hz / 100).rounded() / 10
        return k == k.rounded() ? "\(Int(k))k" : "\(k)k"
    }

    private static func formatted(_ c: Context, _ pattern: String) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = c.timeZone
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = c.timeZone
        f.dateFormat = pattern
        return f.string(from: c.date)
    }
}
