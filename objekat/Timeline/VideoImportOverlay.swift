import SwiftUI
import Perception

// MARK: - The videos being imported, on the timeline
//
// A dropped video becomes objects only once the audio of its movie has been written into the project
// (@see EditViewModel+VideoImport): until then the model holds nothing, and a long movie would look like
// a drop that did not take. So the block about to be born is drawn where it will land, under the very
// veil and circle a consolidation wears (@see RenderProgressRing), with a sentence saying what is
// going on and a cross that stops it.
//
// A view of its own, so that an import starting or ending does not invalidate the timeline's body; the
// circle alone reads the progress.
struct VideoImportOverlay: View {
    let viewModel: EditViewModel
    let pixelsPerSecond: Double
    let rulerHeight: Double
    let laneStep: Double
    let blockHeight: Double
    let liveScroll: LiveScroll

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        ZStack(alignment: .topLeading) {
            ForEach(viewModel.videoImportJobs) { job in WithPerceptionTracking {
                if let duration = job.duration, job.loadToken == viewModel.projectLoadToken {
                    block(job, width: max(2, duration * pixelsPerSecond))
                }
            } }
        }
    }

    private func block(_ job: VideoImportJob, width: Double) -> some View {
        let x = job.start * pixelsPerSecond
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: min(20, width / 2))
                .fill(Color.black.opacity(0.28))
                .allowsHitTesting(false)
            // A block too narrow for the sentence lets it run past its right edge: centred, it would
            // go off the left of the canvas.
            VisibleSpanCentered(live: liveScroll, blockX: x, blockWidth: width, blockHeight: blockHeight,
                                scrollOffsetX: liveScroll.cullScrollX, viewportWidth: liveScroll.viewportWidth,
                                alignment: width < 280 ? .leading : .center) {
                label(job)
            }
        }
        .frame(width: width, height: blockHeight, alignment: .leading)
        .offset(x: x, y: rulerHeight + Double(job.lane) * laneStep)
    }

    /// On a dark band of its own: nothing is underneath yet, and white on a light canvas is not read.
    private func label(_ job: VideoImportJob) -> some View {
        HStack(spacing: 5) {
            Group {
                RenderProgressRing(store: viewModel.videoImportProgress, key: job.id, diameter: 14)
                Text(job.count > 1 ? L("video.import.progress.batch", job.rank, job.count)
                                   : L("video.import.progress"))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
            }
            .allowsHitTesting(false)
            Button { viewModel.cancelVideoImports() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("common.cancel"))
        }
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(Color.black.opacity(0.55)).allowsHitTesting(false))
        .fixedSize()
    }
}
