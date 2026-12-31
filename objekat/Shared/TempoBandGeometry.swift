import CoreGraphics
import Foundation

// The « Tempo » band (I-TMP-02, I-TMP-06): where a curve of tempo is drawn, what is under the hand, what the hand makes of the
// map. The project's band and a group's row are the same thing. Pure. Test: tools/test_tempo_band.swift.

struct TempoBandGeometry {
    let frame: TempoFrame
    /// Points per second; the band's x IS the timeline's.
    let pps: Double
    let top: Double, height: Double
    let scale: ClosedRange<Double>

    static let inset = 4.0, grabX = 8.0
    /// The scale never shows less than this: a slight change must not fill the band.
    static let leastSpan = 20.0

    var map: TempoMap { frame.map }
    var usable: Double { max(1, height - 2 * Self.inset) }
    var bpmPerPoint: Double { (scale.upperBound - scale.lowerBound) / usable }

    /// The scale fits the points, a little room around them.
    static func scale(of map: TempoMap) -> ClosedRange<Double> {
        let e = map.bpmExtent, mid = (e.lowerBound + e.upperBound) / 2
        let half = max(leastSpan, (e.upperBound - e.lowerBound) * 1.15) / 2
        return (mid - half)...(mid + half)
    }

    func x(_ q: Double) -> Double { frame.time(at: q) * pps }
    func beat(atX x: Double) -> Double { frame.beat(at: x / pps) }
    func y(_ bpm: Double) -> Double { top + Self.inset + usable * (1 - (bpm - scale.lowerBound) / (scale.upperBound - scale.lowerBound)) }
    func bpm(atY y: Double) -> Double { scale.lowerBound + (1 - (y - top - Self.inset) / usable) * (scale.upperBound - scale.lowerBound) }
    /// The value of the line at `x`.
    func lineBPM(atX x: Double) -> Double { map.bpm(atBeat: beat(atX: x)) }

    enum Hit: Equatable {
        case grip(AutomationTransform.Handle)
        case point(Int)
        /// The points that hold the line there: the two ends of a ramp, one at either end of the curve.
        case line([Int])
        case empty
    }

    /// `picked`: the points selected, whose frame is grabbed first.
    func hit(_ p: CGPoint, picked: Set<Int> = []) -> Hit {
        if let box = box(of: picked), let h = AutomationBoxGrips.hit(at: p, among: AutomationBoxGrips.centers(of: box)) { return .grip(h) }
        if !map.isBare {
            let near = map.points.indices.map { ($0, abs(x(map.points[$0].at) - p.x), abs(y(map.points[$0].bpm) - p.y)) }
                .filter { $0.1 <= Self.grabX && $0.2 <= max(6, min(12, height / 4)) }
            if let best = near.min(by: { hypot($0.1, $0.2) < hypot($1.1, $1.2) }) { return .point(best.0) }
        }
        let q = beat(atX: p.x)
        let after = map.points.firstIndex { $0.at > q } ?? map.points.count
        // A jump is a line too: upright, it belongs to no one.
        guard abs(y(map.bpm(atBeat: q)) - p.y) <= max(6, min(12, height / 5)) else { return .empty }
        return .line([after - 1, after].filter { map.points.indices.contains($0) })
    }

    /// The frame around the points selected, from two on (I-CRB-17).
    func box(of picked: Set<Int>) -> CGRect? {
        let at = picked.filter { map.points.indices.contains($0) }.map { x(map.points[$0].at) }
        guard at.count > 1, let lo = at.min(), let hi = at.max() else { return nil }
        let grow = max(0, 10 - (hi - lo)) / 2
        return CGRect(x: lo - grow, y: top, width: hi - lo + 2 * grow, height: height)
    }

    func points(in zone: ClosedRange<Double>) -> Set<Int> {
        map.isBare ? [] : Set(map.points.indices.filter { zone.lowerBound - 1e-9 <= map.points[$0].at && map.points[$0].at <= zone.upperBound + 1e-9 })
    }
}

/// What a gesture on the band makes of the map it was grabbed on. `snapped`: an instant brought on the grid of a map.
struct TempoBandGrab {
    enum Part: Equatable {
        /// One point: its value, and its place under the hand.
        case point(Int)
        /// Several, `lead` being the one in the hand.
        case points(Set<Int>, lead: Int)
        /// The line: values alone.
        case line([Int])
        case grip(AutomationTransform.Handle, Set<Int>)
    }

    let geo: TempoBandGeometry
    let part: Part
    let start: CGPoint
    private var fineX: FineAdjust, fineY: FineAdjust, fineGrip: AutomationTransform.FineTravel
    /// A hand that raises a point trembles sideways: its place waits for this much.
    private static let still = 4.0
    private var movedInTime = false
    /// Where the points in the hand are in the last map made: one carried past its neighbour changes rank.
    private(set) var held: Set<Int>

    init(geo: TempoBandGeometry, part: Part, start: CGPoint, fine: Bool) {
        self.geo = geo; self.part = part; self.start = start
        switch part {
        case .point(let i): held = [i]
        case .points(let s, _), .grip(_, let s): held = s
        case .line(let l): held = Set(l)
        }
        fineX = FineAdjust(fine: fine); fineY = FineAdjust(fine: fine); fineGrip = .init(fine: fine)
    }

