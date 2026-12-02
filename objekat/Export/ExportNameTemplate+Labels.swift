import Foundation

// How the INTERFACE writes the keys of a name template — the app-side half of `ExportNameTemplate`,
// which itself never calls `L()` (so that it can be compiled and asserted alone).
//
// What is STORED is always the canonical English key (`{project}`); what the interface offers to
// type or to click is this label, in the language it runs in (`{projet}`, `{proyecto}`…). Every
// label here is an alias `ExportNameTemplate.parse` accepts, so a template typed with them is
// rewritten into the canonical form — `tools/test_export_name_template.swift` reads the catalogue
// and asserts it for the three languages.

extension ExportNameTemplate.Key {

    /// The key as the interface's language writes it, braces included. One `L("…")` per key, spelled
    /// out (and not built from the key's name) so that `xcstrings.py orphans` sees each of them.
    var label: String {
        switch self {
        case .project: return L("export.nameKey.project")
        case .region:  return L("export.nameKey.region")
        case .n02:     return L("export.nameKey.n02")
        case .date:    return L("export.nameKey.date")
        case .time:    return L("export.nameKey.time")
        case .format:  return L("export.nameKey.format")
        case .rate:    return L("export.nameKey.rate")
        case .bits:    return L("export.nameKey.bits")
        }
    }
}
