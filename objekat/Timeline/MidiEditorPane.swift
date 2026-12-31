import SwiftUI
import AppKit
import Perception

/// The MIDI editor out of its clip (I-MID-23, I-MID-24): the same piano roll, with its own scroll and zoom, in time and in
/// pitch. At zoom 1 the whole clip fits. Shown at the bottom of the timeline or in `MidiEditorWindow`; it reads the clip itself, so that neither
/// is redrawn by the notes.
struct MidiEditorPane: View {
    let viewModel: EditViewModel

    var body: some View { WithPerceptionTracking {
        let clip = viewModel.midiEditor.flatMap { viewModel.find(id: $0.clipID) }
        GeometryReader { geo in WithPerceptionTracking {
            if let clip, clip.isMIDI, geo.size.width > 0, geo.size.height > 0 {
                MidiEditorPaneContent(viewModel: viewModel, clip: clip, size: geo.size).id(clip.id)
            }
        } }
        .background(Color(nsColor: .textBackgroundColor))
        // The clip was deleted, or an undo took it away.
        .onChangeCompat(of: clip == nil) { _, gone in
            guard gone else { return }
            DispatchQueue.main.async { if let id = viewModel.midiEditor?.clipID { viewModel.closeMidiEditor(id) } }
        }
    } }
}

private struct MidiEditorPaneContent: View {
    let viewModel: EditViewModel
    let clip: SoundObject
    let size: CGSize

    @Environment(\.controlActiveState) private var activeState
    @State private var zoom: Double = 1
    @State private var position = ScrollPositionCompat()
    @State private var scroll = ScrollReading()

    /// Where the scroll is, for the pointer: a reference, so that scrolling redraws nothing.
    private final class ScrollReading { var x: Double = 0 }

    private var fit: Double { size.width / max(0.01, clip.duration) }
    /// Beyond it the drawing would be wider than a canvas can be.
    private var maxZoom: Double { max(1, min(2000, 60_000 / max(0.01, clip.duration)) / fit) }
    private var pixelsPerSecond: Double { fit * zoom.clamped(to: 1...maxZoom) }

    var body: some View { WithPerceptionTracking {
        roll
            .background(PaneEvents(onZoom: zoomTime, onRowZoom: { roll.zoomRows($0, atY: $1) }, onRowScroll: { roll.scrollRows(by: $0) },
                                   onKeyZoom: zoomFromKeys, noteUnder: { p in
                roll.noteHit(atLocal: CGPoint(x: p.x + scroll.x, y: p.y))?.id
            }, viewModel: viewModel))
            .overlay(HoverTracker(isGuest: true) { [stripTop = size.height - PianoRollView.stripHeight] p in
                // The notes and the expression choose their own cursor.
                if let p, p.y >= stripTop { TimelineCursorKeeper.set(.arrow) }
            })
            // The editor has the keys (I-MID-43).
            .overlay(alignment: .top) {
                if viewModel.focusedMidiClipID == clip.id, viewModel.midiEditor?.place != .window || activeState == .key {
                    Rectangle().fill(Color.accentColor).frame(height: 2).allowsHitTesting(false)
                }
            }
    } }

    private var roll: PianoRollView {
        PianoRollView(viewModel: viewModel, object: viewModel.heard(clip), pixelsPerSecond: pixelsPerSecond,
                      frame: viewModel.tempoFrame(of: clip.id), bandHeight: size.height,
                      onSeekToTime: { [viewModel] t in
                          viewModel.timeSelection = nil
                          if !viewModel.isTransportRunning { viewModel.seekEngineUnlessRecording(to: t) }
                          viewModel.cursorPosition = max(0, t)
                      },
                      pane: .init(width: size.width,
                                  scroll: ScrollDriverCompat(position: $position, onX: { [scroll] in scroll.x = $0 })))
    }

    /// The instant under the pointer stays under it.
    private func zoomTime(_ factor: Double, at x: Double) { zoomTime(factor, at: x, from: scroll.x) }

    private func zoomTime(_ factor: Double, at x: Double, from shown: Double) {
        let old = zoom.clamped(to: 1...maxZoom), new = (old * factor).clamped(to: 1...maxZoom)
        guard new != old else { return }
        let target = ((shown + x) * new / old - x).clamped(to: 0...max(0, size.width * (new - 1)))
        zoom = new
        scroll.x = target
        position.scrollTo(x: target, y: 0)
    }

    /// R, T, ⌥R, ⌥T. In time: on the cursor when it is in the clip (brought to the middle if it was out of sight), else on the middle.
    private func zoomFromKeys(inTime: Bool, _ factor: Double) {
        guard inTime else { roll.zoomRows(factor); return }
        let at = viewModel.cursorPosition - clip.startTime
        guard at >= 0, at <= clip.duration else { zoomTime(factor, at: size.width / 2); return }
        let x = at * pixelsPerSecond - scroll.x, seen = (0...size.width).contains(x)
        zoomTime(factor, at: seen ? x : size.width / 2, from: seen ? scroll.x : scroll.x + x - size.width / 2)
    }
}

/// The pane's wheel, pinch and right click, seen before SwiftUI: the timeline's own gestures (⌘ + wheel zooms, the axis held
/// from the start of the gesture; a pinch zooms in time; the right click on a note opens its menu), and the wheel up and down,
/// which scrolls the rows. The rest goes through. The wheel and the pinch act under the mouse, whoever has the keys; a click
/// says who has them.
private struct PaneEvents: NSViewRepresentable {
    let onZoom: (Double, Double) -> Void
    let onRowZoom: (Double, Double) -> Void
    let onRowScroll: (Double) -> Void
    let onKeyZoom: (Bool, Double) -> Void
    let noteUnder: (CGPoint) -> UUID?
    let viewModel: EditViewModel

