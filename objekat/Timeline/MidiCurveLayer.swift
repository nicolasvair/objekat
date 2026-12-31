import SwiftUI
import AppKit
import Perception

/// The hand on the curves of a clip's notes (MPE): the bend on the notes, or the pressure or the timbre in the band under them.
///
/// On the notes, the curves only have what is close to them: the rest of the gestures is the notes' (`Hands`, I-MID-34).
///
/// Gestures, the automations' own (@see AutomationBandView): a double click makes a point (on the line, exactly on it) or
/// deletes the one there; dragging a point or a line moves it; ⌥ on a line bends it, ⌥ + double click straightens it; dragging the
/// background (with ⌥ on the notes) takes points, that move together and, from two on, wear the frame with eight grips. ⇧ = fine, ⌘ inverts the grid: the time's, and
/// for the bend the pitch's, each with its own snap.
/// The notes selected answer first where several curves cross. The geometry and its rules are `MidiCurveGeometry`'s.
struct MidiCurveLayer: View {
    var viewModel: EditViewModel
    let object: SoundObject
    let geo: MidiCurveGeometry
    let secPerBeat: Double
    let width: Double
    let height: Double
    /// The bend's layer lies on the notes: their own gestures, for all that is not a curve's. nil in the band under them.
    var hands: Hands? = nil
    var onSeekToTime: (Double) -> Void = { _ in }

    /// Hand travel (px) from one end of a line's curvature to the other: the automations'.
    private static let curveTravel = 120.0
    private static let timeDeadZone = 4.0

    /// The notes' hands (@see PianoRollView.curveHands). One gesture has one owner, chosen where it starts.
    struct Hands {
        let under: (CGPoint) -> MidiCurveGeometry.Under
        /// A grip of the frame of the notes selected.
        let grip: (CGPoint) -> Bool
        let tap: (CGPoint) -> Void
        let drag: (DragGesture.Value) -> Void
        let end: () -> Void
        /// The hover, and whether the notes choose the cursor.
        let hover: (HoverPhaseCompat, Bool) -> Void
    }

    private struct Drag {
        enum Mode {
            case move(value: Float, time: Double, note: UUID)
            /// Lines only: time stands still, at the `beat` the hand took it.
            case shift(value: Float, note: UUID, beat: Double)
            case curve(MidiCurvePointRef, rising: Bool)
            case frame(AutomationTransform.Handle, box: CGRect, span: AutomationTransform.TimeSpan)
            case trace(base: Set<MidiCurvePointRef>)
        }
        let mode: Mode
        let origs: MidiCurveGeometry.Curves
        let taken: Set<MidiCurvePointRef>
        let starts: [UUID: Double]
        let heard: EditViewModel.HeardBends
        let fineX = FineAdjustTracker(fine: NSEvent.modifierFlags.contains(.shift))
        let fineY = FineAdjustTracker(fine: NSEvent.modifierFlags.contains(.shift))
        var grip = AutomationTransform.FineTravel(fine: NSEvent.modifierFlags.contains(.shift))
        var live: AutomationTransform.Request? = nil
        var rect: CGRect? = nil
    }
    @State private var drag: Drag? = nil
    /// The gesture under way is the notes'.
    @State private var toNotes = false
    @State private var hover: (hit: MidiCurveGeometry.Hit?, frame: Bool, x: Double) = (nil, false, 0)
    @State private var readout: (p: CGPoint, text: String)? = nil
    /// The notes selected before the click, which may have been the first half of a double one.
    @State private var lastTap: (time: Date, loc: CGPoint, notes: Set<UUID>) = (.distantPast, .zero, [])

