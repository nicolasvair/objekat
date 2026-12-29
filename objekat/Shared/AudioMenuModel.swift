import Foundation

/// The pure half of the audio menu (the wrench in the transport bar): what its rows are, which one is
/// ticked, what a click on a row means. No view, no engine, no catalogue — the words come in through
/// `AudioMenuLabels` and the facts through `AudioMenuState`, so the whole of it compiles and is
/// asserted alone (`tools/test_audio_menu_model.swift`).
///
/// The rows are the shared tree picker's (`Shared/TreePickerPopover.swift`): a native `Menu` closes on
/// every click, and one sets a card, then a rate, then a buffer in one go. They are BRANCHES that open
/// inline, one at a time, so a long list of cards does not push the rest out of the popover.
struct AudioMenuState: Equatable {
    /// The cards one can play on, in the engine's order.
    var outputDevices: [String] = []
    /// The card really open (the engine's snapshot), never the one asked for.
    var currentOutput: String? = nil
    var sampleRates: [Double] = []
    var currentSampleRate: Double = 0
    /// One sentence under the rates, said ONLY when the engine moved the card's own rate.
    var sampleRateNote: String? = nil
    /// The buffer sizes the card offers (the menu keeps the useful ones).
    var bufferSizes: [Int] = []
    var currentBufferSize: Int = 0
    /// The cards one can record from OTHER than the output card (its own inputs are the row « same card »).
    var inputCards: [AudioMenuInputCard] = []
    /// The input card CHOSEN (its UID); nil = the output card's own inputs, which is the default.
    var currentInput: String? = nil
    /// One sentence under the input rows: the microphone is switching, or opening failed. Nil says nothing.
    var inputNote: String? = nil
    /// One sentence under the buffers: the sound was cut, the computer being overloaded.
    var overloadNote: String? = nil
    /// « Latence complexe » is on.
    var complexLatency = false
    /// « Isoler les plugins » : the mode, the kinds chosen, and those that can be (the project's, and the chosen ones).
    var isolation = AudioLocks.Other.Isolation.off
    var isolated: Set<String> = []
    var isolatable: [AudioMenuPluginKind] = []
    /// Why nothing can be changed for now (a recording is running, M-AUD-07): every row is greyed with it.
    var lockedReason: String? = nil
    /// The settings locked to the project (M-AUD-08): their rows are greyed until the padlock is opened.
    var locks = AudioLocks()
    /// The locked card that is not there, when it is so.
    var awaitedOutput: String? = nil
    var awaitedInput: String? = nil
    /// The locked rate or buffer the open card does not offer.
    var unmet: Set<AudioLocks.Setting> = []
}

/// An input card of the menu: its UID is its identity (a name is not one — two identical interfaces).
struct AudioMenuInputCard: Equatable {
    var uid: String
    var name: String
}

/// A kind of plugin of the menu: its identifier is its identity.
struct AudioMenuPluginKind: Equatable {
    var identifier: String
    var name: String
}

struct AudioMenuLabels: Equatable {
    var output: String
    var input: String
    var sameInputCard: String
    var sampleRate: String
    var buffer: String
    var noOutputDevice: String
    /// The buffer's name once « Latence complexe » is on (I-AUD-11).
    var cardLatency: String = ""
    var other: String = ""
    var complexLatency: String = ""
    var complexLatencyHelp: String = ""
    var isolation: String = ""
    var isolationMode: (AudioLocks.Other.Isolation) -> String = { $0.rawValue }
    var isolationHelp: (AudioLocks.Other.Isolation) -> String = { $0.rawValue }
    var noIsolatable: String = ""
    /// The padlock's tooltips, and why the rows under a closed one are greyed.
    var padlockOpen: String = ""
    var padlockClosed: String = ""
    var lockedRow: String = ""
    /// « %@ » is absent: the detail, and the note under the rows.
    var absent: (String) -> String = { $0 }
    var absentOutputNote: String = ""
    var absentInputNote: String = ""
    /// The locked value (already formatted) is not offered by this card.
    var unmetNote: (String) -> String = { $0 }

    static func == (a: AudioMenuLabels, b: AudioMenuLabels) -> Bool { a.output == b.output && a.input == b.input }
}

/// What a click on a row of the menu asks for.
enum AudioMenuAction: Equatable {
    case output(String)
    /// nil = the output card's own inputs.
    case input(String?)
    case sampleRate(Double)
    case buffer(Int)
    /// Turns « Latence complexe » on or off.
    case complexLatency
    case isolation(AudioLocks.Other.Isolation)
    /// Adds or takes away a kind of plugin among those isolated.
    case isolatedPlugin(String)
}

enum AudioMenuModel {
    // MARK: Ids

