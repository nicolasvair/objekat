import SwiftUI
import AppKit
import Perception

/// The piano roll for editing a MIDI clip's notes, unfolded INLINE under the clip (in the band
/// of sub-lanes `SoundObject.expandedSpan` reserves). Rendered as an overlay positioned by
/// `TimelineView`; its width = the clip's, its height = the reserved band.
///
/// Conventions (see project_midi_integration):
/// - The height PER NOTE = the global `pianoRollRowHeight` state (the band's zoom +/-),
///   DECOUPLED from the band's height: the number of visible rows follows from the band's height
///   (⌥R/⌥T grows the band → more notes, the size per note unchanged). The default window is around C3.
/// - A control band at the bottom: oct +/- (moves the view), crop (present pitches only, per
///   clip), zoom +/- (the height per note). See `controlStrip`.
/// - Local geometry: x=0 = the clip's start; time in beats at the current tempo.
/// - Creating = a double click on the background; deleting = a double click on a note;
///   the left/right handles = resize (the whole SELECTION: every selected note takes the grabbed
///   note's travel on the same edge, @see PianoRollResize); ⌘+a vertical drag on the body =
///   velocity (⇧ on top = fine);
///   dragging the body = moving (pitch plus time).
/// - MPE, with the bend shown: the curves take what is on them, everything above holds elsewhere (@see MidiCurveLayer.Hands).
/// - Two notes selected or more: a frame round them, whose left and right edges stretch their times (@see PianoRollStretch).
///
/// Gestures: a single (high-priority) `DragGesture` branching on the starting zone plus ⌘,
/// plus a plain `SpatialTapGesture` with manual double-click detection. That choice avoids the
/// '50%' bug of competing `DragGesture`s (see feedback_swiftui_gestures) and consumes the plain
/// clicks so that they do not fall through onto the timeline's canvas.
struct PianoRollView: View {
    var viewModel: EditViewModel
    let object: SoundObject
    let pixelsPerSecond: Double
    /// The map the clip follows.
    let frame: TempoFrame
    let bandHeight: Double
    /// Moves the playback cursor to the ABSOLUTE time clicked (a click on the empty background), so
    /// as to be able to start playback from there. Wired by TimelineView (seek + cursor).
    var onSeekToTime: (Double) -> Void = { _ in }
    /// Under the clip: the timeline's scroll, which keeps the strip's last buttons on screen.
    var live: LiveScroll? = nil
    /// Out of the clip (@see MidiEditorPane): the notes scroll in a pane of this width, the strip stays under them.
    var pane: Pane? = nil

    struct Pane {
        let width: Double
        let scroll: ScrollDriverCompat
    }

    /// The fixed height of the control band (oct / crop / zoom) at the bottom of the piano roll.
    static let stripHeight: Double = 20
    private var controlStripHeight: Double { Self.stripHeight }

    /// The expression shown under the notes (@see MidiExpressionBand), and the height it takes: nothing when there is none.
    private var expressionKind: MidiExpressionKind? { viewModel.shownMidiExpression(of: object) }
    private var showsVelocities: Bool { viewModel.showsMidiVelocities(of: object) }
    /// The curve of the notes the hand edits (MPE): the bend on the notes themselves, the others in the band.
    private var curveKind: MidiNoteCurveKind? { viewModel.shownMidiCurve(of: object) }
    private var editsBend: Bool { curveKind == .bend }
    private var expressionHeight: Double {
        expressionKind == nil && !showsVelocities && (curveKind == nil || editsBend) ? 0 : (bandHeight * 0.32).clamped(to: 26...90)
    }

    /// The height reserved for drawing the notes (the band minus the expression and the control band).
    private var noteAreaHeight: Double { max(rowHeight, bandHeight - controlStripHeight - expressionHeight) }

    // The height PER NOTE: a GLOBAL state set by zoom +/-, DECOUPLED from the band's height. The
    // number of visible rows follows from it (the taller the band through ⌥R/⌥T, the more
    // notes one sees; the height per note does not move).
    // Out of its clip, the editor has a height of its own.
    private var rowHeight: Double {
        (pane == nil ? viewModel.pianoRollRowHeight : viewModel.midiEditorRowHeight)
            .clamped(to: EditViewModel.pianoRollMinRowHeight...EditViewModel.pianoRollMaxRowHeight)
    }
    private var visibleRowCount: Int { max(1, Int((noteAreaHeight / rowHeight).rounded(.down))) }

    private var cropOn: Bool { viewModel.pianoRollCropByClip[object.id] ?? false }

    /// The notes the clip really PLAYS: those whose attack falls between its two edges.
    /// A note hidden by the left trim still lives in the model (reopening the edge gives it back,
    /// see `updateTrim`) but is not pushed to the engine — so it must neither show, nor be
    /// selectable, nor weigh on the crop mode's axis.
    private var visibleNotes: [MidiNote] {
        let scale = self.scale
        return object.midiNotes.filter { n in
            let x = scale.x(n.startBeat)
            return x >= 0 && x < width
        }
    }

    /// The sorted (ascending) list of the pitches really present in the clip — the crop mode's axis.
    private var usedPitches: [Int] { Array(Set(visibleNotes.map(\.pitch))).sorted() }

    /// The pitch at the bottom of the window (normal mode), bounded to stay within 0...127.
    ///
    /// With nothing stored it FRAMES THE NOTES rather than falling back on C3. A roll that opens
    /// on an empty stretch of keyboard is a roll that looks empty, and the first thing one then
    /// does is hunt for one's own material with oct +/- — which is the clip telling us where it
    /// wanted to open. @see `autoBasePitch`.
    private var basePitch: Int {
        let stored = viewModel.pianoRollBasePitchByClip[object.id] ?? autoBasePitch
        // The bound is `pianoRollBaseOnC`'s own, so a window pushed against the ceiling by a zoom
        // out comes back onto a C rather than onto 127 - rows + 1, which is a B as often as not.
        return EditViewModel.basePitchOnC(stored, rows: visibleRowCount)
    }

    /// The window a roll opens on when nobody has moved it yet: the notes framed, and the bottom
    /// row ON A C. The rule and the reasons for it live with the arithmetic, where they can be
    /// asserted with no screen — @see `pianoRollAutoBase`.
    private var autoBasePitch: Int {
        pianoRollAutoBase(pitches: visibleNotes.map(\.pitch), rows: visibleRowCount,
                          fallback: EditViewModel.pianoRollDefaultBasePitch)
    }

    /// The pitches shown from TOP to BOTTOM (rowPitches[0] = the top row). In crop mode it holds
    /// only the pitches used (a scrollable window); in normal mode, a continuous range.
    private var rowPitches: [Int] {
        if pane != nil {
            let used = cropOn ? usedPitches : []
            guard let rows = PianoRollScroll.rows(top: paneTop, height: noteAreaHeight, rowHeight: rowHeight)?.range else { return [] }
            return rows.reversed().compactMap { used.isEmpty ? $0 : used.indices.contains($0) ? used[$0] : nil }
        }
        if cropOn {
            let used = usedPitches
            if used.isEmpty { return normalRowPitches() }
            let maxOff = max(0, used.count - visibleRowCount)
            let off = (viewModel.pianoRollCropOffsetByClip[object.id] ?? 0).clamped(to: 0...maxOff)
            let hi = min(used.count, off + visibleRowCount)
            return used[off..<hi].reversed().map { $0 }   // the highest pitch first
        }
        return normalRowPitches()
    }
    /// Where the first row shown starts: above the view when the pane is scrolled part of a row.
    private var rowsY: Double {
        pane == nil ? 0 : PianoRollScroll.rows(top: paneTop, height: noteAreaHeight, rowHeight: rowHeight)?.y ?? 0
    }
    /// Under the clip, whole rows only.
    private var rowsBottom: Double { pane == nil ? Double(visibleRowCount) * rowHeight : noteAreaHeight }

