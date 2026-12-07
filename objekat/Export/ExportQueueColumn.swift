import SwiftUI
import Perception

// The export queue's COLUMN, on the right of the export window — there as soon as the queue holds
// anything (@see ExportPanelButtons.showsQueueColumn).
//
// In order: the render of whatever is rendering (`ExportRenderView`: the waveform of the element under
// way, its progress and its Cancel — the very block that sits under the settings when there is no
// queue), then the "Queue" card: one line per element — the state's icon, the file(s) it writes, the
// project it was taken from, the running one's progress, a Finder button once it is done, a ✕ for the
// ones that wait or have ended, a stop button for the one rendering — and, for the ones that wait, a
// handle to reorder them. A batch of regions is ONE element: its regions are listed under it, each with
// its own state. Under the list: Pause / Resume and Clear.
//
// REORDERING is a `DragGesture` on the HANDLE alone — not `List.onMove`, which would need the whole row
// to be a drag source and would fight the buttons — in the manner of the project tabs (@see
// WorkspaceTabBar, TabReorder): the dragged row follows the hand, its neighbours slide aside, and what
// is judged is its centre against the frames FROZEN when the drag began. The arithmetic is
// `ExportQueueReorder` (pure, tested); the drop is `moveExportQueueItem`, which only moves WAITING
// elements among the waiting ones.
//
// Everything here is the queue's own state on the view-model; nothing is decided in this file beyond
// what to draw. @see EditViewModel+ExportQueue

struct ExportQueueColumn: View {
    @Perception.Bindable var viewModel: EditViewModel
    /// The column's own width (the window narrows it down to 280 pt).
    let width: CGFloat
    /// The tallest the column may be (the window's height less the title and the footer).
    let maxHeight: CGFloat
    /// What the render's Cancel button does.
    let cancel: () -> Void

    private typealias Item = ExportQueue<ExportQueuePayload>.Item
    private typealias QState = ExportQueue<ExportQueuePayload>.State

    @State private var contentHeight: CGFloat = 320
    /// Every row's frame, tracked continuously in the list's own coordinate space.
    @State private var liveFrames: [UUID: CGRect] = [:]
    @State private var drag: RowDrag?

    private nonisolated static let listSpace = "exportQueueList"
    private static let rowSpacing: CGFloat = 8
    private static let margin: CGFloat = 20

    private struct RowDrag {
        let id: UUID
        let order: [UUID]
        let waiting: [Bool]
        let frames: [CGRect]
        var dy: CGFloat = 0

        var from: Int? { order.firstIndex(of: id) }
        var target: Int? {
            guard let from else { return nil }
            let row = ExportQueueReorder.rowIndex(frames: frames, dragged: from, dy: dy)
            return ExportQueueReorder.pendingIndex(rows: waiting, dragged: from, proposedRow: row)
        }

