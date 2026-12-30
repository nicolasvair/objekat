import SwiftUI
import Combine
import AppKit
import UniformTypeIdentifiers
import Perception

// MARK: - Stem mixer in the toolbar (INC 1 VU + INC 2 FX)
//
// Replaces the old single 'Main + list of stems' popover. One small strip per bus (Main = the
// general output/master, then each stem): a coloured dot, a short name and a live VU meter.
// Clicking a strip → a popover of the bus's FX chain, which reuses the signal view
// (SynopticBoundView) AS IT IS by pointing it at the stem's UUID (host-aware). A '+' area at
// the end of the bar creates a new stem. The popover also allows renaming the stem (⌘R while it
// is open — a click on the title no longer does) and detaching it from the Main (the 'route to main' checkbox).

/// What a strip says of its bus, from the roomiest to the narrowest (@see ToolbarDensity). The number
/// NEVER goes: it is the key that reaches the stem. The name shortens to its first letters, then goes (I-MIX-08).
enum StemStripLabel {
    case numberAndName, fourLetters, threeLetters, number

    func text(_ name: String) -> String {
        switch self {
        case .numberAndName: name
        case .fourLetters: Self.start(of: name, 4)
        case .threeLetters: Self.start(of: name, 3)
        case .number: ""
        }
    }

    private static func start(of name: String, _ count: Int) -> String {
        String(name.trimmingCharacters(in: .whitespaces).prefix(count)).trimmingCharacters(in: .whitespaces)
    }
}

struct StemStripsToolbarView: View {
    @Perception.Bindable var viewModel: EditViewModel
    /// The toolbar's LAST degradation step on a narrow window (@see TransportView): each strip
    /// keeps only its number and its VU dot, and the whole bar — '+' included — goes inside a
    /// horizontal scroll view that can be squeezed below its natural width. The stem's name is
    /// then read in the strip's tooltip, which already carries it. `false` is the bar exactly as
    /// it always was: no scroll view, no measurement, nothing added.
    private var compact: Bool { label == .number }
    var label: StemStripLabel = .numberAndName

    @State private var levels: [UUID: Float] = [:]
    // The open popover's stem lives in the model (`openStemPopoverID`): ⌘R needs to know that a popover is open.
    // Reordering the bar by drag. `liveFrames` tracks every strip's X-range continuously
    // (`onGeometryChange`, in the bar's own "stemBar" coordinate space); `frozenOrder` /
    // `frozenFrames` are a SNAPSHOT of that, taken the instant a drag starts and held for its
    // whole duration — reordering live as the pointer crosses a midpoint would move the very
    // frame the pointer is being compared against (@see StemReorder). `previewOrder` is what the
    // bar actually shows while a drag is under way; nil the rest of the time, meaning "read
    // straight off `viewModel.stems`".
    @State private var liveFrames: [UUID: CGRect] = [:]
    @State private var dragStemID: UUID? = nil
    @State private var frozenOrder: [Stem] = []
    @State private var frozenFrames: [CGRect] = []
    @State private var previewOrder: [Stem]? = nil
    // Stems DETACHED from the Main that have gone past 0 dBFS: they stay 'on alert' (a blinking
    // red LED) until acknowledged by clicking the LED. Latched here (it survives the bar being
    // rebuilt).
    @State private var clippedStems: Set<UUID> = []
    // The strip a plugin drag is hovering over. One id and not a Set: a drop has one target.
    @State private var dropTargetStemID: UUID? = nil
    // A tick counter for the poll → the blink rate (independent of playback).
    @State private var pollTick: Int = 0
    // @State (and not `let`): the toolbar is rebuilt ~20 times a second by the playhead; a `let`
    // timer would be reset before 0.07 s → it would never fire (a frozen VU).
    @State private var vuPoll = Timer.publish(every: 0.07, on: .main, in: .common).autoconnect()
    // Compact mode only. `contentSize` is the strips row's NATURAL size, measured inside the
    // scroll view (where nothing constrains it horizontally): it is what the bar may grow to and
    // never past, so a wide toolbar does not hand the scroll view empty room to fill. `overflow`
    // says which edges hide something, two Bools and not the raw offset — the offset moves on
    // every scrolled frame, the Bools only when an edge is reached or left.
    @State private var contentSize: CGSize = .zero
    @State private var overflow = StemBarOverflow()
    @State private var scrollPosition = ScrollPositionCompat()

