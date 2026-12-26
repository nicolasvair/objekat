// The file names of a REGIONS export — the arithmetic, asserted with no screen.
//
// `RegionExportNaming` depends on nothing (no view-model, no localisation: the fallback name is
// handed in as a closure), which is why it is a unit of its own. What is pinned down below is what
// a file system and a batch rely on: a name is always usable as a file name, two regions giving one
// name are both flagged (case and Unicode form included — APFS ignores both), and the same regions
// always give the same files.
//
//     swiftc -parse-as-library \
//         ../objekat/Export/RegionExportNaming.swift ../objekat/Export/ExportNameTemplate.swift \
//         test_region_export_naming.swift \
//         -o /tmp/regionnaming && /tmp/regionnaming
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

func fallback(_ n: Int) -> String { "Region \(n)" }

func bases(_ names: [String]) -> [String] {
    RegionExportNaming.assign(names: names, numbers: (0..<names.count).map { $0 + 1 },
                              fallback: fallback).map(\.base)
}

@main
struct TestRegionExportNaming {
  static func main() {
    // ── Sanitising ───────────────────────────────────────────────────────────────────────────────
    check("a plain name is itself", RegionExportNaming.sanitise("Verse 1") == "Verse 1")
    check("slash, colon and backslash are stripped",
          RegionExportNaming.sanitise("a/b:c\\d") == "abcd", RegionExportNaming.sanitise("a/b:c\\d"))
    check("control characters are stripped",
          RegionExportNaming.sanitise("a\u{0}b\u{7}c\nd\te") == "abcde",
          RegionExportNaming.sanitise("a\u{0}b\u{7}c\nd\te"))
    check("surrounding space is trimmed", RegionExportNaming.sanitise("  Chorus \n") == "Chorus")
    check("a leading dot would hide the file", RegionExportNaming.sanitise("..hidden") == "hidden")
    check("only dots is nothing", RegionExportNaming.sanitise("...") == "")
    check("only forbidden characters is nothing", RegionExportNaming.sanitise(" / : \\ ") == "")
    check("an empty name is empty", RegionExportNaming.sanitise("") == "")
    check("accents and symbols survive", RegionExportNaming.sanitise("Été – 2ᵉ couplet") == "Été – 2ᵉ couplet")
    check("an inner dot survives", RegionExportNaming.sanitise("take 1.5") == "take 1.5")

    // The ONLY bound is 200 bytes: no cut by a number of characters.
    let mid = String(repeating: "a", count: 150)
    check("a region of 150 ASCII characters stays whole (no cut at 100)",
          RegionExportNaming.sanitise(mid) == mid, "\(RegionExportNaming.sanitise(mid).count)")
    let long = String(repeating: "a", count: 250)
    check("a name of 250 ASCII characters is cut at 200 bytes",
          RegionExportNaming.sanitise(long).count == 200 && RegionExportNaming.sanitise(long).utf8.count == 200,
          "\(RegionExportNaming.sanitise(long).count)")
    let wide = String(repeating: "é", count: 150)   // 2 bytes each: 300 bytes, 100 characters make 200
    check("the byte limit holds", RegionExportNaming.sanitise(wide).utf8.count <= RegionExportNaming.maxBytes)
    let emoji = String(repeating: "🎵", count: 100) // 4 bytes each
    let cutEmoji = RegionExportNaming.sanitise(emoji)
    check("the byte limit holds for 4-byte characters",
          cutEmoji.utf8.count <= RegionExportNaming.maxBytes && cutEmoji.count == 50,
          "\(cutEmoji.count) chars / \(cutEmoji.utf8.count) bytes")

    // ── Assigning ────────────────────────────────────────────────────────────────────────────────
    check("distinct names are left alone",
          bases(["Intro", "Verse", "Chorus"]) == ["Intro", "Verse", "Chorus"])
    func flags(_ names: [String]) -> [Bool] {
        RegionExportNaming.assign(names: names, numbers: names.indices.map { $0 + 1 }, fallback: fallback).map(\.collides)
    }
    check("duplicates keep their name and are all flagged",
          bases(["Verse", "Intro", "Verse"]) == ["Verse", "Intro", "Verse"]
          && flags(["Verse", "Intro", "Verse"]) == [true, false, true])
    check("case makes no difference to a collision", flags(["Verse", "verse"]) == [true, true])
    // "é" as one scalar and as e + combining acute are the same name to the file system.
    let composed = "caf\u{E9}", decomposed = "cafe\u{301}"
    let nfc = RegionExportNaming.assign(names: [composed, decomposed], numbers: [1, 2], fallback: fallback)
    check("Unicode forms make no difference to a collision",
          nfc[1].collides && nfc[0].collides)
    check("sanitising happens BEFORE the collision test", flags(["a/b", "ab"]) == [true, true])

    // ── Fallback ─────────────────────────────────────────────────────────────────────────────────
    let fb = RegionExportNaming.assign(names: ["", "  ", "/:"], numbers: [4, 7, 9], fallback: fallback)
    check("an empty name takes the fallback, with ITS number",
          fb.map(\.base) == ["Region 4", "Region 7", "Region 9"], fb.map(\.base).joined(separator: "|"))
    check("the fallback is flagged", fb.allSatisfy { $0.usedFallback })
    check("a real name is not flagged as a fallback",
          RegionExportNaming.assign(names: ["Verse"], numbers: [1], fallback: fallback)[0].usedFallback == false)
    let clash = RegionExportNaming.assign(names: ["Region 2", ""], numbers: [1, 2], fallback: fallback)
    check("a fallback can collide with a typed name",
          clash.map(\.base) == ["Region 2", "Region 2"] && clash.allSatisfy(\.collides))
    check("a fallback closure that returns nothing still gives a name",
          RegionExportNaming.assign(names: [""], numbers: [3], fallback: { _ in "" })[0].base == "Region 3")

    // ── Reproducibility and uniqueness, over a sweep ─────────────────────────────────────────────
    let pool = ["", "A", "a", "A (2)", "B/C", "BC", "  ", "Z", "z (2)", "Z"]
    var flaggedRight = true
    var stable = true
    for n in 0...pool.count {
        let names = Array(pool.prefix(n))
        let nums = Array(0..<n).map { $0 + 1 }
        let assigned = RegionExportNaming.assign(names: names, numbers: nums, fallback: fallback)
        let first = assigned.map(\.base)
        let second = RegionExportNaming.assign(names: names, numbers: nums, fallback: fallback).map(\.base)
        if first != second { stable = false }
        let keys = first.map(RegionExportNaming.collisionKey)
        for (i, a) in assigned.enumerated() where a.collides != (keys.filter { $0 == keys[i] }.count > 1) { flaggedRight = false }
    }
    check("the same input gives the same files", stable)
    check("flagged = shared by another, whatever the input", flaggedRight)
    check("nothing in, nothing out", RegionExportNaming.assign(names: [], numbers: [], fallback: fallback).isEmpty)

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
