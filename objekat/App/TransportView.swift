import SwiftUI
import AppKit
import Combine
import Perception

struct TransportView: View {
    @Binding var isPlaying: Bool
    /// A READER, not a value: the playhead moves 20 times a second, and a value here would make
    /// every tick rebuild this bar AND its parent (@see PlayheadTimeText, ContentView).
    /// It reads the DISPLAYED position — the playhead while playing or paused, the cursor while
    /// stopped (@see ObjekatSession.displayedPosition) — so a click answers here at once.
    let displayedPosition: () -> Double
    let totalDuration: Double
    @Perception.Bindable var viewModel: EditViewModel
    let onPlay: () -> Void
    let onStop: () -> Void
    let onRecord: () -> Void

    private let timeSigOptions = EditViewModel.commonTimeSignatures

    @State private var bpmText: String = "120"
    @FocusState private var bpmFocused: Bool
    /// Fallback for ⌘↑/⌘↓ (±10) while the field editor holds first responder: macOS binds Cmd+Up/Down
    /// to "move to beginning/end of document" in a text view, which can eat the event before
    /// SwiftUI's `onKeyPress` ever sees it. Active only while `bpmFocused`, and only for that
    /// exact combination — plain (±1) and ⇧ (±0.1) arrows are left to `onKeyPress` below.
    @State private var bpmCommandArrowMonitor: Any?

    /// How much the bar gives up to fit a narrow window (@see ToolbarDensity). Changed ONLY by
    /// `reconcileDensity`, one level per geometry change, from what the bar measures of itself.
    @State private var density: ToolbarDensity = .full
    /// What each level was measured to need. A reference on purpose: it is written on every layout
    /// that changes the bar's content, and nothing on screen reads it — an observed value would
    /// invalidate the bar for a number only the next measurement looks at.
    @State private var densityMemo = ToolbarDensityMemo()
    /// The bar's own coordinate space, in which the Spacer's two edges are read (@see densityProbe).
    /// `nonisolated`: read inside `onGeometryChange`'s `@Sendable` closure.
    private nonisolated static let barSpace = "transportBar"

    private func commitBPM() {
        if let v = TempoText.parse(bpmText) {
            // applyTempo: clamps, rounds, pushes the undo and marks the project as modified.
            viewModel.applyTempo(v)
        }
        bpmText = TempoText.display(viewModel.tempo)
    }

    private func nudgeTempo(by delta: Double) {
        viewModel.applyTempo(TempoText.rounded(viewModel.tempo + delta))
        bpmText = TempoText.display(viewModel.tempo)
    }

    private static let bpmFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    private static let bpmCharWidth: CGFloat = ("0" as NSString).size(withAttributes: [.font: bpmFont]).width

    /// Width follows the content: `decimals` up to 4 places can widen the field well past the
    /// old fixed 26 pt, and a bare "120" should not carry that room permanently.
    private func bpmFieldWidth(for text: String) -> CGFloat {
        let chars = max(2, text.count)
        return CGFloat(chars) * Self.bpmCharWidth + 8
    }

