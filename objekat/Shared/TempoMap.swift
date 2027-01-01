import Foundation

// Where the beats fall (spec M-TMP-01 to 05): tempo points and time signature changes, both counted in CROTCHETS from
// the map's own zero. Pure: no model, no engine. Test: tools/test_tempo_map.swift.

/// The tempo at one place, in crotchets per minute.
nonisolated struct TempoPoint: Codable, Equatable {
    var at: Double
    var bpm: Double
}

/// The time signature that holds from one place on. It always opens a bar.
nonisolated struct TimeSignatureChange: Codable, Equatable {
    var at: Double
    var numerator: Int
    var denominator: Int

    /// The length of a full bar, and of one of its beats, in crotchets: 6/8 is three crotchets, its beats quavers.
    var barLength: Double { Double(numerator) * beatLength }
    var beatLength: Double { 4 / Double(denominator) }
}

nonisolated struct TempoMap: Codable, Equatable {
    static let bpmRange = 20.0...300.0

    /// Sorted, never empty. Two points at the same place make a jump: the first closes what comes before, the last
    /// opens what follows.
    private(set) var points: [TempoPoint]
    /// Sorted, never empty, the first one at 0, never two at the same place.
    private(set) var signatures: [TimeSignatureChange]
    /// The second each point falls on, from the map's zero. Derived.
    private var seconds: [Double]

    init(points: [TempoPoint], signatures: [TimeSignatureChange] = []) {
        let clean = points.filter { $0.at.isFinite && $0.bpm.isFinite }
            .map { TempoPoint(at: $0.at, bpm: min(max($0.bpm, Self.bpmRange.lowerBound), Self.bpmRange.upperBound)) }
        // A stable sort: the order of two points at the same place IS the jump.
        var sorted = clean.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
        if sorted.isEmpty { sorted = [TempoPoint(at: 0, bpm: 120)] }
        self.points = sorted

        var kept: [TimeSignatureChange] = []
        let valid = signatures.filter { $0.at.isFinite && $0.numerator > 0 && $0.denominator > 0 }
        for s in valid.enumerated().sorted(by: { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }).map(\.element) {
            var s = s
            s.at = max(0, s.at)
            if let last = kept.last, abs(last.at - s.at) < Self.epsilon { kept.removeLast(); s.at = last.at }
            kept.append(s)
        }
        if kept.first.map({ $0.at > 0 }) ?? true { kept.insert(.init(at: 0, numerator: 4, denominator: 4), at: 0) }
        self.signatures = kept

        // From the first point, then the whole laid so that crotchet 0 falls on second 0.
        var s = [0.0]
        for i in 1..<max(1, sorted.count) { s.append(s[i - 1] + Self.span(sorted[i - 1], sorted[i])) }
        self.seconds = s
        let zero = time(at: 0)
        self.seconds = s.map { $0 - zero }
    }

    /// One tempo, one time signature: what every project was before.
    init(bpm: Double, numerator: Int = 4, denominator: Int = 4) {
        self.init(points: [.init(at: 0, bpm: bpm)],
                  signatures: [.init(at: 0, numerator: numerator, denominator: denominator)])
    }

    static let epsilon = 1e-9

    static func == (a: TempoMap, b: TempoMap) -> Bool { a.points == b.points && a.signatures == b.signatures }

    enum CodingKeys: String, CodingKey { case points, signatures }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(points: try c.decodeIfPresent([TempoPoint].self, forKey: .points) ?? [],
                  signatures: try c.decodeIfPresent([TimeSignatureChange].self, forKey: .signatures) ?? [])
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(points, forKey: .points)
        try c.encode(signatures, forKey: .signatures)
    }

    // MARK: Crotchets ↔ seconds

    /// The tempo goes in a straight line in TIME, so a segment lasts its crotchets at the mean of its two tempi.
    private static func span(_ a: TempoPoint, _ b: TempoPoint) -> Double { 120 * (b.at - a.at) / (a.bpm + b.bpm) }

    /// The last point at or before `value` in `keys`, nil before the first.
    private func index(_ value: Double, in key: (Int) -> Double) -> Int? {
        var lo = 0, hi = points.count
        while lo < hi { let mid = (lo + hi) / 2; if key(mid) <= value { lo = mid + 1 } else { hi = mid } }
        return lo == 0 ? nil : lo - 1
    }

    /// The second crotchet `q` falls on.
    func time(at q: Double) -> Double {
        guard let i = index(q, in: { points[$0].at }) else { return seconds[0] + (q - points[0].at) * 60 / points[0].bpm }
        let a = points[i], d = q - a.at
        guard i + 1 < points.count else { return seconds[i] + d * 60 / a.bpm }
        return seconds[i] + 120 * d / (a.bpm + bpmInside(i, d))
    }

    /// The crotchet that falls on second `t`.
    func beat(at t: Double) -> Double {
        guard let i = index(t, in: { seconds[$0] }) else { return points[0].at + (t - seconds[0]) * points[0].bpm / 60 }
        let a = points[i], d = t - seconds[i]
        guard i + 1 < points.count, seconds[i + 1] > seconds[i] else { return a.at + d * a.bpm / 60 }
        let slope = (points[i + 1].bpm - a.bpm) / (seconds[i + 1] - seconds[i])
        return a.at + d * (a.bpm + slope * d / 2) / 60
    }

    /// The tempo `d` crotchets after point `i`: its SQUARE is what goes straight along the crotchets.
    private func bpmInside(_ i: Int, _ d: Double) -> Double {
        let a = points[i], b = points[i + 1]
        guard b.at > a.at else { return b.bpm }
        return (a.bpm * a.bpm + (b.bpm * b.bpm - a.bpm * a.bpm) * d / (b.at - a.at)).squareRoot()
    }

    /// The tempo at crotchet `q`; on a jump, the one that follows.
    func bpm(atBeat q: Double) -> Double {
        guard let i = index(q, in: { points[$0].at }) else { return points[0].bpm }
        return i + 1 < points.count ? bpmInside(i, q - points[i].at) : points[i].bpm
    }
    func bpm(atTime t: Double) -> Double { bpm(atBeat: beat(at: t)) }

    /// The tempo when it never varies.
    var constantBPM: Double? { points.allSatisfy { $0.bpm == points[0].bpm } ? points[0].bpm : nil }
    var isSimple: Bool { constantBPM != nil && signatures.count == 1 }
    var bpmExtent: ClosedRange<Double> { points.map(\.bpm).min()!...points.map(\.bpm).max()! }

    // MARK: Bars

    /// The signature that holds at crotchet `q`. Before 0, the first one.
    func signature(atBeat q: Double) -> TimeSignatureChange { signatures[signatureIndex(q)] }
    private func signatureIndex(_ q: Double) -> Int { signatures.lastIndex { $0.at <= q + Self.epsilon } ?? 0 }

    /// How many bars a signature opens before the next one, the last of them cut short if it must.
    private func barCount(_ i: Int) -> Int {
        guard i + 1 < signatures.count else { return .max }
        return max(1, Int(((signatures[i + 1].at - signatures[i].at) / signatures[i].barLength - 1e-6).rounded(.up)))
    }
    private func firstBar(_ i: Int) -> Int { (0..<i).reduce(0) { $0 + barCount($1) } }

    /// Where bar `n` starts and ends, in crotchets. Bar 0 opens at 0; the ones before it are negative.
    func bar(_ n: Int) -> (start: Double, end: Double) {
        var i = 0, first = 0
        while i + 1 < signatures.count, n >= first + barCount(i) { first += barCount(i); i += 1 }
        let s = signatures[i], start = s.at + Double(n - first) * s.barLength
        return (start, i + 1 < signatures.count ? min(start + s.barLength, signatures[i + 1].at) : start + s.barLength)
    }

    /// The bar crotchet `q` is in.
    func barIndex(atBeat q: Double) -> Int {
        let i = signatureIndex(q), s = signatures[i]
        let n = Int(((q - s.at) / s.barLength + 1e-9).rounded(.down))
        return firstBar(i) + (i + 1 < signatures.count ? min(n, barCount(i) - 1) : n)
    }

    /// The place on the grid nearest to `q`: `step` crotchets counted from the start of its bar, or the next bar.
    func snapped(_ q: Double, step: Double) -> Double {
        let b = bar(barIndex(atBeat: q))
        guard step > 0 else { return q }
        let on = b.start + ((q - b.start) / step).rounded() * step
        return on >= b.end || b.end - q < abs(q - on) ? b.end : on
    }

    // MARK: Changing it

    /// Without the points an operation laid to hold a stretch that was already level; `own`: where the user's stand.
    private func without(addedOver own: [Double]) -> TempoMap {
        guard points.count > 1 else { return self }
        let level = points.indices.filter { i in
            (i == 0 || points[i - 1].bpm == points[i].bpm) && (i == points.count - 1 || points[i + 1].bpm == points[i].bpm)
                && !own.contains { abs($0 - points[i].at) < Self.epsilon }
        }
        return level.count == points.count ? self : with(points: points.indices.filter { !level.contains($0) }.map { points[$0] })
    }

    func with(points: [TempoPoint]) -> TempoMap { TempoMap(points: points, signatures: signatures) }
    func with(signatures: [TimeSignatureChange]) -> TempoMap { TempoMap(points: points, signatures: signatures) }

    /// Matter inserted at `q`: it takes the tempo and the signature of the place, what follows keeps its own.
    func inserting(_ length: Double, at q: Double) -> TempoMap {
        guard length > 0 else { return self }
        var out = splitting(at: q)
        let hold = points.last { $0.at <= q }?.bpm ?? points[0].bpm
        if out.constantBPM == nil {
            let before = out.points.filter { $0.at < q }, on = out.points.filter { $0.at == q }, after = out.points.filter { $0.at > q }
            let value = points.contains { $0.at == q } ? hold : bpm(atBeat: q)
            let opened = [TempoPoint(at: q, bpm: on.first?.bpm ?? value), .init(at: q, bpm: value),
                          .init(at: q + length, bpm: value), .init(at: q + length, bpm: on.last?.bpm ?? value)]
            out = out.with(points: before + Self.withoutRepeats(opened) + after.map { .init(at: $0.at + length, bpm: $0.bpm) })
                .without(addedOver: points.flatMap { p in p.at < q ? [p.at] : p.at > q ? [p.at + length] : [q, q + length] })
        }
        return out.with(signatures: signatures.map { $0.at > max(0, q - Self.epsilon) && $0.at > 0
            ? .init(at: $0.at + length, numerator: $0.numerator, denominator: $0.denominator) : $0 })
    }

    /// Matter removed: what follows keeps the tempo and the signature it had.
    func removing(_ range: Range<Double>) -> TempoMap {
        let length = range.upperBound - range.lowerBound
        guard length > 0 else { return self }
        var out = self
        if constantBPM == nil {
            let cut = splitting(at: range.lowerBound).splitting(at: range.upperBound)
            // On the bounds, the first point belongs to what comes before and the last to what follows.
            var kept = cut.points.filter { $0.at < range.lowerBound }
            if let first = cut.points.first(where: { $0.at == range.lowerBound }) { kept.append(first) }
            var joined: [TempoPoint] = []
            if let last = cut.points.last(where: { $0.at == range.upperBound }) { joined.append(.init(at: range.lowerBound, bpm: last.bpm)) }
            joined += cut.points.filter { $0.at > range.upperBound }.map { .init(at: $0.at - length, bpm: $0.bpm) }
            out = out.with(points: Self.withoutRepeats(kept + joined)).without(addedOver: points.compactMap { p in
                p.at < range.lowerBound ? p.at : p.at > range.upperBound ? p.at - length
                    : p.at == range.lowerBound || p.at == range.upperBound ? range.lowerBound : nil })
        }
        var sigs = signatures.filter { $0.at < range.lowerBound - Self.epsilon }
        let after = signature(atBeat: range.upperBound)
        let opens = signatures.contains { $0.at > range.lowerBound - Self.epsilon && $0.at <= range.upperBound + Self.epsilon }
        if sigs.isEmpty || opens {
            sigs.append(.init(at: max(0, range.lowerBound), numerator: after.numerator, denominator: after.denominator))
        }
        sigs += signatures.filter { $0.at > range.upperBound + Self.epsilon }
            .map { .init(at: $0.at - length, numerator: $0.numerator, denominator: $0.denominator) }
        return out.with(signatures: sigs)
    }

    /// The zone copied, laid at its own end; what followed it goes later.
    func duplicating(_ range: Range<Double>) -> TempoMap {
        let length = range.upperBound - range.lowerBound
        guard length > 0 else { return self }
        let q = range.upperBound
        var out = self
        if constantBPM == nil {
            let cut = splitting(at: range.lowerBound).splitting(at: q)
            let head = cut.points.filter { $0.at < q } + [cut.points.first { $0.at == q }!]
            let zone = [cut.points.last { $0.at == range.lowerBound }!]
                + cut.points.filter { $0.at > range.lowerBound && $0.at < q } + [cut.points.first { $0.at == q }!]
            let tail = [cut.points.last { $0.at == q }!] + cut.points.filter { $0.at > q }
            func later(_ list: [TempoPoint]) -> [TempoPoint] { list.map { .init(at: $0.at + length, bpm: $0.bpm) } }
            out = out.with(points: Self.withoutRepeats(head + later(zone) + later(tail)))
                .without(addedOver: points.flatMap { p in p.at < range.lowerBound ? [p.at] : p.at <= q ? [p.at, p.at + length] : [p.at + length] })
        }
        func later(_ s: TimeSignatureChange) -> TimeSignatureChange {
            .init(at: s.at + length, numerator: s.numerator, denominator: s.denominator)
        }
        let inside = signatures.filter { $0.at >= range.lowerBound - Self.epsilon && $0.at < q - Self.epsilon }
        var sigs = signatures.filter { $0.at < q - Self.epsilon }
        if signatures.count > 1 {
            let first = signature(atBeat: range.lowerBound), last = signature(atBeat: q - 2 * Self.epsilon)
            // The copy opens as the zone did, and what follows it goes on as it did.
            if first.numerator != last.numerator || first.denominator != last.denominator {
                sigs.append(.init(at: q, numerator: first.numerator, denominator: first.denominator))
            }
        }
        sigs += inside.filter { $0.at > 0 || range.lowerBound > 0 }.map(later)
        sigs += signatures.filter { $0.at >= q - Self.epsilon && $0.at > 0 }.map(later)
        return out.with(signatures: sigs)
    }

    /// One tempo, and no point laid by a hand: the line is a setting (I-CRB-02).
    var isBare: Bool { points.count == 1 && points[0].at == 0 }

    /// A passage given a tempo, a signature, or both; what held after it holds again from its end (I-TMP-04).
    func passage(_ range: Range<Double>, bpm value: Double?, signature sig: (numerator: Int, denominator: Int)?) -> TempoMap {
        guard range.upperBound > range.lowerBound else { return self }
        var out = self
        let lo = range.lowerBound, hi = range.upperBound
        if let value, constantBPM != value {
            let before = points.filter { $0.at < lo }, after = points.filter { $0.at > hi }
            let opened = TempoPoint(at: lo, bpm: points.first { $0.at == lo }?.bpm ?? bpm(atBeat: lo))
            let back = TempoPoint(at: hi, bpm: points.last { $0.at == hi }?.bpm ?? bpm(atBeat: hi))
            // Nothing is before the start: no jump there.
            let head = before.isEmpty && lo <= 0 ? [] : before + [opened]
            out = out.with(points: Self.withoutRepeats(head + [.init(at: lo, bpm: value), .init(at: hi, bpm: value), back] + after))
        }
        if let sig {
            let after = signature(atBeat: hi)
            out = out.with(signatures: signatures.filter { $0.at < lo - Self.epsilon } + [.init(at: lo, numerator: sig.numerator, denominator: sig.denominator)]
                + [.init(at: hi, numerator: after.numerator, denominator: after.denominator)] + signatures.filter { $0.at > hi + Self.epsilon })
                .withoutIdleSignatures(near: [lo, hi])
        }
        return out
    }

    /// The same map at another tempo, if it has only one.
    func levelled(at bpm: Double) -> TempoMap? {
        guard constantBPM != nil else { return nil }
        let factor = 1e4, v = (min(max(bpm, Self.bpmRange.lowerBound), Self.bpmRange.upperBound) * factor).rounded() / factor
        return with(points: points.map { .init(at: $0.at, bpm: v) })
    }

    /// A marker laid at `q`, where a bar then opens: it says what already holds, until it is given another signature.
    func markingSignature(at q: Double) -> TempoMap {
        guard q > 0, !hasSignature(at: q) else { return self }
        let s = signature(atBeat: q)
        return with(signatures: signatures + [.init(at: q, numerator: s.numerator, denominator: s.denominator)])
    }
    func hasSignature(at q: Double) -> Bool { signatures.contains { abs($0.at - max(0, q)) < Self.epsilon } }

    /// Marker `i` given another signature, in force until the next one. It stays even where it changes nothing.
    func settingSignature(_ i: Int, _ numerator: Int, _ denominator: Int) -> TempoMap {
        guard signatures.indices.contains(i) else { return self }
        var list = signatures
        list[i].numerator = numerator; list[i].denominator = denominator
        return with(signatures: list)
    }

    /// Marker `i` carried to `q`; the first one stays, and none lands on another.
    func movingSignature(_ i: Int, to q: Double) -> TempoMap {
        guard i > 0, i < signatures.count, q > Self.epsilon else { return self }
        let s = signatures[i], rest = removingSignature(i)
        guard !rest.hasSignature(at: q) else { return self }
        return rest.with(signatures: rest.signatures + [.init(at: q, numerator: s.numerator, denominator: s.denominator)])
    }

    func removingSignature(_ i: Int) -> TempoMap {
        guard i > 0, i < signatures.count else { return self }
        var list = signatures; list.remove(at: i)
        return with(signatures: list)
    }

    /// Without the changes near `places` that say again what already holds.
    private func withoutIdleSignatures(near places: [Double]) -> TempoMap {
        var kept: [TimeSignatureChange] = []
        for s in signatures {
            if let last = kept.last, last.numerator == s.numerator, last.denominator == s.denominator,
               places.contains(where: { abs($0 - s.at) < Self.epsilon }) { continue }
            kept.append(s)
        }
        return with(signatures: kept)
    }

    /// Where point `i`, worth `bpm`, stands to fall on second `t`: the ramp that leads to it lasts by both its ends.
    func beat(ofPoint i: Int, laidAt t: Double, bpm: Double) -> Double {
        var rest = points; rest.remove(at: i)
        guard let first = rest.first else { return max(0, t * bpm / 60) }
        let q = t * bpm / 60
        if q <= first.at { return max(0, q) }
        // Before the first of the others the tempo is level, at its own value.
        let others = with(points: rest)
        for (k, p) in rest.enumerated() {
            let q = max(p.at, p.at + (t - others.time(at: p.at)) * (p.bpm + bpm) / 120)
            if k == rest.count - 1 || q <= rest[k + 1].at { return max(0, q) }
        }
        return max(0, q)
    }

    /// The same map with a point laid at `q`, on its own line: it sounds the same.
    private func splitting(at q: Double) -> TempoMap {
        guard constantBPM == nil, !points.contains(where: { $0.at == q }) else { return self }
        return with(points: points + [.init(at: q, bpm: bpm(atBeat: q))])
    }
    private static func withoutRepeats(_ list: [TempoPoint]) -> [TempoPoint] {
        list.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }
}

