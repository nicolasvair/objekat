import Foundation

// The end of a "whole project" export (M-EXP-14): the render goes `longest` seconds past the last object, and the file
// then stops where the tails have died out. This unit finds that instant in the rendered WAV and shortens the file in
// place: only its last seconds are read, whatever its length. Compiles alone: `tools/test_export_tail.swift`.

enum ExportTail {

    /// The most a tail is given, in seconds.
    static let longest = 10.0
    /// Silence: every channel under -90 dBFS…
    static let threshold: Float = 3.1622776e-5
    /// …for this long, in seconds.
    static let silence = 0.5

    enum Failure: Error { case notAWave, unreadable }

    /// The frame where the first silence that follows `from` begins, or nil if there is none. `level(i)` = the loudest
    /// channel of frame `i`. A silence that began before `from` is one that begins there.
    static func end(from: Int, frames: Int, rate: Double, level: (Int) -> Float) -> Int? {
        let needed = max(1, Int((silence * rate).rounded(.up)))
        var quietSince = from
        for i in max(0, from)..<max(from, frames) {
            if level(i) >= threshold { quietSince = i + 1 }
            else if i + 1 - quietSince >= needed { return quietSince }
        }
        return nil
    }

    /// Shortens the WAV at `url` to the end of its tail, looked for from `contentEnd` seconds on. Answers the file's
    /// length in seconds.
    @discardableResult
    static func cut(_ url: URL, contentEnd: Double) throws -> Double {
        let h = try FileHandle(forUpdating: url)
        defer { try? h.close() }
        let wave = try Wave(h)
        let from = min(wave.frames, max(0, Int((contentEnd * wave.rate).rounded())))
        try h.seek(toOffset: wave.dataStart + UInt64(from * wave.frameBytes))
        let tail = try h.read(upToCount: (wave.frames - from) * wave.frameBytes) ?? Data()
        let count = tail.count / wave.frameBytes
        let found = tail.withUnsafeBytes { raw in
            end(from: 0, frames: count, rate: wave.rate) { wave.level(raw, $0) }
        }
        guard let found else { return Double(wave.frames) / wave.rate }
        try wave.shorten(h, to: from + found)
        return Double(from + found) / wave.rate
    }

    /// What a WAV's header says, RF64 (over 4 GB) included.
    private struct Wave {
        var rate = 0.0, channels = 0, bits = 0, isFloat = false
        var dataStart: UInt64 = 0, dataSizeAt: UInt64 = 0, dataBytes: UInt64 = 0
        var ds64At: UInt64?
        var frameBytes: Int { channels * bits / 8 }
        var frames: Int { Int(dataBytes) / frameBytes }

        init(_ h: FileHandle) throws {
            let size = try h.seekToEnd()
            func bytes(_ at: UInt64, _ n: Int) throws -> [UInt8] {
                try h.seek(toOffset: at)
                guard let d = try h.read(upToCount: n), d.count == n else { throw Failure.unreadable }
                return [UInt8](d)
            }
            func int(_ b: ArraySlice<UInt8>) -> UInt64 { b.reversed().reduce(0) { $0 << 8 | UInt64($1) } }
            let head = try bytes(0, 12)
            let id = String(decoding: head[0..<4], as: UTF8.self)
            guard id == "RIFF" || id == "RF64", String(decoding: head[8..<12], as: UTF8.self) == "WAVE" else { throw Failure.notAWave }
            var at: UInt64 = 12, long: UInt64?
            while at + 8 <= size {
                let c = try bytes(at, 8), name = String(decoding: c[0..<4], as: UTF8.self)
                var length = int(c[4..<8])
                if name == "ds64" {
                    ds64At = at + 8; long = int(try bytes(at + 8, 16)[8..<16])
                } else if name == "fmt " {
                    let f = try bytes(at + 8, Int(min(length, 40)))
                    var tag = int(f[0..<2])
                    if tag == 0xFFFE, f.count >= 26 { tag = int(f[24..<26]) }
                    channels = Int(int(f[2..<4])); rate = Double(int(f[4..<8])); bits = Int(int(f[14..<16])); isFloat = tag == 3
                } else if name == "data" {
                    if length == 0xFFFF_FFFF, let long { length = long }
                    dataSizeAt = at + 4; dataStart = at + 8; dataBytes = min(length, size - dataStart)
                    break
                }
                at += 8 + length + (length & 1)
            }
            guard dataStart > 0, channels > 0, rate > 0, [16, 24, 32].contains(bits), bits != 32 || isFloat else { throw Failure.notAWave }
        }

        func level(_ raw: UnsafeRawBufferPointer, _ frame: Int) -> Float {
            var loudest: Float = 0
            for c in 0..<channels {
                let p = frame * frameBytes + c * bits / 8
                let v: Float
                switch bits {
                case 16: v = Float(raw.loadUnaligned16(p)) / 32768
                case 24: v = Float(Int32(raw[p + 2]) << 24 | Int32(raw[p + 1]) << 16 | Int32(raw[p]) << 8) / 2_147_483_648
                default: v = Float(bitPattern: UInt32(raw[p]) | UInt32(raw[p + 1]) << 8 | UInt32(raw[p + 2]) << 16 | UInt32(raw[p + 3]) << 24)
                }
                loudest = max(loudest, abs(v))
            }
            return loudest
        }

        /// Keeps the first `n` frames. What followed the sound in the file (nothing, in ours) goes with the rest.
        func shorten(_ h: FileHandle, to n: Int) throws {
            func write(_ v: UInt64, _ count: Int, at: UInt64) throws {
                try h.seek(toOffset: at)
                try h.write(contentsOf: Data((0..<count).map { UInt8(truncatingIfNeeded: v >> (8 * UInt64($0))) }))
            }
            let kept = UInt64(n * frameBytes), padded = kept + (kept & 1)
            try h.truncate(atOffset: dataStart + kept)
            if padded != kept { try write(0, 1, at: dataStart + kept) }
            let whole = dataStart + padded - 8
            if let ds64At {                                  // RF64: the 32-bit sizes stay at their "see ds64" value
                try write(whole, 8, at: ds64At); try write(kept, 8, at: ds64At + 8); try write(UInt64(n), 8, at: ds64At + 16)
            } else {
                try write(whole, 4, at: 4); try write(kept, 4, at: dataSizeAt)
            }
        }
    }
}

private extension UnsafeRawBufferPointer {
    func loadUnaligned16(_ p: Int) -> Int16 { Int16(bitPattern: UInt16(self[p]) | UInt16(self[p + 1]) << 8) }
}
