import Foundation

// MARK: - An MPE stream becomes notes that carry their own curves (spec M-MID-35 to 37)
//
// A file and a recording hand over the same thing: channel messages in time. In MPE each note sounds on a channel of its
// own (the MEMBERS of a zone), and the bend, the pressure and the controller 74 of that channel are the note's. The
// other channel of the zone, its master (1, or 16 for an upper zone), speaks for every note.
//
// A stream is MPE when it says so (the MPE Configuration Message, RPN 6 on a master), when its input is already known to
// be, or when it can hardly be anything else (`looksLike`): few controllers and no usual export say it.
//
// A hand sends hundreds of values a second. The curve kept is the least number of points that says the same thing, so
// that it can be edited by hand afterwards.
//
// Foundation only, compiled and asserted alone (tools/test_mpe_decoder.swift).

nonisolated enum Mpe {

    struct Message: Equatable, Sendable {
        var at: Double
        var status, d1, d2: UInt8
        var kind: UInt8 { status & 0xF0 }
        var channel: Int { Int(status & 0x0F) }
    }

    /// `t` from the start of the note, in the unit of the stream.
    struct Point: Equatable, Sendable { var t: Double; var v: Float }

    /// The bend in semitones, the others 0…1; empty = at rest all along.
    struct Curves: Equatable, Sendable { var bend: [Point] = [], pressure: [Point] = [], timbre: [Point] = [] }

    struct Note: Equatable, Sendable {
        var pitch: Int
        var start, end: Double
        var velocity: Int
        var curves = Curves()
    }

    struct Decoded: Equatable, Sendable {
        /// By start.
        var notes: [Note]
        /// What speaks for the whole clip, settings left out.
        var shared: [Message]
    }

    /// Orders to the synthesiser and not a performance: bank select, RPN / NRPN and their data, the channel modes.
    static func isSetting(_ cc: Int) -> Bool { [0, 32, 6, 38].contains(cc) || (96...101).contains(cc) || cc >= 120 }

    /// How far a member bends when nothing was said, semitones: the standard's.
    static let defaultReach = 48.0
    /// What a simplified curve may stray from the values received.
    static let tolerance = (bend: 0.03, other: 0.012)
    /// A value that stood still longer than this HELD, and then stepped: no slope is drawn over it. Seconds.
    static let hold = 0.04, step = 0.005

    /// The stream as MPE; nil when it is not, or holds no note of its own channel.
    /// - Parameters:
    ///   - messages: in time order. - end: where a note never released stops. - perSecond: units of time in a second.
    ///   - known: the input was already recognised.
    static func decode(_ messages: [Message], end: Double, perSecond: Double, known: Bool = false) -> Decoded? {
        guard perSecond > 0, let members = members(messages, known: known) else { return nil }

        struct Voice { var note: Note; var bend, pressure, timbre: [Point] }
        var voices: [Voice] = [], open: [Int: [Int]] = [:], shared: [Message] = []
        var value = [(bend: Double, pressure: Double, timbre: Double)](repeating: (0, 0, 0.5), count: 16)   // the bend: -1…1
        var reach = [defaultReach, defaultReach]                                                            // lower zone, upper zone
        var rpn = RPN()
        func zone(_ c: Int) -> Int { members.upper.contains(c) ? 1 : 0 }

        for m in messages {
            let c = m.channel, own = members.contains(c)
            var moved: WritableKeyPath<Voice, [Point]>? = nil, now = 0.0
            switch m.kind {
            case 0x90 where m.d2 > 0:
                let v = value[c]
                open[c, default: []].append(voices.count)
                voices.append(Voice(note: Note(pitch: Int(m.d1), start: m.at, end: -.infinity, velocity: Int(m.d2)),
                                    bend: own ? [Point(t: 0, v: Float(v.bend * reach[zone(c)]))] : [],
                                    pressure: own ? [Point(t: 0, v: Float(v.pressure))] : [],
                                    timbre: own ? [Point(t: 0, v: Float(v.timbre))] : []))
            case 0x80, 0x90:
                if let k = open[c]?.firstIndex(where: { voices[$0].note.pitch == Int(m.d1) }) {
                    voices[open[c]!.remove(at: k)].note.end = m.at
                }
            case 0xE0 where own:
                let raw = Double(Int(m.d2) << 7 | Int(m.d1)) - 8192
                value[c].bend = raw / (raw > 0 ? 8191 : 8192)
                (moved, now) = (\.bend, value[c].bend * reach[zone(c)])
            case 0xD0 where own:
                value[c].pressure = Double(m.d1) / 127
                (moved, now) = (\.pressure, value[c].pressure)
            case 0xB0 where own && m.d1 == 74:
                value[c].timbre = m.d2 == 64 ? 0.5 : Double(m.d2) / 127
                (moved, now) = (\.timbre, value[c].timbre)
            case 0xB0:
                if let said = rpn.read(m), said.number == 0, own, said.value > 0 { reach[zone(c)] = Double(said.value) }
                if !isSetting(Int(m.d1)) { shared.append(m) }
            case 0xA0, 0xD0, 0xE0: shared.append(m)
            default: break
            }
            if let moved {
                for i in open[c] ?? [] {
                    let p = Point(t: m.at - voices[i].note.start, v: Float(now))
                    if voices[i][keyPath: moved].last?.t == p.t { voices[i][keyPath: moved].removeLast() }
                    voices[i][keyPath: moved].append(p)
                }
            }
        }
        guard voices.contains(where: { !$0.bend.isEmpty }) else { return nil }

        let notes = voices.map { v -> Note in
            var n = v.note
            if n.end < n.start { n.end = max(end, n.start) }
            n.curves = Curves(bend: curve(v.bend, rest: 0, tolerance: tolerance.bend, perSecond: perSecond),
                              pressure: curve(v.pressure, rest: 0, tolerance: tolerance.other, perSecond: perSecond),
                              timbre: curve(v.timbre, rest: 0.5, tolerance: tolerance.other, perSecond: perSecond))
            return n
        }
        return Decoded(notes: notes.sorted { ($0.start, $0.pitch) < ($1.start, $1.pitch) }, shared: shared)
    }

    // MARK: Is it MPE?

    /// The channels, from 0, whose notes have their own expression.
    struct Members: Equatable {
        var lower: Range<Int> = 0..<0, upper: Range<Int> = 0..<0
        func contains(_ c: Int) -> Bool { lower.contains(c) || upper.contains(c) }
    }

    static func members(_ messages: [Message], known: Bool) -> Members? {
        var out = Members(), rpn = RPN()
        for m in messages where m.kind == 0xB0 {
            guard let said = rpn.read(m), said.number == 6, said.value <= 15 else { continue }
            // A zone laid down takes its channels from the other.
            if m.channel == 0 {
                out.lower = 1..<1 + said.value
                if said.value > 0 { out.upper = max(out.upper.lowerBound, said.value + 1)..<max(out.upper.upperBound, said.value + 1) }
            } else if m.channel == 15 {
                out.upper = 15 - said.value..<15
                if said.value > 0 { out.lower = min(1, 15 - said.value)..<max(min(1, 15 - said.value), min(out.lower.upperBound, 15 - said.value)) }
            }
        }
        if !out.lower.isEmpty || !out.upper.isEmpty { return out }
        return known || looksLike(messages) ? Members(lower: 1..<16) : nil
    }

    /// Nothing said it. Notes on several channels but never on the master, one at a time on each, at least two of them
    /// moved on their own, and none set up as an instrument apart (a program, a volume, a pan).
    static func looksLike(_ messages: [Message]) -> Bool {
        var used: Set<Int> = [], moved: Set<Int> = [], mixed: Set<Int> = []
        var held = [Int?](repeating: nil, count: 16)
        for m in messages {
            let c = m.channel
            switch m.kind {
            case 0x90 where m.d2 > 0:
                if c == 0 || held[c] != nil { return false }
                held[c] = Int(m.d1)
                used.insert(c)
            case 0x80, 0x90: if held[c] == Int(m.d1) { held[c] = nil }
            case 0xE0: if m.d1 != 0 || m.d2 != 64 { moved.insert(c) }
            case 0xD0: if m.d1 > 0 { moved.insert(c) }
            case 0xB0:
                if m.d1 == 74 { moved.insert(c) }
                if m.d1 == 7 || m.d1 == 10 { mixed.insert(c) }
            case 0xC0: mixed.insert(c)
            default: break
            }
        }
        return used.count > 1 && moved.intersection(used).count > 1 && mixed.intersection(used).count < 2
    }

    /// The registered parameters a stream sets, channel by channel.
    private struct RPN {
        private var number = [(Int, Int)](repeating: (127, 127), count: 16)
        mutating func read(_ m: Message) -> (number: Int, value: Int)? {
            switch m.d1 {
            case 101: number[m.channel].0 = Int(m.d2)
            case 100: number[m.channel].1 = Int(m.d2)
            case 98, 99: number[m.channel] = (127, 127)
            case 6 where number[m.channel].0 == 0: return (number[m.channel].1, Int(m.d2))
            default: break
            }
            return nil
        }
    }

    // MARK: The curve

    /// The values received, as few points as say them.
    static func curve(_ raw: [Point], rest: Float, tolerance: Double, perSecond: Double) -> [Point] {
        guard let first = raw.first else { return [] }
        if raw.allSatisfy({ $0.v == first.v }) { return first.v == rest ? [] : [Point(t: 0, v: first.v)] }
        var line: [Point] = [first]
        for p in raw.dropFirst() {
            let last = line[line.count - 1]
            if p.t - last.t > hold * perSecond, p.v != last.v { line.append(Point(t: p.t - step * perSecond, v: last.v)) }
            line.append(p)
        }
        // Ramer, Douglas and Peucker, the distance taken along the value.
        var keep = [Bool](repeating: false, count: line.count)
        keep[0] = true
        keep[line.count - 1] = true
        var spans = [(0, line.count - 1)]
        while let (a, b) = spans.popLast() {
            guard b > a + 1 else { continue }
            var worst = (distance: tolerance, at: -1)
            let (p, q) = (line[a], line[b]), length = max(q.t - p.t, 1e-12)
            for i in a + 1..<b {
                let on = Double(p.v) + Double(q.v - p.v) * (line[i].t - p.t) / length
                let d = abs(Double(line[i].v) - on)
                if d > worst.distance { worst = (d, i) }
            }
            guard worst.at >= 0 else { continue }
            keep[worst.at] = true
            spans += [(a, worst.at), (worst.at, b)]
        }
        return line.indices.filter { keep[$0] }.map { line[$0] }
    }
}
