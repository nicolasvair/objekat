import Foundation

// MARK: - The image effect chain as a tree (the sound's operations, on `VideoEffect`)
//
// The picture's chain has the plugin chain's shape (@see VideoEffect.rack), so it is edited by the SAME
// operations, under the same names and with the same rules as `SynopticMapping` / `EditViewModel`'s static
// helpers for `ObjectPlugin`: a place is a `SeriesLocation` and a view index, a branch is made from a run
// (@see SynopticBranchRun), a block left with one branch is folded back, an empty branch is kept (it is the
// dry picture, as an empty branch is the dry sound). What the image chain does NOT have, it simply lacks:
// no send markers, no cable picks, no FX link bins (`.block` names no series here).
//
// PURE: no view, no model, no engine. Compiled alone by `tools/test_video_effect_chain.swift`.

nonisolated enum VideoEffectChain {

    // MARK: Reading

    /// The effect (or block) `id`, wherever it sits.
    static func find(_ id: UUID, in chain: [VideoEffect]) -> VideoEffect? {
        for e in chain {
            if e.id == id { return e }
            if let r = e.rack {
                for v in r.voices { if let f = find(id, in: v) { return f } }
            }
        }
        return nil
    }

    /// The series holding `id` and its index there (the view's index: every entry is shown).
    static func locate(_ id: UUID, in chain: [VideoEffect],
                       location: SeriesLocation = .root) -> (SeriesLocation, Int)? {
        for (i, e) in chain.enumerated() {
            if e.id == id { return (location, i) }
            if let r = e.rack {
                for (vi, voice) in r.voices.enumerated() {
                    if let found = locate(id, in: voice, location: .voice(blockID: e.id, voiceIndex: vi)) {
                        return found
                    }
                }
            }
        }
        return nil
    }

    /// The entries of the series `location`. nil = no such series in this chain.
    static func seriesEntries(_ location: SeriesLocation, in chain: [VideoEffect]) -> [VideoEffect]? {
        switch location {
        case .root:
            return chain
        case .voice(let blockID, let vi):
            guard let r = find(blockID, in: chain)?.rack, r.voices.indices.contains(vi) else { return nil }
            return r.voices[vi]
        case .block:
            return nil
        }
    }

    // MARK: Writing (each returns the new chain)

    /// The chain with `transform` applied to the series `location`, and to nothing else.
    static func mappingSeries(_ location: SeriesLocation, in chain: [VideoEffect],
                              _ transform: ([VideoEffect]) -> [VideoEffect]) -> [VideoEffect] {
        switch location {
        case .root:
            return transform(chain)
        case .voice(let blockID, let vi):
            return chain.map { e in
                if e.id == blockID, var r = e.rack, r.voices.indices.contains(vi) {
                    r.voices[vi] = transform(r.voices[vi])
                    var n = e; n.rack = r; return n
                }
                return e.mappingChildSeries { mappingSeries(location, in: $0, transform) }
            }
        case .block:
            return chain
        }
    }

    /// The chain with `transform` applied to the entry `id`, wherever it sits.
    static func mappingEntry(_ id: UUID, in chain: [VideoEffect],
                             _ transform: (VideoEffect) -> VideoEffect) -> [VideoEffect] {
        chain.map { e in
            if e.id == id { return transform(e) }
            return e.mappingChildSeries { mappingEntry(id, in: $0, transform) }
        }
    }

    /// `entry` inserted at view index `index` (clamped) of the series `location`.
    static func inserting(_ entry: VideoEffect, into location: SeriesLocation, at index: Int,
                          in chain: [VideoEffect]) -> [VideoEffect] {
        mappingSeries(location, in: chain) { s in
            var a = s
            a.insert(entry, at: min(max(0, index), a.count))
            return a
        }
    }

    /// The chain without the entries `ids` (a block named goes whole). Blocks keep their branches, even
    /// emptied: a branch goes only when it is removed by name (@see removingVoice).
    static func removing(_ ids: Set<UUID>, from chain: [VideoEffect]) -> [VideoEffect] {
        chain.compactMap { e in
            if ids.contains(e.id) { return nil }
            return e.mappingChildSeries { removing(ids, from: $0) }
        }
    }

    /// The entries `ids` (in reading order) moved together to view index `index` of the series `location` —
    /// the signal view's drag, one card or a whole selection. The index is read on the chain AS IT IS DRAWN
    /// (with the entries still in place), as a drop target names it. nil = no movement (an unknown entry, the
    /// same place, or a block dropped inside itself).
    static func moving(_ ids: [UUID], to location: SeriesLocation, at index: Int,
                       in chain: [VideoEffect]) -> [VideoEffect]? {
        let entries = ids.compactMap { find($0, in: chain) }
        guard !entries.isEmpty, entries.count == ids.count, let target = seriesEntries(location, in: chain) else { return nil }
        // Nothing is dropped inside itself: the target series must not be one of a moved block's branches.
        if case .voice(let blockID, _) = location,
           entries.contains(where: { $0.id == blockID || find(blockID, in: [$0]) != nil }) { return nil }
        let moved = Set(ids)
        // The place, counted without the entries that leave this very series ahead of it.
        let clamped = min(max(0, index), target.count)
        let before = target.prefix(clamped).filter { moved.contains($0.id) }.count
        let at = clamped - before
        let next = simplified(mappingSeries(location, in: removing(moved, from: chain)) { s in
            var a = s
            a.insert(contentsOf: entries, at: min(at, a.count))
            return a
        })
        return next == chain ? nil : next
    }

    /// Independent copies of the entries `ids` (fresh ids all the way down), in order, at view index `index`
    /// of `location` — the ⌥ drag. nil = an unknown entry or place.
    static func copying(_ ids: [UUID], to location: SeriesLocation, at index: Int,
                        in chain: [VideoEffect]) -> (chain: [VideoEffect], copyIDs: [UUID])? {
        let entries = ids.compactMap { find($0, in: chain) }
        guard !entries.isEmpty, entries.count == ids.count, seriesEntries(location, in: chain) != nil else { return nil }
        let copies = entries.map(renewingIDs)
        let next = mappingSeries(location, in: chain) { s in
            var a = s
            a.insert(contentsOf: copies, at: min(max(0, index), a.count))
            return a
        }
        return (simplified(next), copies.map(\.id))
    }

    /// The entry with a fresh id, its branches' entries too.
    static func renewingIDs(_ e: VideoEffect) -> VideoEffect {
        var n = e.mappingChildSeries { $0.map(renewingIDs) }
        n.id = UUID()
        return n
    }

    // MARK: Parallel blocks

    /// A series' entries as a branching run reads them (no barrier in an image chain): a block is selected
    /// when its id is, or when every effect it holds is.
    static func branchRunElements(_ series: [VideoEffect], selection: Set<UUID>) -> [SynopticBranchRun.Element] {
        series.map { e in
            let leaves = e.isContainer ? VideoEffect.leaves([e]) : []
            let selected = selection.contains(e.id) || (!leaves.isEmpty && leaves.allSatisfy { selection.contains($0.id) })
            return SynopticBranchRun.Element(id: e.id, isSelected: selected)
        }
    }

    /// The chain with a parallel branch made of `run` — consecutive entries of the series `location`: one
    /// block → one more (empty) branch on it; one effect → a 2-branch block (it, and an empty branch);
    /// several → a 2-branch block (the run as ONE series, and an empty branch) laid where the run was; an
    /// EMPTY run → a block of two empty branches at `insertIndex`. nil = the run is not consecutive there.
    static func branching(run: [UUID], at location: SeriesLocation, insertIndex: Int,
                          in chain: [VideoEffect]) -> [VideoEffect]? {
        if run.isEmpty {
            guard seriesEntries(location, in: chain) != nil else { return nil }
            return inserting(.rackCarrier(voices: [[], []]), into: location, at: insertIndex, in: chain)
        }
        if run.count == 1 { return branchingEmpty(run[0], in: chain) }
        guard let series = seriesEntries(location, in: chain) else { return nil }
        let idx = run.compactMap { id in series.firstIndex { $0.id == id } }
        guard idx.count == run.count, idx == idx.sorted(), let lo = idx.first, let hi = idx.last,
              hi - lo + 1 == idx.count else { return nil }
        return mappingSeries(location, in: chain) { s in
            var a = s
            a.replaceSubrange(lo...hi, with: [.rackCarrier(voices: [Array(s[lo...hi]), []])])
            return a
        }
    }

    /// Puts the entry in parallel with an EMPTY branch: an effect → a 2-branch block; a block → one more
    /// branch, at 0 dB.
    static func branchingEmpty(_ id: UUID, in chain: [VideoEffect]) -> [VideoEffect] {
        chain.map { e in
            if e.id == id {
                if var r = e.rack {
                    r.voices.append([])
                    r.wetDb = ParallelVoices.paddedGains(r.wetDb, count: r.voices.count)
                    var n = e; n.rack = r; return n
                }
                return .rackCarrier(voices: [[e], []])
            }
            return e.mappingChildSeries { branchingEmpty(id, in: $0) }
        }
    }

    /// Branch `vi` of block `blockID` removed, with its gain and mute. Fewer than 2 branches left → the block
    /// is folded back into the series around it.
    static func removingVoice(_ blockID: UUID, _ vi: Int, in chain: [VideoEffect]) -> [VideoEffect] {
        chain.flatMap { e -> [VideoEffect] in
            if e.id == blockID, var r = e.rack, r.voices.indices.contains(vi) {
                var w = ParallelVoices.paddedGains(r.wetDb, count: r.voices.count)
                var m = ParallelVoices.paddedMutes(r.voiceMutes, count: r.voices.count)
                r.voices.remove(at: vi); w.remove(at: vi); m.remove(at: vi)
                r.wetDb = w; r.voiceMutes = m
                if r.voices.count < 2 { return r.voices.first ?? [] }
                var n = e; n.rack = r; return [n]
            }
            return [e.mappingChildSeries { removingVoice(blockID, vi, in: $0) }]
        }
    }

    /// The dB weight of branch `vi` of block `blockID`.
    static func settingVoiceGain(_ blockID: UUID, _ vi: Int, _ dB: Float, in chain: [VideoEffect]) -> [VideoEffect] {
        mappingEntry(blockID, in: chain) { e in
            guard var r = e.rack else { return e }
            var w = ParallelVoices.paddedGains(r.wetDb, count: r.voices.count)
            if w.indices.contains(vi) { w[vi] = dB }
            r.wetDb = w
            var n = e; n.rack = r; return n
        }
    }

    /// The mute of branch `vi` of block `blockID`.
    static func settingVoiceMute(_ blockID: UUID, _ vi: Int, _ muted: Bool, in chain: [VideoEffect]) -> [VideoEffect] {
        mappingEntry(blockID, in: chain) { e in
            guard var r = e.rack else { return e }
            var m = ParallelVoices.paddedMutes(r.voiceMutes, count: r.voices.count)
            if m.indices.contains(vi) { m[vi] = muted }
            r.voiceMutes = m
            var n = e; n.rack = r; return n
        }
    }

    /// Blocks left with fewer than 2 branches folded back (a move can empty one); empty branches KEPT —
    /// `simplifyTree` of the sound, word for word.
    static func simplified(_ chain: [VideoEffect]) -> [VideoEffect] {
        chain.flatMap { e -> [VideoEffect] in
            guard var r = e.rack else { return [e] }
            r.wetDb = ParallelVoices.paddedGains(r.wetDb, count: r.voices.count)
            r.voiceMutes = ParallelVoices.paddedMutes(r.voiceMutes, count: r.voices.count)
            r.voices = r.voices.map(simplified)
            if r.voices.count < 2 { return r.voices.first ?? [] }
            var n = e; n.rack = r; return [n]
        }
    }
}
