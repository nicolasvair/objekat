// What the picture graph reads of the app, for the tests that compile it without the engine (@see VideoClock.swift).
nonisolated struct VideoClockReading: Equatable, Sendable {
    var position: Double
    var hostTime: Double
    var advancing: Bool
    var epoch: UInt64
    func position(atHost host: Double) -> Double { advancing ? position + (host - hostTime) : position }
}
nonisolated func L(_ key: String, _ args: CVarArg...) -> String { key }
