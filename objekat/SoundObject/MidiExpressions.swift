import Foundation

// MARK: - The expressions of a MIDI clip — controllers, pitch bend, pressures: the pure rules
//
// (docs/plan_enregistrement_audio.md, "Expressions MIDI"; session format 54.)
//
// What a keyboard sends besides notes belongs to the PERFORMANCE, like the velocity: it is stored in the clip, beside
// its notes (`SoundObject.midiExpressions`), not in the object's automation (which drives the DAW's own parameters). One
// lane per kind of message, each a list of points in beats from the clip's start, at the value the message carries:
//
//   - a lane HOLDS: the value of a point lasts until the next one (what a MIDI stream means), nothing is interpolated;
//   - the same edges as the notes (@see MidiContentWindow): a trim, a cut, a fragment keep EVERY point, those outside the
//     window masked; the engine hears the value in force at the edge. Only a loop take's lanes are cut to its window;
//   - a clip gives the instrument back NEUTRAL: at its end every lane that is not at its rest value returns to it, so
//     that a bend left up does not detune the next clip of the same instrument;
//   - the bend is 14 bits (0…16383, 8192 = centre), everything else 0…127.
//
// A plain Foundation unit with no model behind it (tools/test_midi_expressions.swift).

/// What a lane carries.
enum MidiExpressionKind: Hashable, Comparable {
    case controller(Int)        // CC 0…127
    case pitchBend
    case channelPressure
    case polyPressure(Int)      // aftertouch of one pitch

    static let sustain = MidiExpressionKind.controller(64)

    /// The name in the session file and in the command API: "bend", "pressure", "cc1", "poly60".
    var code: String {
        switch self {
        case .controller(let n): return "cc\(n)"
        case .pitchBend: return "bend"
        case .channelPressure: return "pressure"
        case .polyPressure(let p): return "poly\(p)"
        }
    }

    init?(code: String) {
        func number(_ prefix: String) -> Int? {
            guard code.hasPrefix(prefix), let n = Int(code.dropFirst(prefix.count)), (0...127).contains(n) else { return nil }
            return n
        }
        if code == "bend" { self = .pitchBend }
        else if code == "pressure" { self = .channelPressure }
        else if let n = number("cc") { self = .controller(n) }
        else if let n = number("poly") { self = .polyPressure(n) }
        else { return nil }
    }

    var range: ClosedRange<Int> { self == .pitchBend ? 0...16383 : 0...127 }

    /// What the instrument is at when nothing was sent, and what a clip gives back at its end. nil for a controller whose
    /// rest is the instrument's own business (volume, pan, a filter…): those are left where they are.
    var rest: Int? {
        switch self {
        case .pitchBend: return 8192
        case .channelPressure, .polyPressure: return 0
        case .controller(let n): return n == 1 || (64...69).contains(n) ? 0 : nil
        }
    }

    /// A pedal: down or up, no in-between to thin.
    var isSwitch: Bool { if case .controller(let n) = self { return (64...69).contains(n) } else { return false } }

    private var order: (Int, Int) {
        switch self {
        case .pitchBend: return (0, 0)
        case .channelPressure: return (1, 0)
        case .controller(let n): return (2, n)
        case .polyPressure(let p): return (3, p)
        }
    }
    static func < (a: Self, b: Self) -> Bool { a.order < b.order }
}

struct MidiExpressionPoint: Equatable {
    var beat: Double
    var value: Int
}

/// One kind of message and its points, ascending in time. Written flat: { kind, points: [beat, value, beat, value…] }.
struct MidiExpressionLane: Codable, Equatable {
    var kind: MidiExpressionKind
    var points: [MidiExpressionPoint]

    init(kind: MidiExpressionKind, points: [MidiExpressionPoint]) {
        self.kind = kind
        self.points = points
    }

    enum CodingKeys: String, CodingKey { case kind, points }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let code = try c.decode(String.self, forKey: .kind)
        guard let k = MidiExpressionKind(code: code) else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown kind \(code)")
        }
        kind = k
        let flat = try c.decode([Double].self, forKey: .points)
        points = stride(from: 0, to: flat.count - flat.count % 2, by: 2).map {
            MidiExpressionPoint(beat: flat[$0], value: min(k.range.upperBound, max(0, Int(flat[$0 + 1]))))
        }.sorted { $0.beat < $1.beat }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind.code, forKey: .kind)
        try c.encode(points.flatMap { [($0.beat * 1e5).rounded() / 1e5, Double($0.value)] }, forKey: .points)
    }

    /// The value in force at `beat`; nil before the first point.
    func value(at beat: Double) -> Int? { points.last { $0.beat <= beat + MidiExpressions.epsilon }?.value }
}

enum MidiExpressions {

    static let epsilon = 1e-9

    /// A message as the engine reports it: seconds on the timeline.
    struct Raw: Equatable {
        var kind: MidiExpressionKind
        var time: Double
        var value: Int
    }

    /// The finest step a recording keeps between two points of a lane, seconds: a wheel sends hundreds of messages a second
    /// and nobody hears the difference. The LAST value of the step is the one kept. A pedal is never thinned.
    static let recordStep = 0.010