    private func installBpmCommandArrowMonitorIfNeeded() {
        guard bpmCommandArrowMonitor == nil else { return }
        // The field's own window, read now (the hand has just focused it): a ⌘↑ typed in a plugin window in
        // front belongs to the plugin, even while this field keeps its focus behind it.
        let home = NSApp.keyWindow
        bpmCommandArrowMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard bpmFocused, event.window === home, event.modifierFlags.contains(.command),
                  event.keyCode == 125 || event.keyCode == 126 else { return event }
            nudgeTempo(by: event.keyCode == 126 ? 10 : -10)
            return nil
        }
    }

    private func removeBpmCommandArrowMonitor() {
        if let m = bpmCommandArrowMonitor { NSEvent.removeMonitor(m); bpmCommandArrowMonitor = nil }
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        HStack(spacing: 12) {
            // The 'audio settings' icon (device + sample rate + buffer) lives on the RIGHT of the
            // toolbar (after the Spacer, further down). The status label 'audio device —
            // 44.1k — 512' shows in the window's TITLE bar instead (see AudioTitleBar).

            Button {
                if isPlaying { onStop() } else { onPlay() }
            } label: {
                Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                    .frame(width: 16)
            }
            .buttonStyle(.bordered)
            .help(L("shortcut.transport.playStop"))

            // Record: live when a zone is armed AND the project has a folder for the takes. Pressed while
            // stopped it plays and records from the caret; while playing, it punches in; while recording
            // it stops (the take ends where the button was pressed again).
            Button {
                onRecord()
            } label: {
                Image(systemName: viewModel.isRecording ? "stop.circle.fill" : "circle.fill")
                    .frame(width: 16)
                    .foregroundStyle(viewModel.canRecord || viewModel.isRecording ? RecordZoneIcon.red : Color.primary)
            }
            .buttonStyle(.bordered)
            .disabled(!viewModel.canRecord && !viewModel.isRecording)
            .help(viewModel.isRecording ? L("transport.record.stop.help")
                  : viewModel.canRecord ? L("transport.record.help")
                  : viewModel.armedRecordZones.isEmpty ? L("transport.record.help.noArm")
                  : L("transport.record.help.noProject"))

            Button {
                viewModel.toggleLoopMode()
            } label: {
                Image(systemName: "repeat")
                    .frame(width: 16)
                    .foregroundStyle(viewModel.loopModeEnabled ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.bordered)
            .help(L("transport.loop.help"))
            .overlay(
                viewModel.loopModeEnabled
                    ? RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor.opacity(0.7), lineWidth: 1)
                    : nil
            )

            PlayheadTimeText(position: displayedPosition, format: Self.formatPosition)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                // Its own width past 9:59 (a minute digit more), the old one as a floor so the
                // bar does not breathe below it.
                .fixedSize()
                .frame(minWidth: 52, alignment: .leading)

            // The total is the first thing of substance to go (level 3): the playhead's own time
            // beside it is what one reads while working, the length of the project one can see.
            if density < .noTotalTime {
                Text(verbatim: "/ \(formatPosition(totalDuration))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .fixedSize()
                    .frame(minWidth: 60, alignment: .leading)
            }

            Divider().frame(height: 20)

            // Grid mode + Snap
            Toggle(isOn: $viewModel.snapEnabled) {
                // ⌘ held inverts the snap for as long as it is down (`effectiveSnapEnabled`): the
                // small command glyph beside the word is that hint. No explicit colour — it takes
                // the label's own, so it follows the button's on/off look — only a lowered opacity
                // to stay discreet. Constant, so the button never changes size.
                HStack(spacing: 3) {
                    Text(L("transport.snap"))
                    Image(systemName: "command")
                        .font(.system(size: 9, weight: .semibold))
                        .opacity(0.55)
                        .accessibilityHidden(true)
                }
            }
                .toggleStyle(.button)
                .font(.system(size: 10, weight: .medium))
                .controlSize(.small)
                .help(L("transport.snap.help"))
                // Never truncated: a button-style Toggle can shrink, and it would give way ALONGSIDE
                // the Spacer that measures the bar's density — the label would read '…' before the
                // first level fired, and the gauge would read the window's width instead of the
                // content's (@see densityProbe).
                .fixedSize()

            // Time lock, beside the snap: the other switch on how a move travels in time. A
            // padlock and no word, the same button style (@see EditViewModel.timeLocked).
            Toggle(isOn: $viewModel.timeLocked) {
                Image(systemName: viewModel.timeLocked ? "lock.fill" : "lock.open")
                    .font(.system(size: 10, weight: .medium))
                    .frame(width: 12)
            }
                .toggleStyle(.button)
                .controlSize(.small)
                .help(L("transport.timeLock.help"))
                .fixedSize()

            Picker(noLabel, selection: $viewModel.gridMode) {
                Text(L("transport.grid.time")).tag(GridMode.time)
                Text(L("transport.grid.bpm")).tag(GridMode.bpm)
            }
            .pickerStyle(.segmented)
            .frame(width: 74)
            .controlSize(.small)
            .help(L("transport.grid.help"))

            // An arrow meaning 'the Time/BPM switch above labels this value' (replacing the old
            // separator plus 'BPM' label): the segmented picker on the left acts as the label.
            Image(systemName: "arrow.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
                // Brings the arrow closer to its neighbours: the HStack imposes 12 pt on each side,
                // and -6 pt brings each gap back to 6 pt (half).
                .padding(.horizontal, -6)

            // Tempo
            HStack(spacing: 3) {
                if viewModel.tempoMap.constantBPM == nil {
                    TempoUnderHeadText(viewModel: viewModel, position: displayedPosition)
                        .overlay(TempoScrubArea(viewModel: viewModel, isTyping: false, readsOnly: true) {})
                        .help(L("transport.tempo.curve.help"))
                } else {
                TextField(noLabel, text: $bpmText)
                    .frame(width: bpmFieldWidth(for: bpmText))
                    .multilineTextAlignment(.trailing)
                    .font(.system(size: 11).monospacedDigit())
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 4)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    .focused($bpmFocused)
                    .overlay(TempoScrubArea(viewModel: viewModel, isTyping: bpmFocused) { bpmFocused = true })
                    .help(L("transport.tempo.help"))
                    .onSubmit {
                        commitBPM()
                        bpmFocused = false
                    }
                    .onChangeCompat(of: bpmFocused) { _, focused in
                        if !focused {
                            commitBPM()
                            removeBpmCommandArrowMonitor()
                        } else {
                            bpmText = TempoText.display(viewModel.tempo)
                            installBpmCommandArrowMonitorIfNeeded()
                        }
                    }
                    // The field follows the model EVEN when it has focus: at launch, AppKit gives first
                    // responder to the window's first text field (this one), and the old `if !bpmFocused`
                    // guard then froze '120'; on opening a project, losing focus committed that 120 over
                    // the saved tempo.
                    .onChangeCompat(of: viewModel.tempo) { _, newTempo in
                        bpmText = TempoText.display(newTempo)
                    }
                    .onAppear { bpmText = TempoText.display(viewModel.tempo) }
                    .onDisappear { removeBpmCommandArrowMonitor() }
                    .onKeyPressCompat(keys: [.upArrow, .downArrow], focused: bpmFocused) { press in
                        let step: Double = press.modifiers.contains(.command) ? 10
                            : press.modifiers.contains(.shift) ? FineAdjust.step(1, fine: true)
                            : 1
                        nudgeTempo(by: press.key == .upArrow ? step : -step)
                        return .handled
                    }
                }
            }

            // Time signature
            Menu {
                ForEach(timeSigOptions, id: \.self) { sig in
                    Button(sig) {
                        let parts = sig.split(separator: "/")
                        if parts.count == 2, let n = Int(parts[0]), let d = Int(parts[1]) {
                            viewModel.applyTimeSigAtCursor(numerator: n, denominator: d)
                        }
                    }
                }
            } label: {
                SignatureAtCursorText(viewModel: viewModel)
                    .font(.system(size: 11).monospacedDigit())
                    .frame(width: 28)
            }
            .menuStyle(.borderlessButton)
            .frame(width: 36)
            .help(L("transport.signature.help"))

            Divider().frame(height: 20)

            ToolPickerButtons(viewModel: viewModel, initialsOnly: density >= .toolInitials)

            ZoomDragHandles(viewModel: viewModel, waveformIconOnly: density >= .waveformIconOnly)

            Divider().frame(height: 20)

            // Stem mixer (INC 1 VU + INC 2 FX): one strip per bus (Main + stems), each with a live
            // VU and an FX chain popover (the signal view). layoutPriority so that the strips keep
            // their natural width (otherwise the greedy Picker squeezes and truncates them).
            // Compact at the last level only: a number and a VU per strip, in a scroll view that
            // takes at most its natural width and gives way below it — which is what guarantees the
            // bar fits at that level whatever the stem count.
            StemStripsToolbarView(viewModel: viewModel, label: density.stemLabel)
                .layoutPriority(1)

            densityProbe

            // Audio settings (device / sample rate / buffer): an icon at the far RIGHT of the
            // toolbar. The menu is rebuilt every time it opens → devices plugged in while running
            // appear (see AudioSettingsMenu).
            AudioSettingsMenu(viewModel: viewModel)
        }
        .coordinateSpace(name: Self.barSpace)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: Density — the bar gives way to a narrow window
    //
    // The Spacer IS the gauge. Its minimum length is ZERO so that it is always the first thing to
    // give way: while it is wider than nothing, everything left of it sits at its natural width,
    // so its left edge is exactly what the current level NEEDS (recorded, @see
    // ToolbarDensityMemo); once it has shrunk to nothing, the bar is out of room at this level.
    // Its right edge says what is AVAILABLE to the left part whatever the level — the audio menu
    // and the padding on its right never change with the level, so they cancel out of every
    // comparison, and both numbers come from ONE measurement, never two read at different moments.
    //
    // Why not breakpoints: what the bar needs depends on the project (how many stems, their names,
    // the tempo's digits) and on the language, so any fixed width is wrong somewhere. And why not
    // `.fixedSize()` on the left part to read its natural width: the window is sized
    // `.contentMinSize`, so a fixed-size bar would become the WINDOW's minimum width — it could
    // never be narrowed enough to ask for the next level at all.
    //
    // The measurement is STAMPED with the level the body was built at (`stamp`, a copy taken here
    // rather than read from the state inside the closure, which would read the NEW level): right
    // after a level change, a measurement of the previous layout must not decide a second step.
    private var densityProbe: some View {
        let stamp = density
        // NOT a `Spacer`: wrapped in a modifier it is no longer a direct child of the HStack, loses
        // the stack's axis, and becomes flexible VERTICALLY too — the bar grew to ~200 pt tall. A
        // clear view flexible in width only is the same gauge with no second axis.
        return Color.clear
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: 0)
            .onGeometryChangeCompat(for: ToolbarDensityProbe.self, of: { proxy in
                let frame = proxy.frame(in: .named(Self.barSpace))
                return ToolbarDensityProbe(minX: frame.minX, maxX: frame.maxX, level: stamp)
            }, action: { probe in
                reconcileDensity(with: probe)
            })
    }

    /// One level at most per measurement; the next one arrives with the next layout, stamped.
    /// No animation: the controls changing width must not be tweened while the bar measures them.
    private func reconcileDensity(with probe: ToolbarDensityProbe) {
        guard probe.level == density,
              let next = densityMemo.nextLevel(from: density, probe: probe) else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { density = next }
    }

    private func formatPosition(_ seconds: Double) -> String { Self.formatPosition(seconds) }

    static func formatPosition(_ seconds: Double) -> String {
        let m = Int(seconds) / 60
        let s = Int(seconds) % 60
        let cs = Int((seconds.truncatingRemainder(dividingBy: 1)) * 100)
        return String(format: "%d:%02d.%02d", m, s, cs)
    }
}

