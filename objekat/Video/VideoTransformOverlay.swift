import AppKit
import QuartzCore

// MARK: - The handles of the Transform effect, over the preview (I-VID-11)
//
// Shown while the window of a Transform is open and its picture shows: the frame of the picture, a knob at
// each corner, one at each side when the padlock is open, one to turn. Their geometry and what a pull gives
// are `VideoTransformHandles` (pure). Away from them the click goes through to the preview, which moves and
// resizes its window as before.

@MainActor
final class VideoTransformOverlay: NSView {

    private weak var session: ObjekatSession?
    private let frameLayer = CAShapeLayer(), knobLayer = CAShapeLayer()
    private var timer: Timer?
    private(set) var handles: VideoTransformHandles?
    private var target: (object: UUID, effect: UUID)?

    init(session: ObjekatSession, frame: NSRect) {
        self.session = session
        super.init(frame: frame)
        wantsLayer = true
        for l in [frameLayer, knobLayer] {
            l.strokeColor = NSColor.white.cgColor
            l.fillColor = nil
            l.lineWidth = 1
            l.shadowColor = NSColor.black.cgColor
            l.shadowOpacity = 0.8
            l.shadowRadius = 1.5
            l.shadowOffset = .zero
            layer?.addSublayer(l)
        }
        knobLayer.fillColor = NSColor.white.cgColor
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// Follows the document and the clock while a Transform's window is open; nothing runs otherwise.
    func sync() {
        let wanted = window?.isVisible == true && VideoEffectEditorWindow.openTransform != nil
        if wanted, timer == nil {
            let t = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if !wanted {
            timer?.invalidate(); timer = nil
        }
        refresh()
    }

    private func refresh() {
        var found: VideoTransformHandles?
        target = nil
        if let session, window?.isVisible == true, let open = VideoEffectEditorWindow.openTransform {
            let vm = session.viewModel
            if !vm.isLoadingProject {
                let layers = VideoResolver.layers(at: session.displayedPosition, in: vm.videoObjectIndex)
                found = VideoTransformHandles.find(open.effect, in: layers, canvas: bounds.size) { l in
                    vm.find(id: l.objectID)?.video.map { CGSize(width: $0.pixelSize.width, height: $0.pixelSize.height) }
                }
                if found != nil { target = open }
            }
        }
        guard found != handles || frameLayer.frame != bounds else { return }
        handles = found
        draw()
    }

    private func draw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frameLayer.frame = bounds; knobLayer.frame = bounds
        let lines = CGMutablePath(), knobs = CGMutablePath()
        if let h = handles {
            lines.addLines(between: h.outline)
            lines.closeSubpath()
            for k in h.knobs(in: bounds) {
                let r: CGFloat = k.grip == .rotation ? 5 : 4
                let box = CGRect(x: k.at.x - r, y: k.at.y - r, width: 2 * r, height: 2 * r)
                if k.grip == .rotation { knobs.addEllipse(in: box) } else { knobs.addRect(box) }
            }
        }
        frameLayer.path = lines
        knobLayer.path = knobs
        CATransaction.commit()
    }

    override func layout() { super.layout(); refresh() }

    /// A knob wins over the window's own edge; the picture's middle does not.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        guard let h = handles, let g = h.grip(at: p, in: bounds) else { return nil }
        if g == .body, let v = superview as? VideoMetalView, !v.isFullScreen, !v.grip(at: p).isEmpty { return nil }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        let start = convert(event.locationInWindow, from: nil)
        guard let window, let session, let h = handles, let target, let g = h.grip(at: start, in: bounds) else { return }
        if event.clickCount == 2, g == .body { (superview as? VideoMetalView)?.onToggleFullScreen?(); return }
        let vm = session.viewModel
        var isPulling = false
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if e.type == .leftMouseUp { break }
            let p = convert(e.locationInWindow, from: nil)
            guard isPulling || hypot(p.x - start.x, p.y - start.y) > 2 else { continue }
            let t = h.pulled(g, from: start, to: p, fine: e.modifierFlags.contains(.shift))
            if !isPulling { isPulling = true; vm.beginVideoEffectEdit() }
            vm.setVideoTransform(target.effect, of: target.object, t, from: h.transform)
            refresh()
        }
        if isPulling { vm.endVideoTransformEdit(target.effect, of: target.object, from: h.transform) }
    }
}