    /// The narrowest a compact bar is squeezed to: about one compact strip (the Main's), so the
    /// bar never collapses to nothing and still says there is a mixer there to scroll.
    private static let compactFloorWidth: CGFloat = 44
    /// The width of the fade laid over an edge hiding content.
    private static let overflowFadeWidth: CGFloat = 18

    // The VU's release coefficient (applied on every 0.07 s tick): the ballistics are shared with the
    // synoptic's plugin cards (@see VUBallistics).
    private let vuReleaseAlpha: Float = VUBallistics.releaseAlpha

    // The clip threshold: the engine's level is clamped to 1.0 (= 0 dBFS) → any value at the
    // ceiling means 0 dBFS was passed. We keep a margin under 1.0 for floating-point robustness.
    private let clipThreshold: Float = 0.999

    // Blinking at ~2 Hz: it flips every ~6 ticks (6 × 0.07 s ≈ 0.42 s).
    private var blinkOn: Bool { (pollTick / 6) % 2 == 0 }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        // ONE view carries the VU poll whatever the mode: `bar` is a single conditional view, so
        // the `onReceive` below is attached once and survives a switch between the two modes
        // (the timer itself being @State).
        bar.onReceive(vuPoll) { _ in
            pollTick &+= 1
            // VU ballistics (the PPM/VU standard): an almost instant attack — the engine already returns
            // the MAX since the last read (getAndClear) — and a slow release (a falling average over
            // ~1 s). Smoothed in the normalised domain (∝ dBFS) = a linear fall in dB.
            for stem in viewModel.stems {
                let raw  = viewModel.stemLevel(stem.id)
                let prev = levels[stem.id] ?? 0
                levels[stem.id] = VUBallistics.smoothed(previous: prev, raw: raw, alpha: vuReleaseAlpha)

                // Clip → latch an alert for any output that really reaches the D/A converter: the MAIN
                // (general output) and DETACHED stems (routeToMain == false, their own physical output).
                // A stem routed to the Main does NOT blink: it is summed in internal 32-bit float, where a
                // momentary overshoot has no consequence — the Main is what will carry the alert if the sum
                // really clips on the way out.
                if raw >= clipThreshold,
                   !stem.muted,
                   stem.id == viewModel.mainStemID || !stem.routeToMain {
                    clippedStems.insert(stem.id)
                }
            }
            // Forgets stems deleted since (which avoids a phantom alert).
            clippedStems.formIntersection(Set(viewModel.stems.map(\.id)))
        }
    }

    @ViewBuilder
    private var bar: some View {
        if compact {
            compactBar
        } else {
            stripsRow
        }
    }

    // MARK: - The strips row (both modes)

    /// The strips and the '+', shared by both modes — the compact one merely wraps it in a scroll
    /// view. The "stemBar" coordinate space stays on THIS row, hence INSIDE the scroll view in
    /// compact mode: the strips' frames (`liveFrames`) and the reorder drag's pointer are then both
    /// read in CONTENT coordinates, which is the one frame `StemReorder` can compare them in — a
    /// space laid on the scroll view itself would move the frames under the pointer as it scrolls.
    private var stripsRow: some View {
        HStack(spacing: 4) {
            ForEach(Array((previewOrder ?? viewModel.stems).enumerated()), id: \.element.id) { idx, stem in WithPerceptionTracking {
                // Read HERE, in the tracked row, and captured by the popover's binding: its `get` runs
                // outside the body's tracking on macOS 12/13.
                let popoverIsOpen = viewModel.openStemPopoverID == stem.id
                StemStripButton(
                    stem: stem,
                    isMain: stem.id == viewModel.mainStemID,
                    number: idx < 9 ? idx + 1 : nil,
                    displayIndex: idx + 1,
                    level: levels[stem.id] ?? 0,
                    isOpen: popoverIsOpen,
                    isClipping: clippedStems.contains(stem.id),
                    blinkOn: blinkOn,
                    isDropTarget: dropTargetStemID == stem.id,
                    absentOutput: viewModel.absentOutputNote(stem),
                    latency: { viewModel.stemLatencyTip(stem.id)?.text },
                    isBeingDragged: dragStemID == stem.id,
                    label: label,
                    onClearClip: { clippedStems.remove(stem.id) }
                ) {
                    viewModel.openStemPopoverID = (viewModel.openStemPopoverID == stem.id) ? nil : stem.id
                }
                .onGeometryChangeCompat(for: CGRect.self,
                                         of: { $0.frame(in: .named("stemBar")) }) { frame in
                    liveFrames[stem.id] = frame
                }
                // The Main never moves and is never a target (@see EditViewModel.moveStem): a
                // gesture that practically never recognises (an unreachable `minimumDistance`)
                // rather than a real one that would always refuse — kept the same TYPE as the
                // real gesture via `AnyGesture` so the ternary below type-checks.
                // High priority, or the strip's tap takes a short drag over (@see ClickAfterDrag).
                .highPriorityGesture(stem.id == viewModel.mainStemID
                         ? AnyGesture(DragGesture(minimumDistance: .greatestFiniteMagnitude))
                         : stemDragGesture(for: stem))
                .overlay(StemColorMenuOverlay(viewModel: viewModel, stemID: stem.id))
                // A plugin card dragged onto the STRIP joins that bus's chain. The strip is the
                // only place a bus can be aimed at with the hand: a stem has no block of its own
                // in the timeline — its band is INFINITE and belongs to a group or an aux, and
                // the Main has nothing drawn at all — so without this the whole drag vocabulary
                // (nothing = move, ⌥ = an independent copy) stopped
                // at the objects, and a chain built on an object could not be carried up onto a
                // bus. What happens on arrival is `acceptPluginDrop`, the timeline's own door.
                .onDrop(of: [.plainText], delegate: PluginStripDropDelegate(
                    hintKey: "strip:\(stem.id.uuidString)", viewModel: viewModel,
                    host: { stem.id },
                    onHover: { hovered in
                        // Written unconditionally rather than cleared on leaving: the strips are
                        // side by side, and macOS sends the new strip's `dropEntered` BEFORE the
                        // old one's `dropExited` — a blind clear would then wipe the strip the
                        // hand had just reached.
                        if hovered {
                            dropTargetStemID = stem.id
                        } else if dropTargetStemID == stem.id {
                            dropTargetStemID = nil
                        }
                    }))
                .popover(isPresented: Binding(
                    get: { popoverIsOpen },
                    set: { if !$0 && viewModel.openStemPopoverID == stem.id { viewModel.openStemPopoverID = nil } }
                ), arrowEdge: .bottom) { WithPerceptionTracking {
                    StemFXPopover(viewModel: viewModel, stem: stem,
                                  isMain: stem.id == viewModel.mainStemID,
                                  number: idx < 9 ? idx + 1 : nil)
                        // ⌘R from INSIDE the popover. The timeline's key monitor lets every key through while
                        // a text view of the key window holds the focus (@see isTextInputActive), and a
                        // popover opened from another one's can inherit such a focus: ⌘R then reached nobody
                        // and beeped (11 December 2026, the second stem renamed in a row). The window's key
                        // equivalents come before its first responder, so this catches it there.
                        .background(Button("") { viewModel.performRenameShortcut() }
                            .keyboardShortcut("r", modifiers: .command)
                            .opacity(0).allowsHitTesting(false).accessibilityHidden(true))
                } }
            } }

            // '+': creates a new stem (Main = stem 1 → the first addition = 'Stem 2'). The signal
            // popover does NOT open in its wake: creating a bus is a routing gesture, not an act of
            // chain editing — the strip is there, and one opens it when one needs it (a click on it for
            // the FX or the name).
            Button {
                viewModel.addStem(name: "Stem \(viewModel.stems.count + 1)",
                                  colorIndex: viewModel.stems.count % ObjekatPalette.stems.count)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .background(RoundedRectangle(cornerRadius: 6)
                        .fill(Color.secondary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help(L("stem.add.help"))
        }
        .coordinateSpace(name: "stemBar")
        .animation(.easeInOut(duration: 0.15), value: previewOrder)
    }

    // MARK: - Compact mode: a squeezable, scrollable bar

    // The bar's width bounds, pulled out of `compactBar` (the type-checker, again). While nothing
    // has been measured yet they are nil — the frame then passes the proposal through for that one
    // pass — rather than 0, which would lay the bar out empty.
    private var compactMaxWidth: CGFloat? {
        contentSize.width > 0 ? contentSize.width : nil
    }
    private var compactMinWidth: CGFloat? {
        contentSize.width > 0 ? min(contentSize.width, Self.compactFloorWidth) : nil
    }

    /// COMPRESSIBLE and never greedy: the frame lets the bar take up to its content's natural
    /// width and no more (a horizontal scroll view on its own would swallow every point the
    /// toolbar offers it — and the parent gives this view `.layoutPriority(1)`, so it would be
    /// offered them first), and squeezes it below that down to about one strip when the window
    /// is narrow. The height is the row's own, a horizontal scroll view being otherwise free to
    /// grow vertically too.
    private var compactBar: some View {
        let scrollDriver = ScrollDriverCompat(position: $scrollPosition, onGeometry: { geometry in
            let newValue = StemBarOverflow(geometry: geometry)
            if newValue != overflow { overflow = newValue }
        })
        return ScrollView(.horizontal, showsIndicators: false) {
            stripsRow
                .onGeometryChangeCompat(for: CGSize.self, of: { $0.size }) { size in
                    contentSize = size
                }
                .scrollBridgeCompat(scrollDriver)
        }
        .scrollDriverCompat(scrollDriver)
        // The row's own height, and never more: a horizontal scroll view is otherwise greedy on
        // BOTH axes, and before the first measurement it would take height from the timeline.
        .fixedSize(horizontal: false, vertical: true)
        .frame(minWidth: compactMinWidth, idealWidth: compactMaxWidth, maxWidth: compactMaxWidth)
        .overlay(alignment: .leading) {
            if overflow.leading { overflowHint(.leading) }
        }
        .overlay(alignment: .trailing) {
            if overflow.trailing { overflowHint(.trailing) }
        }
        // A stem just created lands at the END of the bar, beside the '+': bring that end into
        // view, so the gesture's result is seen and the '+' stays under the hand for the next one.
        .onChangeCompat(of: viewModel.stems.count) { oldCount, newCount in
            guard newCount > oldCount else { return }
            withAnimation(.easeInOut(duration: 0.2)) { scrollPosition.scrollTo(edge: .trailing) }
        }
    }

    /// An edge hiding content: the strips fade into the toolbar's own background, and a chevron
    /// says there is more that way. The fade is deaf to the mouse (the strip under it keeps its
    /// clicks, drops and right click); the chevron is a button that goes all the way to that end
    /// — to the '+' on the right, to the Main on the left — which is what one scrolls for.
    private func overflowHint(_ edge: HorizontalEdge) -> some View {
        let isLeading = edge == .leading
        let background = Color(nsColor: .windowBackgroundColor)
        let stops: [Color] = isLeading ? [background, background.opacity(0)]
                                       : [background.opacity(0), background]
        let symbol = isLeading ? "chevron.compact.left" : "chevron.compact.right"
        let target: Edge = isLeading ? .leading : .trailing
        return ZStack(alignment: isLeading ? .leading : .trailing) {
            LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing)
                .allowsHitTesting(false)
            Button {
                withAnimation(.easeInOut(duration: 0.25)) { scrollPosition.scrollTo(edge: target) }
            } label: {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 10)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("stem.strip.more"))
        }
        .frame(width: Self.overflowFadeWidth)
    }

    // MARK: - Reordering the bar by drag

    private func stemDragGesture(for stem: Stem) -> AnyGesture<DragGesture.Value> {
        AnyGesture(
            DragGesture(minimumDistance: ClickAfterDrag.shakyClickPx, coordinateSpace: .named("stemBar"))
                .onChanged { value in handleStemDragChanged(stem, pointerX: value.location.x) }
                .onEnded { value in handleStemDragEnded(stem, pointerX: value.location.x) }
        )
    }

    /// The first `onChanged` of a gesture freezes the order and the frames it will be judged
    /// against for the rest of the drag (@see `StemReorder` — reordering live as the pointer
    /// crosses a midpoint would move the very frame being compared against), and closes any open
    /// popover (a popover is another window, and would otherwise sit open over a bar that no
    /// longer matches it). Every following call only recomputes the PREVIEW.
    private func handleStemDragChanged(_ stem: Stem, pointerX: CGFloat) {
        if dragStemID != stem.id {
            dragStemID = stem.id
            viewModel.openStemPopoverID = nil
            frozenOrder = viewModel.stems
            frozenFrames = frozenOrder.map { liveFrames[$0.id] ?? .zero }
        }
        guard let from = frozenOrder.firstIndex(where: { $0.id == stem.id }) else { return }
        let target = StemReorder.targetIndex(pointerX: pointerX, frames: frozenFrames, dragged: from)
        var order = frozenOrder
        let moved = order.remove(at: from)
        order.insert(moved, at: target)
        previewOrder = order
    }

    /// ONE `moveStem` (one undo point), computed from the same frozen frames the whole drag was
    /// previewed against — not from `previewOrder`, which has already been reshuffled and would
    /// give `StemReorder` the wrong ranks to count.
    private func handleStemDragEnded(_ stem: Stem, pointerX: CGFloat) {
        defer { dragStemID = nil; previewOrder = nil }
        guard let from = frozenOrder.firstIndex(where: { $0.id == stem.id }) else { return }
        let target = StemReorder.targetIndex(pointerX: pointerX, frames: frozenFrames, dragged: from)
        viewModel.moveStem(id: stem.id, toIndex: target)
    }
}