/// The playhead's time, the only thing in the bar that reads it: each tick redraws this text and
/// nothing else. The same holds for the cursor while stopped — the reader is called HERE, inside
/// this body, so it is this body's observation tracking that records `cursorPosition` and a click
/// invalidates these few characters rather than the bar.
private struct PlayheadTimeText: View {
    let position: () -> Double
    let format: (Double) -> String
    var body: some View { WithPerceptionTracking { Text(verbatim: format(position())) } }
}

/// The tempo where the playhead is, or the cursor while stopped (I-TMP-01): greyed, it is set in its band. Reads the head by
/// itself, like the time.
private struct TempoUnderHeadText: View {
    let viewModel: EditViewModel
    let position: () -> Double
    var body: some View {
        WithPerceptionTracking {
            Text(verbatim: TempoText.display((viewModel.projectFrame.bpm(at: position()) * 10).rounded() / 10))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(minWidth: 40, alignment: .trailing)
                .padding(.horizontal, 4)
        }
    }
}

/// The signature that holds at the cursor (I-TMP-05).
private struct SignatureAtCursorText: View {
    let viewModel: EditViewModel
    var body: some View {
        WithPerceptionTracking {
            let sig = viewModel.tempoMap.signature(atBeat: viewModel.projectFrame.beat(at: viewModel.cursorPosition))
            Text(verbatim: "\(sig.numerator)/\(sig.denominator)")
        }
    }
}