    mutating func map(at p: CGPoint, fine: Bool, snapped: (Double, TempoFrame) -> Double) -> TempoMap {
        let out = laid(at: p, fine: fine, snapped: snapped)
        let was: Set<Int>
        switch part {
        case .point(let i): was = [i]
        case .points(let s, _), .grip(_, let s): was = s
        case .line(let l): was = Set(l)
        }
        let rank = out.indices.sorted { (out[$0].at, $0) < (out[$1].at, $1) }
        held = Set(rank.indices.filter { was.contains(rank[$0]) })
        return geo.map.with(points: out)
    }

    /// The points, in the order they had.
    private mutating func laid(at p: CGPoint, fine: Bool, snapped: (Double, TempoFrame) -> Double) -> [TempoPoint] {
        let map = geo.map
        let dy = fineY.effective(-(Double(p.y - start.y)) * geo.bpmPerPoint, fine: fine)
        let dx = fineX.effective(Double(p.x - start.x), fine: fine) / geo.pps
        if abs(p.x - start.x) > Self.still { movedInTime = true }
        // Whole numbers, tenths under ⇧; a hand that has not raised anything leaves the decimals alone.
        func raised(_ lead: Double) -> Double {
            let v = FineAdjust.snapped(lead + dy, to: 1, fine: fine)
            return abs(dy) < (fine ? 0.05 : 0.5) ? 0 : TempoText.rounded(min(max(v, 20), 300) - lead)
        }
        switch part {
        case .line(let held):
            guard let lead = held.first else { return map.points }
            return Self.raising(map, Set(held), by: raised(map.points[lead].bpm)).points
        case .point(let i):
            let was = map.points[i], bpm = TempoText.rounded(was.bpm + raised(was.bpm))
            var out = map.points
            out[i].bpm = bpm
            guard movedInTime else { return out }
            let t = max(0, map.time(at: was.at) + dx)
            func place(_ t: Double) -> Double { (map.beat(ofPoint: i, laidAt: t, bpm: bpm) * 1e9).rounded() / 1e9 }
            // The grid is that of the map being made: the lines move with the point.
            out[i].at = place(t)
            let free = map.with(points: out), f = TempoFrame(map: free, origin: geo.frame.origin)
            let on = snapped(t + geo.frame.origin, f)
            guard abs(on - geo.frame.origin - t) > 1e-9 else { out[i].at = place(t); return out }
            out[i].at = max(0, (free.beat(at: on - geo.frame.origin) * 1e6).rounded() / 1e6)
            return out
        case .points(let held, let lead):
            let was = map.points[lead]
            var out = Self.raising(map, held, by: raised(was.bpm)).points
            if movedInTime {
                let t = snapped(max(0, map.time(at: was.at) + dx) + geo.frame.origin, geo.frame)
                let least = held.map { map.points[$0].at }.min() ?? 0
                let by = max(-least, ((geo.frame.beat(at: t) - was.at) * 1e6).rounded() / 1e6)
                for i in held { out[i].at += by }
            }
            return out
        case .grip(let handle, let held):
            guard let box = geo.box(of: held) else { return map.points }
            let order = held.sorted()
            // From nothing to the greatest tempo: pulled by its top, a selection keeps its proportions.
            let samples = order.map { AutomationSample(t: map.points[$0].at, n: map.points[$0].bpm / 300) }
            guard let span = AutomationTransform.timeSpan(of: samples) else { return map.points }
            let grabX = Double(start.x) - Double(handle == .left ? box.minX : box.maxX)
            let target = snapped((Double(p.x) - grabX) / geo.pps, geo.frame)
            let k = AutomationTransform.boxFactor(pulled: handle.pullsTop ? box.minY : box.maxY, opposite: handle.pullsTop ? box.maxY : box.minY,
                                                  pointer: Double(p.y) - Double(start.y) + (handle.pullsTop ? box.minY : box.maxY))
            let r = AutomationTransform.request(handle, span: span, verticalK: k, targetT: geo.frame.beat(at: target), fine: fine, travel: &fineGrip)
            var out = map.points
            for (i, s) in zip(order, AutomationTransform.apply(r, to: samples)) {
                out[i].at = max(0, (s.t * 1e6).rounded() / 1e6)
                if r.valueK != 1 { out[i].bpm = FineAdjust.snapped(s.n * 300, to: 1, fine: fine) }
            }
            return out
        }
    }

    /// The points `held` raised by one and the same amount, none past the bounds.
    static func raising(_ map: TempoMap, _ held: Set<Int>, by d: Double) -> TempoMap {
        guard d != 0 else { return map }
        var out = map.points
        for i in held where out.indices.contains(i) { out[i].bpm = TempoText.rounded(min(max(out[i].bpm + d, 20), 300)) }
        return map.with(points: out)
    }
}

/// Points of tempo copied, from the start of what was taken.
struct TempoPassage: Equatable {
    var points: [TempoPoint]
    var length: Double

    init(_ map: TempoMap, picked: Set<Int>, zone: ClosedRange<Double>?) {
        let taken = picked.sorted().filter { map.points.indices.contains($0) }.map { map.points[$0] }
        let from = zone?.lowerBound ?? taken.first?.at ?? 0
        points = taken.map { .init(at: $0.at - from, bpm: $0.bpm) }
        length = zone.map { $0.upperBound - $0.lowerBound } ?? ((taken.last?.at ?? from) - from)
    }

    /// Laid at `q`: it replaces what was in its length.
    func laid(on map: TempoMap, at q: Double) -> TempoMap {
        guard !points.isEmpty else { return map }
        let kept = map.isBare ? [] : map.points.filter { $0.at < q - 1e-9 || $0.at > q + length + 1e-9 }
        return map.with(points: kept.filter { $0.at < q } + points.map { .init(at: q + $0.at, bpm: $0.bpm) } + kept.filter { $0.at > q })
    }
}