    private var kind: MidiNoteCurveKind { geo.kind }
    private var picked: Set<UUID> { viewModel.selectedMidiNoteIDs }
    private var selected: Set<MidiCurvePointRef> {
        viewModel.liveMidiCurveSelection.flatMap { $0.clipID == object.id && $0.kind == kind ? $0.points : nil } ?? []
    }
    private var frame: (box: CGRect, span: AutomationTransform.TimeSpan)? {
        geo.frame(of: selected, bandHeight: kind == .bend ? nil : height)
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    private var perceivedBody: some View {
        ZStack(alignment: .topLeading) {
            // The hover and the drag are read HERE: a canvas's own closure does not have it redrawn for a `@State`.
            PerceivedCanvas { [hover, drag, selected, frame] ctx, _ in
                draw(ctx, hover: hover, drag: drag, selected: selected, frame: frame?.box)
            }.allowsHitTesting(false)
            if let r = readout { MidiReadout(text: r.text, at: r.p, width: width, height: height) }
            if let r = drag?.rect {
                Rectangle().fill(Color.accentColor.opacity(0.12))
                    .overlay(Rectangle().stroke(Color.accentColor.opacity(0.7), lineWidth: 1))
                    .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                    .allowsHitTesting(false)
            }
            Color.clear
                .contentShape(Rectangle())
                .spatialTapCompat { handleTap(at: $0) }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { handleDrag($0) }
                        .onEnded { _ in endDrag() }
                )
                .onContinuousHoverCompat { handleHover($0) }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
    }

    // MARK: Under the hand

    private func hit(at p: CGPoint, first: Set<UUID>) -> MidiCurveGeometry.Hit? {
        geo.hit(at: p, first: first, under: hands?.under(p) ?? .void)
    }

    private func frameGrip(at p: CGPoint) -> AutomationTransform.Handle? {
        frame.flatMap { AutomationBoxGrips.hit(at: p, among: AutomationBoxGrips.centers(of: $0.box)) }
    }

    /// The notes' gesture: off the curves and off the points' frame. ⌥ in the void draws the points' rectangle.
    private func isNotes(at p: CGPoint, option: Bool = false) -> Bool {
        guard let hands, frameGrip(at: p) == nil else { return false }
        if hands.grip(p) { return true }
        return hit(at: p, first: picked) == nil && !(option && hands.under(p) == .void)
    }

    // MARK: Drawing

    private func draw(_ ctx: GraphicsContext, hover: (hit: MidiCurveGeometry.Hit?, frame: Bool, x: Double), drag: Drag?,
                      selected: Set<MidiCurvePointRef>, frame: CGRect?) {
        let picked = self.picked
        let hit = hover.hit
        for tr in geo.traces {
            let x0 = geo.x(tr, 0), x1 = geo.x(tr, tr.length)
            guard x1 >= 0, x0 <= width else { continue }
            let strong = picked.isEmpty || picked.contains(tr.noteID) || drag?.taken.contains { $0.noteID == tr.noteID } == true
            if case .line(let id, let pts, _)? = hit, id == tr.noteID {
                // What the gesture would move, and nothing else.
                let t = geo.t(tr, atX: hover.x)
                let from = pts.map { tr.points[min($0, tr.points.count - 1)].t }.last { $0 <= t } ?? 0
                let to = pts.map { tr.points[min($0, tr.points.count - 1)].t }.first { $0 > t } ?? tr.length
                ctx.stroke(line(geo.path(tr, from: from, to: to)), with: .color(.white.opacity(0.3)),
                           style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
            }
            let path = line(geo.path(tr))
            // On the notes, blue on blue would be lost.
            if kind == .bend { ctx.stroke(path, with: .color(.black.opacity(strong ? 0.55 : 0.2)), lineWidth: 3.5) }
            ctx.stroke(path, with: .color((kind == .bend ? Color.white : .accentColor).opacity(strong ? 0.95 : 0.35)),
                       style: StrokeStyle(lineWidth: 1.5, dash: tr.points.isEmpty ? [3, 3] : []))
            for i in tr.points.indices where tr.shows(i) {
                let c = geo.center(tr, i), ref = MidiCurvePointRef(noteID: tr.noteID, index: i)
                func disc(_ r: Double) -> Path { Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)) }
                if hit == .point(ref) {
                    ctx.fill(disc(10), with: .radialGradient(Gradient(colors: [.white.opacity(0.32), .white.opacity(0)]),
                                                             center: c, startRadius: 0, endRadius: 10))
                }
                if kind == .bend { ctx.fill(disc(4), with: .color(.black.opacity(strong ? 0.55 : 0.2))) }
                ctx.fill(disc(3), with: .color((kind == .bend ? Color.white : .accentColor).opacity(strong ? 1 : 0.35)))
                if selected.contains(ref) { ctx.stroke(disc(5.5), with: .color(.accentColor), lineWidth: 1.5) }
            }
        }
        if case .frame(_, let box, _)? = drag?.mode, let r = drag?.live {
            let quad = AutomationTransform.drawnQuad(r, box: box, t0: box.minX / geo.pxPerBeat, t1: box.maxX / geo.pxPerBeat) { $0 * geo.pxPerBeat }
            TransformBoxDrawing.draw(outline: quad, grips: AutomationTransform.quadHandles(quad), color: .primary, in: ctx)
        } else if let box = frame {
            let grips = AutomationBoxGrips.centers(of: box).map(\.1)
            TransformBoxDrawing.draw(outline: [grips[0], grips[2], grips[7], grips[5]], grips: hover.frame ? grips : [], color: .primary, in: ctx)
        }
    }