private enum ZoomHandleAxis { case horizontal, vertical }

private struct LockedDragSurface: NSViewRepresentable {
    var axis: ZoomHandleAxis
    var cursor: NSCursor
    var onBegin: () -> Void
    var onDrag: (Double, Double) -> Void
    var onEnd: () -> Void
    var onScroll: ((Double) -> Void)? = nil
    var onDoubleClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> NSView {
        let v = HandleView()
        v.axis = axis
        v.cursor = cursor
        v.onBegin = onBegin
        v.onDrag = onDrag
        v.onEnd = onEnd
        v.onScroll = onScroll
        v.onDoubleClick = onDoubleClick
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let v = nsView as? HandleView else { return }
        v.axis = axis
        v.cursor = cursor
        v.onBegin = onBegin
        v.onDrag = onDrag
        v.onEnd = onEnd
        v.onScroll = onScroll
        v.onDoubleClick = onDoubleClick
    }

    final class HandleView: NSView {
        var axis: ZoomHandleAxis = .horizontal
        var cursor: NSCursor = .arrow
        var onBegin: (() -> Void)?
        var onDrag: ((Double, Double) -> Void)?
        var onEnd: (() -> Void)?
        var onScroll: ((Double) -> Void)?
        var onDoubleClick: (() -> Void)?
        private var accDX: Double = 0
        private var accDY: Double = 0
        private var lockOrigin: CGPoint = .zero
        private var dragging = false

        override func resetCursorRects() {
            discardCursorRects()
            addCursorRect(bounds, cursor: cursor)
        }

        override func mouseDown(with event: NSEvent) {
            // A double click = reset (e.g. waveform zoom → 0 dB), not a drag.
            if event.clickCount == 2, let onDoubleClick {
                onDoubleClick()
                return
            }
            onBegin?()
            accDX = 0; accDY = 0
            let global = NSEvent.mouseLocation
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            lockOrigin = CGPoint(x: global.x, y: primaryHeight - global.y)
            NSCursor.hide()
            CGAssociateMouseAndMouseCursorPosition(0)
            dragging = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard dragging else { return }
            accDX += Double(event.deltaX)
            accDY += Double(event.deltaY)
            onDrag?(accDX, accDY)
        }

