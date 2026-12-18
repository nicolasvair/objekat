import SwiftUI
import AppKit
import Perception

/// Lays a stack of help panels in the slot `HUDPlacement` picks, following the pointer (moves AND
/// drags, which SwiftUI's hover does not report).
struct HUDPlacementLayer<Content: View>: View {
    let topInset: CGFloat
    /// false for panels carrying buttons: one must be able to reach them.
    var dodgesPointer = true
    /// The edited zone, in viewport coordinates. Asked for only while a panel is up.
    let avoid: () -> [CGRect]
    /// The frame the panels occupy (.zero when there are none).
    var onFrame: (CGRect) -> Void = { _ in }
    @ViewBuilder let content: () -> Content

    @State private var size: CGSize = .zero
    @State private var pointer: CGPoint? = nil
    @State private var slot: HUDPlacement.Slot = .bottom
    @State private var monitor: Any? = nil

    var body: some View {
        GeometryReader { geo in WithPerceptionTracking {
            // The pointer in this view's own coordinates (nil outside it).
            let area = geo.frame(in: .global)
            let inside: CGPoint? = pointer.flatMap {
                area.contains($0) ? CGPoint(x: $0.x - area.minX, y: $0.y - area.minY) : nil
            }
            let zones = size.height > 0 ? avoid() : []
            let picked = size.height > 0
                ? HUDPlacement.choose(panel: size, viewport: geo.size, topInset: topInset,
                                      pointer: dodgesPointer ? inside : nil, avoid: zones,
                                      current: slot)
                : .bottom
            let frame = size.height > 0
                ? HUDPlacement.frame(picked, panel: size, viewport: geo.size, topInset: topInset)
                : CGRect(x: geo.size.width / 2, y: geo.size.height, width: 0, height: 0)
            VStack(spacing: 6) { content() }
                .fixedSize()
                .background(GeometryReader { inner in
                    Color.clear
                        .onAppear { size = inner.size }
                        .onChangeCompat(of: inner.size) { _, new in size = new }
                })
                .offset(x: frame.minX, y: frame.minY)
                .onChangeCompat(of: picked) { _, new in slot = new }
                .onChangeCompat(of: frame) { _, new in onFrame(size.height > 0 ? new : .zero) }
        } }
        .onAppear { startTracking() }
        .onDisappear { stopTracking() }
    }

    /// Watches the pointer without laying any view over the timeline (so no click is ever taken).
    /// Positions are the window content's, top-left origin: SwiftUI's `.global` space.
    private func startTracking() {
        guard dodgesPointer, monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .scrollWheel,
                       .flagsChanged, .keyDown]) { event in
            if let window = event.window, let content = window.contentView {
                // A mouse event carries its own position; keys and wheel ask the window.
                let isMouse = [.mouseMoved, .leftMouseDragged, .rightMouseDragged].contains(event.type)
                let p = content.convert(isMouse ? event.locationInWindow
                                                : window.mouseLocationOutsideOfEventStream, from: nil)
                pointer = content.isFlipped ? p : CGPoint(x: p.x, y: content.bounds.height - p.y)
            }
            return event
        }
    }

    private func stopTracking() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
