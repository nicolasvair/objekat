// Reading a Standard MIDI File — the pure unit `MidiFile`.
//
//     swiftc -parse-as-library ../objekat/Shared/MidiFile.swift ../objekat/Shared/MpeDecoder.swift test_midi_file.swift -o /tmp/tmf && /tmp/tmf [file.mid…]
//
// With files given, also prints what each one holds. Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails = 0, total = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> Any = "") {
    total += 1
    if !ok { fails += 1; print("FAIL  \(name)   \(detail())") }
}

func be(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).reversed().map { UInt8(v >> (8 * $0) & 0xFF) } }
func chunk(_ id: String, _ body: [UInt8]) -> [UInt8] { Array(id.utf8) + be(body.count, 4) + body }
func smf(_ type: Int, _ division: Int = 96, _ tracks: [[UInt8]]) -> [UInt8] {
    chunk("MThd", be(type, 2) + be(tracks.count, 2) + be(division, 2)) + tracks.flatMap { chunk("MTrk", $0) }
}
let eot: [UInt8] = [0, 0xFF, 0x2F, 0]
func name(_ s: [UInt8]) -> [UInt8] { [0, 0xFF, 3, UInt8(s.count)] + s }
func parse(_ b: [UInt8]) -> MidiFile? { try? MidiFile.parse(Data(b)) }
func failure(_ b: [UInt8]) -> MidiFile.Failure? {
    do { _ = try MidiFile.parse(Data(b)); return nil } catch { return error as? MidiFile.Failure }
}