// MARK: - Which edges of the compact bar hide something

/// Read off the scroll view's geometry. Half a point of tolerance: a scroll resting exactly on an
/// edge can report a sub-pixel remainder, and a chevron flickering over nothing would be worse
/// than none.
/// `nonisolated` + `Sendable`: it is built inside `onScrollGeometryChange`'s transform, off the
/// main actor (@see the same reason on `WorkspaceTabBar`'s geometry values).
private nonisolated struct StemBarOverflow: Equatable, Sendable {
    var leading: Bool = false
    var trailing: Bool = false

    init() {}

    init(geometry: ScrollGeometryCompat) {
        let offset = geometry.contentOffset.x
        leading = offset > 0.5
        trailing = offset + geometry.containerSize.width < geometry.contentSize.width - 0.5
    }
}

// MARK: - A bus's strip (button)

private struct StemStripButton: View {
    let stem: Stem
    let isMain: Bool
    /// The keyboard shortcut's number (1 = Main, 2 = the 2nd stem…). nil beyond 9.
    let number: Int?
    /// The strip's POSITION in the bar (1 = Main), for every strip — unlike `number`, which is the
    /// shortcut's and stops at 9. What the compact strip shows in place of the name.
    let displayIndex: Int
    let level: Float
    let isOpen: Bool
    /// A stem detached from the Main that has clipped (latched) → a blinking red LED until acknowledged.
    var isClipping: Bool = false
    var blinkOn: Bool = true
    /// A plugin drag is hovering over this strip: it says WHERE the card will land, before the
    /// hand lets go. The border carries it (it is already the strip's 'open' signal), so a bus
    /// reads the same whether one is opening it or dropping onto it.
    var isDropTarget: Bool = false
    /// The pair of outputs chosen is not on the card: what is said of it (S-AUD-09).
    var absentOutput: String? = nil
    /// What is said of its latency (I-AUD-13), asked for when the pointer comes.
    var latency: () -> String? = { nil }
    @State private var latencyText: String?
    /// This strip is the one currently being reordered by drag (@see
    /// `StemStripsToolbarView.handleStemDragChanged`): dimmed, with an accent border, while its
    /// PREVIEW slot elsewhere in the bar shows where it would land.
    var isBeingDragged: Bool = false
    /// The bar's compact mode (@see `StemStripsToolbarView.compact`): the number and the VU dot,
    /// no name. Everything laid AROUND the row — tint, border, clip LED — is unchanged,
    /// and the clip LED still lands on the dot: it is aligned on the trailing edge and `hPadding`,
    /// neither of which the compact row moves.
    private var compact: Bool { label == .number }
    var label: StemStripLabel = .numberAndName
    var onClearClip: () -> Void = {}
    let action: () -> Void

