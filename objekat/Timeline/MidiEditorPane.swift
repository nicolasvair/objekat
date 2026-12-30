import SwiftUI
import AppKit
import Perception

/// The MIDI editor out of its clip (I-MID-23): the same piano roll, with its own horizontal scroll and zoom. At zoom 1 the
/// whole clip fits. Shown at the bottom of the timeline or in `MidiEditorWindow`; it reads the clip itself, so that neither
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
            .background(PaneEvents(onZoom: zoomTime, onRowZoom: zoomRows, noteUnder: { p in
                roll.noteHit(atLocal: CGPoint(x: p.x + scroll.x, y: p.y))?.id
            }, viewModel: viewModel))
            .overlay(HoverTracker(isGuest: true) { [stripTop = size.height - PianoRollView.stripHeight] p in
                // The notes and the expression choose their own cursor.
                if let p, p.y >= stripTop { TimelineCursorKeeper.set(.arrow) }
            })
    } }

    private var roll: PianoRollView {
        PianoRollView(viewModel: viewModel, object: clip, pixelsPerSecond: pixelsPerSecond,
                      secPerBeat: 60.0 / viewModel.tempo, bandHeight: size.height,
                      onSeekToTime: { [viewModel] t in
                          viewModel.timeSelection = nil
                          if !viewModel.isTransportRunning { viewModel.seekEngineUnlessRecording(to: t) }
                          viewModel.cursorPosition = max(0, t)
                      },
                      pane: .init(width: size.width,
                                  scroll: ScrollDriverCompat(position: $position, onX: { [scroll] in scroll.x = $0 })))
    }

    /// The instant under the pointer stays under it.
    private func zoomTime(_ factor: Double, at x: Double) {
        let old = zoom.clamped(to: 1...maxZoom), new = (old * factor).clamped(to: 1...maxZoom)
        guard new != old else { return }
        let target = ((scroll.x + x) * new / old - x).clamped(to: 0...max(0, size.width * (new - 1)))
        zoom = new
        scroll.x = target
        position.scrollTo(x: target, y: 0)
    }

    private func zoomRows(_ factor: Double) {
        viewModel.pianoRollRowHeight = (viewModel.pianoRollRowHeight * factor)
            .clamped(to: EditViewModel.pianoRollMinRowHeight...EditViewModel.pianoRollMaxRowHeight)
    }
}

/// The pane's wheel, pinch and right click, seen before SwiftUI: the timeline's own gestures (⌘ + wheel zooms, the axis held
/// from the start of the gesture; a pinch zooms in time; the right click on a note opens its menu). The rest goes through.
private struct PaneEvents: NSViewRepresentable {
    let onZoom: (Double, Double) -> Void
    let onRowZoom: (Double) -> Void
    let noteUnder: (CGPoint) -> UUID?
    let viewModel: EditViewModel

    func makeNSView(context: Context) -> Catcher { Catcher(self) }
    func updateNSView(_ view: Catcher, context: Context) { view.owner = self }
    static func dismantleNSView(_ view: Catcher, coordinator: ()) { view.stop() }

    final class Catcher: NSView {
        var owner: PaneEvents
        private var monitor: Any?
        private var lock = TimelineView.ScrollAxisLock()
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
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated { self?.take(event) ?? false } ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// True: the event is used up.
        private func take(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, !owner.viewModel.isLoadingProject else { return false }
            let p = convert(event.locationInWindow, from: nil)
            guard bounds.contains(p) else { return false }
            switch event.type {
            case .magnify:
                if event.magnification != 0 { owner.onZoom(1 + Double(event.magnification), p.x) }
                return true
            case .scrollWheel:
                guard event.modifierFlags.contains(.command) else { return false }
                lock.observe(event, now: ProcessInfo.processInfo.systemUptime)
                switch lock.decide(event, wheelDecidesAtOnce: false) {
                case .horizontal: owner.onZoom(exp(Double(event.scrollingDeltaX) * 0.01), p.x)
                case .vertical: owner.onRowZoom(exp(Double(event.scrollingDeltaY) * 0.012))
                case nil: break
                }
                return true
            case .rightMouseDown:
                guard let note = owner.noteUnder(p) else { return false }
                proxies = []
                buildMidiNoteMenu(vm: owner.viewModel, proxies: &proxies, noteID: note)
                    .popUp(positioning: nil, at: window.convertPoint(toScreen: event.locationInWindow), in: nil)
                return true
            default: return false
            }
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

    func windowWillClose(_ notification: Notification) {
        isClosing = true
        defer { isClosing = false }
        window?.contentView = nil
        if let vm = viewModel, let slot = vm.midiEditor, slot.place == .window { vm.closeMidiEditor(slot.clipID) }
    }
}
