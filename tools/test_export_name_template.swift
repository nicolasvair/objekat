// The NAME TEMPLATE of an export — the arithmetic, asserted with no screen.
//
// `ExportNameTemplate` depends on nothing but `RegionExportNaming.sanitise` (no view-model, no
// localisation: the labels the UI shows for the keys live elsewhere), which is why it is a unit of
// its own. What is pinned down below: the keys and their values, the aliases one may type and their
// rewriting into canonical keys, what a stray or unknown brace does, the cleaning of the separators
// an empty key leaves behind, and that a template of `{region}` alone is exactly the old naming.
//
//     swiftc -parse-as-library \
//         ../objekat/Export/RegionExportNaming.swift ../objekat/Export/ExportNameTemplate.swift \
//         test_export_name_template.swift -o /tmp/exportnametemplate && /tmp/exportnametemplate
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails: [String] = []
var total = 0

func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if ok { print("ok    " + label) }
    else { fails.append(label); print("FAIL  \(label)  \(detail)") }
}

func eq(_ label: String, _ got: String, _ expected: String) {
    check(label, got == expected, "got «\(got)», expected «\(expected)»")
}

typealias T = ExportNameTemplate

let paris = TimeZone(identifier: "Europe/Paris")!
let utc = TimeZone(identifier: "UTC")!
/// 2026-12-01 14:05:09 UTC.
let noon = Date(timeIntervalSince1970: 1_796_133_909)

func ctx(project: String = "proj", region: String? = nil, number: Int? = nil,
         format: String = "WAV", rate: Double = 44100, bits: Int? = 24,
         date: Date = noon, tz: TimeZone = utc) -> T.Context {
    T.Context(project: project, region: region, number: number, date: date, timeZone: tz,
              format: format, sampleRate: rate, bitDepth: bits)
}

func res(_ template: String, _ c: T.Context = ctx()) -> String { T.resolve(template, context: c) }