    /// The lanes of a recording, in beats from `start`: repeated values dropped, the rest thinned.
    static func lanes(_ raw: [Raw], start: Double, bpm: Double) -> [MidiExpressionLane] {
        guard bpm > 0 else { return [] }
        let perSecond = bpm / 60
        return Dictionary(grouping: raw, by: \.kind).map { kind, list in
            var kept: [(time: Double, value: Int)] = []
            for m in list.sorted(by: { $0.time < $1.time }) {
                let v = min(kind.range.upperBound, max(0, m.value))
                if let last = kept.last {
                    if last.value == v { continue }
                    if !kind.isSwitch, m.time - last.time < recordStep {
                        kept[kept.count - 1].value = v
                        if kept.count > 1, kept[kept.count - 2].value == v { kept.removeLast() }
                        continue
                    }
                }
                kept.append((m.time, v))
            }
            return MidiExpressionLane(kind: kind, points: kept.map { .init(beat: ($0.time - start) * perSecond, value: $0.value) })
        }.filter { !$0.points.isEmpty }.sorted { $0.kind < $1.kind }
    }

    /// The same lanes seen from a start moved by `beats` (positive = later).
    static func shifted(_ lanes: [MidiExpressionLane], by beats: Double) -> [MidiExpressionLane] {
        lanes.map { l in
            var m = l
            for i in m.points.indices { m.points[i].beat -= beats }
            return m
        }
    }

    /// The two halves of a cut: the right one is rebased and starts with the value in force at the cut.
    static func split(_ lanes: [MidiExpressionLane], atBeat beat: Double)
        -> (left: [MidiExpressionLane], right: [MidiExpressionLane]) {
        let left = lanes.compactMap { l -> MidiExpressionLane? in
            let pts = l.points.filter { $0.beat < beat }
            return pts.isEmpty ? nil : MidiExpressionLane(kind: l.kind, points: pts)
        }
        let right = lanes.compactMap { l -> MidiExpressionLane? in
            var pts = l.points.filter { $0.beat > beat + epsilon }.map { MidiExpressionPoint(beat: $0.beat - beat, value: $0.value) }
            if let v = l.value(at: beat) { pts.insert(.init(beat: 0, value: v), at: 0) }
            return pts.isEmpty ? nil : MidiExpressionLane(kind: l.kind, points: pts)
        }
        return (left, right)
    }

    /// What a window `[offset, offset + length)` of a longer performance holds, rebased on it.
    static func window(_ lanes: [MidiExpressionLane], offsetBeats: Double, lengthBeats: Double) -> [MidiExpressionLane] {
        split(split(lanes, atBeat: offsetBeats).right, atBeat: lengthBeats).left
    }

    /// `b` laid after `a` (which ends at `lengthA`, by default where `b` begins), `b`'s start at `beat` of `a`. What was
    /// heard stays: `a` stops where its clip did, `b` starts with the value in force at its edge, and a lane that `b` does
    /// not take over there (a silence between the two, a lane `b` lacks or begins later) comes to rest.
    static func joined(_ a: [MidiExpressionLane], lengthA: Double? = nil, _ b: [MidiExpressionLane],
                       atBeat beat: Double) -> [MidiExpressionLane] {
        let endA = lengthA ?? beat
        let right = shifted(split(b, atBeat: 0).right, by: -beat)
        var out: [MidiExpressionLane] = []
        for kind in Set(a.map(\.kind)).union(right.map(\.kind)) {
            let next = right.first { $0.kind == kind }?.points ?? []
            let end = min(endA, next.first?.beat ?? .infinity)
            var pts = a.first { $0.kind == kind }?.points.filter { $0.beat < end - epsilon } ?? []
            if let rest = kind.rest, let last = pts.last, last.value != rest, (next.first?.beat ?? .infinity) > end + 1e-4 {
                pts.append(.init(beat: end, value: rest))
            }
            pts += pts.last.map { $0.value == next.first?.value } == true ? Array(next.dropFirst()) : next
            if !pts.isEmpty { out.append(.init(kind: kind, points: pts)) }
        }
        return out.sorted { $0.kind < $1.kind }
    }

    /// What the engine is given for a stretch `[from, to)` of the clip (its whole length, or the pattern of a loop): the
    /// value in force at the start, the points inside, and the rest value just before the end.
    static func played(_ lanes: [MidiExpressionLane], from: Double, to: Double) -> [MidiExpressionLane] {
        guard to > from else { return [] }
        return lanes.compactMap { l in
            var pts = l.points.filter { $0.beat > from + epsilon && $0.beat < to }
            if let v = l.value(at: from) { pts.insert(.init(beat: from, value: v), at: 0) }
            guard let last = pts.last else { return nil }
            let end = max(from, to - endGap)
            if let rest = l.kind.rest, last.value != rest {
                pts.removeAll { $0.beat >= end }
                pts.append(.init(beat: end, value: rest))
            }
            return .init(kind: l.kind, points: pts)
        }
    }
    /// How long before the clip's end the rest values are sent, beats: inside the clip, or they would never play.
    static let endGap = 0.002
}
