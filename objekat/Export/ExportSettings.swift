import Foundation

// The settings of an export: what the export panel edits, and what `EditViewModel.runExport`
// consumes. Purely declarative — no rendering logic here.
// @see EditViewModel+Export, ExportPanelView

struct ExportSettings: Equatable {

    /// The range to render. `inOut` picks up the timeline's I/O markers (`loopRegion`), which the
    /// export panel edits in place: setting the export MOVES the markers, and that is intended.
    enum TimeRangeMode: String, CaseIterable, Identifiable {
        case wholeProject, inOut
        /// One file per ticked REGION of the marker band, each rendered over its own span. The
        /// panel asks for a destination FOLDER, and the files are named after the regions.
        /// @see EditViewModel+ExportRegions
        case regions
        var id: String { rawValue }
        var label: String {
            switch self {
            case .wholeProject: return L("export.range.wholeProject")
            case .inOut:        return L("export.range.inOut")
            case .regions:      return L("export.range.regions")
            }
        }
    }

    enum FileFormat: String, CaseIterable, Identifiable {
        // The order is the segmented picker's order. FLAC sits last: the rawValues are persisted
        // (the last format used), so adding a case here changes nothing for what is already stored.
        // MP4 (H.264 or H.265, AAC) and MOV (ProRes 422, 24-bit PCM): the mix AND the composed picture, offered
        // only when the project shows one. @see VideoExportRenderer, VideoEncoding
        case wav, mp3, flac, mp4, mov
        var id: String { rawValue }
        var label: String {
            switch self {
            case .wav:  return "WAV"
            case .mp3:  return "MP3"
            case .flac: return "FLAC"
            case .mp4:  return "MP4"
            case .mov:  return "MOV"
            }
        }
        var fileExtension: String { rawValue }

        /// True for the formats whose sound is rendered at an integer bit depth: the ones that offer the
        /// dithering, and the depth when there is a choice (a movie always holds 24 bits). WAV is written straight from the render; FLAC is
        /// rendered as a WAV of that depth and converted at the end (exact, read back). MP3 goes
        /// through a floating-point intermediate wave and is encoded from it. FLAC is integer-only:
        /// unlike WAV it has no 32-bit float, so the level above 0 dBFS (if any) is clipped at the file.
        var isIntegerPCM: Bool { !bitDepths.isEmpty }
        var bitDepths: [Int] {
            switch self {
            case .wav, .flac: return [16, 24]
            case .mov: return [24]
            case .mp3, .mp4: return []
            }
        }

        /// A video file: the picture is encoded after the audio render (@see VideoExportRenderer).
        var isVideo: Bool { self == .mp4 || self == .mov }

        /// The sample rates offered. MP3 (MPEG-1 Layer III) only knows 32 / 44.1 / 48 kHz — offering
        /// 88.2 or 96 kHz would make no sense, the encoder would resample. FLAC takes the same rates
        /// as WAV.
        var sampleRates: [Double] {
            (self == .mp3 || self == .mp4) ? [44100, 48000] : [44100, 48000, 88200, 96000]
        }
    }

    /// The MP3 bitrate: 320 kbit/s constant, the format's maximum. No setting — that is the
    /// quality one expects from a mix export.
    static let mp3BitrateKbps = 320