    private func line(_ points: [CGPoint]) -> Path {
        var p = Path()
        p.addLines(points)
        return p
    }

    private func text(_ v: Float, of note: UUID) -> String {
        guard kind == .bend else { return String(format: "%.0f %%", Double(v) * 100) }
        if viewModel.pitchGridMode == .frequencies, let pitch = geo.trace(note)?.pitch { return PianoRollView.hertz(pitch, Double(v)) }
        let s = v == v.rounded() ? String(format: v == 0 ? "%.0f" : "%+.0f", v) : String(format: "%+.2f", v)
        return L("midi.curve.semitones", s)
    }

    private func show(_ v: Float, of note: UUID, at p: CGPoint) { readout = (p, text(v, of: note)) }

    // MARK: Hover

    private func handleHover(_ phase: HoverPhaseCompat) {
        guard drag == nil, !toNotes else { return }
        guard case .active(let p) = phase else {
            hands?.hover(phase, false)
            if hover.hit != nil || hover.frame { hover = (nil, false, 0) }
            if readout != nil { readout = nil }
            return
        }
        let notes = isNotes(at: p)
        hands?.hover(phase, notes)
        let frame = self.frame
        let over = frame.map { $0.box.insetBy(dx: -AutomationBoxGrips.grab, dy: -AutomationBoxGrips.grab).contains(p) } ?? false
        let grip = frameGrip(at: p)
        let hit = grip == nil && !notes ? self.hit(at: p, first: picked) : nil
        if hover.hit != hit || hover.frame != over { hover = (hit, over, p.x) }
        switch hit {
        case .point(let r)?:
            if let tr = geo.trace(r.noteID) { show(tr.points[r.index].v, of: r.noteID, at: geo.center(tr, r.index)) }
            TimelineCursorKeeper.set(.openHand)
        case .line(let id, _, let owner)?:
            if let tr = geo.trace(id) {
                let v = geo.value(tr, at: geo.t(tr, atX: p.x))
                show(v, of: id, at: CGPoint(x: p.x, y: geo.y(tr, v)))
            }
            TimelineCursorKeeper.set(owner != nil && NSEvent.modifierFlags.contains(.option) ? .crosshair : .resizeUpDown)
        case nil:
            if readout != nil { readout = nil }
            if notes { return }
            switch grip {
            case .left?, .right?: TimelineCursorKeeper.set(.resizeLeftRight)
            case .top?, .bottom?: TimelineCursorKeeper.set(.resizeUpDown)
            case nil: TimelineCursorKeeper.set(.arrow)
            default: TimelineCursorKeeper.set(.crosshair)
            }
        }
    }

    // MARK: Clicks

    /// The curves take the keyboard, with these points; `note` joins the notes selected, or replaces them.
    private func take(_ points: Set<MidiCurvePointRef>, note: UUID? = nil) {
        if let note, !picked.contains(note) { viewModel.selectedMidiNoteIDs = [note] }   // its `didSet` drops the points: first
        viewModel.select(object.id, additive: false)
        viewModel.selectMidiCurvePoints(points, kind: kind, inClip: object.id)
    }

    /// The note a drag selects: none while the true intervals of another one are drawn, for the hand to tune to (I-MID-39).
    private func selecting(_ note: UUID) -> UUID? { geo.guide == nil ? note : nil }

