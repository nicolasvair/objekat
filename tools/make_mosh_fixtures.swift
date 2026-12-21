// Two silent films whose movement is known exactly, for `scenario_video_datamosh.py`:
//   slide.mov — a green textured square over a still red ground, 4 px a frame to the right, stopped at 2 s;
//   pan.mov   — a blue texture sliding 5 px a frame to the left.
// 640 x 360, 30 fps, 3 s, H.264.   swiftc -O make_mosh_fixtures.swift -o gen && ./gen <folder>
import AVFoundation
import Foundation

func noise(_ x: Int, _ y: Int) -> Double {          // smooth value noise, 0…1, cells of 8 px
    func h(_ a: Int, _ b: Int) -> Double {
        var v = UInt32(truncatingIfNeeded: a &* 374_761_393 &+ b &* 668_265_263)
        v = (v ^ (v >> 13)) &* 1_274_126_177
        return Double((v ^ (v >> 16)) & 0xFFFF) / 65535
    }
    let cx = Int((Double(x) / 8).rounded(.down)), cy = Int((Double(y) / 8).rounded(.down))
    let fx = Double(x - cx * 8) / 8, fy = Double(y - cy * 8) / 8
    return (h(cx, cy) * (1 - fx) + h(cx + 1, cy) * fx) * (1 - fy) + (h(cx, cy + 1) * (1 - fx) + h(cx + 1, cy + 1) * fx) * fy
}

func make(_ url: URL, _ pixel: (Int, Int, Int) -> (Double, Double, Double)) throws {
    try? FileManager.default.removeItem(at: url)
    let w = 640, h = 360
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000]])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
    writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero)
    for n in 0..<90 {
        while !input.isReadyForMoreMediaData { usleep(1000) }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
        CVPixelBufferLockBaseAddress(pb!, [])
        let base = CVPixelBufferGetBaseAddress(pb!)!.assumingMemoryBound(to: UInt8.self), bpr = CVPixelBufferGetBytesPerRow(pb!)
        for y in 0..<h { for x in 0..<w {
            let c = pixel(x, y, n), p = base + y * bpr + x * 4
            p[0] = UInt8(c.2); p[1] = UInt8(c.1); p[2] = UInt8(c.0); p[3] = 255
        } }
        CVPixelBufferUnlockBaseAddress(pb!, [])
        adaptor.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 30))
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try make(out.appendingPathComponent("slide.mov")) { x, y, n in
    let left = 40 + 4 * min(n, 60)
    if x >= left, x < left + 120, y >= 120, y < 240 { return (20, 90 + 150 * noise(x - left, y), 20) }
    return (60 + 90 * noise(x + 5000, y), 25, 25)
}
try make(out.appendingPathComponent("pan.mov")) { x, y, n in (25, 25, 80 + 160 * noise(x + 5 * n, y + 900)) }
