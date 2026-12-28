import Foundation

// The LAST SETTINGS of the export window, for THIS project — what the project file carries under
// `exportPrefs` (session format 41).
//
// Two rules shape the type, and both are about reading a file written by ANOTHER build:
//   • EVERY field is optional. A field that is absent means "the project has no opinion": the
//     window then falls back on the app's own preference, then on the defaults (@see
//     EditViewModel.makeExportSettings). A file written by an older or a newer build never fails to
//     decode because of a field it lacks or one this build does not know — an unknown key in this
//     sub-structure is simply ignored, and nothing is lost until the next save.
//   • NO enum in here: strings, numbers, booleans and UUIDs only. An enum whose raw value this build
//     does not know would make the WHOLE document fail to decode (a `scope` of a later build, say),
//     which is a far worse price than a setting falling back on its default. The raw values are
//     interpreted where they are USED, and an unknown one is ignored there.
//
// OUTSIDE the undo history, and it never marks the project modified: like the viewport and the
// canvas settings, it is the memory of how the window was left, not an edit of the sound.

struct ExportProjectPrefs: Codable, Equatable {

    /// `ExportSettings.TimeRangeMode`'s raw value ("wholeProject", "inOut", "regions"). Kept as the
    /// string it was written as, so a value of a later build survives a round trip untouched.
    var scope: String?
    /// The regions the window has UNTICKED — the exception, as in memory (@see
    /// `EditViewModel.exportRegionsDeselected`). Sorted by id when written: a file does not change
    /// from one save to the next.
    var deselectedRegions: [UUID]?
    /// `ExportSettings.FileFormat`'s raw value ("wav", "flac", "mp3", "mp4", "mov").
    var format: String?
    var sampleRate: Double?
    var bitDepth: Int?
    var dithering: Bool?
    /// A video's codec, quality and ProRes flavour (`VideoEncoding`'s raw values), then its size and rate: absent =
    /// those of the first picture of the range.
    var videoCodec: String?
    var videoQuality: String?
    var proRes: String?
    var videoWidth: Int?
    var videoHeight: Int?
    var videoFPS: Double?
    /// The name templates, in their CANONICAL (English) keys — `{project}`, `{region}`, `{n:02}`…
    /// A file is read back identically whichever language the app runs in.
    /// @see ExportNameTemplate
    var projectNameTemplate: String?
    var regionsNameTemplate: String?
    /// The destination folder. ABSOLUTE in memory; in the file it is RELATIVE to the project folder
    /// when it lies inside it, absolute otherwise (@see `portable` / `resolved`), so that moving
    /// the project folder takes its `exports/` along.
    var folder: String?
    var renderInBackground: Bool?
    /// `GridMode`'s raw value: the unit of the IN/OUT fields.
    var timeFieldUnit: String?

    /// True when nothing is stored: such a value is not written at all (no key in the file).
    var isEmpty: Bool { self == ExportProjectPrefs() }

    /// The same prefs with both templates rewritten in canonical keys. Idempotent.
    func canonicalized() -> ExportProjectPrefs {
        var p = self
        p.projectNameTemplate = projectNameTemplate.map { ExportNameTemplate.canonicalized($0) }
        p.regionsNameTemplate = regionsNameTemplate.map { ExportNameTemplate.canonicalized($0) }
        return p
    }

    // MARK: - The folder across the file boundary

    /// The prefs as they are WRITTEN into a file laid down in `projectFolder`: the folder relative
    /// when it lives there ("." for the folder itself). The model and the parked document keep it absolute.
    func portable(projectFolder: URL) -> ExportProjectPrefs {
        var p = self
        p.folder = folder.map { path in
            // The project folder ITSELF is written "." — otherwise a copy of the project made in the Finder
            // would go on exporting into the ORIGINAL's folder, the absolute path still being there.
            if URL(fileURLWithPath: path).standardizedFileURL.path == projectFolder.standardizedFileURL.path { return "." }
            return ProjectPaths.portable(path, projectFolder: projectFolder)
        }
        return p
    }

    /// The prefs as they are USED: the folder absolute, a relative one resolved inside
    /// `projectFolder`.
    func resolved(projectFolder: URL) -> ExportProjectPrefs {
        var p = self
        p.folder = folder.map { ProjectPaths.resolved($0, projectFolder: projectFolder) }
        return p
    }
}