    // The background is tinted with the stem's colour (replacing the old dot → it saves space and
    // makes the bus's identity readable at a glance). The MAIN has a colour like the others
    // (see ObjekatPalette.stems[0], and recolourable by right-click): its strip has to carry it,
    // otherwise the main bus's identity stayed invisible here while it already tints the stem
    // bands in the timeline.
    private var tint: Color { stem.color }

    /// The horizontal margin of the strip's content. The VU dot therefore touches that edge.
    private static let hPadding: CGFloat = StripStyle.hPadding
    /// The clip LED deliberately overflows the VU dot: an alert has to be seen.
    private static let clipDotDiameter: CGFloat = 11

    /// The VU dot's legend — the thresholds are those of `StemVuDot.color`. The same for the Main
    /// and for the other buses: it is the same scale, and the same LED to acknowledge.
    private static var vuScaleHelp: String { L("stem.vu.scaleHelp") }

    @ViewBuilder
    private var nameRow: some View {
        HStack(spacing: 5) {
            if compact {
                // The number IS the label here, so it takes the name's weight and its strike-through
                // rather than the secondary grey of a shortcut reminder.
                Text(verbatim: "\(displayIndex)")
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .strikethrough(stem.muted, color: .secondary)
                    .lineLimit(1)
            } else {
                if let number {
                    Text(verbatim: "\(number)")
                        .font(.system(size: 9, weight: .bold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(label.text(isMain ? L("stem.main.name") : stem.name))
                    .font(.system(size: 11, weight: isMain ? .semibold : .medium))
                    .strikethrough(stem.muted, color: .secondary)
                    .lineLimit(1)
            }
            if absentOutput != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.orange)
            }
            // A muted bus (the 'N + M' shortcut): the dot is replaced by a 'muted' icon.
            if stem.muted {
                Image(systemName: "speaker.slash.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            } else {
                StemVuDot(level: level)
                    .help(Self.vuScaleHelp)
            }
        }
    }

    private var helpText: String {
        var first = L("stem.strip.help", isMain ? L("stem.main.name") : stem.name)
        if let number { first += " \(number)" }
        if stem.muted { first += " " + L("stem.strip.mutedSuffix") }
        return [first, absentOutput, latencyText].compactMap { $0 }.joined(separator: "\n")
    }

    var body: some View {
        nameRow
            .opacity(stem.muted ? 0.5 : 1)
            .stripChrome(tint: tint, isOpen: isOpen, isDropTarget: isDropTarget, isBeingDragged: isBeingDragged)
            .opacity(isBeingDragged ? 0.6 : 1)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .accessibilityAddTraits(.isButton)
        // The number is the keyboard shortcut's; it is missing beyond 9, where there is none left.
        .help(helpText)
        .onHover { if $0 { latencyText = latency() } }
        // A latched clip LED, laid over the VU dot (the strip's right edge).
        // A dedicated button → it catches the acknowledging click without opening the FX popover underneath.
        .overlay(alignment: .trailing) {
            if isClipping && !stem.muted {
                Button(action: onClearClip) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: Self.clipDotDiameter, height: Self.clipDotDiameter)
                        .overlay(Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1))
                        .opacity(blinkOn ? 1.0 : 0.12)
                        .shadow(color: .red.opacity(blinkOn ? 0.85 : 0), radius: 3)
                }
                .buttonStyle(.plain)
                // The LED is a touch wider than the dot it covers: lining their RIGHT EDGES up on the
                // same margin therefore offset their centres by half the difference, and the red bit
                // into the left of the dot. We line up the CENTRES.
                .padding(.trailing, Self.hPadding - (Self.clipDotDiameter - StemVuDot.diameter) / 2)
                .help(Self.vuScaleHelp)
            }
        }
    }
}

