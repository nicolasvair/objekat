import SwiftUI
import AppKit
import Perception

/// The velocities of a clip's notes, in the band under them (@see MidiVelocityBand for the rules, MidiExpressionBand for
/// the band's other tenant). Dragging a bar changes its note, with the whole selection when the note is in it (⇧ = fine);
/// with the pencil on, a drag draws over the bars it crosses. A click selects the note, on the background it moves the cursor.
struct MidiVelocityBandView: View {
    var viewModel: EditViewModel
    let object: SoundObject
    let pixelsPerSecond: Double
    let secPerBeat: Double
    let width: Double
    let height: Double
    var onSeekToTime: (Double) -> Void = { _ in }

    private static let pad = 4.0
    private static let reach = 6.0      // points

    private enum Drag {
        case move(origs: [UUID: Int], grabbed: UUID, start: Double, fine: FineAdjustTracker)
        case draw(last: CGPoint)
        case idle
    }
    @State private var drag: Drag? = nil
    @State private var readout: (p: CGPoint, value: Int)? = nil

    private var pxPerBeat: Double { secPerBeat * pixelsPerSecond }
    private var bars: [MidiVelocityBand.Bar] {
        let end = width / pxPerBeat
        return object.midiNotes.filter { $0.startBeat >= -1e-9 && $0.startBeat < end }
            .map { .init(id: $0.id, beat: $0.startBeat, velocity: $0.velocity) }
    }
    private func y(_ v: Double) -> Double { Self.pad + (1 - v / 127) * (height - 2 * Self.pad) }
    private func value(atY y: Double) -> Double { ((1 - (y - Self.pad) / (height - 2 * Self.pad)) * 127).clamped(to: 0...127) }
    private func bar(at p: CGPoint) -> MidiVelocityBand.Bar? {
        MidiVelocityBand.bar(at: p.x / pxPerBeat, value: Int(value(atY: p.y)), reach: Self.reach / pxPerBeat, among: bars,
                             selected: viewModel.selectedMidiNoteIDs)
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    private var perceivedBody: some View {
        let bars = self.bars, selected = viewModel.selectedMidiNoteIDs
        let off = Set(object.midiNotes.filter { $0.disabled }.map(\.id))
        let px = pxPerBeat
        return ZStack(alignment: .topLeading) {
            PerceivedCanvas { ctx, _ in
                for b in bars {
                    let x = b.beat * px, top = y(Double(b.velocity))
                    let c: Color = off.contains(b.id) ? .secondary.opacity(0.5) : selected.contains(b.id) ? .white : .accentColor
                    ctx.fill(Path(CGRect(x: x, y: top, width: 1.5, height: max(0, height - top))), with: .color(c.opacity(0.7)))
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 2, y: top - 2.5, width: 5, height: 5)), with: .color(c))
                }
            }.allowsHitTesting(false)
            if let r = readout {
                Text(verbatim: "\(r.value)")
                    .font(.system(size: 9, weight: .medium)).monospacedDigit()
                    .padding(.horizontal, 3)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.2)))
                    .foregroundStyle(.white)
                    .offset(x: min(max(0, r.p.x + 8), max(0, width - 40)), y: min(max(0, r.p.y - 16), height - 14))
                    .allowsHitTesting(false)
            }
            Color.clear
                .contentShape(Rectangle())
                .spatialTapCompat { handleTap(at: $0) }
                .highPriorityGesture(
                    DragGesture(minimumDistance: viewModel.midiExpressionPencil ? 1 : 3)
                        .onChanged { handleDrag($0) }
                        .onEnded { _ in drag = nil; readout = nil }
                )
                .onContinuousHoverCompat { phase in
                    guard drag == nil, case .active(let p) = phase else { return }
                    TimelineCursorKeeper.set(viewModel.midiExpressionPencil ? .crosshair : bar(at: p) != nil ? .resizeUpDown : .arrow)
                }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .background(Color.primary.opacity(0.05))
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.18)).frame(height: 0.5) }
        .clipped()
    }

    // MARK: Gestures

    private func handleTap(at p: CGPoint) {
        viewModel.focusedMidiClipID = object.id
        viewModel.select(object.id, additive: false)
        viewModel.focusedMidiClipID = object.id
        if let b = bar(at: p) {
            if NSEvent.modifierFlags.contains(.shift) { viewModel.selectedMidiNoteIDs.formSymmetricDifference([b.id]) }
            else { viewModel.selectedMidiNoteIDs = [b.id] }
        } else {
            viewModel.selectedMidiNoteIDs = []
            onSeekToTime(max(0, object.startTime + p.x / pixelsPerSecond))
        }
    }

    private func handleDrag(_ g: DragGesture.Value) {
        if drag == nil {
            viewModel.focusedMidiClipID = object.id
            if viewModel.midiExpressionPencil {
                viewModel.beginMidiNoteEdit()
                drag = .draw(last: g.startLocation)
            } else if let b = bar(at: g.startLocation) {
                if !viewModel.selectedMidiNoteIDs.contains(b.id) { viewModel.selectedMidiNoteIDs = [b.id] }
                let carried = viewModel.selectedMidiNoteIDs
                let origs = Dictionary(uniqueKeysWithValues: object.midiNotes.filter { carried.contains($0.id) }.map { ($0.id, $0.velocity) })
                viewModel.beginMidiNoteEdit()
                drag = .move(origs: origs, grabbed: b.id, start: g.startLocation.y,
                             fine: FineAdjustTracker(fine: NSEvent.modifierFlags.contains(.shift)))
            } else {
                drag = .idle
            }
        }
        switch drag {
        case .move(let origs, let grabbed, let start, let fine):
            let travel = fine.effective(start - g.location.y, fine: NSEvent.modifierFlags.contains(.shift))
            let new = MidiVelocityBand.moved(origs, by: Int((travel / (height - 2 * Self.pad) * 127).rounded()))
            viewModel.setMidiVelocities(new, inClip: object.id)
            if let v = new[grabbed] { readout = (g.location, v) }
        case .draw(let last):
            let new = MidiVelocityBand.drawn(from: (last.x / pxPerBeat, value(atY: last.y)),
                                             to: (g.location.x / pxPerBeat, value(atY: g.location.y)), reach: 0.5 / pxPerBeat, over: bars)
            viewModel.setMidiVelocities(new, inClip: object.id)
            drag = .draw(last: g.location)
            readout = (g.location, Int(value(atY: g.location.y).rounded()))
        case .idle, nil: break
        }
    }
}
