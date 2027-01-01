import CoreGraphics
import Foundation

/// A point of a note's curve: the note, and its place in the curve (which is kept in order).
struct MidiCurvePointRef: Hashable {
    var noteID: UUID
    var index: Int
}

/// The curves of the notes of a clip, as a piano roll draws them (@see MidiCurveLayer): where each one is, what is under the
/// hand, and what the hand does to them. The bend lies on the notes, a semitone being one row; pressure and timbre share the
/// band's height. Pure: asserted by `tools/test_midi_curve_geometry.swift`.
struct MidiCurveGeometry {

    /// One note's curve. Times in beats: `start` from the clip, the points from the note.
    struct Trace {
        let noteID: UUID
        let start: Double
        let length: Double
        let points: [AutomationPoint]
        /// The y of the value 0.
        let y0: Double
        var pitch = 60
        /// What an empty curve is worth, when it is not the kind's own (a note corrected by the reference).
        var rest: Float? = nil

        /// A point behind an edge of the note is kept, neither drawn nor taken.
        func shows(_ i: Int) -> Bool { points[i].t >= -1e-9 && points[i].t <= length + 1e-9 }
    }

    enum Hit: Equatable {
        case point(MidiCurvePointRef)
        /// The line between points: those it stands on, and the one that carries its curvature (nil: flat, or an end).
        case line(UUID, points: [Int], owner: Int?)

        var noteID: UUID {
            switch self {
            case .point(let r): return r.noteID
            case .line(let id, _, _): return id
            }
        }
    }

    typealias Curves = [UUID: [AutomationPoint]]

    let kind: MidiNoteCurveKind
    let scale: BeatScale
    /// One semitone, or the whole 0…1.
    let pxPerUnit: Double
    let traces: [Trace]
    /// The pitch grid shown, when it is not the whole semitones: the bend of its line nearest to `bend`, for a note's `pitch`, at a
    /// beat of the clip.
    var line: ((_ pitch: Int, _ bend: Double, _ beat: Double) -> Double)? = nil
    /// The one note selected, whose true interval is drawn: the others snap to it too (I-MID-39).
    var guide: UUID? = nil
    /// The size of the interval drawn round it, in semitones; nil = none.
    var just: Double? = nil

    static let pointGrab = 8.0
    static let lineGrab = 6.0

    /// What lies under the hand besides the curves. On a note's body they answer only close by, the rest being the note's (I-MID-34).
    enum Under: Equatable {
        case void
        /// `edge`: where the note is resized.
        case body(edge: Bool)
    }

    /// Under this height of row, a note's body leaves nothing to its curve.
    static let lowRow = 9.0

    /// How far above or below the hand a line and a point still answer.
    private func reach(_ under: Under) -> (line: Double, point: Double)? {
        guard case .body(let edge) = under else { return (Self.lineGrab, Self.pointGrab) }
        guard pxPerUnit >= Self.lowRow else { return nil }
        let line = max(2, pxPerUnit / 6)
        return edge ? (-1, max(2.5, line)) : (line, min(max(3, pxPerUnit / 3), Self.pointGrab))
    }

    func trace(_ id: UUID) -> Trace? { traces.first { $0.noteID == id } }
    func x(_ tr: Trace, _ t: Double) -> Double { scale.x(tr.start + t) }
    func y(_ tr: Trace, _ v: Float) -> Double { tr.y0 - Double(v) * pxPerUnit }
    func value(_ tr: Trace, atY y: Double) -> Double { (tr.y0 - y) / pxPerUnit }
    func t(_ tr: Trace, atX x: Double) -> Double { scale.beat(atX: x) - tr.start }
    func center(_ tr: Trace, _ i: Int) -> CGPoint { CGPoint(x: x(tr, tr.points[i].t), y: y(tr, tr.points[i].v)) }
    func value(_ tr: Trace, at t: Double) -> Float { AutomationCurveMath.value(at: t, in: tr.points, default: tr.rest ?? kind.rest) }

    // MARK: Drawing

    /// The line from one instant to another, bounded by the note.
    func path(_ tr: Trace, from: Double = 0, to: Double = .infinity) -> [CGPoint] {
        let lo = max(0, from), hi = min(tr.length, to)
        guard hi > lo else { return [] }
        var out = [CGPoint(x: x(tr, lo), y: y(tr, value(tr, at: lo)))]
        var last = lo
        for i in 0...tr.points.count {
            let end = i < tr.points.count ? min(tr.points[i].t, hi) : hi
            guard end >= lo else { continue }
            if i > 0, i < tr.points.count, tr.points[i - 1].c != 0, tr.points[i - 1].v != tr.points[i].v, end > last {
                let steps = max(2, min(256, Int((x(tr, end) - x(tr, last)) / 2)))
                for s in 1..<steps {
                    let t = last + (end - last) * Double(s) / Double(steps)
                    out.append(CGPoint(x: x(tr, t), y: y(tr, value(tr, at: t))))
                }
            }
            let reached = i < tr.points.count && tr.points[i].t <= hi
            out.append(CGPoint(x: x(tr, end), y: y(tr, reached ? tr.points[i].v : value(tr, at: end))))
            if !reached { break }
            last = end
        }
        return out
    }

