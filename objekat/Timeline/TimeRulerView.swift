import SwiftUI
import AppKit

// MARK: - Ruler

struct TimeRulerView: View {
    let totalDuration: Double
    let pixelsPerSecond: Double
    let height: Double
    let snapEnabled: Bool
    let grid: SnapGrid
    // loopRegion / loopModeEnabled reflect Objekat's state (the user's intent),
    // not the engine's internal state.
    var loopRegion: ClosedRange<Double>? = nil
    var loopModeEnabled: Bool = false
    var onLoopRegionChanged: ((ClosedRange<Double>) -> Void)? = nil
    /// The hand let go of a loop marker (after the last `onLoopRegionChanged` of the drag).
    var onLoopRegionDragEnded: (() -> Void)? = nil
    var gridMode: GridMode = .time
    var scrollOffsetX: CGFloat = 0
    var viewportWidth: CGFloat = 0

    private var loopColor: Color { LoopRangeMarkersView.loopColor }

    var body: some View {
        ZStack(alignment: .topLeading) {
        Canvas { context, size in
            // The visible window in x: we only draw ticks and labels that are on screen.
            let visX0 = Double(scrollOffsetX) - 1
            let visX1 = viewportWidth > 0
                ? Double(scrollOffsetX) + Double(viewportWidth) + 1
                : Double.greatestFiniteMagnitude
            context.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .color(Color(nsColor: .windowBackgroundColor))
            )

            // Loop band (background)
            if let lr = loopRegion {
                let x0 = lr.lowerBound * pixelsPerSecond
                let x1 = lr.upperBound * pixelsPerSecond
                let bandRect = CGRect(x: x0, y: 0, width: x1 - x0, height: height)
                context.fill(Path(bandRect),
                             with: .color(loopColor.opacity(loopModeEnabled ? 0.18 : 0.07)))
            }

            let t0 = max(0, visX0 / pixelsPerSecond), t1 = min(totalDuration, visX1 / pixelsPerSecond)
            let lines = grid.lines(from: t0, to: t1)
            func stroke(_ x: Double, _ top: Double, _ bottom: Double, _ color: Color, _ width: Double) {
                var p = Path()
                p.move(to: CGPoint(x: x, y: height * top))
                p.addLine(to: CGPoint(x: x, y: height * bottom))
                context.stroke(p, with: .color(color), lineWidth: width)
            }

            // Snap grid (light lines behind the ticks)
            if snapEnabled && gridMode == .time {
                for l in lines { stroke(l.time * pixelsPerSecond, 0, 1, .accentColor.opacity(0.18), 0.5) }
            }

            // Musical grid (bars / beats) — BPM mode, the LOWER zone (continuous with the clips): the lines the grid
            // itself has, so the ruler and the timeline never part. The number and the time go with the MAJOR bars.
            // Only the bars that carry a time label screen the upper zone's graduations.
            var barXPositions: [Double] = []
            if gridMode == .bpm {
                // A label starts at its bar and reaches into the screen from up to 60 px on its left.
                for l in grid.lines(from: max(0, t0 - 60 / pixelsPerSecond), to: t1) {
                    let x = l.time * pixelsPerSecond
                    switch l.kind {
                    case .bar(let number, let major):
                        stroke(x, 0.54, 1, .primary.opacity(0.45), 1)
                        guard major else { break }
                        barXPositions.append(x)
                        context.draw(Text(verbatim: "\(number)").font(.system(size: 9).monospacedDigit()).foregroundColor(.secondary),
                                     at: CGPoint(x: x + 3, y: height * 0.55), anchor: .topLeading)
                        stroke(x, 0.06, 0.43, .primary.opacity(0.28), 1)
                        context.draw(Text(verbatim: Self.timeLabel(l.time)).font(.system(size: 9).monospacedDigit()).foregroundColor(Color.secondary.opacity(0.5)),
                                     at: CGPoint(x: x + 3, y: height * 0.05), anchor: .topLeading)
                    case .ghostBar:    stroke(x, 0.78, 1, .primary.opacity(0.16), 0.5)
                    case .halfBar:     stroke(x, 0.62, 1, .secondary.opacity(0.28), 0.5)
                    case .beat:        stroke(x, 0.68, 1, .secondary.opacity(0.3), 0.5)
                    case .halfBeat:    stroke(x, 0.82, 1, .secondary.opacity(0.18), 0.5)
                    case .quarterBeat: stroke(x, 0.89, 1, .secondary.opacity(0.12), 0.5)
                    case .major, .fine: break
                    }
                }
            }

            // Time grid. Time mode: the full-height zone, normal opacity.
            // BPM mode:  the upper zone (0→43 %), slightly greyed (the background).
            // A natural gap 43 %→54 % separates the two zones visually without a line.
            let isBpm = gridMode == .bpm
            // In time mode: the grid's own intervals (the same source as the canvas plus snap).
            // In bpm mode:  the upper zone always shows a secondary time grid.
            let evenSteps: (fine: Double, major: Double) = {
                if case .even(let fine, let major) = grid { return (fine, major) }
                return (1, 1)
            }()
            let tickInterval: Double = isBpm
                ? TimeLadder.interval(pixelsPerSecond: pixelsPerSecond, minPx: 10.0)
                : evenSteps.fine
            let labelInterval: Double = isBpm
                ? TimeLadder.interval(pixelsPerSecond: pixelsPerSecond, minPx: 40.0)
                : evenSteps.major
            let totalTicks    = Int(totalDuration / tickInterval) + 1
            let tickBottom   = isBpm ? height * 0.43 : height
            let majorOpacity = isBpm ? 0.28 : 0.60
            let minorOpacity = isBpm ? 0.13 : 0.30

            for i in 0...totalTicks {
                let t = Double(i) * tickInterval
                let x = t * pixelsPerSecond
                guard x <= totalDuration * pixelsPerSecond + 1 else { break }
                if x < visX0 || x > visX1 { continue }

                let isLabel: Bool = {
                    guard labelInterval > tickInterval else { return true }
                    let ratio = t / labelInterval
                    return abs(ratio - ratio.rounded()) < 0.01
                }()

                let tickTop = isBpm
                    ? (isLabel ? height * 0.06 : height * 0.22)
                    : (isLabel ? height * 0.25 : height * 0.55)

                var tick = Path()
                tick.move(to: CGPoint(x: x, y: tickTop))
                tick.addLine(to: CGPoint(x: x, y: tickBottom))
                context.stroke(tick,
                               with: .color(.secondary.opacity(isLabel ? majorOpacity : minorOpacity)),
                               lineWidth: isLabel ? 1 : 0.5)

                let isNearBar = isBpm && barXPositions.contains(where: { abs($0 - x) < 20 })
                if isLabel && !isNearBar {
                    let labelStr = Self.timeLabel(t)
                    let label = Text(labelStr)
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundColor(isBpm ? Color.secondary.opacity(0.5) : Color.secondary)
                    context.draw(label, at: CGPoint(x: x + 3, y: height * 0.05), anchor: .topLeading)
                }
            }

            // The loop's I (In) and O (Out) markers
            if let lr = loopRegion {
                let alpha: Double = loopModeEnabled ? 1.0 : 0.45
                let markerColor = loopColor.opacity(alpha)
                drawLoopMarker(context: context, x: lr.lowerBound * pixelsPerSecond,
                               height: height, color: markerColor, isIn: true)
                drawLoopMarker(context: context, x: lr.upperBound * pixelsPerSecond,
                               height: height, color: markerColor, isIn: false)
            }
        }
        .frame(width: totalDuration * pixelsPerSecond, height: height)

        // An NSView overlay for dragging the loop markers.
        // It uses hitTest so as to intercept clicks only near the markers (±12 px),
        // letting every other event through to the ScrollView.
        if loopRegion != nil {
            LoopMarkerDragSurface(
                loopRegion: loopRegion,
                pixelsPerSecond: pixelsPerSecond,
                snapEnabled: snapEnabled,
                grid: grid,
                onRegionChanged: { onLoopRegionChanged?($0) },
                onDragEnded: { onLoopRegionDragEnded?() }
            )
            .frame(width: totalDuration * pixelsPerSecond, height: height)
        }
        } // ZStack
        .frame(width: totalDuration * pixelsPerSecond, height: height)
    }

    private func drawLoopMarker(context: GraphicsContext, x: Double, height: Double,
                                color: Color, isIn: Bool) {
        let flagH: Double = height * 0.52
        let flagW: Double = 7
        // A vertical line
        var line = Path()
        line.move(to: CGPoint(x: x, y: 0))
        line.addLine(to: CGPoint(x: x, y: flagH))
        context.stroke(line, with: .color(color), lineWidth: 1.5)

        // A triangular flag pointing in the loop's direction
        var flag = Path()
        if isIn {
            flag.move(to: CGPoint(x: x, y: 0))
            flag.addLine(to: CGPoint(x: x + flagW, y: 0))
            flag.addLine(to: CGPoint(x: x, y: flagH * 0.55))
        } else {
            flag.move(to: CGPoint(x: x, y: 0))
            flag.addLine(to: CGPoint(x: x - flagW, y: 0))
            flag.addLine(to: CGPoint(x: x, y: flagH * 0.55))
        }
        flag.closeSubpath()
        context.fill(flag, with: .color(color))

        // The 'I' / 'O' label
        let label = Text(verbatim: isIn ? "I" : "O")
            .font(.system(size: 9, weight: .bold).monospacedDigit())
            .foregroundColor(color)
        let labelX = isIn ? x + flagW + 2 : x - flagW - 2
        context.draw(label, at: CGPoint(x: labelX, y: flagH * 0.25),
                     anchor: isIn ? .leading : .trailing)
    }

    private static func timeLabel(_ t: Double) -> String {
        if t >= 60 { return "\(Int(t / 60)):\(String(format: "%02d", Int(t) % 60))" }
        if t >= 1 { return t - t.rounded(.down) < 0.001 ? "\(Int(t.rounded()))s" : String(format: "%.1f", t).replacingOccurrences(of: ".0", with: "") + "s" }
        return t > 0 ? "\(Int((t * 1000).rounded()))ms" : "0s"
    }
}