        override func mouseUp(with event: NSEvent) {
            endDrag()
        }

        override func scrollWheel(with event: NSEvent) {
            guard let onScroll else { return }
            // BOTH handles answer to the VERTICAL wheel only (the horizontal handle used to read the sideways
            // delta): with ⇧ no longer a zoom modifier, a sideways scroll over a zoom handle is the
            // timeline's, not a zoom.
            let delta = event.scrollingDeltaY
            guard delta != 0 else { return }
            onScroll(Double(delta))
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { endDrag() }
        }

        private func endDrag() {
            guard dragging else { return }
            dragging = false
            CGAssociateMouseAndMouseCursorPosition(1)
            CGWarpMouseCursorPosition(lockOrigin)
            NSCursor.unhide()
            onEnd?()
        }
    }
}

private struct ZoomDragHandles: View {
    @Perception.Bindable var viewModel: EditViewModel
    /// Level 2 of the bar's density: the waveform pill drops its dB value and takes the width of
    /// its two neighbours. The value stays one drag away — and the waveform itself shows it.
    let waveformIconOnly: Bool

    private let minPPS: Double = EditViewModel.minPixelsPerSecond   // the real floor is the timeline's own minZoom
    private let maxPPS: Double = 200000
    private let minBlockH: Double = 16
    private let maxBlockH: Double = 10000  // the real clamp happens in TimelineView through a dynamic maxBlockHeight
    private let minWaveformDB: Double = 0
    private let maxWaveformDB: Double = 24

    @State private var basePPS: Double = 100
    @State private var baseBlockH: Double = 36
    @State private var baseWaveformDB: Double = 0
    @State private var waveformDBAccum: Double = 0   // scroll accumulation → 1 dB steps

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        HStack(spacing: 2) {
            handle(icon: "arrow.left.and.right",
                   axis: .horizontal,
                   help: L("transport.zoom.horizontal"),
                   onBegin: {
                       basePPS = viewModel.pixelsPerSecond
                       viewModel.beginHorizontalZoomDrag?()
                   },
                   onDrag: { dx, _ in
                       let mult = exp(dx * 0.006)
                       let target = clamp(basePPS * mult, minPPS, maxPPS)
                       if let f = viewModel.applyHorizontalZoom { f(target) }
                       else { viewModel.pixelsPerSecond = target }
                   },
                   onEnd: { viewModel.endHorizontalZoomDrag?() },
                   onScroll: { delta in
                       let mult = exp(delta * 0.01)
                       let target = clamp(viewModel.pixelsPerSecond * mult, minPPS, maxPPS)
                       if let f = viewModel.applyHorizontalZoom { f(target) }
                       else { viewModel.pixelsPerSecond = target }
                   })

            handle(icon: "arrow.up.and.down",
                   axis: .vertical,
                   help: L("transport.zoom.vertical"),
                   onBegin: {
                       baseBlockH = viewModel.blockHeight
                       viewModel.beginVerticalZoomDrag?()
                   },
                   onDrag: { _, dy in
                       let mult = exp(-dy * 0.008)
                       let target = clamp(baseBlockH * mult, minBlockH, maxBlockH)
                       if let f = viewModel.applyVerticalZoom { f(target) }
                       else { viewModel.blockHeight = target }
                   },
                   onEnd: { viewModel.endVerticalZoomDrag?() },
                   onScroll: { delta in
                       let mult = exp(delta * 0.012)
                       let target = clamp(viewModel.blockHeight * mult, minBlockH, maxBlockH)
                       if let f = viewModel.applyVerticalZoom { f(target) }
                       else { viewModel.blockHeight = target }
                   })

            waveformHandle
        }
    }

    // MARK: The waveform pill — icon plus dB value in a single frame (one control).
    // Drag/scroll = waveform zoom (clamped to whole dB); double click = reset to 0 dB.
    // Icon only when the bar is short of room (@see ToolbarDensity.waveformIconOnly), 22 pt wide
    // like the two handles beside it.
    private var waveformHandle: some View {
        ZStack {
            HStack(spacing: 4) {
                Image(systemName: "waveform")
                    .font(.system(size: 11, weight: .medium))
                if !waveformIconOnly {
                    Text(verbatim: "\(Int(viewModel.waveformDisplayDB)) dB")
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, waveformIconOnly ? 0 : 6)

            LockedDragSurface(
                axis: .vertical,
                cursor: .resizeUpDown,
                onBegin: { baseWaveformDB = viewModel.waveformDisplayDB },
                onDrag: { _, dy in
                    viewModel.waveformDisplayDB = clamp((baseWaveformDB - dy * 0.15).rounded(),
                                                        minWaveformDB, maxWaveformDB)
                },
                onEnd: {},
                onScroll: { delta in
                    waveformDBAccum -= delta * 0.1
                    let steps = waveformDBAccum.rounded(.towardZero)
                    guard steps != 0 else { return }
                    waveformDBAccum -= steps
                    viewModel.waveformDisplayDB = clamp(viewModel.waveformDisplayDB + steps,
                                                        minWaveformDB, maxWaveformDB)
                },
                onDoubleClick: { viewModel.waveformDisplayDB = 0; waveformDBAccum = 0 }
            )
        }
        .frame(width: waveformIconOnly ? 22 : 62, height: 18)
        .background(Color.secondary.opacity(0.08))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.25), lineWidth: 0.5))
        .cornerRadius(4)
        .help(L("transport.zoom.waveform"))
    }

    @ViewBuilder
    private func handle(icon: String,
                        axis: ZoomHandleAxis,
                        help: String,
                        onBegin: @escaping () -> Void,
                        onDrag: @escaping (Double, Double) -> Void,
                        onEnd: @escaping () -> Void,
                        onScroll: ((Double) -> Void)? = nil) -> some View {
        ZStack {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            LockedDragSurface(
                axis: axis,
                cursor: axis == .horizontal ? .resizeLeftRight : .resizeUpDown,
                onBegin: onBegin,
                onDrag: onDrag,
                onEnd: onEnd,
                onScroll: onScroll
            )
        }
        .frame(width: 22, height: 18)
        .background(Color.secondary.opacity(0.08))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.25), lineWidth: 0.5))
        .cornerRadius(4)
        .help(help)
    }

    private func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        min(max(v, lo), hi)
    }
}