// MARK: - A bus's FX chain popover (the signal view, reused)

private struct StemFXPopover: View {
    @Perception.Bindable var viewModel: EditViewModel
    let stem: Stem
    let isMain: Bool
    /// The keyboard shortcut's number (a reminder of the key → stem link). nil beyond 9.
    var number: Int? = nil

    // A width fitted to the VERTICAL signal view (the old 540 was sized for the horizontal one).
    private let popoverWidth: CGFloat = 300

    /// « Latence complexe » is on, and this bus leaves by the card (I-AUD-12).
    private var hasLatency: Bool { AudioLockKeeper.shared.other.complexLatency && viewModel.hasOwnLatency(stem) }
    private var hasMoreInHeader: Bool { hasLatency || viewModel.outputIsAbsent(stem) }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if let number {
                    Text(verbatim: "\(number)")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if isMain {
                    Text(L("stem.main.subtitle"))
                        .font(.caption.weight(.semibold))
                } else if viewModel.renamingStemID == stem.id {
                    // ⌘R while the popover is open (@see RenameShortcutRoute): leaving the field commits what was
                    // typed, Esc cancels. A click on the name does nothing any more.
                    MarkerRenameField(initial: stem.name,
                                      font: .caption.weight(.semibold),
                                      commitsOnFocusLoss: true) { value in
                        if let value { viewModel.renameStem(id: stem.id, name: value) }
                        if viewModel.renamingStemID == stem.id { viewModel.renamingStemID = nil }
                    }
                } else {
                    Text(stem.name)
                        .font(.caption.weight(.semibold))
                        .help(L("stem.rename.help"))
                }

                Spacer(minLength: 12)

                StemOutputPicker(viewModel: viewModel, stem: stem)
            }
            .padding(.horizontal, 12).padding(.top, 9)
            .padding(.bottom, hasMoreInHeader ? 5 : 9)
            .background(stem.color.opacity(0.20))