    // MARK: Under the hand

    /// The nearest point, else the nearest line. `first`: the notes that answer before the others.
    func hit(at p: CGPoint, first: Set<UUID> = [], under: Under = .void) -> Hit? {
        guard let reach = reach(under) else { return nil }
        if !first.isEmpty, let h = nearest(at: p, among: traces.filter { first.contains($0.noteID) }, reach) { return h }
        return nearest(at: p, among: traces, reach)
    }

    private func nearest(at p: CGPoint, among traces: [Trace], _ reach: (line: Double, point: Double)) -> Hit? {
        var best: (d: Double, ref: MidiCurvePointRef)? = nil
        for tr in traces {
            for i in tr.points.indices where tr.shows(i) {
                let c = center(tr, i), d = Double(hypot(c.x - p.x, c.y - p.y))
                if d <= Self.pointGrab, abs(c.y - p.y) <= reach.point, d < best?.d ?? .infinity { best = (d: d, ref: MidiCurvePointRef(noteID: tr.noteID, index: i)) }
            }
        }
        if let best { return .point(best.ref) }
        guard let (tr, d) = nearestLine(at: p, among: traces), d <= reach.line else { return nil }
        let t = self.t(tr, atX: p.x)
        let right = tr.points.firstIndex { $0.t > t }
        let left = right.map { $0 > 0 ? $0 - 1 : nil } ?? (tr.points.isEmpty ? nil : tr.points.count - 1)
        let bends = left.flatMap { l in right.map { tr.points[l].v != tr.points[$0].v } } ?? false
        return .line(tr.noteID, points: [left, right].compactMap { $0 }, owner: bends ? left : nil)
    }

    /// The note whose line passes nearest above or below the hand.
    func nearestLine(at p: CGPoint, among wanted: [Trace]? = nil) -> (trace: Trace, distance: Double)? {
        (wanted ?? traces).compactMap { tr -> (trace: Trace, distance: Double)? in
            let t = self.t(tr, atX: p.x)
            guard t >= 0, t <= tr.length else { return nil }
            return (tr, abs(y(tr, value(tr, at: t)) - p.y))
        }.min { $0.distance < $1.distance }
    }

    func points(in rect: CGRect, among ids: Set<UUID>? = nil) -> Set<MidiCurvePointRef> {
        var out: Set<MidiCurvePointRef> = []
        for tr in traces where ids?.contains(tr.noteID) ?? true {
            for i in tr.points.indices where tr.shows(i) && rect.insetBy(dx: -4, dy: -4).contains(center(tr, i)) {
                out.insert(.init(noteID: tr.noteID, index: i))
            }
        }
        return out
    }

    // MARK: What the hand sets

    /// The height a note sounds at, in semitones, at a beat of the clip; before and after it, the one it starts or ends at.
    func height(_ tr: Trace, atBeat beat: Double) -> Double {
        Double(tr.pitch) + Double(value(tr, at: min(max(0, beat - tr.start), tr.length)))
    }

    /// What the hand sets on this note, at a beat of the clip. `snap`: the bend goes to the nearest line of the pitch grid (I-MID-28),
    /// or of the true interval of the note selected, which wins at the same distance.
    func rounded(_ tr: Trace, _ v: Double, atBeat beat: Double, fine: Bool, snap: Bool) -> Float {
        guard snap, kind == .bend else { return Self.rounded(v, kind, fine: fine) }
        var to = line?(tr.pitch, v, beat) ?? v.rounded()
        if let just, let guide, guide != tr.noteID, let g = trace(guide) {
            let root = height(g, atBeat: beat) - Double(tr.pitch), near = v < root ? root - just : root + just
            if abs(near - v) <= abs(to - v) + 1e-9 { to = near }
        }
        return Self.rounded(v, kind, fine: fine, line: to)
    }

    /// The `line` it is snapped to, else a tenth of a semitone; a hundredth of the pressure and the timbre. ⇧: ten times finer, never snapped.
    static func rounded(_ v: Double, _ kind: MidiNoteCurveKind, fine: Bool, line: Double? = nil) -> Float {
        let range = Double(kind.range.lowerBound)...Double(kind.range.upperBound)
        let v = min(max(v, range.lowerBound), range.upperBound)
        if kind == .bend, !fine, let line { return Float(min(max(line, range.lowerBound), range.upperBound)) }
        let per = (kind == .bend ? 10.0 : 100.0) * (fine ? 10 : 1)
        return Float((v * per).rounded() / per)
    }

