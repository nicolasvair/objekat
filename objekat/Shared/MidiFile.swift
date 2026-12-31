import Foundation

// MARK: - Reading a Standard MIDI File (spec M-MID-24 to 27)
//
// Types 0, 1 and 2, in musical time or in timecode, bare (`MThd`) or wrapped in a RIFF (`.rmi`). What comes out
// is one `Part` per future clip: the notes and the expressions, positioned from the start of the FILE, so that
// the parts stay in step with each other.
//
// A damaged file gives what could be read of it: a chunk cut short ends its track, an unknown chunk is skipped.
//
// An MPE track is one part, whatever its channels: each note carries its own curves (@see Mpe).
//
// Foundation only, compiled with `MpeDecoder.swift` and asserted alone (tools/test_midi_file.swift).

nonisolated struct MidiFile: Equatable, Sendable {

    static let extensions: Set<String> = ["mid", "midi", "smf", "kar", "rmi"]
    static func isMidi(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    enum Failure: Error, Equatable, Sendable { case unreadable, noNotes }

    /// What the positions count.
    enum Unit: Equatable, Sendable { case beats, seconds }

    struct Note: Equatable, Sendable {
        var pitch: Int
        var start: Double
        var length: Double
        var velocity: Int
        /// Its own (MPE), in the file's unit from its start.
        var curves = Mpe.Curves()
    }

    enum ControlKind: Hashable, Sendable {
        case controller(Int), pitchBend, channelPressure, polyPressure(Int)
    }

    struct Control: Equatable, Sendable {
        var kind: ControlKind
        var at: Double
        var value: Int
    }

    struct Part: Equatable, Sendable {
        /// The track's own name; nil when it has none.
        var name: String?
        var notes: [Note]
        var controls: [Control]
        /// The end of the track, never before the end of its last note.
        var length: Double
        var mpe = false
    }

    var unit: Unit
    /// The first tempo of the file, quarter notes a minute; nil when it carries none, or counts in timecode.
    var tempo: Double?
    /// The tracks that hold notes, in the file's order. Never empty.
    var parts: [Part]

    var length: Double { parts.map(\.length).max() ?? 0 }

    /// The factor from the file's unit to beats at `bpm`.
    func beatsPerUnit(bpm: Double) -> Double { unit == .beats ? 1 : bpm / 60 }

    /// Seconds the file lasts at `bpm`.
    func duration(bpm: Double) -> Double { unit == .beats ? length * 60 / bpm : length }

    // MARK: Reading

    static func read(_ url: URL) throws -> MidiFile {
        guard let data = try? Data(contentsOf: url) else { throw Failure.unreadable }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> MidiFile {
        let b = [UInt8](data)
        // The header is looked for: a `.rmi` puts a RIFF in front of it, some old files a preamble.
        let magic = Array("MThd".utf8)
        guard b.count >= 14,
              let head = (0...min(b.count - 14, 4096)).first(where: { Array(b[$0..<$0 + 4]) == magic })
        else { throw Failure.unreadable }

        func u16(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
        func u32(_ i: Int) -> Int { u16(i) << 16 | u16(i + 2) }

        let headerLength = u32(head + 4)
        guard headerLength >= 6 else { throw Failure.unreadable }
        let type = u16(head + 8), division = u16(head + 12)

        let unit: Unit
        let ticksPerUnit: Double
        if division & 0x8000 != 0 {
            // Timecode: minus the frame rate, then the ticks in a frame. 29 stands for 29.97.
            let rate = 256 - (division >> 8), perFrame = division & 0xFF
            guard rate > 0, perFrame > 0 else { throw Failure.unreadable }
            unit = .seconds
            ticksPerUnit = (rate == 29 ? 30 / 1.001 : Double(rate)) * Double(perFrame)
        } else {
            guard division > 0 else { throw Failure.unreadable }
            unit = .beats
            ticksPerUnit = Double(division)
        }

        var tracks: [Track] = []
        var i = head + 8 + headerLength
        while i + 8 <= b.count {
            let end = min(b.count, i + 8 + u32(i + 4))
            if Array(b[i..<i + 4]) == Array("MTrk".utf8) { tracks.append(Track(b[(i + 8)..<end])) }
            i = end
        }

        // The file's opening tempo is the EARLIEST one, whichever track holds it.
        let tempo = tracks.flatMap(\.tempos).min { $0.tick < $1.tick }?.bpm

        let sounding = tracks.filter { !$0.notes.isEmpty }
        guard !sounding.isEmpty else { throw Failure.noNotes }

        func part(_ t: Track, name: String?, channel: Int?) -> Part {
            let notes = t.notes.filter { channel == nil || $0.channel == channel }
            let controls = t.controls.filter { channel == nil || $0.channel == channel }
            return Part(
                name: name,
                notes: notes.map { .init(pitch: $0.pitch, start: Double($0.start) / ticksPerUnit,
                                         length: Double(max(1, $0.end - $0.start)) / ticksPerUnit,
                                         velocity: $0.velocity) },
                controls: controls.map { .init(kind: $0.kind, at: Double($0.tick) / ticksPerUnit, value: $0.value) },
                length: Double(max(t.end, notes.map { max($0.end, $0.start + 1) }.max() ?? 0)) / ticksPerUnit)
        }

        /// The track as MPE; nil when it is not.
        func mpePart(_ t: Track) -> Part? {
            let perSecond = unit == .beats ? (tempo ?? 120) / 60 : 1
            let messages = t.messages.map { m in Mpe.Message(at: m.at / ticksPerUnit, status: m.status, d1: m.d1, d2: m.d2) }
            guard let read = Mpe.decode(messages, end: Double(t.end) / ticksPerUnit, perSecond: perSecond) else { return nil }
            let notes = read.notes.map {
                Note(pitch: $0.pitch, start: $0.start, length: max(1 / ticksPerUnit, $0.end - $0.start), velocity: $0.velocity,
                     curves: $0.curves)
            }
            return Part(name: t.name, notes: notes,
                        controls: read.shared.compactMap { m in Track.control(m).map { .init(kind: $0.kind, at: m.at, value: $0.value) } },
                        length: max(Double(t.end) / ticksPerUnit, notes.map { $0.start + $0.length }.max() ?? 0), mpe: true)
        }

        let parts: [Part]
        let channels = Set(sounding[0].notes.map(\.channel)).sorted()
        if sounding.count == 1, let whole = mpePart(sounding[0]) {
            parts = [whole]
        } else if sounding.count == 1, channels.count > 1, type != 2 {
            parts = channels.map { part(sounding[0], name: nil, channel: $0) }
        } else {
            parts = sounding.map { mpePart($0) ?? part($0, name: $0.name, channel: nil) }
        }
        return MidiFile(unit: unit, tempo: unit == .beats ? tempo : nil, parts: parts)
    }

    // MARK: One track

    private struct Track {
        struct RawNote { var channel, pitch, start, end, velocity: Int }
        struct RawControl { var channel: Int; var kind: ControlKind; var tick, value: Int }

        var name: String?
        var notes: [RawNote] = []
        var controls: [RawControl] = []
        var tempos: [(tick: Int, bpm: Double)] = []
        /// Everything a channel said, at its tick, for `Mpe`.
        var messages: [Mpe.Message] = []
        var end = 0

        /// What a message sets, nil for a note, a program or a setting (@see Mpe.isSetting): a lane apiece cannot keep
        /// the order of the settings, which is all their meaning.
        static func control(_ m: Mpe.Message) -> (kind: ControlKind, value: Int)? {
            let d1 = Int(m.d1), d2 = Int(m.d2)
            switch m.kind {
            case 0xA0: return (.polyPressure(d1), d2)
            case 0xB0: return Mpe.isSetting(d1) ? nil : (.controller(d1), d2)
            case 0xD0: return (.channelPressure, d1)
            case 0xE0: return (.pitchBend, d2 << 7 | d1)
            default: return nil
            }
        }

        init(_ b: ArraySlice<UInt8>) {
            var i = b.startIndex, tick = 0, status = 0
            /// Notes held down, by channel and pitch: indices in `notes`, the oldest first.
            var held: [Int: [Int]] = [:]

            func varLen() -> Int? {
                var v = 0
                for _ in 0..<4 {
                    guard i < b.endIndex else { return nil }
                    let x = Int(b[i]); i += 1
                    v = v << 7 | x & 0x7F
                    if x < 0x80 { return v }
                }
                return nil
            }
            /// The payload of a meta event or of a system message; nil when the track is cut short.
            func payload() -> ArraySlice<UInt8>? {
                guard let n = varLen(), n <= b.endIndex - i else { return nil }
                defer { i += n }
                return b[i..<i + n]
            }

            reading: while i < b.endIndex {
                guard let delta = varLen(), i < b.endIndex else { break }
                tick += delta
                if b[i] >= 0x80 { status = Int(b[i]); i += 1 }

                switch status {
                case 0xFF:
                    status = 0
                    guard i < b.endIndex else { break reading }
                    let kind = b[i]; i += 1
                    guard let data = payload() else { break reading }
                    switch kind {
                    case 0x03 where name == nil: name = Self.text(data)
                    case 0x51 where data.count == 3:
                        let micros = data.reduce(0) { $0 << 8 | Int($1) }
                        if micros > 0 { tempos.append((tick, 60e6 / Double(micros))) }
                    case 0x2F: break reading
                    default: break
                    }
                case 0xF0, 0xF7:
                    status = 0
                    guard payload() != nil else { break reading }
                case 0x80..<0xF0:
                    let kind = status >> 4, channel = status & 0x0F
                    let count = kind == 0xC || kind == 0xD ? 1 : 2
                    guard b.endIndex - i >= count else { break reading }
                    let d1 = Int(b[i] & 0x7F), d2 = count == 2 ? Int(b[i + 1] & 0x7F) : 0
                    i += count
                    let m = Mpe.Message(at: Double(tick), status: UInt8(status), d1: UInt8(d1), d2: UInt8(d2))
                    messages.append(m)
                    let key = channel << 7 | d1
                    switch kind {
                    case 0x9 where d2 > 0:
                        held[key, default: []].append(notes.count)
                        notes.append(.init(channel: channel, pitch: d1, start: tick, end: -1, velocity: d2))
                    case 0x8, 0x9:
                        if var open = held[key], !open.isEmpty {
                            notes[open.removeFirst()].end = tick
                            held[key] = open
                        }
                    default:
                        if let c = Self.control(m) { controls.append(.init(channel: channel, kind: c.kind, tick: tick, value: c.value)) }
                    }
                default:
                    break reading      // data with no status: nothing after it can be trusted
                }
            }
            end = tick
            // A note never released lasts to the end of its track.
            for k in notes.indices where notes[k].end < 0 { notes[k].end = tick }
        }

        /// The format names no encoding: UTF-8 when it is valid, Latin-1 otherwise.
        private static func text(_ data: ArraySlice<UInt8>) -> String? {
            let s = String(bytes: data, encoding: .utf8) ?? String(bytes: data, encoding: .isoLatin1) ?? ""
            let clean = s.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            return clean.isEmpty ? nil : clean
        }
    }
}