            if hasMoreInHeader { VStack(alignment: .leading, spacing: 5) {
                if hasLatency {
                    HStack(spacing: 6) {
                        Text(L("latency.title")).font(.caption2)
                        Spacer(minLength: 12)
                        LatencyPicker(chosen: stem.latency ?? LatencyChoice.usual, help: L("latency.stem.help"), locked: viewModel.audioCardLock) {
                            if let why = viewModel.setStemLatency(stem.id, $0) { viewModel.refuse(why) }
                        }
                    }
                }
                if let note = viewModel.absentOutputNote(stem) {
                    Text(note).font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.bottom, 9)
            // A header taking the stem's colour, the Main included (consistent with its strip's background).
            .background(stem.color.opacity(0.20)) }

            Divider()

            // The bus is an FX chain host: we reuse the signal view
            // (vertical) as it is, by pointing it at the stem's UUID.
            SynopticBoundView(viewModel: viewModel, objectID: stem.id, scrolls: true)
                .frame(width: popoverWidth, height: 360)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(width: popoverWidth)
    }
}

// MARK: - A stem's VU dot (colour = dBFS level)
//
// Replaces the VU bar: a dot whose COLOUR encodes the level (the engine returns a normalised
// level 0..1 ∝ -60..0 dBFS, clamped to 1.0 = 0 dBFS; measured as PEAK on the engine side).
// Steps: grey = no signal (< -40) · blue (-40…-30) · blue→green (-30…-18) · green (-18…-12)
//   green→orange (-12…-6) · orange (-6…0) · red = clip (the level reached 1.0 = 0 dBFS).
// Raising the blue threshold from -60 to -40 keeps the dot from lingering blue as the sound dies away.
// The ballistics (fast attack / ~1 s release) are applied upstream, in the bar's poll.