    private func handleTap(at p: CGPoint) {
        if let hands, isNotes(at: p) {
            lastTap.time = .distantPast   // the notes count their own double clicks
            hands.tap(p)
            return
        }
        let flags = NSEvent.modifierFlags, now = Date()
        let isDouble = now.timeIntervalSince(lastTap.time) < 0.35 && hypot(p.x - lastTap.loc.x, p.y - lastTap.loc.y) < 18
        let before = isDouble ? lastTap.notes : picked
        lastTap = (now, p, before)
        if isDouble { doubleTap(at: p, notes: before, straighten: flags.contains(.option)); return }

        let adds = flags.contains(.command) || flags.contains(.shift)
        switch hit(at: p, first: picked) {
        case .point(let r)?:
            let was = selected
            if adds {
                if !picked.contains(r.noteID) { viewModel.selectedMidiNoteIDs.insert(r.noteID) }
                take(was.symmetricDifference([r]))
            } else {
                take([r], note: r.noteID)
            }
        case .line(let id, _, _)?: pickNote(id, adds: adds)
        case nil:
            guard !adds else { return }
            // The background: nothing selected, and the playback cursor goes there, as in the notes.
            viewModel.selectedMidiNoteIDs = []
            take([])
            onSeekToTime(max(0, object.startTime + snapped(p.x / geo.pxPerBeat) * secPerBeat))
        }
    }

    private func pickNote(_ id: UUID, adds: Bool) {
        if adds { viewModel.selectedMidiNoteIDs.formSymmetricDifference([id]) } else { viewModel.selectedMidiNoteIDs = [id] }
        guard hands != nil else { take([]); return }
        // On the notes, the line clicked is a way to take its note: ⌫ is the note's.
        viewModel.focusedMidiClipID = object.id
        viewModel.select(object.id, additive: false)
    }

    private func doubleTap(at p: CGPoint, notes: Set<UUID>, straighten: Bool) {
        let hit = hit(at: p, first: notes)
        if straighten, case .line(let id, _, let owner)? = hit {
            guard let owner, var pts = geo.trace(id)?.points else { return }
            pts[owner].c = 0
            lay([id: pts], [], notes: notes.contains(id) ? notes : [id])
            return
        }
        if case .point(let r)? = hit, var pts = geo.trace(r.noteID)?.points {
            pts.remove(at: r.index)
            lay([r.noteID: pts], [], notes: notes.contains(r.noteID) ? notes : [r.noteID])
            hover.hit = nil; readout = nil
            return
        }
        // The note meant: the one whose line is under the hand, else the nearest of the notes selected, else the nearest around.
        var target: MidiCurveGeometry.Trace? = nil, onLine = false
        if case .line(let id, _, _)? = hit { target = geo.trace(id); onLine = true }
        if target == nil, !notes.isEmpty { target = geo.nearestLine(at: p, among: geo.traces.filter { notes.contains($0.noteID) })?.trace }
        if target == nil, let near = geo.nearestLine(at: p) { target = near.trace }
        guard let tr = target else { return }
        let t = min(max(0, snapped(tr.start + geo.t(tr, atX: p.x)) - tr.start), tr.length)
        let v = onLine ? geo.value(tr, at: t) : geo.rounded(tr, geo.value(tr, atY: p.y), atBeat: tr.start + t, fine: false, snap: viewModel.effectivePitchSnap)
        // A line cut by a point laid on it keeps its shape.
        var pts = tr.points, c: Float = 0
        if onLine, let cut = AutomationCurveMath.cutCurvatures(at: t, in: pts) { pts[cut.leftIndex].c = cut.left; c = cut.right }
        let i = pts.firstIndex { $0.t > t } ?? pts.count
        pts.insert(AutomationPoint(t: t, v: v, c: c), at: i)
        lay([tr.noteID: pts], [.init(noteID: tr.noteID, index: i)], notes: notes.contains(tr.noteID) ? notes : [tr.noteID])
    }

    /// `heard`: how the notes sounded before the hand. The bends drawn hold what the reference adds, their curves do not (M-MID-43).
    private func write(_ curves: MidiCurveGeometry.Curves, from heard: EditViewModel.HeardBends) {
        guard kind == .bend, !heard.isEmpty else { return viewModel.setMidiNoteCurves(curves, kind: kind, inObject: object.id) }
        viewModel.setHeardMidiNoteBends(curves, from: heard, inObject: object.id)
    }