        /// The dragged row follows the hand; a waiting neighbour slides aside.
        func offset(for rowID: UUID) -> CGFloat {
            if rowID == id { return dy }
            guard let from, let target, let index = order.firstIndex(of: rowID) else { return 0 }
            return ExportQueueReorder.shift(of: index, dragged: from, target: target, rows: waiting,
                                            frames: frames, spacing: ExportQueueColumn.rowSpacing)
        }
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                if viewModel.exportJob != nil {
                    ExportRenderView(viewModel: viewModel, cancel: cancel)
                        .padding(.horizontal, 2)
                }
                CapsuleCard(title: L("export.card.queue")) { queueCard }
            }
            .padding(.trailing, Self.margin)
            .padding(.top, 10)
            .padding(.bottom, 4)
            .onGeometryChangeCompat(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
        }
        .frame(width: width, height: min(contentHeight, maxHeight))
    }

    // MARK: - The card

    @ViewBuilder private var queueCard: some View {
        let queue = viewModel.exportQueue
        VStack(alignment: .leading, spacing: 10) {
            if !queue.items.isEmpty {
                VStack(alignment: .leading, spacing: Self.rowSpacing) {
                    ForEach(queue.items) { item in WithPerceptionTracking {
                        let isDragged = drag?.id == item.id
                        let offset = drag?.offset(for: item.id) ?? 0
                        row(item)
                            .onGeometryChangeCompat(for: CGRect.self,
                                                    of: { $0.frame(in: .named(Self.listSpace)) }) { frame in
                                liveFrames[item.id] = frame
                            }
                            .offset(y: offset)
                            // The neighbours glide aside; the dragged row does NOT animate — it is
                            // under the hand, and an animation there would make it lag the pointer.
                            .animation(isDragged ? nil : Animation.easeOut(duration: 0.15), value: offset)
                            .zIndex(isDragged ? 1 : 0)
                    } }
                }
                .coordinateSpace(name: Self.listSpace)
            }

            if !queue.items.isEmpty {
                HStack(spacing: 8) {
                    Button(L(queue.paused ? "export.queue.resume" : "export.queue.pause")) {
                        if queue.paused { viewModel.resumeExportQueue() } else { viewModel.pauseExportQueue() }
                    }
                    .controlSize(.small)
                    // Nothing to pause or resume once everything has ended.
                    .disabled(!queue.hasUnfinished)

                    Button(L("export.queue.clear")) { viewModel.clearExportQueue(cancelCurrent: false) }
                        .controlSize(.small)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: - A row

    @ViewBuilder
    private func row(_ item: Item) -> some View {
        HStack(alignment: .top, spacing: 6) {
            stateIcon(item.state)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.label)
                    .font(.system(size: 11, weight: item.state == .running ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .opacity(item.state == .pending || item.state == .running ? 1 : 0.7)
                    // `item.label` is already abridged (three names, then « , … »): a batch shows them all.
                    .help(item.plannedFiles.count > 1
                          ? item.plannedFiles.map(\.lastPathComponent).joined(separator: "\n")
                          : item.label)
                if !item.projectName.isEmpty {
                    Text(verbatim: item.projectName)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(item.projectName)
                }
                if item.state == .running, let progress = runningProgress(of: item) {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .controlSize(.mini)
                }
                if let message = item.failureMessage {
                    Text(verbatim: message)
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                regionLines(of: item)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            trailingButtons(item)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func stateIcon(_ state: QState) -> some View {
        Group {
            switch state {
            case .pending:
                Image(systemName: "clock").foregroundStyle(.secondary)
            case .running:
                ProgressView().controlSize(.mini)
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed:
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            case .cancelled:
                Image(systemName: "slash.circle").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11))
        .frame(width: 14, height: 14)
        .help(stateHelp(state))
    }

    private func stateHelp(_ state: QState) -> String {
        switch state {
        case .pending:   return L("export.queue.state.pending")
        case .running:   return L("export.queue.state.running")
        case .done:      return L("export.queue.state.done")
        case .failed:    return L("export.queue.state.failed")
        case .cancelled: return L("export.queue.state.cancelled")
        }
    }

    /// 0…1 of the element under way: the batch's over all its regions, or the single render's.
    private func runningProgress(of item: Item) -> Double? {
        if let batch = viewModel.exportBatch, batch.queueItemID == item.id {
            return batch.overallProgress(currentRegion: viewModel.exportJob?.progress ?? 0)
        }
        if let job = viewModel.exportJob, job.queueItemID == item.id, !job.isIndeterminate {
            return job.progress
        }
        return nil
    }

    // MARK: A batch's regions

    private struct RegionLine: Identifiable {
        let id: Int
        let name: String
        let state: QState
    }

    /// The regions of a batch element with what became of each: the running batch's own outcomes, the
    /// ones frozen when the element ended, or — for an element still waiting — its targets.
    private func regionLines(of item: Item) -> some View {
        let lines = Self.regionLines(of: item, batch: viewModel.exportBatch)
        let shown = lines.prefix(Self.maxRegionLines)
        return Group {
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(shown)) { line in
                        HStack(spacing: 4) {
                            smallStateIcon(line.state)
                            Text(verbatim: line.name)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(line.name)
                        }
                    }
                    if lines.count > shown.count {
                        Text(verbatim: "… +\(lines.count - shown.count)")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.top, 1)
            }
        }
    }

    private static let maxRegionLines = 8

    private static func regionLines(of item: Item, batch: ExportBatch?) -> [RegionLine] {
        func shown(_ name: String, _ fallback: String) -> String {
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return n.isEmpty ? fallback : n
        }
        if let batch, batch.queueItemID == item.id {
            return zip(batch.targets, batch.outcomes).enumerated().map { i, pair in
                let state: QState
                switch pair.1 {
                case .pending:        state = .pending
                case .running:        state = .running
                case .done:           state = .done
                case .failed(let m):  state = .failed(m)
                case .cancelled:      state = .cancelled
                }
                return RegionLine(id: i, name: shown(pair.0.regionName, pair.0.fileBase), state: state)
            }
        }
        if !item.regionOutcomes.isEmpty {
            return item.regionOutcomes.enumerated().map { i, o in
                RegionLine(id: i, name: o.name, state: o.state)
            }
        }
        if let targets = item.payload.batchTargets {
            return targets.enumerated().map { i, t in
                RegionLine(id: i, name: shown(t.regionName, t.fileBase), state: .pending)
            }
        }
        return []
    }

    @ViewBuilder
    private func smallStateIcon(_ state: QState) -> some View {
        Group {
            switch state {
            case .pending:   Image(systemName: "circle").foregroundStyle(.tertiary)
            case .running:   ProgressView().controlSize(.mini)
            case .done:      Image(systemName: "checkmark").foregroundStyle(.green)
            case .failed:    Image(systemName: "xmark").foregroundStyle(.red)
            case .cancelled: Image(systemName: "slash.circle").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 8, weight: .semibold))
        .frame(width: 10, height: 10)
        .help(stateHelp(state))
    }

    // MARK: A row's buttons

    @ViewBuilder
    private func trailingButtons(_ item: Item) -> some View {
        HStack(spacing: 6) {
            switch item.state {
            case .running:
                // The only way to stop an element: it is cancelled, never removed.
                Button { _ = viewModel.cancelExportQueueCurrent() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 9))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(L("export.panel.cancelRender"))
            case .pending:
                removeButton(item)
                handle(item)
            case .done:
                if !item.writtenURLs.isEmpty {
                    Button { viewModel.revealExportQueueItemInFinder(item.id) } label: {
                        Image(systemName: "magnifyingglass").font(.system(size: 9, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(L("export.reveal"))
                }
                removeButton(item)
            case .failed, .cancelled:
                removeButton(item)
            }
        }
        .frame(minHeight: 14)
    }

    private func removeButton(_ item: Item) -> some View {
        Button { _ = viewModel.removeExportQueueItem(item.id) } label: {
            Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(L("export.queue.remove.help"))
    }

    /// The grip a waiting element is dragged by.
    private func handle(_ item: Item) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.tertiary)
            .frame(width: 14, height: 14)
            .contentShape(Rectangle())
            .help(L("export.queue.reorder.help"))
            .gesture(dragGesture(for: item))
    }

    // MARK: - Reordering

    /// `minimumDistance: 3` keeps the click: a hand that does not travel never starts the drag. The
    /// translation is read in the LIST's coordinate space, which the dragged row's own offset does not
    /// move — read in the handle's it would chase itself.
    private func dragGesture(for item: Item) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.listSpace))
            .onChanged { value in
                if drag?.id != item.id {
                    let items = viewModel.exportQueue.items
                    let order = items.map(\.id)
                    drag = RowDrag(id: item.id, order: order,
                                   waiting: items.map { $0.state == .pending },
                                   frames: order.map { liveFrames[$0] ?? .zero })
                }
                drag?.dy = value.translation.height
            }
            .onEnded { _ in
                guard let current = drag, current.id == item.id, let target = current.target else {
                    drag = nil
                    return
                }
                // ONE transaction for the reorder and the end of the drag: each neighbour's layout
                // position and its shift move by equal and opposite amounts (it stays put), and the
                // dragged row glides from where it was let go into its slot.
                withAnimation(.easeOut(duration: 0.15)) {
                    viewModel.moveExportQueueItem(item.id, toPendingIndex: target)
                    drag = nil
                }
            }
    }
}