    // MARK: The pane's own view (@see PianoRollScroll)

    private var rowCount: Int { cropOn && !usedPitches.isEmpty ? usedPitches.count : 128 }
    private var paneTop: Double {
        let shown = noteAreaHeight / rowHeight
        let stored = cropOn ? viewModel.midiEditorCropTopByClip[object.id] ?? 0 : viewModel.midiEditorTopByClip[object.id] ?? Double(autoBasePitch) + shown
        return PianoRollScroll.clamped(stored, shown: shown, count: rowCount)
    }
    private func setPaneTop(_ top: Double) {
        let top = PianoRollScroll.clamped(top, shown: noteAreaHeight / rowHeight, count: rowCount)
        if cropOn { viewModel.midiEditorCropTopByClip[object.id] = top } else { viewModel.midiEditorTopByClip[object.id] = top }
    }

    /// The hand pushes the rows down by `px`.
    func scrollRows(by px: Double) {
        let top = paneTop + px / rowHeight
        if PianoRollScroll.clamped(top, shown: noteAreaHeight / rowHeight, count: rowCount) != paneTop { setPaneTop(top) }
    }

    /// The rows taller or thinner; the one at `y` (nil: the middle of the view) stays there.
    func zoomRows(_ factor: Double, atY y: Double? = nil) {
        let old = rowHeight
        let new = (old * factor).clamped(to: EditViewModel.pianoRollMinRowHeight...EditViewModel.pianoRollMaxRowHeight)
        guard new != old else { return }
        let top = PianoRollScroll.zoomed(paneTop, atY: (y ?? noteAreaHeight / 2).clamped(to: 0...noteAreaHeight), from: old, to: new)
        viewModel.midiEditorRowHeight = new
        setPaneTop(top)
    }

    private func stripOctave(_ direction: Int) {
        guard pane != nil else { return viewModel.shiftPianoRollView(clipID: object.id, direction: direction) }
        setPaneTop(paneTop + Double(direction * (cropOn ? 1 : 12)))
    }

    private func stripZoom(_ direction: Int) {
        if pane == nil { viewModel.pianoRollZoom(direction) } else { zoomRows(direction > 0 ? 1.2 : 1 / 1.2) }
    }

    private func normalRowPitches() -> [Int] {
        let base = basePitch
        // The keyboard ENDS at 127, and the window is allowed to sit against that end: it starts
        // on a C (@see `pianoRollBaseOnC`) and the rows that would fall past the top simply are not
        // drawn. Without the clamp the band would offer rows for pitches that do not exist, and a
        // note laid on one of them would be a note no MIDI file can carry.
        let top = min(127, base + visibleRowCount - 1)
        return (base...top).reversed().map { $0 }
    }

    private var width: Double { max(1, object.duration * pixelsPerSecond) }
    private var scale: BeatScale { BeatScale(frame: frame, start: object.startTime, pixelsPerSecond: pixelsPerSecond) }

    private var snapOn: Bool { viewModel.effectiveSnapEnabled }
    private var grid: SnapGrid { viewModel.grid(.object(object.id), at: pixelsPerSecond) }
    /// The length of the grid's cell at a beat of the clip.
    private func cellBeats(at beat: Double) -> Double { let c = scale.cell(beat, of: grid); return max(0.05, c.upper - c.lower) }

    @State private var lastTap: (time: Date, loc: CGPoint) = (.distantPast, .zero)
    @State private var drag: NoteDrag? = nil
    @State private var rubber: RubberState? = nil
    @State private var stretch: StretchDrag? = nil
    /// The hand is over the frame of the selected notes: its grips show.
    @State private var overFrame = false

    /// An edge of the frame being pulled. Everything is read against the notes as they were at the grab.
    private struct StretchDrag {
        let handle: AutomationTransform.Handle
        let origs: [UUID: PianoRollResize.Span]
        let extent: AutomationTransform.TimeSpan
        var travel = AutomationTransform.FineTravel(fine: NSEvent.modifierFlags.contains(.shift))
        var readout: (p: CGPoint, k: Double)? = nil
    }

    private struct NoteDrag {
        enum Mode { case moveBody, resizeL, resizeR, velocity }
        let grabbedID: UUID
        let mode:   Mode
        let origs:  [UUID: MidiNote]   // snapshots of the notes the gesture affects
        let start:  CGPoint
        // The vertical movement axis frozen at the start of the gesture: the list of pitches used in
        // crop mode (the axis must not move under the cursor during the drag), empty in normal mode
        // (movement by semitone bounded by the visible window).
        var pitchAxis: [Int] = []
        // ⇧ = fine adjust of the velocity (a tenth of the travel), read continuously and re-anchored
        // (@see FineAdjust). A reference, so the per-frame update does not rewrite the @State.
        let fine = FineAdjustTracker(fine: NSEvent.modifierFlags.contains(.shift))
    }

    /// A rubber-band selection under way. `base` = the pre-existing selection to preserve when
    /// ⌘/⇧ is held (an additive selection).
    private struct RubberState {
        var origin:  CGPoint
        var current: CGPoint
        var base:    Set<UUID>
        var rect: CGRect {
            CGRect(x: min(origin.x, current.x), y: min(origin.y, current.y),
                   width: abs(origin.x - current.x), height: abs(origin.y - current.y))
        }
    }