    /// One edit of a click: one undo.
    private func lay(_ curves: MidiCurveGeometry.Curves, _ points: Set<MidiCurvePointRef>, notes: Set<UUID>) {
        viewModel.beginMidiNoteEdit()
        write(curves, from: viewModel.heardBends(of: object))
        if kind == .bend { viewModel.settleMidiPitches(Set(curves.keys), inClip: object.id) }
        viewModel.selectedMidiNoteIDs = notes
        take(points)
    }

    // MARK: Drags

    /// A beat of the clip, on the grid.
    private func snapped(_ beat: Double) -> Double {
        let g = viewModel.snapGrid(at: geo.pxPerBeat / secPerBeat)
        guard viewModel.effectiveSnapEnabled, g > 0 else { return beat }
        return (((object.startTime + beat * secPerBeat) / g).rounded() * g - object.startTime) / secPerBeat
    }

    private func begin(at p: CGPoint) -> Drag {
        let flags = NSEvent.modifierFlags
        var origs = Dictionary(uniqueKeysWithValues: geo.traces.map { ($0.noteID, $0.points) })
        let starts = Dictionary(uniqueKeysWithValues: geo.traces.map { ($0.noteID, $0.start) })
        let was = selected, heard = viewModel.heardBends(of: object)
        if let f = frame, let h = frameGrip(at: p) {
            viewModel.beginMidiNoteEdit()
            return Drag(mode: .frame(h, box: f.box, span: f.span), origs: origs, taken: was, starts: starts, heard: heard)
        }
        switch hit(at: p, first: picked) {
        case .point(let r)?:
            let taken = was.contains(r) ? was : [r]
            take(taken, note: selecting(r.noteID))
            viewModel.beginMidiNoteEdit()
            let o = origs[r.noteID]![r.index]
            return Drag(mode: .move(value: o.v, time: o.t, note: r.noteID), origs: origs, taken: taken, starts: starts, heard: heard)
        case .line(let id, let pts, let owner)?:
            let orig = origs[id]!
            if flags.contains(.option), let owner {
                take([], note: selecting(id))
                viewModel.beginMidiNoteEdit()
                return Drag(mode: .curve(.init(noteID: id, index: owner), rising: orig[owner + 1].v > orig[owner].v),
                            origs: origs, taken: [], starts: starts, heard: heard)
            }
            // A note with no curve: its line is a value it does not have yet, held from the start by one point.
            let rest = geo.trace(id)?.rest ?? kind.rest
            if orig.isEmpty { origs[id] = [AutomationPoint(t: 0, v: rest)] }
            let held = Set((orig.isEmpty ? [0] : pts).map { MidiCurvePointRef(noteID: id, index: $0) })
            let carried = !orig.isEmpty && held.isSubset(of: was)
            take(carried ? was : [], note: selecting(id))
            viewModel.beginMidiNoteEdit()
            let v = orig.isEmpty ? rest : orig[pts[0]].v
            return Drag(mode: .shift(value: v, note: id, beat: p.x / geo.pxPerBeat), origs: origs, taken: carried ? was : held, starts: starts, heard: heard)
        case nil:
            let base = flags.contains(.shift) || flags.contains(.command) ? was : []
            viewModel.select(object.id, additive: false)
            return Drag(mode: .trace(base: base), origs: origs, taken: [], starts: starts, heard: heard)
        }
    }

    /// A note's number is settled once the hand lets go, never under it.
    private func endDrag() {
        if toNotes { toNotes = false; hands?.end() }
        if let d = drag, kind == .bend {
            var ids = Set(d.taken.map(\.noteID))
            if case .curve(let r, _) = d.mode { ids.insert(r.noteID) }
            viewModel.settleMidiPitches(ids, inClip: object.id)
        }
        drag = nil; readout = nil
    }

