import SwiftUI
import Perception

// What a render shows of itself, in the export window: the waveform as the engine makes it, a play
// button to hear what has come out, the loudness line, the batch's own progress for a regions export,
// and the numbered progress on the last line — with the render's cancel button at its end.
//
// It is the whole point of keeping the window open: a render one only has a percentage of is a render
// one cannot judge. It was the bottom of `ExportPanelView`; it is a view of its own so that the same
// block can sit at the foot of the settings (a direct render, no queue) or at the head of the queue's
// column (an element of the queue rendering), and so that the window itself stays readable.
//
// It reads the view-model's `exportJob` — whichever render that is, the live one or a queue element's —
// and decides nothing about WHAT the cancel button cancels: the caller hands it that (`cancel`).
// @see ExportPanelView, ExportPanelButtons.cancelTarget

struct ExportRenderView: View {
    @Perception.Bindable var viewModel: EditViewModel
    /// What the "Cancel render" button does (a direct render's cancel, or the queue element's).
    let cancel: () -> Void

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        if let job = viewModel.exportJob {
            VStack(alignment: .leading, spacing: 8) {
                ExportWaveformView(peaks: viewModel.exportPeaks,
                                   resolution: EditViewModel.exportPeakResolution,
                                   playhead: auditionFraction,
                                   audible: audibleFraction,
                                   onSeek: { viewModel.seekExportAudition(toFraction: $0) },
                                   loudness: viewModel.exportLoudness,
                                   duration: viewModel.exportAuditionDuration)

                loudnessLine

                // A regions export: which region of how many, and the progress of the whole batch
                // (the bar below stays the current region's own).
                if let label = viewModel.exportBatchProgressLabel, let batch = viewModel.exportBatch {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: label)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                            .help(label)
                        ProgressView(value: batch.overallProgress(currentRegion: job.progress))
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                    }
                }

                HStack(spacing: 10) {
                    Button { viewModel.toggleExportAudition() } label: {
                        Image(systemName: viewModel.exportAudition.isPlaying
                                          ? "pause.fill" : "play.fill")
                            .font(.system(size: 9))
                            .frame(width: 12)
                    }
                    .controlSize(.small)
                    .disabled(!canAudition)
                    .help(L("export.audition.help"))

                    Text(job.statusLabel)
                        .font(.system(size: 11, weight: .medium))
                        .fixedSize()

                    if job.isRunning {
                        if job.isIndeterminate {
                            ProgressView().progressViewStyle(.linear)
                        } else {
                            ProgressView(value: job.progress).progressViewStyle(.linear)
                        }
                        if !job.isIndeterminate {
                            Text(verbatim: "\(Int(job.progress * 100)) %")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 42, alignment: .trailing)
                        }
                        Button(L("export.panel.cancelRender"), action: cancel)
                            .controlSize(.small)
                            .fixedSize()
                            // While preparing, the engine has no render to interrupt yet.
                            .disabled(job.isIndeterminate)
                    } else {
                        Spacer()
                    }
                }

                // A render that has ended: where the file went (or why not), and the way to it.
                if !job.isRunning {
                    HStack(spacing: 8) {
                        Text(job.resultDetail)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                            .layoutPriority(-1)
                            .help(job.resultDetail)
                        if job.phase == .finished {
                            Button(L("export.reveal")) { viewModel.revealExportedFileInFinder() }
                                .controlSize(.small)
                                .fixedSize()
                        }
                    }
                }

                // The play head has caught the render up. Not a fault — the render is slower than
                // real time just here — and saying it is what stops a silence reading as a bug.
                if viewModel.exportAudition.isPlaying && viewModel.exportAudition.starved
                    && job.isRunning {
                    Text(L("export.audition.waiting"))
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    /// The loudness of what has been rendered so far, on one line: what the meter reads (integrated
    /// and range) and the loudest true peak — a delivery spec is written in exactly these three
    /// numbers. The three coloured letters are the curves' legend, and their tooltip says what
    /// every abbreviation stands for. Numbers and units are not translated; the tooltip is.
    @ViewBuilder
    private var loudnessLine: some View {
        let a = viewModel.exportLoudness
        HStack(spacing: 8) {
            Text(verbatim: Self.loudnessSummary(a))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(a.blockCount > 0 ? .primary : .secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                legendLetter("M", .mint)
                legendLetter("S", .yellow)
                legendLetter("I", .primary)
            }
        }
        .help(L("export.loudness.help"))
    }

    private func legendLetter(_ letter: String, _ color: Color) -> some View {
        Text(verbatim: letter)
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundStyle(color)
    }

    /// "I −23.0 LUFS · LRA 10.0 LU · TP −6.0 dBTP". A reading that does not exist yet (fewer than
    /// 400 ms rendered, or under 3 s for the range) shows a dash rather than a number that would be
    /// a guess, and silence shows −∞.
    static func loudnessSummary(_ a: LoudnessAnalysis) -> String {
        func number(_ v: Double?, _ unit: String) -> String {
            guard let v else { return "– \(unit)" }
            return v.isFinite ? String(format: "%.1f \(unit)", v) : "−∞ \(unit)"
        }
        guard a.blockCount > 0 else { return "I – LUFS · LRA – LU · TP – dBTP" }
        let integrated: Double? = a.blockCount >= LoudnessAnalysis.momentaryBlocks ? a.integrated : nil
        return "I \(number(integrated, "LUFS")) · LRA \(number(a.loudnessRange, "LU")) · TP \(number(a.truePeakDB, "dBTP"))"
    }

    /// Where the listening is, in 0…1 of the range being rendered. nil = nobody is listening.
    private var auditionFraction: Double? {
        let total = viewModel.exportAuditionDuration
        guard viewModel.exportAudition.isPlaying, total > 0 else { return nil }
        return min(1, max(0, viewModel.exportAudition.position / total))
    }

    /// How far the listening COULD reach: what has been flushed to disk. Deliberately not the
    /// progress — the render runs ahead of the writer.
    private var audibleFraction: Double? {
        let total = viewModel.exportAuditionDuration
        guard total > 0 else { return nil }
        return min(1, max(0, viewModel.exportAudition.availableDuration / total))
    }

    private var canAudition: Bool { viewModel.exportAudition.availableDuration > 0.05 }
}
