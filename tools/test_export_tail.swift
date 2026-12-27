// The end of a "whole project" export (`Export/ExportTail.swift`): where the tail stops, and the file shortened in
// place, re-read by CoreAudio.
//
//     swiftc -parse-as-library ../objekat/Export/ExportTail.swift test_export_tail.swift -o /tmp/tail && /tmp/tail
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation
import AVFoundation

var fails = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    print((ok ? "ok    " : "FAIL  ") + label + (ok ? "" : "  " + detail)); if !ok { fails += 1 }
}

func wave(_ url: URL, bits: Int, channels: Int, rate: Double, seconds: Double, _ f: (Double, Int) -> Float) throws {
    let file = try AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: bits,
        AVLinearPCMIsFloatKey: bits == 32, AVLinearPCMIsBigEndianKey: false], commonFormat: .pcmFormatFloat32, interleaved: false)
    let n = Int(rate * seconds), b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n))!
    b.frameLength = AVAudioFrameCount(n)
    for c in 0..<channels { for i in 0..<n { b.floatChannelData![c][i] = f(Double(i) / rate, c) } }
    try file.write(from: b)
}

func samples(_ url: URL) throws -> (frames: Int, last: Float, first: Float) {
    let file = try AVAudioFile(forReading: url), n = Int(file.length)
    guard n > 0 else { return (0, 0, 0) }
    let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n))!
    try file.read(into: b); return (Int(b.frameLength), b.floatChannelData![0][n - 1], b.floatChannelData![0][n / 4])
}

@main struct Test {
    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tail-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // Content of 2 s, then a tail on the SECOND channel alone until 3.25 s, in a file of 6 s.
        for (bits, channels, rate) in [(16, 2, 44100.0), (24, 2, 48000.0), (32, 2, 96000.0), (24, 1, 44100.0)] {
            let u = dir.appendingPathComponent("a\(bits)-\(channels).wav"); let name = "\(bits) bits, \(channels) ch"
            let f = { (t: Double, c: Int) -> Float in t < 2 ? 0.5 : (t < 3.25 && c == channels - 1 ? 0.001 : 0) }
            try wave(u, bits: bits, channels: channels, rate: rate, seconds: 6, f)
            let before = try samples(u), length = try ExportTail.cut(u, contentEnd: 2), after = try samples(u)
            check("\(name): cut where the tail dies", abs(length - 3.25) < 2 / rate && after.frames == Int((length * rate).rounded()), "\(length) \(after)")
            check("\(name): the sound before is untouched", after.first == before.first && after.frames < before.frames, "\(after)")
            check("\(name): cutting again changes nothing", try ExportTail.cut(u, contentEnd: 2) == length)
        }
        let u = dir.appendingPathComponent("b.wav")
        try wave(u, bits: 24, channels: 2, rate: 48000, seconds: 6) { t, _ in t < 2 ? 0.5 : 0 }
        check("no tail: the length asked for, exactly", try ExportTail.cut(u, contentEnd: 2) == 2)
        try wave(u, bits: 24, channels: 2, rate: 48000, seconds: 6) { _, _ in 0.1 }
        check("a tail that never dies keeps everything", try ExportTail.cut(u, contentEnd: 2) == 6)
        try wave(u, bits: 24, channels: 2, rate: 48000, seconds: 6) { t, _ in t < 2 ? 0.5 : (t > 2.3 && t < 2.6 ? 0.1 : 0) }
        check("a gap under half a second is not the end", abs(try ExportTail.cut(u, contentEnd: 2) - 2.6) < 1e-4)
        try wave(u, bits: 24, channels: 2, rate: 48000, seconds: 6) { t, _ in t < 2 ? 0.5 : (t > 2.6 && t < 3 ? 0.1 : 0) }
        check("half a second of silence is", try ExportTail.cut(u, contentEnd: 2) == 2)
        try wave(u, bits: 24, channels: 2, rate: 48000, seconds: 3) { t, _ in t < 2 ? 0.5 : 2e-5 }
        check("under -90 dBFS is silence", try ExportTail.cut(u, contentEnd: 2) == 2)
        try Data("not a wave at all".utf8).write(to: u)
        check("anything else is refused", (try? ExportTail.cut(u, contentEnd: 2)) == nil)
        print(fails == 0 ? "all pass" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)
    }
}
