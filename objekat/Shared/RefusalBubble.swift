import AppKit

/// The small message a refused gesture shows by the pointer, with a beep; it goes away by itself and never takes a
/// click nor the keyboard. ONE door for the whole app: `EditViewModel.refuse`.
///
/// A window of its own rather than a view: a refusal can come from the timeline, a popover, a sheet or a floating
/// editor, and nothing drawn in one of them shows above the others. Plain AppKit, sized by its label.
@MainActor
final class RefusalBubble {
    static let shared = RefusalBubble()

    private static let maxTextWidth: CGFloat = 280
    private static let margin: CGFloat = 8

    private var panel: NSPanel?
    private var label: NSTextField?
    private var hide: DispatchWorkItem?

    func show(_ text: String) {
        NSSound.beep()
        let (panel, label) = self.panel.flatMap { p in self.label.map { (p, $0) } } ?? make()
        label.stringValue = text
        let textSize = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: Self.maxTextWidth, height: 1000))
            ?? label.fittingSize
        let inner = NSSize(width: ceil(textSize.width), height: ceil(textSize.height))
        let size = NSSize(width: inner.width + 20, height: inner.height + 12)
        label.frame = NSRect(x: 10, y: 6, width: inner.width, height: inner.height)
        panel.setFrame(NSRect(origin: origin(for: size), size: size), display: true)
        NSAnimationContext.runAnimationGroup { $0.duration = 0; panel.animator().alphaValue = 1 }   // over a running fade
        panel.orderFrontRegardless()

        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.fadeOut() }
        hide = work
        // Long enough to be read: two seconds, more for a long sentence.
        DispatchQueue.main.asyncAfter(deadline: .now() + min(6, max(2, Double(text.count) * 0.05)), execute: work)
    }

    /// Below and to the right of the pointer, brought back inside the pointer's screen.
    private func origin(for size: NSSize) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        var p = NSPoint(x: mouse.x + 14, y: mouse.y - 18 - size.height)
        guard let area = screen?.visibleFrame else { return p }
        if p.y < area.minY + Self.margin { p.y = mouse.y + 14 }         // no room below: above the pointer
        p.x = max(area.minX + Self.margin, min(p.x, area.maxX - size.width - Self.margin))
        p.y = max(area.minY + Self.margin, min(p.y, area.maxY - size.height - Self.margin))
        return p
    }

    private func fadeOut() {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // A refusal said during the fade put the panel back at 1: it stays.
            MainActor.assumeIsolated {
                guard let panel = self?.panel, panel.alphaValue < 0.05 else { return }
                panel.orderOut(nil)
            }
        })
    }

    private func make() -> (NSPanel, NSTextField) {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]

        let back = NSVisualEffectView()
        back.material = .popover
        back.state = .active
        back.wantsLayer = true
        back.layer?.cornerRadius = 6
        back.layer?.masksToBounds = true
        back.layer?.borderWidth = 1
        back.layer?.borderColor = NSColor.systemOrange.withAlphaComponent(0.6).cgColor

        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: 11)
        label.textColor = .labelColor
        label.isSelectable = false
        back.addSubview(label)
        panel.contentView = back
        self.panel = panel
        self.label = label
        return (panel, label)
    }
}
