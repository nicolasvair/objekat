import Foundation

// MARK: - The curves of ONE MIDI note (MPE, M-MID-31…)
//
// An MPE note has a pitch bend, a pressure and a timbre of its own. They are drawn like automation: the same points,
// the same curvature (@see AutomationPoint, AutomationCurveShape). Their TIME is in beats from the START OF THE NOTE, so
// they follow it when it moves or is copied; points may lie before it or past its end, masked like a clip's notes.
// They play only in a clip whose `mpe` is on. No channel is stored: the engine hands them out (midiNode, Player::seat).

enum MidiNoteCurveKind: String, CaseIterable {
    /// In semitones.
    case bend
    /// 0…1.
    case pressure, timbre

    /// ±48 semitones: the reach of a note's bend in the MPE standard.
    var range: ClosedRange<Float> { self == .bend ? -48...48 : 0...1 }
    /// What a note with no curve plays.
    var rest: Float { self == .timbre ? 0.5 : 0 }
}

struct MidiNoteCurves: Equatable {
    var bend: [AutomationPoint] = []
    var pressure: [AutomationPoint] = []
    var timbre: [AutomationPoint] = []
    /// What the reference adds to the bend (M-MID-43), in what is DRAWN alone (@see EditViewModel.heard). The document has none.
    var lift = 0.0

    init(bend: [AutomationPoint] = [], pressure: [AutomationPoint] = [], timbre: [AutomationPoint] = []) {
        (self.bend, self.pressure, self.timbre) = (bend, pressure, timbre)
    }

    subscript(kind: MidiNoteCurveKind) -> [AutomationPoint] {
        get {
            switch kind {
            case .bend: return bend
            case .pressure: return pressure
            case .timbre: return timbre
            }
        }
        set {
            switch kind {
            case .bend: bend = newValue
            case .pressure: pressure = newValue
            case .timbre: timbre = newValue
            }
        }
    }

    var isEmpty: Bool { bend.isEmpty && pressure.isEmpty && timbre.isEmpty }

    /// Points as the model keeps them: finite, in range, in order.
    static func clean(_ points: [AutomationPoint], _ kind: MidiNoteCurveKind) -> [AutomationPoint] {
        points.filter { $0.t.isFinite && $0.v.isFinite && $0.c.isFinite }.map {
            AutomationPoint(t: $0.t, v: min(max($0.v, kind.range.lowerBound), kind.range.upperBound), c: min(max($0.c, -1), 1))
        }.sorted { $0.t < $1.t }
    }

    private mutating func mapTimes(_ f: (Double) -> Double) {
        for kind in MidiNoteCurveKind.allCases {
            for i in self[kind].indices { self[kind][i].t = f(self[kind][i].t) }
        }
    }

    /// The same matter, seen from a note that starts `beats` later: an edge pulled masks, it does not move the curve.
    mutating func rebase(by beats: Double) {
        if beats != 0 { mapTimes { $0 - beats } }
    }

    /// Stretched with its note.
    mutating func scale(by k: Double) {
        if k.isFinite, k > 0, k != 1 { mapTimes { $0 * k } }
    }

    /// How far from its number the note starts to sound, in semitones.
    var startBend: Double { lift + (bend.isEmpty ? 0 : Double(AutomationCurveMath.value(at: 0, in: bend, default: 0))) }

    /// The whole bend higher, its shape kept.
    mutating func raise(by semitones: Double) {
        guard semitones != 0 else { return }
        if bend.isEmpty { bend = [AutomationPoint(t: 0, v: 0)] }
        for i in bend.indices { bend[i].v += Float(semitones) }
        bend = Self.clean(bend, .bend)
    }

    /// The number of an MPE note is the semitone nearest to where it starts (M-MID-38): the number moves, the curve is shifted by
    /// as much, the pitch heard is the same. Left alone when that would take the curve out of its range. True if it moved.
    @discardableResult
    mutating func settle(_ pitch: inout Int) -> Bool {
        let from = startBend
        guard abs(from) > 0.5 + 1e-4 else { return false }
        let n = Int(from.rounded()), range = MidiNoteCurveKind.bend.range
        guard (0...127).contains(pitch + n), bend.allSatisfy({ range.contains($0.v - Float(n)) }) else { return false }
        pitch += n
        for i in bend.indices { bend[i].v -= Float(n) }
        return true
    }

    /// Curves received (a file, a controller); `scale`: beats in their unit of time.
    init(_ c: Mpe.Curves, scale: Double) {
        func points(_ p: [Mpe.Point], _ kind: MidiNoteCurveKind) -> [AutomationPoint] {
            Self.clean(p.map { AutomationPoint(t: $0.t * scale, v: $0.v) }, kind)
        }
        self.init(bend: points(c.bend, .bend), pressure: points(c.pressure, .pressure), timbre: points(c.timbre, .timbre))
    }

    // In the file: flat, [beat, value, curvature, …], one key per curve on the note.
    static func flat(_ points: [AutomationPoint]) -> [Double] { points.flatMap { [$0.t, Double($0.v), Double($0.c)] } }
    static func points(flat a: [Double], _ kind: MidiNoteCurveKind) -> [AutomationPoint] {
        clean(stride(from: 0, to: a.count - a.count % 3, by: 3).map {
            AutomationPoint(t: a[$0], v: Float(a[$0 + 1]), c: Float(a[$0 + 2]))
        }, kind)
    }
}