// MARK: - LoopMarkerDragSurface
//
// An NSViewRepresentable placed as an overlay on the ruler.
// hitTest returns nil everywhere EXCEPT within 12 px of a loop marker,
// which lets the ScrollView capture the events away from the markers.
// The drag is handled through mouseDown/mouseDragged/mouseUp, reliable where SwiftUI's
// DragGesture loses the competition against NSScrollView.

private struct LoopMarkerDragSurface: NSViewRepresentable {
    var loopRegion: ClosedRange<Double>?
    var pixelsPerSecond: Double
    var snapEnabled: Bool
    var grid: SnapGrid
    var onRegionChanged: (ClosedRange<Double>) -> Void
    var onDragEnded: () -> Void = {}

    func makeNSView(context: Context) -> MarkerView { MarkerView() }

    func updateNSView(_ v: MarkerView, context: Context) {
        v.loopRegion     = loopRegion
        v.pixelsPerSecond = pixelsPerSecond
        v.snapEnabled    = snapEnabled
        v.grid           = grid
        v.onRegionChanged = onRegionChanged
        v.onDragEnded    = onDragEnded
        v.needsDisplay   = true
    }

    final class MarkerView: NSView {
        var loopRegion: ClosedRange<Double>? = nil
        var pixelsPerSecond: Double = 100
        var snapEnabled: Bool = false
        var grid: SnapGrid = .even(fine: 1, major: 1)
        var onRegionChanged: ((ClosedRange<Double>) -> Void)? = nil
        var onDragEnded: (() -> Void)? = nil