    /// The curve with some of its points replaced, back in order, and where those went.
    static func replacing(_ points: [AutomationPoint], _ moved: [Int: AutomationPoint]) -> (points: [AutomationPoint], at: Set<Int>) {
        let order = points.indices.map { (i: $0, p: moved[$0] ?? points[$0]) }
            .sorted { $0.p.t != $1.p.t ? $0.p.t < $1.p.t : $0.i < $1.i }
        return (order.map(\.p), Set(order.indices.filter { moved[order[$0].i] != nil }))
    }

    /// Points carried by one common travel. They keep their differences: the first to reach a bound stops them all.
    static func moved(_ origs: Curves, _ taken: Set<MidiCurvePointRef>, dt: Double, dv: Float,
                      _ kind: MidiNoteCurveKind) -> (curves: Curves, taken: Set<MidiCurvePointRef>) {
        let values = taken.compactMap { r in origs[r.noteID].flatMap { $0.indices.contains(r.index) ? $0[r.index].v : nil } }
        guard let lo = values.min(), let hi = values.max() else { return ([:], []) }
        let dv = min(max(dv, kind.range.lowerBound - lo), kind.range.upperBound - hi)
        return mapped(origs, taken) { _, p in AutomationPoint(t: p.t + dt, v: p.v + dv, c: p.c) }
    }

    /// Points put through a grip of their frame. Up and down: the bend grows round the pitch its note starts at, the pressure and the
    /// timbre from the bottom or the top of their range, as an automation does.
    static func transformed(_ origs: Curves, _ taken: Set<MidiCurvePointRef>, _ r: AutomationTransform.Request,
                            starts: [UUID: Double], _ kind: MidiNoteCurveKind) -> (curves: Curves, taken: Set<MidiCurvePointRef>) {
        let rests = kind == .bend ? Dictionary(uniqueKeysWithValues: Set(taken.map(\.noteID)).map { id in
            (id, Double(AutomationCurveMath.value(at: 0, in: origs[id] ?? [], default: 0)))
        }) : [:]
        return mapped(origs, taken) { id, p in
            let start = starts[id] ?? 0, rest = rests[id] ?? 0
            let k = AutomationTransform.factor(r, atT: start + p.t), v = Double(p.v)
            let out = kind != .bend && r.anchorHigh ? 1 - (1 - v) * k : rest + (v - rest) * k
            return AutomationPoint(t: AutomationTransform.movedT(r, start + p.t) - start,
                                   v: Float(min(max(out, Double(kind.range.lowerBound)), Double(kind.range.upperBound))), c: p.c)
        }
    }

    private static func mapped(_ origs: Curves, _ taken: Set<MidiCurvePointRef>,
                               _ f: (UUID, AutomationPoint) -> AutomationPoint) -> (curves: Curves, taken: Set<MidiCurvePointRef>) {
        var curves: Curves = [:], refs: Set<MidiCurvePointRef> = []
        for (id, list) in Dictionary(grouping: taken, by: \.noteID) {
            guard let orig = origs[id] else { continue }
            let indices = list.map(\.index).filter(orig.indices.contains)
            let (points, at) = replacing(orig, Dictionary(uniqueKeysWithValues: indices.map { ($0, f(id, orig[$0])) }))
            curves[id] = points
            refs.formUnion(at.map { .init(noteID: id, index: $0) })
        }
        return (curves, refs)
    }

    // MARK: The frame

    /// Round two points or more, a margin away so that no grip lies on a point. In the band it takes the whole height.
    func frame(of taken: Set<MidiCurvePointRef>, bandHeight: Double?) -> (box: CGRect, span: AutomationTransform.TimeSpan)? {
        var centers: [CGPoint] = [], times: [Double] = []
        for r in taken {
            guard let tr = trace(r.noteID), tr.points.indices.contains(r.index), tr.shows(r.index) else { continue }
            centers.append(center(tr, r.index)); times.append(tr.start + tr.points[r.index].t)
        }
        guard centers.count >= 2 else { return nil }
        let x0 = centers.map(\.x).min()!, x1 = centers.map(\.x).max()!
        let y0 = bandHeight == nil ? centers.map(\.y).min()! - 10 : 3, y1 = bandHeight.map { $0 - 3 } ?? centers.map(\.y).max()! + 10
        return (CGRect(x: x0 - 10, y: y0, width: x1 - x0 + 20, height: max(1, y1 - y0)),
                .init(t0: times.min()!, t1: times.max()!))
    }
}
