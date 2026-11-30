import Foundation

// MARK: - The bus every control event goes through (docs/plan_midi_mapping.md, 2.1 / 2.16)
//
// One place where a `ControlEvent` — from a MIDI message the engine consumed, or injected by a script — is PUBLISHED
// and from which it is read. Subscribers are added by the later increments (the router that applies a value to its
// target, learning, and, in a later step, a stream of events pushed to the scripts on the socket); increment 2 has
// none, only the TAIL: the last events received, kept so that a test (or a person curious about what a controller
// really sends) can read them back with `mapping.events.tail`.
//
// Main thread only — the engine hands its events over on the main thread, and so does everything that subscribes.
// Nothing here is saved: a bus is the session's, not the project's.

@MainActor
final class ControlEventBus {

    /// Where an event came from.
    enum Origin: String {
        /// A MIDI message the engine's filter consumed.
        case midi
        /// `mapping.inject` — a script or a test standing in for a device.
        case inject
    }

    struct Record {
        let event: ControlEvent
        let origin: Origin
        /// When the main thread published it (`ProcessInfo.systemUptime`), to tell its age.
        let publishedAt: TimeInterval
    }

    /// How many events the tail keeps.
    static let tailCapacity = 512

    /// Every event published since the session began (the tail forgets, this does not).
    private(set) var published = 0
    private var ring: [Record] = []
    private var subscribers: [(token: Int, handler: (ControlEvent, Origin) -> Void)] = []
    private var nextToken = 0

    /// Calls `handler` for every event published from now on, in order. Returns the token to `unsubscribe` with.
    @discardableResult
    func subscribe(_ handler: @escaping (ControlEvent, Origin) -> Void) -> Int {
        nextToken += 1
        subscribers.append((nextToken, handler))
        return nextToken
    }

    func unsubscribe(_ token: Int) {
        subscribers.removeAll { $0.token == token }
    }

    var subscriberCount: Int { subscribers.count }

    func publish(_ event: ControlEvent, origin: Origin) {
        published += 1
        ring.append(Record(event: event, origin: origin, publishedAt: ProcessInfo.processInfo.systemUptime))
        if ring.count > Self.tailCapacity { ring.removeFirst(ring.count - Self.tailCapacity) }
        for s in subscribers { s.handler(event, origin) }
    }

    /// The last `n` events, oldest first.
    func tail(_ n: Int) -> [Record] {
        Array(ring.suffix(max(0, n)))
    }

    /// Empties the tail (a test's start). The count of published events is left alone.
    func clearTail() {
        ring.removeAll()
    }
}