    private var selectedIDs: Set<UUID> { viewModel.selectedMidiNoteIDs }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        VStack(spacing: 0) {
            if let pane {
                ScrollView(.horizontal) {
                    surface
                        .overlay(alignment: .topLeading) {
                            PlayheadLine(position: { [viewModel, start = object.startTime] in viewModel.transportPosition() - start },
                                         pixelsPerSecond: pixelsPerSecond, isPlaying: viewModel.isTransportRunning,
                                         height: bandHeight - controlStripHeight, top: 0)
                                .allowsHitTesting(false)
                        }
                        .clipped()
                        .scrollBridgeCompat(pane.scroll)
                }
                .scrollDriverCompat(pane.scroll)
                .frame(width: pane.width, height: bandHeight - controlStripHeight)
            } else {
                surface
            }
            controlStrip
                .frame(width: pane?.width ?? width, height: controlStripHeight)
        }
        .frame(width: pane?.width ?? width, height: bandHeight, alignment: .topLeading)
        // The framing worked out above is WRITTEN DOWN the moment the roll appears, and for one
        // reason: oct +/- adds an octave to the STORED value, so a window that was only ever
        // computed would have sent the first press back to C3 — a jump away from what one is
        // looking at, made by a button whose whole promise is one octave.
        .onAppear {
            if pane != nil {
                // Written down as well: the view must not follow the notes being moved.
                if viewModel.midiEditorTopByClip[object.id] == nil, !cropOn { setPaneTop(paneTop) }
            } else if viewModel.pianoRollBasePitchByClip[object.id] == nil {
                viewModel.pianoRollBasePitchByClip[object.id] = autoBasePitch
            }
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.85))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(Color.primary.opacity(0.18), lineWidth: 1)
        )
        .clipped()
    }

    /// The notes, and the expression under them.
    private var surface: some View {
        VStack(spacing: 0) {
            noteArea
                .frame(width: width, height: noteAreaHeight, alignment: .topLeading)
                .clipped()
            if let kind = expressionKind {
                MidiExpressionBand(viewModel: viewModel, object: object, kind: kind, pixelsPerSecond: pixelsPerSecond,
                                   scale: scale, width: width, height: expressionHeight, onSeekToTime: onSeekToTime)
            } else if let kind = curveKind, kind != .bend {
                MidiCurveLayer(viewModel: viewModel, object: object, geo: bandCurves(kind),
                               width: width, height: expressionHeight, onSeekToTime: onSeekToTime)
                    .background(Color.primary.opacity(0.05))
                    .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.18)).frame(height: 0.5) }
            } else if showsVelocities {
                MidiVelocityBandView(viewModel: viewModel, object: object, pixelsPerSecond: pixelsPerSecond,
                                     scale: scale, width: width, height: expressionHeight, onSeekToTime: onSeekToTime)
            }
        }
    }

    // MARK: - Note area (grid + notes + interaction)

    private var noteArea: some View {
        ZStack(alignment: .topLeading) {
            PerceivedCanvas { ctx, size in drawGrid(ctx, size: size) }
                .allowsHitTesting(false)

            ForEach(object.midiNotes) { note in WithPerceptionTracking {
                if let r = rect(for: note) {
                    let isSel = selectedIDs.contains(note.id)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(isSel ? Color.accentColor : noteColor(note))
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(isSel || isDetached(note) ? Color.white : Color.black.opacity(0.45),
                                        style: StrokeStyle(lineWidth: isSel ? 1.5 : isDetached(note) ? 1 : 0.5, dash: isDetached(note) ? [3, 2] : []))
                        )
                        .opacity(editsBend ? 0.55 : 1)
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                        .allowsHitTesting(false)
                }
            } }

            if let grid = viewModel.referenceGrid(of: object) {
                PerceivedCanvas { ctx, _ in drawReference(grid, ctx) }.allowsHitTesting(false)
            }
            if let grid = tuningGrid {
                PerceivedCanvas { ctx, size in drawTuning(grid, ctx, size: size) }.allowsHitTesting(false)
            }
            if showsHertz {
                PerceivedCanvas { ctx, size in drawHertz(ctx, size: size) }.allowsHitTesting(false)
            }

            if editsBend {
                if guideID != nil, let just = viewModel.justInterval { justLines(just) }
                noteMarks
                MidiCurveLayer(viewModel: viewModel, object: object, geo: bendCurves,
                               width: width, height: noteAreaHeight, hands: curveHands, onSeekToTime: onSeekToTime)
            } else {
                if object.mpe { bendLines }
                noteMarks
                noteHands
            }
        }
    }

    /// What the curves' layer leaves to the notes: it holds the one gesture of the area, and hands it over whole.
    private var curveHands: MidiCurveLayer.Hands {
        .init(under: { p in
                  guard let zone = hitZone(at: p)?.zone else { return .void }
                  return .body(edge: zone != .body)
              },
              grip: { frameGrip(at: $0) != nil },
              tap: { handleTap(at: $0) }, drag: { handleDragChanged($0) }, end: { endDrag() },
              hover: { phase, cursor in handleHover(phase, cursor: cursor) })
    }

    /// The bends of the notes, to be read only: the hand has the notes.
    private var bendLines: some View {
        PerceivedCanvas { [geo = bendCurves] ctx, _ in
            for tr in geo.traces where !tr.points.isEmpty {
                var line = Path()
                line.addLines(geo.path(tr))
                ctx.stroke(line, with: .color(.black.opacity(0.4)), lineWidth: 2.5)
                ctx.stroke(line, with: .color(.white.opacity(0.75)), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }

    /// Its height was set by hand, away from the reference the clip follows.
    private func isDetached(_ n: MidiNote) -> Bool { n.tuningDetached && object.mpe && object.tuningRole == .follows }

    /// The bends lie on the notes: a semitone is a row.
    private var bendCurves: MidiCurveGeometry {
        let reference = viewModel.referenceGrid(of: object)
        return MidiCurveGeometry(kind: .bend, scale: scale, pxPerUnit: rowHeight,
                          traces: object.midiNotes.compactMap { n in 
                              // On its number's row, wherever the block is.
                              rect(for: n) == nil ? nil : rowTop(ofPitch: n.pitch).map { trace(n, .bend, y0: $0 + rowHeight / 2) } },
                          line: reference.map { r in { r.tuning.nearest(pitch: $0, bend: $1, at: r.time($2)) } }
                              ?? tuningGrid.map { grid in { pitch, bend, _ in grid.nearest(pitch: pitch, bend: bend) } }, guide: guideID, just: viewModel.justInterval?.semitones)
    }

    private func bandCurves(_ kind: MidiNoteCurveKind) -> MidiCurveGeometry {
        MidiCurveGeometry(kind: kind, scale: scale, pxPerUnit: max(1, expressionHeight - 12),
                          traces: visibleNotes.map { trace($0, kind, y0: expressionHeight - 6) })
    }

    private func trace(_ n: MidiNote, _ kind: MidiNoteCurveKind, y0: Double) -> MidiCurveGeometry.Trace {
        let lift = kind == .bend ? Float(n.curves.lift) : 0
        let points = lift == 0 ? n.curves[kind] : n.curves[kind].map { AutomationPoint(t: $0.t, v: $0.v + lift, c: $0.c) }
        return .init(noteID: n.id, start: n.startBeat, length: n.lengthBeats, points: points, y0: y0, pitch: n.pitch, rest: lift == 0 ? nil : lift)
    }

    /// The true heights, for the notes that can be bent there.
    private var tuningGrid: TuningGrid? { object.mpe ? viewModel.shownTuning : nil }

    /// A thin line per row, where the degree sounds true with the reference note; its ratio and its cents at the left, where
    /// the row is tall enough to read them.
    private func drawTuning(_ grid: TuningGrid, _ ctx: GraphicsContext, size: CGSize) {
        for (row, p) in rowPitches.enumerated() {
            let degree = grid.degree(ofPitch: p), isRoot = (p - grid.root) % 12 == 0
            let middle = rowsY + (Double(row) + 0.5) * rowHeight, y = middle - degree.deviation * rowHeight
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y))
            line.addLine(to: CGPoint(x: size.width, y: y))
            ctx.stroke(line, with: .color(.primary.opacity(isRoot ? 0.7 : 0.4)), style: StrokeStyle(lineWidth: isRoot ? 1 : 0.75, dash: isRoot ? [] : [4, 3]))
            guard rowHeight >= 11 else { continue }
            let cents = Int((degree.deviation * 100).rounded())
            ctx.draw(Text(verbatim: cents == 0 ? degree.ratio : degree.ratio + String(format: "  %+d ¢", cents)).font(.system(size: 8))
                        .foregroundColor(.primary.opacity(0.75)), at: CGPoint(x: 28, y: middle), anchor: .leading)
        }
    }

    /// The heights the reference gives, row by row, chord after chord (I-MID-40).
    private func drawReference(_ grid: (tuning: ReferenceTuning, time: (Double) -> Double, changes: [Double]), _ ctx: GraphicsContext) {
        let scale = self.scale
        var lines = Path()
        for (from, to) in zip(grid.changes, grid.changes.dropFirst()) where scale.x(to) >= 0 && scale.x(from) <= width {
            let degrees = grid.tuning.degrees[grid.tuning.index(at: grid.time((from + to) / 2))]
            for (row, p) in rowPitches.enumerated() {
                let y = rowsY + (Double(row) + 0.5 - degrees[p % 12]) * rowHeight
                lines.move(to: CGPoint(x: scale.x(from), y: y))
                lines.addLine(to: CGPoint(x: max(scale.x(from) + 1, scale.x(to) - 1), y: y))
            }
        }
        ctx.stroke(lines, with: .color(.primary.opacity(0.5)), lineWidth: 0.75)
    }

    // MARK: The true interval of the note selected (I-MID-38)

    /// The one note whose interval is drawn, which the others are tuned to.
    private var guideID: UUID? {
        guard editsBend, selectedIDs.count == 1, let id = selectedIDs.first, let n = object.midiNotes.first(where: { $0.id == id }) else { return nil }
        return rect(for: n) == nil ? nil : id
    }

    private func justLines(_ interval: JustInterval) -> some View {
        PerceivedCanvas { [geo = bendCurves, height = noteAreaHeight] ctx, size in
            guard let guide = geo.guide, let tr = geo.trace(guide) else { return }
            let x0 = geo.x(tr, 0), x1 = geo.x(tr, tr.length), path = geo.path(tr)
            guard let first = path.first, let last = path.last else { return }
            let start = geo.height(tr, atBeat: tr.start)
            // The words stand before the note, or after it when it starts at the left.
            let before = x0 > 44
            for up in [interval.semitones, -interval.semitones] {
                let row = Int((start + up).rounded())
                // Drawn against the row it falls in: cropped, the rows do not follow each other.
                guard (0...127).contains(row), let top = rowTop(ofPitch: row) else { continue }
                let y = top + rowHeight / 2 - (start + up - Double(row)) * rowHeight, dy = y - first.y
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLines([CGPoint(x: 0, y: y)] + path.map { CGPoint(x: $0.x, y: $0.y + dy) } + [CGPoint(x: size.width, y: last.y + dy)])
                let box = line.boundingRect
                guard box.maxY >= 0, box.minY <= height else { continue }
                ctx.stroke(line, with: .color(.green.opacity(0.9)), lineWidth: 1.25)
                guard rowHeight >= 8 else { continue }
                ctx.draw(Text(verbatim: interval.ratio).font(.system(size: 8, weight: .medium)).foregroundColor(.green),
                         at: CGPoint(x: before ? x0 - 3 : x1 + 3, y: (before ? y : last.y + dy) - 4), anchor: before ? .trailing : .leading)
            }
        }
        .allowsHitTesting(false)
    }

    /// One interval at a time, or none; each with its ratio and its size in semitones. Nothing without an extension that brings some.
    @ViewBuilder private var justControl: some View {
        let chosen = viewModel.justInterval, language = Localization.current
        if !viewModel.justIntervals.isEmpty {
            HStack(spacing: 2) {
                Text(L("pianoRoll.just")).font(.system(size: 9)).foregroundStyle(.white.opacity(0.55))
                SelectorChip(title: chosen?.name.shown(in: language) ?? L("pianoRoll.just.none"), height: 16) { [viewModel] in
                    let now = viewModel.justInterval
                    return [.choice(L("pianoRoll.just.none"), isOn: now == nil) { viewModel.setJustInterval(nil) }, .divider]
                        + viewModel.justIntervals.map { i in
                            let size = i.semitones.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: language)))
                            return .choice(L("pianoRoll.just.entry", i.name.shown(in: language), i.ratio, size), isOn: i == now) {
                                viewModel.setJustInterval(i.ratio)
                            }
                        }
                }
                .fixedSize()
                .environment(\.colorScheme, .dark)
                .help(L("pianoRoll.just.help"))
            }
            .fixedSize()
        }
    }

    // MARK: Frequencies (I-MID-37)

    private var showsHertz: Bool { object.mpe && viewModel.pitchGridMode == .frequencies }

    static func hertz(_ pitch: Int, _ bend: Double = 0) -> String {
        String(format: "%.2f Hz", PitchGridMode.hertz(pitch: pitch, bend: bend))
    }

    /// The frequency of each row at the left, of the Cs alone where the rows are too low to read them all; and over each note, the
    /// one it starts at. Of two notes whose words would cover each other, the one selected keeps its own, else the first.
    private func drawHertz(_ ctx: GraphicsContext, size: CGSize) {
        for (row, p) in rowPitches.enumerated() where rowHeight >= 9 || p % 12 == 0 {
            ctx.draw(Text(verbatim: Self.hertz(p)).font(.system(size: 8)).foregroundColor(.primary.opacity(0.75)),
                     at: CGPoint(x: 28, y: rowsY + (Double(row) + 0.5) * rowHeight), anchor: .leading)
        }
        let picked = selectedIDs
        let shown = object.midiNotes.compactMap { n in rect(for: n).map { (note: n, box: $0) } }
        var laid: [CGRect] = []
        for (n, box) in shown.filter({ picked.contains($0.note.id) }) + shown.filter({ !picked.contains($0.note.id) }) {
            let words = ctx.resolve(Text(verbatim: Self.hertz(n.pitch, n.curves.startBend)).font(.system(size: 8, weight: .medium)).foregroundColor(.white))
            let s = words.measure(in: size)
            // Above the block, for its curve runs along it; under it at the top of the view.
            let y = box.minY >= s.height ? box.minY - s.height : box.maxY
            let r = CGRect(x: box.minX, y: y, width: s.width + 4, height: s.height)
            guard !laid.contains(where: { $0.intersects(r) }) else { continue }
            laid.append(r)
            ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(.black.opacity(0.6)))
            ctx.draw(words, at: CGPoint(x: r.minX + 2, y: r.midY), anchor: .leading)
        }
    }

    // MARK: The pitch grid (I-MID-36)

    private static func name(_ mode: PitchGridMode) -> String {
        switch mode {
        case .semitones: return L("pianoRoll.grid.semitones")
        case .intervals: return L("pianoRoll.tuning")
        case .frequencies: return L("pianoRoll.grid.frequencies")
        case .reference: return L("pianoRoll.grid.reference")
        }
    }

    /// The mode, with the tuning and its reference note for the intervals; and the snap.
    private var gridControl: some View {
        let mode = viewModel.pitchGridMode, grid = viewModel.shownTuning, snap = viewModel.pitchSnapEnabled
        let title = grid.map { "\($0.tuning.name.shown(in: Localization.current)) · \(EditViewModel.noteNames[$0.root])" }
        return HStack(spacing: 2) {
            Text(L("pianoRoll.grid")).font(.system(size: 9)).foregroundStyle(.white.opacity(0.55))
            SelectorChip(title: title ?? Self.name(mode), height: 16) { gridEntries }
                .fixedSize()
                .environment(\.colorScheme, .dark)
                .help(L("pianoRoll.grid.help"))
            Button { viewModel.setPitchGrid(snap: !snap) } label: {
                // The words of the time's own (@see TransportView).
                HStack(spacing: 2) {
                    Text(L("transport.snap")).font(.system(size: 9, weight: .medium))
                    Image(systemName: "command").font(.system(size: 7, weight: .semibold)).opacity(0.55).accessibilityHidden(true)
                }
                .foregroundStyle(snap ? Color.white : .white.opacity(0.55))
                .padding(.horizontal, 4)
                .frame(height: 14)
                .background(RoundedRectangle(cornerRadius: 3).fill(snap ? Color.accentColor : .white.opacity(0.1)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("pianoRoll.grid.snap.help"))
        }
        .fixedSize()
    }

    /// Read at the click. The intervals are chosen by their tuning; without an extension that brings one, their name alone, greyed.
    private var gridEntries: [SelectorEntry] {
        let vm = viewModel, mode = vm.pitchGridMode, all = vm.tunings
        let shown = vm.shownTuning, root = vm.tuningGrid?.root ?? 0
        let current = shown.flatMap { s in all.first { $0.tuning == s.tuning } }
        @MainActor func choose(_ root: Int) { if let current { vm.setTuning((current.folder, current.tuning.id), root: root) } }
        let picked = object.midiNotes.filter { vm.selectedMidiNoteIDs.contains($0.id) }
        var list: [SelectorEntry] = [PitchGridMode.semitones, .frequencies].map { m in
            .choice(Self.name(m), isOn: m == mode) { vm.setPitchGrid(m) }
        }
        list.append(.divider)
        let reference = vm.hasReference
        guard !all.isEmpty || reference else { return list + [.choice(Self.name(.intervals), isOn: false, isEnabled: false) {}] }
        list.append(.header(Self.name(.intervals)))
        if reference { list.append(.choice(Self.name(.reference), isOn: mode == .reference) { vm.setPitchGrid(.reference) }) }
        guard !all.isEmpty else { return list }
        list += all.map { t in
            .choice(t.tuning.name.shown(in: Localization.current), isOn: t.folder == current?.folder && t.tuning.id == current?.tuning.id) {
                vm.setTuning((t.folder, t.tuning.id), root: root)
            }
        }
        list += [.divider, .header(L("pianoRoll.tuning.root")),
                 .choice(L("pianoRoll.tuning.root.note"), isOn: false, isEnabled: shown != nil && picked.count == 1) { if let n = picked.first { choose(n.pitch % 12) } }]
        list += (0..<12).map { pc in .choice(EditViewModel.noteNames[pc], isOn: shown?.root == pc, isEnabled: shown != nil) { choose(pc) } }
        return list
    }

    // MARK: The reference (I-MID-40, 41)

    private static func name(_ role: TuningRole?) -> String {
        switch role {
        case nil: return L("midi.tuning.free")
        case .reference: return L("midi.tuning.reference")
        case .follows: return L("midi.tuning.follows")
        }
    }

    private var tuningControl: some View {
        HStack(spacing: 2) {
            Text(L("midi.tuning")).font(.system(size: 9)).foregroundStyle(.white.opacity(0.55))
            SelectorChip(title: Self.name(object.tuningRole), height: 16) { tuningEntries }
                .fixedSize()
                .environment(\.colorScheme, .dark)
                .help(L("midi.tuning.help"))
        }
        .fixedSize()
    }

    private var tuningEntries: [SelectorEntry] {
        let vm = viewModel, id = object.id, inside = vm.isInsideConsolidated(id)
        return [nil, TuningRole.reference, .follows].map { role in
            .choice(Self.name(role), isOn: object.tuningRole == role, isEnabled: !inside) { vm.setTuningRole(role, clip: id) }
        } + [.divider, .choice(L("midi.tuning.freeze"), isOn: false, isEnabled: vm.isFollowing(object)) { vm.freezeTuning(clip: id) },
             .choice(L("midi.tuning.tune"), isOn: false, isEnabled: object.tuningRole == .reference && !inside
                     && ExtensionRegistry.shared.tuner != nil && !ExtensionRegistry.shared.isTuning) {
                 if let error = ExtensionRegistry.shared.tune(clip: id) { vm.notify(L("extension.run.failed", L("midi.tuning.tune")), error) }
             }]
    }

    /// The frame of the notes selected, and the rectangle being drawn.
    @ViewBuilder private var noteMarks: some View {

            // The frame of the selected notes
            if let box = frameBox {
                PerceivedCanvas { [shown = overFrame || stretch != nil, height = noteAreaHeight] ctx, _ in
                    TransformBoxDrawing.draw(outline: [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                                                       CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)],
                                             grips: shown ? PianoRollStretch.grips(of: box, height: height).map(\.1) : [], color: .primary, in: ctx)
                }
                .allowsHitTesting(false)
            }
            if let r = stretch?.readout {
                MidiReadout(text: String(format: L("automation.timeStretchReadout"), r.k), at: r.p, width: width, height: noteAreaHeight)
            }

            // The selection rectangle (rubber band)
            if let rb = rubber {
                Rectangle()
                    .fill(Color.accentColor.opacity(0.12))
                    .overlay(Rectangle().stroke(Color.accentColor.opacity(0.7), lineWidth: 1))
                    .frame(width: rb.rect.width, height: rb.rect.height)
                    .offset(x: rb.rect.minX, y: rb.rect.minY)
                    .allowsHitTesting(false)
            }

    }

    /// The hand on the notes.
    private var noteHands: some View {
            // The interaction layer: it catches taps and drags over the note area.
            Color.clear
                .contentShape(Rectangle())
                .spatialTapCompat { handleTap(at: $0) }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { handleDragChanged($0) }
                        .onEnded   { _ in endDrag() }
                )
                .onContinuousHoverCompat { handleHover($0) }
    }

    /// `cursor`: false when a curve is under the hand, and chooses it.
    private func handleHover(_ phase: HoverPhaseCompat, cursor: Bool = true) {
                    guard drag == nil, rubber == nil, stretch == nil else { return }
                    noteHover(phase)
                    guard cursor else { return }
                    switch phase {
                    // The cursors go through `TimelineCursorKeeper`: it is what has AppKit claim the
                    // point, without which the arrow would come back as soon as the mouse stopped
                    // during playback (@see CursorClaim).
                    case .active(let p):
                        if frameGrip(at: p) != nil {
                            TimelineCursorKeeper.set(.resizeLeftRight)
                        } else if NSEvent.modifierFlags.contains(.command) {
                            TimelineCursorKeeper.set(.resizeUpDown)   // ⌘ = velocity (a vertical drag)
                        } else if let (_, zone) = hitZone(at: p) {
                            switch zone {
                            case .left, .right: TimelineCursorKeeper.set(.resizeLeftRight)
                            case .body:
                                // ⌥ on the body = an alt-drag (duplication) → a 'copy' cursor.
                                TimelineCursorKeeper.set(NSEvent.modifierFlags.contains(.option)
                                                         ? .dragCopy : .openHand)
                            }
                        } else {
                            TimelineCursorKeeper.set(.arrow)
                        }
                    case .ended:
                        // Nothing to do: the hover that follows sets its own cursor (the timeline covers
                        // the whole canvas), and leaving the timeline goes through the tracking view's
                        // `mouseExited`, which hands back. Handing back here would even be risky — this
                        // `.ended` can arrive AFTER the hover that succeeds it, and would take its claim
                        // away from it.
                        break
                    }
    }

    // MARK: - Control band (oct / crop / zoom)

    private var controlStrip: some View {
        HStack(spacing: 10) {
            // Oct +/-: moves the view (no transposition). In crop, it scrolls the list of pitches.
            HStack(spacing: 2) {
                Text(L("pianoRoll.octave")).font(.system(size: 9)).foregroundStyle(.white.opacity(0.55))
                stripButton("chevron.up")   { stripOctave(+1) }
                    .help(L("pianoRoll.octave.up"))
                stripButton("chevron.down") { stripOctave(-1) }
                    .help(L("pianoRoll.octave.down"))
            }

            // Crop: shows only the pitches present in the clip.
            Toggle(isOn: Binding(
                get: { cropOn },
                set: { _ in viewModel.togglePianoRollCrop(clipID: object.id) }
            )) {
                Text(L("pianoRoll.crop")).font(.system(size: 9)).foregroundStyle(.white.opacity(0.85))
            }
            .toggleStyle(.checkbox)
            .controlSize(.mini)

            // MPE: each note plays its own curves.
            Toggle(isOn: Binding(
                get: { object.mpe },
                set: { _ in viewModel.toggleMPE(clip: object.id) }
            )) {
                Text(verbatim: "MPE").font(.system(size: 9)).foregroundStyle(.white.opacity(0.85))
            }
            .toggleStyle(.checkbox)
            .controlSize(.mini)
            .help(L("pianoRoll.mpe.help"))

            // Zoom +/-: the height per note (global), decoupled from the vertical zoom.
            HStack(spacing: 2) {
                Text(L("pianoRoll.zoom")).font(.system(size: 9)).foregroundStyle(.white.opacity(0.55))
                stripButton("minus") { stripZoom(-1) }
                    .help(L("pianoRoll.zoom.out"))
                stripButton("plus")  { stripZoom(+1) }
                    .help(L("pianoRoll.zoom.in"))
            }

            expressionControls

            if object.mpe {
                gridControl
                justControl
                tuningControl
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color(white: 0.30))
        .overlay(alignment: .leading) {
            LiveVisibleSpan(live: live, blockX: object.startTime * pixelsPerSecond, blockWidth: width,
                            scrollOffsetX: live?.cullScrollX ?? 0, viewportWidth: live?.viewportWidth ?? 0,
                            needed: pane == nil) { span in
                placeButtons
                    .frame(width: pane?.width ?? span.width, alignment: .trailing)
                    .offset(x: pane == nil ? span.x : 0)
            }
        }
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 0.5)
        }
    }

    /// Where the editor is shown, and closing it. A click on the place it is in brings it back under its clip.
    private var placeButtons: some View {
        // One turn later: the button's own view goes with the move.
        let place = viewModel.midiEditorPlace(of: object)
        func go(_ to: MidiEditorPlace) -> () -> Void {
            { [viewModel, id = object.id] in DispatchQueue.main.async { viewModel.toggleMidiEditorPlace(id, to) } }
        }
        return HStack(spacing: 4) {
            stripButton("dock.rectangle", lit: place == .dock, go(.dock))
                .help(L(place == .dock ? "midiEditor.underClip" : "mapping.window.attach"))
            stripButton("arrow.up.right.square", lit: place == .window, go(.window))
                .help(L(place == .window ? "midiEditor.underClip" : "mapping.window.detach"))
            stripButton("xmark") { [viewModel, id = object.id] in DispatchQueue.main.async { viewModel.closeMidiEditor(id) } }
                .help(L("mapping.window.close"))
        }
        .padding(.horizontal, 6)
        .frame(height: controlStripHeight)
        .background(Color(white: 0.30))
    }

    /// Which expression the band shows (the clip's own first), and its pencil.
    private var expressionControls: some View {
        HStack(spacing: 2) {
            // The strip is dark in both themes: the chip takes its dark colours.
            SelectorChip(title: showsVelocities ? L("midi.expression.velocity")
                         : curveKind.map(EditViewModel.midiCurveName) ?? expressionKind.map(EditViewModel.midiExpressionName) ?? L("pianoRoll.expression"),
                         height: 16) { [kind = expressionKind, velocities = showsVelocities] in
                expressionEntries(kind: kind, velocities: velocities, curve: curveKind)
            }
            .fixedSize()
            .environment(\.colorScheme, .dark)
            if expressionKind != nil || showsVelocities {
                stripButton(viewModel.midiExpressionPencil ? "pencil.circle.fill" : "pencil") { viewModel.midiExpressionPencil.toggle() }
                    .help(L("pianoRoll.expression.pencil"))
            }
        }
    }

    /// « Hide » (at hand whatever the clip holds), the velocities, the notes' own curves (MPE), the kinds the clip holds, the usual others.
    private func expressionEntries(kind: MidiExpressionKind?, velocities: Bool, curve: MidiNoteCurveKind?) -> [SelectorEntry] {
        func line(_ k: MidiExpressionKind) -> SelectorEntry {
            .choice(EditViewModel.midiExpressionName(k), isOn: !velocities && k == kind) {
                viewModel.showMidiExpression(k, inClip: object.id)
            }
        }
        let held = object.midiExpressions.map(\.kind)
        var list: [SelectorEntry] = [
            .choice(L("pianoRoll.expression.hide"), isOn: false,
                    isEnabled: kind != nil || velocities || curve != nil) { viewModel.showMidiExpression(nil, inClip: object.id) },
            .divider,
            .choice(L("midi.expression.velocity"), isOn: velocities) { viewModel.showMidiVelocities(inClip: object.id) },
            .divider,
        ]
        // MPE: the notes' own curves, before what the whole clip shares.
        if object.mpe {
            list += MidiNoteCurveKind.allCases.map { k in
                .choice(EditViewModel.midiCurveName(k), isOn: k == curve) { viewModel.showMidiCurve(k, inClip: object.id) }
            }
            list.append(.divider)
        }
        list += held.map(line)
        if !held.isEmpty { list.append(.divider) }
        list += EditViewModel.usualMidiExpressions.filter { !held.contains($0) }.map(line)
        return list
    }

    private func stripButton(_ systemName: String, lit: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName).font(.system(size: 9, weight: .bold))
                .foregroundStyle(lit ? Color.accentColor : .white.opacity(0.85))
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Geometry

    /// Where a pitch's row starts, shown or not; nil for one the crop has no row for.
    private func rowTop(ofPitch p: Int) -> Double? {
        guard let top = rowPitches.first else { return nil }
        let used = cropOn ? usedPitches : []
        return PianoRollStretch.rows(of: [p], top: top, used: used.isEmpty ? nil : used).map { rowsY + Double($0.lowerBound) * rowHeight }
    }

    /// Where a note's block is drawn: at the height it starts to sound (I-MID-35), between two rows if need be.
    private func blockTop(_ n: MidiNote) -> Double? {
        rowTop(ofPitch: n.pitch).map { $0 - (object.mpe ? n.curves.startBend : 0) * rowHeight }
    }

    /// A note's rectangle, or nil if it is not in the visible window — vertically (a pitch outside
    /// the window / off the crop axis) as horizontally (an attack outside the clip's edges, see
    /// `visibleNotes`). A compulsory passage for the drawing AND for both hover tests (the click,
    /// the selection rectangle): filtering here covers them all.
    private func rect(for n: MidiNote) -> CGRect? {
        guard let y = blockTop(n), y > -rowHeight + 1e-6, y < rowsBottom - 1e-6 else { return nil }
        let scale = self.scale, x = scale.x(n.startBeat)
        guard x >= 0, x < width else { return nil }
        let w = max(3, scale.x(n.startBeat + n.lengthBeats) - x)
        return CGRect(x: x, y: y, width: w, height: max(2, rowHeight - 1))
    }

    private func pitch(atY y: Double) -> Int {
        guard !rowPitches.isEmpty else { return basePitch }
        let i = Int(((y - rowsY) / rowHeight).rounded(.down)).clamped(to: 0...(rowPitches.count - 1))
        return rowPitches[i]
    }

    /// The new pitch of a note moved vertically by `dRows` rows. In normal mode (an empty `axis`),
    /// movement by semitone bounded by the visible window. In crop mode, one moves along the frozen
    /// axis of the pitches used (skipping the absent ones).
    private func movedPitch(from orig: Int, dRows: Int, axis: [Int]) -> Int {
        if axis.isEmpty {
            let lo = min(orig, rowPitches.min() ?? 0)
            let hi = max(orig, rowPitches.max() ?? 127)
            return (orig - dRows).clamped(to: lo...hi)
        }
        guard let idx = axis.firstIndex(of: orig) else { return orig }
        return axis[(idx - dRows).clamped(to: 0...(axis.count - 1))]
    }

    private func note(at p: CGPoint) -> MidiNote? {
        object.midiNotes.first {
            guard let r = rect(for: $0) else { return false }
            return r.insetBy(dx: 0, dy: -0.5).contains(p)
        }
    }

    /// The note under a point of the NOTE AREA (the view's own top-left frame), for the right click
    /// the timeline's AppKit monitor receives before this view does (@see TimelineView.pianoRollNoteHit).
    /// The same hit-test as the left click.
    func noteHit(atLocal p: CGPoint) -> MidiNote? {
        guard p.y >= 0, p.y < noteAreaHeight else { return nil }
        return note(at: p)
    }

    // MARK: - The frame of the selected notes

    /// The clip's selected notes, as spans in beats.
    private var selectedSpans: [UUID: PianoRollResize.Span] {
        guard selectedIDs.count >= 2 else { return [:] }
        return spans(of: Dictionary(uniqueKeysWithValues: object.midiNotes.filter { selectedIDs.contains($0.id) }.map { ($0.id, $0) }))
    }

    /// The frame, following ALL the notes selected: those above or below the rows shown take it out of the view. nil with
    /// fewer than two.
    private var frameBox: CGRect? {
        // Points taken: the frame is theirs.
        guard selectedIDs.count >= 2, !(editsBend && takenPoints) else { return nil }
        let notes = object.midiNotes.filter { selectedIDs.contains($0.id) }
        guard let extent = PianoRollStretch.extent(notes.map { .init(start: $0.startBeat, length: $0.lengthBeats) }) else { return nil }
        let tops = notes.compactMap(blockTop)
        guard let top = tops.min(), let bottom = tops.max() else { return nil }
        return PianoRollStretch.box(x0: scale.x(extent.t0), x1: scale.x(extent.t1), top: top, bottom: bottom + rowHeight,
                                    margin: AutomationBoxGrips.grab, width: width)
    }

    private var takenPoints: Bool { viewModel.liveMidiCurveSelection.map { $0.clipID == object.id && !$0.points.isEmpty } ?? false }

    private func frameGrip(at p: CGPoint) -> AutomationTransform.Handle? {
        frameBox.flatMap { AutomationBoxGrips.hit(at: p, among: PianoRollStretch.grips(of: $0, height: noteAreaHeight)) }
    }

    private func noteHover(_ phase: HoverPhaseCompat) {
        var over = false
        if case .active(let p) = phase, let box = frameBox {
            over = box.insetBy(dx: -AutomationBoxGrips.grab, dy: -AutomationBoxGrips.grab).contains(p)
        }
        if over != overFrame { overFrame = over }
    }

    /// The pulled edge lands where the hand takes it, snapped; ⇧ = fine, ⌘ inverts the grid.
    private func pullFrame(_ value: DragGesture.Value) {
        guard var s = stretch else { return }
        let edge = s.handle == .left ? s.extent.t0 : s.extent.t1
        let to = snapped(scale.beat(edge, carried: value.location.x - value.startLocation.x))
        let request = PianoRollStretch.request(s.handle, extent: s.extent, target: to,
                                               fine: NSEvent.modifierFlags.contains(.shift), travel: &s.travel)
        viewModel.setMidiNoteSpans(PianoRollStretch.apply(request, to: s.origs), stretching: true, inObject: object.id)
        if case .scale(_, let k) = request.time { s.readout = (value.location, k) }
        stretch = s
    }

    private enum Zone { case left, right, body }

    /// The snapshots of the notes a gesture affects, as spans in beats (@see PianoRollResize).
    private func spans(of origs: [UUID: MidiNote]) -> [UUID: PianoRollResize.Span] {
        origs.mapValues { PianoRollResize.Span(start: $0.startBeat, length: $0.lengthBeats) }
    }

    /// The width of a resize handle: proportional so as to stay grabbable on short notes, but
    /// bounded so that a body (for moving) is always left in the middle.
    private func handleW(_ noteWidth: Double) -> Double {
        min(8, max(3, noteWidth * 0.3))
    }

    /// The note under the point plus the zone (left handle / right handle / body), for the cursor and the drag.
    private func hitZone(at p: CGPoint) -> (note: MidiNote, zone: Zone)? {
        guard let n = note(at: p), let r = rect(for: n) else { return nil }
        let lx = p.x - r.minX
        let hw = handleW(r.width)
        if lx <= hw            { return (n, .left) }
        if lx >= r.width - hw  { return (n, .right) }
        return (n, .body)
    }

    /// A beat of the clip, on the grid.
    private func snapped(_ beat: Double) -> Double { scale.snapped(beat, to: snapOn ? grid : nil) }

    /// The beat under the hand: the start of the cell clicked.
    private func cellStart(atX x: Double) -> Double {
        let beat = scale.beat(atX: x)
        return max(0, snapOn ? scale.cell(beat, of: grid).lower : beat)
    }

    // MARK: - Grid rendering

    private func drawGrid(_ ctx: GraphicsContext, size: CGSize) {
        // Horizontal bands: shaded black keys plus separators; a stronger line on C.
        // We iterate the SHOWN rows (continuous in normal mode, the pitches used in crop).
        let blackKeys: Set<Int> = [1, 3, 6, 8, 10]
        for (row, p) in rowPitches.enumerated() {
            let y = rowsY + Double(row) * rowHeight
            if blackKeys.contains(((p % 12) + 12) % 12) {
                let rect = CGRect(x: 0, y: y, width: size.width, height: rowHeight)
                ctx.fill(Path(rect), with: .color(.primary.opacity(0.07)))
            }
            var sep = Path()
            sep.move(to: CGPoint(x: 0, y: y))
            sep.addLine(to: CGPoint(x: size.width, y: y))
            let isC = (((p % 12) + 12) % 12) == 0
            ctx.stroke(sep, with: .color(.primary.opacity(isC ? 0.22 : 0.07)), lineWidth: isC ? 1 : 0.5)
            if isC {
                let octave = p / 12 - 1
                ctx.draw(Text(verbatim: "C\(octave)").font(.system(size: 9)).foregroundColor(.secondary),
                         at: CGPoint(x: 13, y: y + rowHeight / 2), anchor: .center)
            }
        }

        // The vertical lines of the beat grid, those of the map the clip follows (absolute time).
        for l in grid.lines(from: object.startTime, to: object.startTime + size.width / pixelsPerSecond) {
            let x = (l.time - object.startTime) * pixelsPerSecond
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: size.height))
            ctx.stroke(line, with: .color(.primary.opacity(l.opacity)), lineWidth: 0.5)
        }
    }

    private func noteColor(_ n: MidiNote) -> Color {
        // A DISABLED note: greyed, whatever its velocity — it is kept, not heard.
        if n.disabled { return Color.gray.opacity(0.35) }
        let v = Double(n.velocity) / 127.0
        return Color.accentColor.opacity(0.40 + 0.55 * v)
    }

    // MARK: - Taps (creating / deleting)

    private func handleTap(at p: CGPoint) {
        takeNotes()
        let now = Date()
        let isDouble = now.timeIntervalSince(lastTap.time) < 0.35
            && hypot(p.x - lastTap.loc.x, p.y - lastTap.loc.y) < 18
        lastTap = (now, p)
        let cmd   = NSEvent.modifierFlags.contains(.command)
        let shift = NSEvent.modifierFlags.contains(.shift)

        if isDouble {
            if let hit = note(at: p) {
                // A double click on a note inside a multiple selection → it deletes the whole selection.
                if selectedIDs.contains(hit.id) && selectedIDs.count > 1 {
                    viewModel.deleteMidiNotes(fromObject: object.id, noteIDs: selectedIDs)
                } else {
                    viewModel.deleteMidiNote(fromObject: object.id, noteID: hit.id)
                }
            } else {
                let pitch = pitch(atY: p.y)
                let startBeat = cellStart(atX: p.x)
                let length = snapOn ? cellBeats(at: startBeat) : 1.0
                viewModel.addMidiNote(toObject: object.id, pitch: pitch,
                                      startBeat: startBeat, lengthBeats: length)
            }
            return
        }

        // A plain click: selecting notes (the same logic as clips). It also consumes the
        // event so as not to move the cursor through the timeline's canvas.
        if let hit = note(at: p) {
            if cmd {
                if selectedIDs.contains(hit.id) { viewModel.selectedMidiNoteIDs.remove(hit.id) }
                else { viewModel.selectedMidiNoteIDs.insert(hit.id) }
            } else if shift {
                selectRange(to: hit)
            } else {
                viewModel.selectedMidiNoteIDs = [hit.id]
                viewModel.select(object.id, additive: false)
            }
        } else if !cmd && !shift {
            // A click on the empty background: it deselects the notes AND lays the playback cursor
            // at the time clicked (so as to play from there).
            viewModel.selectedMidiNoteIDs = []
            viewModel.select(object.id, additive: false)
            // The black cursor (the playhead) snapped to the grid, as in the timeline.
            onSeekToTime(max(0, object.startTime + scale.seconds(snapped(scale.beat(atX: p.x)))))
        }
    }

    /// The hand is on the notes: this clip's piano-roll context, and the points of their curves let go (I-MID-30).
    private func takeNotes() {
        viewModel.focusedMidiClipID = object.id
        if viewModel.midiCurveSelection != nil { viewModel.midiCurveSelection = nil }
    }

    /// A ⇧ selection: it takes in every note inside the box (time × pitch) between the current
    /// selection and the note clicked (the counterpart of the shift extension on clips).
    private func selectRange(to hit: MidiNote) {
        let sel = object.midiNotes.filter { selectedIDs.contains($0.id) }
        guard !sel.isEmpty else { viewModel.selectedMidiNoteIDs = [hit.id]; return }
        let beatLo = min(sel.map(\.startBeat).min()!, hit.startBeat)
        let beatHi = max(sel.map { $0.startBeat + $0.lengthBeats }.max()!,
                         hit.startBeat + hit.lengthBeats)
        let pLo = min(sel.map(\.pitch).min()!, hit.pitch)
        let pHi = max(sel.map(\.pitch).max()!, hit.pitch)
        viewModel.selectedMidiNoteIDs = Set(
            visibleNotes.filter {
                $0.startBeat < beatHi && ($0.startBeat + $0.lengthBeats) > beatLo
                && $0.pitch >= pLo && $0.pitch <= pHi
            }.map(\.id)
        )
    }

    // MARK: - Drag (resize / move / velocity)

    private func endDrag() {
        // The left edge pulled: the note starts elsewhere on its curve (I-MID-35).
        if let d = drag, d.mode == .resizeL { viewModel.settleMidiPitches(Set(d.origs.keys), inClip: object.id) }
        drag = nil; rubber = nil; stretch = nil
    }

    private func handleDragChanged(_ value: DragGesture.Value) {
        // ── Initialisation ──────────────────────────────────────────────────────
        if drag == nil && rubber == nil && stretch == nil {
            takeNotes()
            // A grip of the frame first, as in the automations: every other selected note still offers its own edges.
            if let handle = frameGrip(at: value.startLocation), let extent = PianoRollStretch.extent(Array(selectedSpans.values)) {
                stretch = StretchDrag(handle: handle, origs: selectedSpans, extent: extent)
                viewModel.beginMidiNoteEdit()
            }
        }
        if stretch != nil { pullFrame(value); return }
        if drag == nil && rubber == nil {
            let cmd   = NSEvent.modifierFlags.contains(.command)
            let shift = NSEvent.modifierFlags.contains(.shift)
            if let (hit, zone) = hitZone(at: value.startLocation) {
                let option = NSEvent.modifierFlags.contains(.option)
                // ⌘ does not mean the same thing depending on where one grabbed — and above all, the
                // ZONE is the only thing this gesture knows from the click onwards: the modifiers are
                // read on the FIRST MOVEMENT (the drag starts at 4 px), so much later.
                // Deciding 'velocity' on ⌘ whatever the place made resizing impossible as soon as ⌘
                // was pressed between the click on the edge and the movement: the gesture flipped to
                // velocity. On an edge, ⌘ means 'leave the grid' (`effectiveSnapEnabled` inverts the
                // snap, reread continuously during the drag); velocity, for its part, stays the ⌘ of
                // the note's BODY.
                let mode: NoteDrag.Mode
                switch zone {
                case .left:  mode = .resizeL
                case .right: mode = .resizeR
                case .body:  mode = cmd ? .velocity : .moveBody
                }
                let isResize = (mode == .resizeL || mode == .resizeR)

                // The note grabbed enters the selection if it was not in it. On a resize, ⌘ no longer
                // means 'additive' (it serves the grid): grabbing a note outside the selection
                // replaces it (so the resize is that note's alone), grabbing one inside keeps it
                // (and the resize carries the whole selection).
                if !selectedIDs.contains(hit.id) {
                    if (cmd && !isResize) || shift { viewModel.selectedMidiNoteIDs.insert(hit.id) }
                    else                           { viewModel.selectedMidiNoteIDs = [hit.id] }
                }

                if option, mode == .moveBody {
                    // An alt-drag = it duplicates the selection IN PLACE then moves the copies (the
                    // originals stay put), like the clips' alt-drag. The undo is pushed by the
                    // duplication; so we do not call beginMidiNoteEdit.
                    let affectedIDs = selectedIDs.union([hit.id])
                    let (newNotes, oldToNew) = viewModel.duplicateMidiNotesInPlace(
                        inObject: object.id, noteIDs: affectedIDs)
                    if !newNotes.isEmpty {
                        viewModel.selectedMidiNoteIDs = Set(newNotes.map(\.id))
                        let origs = Dictionary(uniqueKeysWithValues: newNotes.map { ($0.id, $0) })
                        let grab  = oldToNew[hit.id] ?? newNotes[0].id
                        drag = NoteDrag(grabbedID: grab, mode: .moveBody,
                                        origs: origs, start: value.startLocation,
                                        pitchAxis: cropOn ? usedPitches : [])
                    }
                } else {
                    // Resize, move, velocity: the whole selection (the grabbed note included).
                    let affectedIDs: Set<UUID> = selectedIDs.union([hit.id])
                    let origs = Dictionary(uniqueKeysWithValues:
                        object.midiNotes.filter { affectedIDs.contains($0.id) }.map { ($0.id, $0) })
                    drag = NoteDrag(grabbedID: hit.id, mode: mode, origs: origs, start: value.startLocation,
                                    pitchAxis: cropOn ? usedPitches : [])
                    viewModel.beginMidiNoteEdit()
                }
            } else {
                // An empty background → a rubber band. ⌘/⇧ = additive (it preserves the current selection).
                rubber = RubberState(origin: value.startLocation, current: value.startLocation,
                                     base: (cmd || shift) ? selectedIDs : [])
            }
        }

        // ── Rubber band ─────────────────────────────────────────────────────────
        if rubber != nil {
            rubber!.current = value.location
            let box = rubber!.rect
            let inBox = Set(object.midiNotes.filter { rect(for: $0)?.intersects(box) ?? false }.map(\.id))
            viewModel.selectedMidiNoteIDs = rubber!.base.union(inBox)
            return
        }

        // ── Dragging note(s) ─────────────────────────────────────────────────────
        guard let d = drag, let grab = d.origs[d.grabbedID] else { return }
        let dx = value.location.x - d.start.x
        let dy = value.location.y - d.start.y

        switch d.mode {
        case .resizeR:
            // The delta is computed on the grabbed note's snapped edge, then applied to every
            // selected note (@see PianoRollResize); each keeps its own bounds.
            let newLen = snapped(scale.beat(grab.startBeat + grab.lengthBeats, carried: dx)) - grab.startBeat
            viewModel.setMidiNoteSpans(
                PianoRollResize.resizeEnd(spans(of: d.origs), grabbed: d.grabbedID,
                                          deltaBeats: newLen - grab.lengthBeats, minLen: snapOn ? cellBeats(at: grab.startBeat) : 0.05),
                inObject: object.id)

        case .resizeL:
            let newStart = snapped(scale.beat(grab.startBeat, carried: dx))
            viewModel.setMidiNoteSpans(
                PianoRollResize.resizeStart(spans(of: d.origs), grabbed: d.grabbedID,
                                          deltaBeats: newStart - grab.startBeat, minLen: snapOn ? cellBeats(at: grab.startBeat) : 0.05),
                inObject: object.id)

        case .moveBody:
            // A common delta computed on the grabbed note (snapped), applied to the whole selection.
            let newGrabbed = max(0, snapped(scale.beat(grab.startBeat, carried: dx)))
            let deltaBeats = newGrabbed - grab.startBeat
            let dRows      = Int((dy / rowHeight).rounded())
            let origs = d.origs
            let axis  = d.pitchAxis
            viewModel.updateMidiNotes(inObject: object.id) { notes in
                for i in notes.indices {
                    guard let o = origs[notes[i].id] else { continue }
                    notes[i].startBeat = max(0, o.startBeat + deltaBeats)
                    notes[i].pitch     = movedPitch(from: o.pitch, dRows: dRows, axis: axis)
                }
            }

        case .velocity:
            // ⌘ chose the mode (velocity); ⇧ held on top makes it fine (⌘⇧ + drag).
            let travel = d.fine.effective(-dy, fine: NSEvent.modifierFlags.contains(.shift))
            let dv = Int((travel / noteAreaHeight * 127).rounded())
            let origs = d.origs
            viewModel.updateMidiNotes(inObject: object.id) { notes in
                for i in notes.indices {
                    guard let o = origs[notes[i].id] else { continue }
                    notes[i].velocity = (o.velocity + dv).clamped(to: 0...127)
                }
            }
        }
    }
}