    private static let outPrefix = "out:"
    private static let inPrefix = "in:"
    private static let sameInputRow = "in-same"
    private static let ratePrefix = "rate:"
    private static let bufferPrefix = "buf:"
    static let complexLatencyID = "other-complex"
    private static let isolationPrefix = "other-isolation:"
    private static let isolatedPrefix = "other-plugin:"
    static func isolationID(_ m: AudioLocks.Other.Isolation) -> String { isolationPrefix + m.rawValue }
    static func isolatedPluginID(_ identifier: String) -> String { isolatedPrefix + identifier }

    static func outputID(_ name: String) -> String { outPrefix + name }
    static func inputID(_ uid: String?) -> String { uid.map { inPrefix + $0 } ?? sameInputRow }
    static func rateID(_ hz: Double) -> String { ratePrefix + String(hz) }
    static func bufferID(_ frames: Int) -> String { bufferPrefix + String(frames) }

    /// The setting a branch stands for: what its padlock locks.
    static func setting(forBranch id: String) -> AudioLocks.Setting? {
        switch id {
        case "branch.output": return .output
        case "branch.input":  return .input
        case "branch.rate":   return .rate
        case "branch.buffer": return .buffer
        case "branch.other":  return .other
        default: return nil
        }
    }

    /// The meaning of a row's id; nil for an id the menu does not know.
    static func action(forID id: String) -> AudioMenuAction? {
        if id.hasPrefix(outPrefix) { return .output(String(id.dropFirst(outPrefix.count))) }
        if id == sameInputRow { return .input(nil) }
        if id.hasPrefix(inPrefix) { return .input(String(id.dropFirst(inPrefix.count))) }
        if id.hasPrefix(ratePrefix), let hz = Double(id.dropFirst(ratePrefix.count)) { return .sampleRate(hz) }
        if id.hasPrefix(bufferPrefix), let n = Int(id.dropFirst(bufferPrefix.count)) { return .buffer(n) }
        if id == complexLatencyID { return .complexLatency }
        if id.hasPrefix(isolationPrefix) { return AudioLocks.Other.Isolation(rawValue: String(id.dropFirst(isolationPrefix.count))).map(AudioMenuAction.isolation) }
        if id.hasPrefix(isolatedPrefix) { return .isolatedPlugin(String(id.dropFirst(isolatedPrefix.count))) }
        return nil
    }

    // MARK: The sections

    /// ONE untitled section of branches, each saying its current value and opening on a click (the picker's
    /// accordion): output card, input card, rate, buffer. The rows under a branch keep their ids, so
    /// `action(forID:)` knows nothing of the branches — their own ids start with `branch.` and match no prefix.
    static func sections(_ state: AudioMenuState, labels: AudioMenuLabels) -> [TreePickerSection] {
        var branches: [TreePickerNode] = []

        var outputNodes = state.outputDevices.map {
            TreePickerNode(id: outputID($0), name: $0, checked: $0 == state.currentOutput)
        }
        if outputNodes.isEmpty { outputNodes = [.note("output.none", labels.noOutputDevice)] }
        if state.awaitedOutput != nil { outputNodes.append(.note("output.absent", labels.absentOutputNote)) }
        branches.append(.branch("branch.output", labels.output,
                                detail: state.awaitedOutput.map(labels.absent) ?? state.currentOutput ?? labels.noOutputDevice,
                                startsOpen: state.awaitedOutput != nil, children: outputNodes))

        var inputNodes = [TreePickerNode(id: inputID(nil), name: labels.sameInputCard, checked: state.currentInput == nil)]
        inputNodes += state.inputCards.map {
            TreePickerNode(id: inputID($0.uid), name: $0.name, checked: $0.uid == state.currentInput)
        }
        if let note = state.inputNote { inputNodes.append(.note("input.note", note)) }
        // The ticked card's name; a choice no card carries (the engine resets it) reads as the default.
        let inputDetail = state.awaitedInput.map(labels.absent)
            ?? state.inputCards.first { $0.uid == state.currentInput }?.name ?? labels.sameInputCard
        if state.awaitedInput != nil {
            inputNodes[0].checked = false
            inputNodes.append(.note("input.absent", labels.absentInputNote))
        }
        branches.append(.branch("branch.input", labels.input, detail: inputDetail,
                                startsOpen: state.inputNote != nil || state.awaitedInput != nil, children: inputNodes))

        // A locked rate or buffer keeps its row with no card open: its padlock must stay within reach.
        if !state.sampleRates.isEmpty || state.locks.sampleRate != nil {
            var nodes = state.sampleRates.map {
                TreePickerNode(id: rateID($0), name: formatRate($0), checked: $0 == state.currentSampleRate)
            }
            if let note = state.sampleRateNote { nodes.append(.note("rate.note", note)) }
            if state.unmet.contains(.rate), let r = state.locks.sampleRate {
                nodes.append(.note("rate.unmet", labels.unmetNote(formatRate(r))))
            }
            branches.append(.branch("branch.rate", labels.sampleRate, detail: state.currentSampleRate > 0 ? formatRate(state.currentSampleRate) : state.locks.sampleRate.map(formatRate),
                                    startsOpen: state.sampleRateNote != nil || state.unmet.contains(.rate), children: nodes))
        }

        let buffers = usefulBufferSizes(state.bufferSizes, current: state.currentBufferSize)
        if !buffers.isEmpty || state.locks.bufferSize != nil {
            var notes = state.overloadNote.map { [TreePickerNode.note("buffer.note", $0)] } ?? []
            if state.unmet.contains(.buffer), let b = state.locks.bufferSize {
                notes.append(.note("buffer.unmet", labels.unmetNote(String(b))))
            }
            let choices = buffers.map {
                TreePickerNode(id: bufferID($0), name: formatBuffer($0, sampleRate: state.currentSampleRate),
                               checked: $0 == state.currentBufferSize)
            }
            branches.append(.branch(
                "branch.buffer", state.complexLatency ? labels.cardLatency : labels.buffer,
                detail: state.currentBufferSize > 0
                    ? formatBuffer(state.currentBufferSize, sampleRate: state.currentSampleRate) : state.locks.bufferSize.map(String.init),
                startsOpen: !notes.isEmpty, children: choices + notes))
        }
        let isolating = state.isolation != .off
        let on = [state.complexLatency ? labels.complexLatency : nil, isolating ? labels.isolation : nil].compactMap { $0 }
        branches.append(.branch("branch.other", labels.other, detail: on.isEmpty ? nil : on.joined(separator: ", "),
                                children: [TreePickerNode(id: complexLatencyID, name: labels.complexLatency,
                                                          checked: state.complexLatency, help: labels.complexLatencyHelp),
                                           isolationBranch(state, labels: labels)]))
        for b in branches.indices {
            guard let setting = setting(forBranch: branches[b].id) else { continue }
            let closed = state.locks.holds(setting)
            branches[b].padlock = TreePickerPadlock(closed: closed,
                                                    help: state.lockedReason ?? (closed ? labels.padlockClosed : labels.padlockOpen),
                                                    enabled: state.lockedReason == nil && (closed || setting == .other || state.currentOutput != nil))
            if let reason = state.lockedReason ?? (closed ? labels.lockedRow : nil) {
                disable(&branches[b].children, reason)
            }
        }
        return [TreePickerSection(id: "audio", title: nil, nodes: branches, collapsible: false)]
    }

