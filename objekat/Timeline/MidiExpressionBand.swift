import SwiftUI
import AppKit
import Perception

/// The band of one expression (pitch bend, a controller, a pressure) under the notes of a piano roll. Same x axis as the
/// notes; the value climbs. A lane HOLDS: it is drawn as steps, which is what the instrument receives.
///
/// Gestures, the notes' own (@see PianoRollView): a double click on the background makes a point, on a point deletes it;
/// dragging a point moves it in time (snapped, ⌘ inverts the grid) and value (⇧ = fine); dragging the background traces a
/// passage, and a point grabbed inside it carries the whole passage. With the pencil on, a drag draws: one point per grid
/// cell crossed, or one every few pixels off the grid.
struct MidiExpressionBand: View {
    var viewModel: EditViewModel
    let object: SoundObject
    let kind: MidiExpressionKind
    let pixelsPerSecond: Double
    let secPerBeat: Double
    let width: Double
    let height: Double
    var onSeekToTime: (Double) -> Void = { _ in }

    private static let pad = 4.0
    /// Off the grid, the pencil lays a point every so many pixels.
    private static let pencilStep = 4.0

    private enum Drag {
        /// `orig`: the lane as it was; `moved`: which of its points travel; `range`: the passage that travels with them.
        case move(orig: [MidiExpressionPoint], moved: Set<Int>, grabbed: Int, range: MidiExpressionRange?, fine: FineAdjustTracker)
        case trace(anchor: Double)
        case draw(last: CGPoint)
    }
    @State private var drag: Drag? = nil
    @State private var readout: (p: CGPoint, value: Int)? = nil
    @State private var lastTap: (time: Date, loc: CGPoint) = (.distantPast, .zero)

    private var points: [MidiExpressionPoint] { object.midiExpressions.first { $0.kind == kind }?.points ?? [] }
    private var pxPerBeat: Double { secPerBeat * pixelsPerSecond }
    private var snapOn: Bool { viewModel.effectiveSnapEnabled && viewModel.effectiveSnapGrid > 0 }
    private var selected: MidiExpressionRange? {
        viewModel.midiExpressionRange.flatMap { $0.clipID == object.id && $0.kind == kind ? $0 : nil }
    }

