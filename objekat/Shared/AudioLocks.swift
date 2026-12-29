import Foundation

/// The audio settings LOCKED to a project (M-AUD-08): each one the padlock was closed on is written in the file and taken
/// again when the project is in front. nil = not locked, the machine's own setting is in force (M-AUD-01).
/// Pure, asserted by `tools/test_audio_locks.swift`.
struct AudioLocks: Codable, Equatable {
    struct Input: Codable, Equatable {
        /// The card's CoreAudio UID; nil = the output card's own inputs.
        var uid: String?
        /// Its name, to say which card is waited for.
        var name: String?
    }

    /// The « Other » category of the menu, one padlock for both (M-AUD-12).
    struct Other: Codable, Equatable {
        var complexLatency = false
        /// Of what is heard live, in samples; 0 = the card's (@see LatencyChoice).
        var inputLatency = 0
        /// Which plugins live in another process, and the kinds chosen (their identifiers, sorted), kept whatever the mode.
        var isolation = Isolation.off
        var isolated: [String] = []

        /// The raw value is the file's and the command API's.
        enum Isolation: String, CaseIterable, Codable {
            case off, all, unmonitored, chosen
            /// @see OBJEngineCore setPluginIsolation:identifiers:
            var engineMode: Int { Self.allCases.firstIndex(of: self)! }
        }

        /// One more or one less kind of plugin among those chosen; the mode follows the hand.
        mutating func toggleIsolated(_ identifier: String) {
            isolated = isolated.contains(identifier) ? isolated.filter { $0 != identifier } : (isolated + [identifier]).sorted()
            isolation = .chosen
        }
    }

    enum Setting: String, CaseIterable { case output, input, rate, buffer, other }

    /// The output card, by its name (what the audio menu and the engine know it by).
    var output: String?
    var input: Input?
    var sampleRate: Double?
    var bufferSize: Int?
    var other: Other?

    var isEmpty: Bool { self == AudioLocks() }

    func holds(_ s: Setting) -> Bool {
        switch s {
        case .output: return output != nil
        case .input:  return input != nil
        case .rate:   return sampleRate != nil
        case .buffer: return bufferSize != nil
        case .other:  return other != nil
        }
    }

    mutating func open(_ s: Setting) {
        switch s {
        case .output: output = nil
        case .input:  input = nil
        case .rate:   sampleRate = nil
        case .buffer: bufferSize = nil
        case .other:  other = nil
        }
    }

    /// Closes the padlock on what is in force now. False when there is nothing to lock (no card open).
    mutating func close(_ s: Setting, on cards: AudioCards) -> Bool {
        if s == .other { other = cards.other; return true }          // no card has a say in it
        guard let card = cards.output else { return false }
        switch s {
        case .output: output = card
        case .input:  input = Input(uid: cards.input, name: cards.inputs.first { $0.uid == cards.input }?.name)
        case .rate:   guard cards.rate > 0 else { return false }; sampleRate = cards.rate
        case .buffer: guard cards.buffer > 0 else { return false }; bufferSize = cards.buffer
        case .other:  break
        }
        return true
    }
}

/// The cards as they are at one moment: what is plugged, and what is open.
struct AudioCards: Equatable {
    struct Input: Equatable { var uid: String; var name: String; var sameAsOutput = false }

    var outputs: [String] = []
    var inputs: [Input] = []
    /// The card the system would take by itself: where to go when nothing is open and nothing is remembered.
    var systemOutput: String? = nil

    /// The output card open, nil when none is.
    var output: String? = nil
    /// The input card chosen, nil = the output card's own.
    var input: String? = nil
    var rate: Double = 0
    var buffer: Int = 0
    var rates: [Double] = []
    var buffers: [Int] = []
    /// What the engine is set to, card or not.
    var other = AudioLocks.Other()
}

/// The settings of the MACHINE, kept while a project holds its own: what is given back where there is no lock (M-AUD-09).
struct AudioMachine: Equatable {
    var output: String? = nil
    var input: String? = nil
    var buffer: Int? = nil
    var other = AudioLocks.Other()
    /// The rate each card ran at before a project imposed one, by card. Only the cards one was imposed on.
    var rates: [String: Double] = [:]