    var rangeMode: TimeRangeMode = .wholeProject
    /// The unit of the IN/OUT fields: seconds (`.time`) or bar:beat:tick (`.bpm`). It picks up the
    /// timeline's grid mode the first time the panel opens, then the last choice made — and NEVER
    /// changes it back: switching unit to type an export does not touch the project's own display.
    /// @see EditViewModel+Export
    var timeFieldMode: GridMode = .time
    /// Render on a COPY of the Edit (the app stays usable, but the clone instantiates every AU in
    /// the project before starting) or DIRECTLY on the project (immediate start, playback suspended
    /// for the length of the render). @see OBJEngineCore `exportMixToFileAsync:…onEditCopy:`
    var renderInBackground: Bool = false
    /// MP3 44.1 kHz by default — the MP3 bitrate is pinned at 320 kbit/s (see `mp3BitrateKbps`).
    /// Most exports are there to LISTEN to what has just been made, not to deliver: a light file,
    /// immediately playable anywhere, is the right default. WAV is one click away, and the last
    /// format used wins from the second export on (@see makeExportSettings).
    /// The same default as the `export.run` command, so panel and script render the same thing.
    var format: FileFormat = .mp3
    var sampleRate: Double = 44100
    /// WAV / FLAC bit depth: 16 or 24 bits. Not applicable to MP3, where the intermediate render is
    /// always floating point.
    var bitDepth: Int = 24
    /// Dither on render, INDEPENDENT of the bit depth: one may want 16 bits without dither noise
    /// (material still to be processed) as well as 24 bits with it. Not applicable to MP3, whose
    /// intermediate render is floating point — nothing is quantised there.
    var dithering: Bool = true
    /// A video only: its codec and quality, its size and rate (nil = the first picture of the range).
    var video = VideoEncoding()
    var videoFrame = VideoFrameChoice()
    /// Destination folder — the project's folder by default (@see EditViewModel+Export).
    var folder: URL = FileManager.default.homeDirectoryForCurrentUser
    /// The file's name, extension excluded — what `destinationURL` is made of. The panel fills it
    /// in; the API imposes it (`path`). @see `resolvesNameAtLaunch`
    var name: String = "Export"
    /// The NAME TEMPLATES, one per scope (@see ExportNameTemplate): the single file of the project
    /// and in-out scopes, and the files of the regions scope. Canonical keys, as they are stored.
    var projectNameTemplate: String = ExportNameTemplate.defaultProject
    var regionsNameTemplate: String = ExportNameTemplate.defaultRegions
    /// True when `name` is NOT imposed but resolved from `projectNameTemplate` at the moment the
    /// export starts (a script's `name_template`). The panel's own settings leave it false: its
    /// Name field is pre-filled from the template when it opens, and what is typed there is the
    /// name. Always false for the single renders of a regions batch, whose names are frozen.
    var resolvesNameAtLaunch: Bool = false
    /// An imposed range, in seconds, short-circuiting `rangeMode`. The panel does not use it — it
    /// edits the I/O markers, and that is intended. The API, on the other hand, has to be able to
    /// export a range WITHOUT moving the user's markers: a script has no business leaving traces
    /// in the project to render a file. @see EditViewModel.exportTimeRange
    var explicitRange: ClosedRange<Double>? = nil
    /// Set with `explicitRange` when that span is a whole project frozen by the queue: the file still goes on until
    /// the tails have died out.
    var spanIsWholeProject: Bool = false
    /// The file lets the tails finish after the last object (M-EXP-14, @see ExportTail).
    var letsTailsFinish: Bool { spanIsWholeProject || (rangeMode == .wholeProject && explicitRange == nil) }
    /// `regions` scope only: the regions to render, imposed — the API's way, which must not touch
    /// the ticks the panel keeps. nil = the panel's own selection. @see EditViewModel+ExportRegions
    var regionIDs: [UUID]? = nil

    /// The final file, extension included.
    var destinationURL: URL {
        let base = name.isEmpty ? "Export" : name
        return folder.appendingPathComponent(base).appendingPathExtension(format.fileExtension)
    }

    /// Brings the settings back into the chosen format's domain (called after a change of
    /// format): a 96 kHz rate kept from a WAV export must not survive the switch to MP3.
    /// passage en MP3.
    mutating func clampToFormat() {
        if !format.sampleRates.contains(sampleRate) {
            sampleRate = format.sampleRates.contains(48000) ? 48000 : (format.sampleRates.first ?? 48000)
        }
        if !(format.isIntegerPCM ? format.bitDepths : [16, 24]).contains(bitDepth) { bitDepth = 24 }
    }

    /// A short label for a sample rate: '44.1 kHz', '96 kHz'.
    static func sampleRateLabel(_ hz: Double) -> String {
        let k = hz / 1000
        let s = k == k.rounded() ? String(format: "%.0f", k) : String(format: "%.1f", k)
        return s.replacingOccurrences(of: ".", with: ",") + " kHz"
    }
}

// MARK: - Where a render takes the project from

/// What a render is made OF. `.live` is the project in front of the hand — cloned (or rendered) at the
/// moment the render starts. `.snapshot` is a copy FROZEN earlier by the export queue, or at the launch of a regions batch in the background
/// (`OBJEngineCore.freezeExportSnapshot…`): the render starts from that copy alone, whatever became of the
/// project since (edited, closed, replaced by another tab). One frozen copy can hold several ranges (a
/// batch of regions): `rangeIndex` says which one this render is.
enum ExportRenderSource: Equatable {
    case live
    case snapshot(id: String, projectName: String, rangeIndex: Int)

    var isSnapshot: Bool {
        if case .snapshot = self { return true }
        return false
    }

    /// The name of the project the frozen copy was taken from ("" for the live one: the caller reads it).
    var projectName: String {
        if case .snapshot(_, let name, _) = self { return name }
        return ""
    }

    /// The same copy, aimed at another of its ranges. `.live` stays `.live`.
    func snapshotRange(_ index: Int) -> ExportRenderSource {
        if case .snapshot(let id, let name, _) = self { return .snapshot(id: id, projectName: name, rangeIndex: index) }
        return self
    }
}

// MARK: - The state of a running export

