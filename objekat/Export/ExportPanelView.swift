import SwiftUI
import AppKit
import Perception

// The export window (File ▸ Export…). A sheet that leaves the timeline visible underneath, which
// matters — setting IN and OUT here MOVES the ruler's markers, and the view reframes itself on the
// exported range at every change. @see EditViewModel+Export
//
// THREE CARDS, in the synoptic's look (`CapsuleCard`): Export (what is rendered: the whole project, an
// IN–OUT span, or the ticked regions), Format (file format, rate, depth), Name and destination (the
// folder, the name's template). Under them, when a render has something to show, the render itself
// (`ExportRenderView`), on the window's own ground and outside any card. The footer carries the
// estimated size and the three buttons: Close, Add to queue, Export.
//
// THE QUEUE'S COLUMN. Once the export queue holds anything the window grows a second column on the
// right (`ExportQueueColumn`): the render of the element under way at its head, then the list of the
// elements. Which buttons are alive, what is greyed and which render a Cancel stops is decided by
// `ExportPanelButtons` (pure, tabulated and tested) — this file only reads its answer. The one thing
// to keep in mind: only a render launched BY HAND from this window (`queueItemID == nil`, the "live"
// job) is described by the settings and freezes them. A queue element renders from a frozen copy: the
// window goes on editing the NEXT export while it runs, and every read below that looks at "the job"
// to decide what the settings show filters on that.
//
// The IN/OUT fields take seconds or bar:beat:tick, as you like: the setting does NOT touch the
// timeline's grid mode, it concerns this window alone (and it is kept from one export to the next).
//
// AND IT IS WHERE A DIRECT RENDER HAPPENS. It used to close on the Export button and hand everything
// to a one-line strip: a percentage, and nothing of what was coming out. It stays now — the settings
// go grey, the waveform grows at the bottom as the engine makes it, and a play button hears the file
// while it is still being written. A render one only has a percentage of is a render one cannot
// judge. Ticking "in the background" is what gives the strip its turn.

struct ExportPanelView: View {
    @Perception.Bindable var viewModel: EditViewModel
    /// The size of the window this sheet hangs from: the sheet may not be taller than it (the left column
    /// scrolls instead) and its right column narrows when the window is.
    var parentSize: CGSize = CGSize(width: 1200, height: 800)

    @State private var inText: String = ""
    @State private var outText: String = ""
    @FocusState private var focusedField: Field?
    /// The height the left column's content asks for, measured: a `ScrollView` has no ideal height of
    /// its own, and the sheet must size itself on the content (capped, see `maxColumnHeight`).
    @State private var columnContentHeight: CGFloat = 520
    /// The way a chip writes into the template field (@see ExportTemplateField).
    @State private var templateController = ExportTemplateFieldController()
    /// The FIRST add to the queue: the column is made room for BEFORE the project is frozen, so that
    /// the sheet's widening is over (and drawn) when the freeze takes the main thread. Set by the Add
    /// button, cleared when the add is answered.
    @State private var pendingQueueReveal = false
    /// « Other size… » was picked: the two fields stay, even on a size the menu offers.
    @State private var customVideoSize = false

    private enum Field { case inPoint, outPoint }

    // MARK: - Geometry

    private static let leftWidth: CGFloat = 600
    private static let rightWidthIdeal: CGFloat = 340
    private static let rightWidthMin: CGFloat = 280
    private static let margin: CGFloat = 20

    /// The right column: its ideal width, narrower down to its minimum when the window is.
    private var rightWidth: CGFloat {
        max(Self.rightWidthMin, min(Self.rightWidthIdeal, parentSize.width - Self.leftWidth - 2 * Self.margin))
    }

    /// What the left column may take of the height: the window's, less the title, the footer and the
    /// margins around the sheet.
    private var maxColumnHeight: CGFloat { max(280, parentSize.height - 210) }

    // MARK: - What the window shows