        private let hitRadius: Double = 12
        private var dragState: DragState? = nil
        // NSEvent monitors — the same pattern as TimelineKeyHandler.
        // SwiftUI intercepts the mouseDowns before AppKit routes them through hitTest,
        // so we short-circuit by listening straight at application level.
        private var monitorDown: Any? = nil
        private var monitorDrag: Any? = nil
        private var monitorUp:   Any? = nil

        private struct DragState {
            enum Marker { case loopIn, loopOut }
            let marker: Marker
            let baseBound: Double
            let startX: CGFloat
        }

        override var isFlipped: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { registerMonitors() } else { removeMonitors() }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { removeMonitors() }
            super.viewWillMove(toWindow: newWindow)
        }

        private func registerMonitors() {
            removeMonitors()

            monitorDown = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self else { return event }
                // App-wide monitor: a click in ANOTHER window (a script canvas's) is converted with this
                // view's own matrix and would land on a loop marker that is not under it.
                guard event.window === self.window else { return event }
                let loc = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(loc), let r = self.loopRegion else { return event }
                let inX  = CGFloat(r.lowerBound * self.pixelsPerSecond)
                let outX = CGFloat(r.upperBound * self.pixelsPerSecond)
                let hr   = CGFloat(self.hitRadius)
                if abs(loc.x - inX) < hr {
                    self.dragState = DragState(marker: .loopIn,  baseBound: r.lowerBound, startX: loc.x)
                    return nil
                } else if abs(loc.x - outX) < hr {
                    self.dragState = DragState(marker: .loopOut, baseBound: r.upperBound, startX: loc.x)
                    return nil
                }
                return event
            }

