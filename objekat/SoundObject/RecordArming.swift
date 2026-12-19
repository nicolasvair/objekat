import Foundation

// MARK: - Arming and disarming a zone DURING a recording — the pure rules
//
// The engine captures an input from the press of "record" to its end, whatever the hand does with the [ o ] of the
// zones: disarming a zone only says that what is captured from now on is not FOR it. Each recording zone keeps the
// stretches of the recording clock it was armed over, and at the end the passes of the capture are cut by them
// (`cut`): one take per stretch, on the lane of its pass. Nothing is lost of what was played in between: it is in the
// file (or in the MIDI sequence) behind the takes' edges, like every handle.
//
//   - a zone armed at the press starts armed "from always" (the latency head of the file belongs to its first take) and
//     one still armed at the end goes to the end of the file;
//   - a disarm given back at once (`bounce`) never happened: a double click on the [ o ] opens the group, and its two
//     clicks must not cut the take;
//   - a stretch too short to be a gesture (`shortest`) leaves no take;
//   - a zone with nothing armed over a pass gets nothing from that pass, not even a lane.
//
// A plain Foundation unit with no model behind it, compiled and asserted alone (tools/test_record_arming.swift).

struct RecordArming: Equatable {

    /// A stretch of the recording clock, seconds; `end` nil = still armed.
    struct Stretch: Equatable {
        var start: Double
        var end: Double?
    }

    /// A re-arm this close to the disarm takes it back.
    static let bounce = 0.5
    /// A stretch cut by the hand and shorter than this gives no take.
    static let shortest = 0.05

    private(set) var stretches: [Stretch] = [Stretch(start: -.infinity, end: nil)]

    var isArmed: Bool { stretches.last.map { $0.end == nil } ?? false }
    /// True when the hand never touched it: the recording is the zone's from end to end.
    var isWhole: Bool { stretches == [Stretch(start: -.infinity, end: nil)] }

    mutating func set(_ on: Bool, at clock: Double) {
        guard on != isArmed else { return }
        if !on { stretches[stretches.count - 1].end = max(clock, stretches[stretches.count - 1].start); return }
        if let end = stretches.last?.end, clock - end < Self.bounce { stretches[stretches.count - 1].end = nil; return }
        stretches.append(Stretch(start: clock, end: nil))
    }

    /// The armed parts of the clock range `[from, to)`, in order.
    func parts(from: Double, to: Double) -> [(start: Double, end: Double)] {
        stretches.compactMap { s in
            let a = max(from, s.start), b = min(to, s.end ?? .infinity)
            guard b > a else { return nil }
            let byHand = a > from || b < to
            return byHand && b - a < Self.shortest ? nil : (a, b)
        }
    }

    /// The passes of a capture (`RecordLoopPlanner.segments`, the file's first sample at `origin` on the clock) cut by the
    /// armed stretches: each piece keeps the index of its pass.
    func cut(_ segments: [RecordLoopPlanner.Segment], origin: Double) -> [RecordLoopPlanner.Segment] {
        guard !isWhole else { return segments }
        return segments.enumerated().flatMap { i, s -> [RecordLoopPlanner.Segment] in
            let from = origin + s.fileStart
            return parts(from: from, to: from + s.length).map { p in
                RecordLoopPlanner.Segment(fileStart: p.start - origin, length: p.end - p.start,
                                          timelineStart: s.timelineStart + (p.start - from), pass: s.pass ?? i)
            }
        }
    }
}