    /// The render this window is showing — whichever it is (the one launched by hand, or a queue
    /// element's: both are `exportJob`).
    private var job: ExportJob? { viewModel.exportJob }
    /// The render launched BY HAND from this window — the only one the settings describe and freeze. A
    /// queue element's render is its own business.
    private var liveJob: ExportJob? { job.flatMap { $0.queueItemID == nil ? $0 : nil } }
    /// The regions batch launched by hand (a queue element's batch carries its `queueItemID`).
    private var liveBatch: ExportBatch? {
        viewModel.exportBatch.flatMap { $0.queueItemID == nil ? $0 : nil }
    }

    /// A live render runs, and the regions batch counts as running between two of its regions too, so
    /// the settings do not flicker back to editable for the instant the next render takes to start.
    private var isRendering: Bool { liveJob?.isRunning == true || liveBatch?.isActive == true }

    /// While a live render runs the panel describes THAT render, whichever tab is in front: the render
    /// may have been launched from another one, and `exportSettings` (like the project's IN/OUT
    /// markers) belongs to the active document. Otherwise it edits the settings of the next export.
    private var settings: ExportSettings {
        if let job = liveJob, job.isRunning { return job.settings }
        return viewModel.exportSettings
    }

    /// A binding that READS what the panel is showing (`settings`: the running live job's own while a
    /// render runs) and WRITES the settings of the next export. The controls are disabled under a
    /// live render, so the write side is only ever reached with none — but the READ side is what keeps
    /// them from displaying another tab's values under it.
    private func bound<T>(_ keyPath: WritableKeyPath<ExportSettings, T>) -> Binding<T> {
        Binding(get: { settings[keyPath: keyPath] },
                set: { viewModel.exportSettings[keyPath: keyPath] = $0 })
    }

    /// The unit of the IN/OUT fields (seconds or bars) — the export's own.
    private var timeFieldMode: GridMode { settings.timeFieldMode }

    /// The range that will be rendered, as the view-model computes it (the single source of truth).
    private var range: ClosedRange<Double>? {
        if let job = liveJob, job.isRunning { return job.renderedRange }   // frozen at the launch
        return viewModel.exportTimeRange(for: settings)
    }

    /// The regions scope: one file per ticked region, so there is no single span.
    private var regionsMode: Bool { settings.rangeMode == .regions }

    /// The number of regions that will be (or are being) written.
    private var regionsCount: Int {
        if let b = liveBatch, b.isActive { return b.targets.count }
        return viewModel.selectedExportRegions.count
    }

    /// The length of audio the export will render, in seconds: the range's, or for the regions
    /// scope the sum over the regions to be written (the live batch's own while one runs). nil = nothing.
    private var exportedSeconds: Double? {
        if regionsMode {
            let total: Double
            if let b = liveBatch, b.isActive {
                total = b.targets.reduce(0) { $0 + ($1.end - $1.start) }
            } else {
                total = viewModel.selectedExportRegions.reduce(0) { $0 + $1.duration }
            }
            return total > 0 ? total : nil
        }
        return range.map { $0.upperBound - $0.lowerBound }
    }

    /// Whether the settings describe something to render.
    private var canRun: Bool { regionsMode ? exportedSeconds != nil : range != nil }

    private var durationLabel: String {
        guard let seconds = exportedSeconds else { return "—" }
        return ExportTimecode.string(seconds)
    }

    /// The length in bars, alongside the time when one thinks musically. It is a LENGTH, not an
    /// instant: it counts from zero, hence the direct computation rather than going through
    /// `MusicalTimecode` (which numbers the first bar '1').
    private var durationInBars: String? {
        guard timeFieldMode == .bpm, let seconds = exportedSeconds else { return nil }
        let beats = seconds * viewModel.tempo / 60 * Double(viewModel.timeSigDenominator) / 4
        let bars = beats / Double(max(1, viewModel.timeSigNumerator))
        return String(format: bars < 10 ? L("export.duration.barsFine") : L("export.duration.bars"), bars)
    }