            monitorDrag = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
                guard let self, let ds = self.dragState, let r = self.loopRegion else { return event }
                let x     = self.convert(event.locationInWindow, from: nil).x
                let delta = Double(x - ds.startX) / self.pixelsPerSecond
                var newBound = max(0, ds.baseBound + delta)
                if self.snapEnabled { newBound = self.grid.nearest(to: newBound) }
                let newRegion: ClosedRange<Double>
                switch ds.marker {
                case .loopIn:  newRegion = min(newBound, r.upperBound - 0.05)...r.upperBound
                case .loopOut: newRegion = r.lowerBound...max(newBound, r.lowerBound + 0.05)
                }
                DispatchQueue.main.async { self.onRegionChanged?(newRegion) }
                return nil
            }

            monitorUp = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
                guard let self else { return event }
                if self.dragState != nil {
                    self.dragState = nil
                    // After the drag's last (asynchronous) region change
                    DispatchQueue.main.async { self.onDragEnded?() }
                    return nil
                }
                return event
            }
        }

        private func removeMonitors() {
            [monitorDown, monitorDrag, monitorUp].compactMap { $0 }.forEach { NSEvent.removeMonitor($0) }
            monitorDown = nil; monitorDrag = nil; monitorUp = nil
        }

        // hitTest is kept only for the resizeLeftRight cursor.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let r = loopRegion else { return nil }
            let inX  = r.lowerBound * pixelsPerSecond
            let outX = r.upperBound * pixelsPerSecond
            if abs(Double(point.x) - inX)  < hitRadius { return self }
            if abs(Double(point.x) - outX) < hitRadius { return self }
            return nil
        }

        override func resetCursorRects() {
            guard let r = loopRegion else { return }
            let h = bounds.height; let hr = CGFloat(hitRadius)
            let inX  = CGFloat(r.lowerBound * pixelsPerSecond)
            let outX = CGFloat(r.upperBound * pixelsPerSecond)
            addCursorRect(CGRect(x: inX  - hr, y: 0, width: hr * 2, height: h), cursor: .resizeLeftRight)
            addCursorRect(CGRect(x: outX - hr, y: 0, width: hr * 2, height: h), cursor: .resizeLeftRight)
        }
    }
}

// MARK: - HoverTracker