struct StemVuDot: View {
    let level: Float   // normalised 0..1 (already smoothed)

    /// The dot's diameter. Public because the clip LED sits ON TOP and has to share its centre:
    /// two independent constants, and the circle ends up offset.
    static let diameter: CGFloat = 9

    var body: some View {
        Circle()
            .fill(Self.color(level))
            .frame(width: Self.diameter, height: Self.diameter)
            .overlay(Circle().strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5))
            // Softens the step between two poll values (0.07 s) → a smooth gradient.
            .animation(.linear(duration: 0.06), value: level)
    }

    static func color(_ level: Float) -> Color {
        // Clip: the engine's level is clamped to 1.0 (= 0 dBFS) → reaching 1.0 = saturation.
        if level >= 0.985 { return .red }

        let dB = Double(level) * 60 - 60   // 0..1 → -60..0 dBFS

        let grey:   (Double, Double, Double) = (0.42, 0.42, 0.44)
        let blue:   (Double, Double, Double) = (0.20, 0.55, 0.95)
        let green:  (Double, Double, Double) = (0.25, 0.80, 0.35)
        let orange: (Double, Double, Double) = (1.00, 0.60, 0.00)

        let rgb: (Double, Double, Double)
        switch dB {
        case ..<(-40):  rgb = grey                                  // no signal / very quiet
        case ..<(-30):  rgb = blue                                  // -40 … -30
        case ..<(-18):  rgb = mix(blue, green,  (dB + 30) / 12)     // -30 … -18
        case ..<(-12):  rgb = green                                 // -18 … -12
        case ..<(-6):   rgb = mix(green, orange, (dB + 12) / 6)     // -12 … -6
        default:        rgb = orange                                // -6 … 0
        }
        return Color(red: rgb.0, green: rgb.1, blue: rgb.2)
    }

    private static func mix(_ a: (Double, Double, Double),
                            _ b: (Double, Double, Double), _ t: Double) -> (Double, Double, Double) {
        let tt = max(0, min(1, t))
        return (a.0 + (b.0 - a.0) * tt, a.1 + (b.1 - a.1) * tt, a.2 + (b.2 - a.2) * tt)
    }
}