    /// Which buttons are alive, what is greyed, what a Cancel stops (@see ExportPanelButtons).
    private var buttons: ExportPanelButtons.Outputs {
        let q = viewModel.exportQueue
        let live: ExportPanelButtons.LiveRender
        if !isRendering { live = .none }
        else if (liveJob?.settings ?? liveBatch?.settings)?.renderInBackground == true { live = .background }
        else { live = .direct }
        return ExportPanelButtons.compute(.init(live: live, queueActive: q.isActive,
                                                queueHasRunning: q.hasRunning, queuePaused: q.paused,
                                                queueHasPending: q.hasPending,
                                                queueHasItems: !q.items.isEmpty, canRun: canRun))
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        let buttons = self.buttons
        let showsQueue = buttons.showsQueueColumn || pendingQueueReveal
        VStack(alignment: .leading, spacing: 14) {
            Text(L("export.panel.title"))
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, Self.margin)

            HStack(alignment: .top, spacing: 0) {
                leftColumn(buttons, showsQueue: showsQueue)
                    .frame(width: Self.leftWidth)
                if showsQueue {
                    ExportQueueColumn(viewModel: viewModel, width: rightWidth,
                                      maxHeight: maxColumnHeight,
                                      cancel: { cancelRender(buttons) })
                }
            }

            footer(buttons)
                .padding(.horizontal, Self.margin)
        }
        .padding(.vertical, Self.margin)
        .frame(width: Self.leftWidth + (showsQueue ? rightWidth : 0))
        // The sheet widens at once, with no animation: the freeze that follows takes the main thread,
        // and a window caught half-way would stay half-way for as long as it lasts.
        .animation(nil, value: showsQueue)
        .interactiveDismissDisabled(viewModel.directExportIsRunning)
        .onAppear(perform: syncTimeFields)
        .onChangeCompat(of: viewModel.loopRegion) { _, _ in syncTimeFields() }
        .onChangeCompat(of: liveJob?.isRunning) { _, _ in syncTimeFields() }
        // Changing unit does not touch the bounds: we show the same instants differently.
        .onChangeCompat(of: settings.timeFieldMode) { _, _ in syncTimeFields() }
        // The listening belongs to this panel: closing it stops the sound. The render, itself,
        // goes on — and the strip under the transport takes it over.
        .onDisappear { viewModel.exportAudition.stop() }
    }

    // MARK: - The left column

    /// The three cards, then the render. In a scroll view of a capped height: the regions picker can
    /// make the cards taller than the window.
    @ViewBuilder
    private func leftColumn(_ buttons: ExportPanelButtons.Outputs, showsQueue: Bool) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                // The settings go on being READ while a live render runs — one wants to see at what
                // rate this is being made — but not edited: they were handed to the engine at the
                // start, and a field answering the hand over a render it no longer describes would
                // be a lie. A queue element's render freezes nothing here.
                VStack(alignment: .leading, spacing: 16) {
                    CapsuleCard(title: L("export.card.export")) { exportCardContent }
                    CapsuleCard(title: L("export.card.format")) { formatCardContent }
                    CapsuleCard(title: L("export.card.destination")) { destinationCardContent }
                }
                .disabled(buttons.settingsLocked)
                .opacity(buttons.settingsLocked ? 0.5 : 1)

                // With the queue's column the render sits at ITS head; without, under the settings.
                if job != nil && !showsQueue {
                    ExportRenderView(viewModel: viewModel, cancel: { cancelRender(buttons) })
                        .padding(.horizontal, 2)
                }
            }
            .padding(.horizontal, Self.margin)
            // The capsules of the cards hang over their top edge: room for the first one.
            .padding(.top, 10)
            .padding(.bottom, 4)
            .onGeometryChangeCompat(for: CGFloat.self, of: { $0.size.height }) { columnContentHeight = $0 }
        }
        .frame(height: min(columnContentHeight, maxColumnHeight))
    }

    /// What the render's Cancel stops: the live render, or the queue's running element.
    private func cancelRender(_ buttons: ExportPanelButtons.Outputs) {
        switch buttons.cancelTarget {
        case .item:   _ = viewModel.cancelExportQueueCurrent()
        case .direct, .none: viewModel.cancelExport()
        }
    }

    // MARK: - The buttons

    @ViewBuilder
    private func footer(_ buttons: ExportPanelButtons.Outputs) -> some View {
        HStack(spacing: 10) {
            Text(estimatedSizeLabel)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            Spacer()

            // Closing does NOT cancel a render on a copy: it goes on and the strip takes it over. A DIRECT
            // one reads the live project: the window holds it until the end, or until Cancel (I-EXP-11).
            Button(L("common.close")) { viewModel.closeExportPanel() }
                .keyboardShortcut(.cancelAction)
                .disabled(viewModel.directExportIsRunning)

            Button(L("export.queue.add")) { addToQueue() }
                .disabled(!buttons.addEnabled)

            // ONE primary button: Return does nothing when Export is off (a queue at work).
            Button(L("export.panel.run")) { run() }
                .keyboardShortcut(.defaultAction)
                .disabled(!buttons.exportEnabled)
                .helpIf(buttons.exportHelp == .queueActive ? L("export.queue.runDisabled.help") : nil)
        }
    }

    /// The settings an export launched from the window takes: the file's name is not the one the
    /// window opened with, it is the template resolved at the instant the export STARTS.
    private var launchSettings: ExportSettings {
        var s = viewModel.exportSettings
        s.resolvesNameAtLaunch = true
        return s
    }

    /// Launches the render in front of the hand (direct, or on a copy: the setting's).
    private func run() {
        viewModel.runExport(launchSettings)
    }

    /// Freezes the project as it is and queues an export of it. The FIRST add makes room for the queue's
    /// column and lets the window's widening settle before the freeze (350 ms) — the freeze is a stretch
    /// of the main thread during which a half-drawn sheet would stay half-drawn.
    private func addToQueue() {
        let s = launchSettings
        let first = viewModel.exportQueue.items.isEmpty
        Task { @MainActor in
            if first {
                pendingQueueReveal = true
                try? await Task.compatSleep(.milliseconds(350))
            }
            let result = await viewModel.addToExportQueue(s, persistingPreferences: true)
            pendingQueueReveal = false
            // A refusal is told, as the API tells it; a "no" to the overwrite question is an answer.
            if case .failure(let refusal) = result, refusal != .overwriteDeclined, refusal != .missingDeclined {
                viewModel.exportAlert(refusal.title, refusal.info)
            }
        }
    }

    // MARK: - Card: Export (what is rendered)

    @ViewBuilder
    private var exportCardContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker(noLabel, selection: Binding(
                    get: { settings.rangeMode },
                    set: { mode in
                        // The view-model sets the range if needed and reframes the view: the panel
                        // has nothing left to do but redisplay the fields.
                        viewModel.setExportRangeMode(mode)
                        syncTimeFields()
                    })) {
                    ForEach(ExportSettings.TimeRangeMode.allCases) { mode in WithPerceptionTracking {
                        Text(mode.label).tag(mode)
                    } }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if settings.rangeMode == .inOut { timeFieldModePicker }
            }

            if regionsMode {
                ExportRegionPicker(viewModel: viewModel, settings: settings)
                if regionsCount > 0 {
                    Text(verbatim: Ln("export.regions.total", regionsCount, regionsCount, durationLabel))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            if settings.rangeMode == .inOut {
                HStack(spacing: 10) {
                    timeField("IN", text: $inText, field: .inPoint) { t in
                        viewModel.setExportInPoint(t)
                    }
                    timeField("OUT", text: $outText, field: .outPoint) { t in
                        viewModel.setExportOutPoint(t)
                    }
                    Spacer()
                }
            }

            // A regions export has no single span: a total over the ticked regions says it above.
            if !regionsMode {
                HStack(spacing: 6) {
                    Text(L("export.field.duration"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(durationLabel)
                        .font(.system(size: 11).monospacedDigit())
                    if let bars = durationInBars {
                        Text(verbatim: "(\(bars))")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    if range == nil {
                        Text(L("export.range.empty"))
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    /// The unit the bounds are typed in. The same labels as the transport bar's grid selector
    /// (Time / BPM), so that one recognises what one is choosing — but a separate setting:
    /// it changes nothing in the project's display.
    @ViewBuilder
    private var timeFieldModePicker: some View {
        Picker(noLabel, selection: Binding(
            get: { settings.timeFieldMode },
            set: { mode in
                viewModel.exportSettings.timeFieldMode = mode
                viewModel.persistExportTimeFieldMode(mode)
            })) {
            Text(L("transport.grid.time")).tag(GridMode.time)
            Text(L("transport.grid.bpm")).tag(GridMode.bpm)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 92)
        .controlSize(.small)
        .help(L("export.timeField.help"))
    }

    /// A bound field, in the current unit ('m:ss,cc' or 'bar:beat:tick'). Like the transport bar's
    /// BPM field: we commit on Return AND on losing focus, and redisplay the value the model kept
    /// (so, bounded) rather than what was typed.
    @ViewBuilder
    private func timeField(_ label: String,
                           text: Binding<String>,
                           field: Field,
                           commit: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(.secondary)
            TextField(noLabel, text: text)
                .frame(width: 84)
                .multilineTextAlignment(.trailing)
                .font(.system(size: 11).monospacedDigit())
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: field)
                .onSubmit {
                    if let t = parseTime(text.wrappedValue) { commit(t) }
                    syncTimeFields()
                }
                .onChangeCompat(of: focusedField) { _, now in
                    guard now != field else { return }
                    if let t = parseTime(text.wrappedValue) { commit(t) }
                    syncTimeFields()
                }
        }
    }

    /// Reading a bound in the current unit. The model itself knows only seconds: that is what
    /// allows switching unit without recomputing anything on the project's side.
    private func parseTime(_ text: String) -> Double? {
        timeFieldMode == .bpm
            ? MusicalTimecode.seconds(text, tempo: viewModel.tempo,
                                      beatsPerBar: viewModel.timeSigNumerator, beatUnit: viewModel.timeSigDenominator)
            : ExportTimecode.seconds(text)
    }

    private func formatTime(_ seconds: Double) -> String {
        timeFieldMode == .bpm
            ? MusicalTimecode.string(seconds, tempo: viewModel.tempo,
                                     beatsPerBar: viewModel.timeSigNumerator, beatUnit: viewModel.timeSigDenominator)
            : ExportTimecode.string(seconds)
    }

    private func syncTimeFields() {
        // Under a running live render the fields show the span being rendered, not the markers of
        // whichever tab is in front.
        let shown: ClosedRange<Double>? = (liveJob?.isRunning == true && settings.rangeMode == .inOut)
            ? liveJob?.renderedRange : viewModel.loopRegion
        guard let r = shown else { inText = ""; outText = ""; return }
        if focusedField != .inPoint  { inText  = formatTime(r.lowerBound) }
        if focusedField != .outPoint { outText = formatTime(r.upperBound) }
    }

    // MARK: - Card: Format

    @ViewBuilder
    private var formatCardContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker(noLabel, selection: Binding(
                    get: { settings.format },
                    set: { f in
                        viewModel.exportSettings.format = f
                        viewModel.exportSettings.clampToFormat()
                    })) {
                    ForEach(offeredFormats) { f in WithPerceptionTracking {
                        Text(f.label).tag(f)
                    } }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: offeredFormats.count > 3 ? 280 : 190)
                Text(formatCaption)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Spacer()
            }

            HStack(spacing: 12) {
                Picker(noLabel, selection: bound(\.sampleRate)) {
                    ForEach(settings.format.sampleRates, id: \.self) { hz in WithPerceptionTracking {
                        Text(ExportSettings.sampleRateLabel(hz)).tag(hz)
                    } }
                }
                .labelsHidden()
                .frame(width: 130)
                .help(L("audio.menu.sampleRate"))

                if settings.format.bitDepths.count > 1 {
                    // The 'Resolution' label has gone: the picker already says '16 bit' and
                    // '24 bit', and the explanation fits in the tooltip.
                    Picker(noLabel, selection: bound(\.bitDepth)) {
                        Text(L("export.bitDepth.16")).tag(16)
                        Text(L("export.bitDepth.24")).tag(24)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 140)
                }
                if settings.format.isIntegerPCM {
                    Toggle(isOn: bound(\.dithering)) {
                        Text(L("export.dithering"))
                            .font(.system(size: 11))
                    }
                    .toggleStyle(.checkbox)
                }
                Spacer()
            }

            if settings.format.isVideo {
                videoQualityRow
                videoFrameRow
            }
        }
    }

    // MARK: The picture of a video (I-VID-08, I-VID-12)

    @ViewBuilder
    private var videoQualityRow: some View {
        HStack(spacing: 12) {
            if settings.format == .mov {
                Picker(noLabel, selection: bound(\.video.proRes)) {
                    ForEach(VideoEncoding.ProRes.allCases) { Text(verbatim: $0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
            } else {
                Picker(noLabel, selection: bound(\.video.codec)) {
                    ForEach(VideoEncoding.Codec.allCases) { Text(verbatim: $0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 130)
                Picker(noLabel, selection: bound(\.video.quality)) {
                    Text(L("export.video.quality.light")).tag(VideoEncoding.Quality.light)
                    Text(L("export.video.quality.normal")).tag(VideoEncoding.Quality.normal)
                    Text(L("export.video.quality.high")).tag(VideoEncoding.Quality.high)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 190)
                .help(L("export.video.quality.help"))
            }
            Spacer()
        }
    }

    /// The frames of the files that will be written, with their lengths: one, or one per ticked region.
    private var videoFrames: [(frame: VideoExportFrame, seconds: Double)] {
        guard settings.format.isVideo, let source = viewModel.videoExportSource else { return [] }
        let spans: [ClosedRange<Double>]
        if regionsMode {
            if let b = liveBatch, b.isActive { spans = b.targets.map { $0.start...max($0.start, $0.end) } }
            else { spans = viewModel.selectedExportRegions.map { $0.start...max($0.start, $0.start + $0.duration) } }
        } else {
            spans = range.map { [$0] } ?? []
        }
        return spans.map { (source.frame(for: $0, choice: settings.videoFrame), $0.upperBound - $0.lowerBound) }
    }

    private static func sizeText(_ w: Int, _ h: Int) -> String { "\(w) × \(h)" }
    private static func rateText(_ fps: Double) -> String {
        L("export.video.rate", fps == fps.rounded() ? String(format: "%.0f", fps) : String(format: "%.3g", fps))
    }

    /// Size and rate: those of the first picture of the range, unless something else is asked for.
    @ViewBuilder
    private var videoFrameRow: some View {
        let first = regionsMode ? nil : viewModel.videoExportSource.flatMap { s in
            range.map { s.frame(for: $0, choice: .init()) }
        }
        let chosen = settings.videoFrame
        HStack(spacing: 12) {
            Picker(noLabel, selection: Binding<String>(
                get: {
                    if customVideoSize { return "other" }
                    guard let w = chosen.width, let h = chosen.height else { return "first" }
                    return VideoFrameChoice.sizes.first { $0.width == w && $0.height == h }?.tag ?? "other"
                },
                set: { tag in
                    customVideoSize = tag == "other"
                    if tag == "first" {
                        viewModel.exportSettings.videoFrame.width = nil
                        viewModel.exportSettings.videoFrame.height = nil
                    } else if tag == "other" {
                        viewModel.exportSettings.videoFrame.width = chosen.width ?? first?.width ?? 1920
                        viewModel.exportSettings.videoFrame.height = chosen.height ?? first?.height ?? 1080
                    } else if let s = VideoFrameChoice.sizes.first(where: { $0.tag == tag }) {
                        viewModel.exportSettings.videoFrame.width = s.width
                        viewModel.exportSettings.videoFrame.height = s.height
                    }
                })) {
                Text(first.map { L("export.video.size.firstPicture.value", Self.sizeText($0.width, $0.height)) }
                     ?? L("export.video.size.firstPicture")).tag("first")
                ForEach(VideoFrameChoice.sizes, id: \.tag) { Text(verbatim: Self.sizeText($0.width, $0.height)).tag($0.tag) }
                Text(L("export.video.size.other")).tag("other")
            }
            .labelsHidden()
            .frame(width: 210)
            .help(L("export.video.size.help"))

            if customVideoSize || (chosen.width.map { w in !VideoFrameChoice.sizes.contains { $0.width == w && $0.height == chosen.height } } ?? false) {
                HStack(spacing: 4) {
                    videoSideField(\.videoFrame.width, fallback: first?.width ?? 1920)
                    Text(verbatim: "×").foregroundStyle(.secondary)
                    videoSideField(\.videoFrame.height, fallback: first?.height ?? 1080)
                }
            }

            Picker(noLabel, selection: bound(\.videoFrame.fps)) {
                Text(first.map { L("export.video.size.firstPicture.value", Self.rateText($0.fps)) }
                     ?? L("export.video.size.firstPicture")).tag(Double?.none)
                ForEach(offeredRates, id: \.self) { Text(verbatim: Self.rateText($0)).tag(Double?.some($0)) }
            }
            .labelsHidden()
            .frame(width: 170)
            .help(L("export.video.rate.help"))
            Spacer(minLength: 0)
        }
    }

    /// The usual rates, and the one a script or an older project chose.
    private var offeredRates: [Double] {
        guard let f = settings.videoFrame.fps, !VideoFrameChoice.commonRates.contains(f) else { return VideoFrameChoice.commonRates }
        return (VideoFrameChoice.commonRates + [f]).sorted()
    }

    private func videoSideField(_ side: WritableKeyPath<ExportSettings, Int?>, fallback: Int) -> some View {
        TextField(noLabel, value: Binding(get: { settings[keyPath: side] ?? fallback },
                                          set: { viewModel.exportSettings[keyPath: side] = VideoFrameChoice.side($0) }),
                  format: .number.grouping(.never))
            .frame(width: 50)
            .multilineTextAlignment(.trailing)
            .font(.system(size: 11).monospacedDigit())
            .textFieldStyle(.roundedBorder)
    }

    /// The formats offered: a video only when the project holds a picture (or when it is already chosen).
    private var offeredFormats: [ExportSettings.FileFormat] {
        ExportSettings.FileFormat.allCases.filter {
            !$0.isVideo || viewModel.canExportVideo || settings.format == $0
        }
    }

    /// The small grey line next to the format picker.
    private var formatCaption: String {
        switch settings.format {
        case .wav:  return L("export.format.pcmStereo")
        case .flac: return L("export.format.flacStereo")
        case .mp3:  return L("export.format.mp3Stereo", ExportSettings.mp3BitrateKbps)
        case .mp4:  return L("export.format.mp4", settings.video.codec.label)
        case .mov:  return L("export.format.mov", settings.video.proRes.label)
        }
    }

    // MARK: - Card: Name and destination

    /// The export folder, the home directory shown as `~`.
    private var shownFolderPath: String {
        settings.folder.path.replacingOccurrences(
            of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
    }

    @ViewBuilder
    private var destinationCardContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text(L("export.field.folder"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 78, alignment: .leading)
                // A path never asks for its own length: min/ideal 0 and a lowered priority, so a
                // long folder cannot widen the sheet — it is cut from the head instead.
                Text(verbatim: shownFolderPath)
                    .font(.system(size: 10).monospacedDigit())
                    .lineLimit(1)
                    .truncationMode(.head)
                    .foregroundStyle(.primary)
                    .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(-1)
                    .help(shownFolderPath)
                Button(L("common.choose")) { viewModel.chooseExportFolder() }
                    .controlSize(.small)
                    .fixedSize()
            }

            templateEditor

            // Direct or in the background: a bare checkbox, no explanatory sentence. @see OBJEngineCore
            Toggle(isOn: bound(\.renderInBackground)) {
                Text(L("export.renderInBackground"))
                    .font(.system(size: 11))
            }
            .toggleStyle(.checkbox)
        }
    }

    // MARK: - The name template

    /// The template the field edits: the regions' while the scope is Regions, the single file's
    /// otherwise. Canonical keys, as stored.
    private var templateText: String {
        regionsMode ? settings.regionsNameTemplate : settings.projectNameTemplate
    }

    private func setTemplate(_ canonical: String) {
        if regionsMode { viewModel.exportSettings.regionsNameTemplate = canonical }
        else { viewModel.exportSettings.projectNameTemplate = canonical }
    }

    /// What the template gives NOW: the line to show, the `{keys}` that name nothing, and — for a
    /// single file — its URL, which the "already exists" warning is computed on (so it answers for
    /// the name that WILL be written, not for a name field that no longer exists).
    private var templatePreview: (line: String?, unknown: [String], url: URL?) {
        let ext = settings.format.fileExtension
        if regionsMode {
            let template = settings.regionsNameTemplate
            let unknown = ExportNameTemplate.unknownKeys(template)
            let ticked = viewModel.selectedExportRegions
            guard let first = ticked.first else { return (nil, unknown, nil) }
            let names = viewModel.exportRegionFileNames(template: template, settings: settings)
            var line = L("export.template.preview", (names[first.id]?.base ?? "") + "." + ext)
            if ticked.count > 1 { line += " (+\(ticked.count - 1))" }
            return (line, unknown, nil)
        }
        let p = ExportTemplateEditing.preview(template: settings.projectNameTemplate,
                                              context: viewModel.exportNameContext(for: settings),
                                              fallback: L("export.defaultName"))
        let url = settings.folder.appendingPathComponent(p.name).appendingPathExtension(ext)
        return (L("export.template.preview", p.name + "." + ext), p.unknownKeys, url)
    }

    /// The template field, its chips, the preview of the name and what is wrong with it.
    @ViewBuilder
    private var templateEditor: some View {
        let preview = templatePreview
        // Under the label's column: the rows below the field line up with the field itself.
        let indent: CGFloat = 90
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(L("export.field.template"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 78, alignment: .leading)
                ExportTemplateField(canonical: templateText, invalid: !preview.unknown.isEmpty,
                                    controller: templateController, onChange: setTemplate)
                    .frame(height: 22)
                Text(verbatim: ".\(settings.format.fileExtension)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if !preview.unknown.isEmpty {
                Text(verbatim: L("export.template.unknownKeys",
                                 preview.unknown.map { "{\($0)}" }.joined(separator: " ")))
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .padding(.leading, indent)
            }

            // The keys, one click each: typed where the caret was. `{region}` and `{n:02}` mean
            // something only in the Regions scope.
            HStack(spacing: 4) {
                ForEach(ExportTemplateEditing.chipKeys(regionsScope: regionsMode), id: \.rawValue) { key in
                    Button { templateController.insert(key.label) } label: {
                        Text(verbatim: key.label)
                            .font(.system(size: 10).monospacedDigit())
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                            .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help(L("export.template.chip.help", key.label))
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, indent)

            if let line = preview.line {
                Text(verbatim: line)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.leading, indent)
                    .help(line)
            }

            if regionsMode {
                // The file names come from the regions; the picker shows each one.
                Text(L("export.regions.destination.note", settings.format.fileExtension))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, indent)
            } else if let url = preview.url, FileManager.default.fileExists(atPath: url.path) {
                Label(L("export.file.exists"), systemImage: "exclamationmark.triangle")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .padding(.leading, indent)
            }
        }
    }

    /// The file's approximate size: useful for an MP3 as for a 96 kHz/24-bit WAV, where the order
    /// of magnitude surprises. A constant bitrate on the MP3 side, exact arithmetic on the PCM side.
    private var estimatedSizeLabel: String {
        // The prefix is carried by the label itself: the line stays empty when the range is.
        guard let seconds = exportedSeconds else { return "" }
        let bytes: Double = settings.format.isVideo
            ? videoFrames.reduce(0) {
                $0 + settings.video.estimatedBytes(inMovie: settings.format == .mov, width: $1.frame.width, height: $1.frame.height,
                                                   fps: $1.frame.fps, sampleRate: settings.sampleRate, seconds: $1.seconds) }
            : settings.format == .mp3
            ? seconds * Double(ExportSettings.mp3BitrateKbps) * 1000 / 8
            : seconds * settings.sampleRate * Double(settings.bitDepth) / 8 * 2
        let mo = bytes / (1024 * 1024)
        let size = mo >= 1000 ? L("export.size.gigabytes", mo / 1024) : mo < 1 ? L("export.size.kilobytes", Int(bytes / 1024))
                          : L("export.size.megabytes", mo)
        // A FLAC is compressed without loss: its size depends on the material, the PCM figure is
        // only the ceiling (a mix typically lands well under it) — said as such.
        return L(settings.format == .flac ? "export.size.estimatedMax" : "export.size.estimated", size)
    }
}