private struct ToolPickerButtons: View {
    @Perception.Bindable var viewModel: EditViewModel
    /// Level 1 of the bar's density: each button keeps only its bold initial — which IS the tool's
    /// key, so what is left is still the thing one presses. The Solo button follows: it sits in the
    /// same row and reads as one of them. The tooltips keep naming the tools in full.
    let initialsOnly: Bool

    private struct ToolItem {
        let key: String
        /// The label is carried by the button — the tool's name, not its key. Its FIRST LETTER
        /// is the tool's key, and that is why it is bold: the letter reads inside the name, and
        /// the name no longer has to repeat it. An invariant to keep when adding a tool.
        let label: String
        let tool: ActiveTool
        let help: String
    }

    // The bar's order: the four tools that set things, then the cut.
    private let items: [ToolItem] = [
        ToolItem(key: "E", label: "Edit", tool: .toolSelection, help: L("tool.edit.help")),
        ToolItem(key: "V", label: "Vol.", tool: .toolVolume,    help: L("tool.volume.help")),
        ToolItem(key: "P", label: "Pan",  tool: .toolPan,       help: L("tool.pan.help")),
        ToolItem(key: "A", label: "Aux",  tool: .toolAux,       help: L("tool.aux.help")),
        ToolItem(key: "F", label: "FX",   tool: .toolFX,        help: L("tool.fx.help")),
        ToolItem(key: "C", label: "Cut",  tool: .toolCut,       help: L("tool.cut.help")),
    ]

    /// The button's label: the initial in bold (= the key), the rest in semibold — or the
    /// initial alone when the bar is short of room. `Text(String)` and not a literal: the name is
    /// not a translation key (@see the catalogue trap in CLAUDE.md).
    private static func toolLabel(_ label: String, initialOnly: Bool) -> Text {
        let initial = Text(String(label.prefix(1))).font(.system(size: 10, weight: .bold))
        if initialOnly { return initial }
        return initial + Text(String(label.dropFirst())).font(.system(size: 10, weight: .medium))
    }

    private static func extensionLabel(_ tool: ExtensionToolItem, initialOnly: Bool) -> Text {
        if let letter = tool.letter, tool.title.lowercased().first == letter {
            return toolLabel(tool.title, initialOnly: initialOnly)
        }
        return Text(verbatim: initialOnly ? String(tool.title.prefix(1)) : tool.title).font(.system(size: 10, weight: .medium))
    }

