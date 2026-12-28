import Foundation

/// What the audio card did that nobody asked for, and whether the user has read it (I-AUD-08): the orange dot on the
/// audio menu's button lights for a news and goes out once the menu has been opened on it. Pure: asserted by
/// `tools/test_audio_notices.swift`.
struct AudioNotices: Equatable {
    enum Notice: Hashable {
        /// The card's rate was changed (or could not be) because it was unusable.
        case rate(from: Double, to: Double)
        /// An input was refused; why.
        case input(String)
        /// A setting locked to the project cannot be had: the card is not there, or does not offer it; which.
        case lock(String)
        /// The sound was cut, the computer being overloaded.
        case overload

        var apiName: String {
            switch self {
            case .rate: return "rate"
            case .input: return "input"
            case .lock: return "lock"
            case .overload: return "overload"
            }
        }
    }

    private(set) var current: Set<Notice> = []
    private var read: Set<Notice> = []
    /// How many times the sound was cut since the menu was last closed.
    private(set) var cuts = 0

    var showsBadge: Bool { !current.isSubset(of: read) }

    /// The state the card is in: it stands until the card changes, read or not.
    mutating func set(rate: (from: Double, to: Double)?, input: String?, lock: String? = nil) {
        var next: Set<Notice> = []
        if let lock { next.insert(.lock(lock)) }
        if let rate { next.insert(.rate(from: rate.from, to: rate.to)) }
        if let input { next.insert(.input(input)) }
        if cuts > 0 { next.insert(.overload) }
        current = next
        read.formIntersection(next)      // the same trouble coming back is a news again
    }

    mutating func addCuts(_ n: Int) {
        guard n > 0 else { return }
        cuts += n
        current.insert(.overload)
        read.remove(.overload)
    }

    /// The menu is open: everything it says is read.
    mutating func markRead() { read = current }

    /// The menu closes: a cut is a moment, not a state, and it has been told.
    mutating func menuClosed() {
        markRead()
        cuts = 0
        current.remove(.overload)
        read.remove(.overload)
    }
}