// MARK: - Right-click on a stem strip: a dedicated palette (`ObjekatPalette.stems`,
// nine hues and a free one), distinct from the clips' palette. It changes the bus's own IDENTITY colour
// (its dot plus the clips' stem band); the clips keep their mode (the stem's colour OR a
// custom one) and update themselves through `stemColor(for:)`. A transparent NSView overlay
// laid over the SwiftUI button: it only catches the right click (hitTest returns nil
// otherwise), and the button's left click underneath is untouched.

private struct StemColorMenuOverlay: NSViewRepresentable {
    let viewModel: EditViewModel
    let stemID: UUID

    func makeNSView(context: Context) -> RightClickCaptureView {
        let v = RightClickCaptureView()
        bind(v)
        return v
    }

    func updateNSView(_ nsView: RightClickCaptureView, context: Context) {
        bind(nsView)
    }

    private func bind(_ v: RightClickCaptureView) {
        v.menuProvider = { _ in
            let menu = NSMenu(title: "")
            // "Rename…": the name is typed in the stem's popover (⌘R's own door), so the item opens it and
            // then asks the shortcut's route to put the field up. The Main has no name to change.
            if stemID != viewModel.mainStemID {
                // The item holds its proxy (`representedObject` is strong, an item's target is weak).
                let proxy = MenuActionProxy { [weak viewModel] in
                    guard let viewModel else { return }
                    viewModel.openStemPopoverID = stemID
                    if viewModel.performRenameShortcut() != .stem(stemID) {
                        // Something else claimed ⌘R meanwhile (a plugin bin the signal view holds): the menu
                        // was aimed at this stem all the same.
                        viewModel.renamingStemID = stemID
                    }
                }
                let item = NSMenuItem(title: L("menu.context.rename"),
                                      action: #selector(MenuActionProxy.run), keyEquivalent: "")
                item.target = proxy
                item.representedObject = proxy
                menu.addItem(item)
                // "Delete…", as on a marker row: the clips assigned to the stem fall back on the Main. Asked
                // first — the bus's FX go with it.
                let deleteProxy = MenuActionProxy { [weak viewModel] in
                    guard let viewModel, let stem = viewModel.stems.first(where: { $0.id == stemID }) else { return }
                    guard viewModel.confirm(L("stem.delete.confirmTitle", stem.name), L("stem.delete.confirmMessage"),
                                            yes: L("stem.delete.confirmButton"), no: L("common.cancel")) else { return }
                    viewModel.removeStem(id: stemID)   // internal undo push
                }
                let deleteItem = NSMenuItem(title: L("menu.context.delete"),
                                            action: #selector(MenuActionProxy.run), keyEquivalent: "")
                deleteItem.target = deleteProxy
                deleteItem.representedObject = deleteProxy
                menu.addItem(deleteItem)
                menu.addItem(.separator())
            }
            // The nine of the palette, the stem's own free colour if it wears one, then the "+" of the objects.
            let stem = viewModel.stems.first(where: { $0.id == stemID })
            let current = stem.map { $0.colorHex ?? ObjekatPalette.stemHex($0.colorIndex) }
            let recolor = { (hex: Int) in _ = Task { @MainActor in viewModel.recolorStem(id: stemID, hex: hex) } }
            let swatchItem = NSMenuItem()
            swatchItem.view = ColorSwatchGridView(
                objectColor: current.map { .hex($0) },
                palette: ObjekatPalette.stemsHex + (stem?.colorHex.map { [$0] } ?? []), columns: 5,
                onPick: recolor, onRemove: nil,
                onPlus: { HueGridView.popUpLater(at: NSEvent.mouseLocation, onPick: recolor) })
            menu.addItem(swatchItem)
            return menu
        }
    }
}