    /// A button's narrowest: a finger's width in initials mode, where a letter alone would leave
    /// a target of some 19 pt.
    private var minButtonWidth: CGFloat { initialsOnly ? 26 : 18 }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.key) { item in WithPerceptionTracking {
                let isActive = viewModel.activeTool == item.tool
                Button {
                    viewModel.activeTool = item.tool
                    viewModel.isToolPermanent = true
                    viewModel.heldToolKeyCode = nil
                } label: {
                    Self.toolLabel(item.label, initialOnly: initialsOnly)
                        .fixedSize()
                        .padding(.horizontal, 6)
                        .frame(minWidth: minButtonWidth, minHeight: 18, maxHeight: 18)
                        // Rigid: a tool button is a touch target, and the bar gives a density level
                        // up rather than squeeze one (@see ToolbarDensityProbe.reserve).
                        .fixedSize(horizontal: true, vertical: false)
                        .background(isActive ? Color.accentColor.opacity(0.25) : Color.clear)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(isActive ? Color.accentColor : Color.clear, lineWidth: 1)
                        )
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .help(item.help)
            } }

            // The tools of the extensions (@see EditViewModel+ExtensionParts), greyed when theirs is not there. Same button; the
            // initial is bold only when it is the key.
            ForEach(viewModel.extensionTools) { tool in WithPerceptionTracking {
                let isActive = viewModel.activeTool == .toolExtension(tool.folder)
                Button { viewModel.armExtensionTool(tool.folder) } label: {
                    Self.extensionLabel(tool, initialOnly: initialsOnly)
                        .fixedSize()
                        .padding(.horizontal, 6)
                        .frame(minWidth: minButtonWidth, minHeight: 18, maxHeight: 18)
                        .fixedSize(horizontal: true, vertical: false)
                        .background(isActive ? Color.accentColor.opacity(0.25) : Color.clear)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(isActive ? Color.accentColor : Color.clear, lineWidth: 1)
                        )
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .disabled(tool.reason != nil)
                .opacity(tool.reason == nil ? 1 : 0.4)
                .help(tool.help)
            } }

            // Solo: NOT an `ActiveTool`, but the same button, in the same place. The 'click =
            // listen' mode lives on `soloKeyHeld`, which the keyboard arms with a HELD 's'; the
            // button, for its part, locks it until the next click on it, for anyone without a free
            // hand. The same entry point as the key: `beginHeldSolo` takes the current selection if
            // there is one, and failing that the objects on the WORKING LANES (the traced zone's
            // lanes, or the caret's) — so there is always something to solo, even from a bare
            // click on this button with nothing selected. The first click in the timeline then
            // brings a layer into being from there.
            //
            // Lit on `hasAnySolo` TOO, and not only on its own mode: as soon as a solo filters what
            // is heard — committed with s+⏎, laid on a stem with s+N, or temporary — the button
            // says so, whichever hand set it. It is the 'we are not hearing everything' indicator,
            // and on that count it has to stay lit after an s+⏎.
            //
            // Lit, it turns EVERYTHING off (mode + committed + stems + temporary), like Esc: an
            // indicator that lights up on its own must go out in a single click.
            let soloOn = viewModel.soloKeyHeld || viewModel.hasAnySolo
            Button {
                if soloOn {
                    viewModel.soloKeyHeld = false
                    viewModel.clearAllSolo()
                } else {
                    viewModel.soloKeyHeld = true
                    viewModel.beginHeldSolo()
                }
            } label: {
                Self.toolLabel("Solo", initialOnly: initialsOnly)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .frame(minWidth: minButtonWidth, minHeight: 18, maxHeight: 18)
                    .fixedSize(horizontal: true, vertical: false)
                    // Yellow and not the tools' accent: solo is NOT a tool, and it is the same yellow as
                    // its button in the inspector (@see ClipMixZoneView.soloButton).
                    .background(soloOn ? Color.yellow.opacity(0.25) : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(soloOn ? Color.yellow : Color.clear, lineWidth: 1)
                    )
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .help(soloOn
                  ? L("transport.solo.active.help")
                  : L("transport.solo.idle.help"))
        }
    }
}

// MARK: - Toolbar density