    private func y(_ value: Int) -> Double {
        Self.pad + (1 - Double(value) / Double(kind.range.upperBound)) * (height - 2 * Self.pad)
    }
    private func value(atY y: Double) -> Int {
        let f = (1 - (y - Self.pad) / (height - 2 * Self.pad)).clamped(to: 0...1)
        let v = Int((f * Double(kind.range.upperBound)).rounded())
        // The bend's centre has to be reachable by hand.
        return kind == .pitchBend && abs(Double(v) - 8192) < 16383 * 0.03 ? 8192 : v
    }
    private func snapped(_ beat: Double, floor: Bool = false) -> Double {
        guard snapOn else { return beat }
        let g = viewModel.effectiveSnapGrid, f = (object.startTime + beat * secPerBeat) / g
        return ((floor ? f.rounded(.down) : f.rounded()) * g - object.startTime) / secPerBeat
    }
    private func beat(atX x: Double, floor: Bool = false) -> Double {
        snapped(x / pxPerBeat, floor: floor).clamped(to: 0...max(0, width / pxPerBeat))
    }
    /// The point under the hand, the nearest one.
    private func pointIndex(at p: CGPoint) -> Int? {
        let pts = points
        let near = pts.indices.map { i in (i, hypot(pts[i].beat * pxPerBeat - p.x, y(pts[i].value) - p.y)) }.min { $0.1 < $1.1 }
        guard let near, near.1 <= 7 else { return nil }
        return near.0
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    private var perceivedBody: some View {
        ZStack(alignment: .topLeading) {
            PerceivedCanvas { ctx, size in draw(ctx, size: size) }.allowsHitTesting(false)
            if let r = readout {
                Text(verbatim: label(r.value))
                    .font(.system(size: 9, weight: .medium)).monospacedDigit()
                    .padding(.horizontal, 3)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.2)))
                    .foregroundStyle(.white)
                    .offset(x: min(max(0, r.p.x + 8), max(0, width - 40)), y: min(max(0, r.p.y - 16), height - 14))
                    .allowsHitTesting(false)
            }
            Color.clear
                .contentShape(Rectangle())
                .spatialTapCompat { handleTap(at: $0) }
                .highPriorityGesture(
                    DragGesture(minimumDistance: viewModel.midiExpressionPencil ? 1 : 4)
                        .onChanged { handleDrag($0) }
                        .onEnded { _ in drag = nil; readout = nil }
                )
                .onContinuousHoverCompat { phase in
                    guard drag == nil, case .active(let p) = phase else { return }
                    TimelineCursorKeeper.set(viewModel.midiExpressionPencil ? .crosshair
                                             : pointIndex(at: p) != nil ? .openHand : .arrow)
                }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .background(Color.primary.opacity(0.05))
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.18)).frame(height: 0.5) }
        .clipped()
    }

    /// The value as musicians read it: the bend from its centre.
    private func label(_ v: Int) -> String { kind == .pitchBend ? (v > 8192 ? "+\(v - 8192)" : "\(v - 8192)") : "\(v)" }

    private func draw(_ ctx: GraphicsContext, size: CGSize) {
        if let r = selected {
            let x0 = r.from * pxPerBeat
            ctx.fill(Path(CGRect(x: x0, y: 0, width: max(1, (r.to - r.from) * pxPerBeat), height: size.height)),
                     with: .color(.accentColor.opacity(0.18)))
        }
        let base = y(kind.rest ?? 0)
        if kind == .pitchBend {
            ctx.fill(Path(CGRect(x: 0, y: base - 0.25, width: size.width, height: 0.5)), with: .color(.primary.opacity(0.25)))
        }
        let pts = points
        guard !pts.isEmpty else { return }
        // Only what falls inside the clip; the value in force at its edge comes from the points behind it.
        var line = Path(), fill = Path(), dots = Path(), picked = Path()
        var lastDot = -Double.infinity
        for i in pts.indices {
            let x0 = max(0, pts[i].beat * pxPerBeat)
            let x1 = min(size.width, i + 1 < pts.count ? pts[i + 1].beat * pxPerBeat : size.width)
            guard x1 >= x0, x0 <= size.width else { continue }
            let h = y(pts[i].value)
            if line.isEmpty { line.move(to: CGPoint(x: x0, y: h)) } else { line.addLine(to: CGPoint(x: x0, y: h)) }
            line.addLine(to: CGPoint(x: x1, y: h))
            fill.addRect(CGRect(x: x0, y: min(h, base), width: x1 - x0, height: abs(base - h)))
            guard pts[i].beat >= 0 else { continue }
            let box = CGRect(x: x0 - 2.5, y: h - 2.5, width: 5, height: 5)
            if selected?.contains(pts[i].beat) == true { picked.addEllipse(in: box.insetBy(dx: -1, dy: -1)) }
            // A dense passage (a wheel recorded) is a curve, not a string of beads.
            else if x0 - lastDot >= 6 { dots.addEllipse(in: box); lastDot = x0 }
        }
        ctx.fill(fill, with: .color(.accentColor.opacity(0.22)))
        ctx.stroke(line, with: .color(.accentColor), lineWidth: 1)
        ctx.fill(dots, with: .color(.accentColor))
        ctx.fill(picked, with: .color(.accentColor))
        ctx.stroke(picked, with: .color(.white), lineWidth: 1)   // the curve is blue too
    }

    // MARK: Gestures

    private func handleTap(at p: CGPoint) {
        viewModel.focusedMidiClipID = object.id
        let now = Date()
        let isDouble = now.timeIntervalSince(lastTap.time) < 0.35 && hypot(p.x - lastTap.loc.x, p.y - lastTap.loc.y) < 18
        lastTap = (now, p)
        if isDouble || viewModel.midiExpressionPencil {
            var pts = points
            if isDouble, let i = pointIndex(at: p) {
                pts.remove(at: i)
            } else {
                let b = beat(atX: p.x, floor: true)
                pts.removeAll { abs($0.beat - b) < 1e-6 }
                pts.append(.init(beat: b, value: value(atY: p.y)))
            }
            viewModel.beginMidiNoteEdit()
            viewModel.setMidiExpressionPoints(pts, kind: kind, inClip: object.id)
            return
        }
        viewModel.select(object.id, additive: false)
        if let i = pointIndex(at: p) {
            let b = points[i].beat
            viewModel.selectMidiExpression(.init(clipID: object.id, kind: kind, from: b, to: b))
        } else {
            // The background: nothing selected, and the playback cursor goes there, as in the notes.
            viewModel.selectedMidiNoteIDs = []
            viewModel.selectMidiExpression(nil)
            viewModel.focusedMidiClipID = object.id
            onSeekToTime(max(0, object.startTime + snapped(p.x / pxPerBeat) * secPerBeat))
        }
    }

    private func handleDrag(_ g: DragGesture.Value) {
        if drag == nil {
            viewModel.focusedMidiClipID = object.id
            if viewModel.midiExpressionPencil {
                viewModel.beginMidiNoteEdit()
                drag = .draw(last: g.startLocation)
            } else if let i = pointIndex(at: g.startLocation) {
                let pts = points
                var moved: Set<Int> = [i]
                var range: MidiExpressionRange? = nil
                if let r = selected, r.contains(pts[i].beat) {
                    range = r
                    moved = Set(pts.indices.filter { r.contains(pts[$0].beat) })
                } else {
                    viewModel.selectMidiExpression(nil)
                }
                viewModel.beginMidiNoteEdit()
                drag = .move(orig: pts, moved: moved, grabbed: i, range: range,
                             fine: FineAdjustTracker(fine: NSEvent.modifierFlags.contains(.shift)))
            } else {
                drag = .trace(anchor: beat(atX: g.startLocation.x))
            }
        }
        switch drag {
        case .trace(let a):
            let b = beat(atX: g.location.x)
            viewModel.selectMidiExpression(.init(clipID: object.id, kind: kind, from: min(a, b), to: max(a, b)))
        case .move(let orig, let moved, let grabbed, let range, let fine):
            let dx = g.location.x - g.startLocation.x
            let dy = fine.effective(g.location.y - g.startLocation.y, fine: NSEvent.modifierFlags.contains(.shift))
            let first = moved.map { orig[$0].beat }.min() ?? 0
            // ⌘ held at the press is the grid's inversion, as everywhere; a travel of time only past a few pixels, so
            // that a change of value alone does not bring an off-grid point onto the grid.
            let db = abs(dx) < 4 ? 0 : max(-first, snapped(orig[grabbed].beat + dx / pxPerBeat) - orig[grabbed].beat)
            let target = value(atY: y(orig[grabbed].value) + dy)
            let dv = abs(dy) < 1 ? 0 : target - orig[grabbed].value
            let travelled = moved.sorted().map { MidiExpressionPoint(beat: orig[$0].beat + db, value: (orig[$0].value + dv).clamped(to: kind.range)) }
            let still = orig.indices.filter { !moved.contains($0) }.map { orig[$0] }
                .filter { p in !travelled.contains { abs($0.beat - p.beat) < 1e-6 } }
            viewModel.setMidiExpressionPoints(still + travelled, kind: kind, inClip: object.id)
            if var r = range {
                r.from += db; r.to += db
                viewModel.selectMidiExpression(r)
            }
            let shown = (orig[grabbed].value + dv).clamped(to: kind.range)
            readout = (CGPoint(x: (orig[grabbed].beat + db) * pxPerBeat, y: y(shown)), shown)
        case .draw(let last):
            stroke(from: last, to: g.location)
            drag = .draw(last: g.location)
            readout = (g.location, value(atY: g.location.y))
        case nil: break
        }
    }

    /// The pencil from one place of the hand to the next: the points over the stretch are replaced by the line drawn.
    private func stroke(from a: CGPoint, to b: CGPoint) {
        let (l, r) = a.x <= b.x ? (a, b) : (b, a)
        let step = snapOn ? viewModel.effectiveSnapGrid / secPerBeat : Self.pencilStep / pxPerBeat
        guard step > 0 else { return }
        var drawn: [MidiExpressionPoint] = []
        // The cells crossed, the hand's own included. Each takes the value the line has in it, the hand's in its cell.
        var t = snapOn ? beat(atX: l.x, floor: true) : (l.x / pxPerBeat / step).rounded(.down) * step
        let end = r.x / pxPerBeat
        while t <= end + 1e-9, drawn.count < 4000 {
            let x = ((t + step / 2) * pxPerBeat).clamped(to: l.x...max(l.x, r.x))
            let f = r.x - l.x < 0.5 ? 1 : (x - l.x) / (r.x - l.x)
            let h = r.x - l.x < 0.5 ? b.y : l.y + (r.y - l.y) * f
            if t >= -1e-9, t * pxPerBeat < width { drawn.append(.init(beat: max(0, t), value: value(atY: h))) }
            t += step
        }
        guard let from = drawn.first?.beat, let to = drawn.last?.beat else { return }
        let kept = points.filter { $0.beat < from - 1e-6 || $0.beat >= to + step - 1e-6 }
        viewModel.setMidiExpressionPoints(kept + drawn, kind: kind, inClip: object.id)
    }
}