    func makeNSView(context: Context) -> Catcher { Catcher(self) }
    func updateNSView(_ view: Catcher, context: Context) { view.owner = self }
    static func dismantleNSView(_ view: Catcher, coordinator: ()) { view.stop() }

    final class Catcher: NSView {
        var owner: PaneEvents
        private var monitor: Any?
        private var lock = TimelineView.ScrollAxisLock()
        private var scrollLock = TimelineView.ScrollAxisLock()
        private var proxies: [MenuActionProxy] = []

        init(_ owner: PaneEvents) {
            self.owner = owner
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated { self?.take(event) ?? false } ? nil : event
            }
            owner.viewModel.midiEditorZoom = { [weak self] inTime, factor in self?.owner.onKeyZoom(inTime, factor) }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// True: the event is used up.
        private func take(_ event: NSEvent) -> Bool {
            guard let window, !owner.viewModel.isLoadingProject else { return false }
            let p = convert(event.locationInWindow, from: nil)
            guard event.window === window, bounds.contains(p) else {
                // The timeline takes the keys back.
                if event.type == .leftMouseDown || event.type == .rightMouseDown, TimelineCursorKeeper.canvasPoint(of: event) != nil {
                    owner.viewModel.leaveMidiEditor()
                }
                return false
            }
            switch event.type {
            case .leftMouseDown:
                owner.viewModel.focusMidiEditor()
                return false
            case .magnify:
                if event.magnification != 0 { owner.onZoom(1 + Double(event.magnification), p.x) }
                return true
            case .scrollWheel:
                guard event.modifierFlags.contains(.command) else { return scrollRows(event) }
                lock.observe(event, now: ProcessInfo.processInfo.systemUptime)
                switch lock.decide(event, wheelDecidesAtOnce: false) {
                case .horizontal: owner.onZoom(exp(Double(event.scrollingDeltaX) * 0.01), p.x)
                case .vertical: owner.onRowZoom(exp(Double(event.scrollingDeltaY) * 0.012), p.y)
                case nil: break
                }
                return true
            case .rightMouseDown:
                owner.viewModel.focusMidiEditor()
                guard let note = owner.noteUnder(p) else { return false }
                proxies = []
                buildMidiNoteMenu(vm: owner.viewModel, proxies: &proxies, noteID: note)
                    .popUp(positioning: nil, at: window.convertPoint(toScreen: event.locationInWindow), in: nil)
                return true
            default: return false
            }
        }

        /// Up and down: the rows. Sideways is the scroll view's, which keeps to one axis by itself: a trackpad's gesture goes through
        /// to it whole, so that it sees its end. Not while the hand holds something.
        private func scrollRows(_ event: NSEvent) -> Bool {
            scrollLock.observe(event, now: ProcessInfo.processInfo.systemUptime)
            guard scrollLock.decide(event, wheelDecidesAtOnce: true) == .vertical else { return false }
            let precise = event.hasPreciseScrollingDeltas
            if event.scrollingDeltaY != 0, NSEvent.pressedMouseButtons & 1 == 0 {
                owner.onRowScroll(Double(event.scrollingDeltaY) * (precise ? 1 : 10))
            }
            return !precise
        }
    }
}

// MARK: - The window

/// A type to be recognised by (@see TimelineKeyHandler): the wheel and the pinch over it are not the timeline's.
final class MidiEditorNSWindow: NSWindow {}

/// The detached MIDI editor's window. It follows `EditViewModel.midiEditor`, and closing it closes the editor. Never created
/// with no interface (@see EditViewModel.showMidiEditor). Like the mapping window's, its view lives as long as it is shown.
@MainActor
final class MidiEditorWindow: NSObject, NSWindowDelegate {
    static let shared = MidiEditorWindow()
    private static let autosaveName = "ObjekatMidiEditorWindow"

    private var window: MidiEditorNSWindow?
    private weak var viewModel: EditViewModel?
    /// The window is closing by its own button: the editor follows it, not the other way round.
    private var isClosing = false

    func follow(_ vm: EditViewModel) {
        guard vm.hasInterface else { return }
        guard vm.midiEditor?.place == .window else {
            if !isClosing { window?.close() }
            return
        }
        viewModel = vm
        let w = window ?? makeWindow()
        window = w
        if w.contentView is NSHostingView<MidiEditorPane> == false { w.contentView = NSHostingView(rootView: MidiEditorPane(viewModel: vm)) }
        w.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> MidiEditorNSWindow {
        let w = MidiEditorNSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 420),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = L("midiEditor.window.title")
        w.isReleasedWhenClosed = false
        w.contentMinSize = NSSize(width: 480, height: 200)
        w.delegate = self
        if !w.setFrameUsingName(Self.autosaveName) { w.center() }
        w.setFrameAutosaveName(Self.autosaveName)
        return w
    }

    /// The keys follow the window in front (I-MID-43).
    func windowDidBecomeKey(_ notification: Notification) { viewModel?.focusMidiEditor() }

    func windowWillClose(_ notification: Notification) {
        isClosing = true
        defer { isClosing = false }
        window?.contentView = nil
        if let vm = viewModel, let slot = vm.midiEditor, slot.place == .window { vm.closeMidiEditor(slot.clipID) }
    }
}