@main
struct TestExportNameTemplate {
  static func main() {
    // ── Each key ────────────────────────────────────────────────────────────────────────────────
    eq("{project}", res("{project}"), "proj")
    eq("{region} in a regions export", res("{region}", ctx(region: "Verse", number: 3)), "Verse")
    eq("{region} outside regions is empty", res("{region}"), "")
    eq("{n:02} 3 is 03", res("{n:02}", ctx(number: 3)), "03")
    eq("{n:02} 12 is 12", res("{n:02}", ctx(number: 12)), "12")
    eq("{n:02} 105 stays 105", res("{n:02}", ctx(number: 105)), "105")
    eq("{n:02} outside regions is empty", res("{n:02}"), "")
    eq("{date} is yyyy-MM-dd", res("{date}"), "2026-12-01")
    eq("{time} is HH-mm", res("{time}"), "14-05")
    eq("{format} WAV", res("{format}", ctx(format: "WAV")), "WAV")
    eq("{format} MP3", res("{format}", ctx(format: "MP3")), "MP3")
    eq("{format} FLAC", res("{format}", ctx(format: "flac")), "FLAC")
    eq("{rate} 44.1k", res("{rate}", ctx(rate: 44100)), "44.1k")
    eq("{rate} 48k", res("{rate}", ctx(rate: 48000)), "48k")
    eq("{rate} 88.2k", res("{rate}", ctx(rate: 88200)), "88.2k")
    eq("{rate} 96k", res("{rate}", ctx(rate: 96000)), "96k")
    eq("{bits} 16", res("{bits}", ctx(bits: 16)), "16")
    eq("{bits} 24", res("{bits}", ctx(bits: 24)), "24")
    eq("{bits} is empty in MP3 even if a depth is passed",
       res("{bits}", ctx(format: "MP3", bits: 24)), "")

    // ── Date and time: injected, in the zone given ──────────────────────────────────────────────
    let late = Date(timeIntervalSince1970: 1_796_167_800)   // 2026-12-01 23:30:00 UTC
    eq("a date in UTC", res("{date} {time}", ctx(date: late, tz: utc)), "2026-12-01 23-30")
    eq("the same instant in Paris is the next day",
       res("{date} {time}", ctx(date: late, tz: paris)), "2026-12-02 00-30")

    // ── Aliases, case, accents, spaces ──────────────────────────────────────────────────────────
    let aliasPairs: [(String, String)] = [
        ("{projet}", "{project}"), ("{proyecto}", "{project}"),
        ("{région}", "{region}"), ("{región}", "{region}"),
        ("{n:02}", "{n:02}"),
        ("{fecha}", "{date}"), ("{heure}", "{time}"), ("{hora}", "{time}"),
        ("{formato}", "{format}"),
        ("{fréq}", "{rate}"), ("{freq}", "{rate}"), ("{frec}", "{rate}"),
        ("{bits}", "{bits}"),
    ]
    for (typed, canonical) in aliasPairs {
        eq("alias \(typed) -> \(canonical)", T.canonicalized(typed), canonical)
    }
    eq("case is ignored", T.canonicalized("{PROJET}-{Région}"), "{project}-{region}")
    eq("accents are ignored", T.canonicalized("{región}{FRÉQ}"), "{region}{rate}")
    eq("spaces inside the braces are tolerated", T.canonicalized("{ projet }"), "{project}")
    eq("... and inside the key", T.canonicalized("{ n : 02 }"), "{n:02}")
    check("a spaced alias resolves", res("{ projet }") == "proj")
    let mixed = "{ Projet } - {RÉGION} - {n:02} ({fecha}) {foo} {"
    let once = T.canonicalized(mixed)
    check("canonicalising is idempotent", T.canonicalized(once) == once, once)
    eq("... and keeps what it does not know", once, "{project} - {region} - {n:02} ({date}) {foo} {")

    // ── What is not a key ───────────────────────────────────────────────────────────────────────
    for unknown in ["n", "ligne", "line", "bpm", "version"] {
        check("{\(unknown)} is unknown",
              T.unknownKeys("a {\(unknown)} b") == [unknown], "\(T.unknownKeys("a {\(unknown)} b"))")
        eq("{\(unknown)} is kept as typed", res("a {\(unknown)} b"), "a {\(unknown)} b")
    }
    check("unknown keys are listed once each, in order",
          T.unknownKeys("{b}{a}{b}{project}") == ["b", "a"], "\(T.unknownKeys("{b}{a}{b}{project}"))")
    check("an unknown key does not count as empty",
          res("{project} - {foo}") == "proj - {foo}", res("{project} - {foo}"))
    check("a known key lists nothing", T.unknownKeys("{project}{région}").isEmpty)
    check("a stray opening brace is text", T.parse("a { b") == [.literal("a { b")])
    check("a stray closing brace is text", T.parse("a } b") == [.literal("a } b")])
    check("{} is text", T.parse("a{}b") == [.literal("a{}b")])
    check("nested braces: the first is the stray one",
          T.parse("{{project}}") == [.literal("{"), .key(.project), .literal("}")],
          "\(T.parse("{{project}}"))")
    eq("... and it survives resolving", res("{{project}}"), "{proj}")
    check("a lone brace does not break the keys after it",
          T.parse("{ {region}") == [.literal("{ "), .key(.region)])
    check("nothing but text is one literal", T.parse("plain") == [.literal("plain")])
    check("an empty template has no token", T.parse("").isEmpty)

    // ── Separators ──────────────────────────────────────────────────────────────────────────────
    eq("{project} - {region} outside regions", res("{project} - {region}"), "proj")
    eq("{project} - {region} in regions",
       res("{project} - {region}", ctx(region: "Verse", number: 1)), "proj - Verse")
    eq("an empty key in the middle merges the separators, the left one wins",
       res("{project} - {region} - {date}"), "proj - 2026-12-01")
    eq("MP3: {project}_{bits}_{rate}", res("{project}_{bits}_{rate}", ctx(format: "MP3")), "proj_44.1k")
    eq("WAV: {project}_{bits}_{rate}", res("{project}_{bits}_{rate}"), "proj_24_44.1k")
    eq("a leading separator goes", res("{region} - {project}"), "proj")
    eq("two different separators: the left one is kept",
       res("{project} _ {region} - {date}"), "proj _ 2026-12-01")
    eq("the characters of the set are stripped at both ends", res("--{project}__"), "proj")
    eq("a literal holding anything else is never touched", res("({region})"), "()")
    eq("... the same around a present key",
       res("({region})", ctx(region: "Verse", number: 1)), "(Verse)")
    eq("a mixed literal next to an empty key stays",
       res("{project} [{region}]"), "proj []")
    eq("only empty keys leave an empty name", res("{region}"), "")
    eq("a template that is only separators is empty", res(" - "), "")
    check("an unknown key survives between separators",
          res("{region} - {foo}") == "{foo}", res("{region} - {foo}"))

    // ── What goes into a name is made safe ──────────────────────────────────────────────────────
    eq("/ and : of the project's name are sanitised", res("{project}", ctx(project: "a/b:c")), "abc")
    eq("... and of a region's", res("{region}", ctx(region: "x/y:z", number: 1)), "xyz")
    eq("a project name of only forbidden characters is empty",
       res("{project}", ctx(project: " / : ")), "")
    // The only bound on a name is 200 BYTES — no cut by a number of characters (not 50 for the project,
    // not 100 for a region or for the whole name).
    let longProject = String(repeating: "p", count: 120)
    eq("a long project name is written whole (no cut at 50)",
       res("{project}", ctx(project: longProject)), longProject)
    let longRegion = String(repeating: "r", count: 150)
    check("a region of 150 ASCII characters stays whole (no cut at 100)",
          res("{region}", ctx(region: longRegion, number: 1)) == longRegion)
    let p90 = String(repeating: "p", count: 90), r90 = String(repeating: "r", count: 90)
    eq("90 + 90 characters with a separator (183) stay whole",
       res("{project} - {region}", ctx(project: p90, region: r90, number: 1)), p90 + " - " + r90)
    check("a region of 250 ASCII characters is cut at 200 bytes",
          res("{region}", ctx(region: String(repeating: "r", count: 250), number: 1)).utf8.count == 200)
    let wideProject = res("{project}", ctx(project: String(repeating: "é", count: 150)))   // 300 bytes
    check("150 é (300 bytes) give at most 200 bytes, no character cut in two, not empty",
          wideProject.utf8.count <= 200 && !wideProject.isEmpty
            && wideProject.allSatisfy { $0 == "é" } && wideProject.utf8.count == 200,
          "\(wideProject.count) chars / \(wideProject.utf8.count) bytes")
    check("the whole name is cut to 200 bytes",
          res("{region}{region}", ctx(region: String(repeating: "é", count: 100), number: 1))
            .utf8.count <= 200)

    // ── Together with the batch naming ──────────────────────────────────────────────────────────
    // The assign() overload is wired in the next commit; this is the template alone, per region.
    let c1 = ctx(region: "Verse", number: 1), c2 = ctx(region: "Verse", number: 2)
    eq("two regions of one name resolve alike (the dedup is the batch's)",
       res("{project} - {region}", c1), res("{project} - {region}", c2))
    eq("{n:02} tells them apart", res("{project} - {n:02} {region}", c2), "proj - 02 Verse")

    // ── Equivalence with the old naming: a "{region}" template IS sanitise(name) ───────────────
    let oldEntries = ["Verse 1", "a/b:c\\d", "a\u{0}b\u{7}c\nd\te", "  Chorus \n", "..hidden",
                      "...", " / : \\ ", "", "Été – 2ᵉ couplet", "take 1.5",
                      String(repeating: "a", count: 300), String(repeating: "é", count: 150),
                      String(repeating: "🎵", count: 100), "Intro", "Verse", "verse", "A (2)", "B/C", "BC"]
    var same = true
    var firstDiff = ""
    for e in oldEntries {
        let old = RegionExportNaming.sanitise(e)
        let new = res("{region}", ctx(region: e, number: 1))
        if old != new { same = false; firstDiff = "«\(e.prefix(20))» old «\(old.prefix(20))» new «\(new.prefix(20))»" }
    }
    check("a {region} template gives the old sanitised name on every entry of the naming test",
          same, firstDiff)

    // ── Rate labels, directly ───────────────────────────────────────────────────────────────────
    eq("rateLabel 22.05k", T.rateLabel(22050), "22.1k")
    eq("rateLabel 192k", T.rateLabel(192000), "192k")

    // ── The defaults ────────────────────────────────────────────────────────────────────────────
    eq("the project default", T.defaultProject, "{project}")
    eq("the regions default", T.defaultRegions, "{project} - {region}")
    check("the defaults are canonical",
          T.canonicalized(T.defaultProject) == T.defaultProject
          && T.canonicalized(T.defaultRegions) == T.defaultRegions)
    check("the defaults name no unknown key",
          T.unknownKeys(T.defaultProject).isEmpty && T.unknownKeys(T.defaultRegions).isEmpty)

    // ── The labels the interface offers, read from the catalogue ───────────────────────────────
    // `ExportNameTemplate+Labels` shows these in the three languages; each must be an alias the
    // parser takes back for the SAME key, or what a click lays down would not mean what it says.
    let catalogue = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("objekat/Resources/Localizable.xcstrings")
    let strings = (try? Data(contentsOf: catalogue))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        .flatMap { $0["strings"] as? [String: Any] }
    check("the catalogue is readable", strings != nil, catalogue.path)
    let catalogueNames: [(T.Key, String)] = [
        (.project, "project"), (.region, "region"), (.n02, "n02"), (.date, "date"),
        (.time, "time"), (.format, "format"), (.rate, "rate"), (.bits, "bits")]
    check("every key has a label name here", Set(catalogueNames.map(\.0)) == Set(T.Key.allCases))
    for (key, name) in catalogueNames {
        let entry = strings?["export.nameKey." + name] as? [String: Any]
        let localizations = entry?["localizations"] as? [String: Any]
        for lang in ["fr", "en", "es"] {
            let value = ((localizations?[lang] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
            check("export.nameKey.\(name) in \(lang) is a label of {\(key.rawValue)}",
                  value != nil && T.canonicalized(value ?? "") == "{\(key.rawValue)}"
                  && T.unknownKeys(value ?? "").isEmpty,
                  "«\(value ?? "nil")»")
        }
    }

    print("")
    if fails.isEmpty {
        print("\(total) assertions, all pass")
        exit(0)
    } else {
        print("\(fails.count) FAILURE(S) out of \(total):")
        fails.forEach { print("  - " + $0) }
        exit(1)
    }
  }
}