    private func handleDrag(_ g: DragGesture.Value) {
        if drag == nil, !toNotes, isNotes(at: g.startLocation, option: NSEvent.modifierFlags.contains(.option)) {
            toNotes = true
            hover = (nil, false, 0); readout = nil
        }
        if toNotes { hands?.drag(g); return }
        if drag == nil { drag = begin(at: g.startLocation) }
        guard var d = drag else { return }
        let fine = NSEvent.modifierFlags.contains(.shift)
        let rawDx = g.location.x - g.startLocation.x
        let dx = d.fineX.effective(rawDx, fine: fine), dy = d.fineY.effective(g.location.y - g.startLocation.y, fine: fine)

        switch d.mode {
        case .move(let value, let time, let note):
            guard let held = geo.trace(note) else { return }
            var dt = 0.0
            // A hand that has not gone sideways leaves the time alone.
            if abs(rawDx) >= Self.timeDeadZone, let tr = geo.trace(note), let start = d.starts[note] {
                dt = min(max(0, snapped(start + time + dx / geo.pxPerBeat) - start), tr.length) - time
            }
            let v = geo.rounded(held, Double(value) - dy / geo.pxPerUnit, atBeat: held.start + time + dt, fine: fine, snap: viewModel.effectivePitchSnap)
            carry(d, dt: dt, dv: isStill(dy, fine) ? 0 : v - value, from: value, of: note, at: g.location)
        case .shift(let value, let note, let beat):
            guard let held = geo.trace(note) else { return }
            let v = geo.rounded(held, Double(value) - dy / geo.pxPerUnit, atBeat: beat, fine: fine, snap: viewModel.effectivePitchSnap)
            carry(d, dt: 0, dv: isStill(dy, fine) ? 0 : v - value, from: value, of: note, at: g.location)
        case .curve(let r, let rising):
            guard var pts = d.origs[r.noteID] else { return }
            pts[r.index].c = AutomationCurveShape.detented(pts[r.index].c, knobTravel: (rising ? 1 : -1) * dy * 2 / Self.curveTravel,
                                                           deadZone: AutomationCurveShape.knobDetentDrag)
            write([r.noteID: pts], from: d.heard)
            readout = (g.location, String(format: L("automation.curveReadout"), AutomationCurveShape.knob(forCurvature: Double(pts[r.index].c))))
        case .frame(let handle, let box, let span):
            let pulled = handle.pullsTop ? box.minY : box.maxY, opposite = handle.pullsTop ? box.maxY : box.minY
            // The hand's travel, not its place: the box stands a margin away from the points.
            let edge = handle == .left ? span.t0 : span.t1
            let r = AutomationTransform.request(handle, span: span,
                                                verticalK: AutomationTransform.boxFactor(pulled: pulled, opposite: opposite,
                                                                                         pointer: pulled + g.location.y - g.startLocation.y),
                                                targetT: snapped(edge + rawDx / geo.pxPerBeat), fine: fine, travel: &d.grip)
            d.live = r
            drag = d
            let out = MidiCurveGeometry.transformed(d.origs, d.taken, r, starts: d.starts, kind)
            write(out.curves, from: d.heard)
            viewModel.selectMidiCurvePoints(out.taken, kind: kind, inClip: object.id)
            if case .scale(_, let k) = r.time { readout = (g.location, String(format: L("automation.timeStretchReadout"), k)) }
            else { readout = (g.location, String(format: "×%.2f", r.valueK)) }
        case .trace(let base):
            let rect = CGRect(x: min(g.startLocation.x, g.location.x), y: min(g.startLocation.y, g.location.y),
                              width: abs(rawDx), height: abs(g.location.y - g.startLocation.y))
            d.rect = rect
            drag = d
            // In the band the curves lie over each other: only those of the notes selected are taken, when there are any.
            let among = kind == .bend || picked.isEmpty ? nil : picked
            viewModel.selectMidiCurvePoints(base.union(geo.points(in: rect, among: among)), kind: kind, inClip: object.id)
        }
    }

    /// Not gone up or down: the value stays, on a line of the grid or off it. Snapped, one pixel would send it to the nearest line.
    private func isStill(_ dy: Double, _ fine: Bool) -> Bool {
        abs(dy) < (kind == .bend && !fine && viewModel.effectivePitchSnap ? 3 : 1)
    }

    private func carry(_ d: Drag, dt: Double, dv: Float, from value: Float, of note: UUID, at p: CGPoint) {
        let out = MidiCurveGeometry.moved(d.origs, d.taken, dt: dt, dv: dv, kind)
        write(out.curves, from: d.heard)
        // A line held without its points selected stays that way.
        if !selected.isEmpty { viewModel.selectMidiCurvePoints(out.taken, kind: kind, inClip: object.id) }
        show(min(max(value + dv, kind.range.lowerBound), kind.range.upperBound), of: note, at: p)
    }
}