/// A map laid on the timeline: `origin` is the second its zero falls on. What an object reads its beats from.
nonisolated struct TempoFrame: Codable, Equatable {
    var map: TempoMap
    var origin: Double = 0

    func beat(at t: Double) -> Double { map.beat(at: t - origin) }
    func time(at q: Double) -> Double { map.time(at: q) + origin }
    /// The crotchets held between two instants.
    func beats(from a: Double, to b: Double) -> Double { beat(at: b) - beat(at: a) }
    /// The instant `beats` crotchets after `t`.
    func time(from t: Double, plus beats: Double) -> Double { time(at: beat(at: t) + beats) }
    func bpm(at t: Double) -> Double { map.bpm(atTime: t - origin) }
    func shifted(by dt: Double) -> TempoFrame { TempoFrame(map: map, origin: origin + dt) }

    /// This map told again with its bar 1 at `t`: every crotchet after it falls where it fell.
    func rooted(at t: Double) -> TempoFrame {
        let q = beat(at: t)
        return TempoFrame(map: q > 0 ? map.removing(0..<q) : q < 0 ? map.inserting(-q, at: 0) : map, origin: t)
    }

    /// Between `lo` and `hi`, both give the same crotchets for the same seconds.
    func counts(like other: TempoFrame, from lo: Double, to hi: Double) -> Bool {
        (1...64).allSatisfy { k in
            let t = lo + (hi - lo) * Double(k) / 64
            return abs(beats(from: lo, to: t) - other.beats(from: lo, to: t)) < 1e-6
        }
    }
}