/// A live export: its phase, its progress, its destination. Carried by the view-model for the
/// whole length of the render (which runs in the background — the app stays usable) and read by
/// the progress bar under the transport bar.
struct ExportJob: Equatable {
    enum Phase: Equatable {
        /// The engine copies the Edit and INSTANTIATES every plugin in the project, on the main
        /// thread: the interface really is frozen during that time (a few seconds on a large
        /// project). Hence this separate phase, shown BEFORE the freeze begins and with no
        /// numbered progress — there is none to give, but at least one knows it is working.
        /// @see EditViewModel.runExport
        case preparing
        case rendering      // the engine renders the mix into a temporary wave
        case encoding       // libmp3lame converts that wave into MP3
        case video          // the picture is composed frame by frame and written with the mix (MP4)
        case finished       // done: the bar offers to reveal the file
        case failed(String) // the error message shown in the bar
    }

    var phase: Phase = .preparing
    /// 0…1. In MP3, the render takes the first 80 per cent and the encoding the last 20:
    /// a single bar for two steps, with no going backwards.
    var progress: Double = 0
    var destination: URL
    /// The file to LISTEN to while the render runs: the engine's temporary wave, which is a
    /// VALID wave the whole way through — Tracktion's writer rewrites its header every six
    /// seconds of audio (`numSamplesPerFlush`) and seeks back, so what is on disk can always be
    /// opened and read. Once the export has finished it becomes the final file, which is the
    /// same sound and outlives the temporary. @see ExportAudition
    var previewSource: URL
    /// The length of the range being rendered, in seconds. Frozen here rather than recomputed:
    /// the panel's IN/OUT fields go on being editable under a running export, and the waveform's
    /// width must stand for what is BEING rendered, not for what would be rendered now.
    var renderedDuration: Double = 0
    /// What the engine was asked to render: `renderedDuration`, until a whole project is cut where its tails end.
    var askedDuration: Double = 0
    var settings: ExportSettings
    /// The name of the project this render was LAUNCHED from. A render on a copy outlives the tab
    /// it started in — the hand can go and work in another one — so the strip and `export.status`
    /// say which project is being made, not which one happens to be in front now.
    var projectName: String = ""
    /// The span being rendered, frozen at the launch for the same reason: the panel reopened from
    /// another tab must not read that tab's IN/OUT markers to describe this render.
    var renderedRange: ClosedRange<Double> = 0...0
    /// Set when the LAST region of a regions batch has ended: the sentence that sums the batch up,
    /// which then replaces the last file's path as the result line. @see ExportBatch
    var batchResult: String? = nil
    /// The export queue's element this render belongs to (nil for an export launched by hand).
    var queueItemID: UUID? = nil
    /// True when the render is made from a copy frozen by the queue, or by a regions batch in the
    /// background: it reads nothing of the project in front, so it neither pins it nor suspends the
    /// engine's sync. Whether it belongs to the queue is `queueItemID`'s to say.
    var rendersFromSnapshot: Bool = false
    /// `EditViewModel.projectLoadToken` at the launch: another value now means the document in front is no
    /// longer the one this render came from. @see EditViewModel.reopenExportPanel
    var launchToken: Int = 0

    var isRunning: Bool { phase == .preparing || phase == .rendering || phase == .encoding || phase == .video }

    /// True while this job needs the document in front to STAY where it is. A DIRECT render reads
    /// the live Edit from end to end, and any render — on a copy too — is still cloning that Edit
    /// during `.preparing` (the main thread is frozen for it; a switch slipping in before the clone
    /// is made would have the WRONG project cloned). Once a render on a copy is under way it owns
    /// its own Edit and nothing the hand does to the active tab can reach it.
    /// @see EditViewModel.tabSwitchBlocker, OBJEngineCore `exportMixToFileAsync:`
    var pinsActiveDocument: Bool {
        isRunning && !rendersFromSnapshot && (!settings.renderInBackground || phase == .preparing)
    }

    /// True while no numbered progress exists: the bar spins instead of filling.
    var isIndeterminate: Bool { phase == .preparing }

    /// What the result line says once the work is done: the file produced, or the reason for the
    /// failure. ONE definition — the panel keeps a direct render under its own eye and the strip
    /// takes over the rest, so the same sentence is written in two places or in none.
    var resultDetail: String {
        if let batchResult { return batchResult }
        if case .failed(let message) = phase { return message }
        return destination.path.replacingOccurrences(
            of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
    }

    var statusLabel: String {
        switch phase {
        case .preparing: return L("export.phase.preparing")
        case .rendering: return L("export.phase.rendering")
        case .encoding:  return L("export.phase.encoding")
        case .video:     return L("export.phase.video")
        case .finished:  return L("export.phase.finished")
        case .failed:    return L("export.phase.failed")
        }
    }
}
