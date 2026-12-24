import SwiftUI
import Perception

// The export progress bar — a FULL-WIDTH strip under the transport bar.
//
// It started life as a small badge tucked to the right of the transport bar: invisible as soon
// as the window narrowed (the stem mixer has layout priority there), and absent during the most
// worrying phase — the one where the interface really is frozen. A strip that pushes the rest
// down can be neither clipped nor missed.
//
// IT IS THE FALLBACK, not the main show. A render one WATCHES stays in the export panel, which
// keeps its settings, grows its waveform and lets you listen to what has come out. The strip
// takes over whenever a job exists with NO panel to show it in — a background render (the panel
// closes by itself) or a direct one whose panel was closed by hand. Hence its one line: it says
// WHICH render is running and how far it has got, and nothing else.
//
// Three states, and the first one counts as much as the others:
//   • Preparing — an indeterminate bar: the engine clones the Edit and instantiates the plugins
//     on the main thread, and the app DOES NOT RESPOND during that time. The bar is shown before
//     that freeze begins (@see EditViewModel.runExport), which is all we can offer.
//   • Rendering / Encoding — numbered progress, a Cancel button; the app is usable again.
//   • Done / Failed — the strip stays a few seconds, with access to the file.

struct ExportProgressBar: View {
    @Perception.Bindable var viewModel: EditViewModel

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        if let job = viewModel.exportJob, !viewModel.exportPanelPresented {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 10) {
                    icon(for: job)

                    // WHICH render. With the panel closed, nothing else on screen says what is
                    // being made — and a session is exported several times over an afternoon.
                    // The project the render was LAUNCHED from, not the one in front now: a render on a
                    // copy goes on while the hand works in another tab.
                    let stripTitle = L("export.strip.title", job.projectName)
                    Text(stripTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                        .help(stripTitle)

                    Text(job.statusLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize()

                    // A regions export: which region of how many is being made.
                    if let batchLabel = viewModel.exportBatchProgressLabel {
                        Text(verbatim: batchLabel)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    // An element of the queue: how many are still waiting behind it.
                    if job.queueItemID != nil, viewModel.exportQueue.pending.count > 0 {
                        let waiting = viewModel.exportQueue.pending.count
                        Text(verbatim: "· " + Ln("export.strip.queue", waiting, waiting))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }

                    // A direct render: playback is suspended for the length of the export. Saying so here
                    // saves you looking for why the transport has stopped answering.
                    if job.isRunning && !job.settings.renderInBackground {
                        Text(L("export.playbackSuspended"))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .fixedSize()
                    }

                    if job.isRunning {
                        progressBar(for: job)
                        if !job.isIndeterminate {
                            Text(verbatim: "\(Int(job.progress * 100)) %")
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 42, alignment: .trailing)
                        }
                    } else {
                        Text(job.resultDetail)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .help(job.resultDetail)
                    }

                    // Back to the panel, whatever the state of the job: a background render closed it
                    // by design, and its waveform and listening are only there. Shown for a finished
                    // job too — the result stays readable there.
                    Button(L("export.strip.show")) { viewModel.reopenExportPanel() }
                        .controlSize(.small)

                    if job.isRunning {
                        Button(L("common.cancel")) { viewModel.cancelExport() }
                            .controlSize(.small)
                            // While preparing, the engine has no render to interrupt yet — and the click
                            // would not arrive anyway, the app being frozen. The button only appears once
                            // the render has started.
                            .disabled(job.isIndeterminate)
                    } else {
                        if case .finished = job.phase {
                            Button(L("export.reveal")) { viewModel.revealExportedFileInFinder() }
                                .controlSize(.small)
                        }
                        Button {
                            viewModel.dismissExportStatus()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(L("common.close"))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(background(for: job))
            }
            // NO animated insertion. The strip appears in `.preparing`, and ~80 ms later the main
            // thread freezes for as long as the clone of a background render takes (seconds with
            // AUs — @see EditViewModel.runExport). SwiftUI drives this animation on the main thread,
            // so an insertion that slid in from the top edge (0.15 s) was FROZEN half-way: the strip
            // sat offset upwards, over the transport bar, while the content below had already jumped
            // to its final place (the implicit `.animation` in ContentView reaches this subtree
            // only) — and it "settled" only when the render started and the thread was given back.
            // Laid in place on its first frame, it has nothing to be caught in the middle of.
            // The way OUT keeps its slide: nothing freezes when a job is dismissed.
            .transition(.asymmetric(insertion: .identity,
                                    removal: .move(edge: .top).combined(with: .opacity)))
        } else if viewModel.exportJob == nil, !viewModel.exportPanelPresented,
                  viewModel.exportQueue.paused, viewModel.exportQueue.hasPending {
            pausedQueueStrip
        }
    }

    /// The queue is PAUSED with elements waiting, nothing renders and no window shows it: without this
    /// line the elements would sit there with nothing on screen to say so — and to resume.
    @ViewBuilder
    private var pausedQueueStrip: some View {
        let waiting = viewModel.exportQueue.pending.count
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Image(systemName: "pause.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text(verbatim: Ln("export.strip.queuePaused", waiting, waiting))
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Button(L("export.strip.show")) { viewModel.openExportPanel() }
                    .controlSize(.small)
                Button(L("export.queue.resume")) { viewModel.resumeExportQueue() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.08))
        }
    }

    @ViewBuilder
    private func progressBar(for job: ExportJob) -> some View {
        if job.isIndeterminate {
            ProgressView()
                .progressViewStyle(.linear)
                .frame(maxWidth: .infinity)
        } else {
            ProgressView(value: job.progress)
                .progressViewStyle(.linear)
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func icon(for job: ExportJob) -> some View {
        switch job.phase {
        case .preparing, .rendering, .encoding, .video:
            // `waveform` and not the Share glyph that was here: `square.and.arrow.up` is macOS's
            // word for 'hand this over to another app', which is not what a render is. The three
            // bars say the one thing that is true — sound is being made — and they are the same
            // family as the waveform growing in the export panel.
            Image(systemName: "waveform")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .finished:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
        }
    }

    private func background(for job: ExportJob) -> Color {
        switch job.phase {
        case .finished: return Color.green.opacity(0.10)
        case .failed:   return Color.orange.opacity(0.12)
        default:        return Color.accentColor.opacity(0.08)
        }
    }
}