// A transparent overlay that captures mouseMoved through an NSTrackingArea (rock-solid macOS)
// without intercepting clicks (hitTest returns nil). A way round the SwiftUI bug where
// .onContinuousHover on multiple .offset views only fires on entry, not continuously.
struct HoverTracker: NSViewRepresentable {
    /// Not the timeline's: a surface that borrows its cursors (@see TimelineCursorKeeper.guest).
    var isGuest = false
    var onHover: (CGPoint?) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = TrackerView()
        v.isGuest = isGuest
        v.onHover = onHover
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let v = nsView as? TrackerView else { return }
        v.onHover = onHover
    }

    final class TrackerView: NSView, TimelineCursorClaiming {
        var onHover: ((CGPoint?) -> Void)?
        var isGuest = false
        private var trackingArea: NSTrackingArea?

        override var isFlipped: Bool { true }  // SwiftUI-compatible coordinates (origin top-left)

        // Transparent to hit-testing → clicks pass through to the SoundBlockViews underneath.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            // A single zone, laid once and for all: `.inVisibleRect` makes it follow the view
            // on its own, and remaking it on every call served no purpose.
            guard trackingArea == nil else { return }
            let t = NSTrackingArea(
                rect: bounds,
                options: [.activeInActiveApp, .mouseMoved, .mouseEnteredAndExited,
                          .inVisibleRect],
                owner: self, userInfo: nil
            )
            addTrackingArea(t)
            trackingArea = t
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.acceptsMouseMovedEvents = true
            // This view covers the whole timeline: it serves as a mark for `TimelineCursorKeeper`
            // to know that it really is the one with the cursor (several project windows can be
            // open). On leaving, it hands back.
            MainActor.assumeIsolated {
                if isGuest {
                    if window == nil { leaveGuest() }
                } else if window != nil {
                    TimelineCursorKeeper.host = self
                } else if TimelineCursorKeeper.host === self {
                    TimelineCursorKeeper.relinquish()
                    TimelineCursorKeeper.host = nil
                }
            }
        }

        private func leaveGuest() {
            guard TimelineCursorKeeper.guest === self else { return }
            TimelineCursorKeeper.relinquish()
            TimelineCursorKeeper.guest = nil
        }

        override func mouseMoved(with event: NSEvent) {
            if isGuest { TimelineCursorKeeper.guest = self }
            lastLocation = event.locationInWindow
            onHover?(convert(event.locationInWindow, from: nil))
            syncCursorClaim()
        }
        override func mouseEntered(with event: NSEvent) {
            if isGuest { TimelineCursorKeeper.guest = self }
            lastLocation = event.locationInWindow
            onHover?(convert(event.locationInWindow, from: nil))
            syncCursorClaim()
        }
        override func mouseExited(with event: NSEvent) {
            lastLocation = nil
            onHover?(nil)
            dropCursorClaim()
            if isGuest { leaveGuest() }
        }

        /// The test door of `input.hover` (@see InputSynth): what `mouseMoved` / `mouseExited` do,
        /// minus the mouse. A synthetic scroll does not feed the tracking area, and the timeline
        /// only zooms under a hover — so a script sets it here. `point` is in this view's own
        /// (canvas) coordinates; nil = the pointer has left.
        func simulateHover(at point: CGPoint?) {
            if let point {
                lastLocation = convert(point, to: nil)
                onHover?(point)
                syncCursorClaim()
            } else {
                lastLocation = nil
                onHover?(nil)
                dropCursorClaim()
            }
        }

        // MARK: - Claiming the cursor from AppKit
        //
        // With no claimant for the point under the mouse, AppKit puts the arrow back on every window
        // update (@see CursorClaim). This view cannot claim on its own: its `hitTest` returns `nil`
        // so as to let clicks through.
        //
        // The claim is refreshed on every mouse movement AND on every change of wanted cursor:
        // both sources are needed, since the cursor can be decided AFTER the movement that caused
        // it — which is the case for the piano roll and the automation bands, which set theirs from
        // their own SwiftUI hover.
        private lazy var claim = CursorClaim {
            MainActor.assumeIsolated {
                TimelineCursorKeeper.owned ? TimelineCursorKeeper.current : nil
            }
        }
        private var lastLocation: NSPoint?

        func syncCursorClaim() {
            guard TimelineCursorKeeper.owned, let loc = lastLocation else { dropCursorClaim(); return }
            claim.post(from: self, at: loc)
        }

        func dropCursorClaim() { claim.drop() }
    }
}


/// The time selection traced in the ruler, drawn as one band from just below the time numbers to
/// the bottom of the header (ruler and marker rows), so it reads as a continuation of the
/// selection in the lanes. Pure display: no hit-testing. The header lives in content coordinates
/// horizontally (it scrolls with the canvas) and is pinned vertically by its parent, so the
/// band needs no scroll value.
struct RulerSelectionBand: View {
    let range: ClosedRange<Double>
    let pixelsPerSecond: Double
    /// Distances from the header's top edge.
    let top: Double
    let bottom: Double

    var body: some View {
        let x0 = range.lowerBound * pixelsPerSecond
        let x1 = range.upperBound * pixelsPerSecond
        let h = max(0, bottom - top)
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(TimeSelection.overlayColor)
                .frame(width: max(0, x1 - x0), height: h)
                .offset(x: x0, y: top)
            // Crisp 1 px edges.
            ForEach(0..<2, id: \.self) { i in
                let x = i == 0 ? x0 : x1
                Rectangle()
                    .fill(TimeSelection.edgeColor)
                    .frame(width: 1, height: h)
                    .offset(x: x.rounded(.down), y: top)
            }
        }
        .allowsHitTesting(false)
    }
}
