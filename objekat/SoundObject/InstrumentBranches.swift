import Foundation

// The branches of the instruments played in parallel (M-MID-48, 49): one series of effects, a gain and a mute each, summed
// before the common effects. They are an ordinary parallel block, the FIRST entry of the chain, marked by
// `PluginRack.instrumentSlots`. The instruments themselves stay in `SoundObject.instruments`, in the order of the branches
// that hold one. With a single branch there is no block: the instrument is at the head of the common chain.
//
// Compiled with the model alone (@see tools/sound_object.files).

extension SoundObject {

    /// The block of the instruments' branches: nil with one instrument or none.
    var instrumentBlock: ObjectPlugin? { plugins.first { $0.isInstrumentBlock } }

    /// One entry per branch: does it hold an instrument?
    var instrumentSlots: [Bool] { instrumentBlock?.rack?.instrumentSlots ?? instruments.map { _ in true } }

    /// The instrument of each branch, nil where the slot is empty.
    var instrumentsByBranch: [ObjectPlugin?] {
        var left = instruments[...]
        return instrumentSlots.map { $0 ? left.popFirst() : nil }
    }

    /// Is `pluginID` an instrument, or an effect of an instrument's branch: what goes with the instruments, not with the common chain?
    func isOfInstruments(_ pluginID: UUID) -> Bool {
        instruments.contains { $0.id == pluginID }
            || SoundObject.containsPlugin(pluginID, in: instrumentBlock.map { [$0] } ?? [])
    }

    /// One more branch, at 0 dB, with its instrument. The first instrument of all makes no branch.
    mutating func addInstrument(_ instrument: ObjectPlugin) {
        editInstrumentBlock { $0.addVoice(slot: true) }
        instruments.append(instrument)
        settleInstrumentBranches()
    }

    /// Lays `instrument` in the branch `index` (by default the first empty one, else the first): what it held goes, its effects stay.
    mutating func placeInstrument(_ instrument: ObjectPlugin, inBranch index: Int? = nil) {
        let slots = instrumentSlots
        let at = index ?? slots.firstIndex(of: false) ?? 0
        guard slots.indices.contains(at) else { addInstrument(instrument); return }
        let rank = slots[..<at].filter { $0 }.count
        if slots[at] { instruments[rank] = instrument; return }
        instruments.insert(instrument, at: rank)
        editInstrumentBlock { $0.instrumentSlots?[at] = true }
    }

    /// The instrument goes; its branch stays, empty (M-MID-49).
    mutating func takeInstrument(_ id: UUID) {
        guard let rank = instruments.firstIndex(where: { $0.id == id }) else { return }
        let held = instrumentSlots.indices.filter { instrumentSlots[$0] }
        editInstrumentBlock { $0.instrumentSlots?[held[rank]] = false }
        instruments.remove(at: rank)
    }

    /// Every instrument goes; the branches stay.
    mutating func takeAllInstruments() { for i in instruments { takeInstrument(i.id) } }

    /// The instrument of the branch `index` goes: the caller removes the branch itself.
    mutating func takeInstrument(ofBranch index: Int) {
        let all = instrumentsByBranch
        if all.indices.contains(index), let i = all[index] { takeInstrument(i.id) }
    }

    private mutating func editInstrumentBlock(_ edit: (inout PluginRack) -> Void) {
        guard let i = plugins.firstIndex(where: \.isInstrumentBlock), var rack = plugins[i].rack else { return }
        edit(&rack)
        plugins[i].rack = rack
    }

    /// Puts the branches in step with the instruments: one block at most, at the head of the chain, with a slot per branch and
    /// an instrument per filled slot. Run on a file (several instruments from before format 62 each get a bare branch: the same sum)
    /// and after any edit of the chain. Nothing to do, nothing touched.
    mutating func settleInstrumentBranches() {
        let takes = isMIDI || isGroup
        let at = takes ? plugins.firstIndex(where: \.isInstrumentBlock) : nil
        if at == nil, instruments.count < 2, !plugins.contains(where: \.holdsInstrumentSlots) { return }

        var block = at.map { plugins[$0] }
        var rest = plugins
        if let at { rest.remove(at: at) }
        rest = rest.map(\.withoutInstrumentSlots)
        if block == nil, takes, instruments.count >= 2 { block = .instrumentBlock(branches: instruments.count) }
        if var b = block, var rack = b.rack, var slots = rack.instrumentSlots {
            rack.voices = rack.voices.map { $0.map(\.withoutInstrumentSlots) }
            slots = Array(slots.prefix(rack.voices.count)) + Array(repeating: false, count: max(0, rack.voices.count - slots.count))
            while slots.filter({ $0 }).count > instruments.count, let i = slots.lastIndex(of: true) { slots[i] = false }
            while slots.filter({ $0 }).count < instruments.count, let i = slots.firstIndex(of: false) { slots[i] = true }
            rack.instrumentSlots = slots
            for _ in 0..<max(0, instruments.count - slots.count) { rack.addVoice(slot: true) }
            b.rack = rack
            rest.insert(b, at: 0)
        }
        if rest != plugins { plugins = rest }
    }
}

extension ObjectPlugin {
    /// The parallel block of the instruments' branches.
    var isInstrumentBlock: Bool { rack?.instrumentSlots != nil }

    fileprivate var holdsInstrumentSlots: Bool {
        isInstrumentBlock || (isContainer && childSeries.contains { $0.contains(where: \.holdsInstrumentSlots) })
    }

    /// The same entry as a plain parallel block: what a chain with no instrument makes of it.
    var withoutInstrumentSlots: ObjectPlugin {
        guard holdsInstrumentSlots else { return self }
        var p = mappingChildSeries { $0.map(\.withoutInstrumentSlots) }
        p.rack?.instrumentSlots = nil
        return p
    }

    fileprivate static func instrumentBlock(branches n: Int) -> ObjectPlugin {
        ObjectPlugin(id: UUID(), name: "//", manufacturer: "", identifier: "", formatName: "",
                     rack: PluginRack(voices: Array(repeating: [], count: n), wetDb: Array(repeating: 0, count: n),
                                      instrumentSlots: Array(repeating: true, count: n)),
                     monoFold: nil)
    }
}

extension PluginRack {
    fileprivate mutating func addVoice(slot: Bool) {
        let n = voices.count
        wetDb = wetDb.map { Array($0.prefix(n)) + Array(repeating: 0, count: max(0, n - $0.count)) + [0] }
        voiceMutes = voiceMutes.map { Array($0.prefix(n)) + Array(repeating: false, count: max(0, n - $0.count)) + [false] }
        voices.append([])
        instrumentSlots?.append(slot)
    }
}