/// How much the transport bar gives up to fit a narrow window, in the order it gives it up. The
/// levels are CUMULATIVE — each one keeps everything the previous ones gave up — and ordered from
/// the least to the most costly to the reader: tool names shorten to the key they already carry in
/// bold, the waveform zoom loses its value, the project's total time goes, the stems' names
/// shorten to four letters, then three, and last they keep only their number and VU (their bar scrolling for the rest, @see StemStripsToolbarView).
/// `nonisolated`: carried inside the measurement `onGeometryChange` makes off the main actor.
private nonisolated enum ToolbarDensity: Int, Comparable, Sendable {
    case full, toolInitials, waveformIconOnly, noTotalTime, stemFourLetters, stemThreeLetters, compactStems

    var stemLabel: StemStripLabel {
        switch self {
        case .stemFourLetters: .fourLetters
        case .stemThreeLetters: .threeLetters
        case .compactStems: .number
        default: .numberAndName
        }
    }

    static func < (lhs: ToolbarDensity, rhs: ToolbarDensity) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One reading of the bar's Spacer, in the bar's coordinate space, stamped with the level the bar
/// was laid out at (@see TransportView.densityProbe).
private nonisolated struct ToolbarDensityProbe: Equatable, Sendable {
    /// Where the left part ends — its natural width, as long as the Spacer is wider than nothing.
    let minX: CGFloat
    /// How far the left part could go: everything right of it does not depend on the level.
    let maxX: CGFloat
    let level: ToolbarDensity

    /// The room the gauge keeps in hand before the bar gives a level up. Not zero: at zero the
    /// controls to its left are already being squeezed, and the tool buttons are touch targets —
    /// they must never be caught at less than their size, even for a frame.
    static let reserve: CGFloat = 24

    /// The gauge is wider than nothing, so nothing to its left is compressed: `minX` is exact.
    var isUncompressed: Bool { maxX - minX > 0.5 }
    /// What the current level needs, reserve included.
    var need: CGFloat { minX + Self.reserve }
}

/// What each level NEEDS (the right edge of the left part at its natural width), and the rule that
/// walks the levels from it. Two rules, and the records are what keep them from fighting:
///   - out of room (the gauge under its reserve, or at nothing) → one level UP, remembering the
///     room the level just left needs — exact inside the reserve, a floor once compressed;
///   - room for the level below, with a margin → one level DOWN. With no record for it, trust:
///     if it overflows, the rule above sends the bar straight back up, and the record now exists.
/// A level only steps down past its record plus the margin, and only steps up at zero room, so a
/// given width has ONE answer and the bar cannot oscillate frame to frame.
/// The records below the current level would go stale when the content changes (a stem added or
/// renamed, a tempo with more digits), so a change seen AT a level — two uncompressed readings in a
/// row there, the window's width playing no part in either — shifts them by the same amount. Exact
/// up to `noTotalTime`, where every level draws the stems alike; approximate from `stemFourLetters`,
/// whose strips are narrower than the full ones. What is still wrong then costs one frame: stepping
/// down overflows and steps straight back up, the record raised.
private final class ToolbarDensityMemo {
    private var needed: [ToolbarDensity: CGFloat] = [:]
    /// The levels whose record was READ uncompressed, as opposed to a floor laid while stepping up.
    private var exact: Set<ToolbarDensity> = []
    /// The last uncompressed reading, to tell a content change from a level change.
    private var lastReading: (level: ToolbarDensity, need: CGFloat)?
    /// The room a level below must have beyond its record before the bar returns to it: enough that
    /// the Spacer is visibly more than nothing there, so the first rule does not fire on arrival.
    private let margin: CGFloat = 8
    /// How far a FLOOR is raised each time it proves too low (a step down that overflowed at once).
    /// Raising it by the room merely seen would make a window widened pixel by pixel bounce on
    /// every pixel until the real need is reached — a window opened already narrow has only
    /// floors. Overshooting costs nothing lasting: the level is regained a few points later, and
    /// read exactly from then on.
    private let floorStep: CGFloat = 32

    func nextLevel(from current: ToolbarDensity, probe: ToolbarDensityProbe) -> ToolbarDensity? {
        if probe.isUncompressed {
            // Uncompressed: this IS what the current level needs — kept fresh as the content
            // changes (a stem renamed, a tempo with more digits).
            if let last = lastReading, last.level == current, last.need != probe.need {
                let delta = probe.need - last.need
                for (level, need) in needed where level < current { needed[level] = need + delta }
            }
            lastReading = (level: current, need: probe.need)
            needed[current] = probe.need
            exact.insert(current)
            // Inside the reserve: nothing is squeezed yet, and that is the point — the bar gives a
            // level up BEFORE a control has to shrink, the tool buttons above all.
            if probe.maxX < probe.need {
                return ToolbarDensity(rawValue: current.rawValue + 1)
            }
            guard let lower = ToolbarDensity(rawValue: current.rawValue - 1) else { return nil }
            if let need = needed[lower], probe.maxX < need + margin { return nil }
            return lower
        }
        guard let higher = ToolbarDensity(rawValue: current.rawValue + 1) else { return nil }
        if exact.contains(current) {
            needed[current] = max(needed[current] ?? 0, probe.maxX)
        } else {
            needed[current] = max(needed[current] ?? 0, probe.maxX + floorStep)
        }
        return higher
    }
}
