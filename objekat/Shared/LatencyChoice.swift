import Foundation

/// « Latence complexe » (M-AUD-10): the latencies one can choose for the Main, a stem that leaves by the card, and what is
/// heard live. Pure, asserted by `tools/test_latency_choice.swift`. In samples; `min` = the card's, whatever it is.
enum LatencyChoice {
    static let min = 0
    /// What the Main and a stem have until one chooses (M-AUD-11), and what all of them have with the option off.
    static let usual = 512
    static let largest = 2048

    /// The sizes above the card's, the engine's own steps: the card's block, doubled.
    static func sizes(card: Int) -> [Int] {
        guard card > 0 else { return [] }
        var list: [Int] = [], n = 2 * card
        while n <= largest { list.append(n); n *= 2 }
        return list
    }

    /// What is really played for a choice: never less than the card (M-AUD-13).
    static func played(_ chosen: Int, card: Int) -> Int {
        guard card > 0 else { return chosen }
        return ([card] + sizes(card: card)).first { $0 >= chosen } ?? sizes(card: card).last ?? card
    }

    /// The row that is ticked: `min`, or a size.
    static func ticked(_ chosen: Int, card: Int) -> Int {
        let p = played(chosen, card: card)
        return p == card ? min : p
    }

    /// What a script may ask for: `min` or a power of two up to the largest, whatever the card is now.
    static func isValid(_ frames: Int) -> Bool { frames == min || (16...largest).contains(frames) && frames & (frames - 1) == 0 }
}

/// Where a bus goes (M-AUD-11). A pair is counted from 0: 0 = the outputs 1-2 of the card.
enum StemOutput: Equatable, Hashable {
    case main, pair(Int), none

    /// The most a card can have (@see OBJEngineCore.setOutputPairsNeeded).
    static let mostPairs = 32

    /// « 1-2 », « 3-4 »: what the card has written on it.
    static func name(ofPair k: Int) -> String { "\(2 * k + 1)-\(2 * k + 2)" }

    /// The commands' spelling: `main`, `none`, or the pair, « 3-4 ».
    var apiName: String {
        switch self {
        case .main: return "main"
        case .none: return "none"
        case .pair(let k): return Self.name(ofPair: k)
        }
    }

    init?(apiName s: String) {
        switch s {
        case "main": self = .main
        case "none": self = .none
        default:
            let ends = s.split(separator: "-").map { Int($0) }
            guard ends.count == 2, let a = ends[0], let b = ends[1], b == a + 1, a % 2 == 1, a >= 1, a < 2 * Self.mostPairs else { return nil }
            self = .pair(a / 2)
        }
    }
}