@main
enum Run {
    static func main() {
        let tempo90: [UInt8] = [0, 0xFF, 0x51, 3] + be(666_667, 3)
        let a: [UInt8] = [0, 0x90, 60, 100, 96, 60, 0]           // running status, velocity 0 = release
        let c: [UInt8] = [96, 0x91, 64, 80, 48, 0x81, 64, 0]

        // Type 1: one part per track with notes, the conductor track gone, in step.
        var f = parse(smf(1, 96, [tempo90 + eot, name(Array("Piano".utf8)) + a + eot, c + eot]))
        check("type 1: two parts", f?.parts.count == 2 && f?.parts.map(\.name) == ["Piano", nil], f as Any)
        check("type 1: tempo", abs((f?.tempo ?? 0) - 90) < 0.001)
        check("type 1: notes", f?.parts[0].notes == [.init(pitch: 60, start: 0, length: 1, velocity: 100)])
        check("type 1: silence kept", f?.parts[1].notes.first?.start == 1 && f?.parts[1].length == 1.5)
        check("seconds at 120", f?.duration(bpm: 120) == 0.75)

        // Type 0: one part per channel; a single channel stays whole and named.
        f = parse(smf(0, 96, [a + c + eot]))
        check("type 0: per channel", f?.parts.count == 2 && f?.parts.map { $0.notes[0].pitch } == [60, 64])
        check("no tempo said", f != nil && f?.tempo == nil)
        f = parse(smf(0, 96, [name([0x50, 0xE9]) + a + eot]))
        check("one channel, Latin-1 name", f?.parts.map(\.name) == ["P\u{E9}"], f as Any)
        check("type 2: a part per track", parse(smf(2, 96, [a + eot, a + c + eot]))?.parts.count == 2)

        // Timecode: 25 frames x 40 ticks = milliseconds.
        f = parse(smf(1, (256 - 25) << 8 | 40, [tempo90 + a + eot]))
        check("timecode in seconds", f?.unit == .seconds && abs((f?.length ?? 0) - 0.096) < 1e-9, f as Any)
        check("timecode ignores the tempo", f?.tempo == nil && f?.duration(bpm: 30) == f?.duration(bpm: 200))
        check("timecode to beats", f?.beatsPerUnit(bpm: 120) == 2)

        // Expressions kept, settings dropped, system messages stepped over.
        let expr: [UInt8] = [0, 0xB0, 1, 64, 0, 0, 5, 0, 101, 0, 0, 0xC0, 9, 0, 0xE0, 0, 64, 0, 0xD0, 33,
                             0, 0xA0, 60, 12, 0, 0xF0, 3, 1, 2, 0xF7]
        f = parse(smf(1, 96, [expr + a + eot]))
        check("expressions", f?.parts[0].controls.map(\.value) == [64, 8192, 33, 12]
              && f?.parts[0].controls.map(\.kind) == [.controller(1), .pitchBend, .channelPressure, .polyPressure(60)], f as Any)
        check("the note after them is read", f?.parts[0].notes.count == 1)

        // MPE: one part whatever the channels, positions in beats, the master's own left to the clip.
        let zone: [UInt8] = [0, 0xB0, 101, 0, 0, 100, 6, 0, 6, 15]
        let mpe: [UInt8] = [0, 0xE1, 0, 96, 0, 0x91, 60, 100, 48, 0x92, 64, 90, 0, 0xD2, 127, 0, 0xB0, 64, 127, 48, 0x81, 60, 0, 48, 0x82, 64, 0]
        f = parse(smf(0, 96, [tempo90 + name(Array("Seaboard".utf8)) + zone + mpe + eot]))
        check("MPE in a type 0: one part, named", f?.parts.count == 1 && f?.parts[0].mpe == true && f?.parts[0].name == "Seaboard", f as Any)
        check("MPE: the notes, in beats", f?.parts[0].notes.map(\.start) == [0, 0.5] && f?.parts[0].notes.map(\.length) == [1, 1], f as Any)
        check("MPE: their curves", f?.parts[0].notes[0].curves.bend.map { ($0.v * 10).rounded() } == [240]
              && f?.parts[0].notes[1].curves.pressure == [.init(t: 0, v: 1)] && f?.parts[0].notes[1].curves.bend.isEmpty == true, f as Any)
        check("MPE: the master's pedal, no setting", f?.parts[0].controls == [.init(kind: .controller(64), at: 0.5, value: 127)], f as Any)
        f = parse(smf(1, 96, [zone + mpe + eot, a + eot]))
        check("MPE: one track of two", f?.parts.map(\.mpe) == [true, false])

        // Awkward notes.
        f = parse(smf(1, 96, [[0, 0x90, 60, 1, 48, 60, 2, 48, 60, 0, 48, 60, 0] + eot]))
        check("same pitch twice: first in, first out", f?.parts[0].notes.map(\.length) == [1, 1], f as Any)
        f = parse(smf(1, 96, [[0, 0x90, 60, 1, 96, 62, 1, 0, 62, 0] + eot]))
        check("never released, and zero length", f?.parts[0].notes.map(\.length) == [1, 1 / 96.0], f as Any)
        check("the length covers it", (f?.parts[0].length ?? 0) > 1)

        // Containers, damage, refusals.
        let whole = smf(1, 96, [a + eot, c + eot])
        check("RIFF", parse(Array("RIFF".utf8) + be(0, 4) + Array("RMIDdata".utf8) + be(0, 4) + whole) == parse(whole))
        check("an unknown chunk is skipped",
              parse(smf(1, 96, [a + eot]) + chunk("XFIH", [1, 2, 3]) + chunk("MTrk", c + eot))?.parts.count == 2)
        check("cut short: what was read stays", parse(Array(whole.dropLast(7)))?.parts.first?.notes.count == 1)
        check("no notes", failure(smf(1, 96, [tempo90 + eot])) == .noNotes)
        check("not a MIDI file", failure(Array(repeating: 7, count: 400)) == .unreadable && failure([]) == .unreadable)
        for n in 0..<whole.count { _ = parse(Array(whole.prefix(n))) }     // never crashes
        var seed: UInt64 = 1
        for _ in 0..<20_000 {
            var b = whole
            for _ in 0..<3 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                b[Int(seed >> 33) % b.count] = UInt8(truncatingIfNeeded: seed >> 50)
            }
            _ = parse(b)
        }

        for path in CommandLine.arguments.dropFirst() {
            do {
                let f = try MidiFile.read(URL(fileURLWithPath: path))
                print(path, f.unit, "tempo", f.tempo as Any, "length", f.length)
                for p in f.parts { print("  ", p.name ?? "-", "notes", p.notes.count, "controls", p.controls.count, "length", p.length) }
            } catch { print(path, error); fails += 1 }
        }
        print("\(total - fails)/\(total)")
        exit(fails == 0 ? 0 : 1)
    }
}
