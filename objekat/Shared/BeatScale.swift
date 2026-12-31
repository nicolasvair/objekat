import Foundation

/// Where the crotchets of a MIDI clip are drawn: from the clip's left edge, along the map it follows (spec S-TMP-01). What the
/// MIDI editor lays and reads back goes through here, so a note is drawn where it sounds, on a ramp included. Pure.
nonisolated struct BeatScale: Equatable {
    /// The map the clip follows, and the clip's start on the timeline.
    let frame: TempoFrame
    let start: Double
    let pixelsPerSecond: Double
    private let first: Double

    init(frame: TempoFrame, start: Double, pixelsPerSecond: Double) {
        self.frame = frame; self.start = start; self.pixelsPerSecond = pixelsPerSecond
        first = frame.beat(at: start)
    }
    /// One tempo, whose crotchets are that wide.
    init(pxPerBeat: Double) { self.init(frame: TempoFrame(map: TempoMap(bpm: 60)), start: 0, pixelsPerSecond: pxPerBeat) }

    /// Seconds from the clip's start.
    func seconds(_ beat: Double) -> Double { frame.time(at: first + beat) - start }
    func beat(atSeconds s: Double) -> Double { frame.beat(at: start + s) - first }
    func x(_ beat: Double) -> Double { seconds(beat) * pixelsPerSecond }
    func beat(atX x: Double) -> Double { beat(atSeconds: x / pixelsPerSecond) }
    /// The beat the hand has carried `beat` to, `dx` further on screen.
    func beat(_ beat: Double, carried dx: Double) -> Double { self.beat(atX: x(beat) + dx) }
    /// `beat` laid on the nearest line of the grid.
    func snapped(_ beat: Double, to grid: SnapGrid?) -> Double {
        guard let grid else { return beat }
        return self.beat(atSeconds: grid.nearest(to: start + seconds(beat)) - start)
    }
    /// The cell of the grid `beat` is in.
    func cell(_ beat: Double, of grid: SnapGrid) -> (lower: Double, upper: Double) {
        let c = grid.cell(at: start + seconds(beat))
        return (self.beat(atSeconds: c.lower - start), self.beat(atSeconds: c.upper - start))
    }
}