    /// The four modes; the kinds of plugins hang under the last one, which its chevron opens.
    private static func isolationBranch(_ state: AudioMenuState, labels: AudioMenuLabels) -> TreePickerNode {
        let kinds = state.isolatable.isEmpty ? [.note("other-isolation.none", labels.noIsolatable)] : state.isolatable.map {
            TreePickerNode(id: isolatedPluginID($0.identifier), name: $0.name,
                           checked: state.isolation == .chosen && state.isolated.contains($0.identifier))
        }
        return .branch("other-isolation", labels.isolation, detail: labels.isolationMode(state.isolation),
                       children: AudioLocks.Other.Isolation.allCases.map { m in
            TreePickerNode(id: isolationID(m), name: labels.isolationMode(m), checked: m == state.isolation,
                           help: labels.isolationHelp(m), children: m == .chosen ? kinds : [])
        })
    }

    private static func disable(_ nodes: inout [TreePickerNode], _ reason: String) {
        for i in nodes.indices {
            if nodes[i].role == .choice { nodes[i].disabledReason = reason }
            disable(&nodes[i].children, reason)
        }
    }

    // MARK: Buffer sizes

    /// The sizes kept in the menu: the usual powers of 2. CoreAudio exposes plenty of others
    /// (14, 96, 176…) which serve no purpose and drown the list.
    static let standardBufferSizes: [Int] = [32, 64, 128, 256, 512, 1024, 2048]

    /// The CURRENT value is always kept, even outside the list, so that a row is ticked.
    static func usefulBufferSizes(_ available: [Int], current: Int) -> [Int] {
        var kept = available.filter { standardBufferSizes.contains($0) }
        // An exotic device exposing no power of 2: its list as it is rather than an empty menu.
        if kept.isEmpty { kept = available }
        if current > 0, !kept.contains(current) { kept.append(current) }
        return kept.sorted()
    }

    // MARK: Formatting

    static func formatRate(_ hz: Double) -> String {
        let k = hz / 1000
        return k == k.rounded() ? "\(Int(k)) kHz" : String(format: "%.1f kHz", k)
    }

    static func formatBuffer(_ frames: Int, sampleRate: Double) -> String {
        guard sampleRate > 0 else { return "\(frames)" }
        let ms = Double(frames) / sampleRate * 1000
        return String(format: "%d — %.1f ms", frames, ms)
    }
}
