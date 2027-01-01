import SwiftUI
import AppKit

/// Laid over the tempo's field: takes the drag and the wheel, and hands a plain click to the field below. While the
/// field is being typed in, only the wheel stays here.
struct TempoScrubArea: NSViewRepresentable {
    let handle: TempoHandle
    let isTyping: Bool
    /// With a curve the figure is only read: the hand and the wheel do nothing, the menu stays.
    var readsOnly = false
    let onClick: () -> Void

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.handle = handle
        view.isTyping = isTyping
        view.readsOnly = readsOnly
        view.onClick = onClick
    }

    final class Surface: NSView {
        var handle: TempoHandle?
        var isTyping = false
        var readsOnly = false
        private var proxies: [MenuActionProxy] = []

        /// Right click, on the project's: the « Tempo » band, shown or hidden (I-TMP-02).
        override func menu(for event: NSEvent) -> NSMenu? {
            proxies = []
            return handle?.menu?(&proxies)
        }
        var onClick: () -> Void = {}

        private var drag: (scrub: TempoScrub, y: CGFloat)?
        private var wheel: (scrub: TempoScrub, travel: Double, last: TimeInterval)?
        private var wheelEnd: DispatchWorkItem?
        /// Wheel events further apart than this belong to two gestures, hence two undo steps.
        private static let wheelGap: TimeInterval = 0.5

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard super.hitTest(point) != nil else { return nil }
            return isTyping && NSApp.currentEvent?.type != .scrollWheel ? nil : self
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let handle, !readsOnly else { return }
            drag = (TempoScrub(start: handle.read(), fine: event.modifierFlags.contains(.shift)), event.locationInWindow.y)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let handle, var d = drag else { return }
            handle.scrub(&d.scrub, Double(event.locationInWindow.y - d.y), event.modifierFlags.contains(.shift))
            drag = d
        }

        override func mouseUp(with event: NSEvent) {
            defer { drag = nil }
            if drag?.scrub.moved == true { handle?.end() }
            if let d = drag, !d.scrub.moved, abs(event.locationInWindow.y - d.y) < 3 { onClick() }
        }

        override func scrollWheel(with event: NSEvent) {
            guard let handle, !readsOnly else { return }
            let fine = event.modifierFlags.contains(.shift)
            // The value tools' own reading of a wheel: same delta, same direction, no inertia.
            let up = -Double(TimelineView.valueWheelDelta(event, fine: fine))
            guard up != 0, event.momentumPhase.isEmpty else { return }
            var w = wheel ?? (TempoScrub(start: handle.read(), fine: fine), 0, 0)
            if event.timestamp - w.last > Self.wheelGap { w = (TempoScrub(start: handle.read(), fine: fine), 0, 0) }
            w.travel += event.hasPreciseScrollingDeltas ? up : (up > 0 ? 1 : -1) * TempoScrub.pointsPerBPM
            w.last = event.timestamp
            handle.scrub(&w.scrub, w.travel, fine)
            wheel = w
            // A wheel has no end of its own.
            wheelEnd?.cancel()
            guard w.scrub.moved else { return }
            let end = DispatchWorkItem { handle.end() }
            wheelEnd = end
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.wheelGap, execute: end)
        }
    }
}