    /// What is in force and is not a project's belongs to the machine.
    mutating func learn(from cards: AudioCards, under locks: AudioLocks) {
        if locks.other == nil { other = cards.other }
        guard let card = cards.output else { return }
        if locks.output == nil {
            output = card
            // On a locked card, the buffer is the one that card came with, not a choice of the machine's.
            if locks.bufferSize == nil, cards.buffer > 0 { buffer = cards.buffer }
        }
        // An input card that is gone is not a choice (the engine forgets it by itself, M-AUD-04).
        // One that IS the output card for now reads as "the same card": still the choice, for the other output cards.
        let asOutput = cards.input == nil && cards.inputs.contains { $0.uid == input && $0.sameAsOutput }
        if locks.input == nil, !asOutput { input = cards.input }
    }
}

enum AudioLockStep: Equatable {
    /// The locked card is not there: whatever is open is closed, no other is taken.
    case close
    case output(String)
    case rate(Double)
    case buffer(Int)
    case input(String?)
    case other(AudioLocks.Other)
}

enum AudioLockRules {
    /// The locked output card, when it is not plugged.
    static func awaitedOutput(_ locks: AudioLocks, _ cards: AudioCards) -> String? {
        guard let want = locks.output, !cards.outputs.contains(want) else { return nil }
        return want
    }

    /// The locked input card, when it is not plugged.
    static func awaitedInput(_ locks: AudioLocks, _ cards: AudioCards) -> AudioLocks.Input? {
        guard let want = locks.input, let uid = want.uid, !cards.inputs.contains(where: { $0.uid == uid }) else { return nil }
        return want
    }

    /// A locked rate or buffer the open card does not offer: the card keeps its own.
    static func unmet(_ locks: AudioLocks, _ cards: AudioCards) -> Set<AudioLocks.Setting> {
        guard cards.output != nil else { return [] }
        var s: Set<AudioLocks.Setting> = []
        if let r = locks.sampleRate, !cards.rates.contains(r) { s.insert(.rate) }
        if let b = locks.bufferSize, !cards.buffers.contains(b) { s.insert(.buffer) }
        return s
    }

    /// The one next thing to do for the project in front to have its settings; nil = nothing more. Asked again after each step,
    /// since what a card offers is only known once it is open.
    static func next(_ locks: AudioLocks, _ machine: AudioMachine, _ cards: AudioCards) -> AudioLockStep? {
        let other = locks.other ?? machine.other
        if cards.other != other { return .other(other) }
        if awaitedOutput(locks, cards) != nil { return cards.output == nil ? nil : .close }

        let remembered = machine.output.flatMap { cards.outputs.contains($0) ? $0 : nil }
        // Nothing locked and the machine's card gone: the one that is open goes on (M-AUD-04).
        let want = locks.output ?? remembered ?? cards.output ?? cards.systemOutput ?? cards.outputs.first
        guard let want else { return nil }
        if cards.output != want { return .output(want) }

        if let r = locks.sampleRate {
            if cards.rate != r, cards.rates.contains(r) { return .rate(r) }
        } else if let r = machine.rates[want], cards.rate != r, cards.rates.contains(r) {
            return .rate(r)
        }
        if let b = locks.bufferSize ?? machine.buffer, cards.buffer != b, cards.buffers.contains(b) { return .buffer(b) }

        let input = locks.input.map(\.uid) ?? machine.input
        if let gone = awaitedInput(locks, cards)?.uid {
            // Still chosen: its loss is the engine's to settle, which ends a take cleanly first.
            return cards.input == nil || cards.input == gone ? nil : .input(nil)
        }
        guard let input else { return cards.input == nil ? nil : .input(nil) }
        guard let card = cards.inputs.first(where: { $0.uid == input }) else { return cards.input == nil ? nil : .input(nil) }
        let chosen = card.sameAsOutput ? nil : input
        return cards.input == chosen ? nil : .input(chosen)
    }
}

/// The two isolation fields came after the others: absent, they are off; off, they are not written.
extension AudioLocks.Other {
    private enum Keys: String, CodingKey { case complexLatency, inputLatency, isolation, isolated }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init()
        complexLatency = try c.decodeIfPresent(Bool.self, forKey: .complexLatency) ?? false
        inputLatency = try c.decodeIfPresent(Int.self, forKey: .inputLatency) ?? 0
        isolation = try c.decodeIfPresent(String.self, forKey: .isolation).flatMap(Isolation.init) ?? .off
        isolated = try c.decodeIfPresent([String].self, forKey: .isolated) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(complexLatency, forKey: .complexLatency)
        try c.encode(inputLatency, forKey: .inputLatency)
        if isolation != .off { try c.encode(isolation.rawValue, forKey: .isolation) }
        if !isolated.isEmpty { try c.encode(isolated, forKey: .isolated) }
    }
}
