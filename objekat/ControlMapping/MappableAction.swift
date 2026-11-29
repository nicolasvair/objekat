import Foundation

// MARK: - The actions a control can be mapped to (docs/plan_midi_mapping.md, 2.18)
//
// A CLOSED catalogue — transport and navigation, never editing (cut, paste, delete…) — whose members
// are named by a STABLE id, a string, which is what the session file stores. The id is never an API
// command's name (a command can be renamed; a project written last year must still mean the same
// thing), and the Swift case names below are free to change: only `id` is a contract.
//
// THIS FILE ONLY DECLARES THE IDS (increment 1 of the mapping work: model, persistence, CRUD). What an
// action DOES — the executor that calls `session.togglePlay()`, the marker navigation, the zoom — comes
// with increment 3, as an extension of this type in another file, so that this one stays a leaf the
// persistence layer can compile alone.
//
// An id this build does not know (a project written by a later build that added an action) is NOT an
// error: it decodes to `.unknown(id)`, the mapping stays in the file untouched (it is written back
// under the same id) and is inert — `isKnown` is what the lists show as « unknown action ». Only the
// API's `mapping.add` turns an unknown id down (`MappableAction.init?(knownID:)`).

enum MappableAction: Hashable {

    case transportPlayStop       // transport.playStop — play / stop (what the space bar does)
    case transportPlay           // transport.play
    case transportStop           // transport.stop
    case transportPause          // transport.pause — pause / resume (⌥ space)
    case transportRecord         // transport.record — recording on / off
    case transportLoop           // transport.loop — the playback loop on / off
    case transportToStart        // transport.toStart — back to zero
    case navNextMarker           // nav.nextMarker
    case navPrevMarker           // nav.prevMarker
    case navZoomIn               // nav.zoomIn — horizontal zoom (needs an interface)
    case navZoomOut              // nav.zoomOut
    case navScrollLeft           // nav.scrollLeft — scroll by half a screen (needs an interface)
    case navScrollRight          // nav.scrollRight

    /// An id this build does not know, kept verbatim.
    case unknown(String)

    /// The catalogue, in the order a list shows it. Never contains `.unknown`.
    static let catalogue: [MappableAction] = [
        .transportPlayStop, .transportPlay, .transportStop, .transportPause, .transportRecord,
        .transportLoop, .transportToStart,
        .navNextMarker, .navPrevMarker, .navZoomIn, .navZoomOut, .navScrollLeft, .navScrollRight,
    ]

    /// The stable id, as written in the session file.
    var id: String {
        switch self {
        case .transportPlayStop: return "transport.playStop"
        case .transportPlay:     return "transport.play"
        case .transportStop:     return "transport.stop"
        case .transportPause:    return "transport.pause"
        case .transportRecord:   return "transport.record"
        case .transportLoop:     return "transport.loop"
        case .transportToStart:  return "transport.toStart"
        case .navNextMarker:     return "nav.nextMarker"
        case .navPrevMarker:     return "nav.prevMarker"
        case .navZoomIn:         return "nav.zoomIn"
        case .navZoomOut:        return "nav.zoomOut"
        case .navScrollLeft:     return "nav.scrollLeft"
        case .navScrollRight:    return "nav.scrollRight"
        case .unknown(let id):   return id
        }
    }

    /// Whatever the id is: a catalogue member, or `.unknown` (kept, inert). Used when READING a file.
    init(id: String) {
        self = Self.catalogue.first { $0.id == id } ?? .unknown(id)
    }

    /// A catalogue member only: nil for an id this build does not know. Used by the API's `mapping.add`.
    init?(knownID id: String) {
        guard let known = Self.catalogue.first(where: { $0.id == id }) else { return nil }
        self = known
    }

    var isKnown: Bool {
        if case .unknown = self { return false }
        return true
    }
}

extension MappableAction: Codable {
    init(from decoder: Decoder) throws {
        self.init(id: try decoder.singleValueContainer().decode(String.self))
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(id)
    }
}
