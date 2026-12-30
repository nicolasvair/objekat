import Foundation

/// The latency said on hovering a plugin's card (I-PLG-21), an input or a stem (I-AUD-13): the plugins', the buffer they are
/// computed at, their sum. In samples.
struct LatencyTip: Equatable {
    struct Row: Equatable {
        var name: String
        /// nil = the plugin is not there (missing, still opening).
        var samples: Int?
        /// Switched off, or in a bin that is: it takes no part in the sound.
        var isOff = false
    }
    /// Empty = the plugins are said as one figure.
    var rows: [Row] = []
    /// What the rows add up to in the chain: the longest path, since parallel branches are aligned on the slowest.
    var plugins: Int
    /// 0 = no card.
    var buffer: Int
    /// The buffer is the card's own, the smallest there is.
    var isMin: Bool
    var sampleRate: Double

    var total: Int { plugins + buffer }

    var text: String {
        func size(_ n: Int) -> String { AudioMenuModel.formatBuffer(n, sampleRate: sampleRate) }
        func value(_ r: Row) -> String { r.isOff ? L("latency.tip.off") : r.samples.map(size) ?? "—" }
        var lines = rows.map { rows.count == 1 ? L("latency.tip.plugin", value($0)) : L("latency.tip.row", $0.name, value($0)) }
        if rows.isEmpty { lines = [L("latency.tip.plugins", size(plugins))] }
        lines.append(L("latency.tip.buffer", buffer <= 0 ? L("audio.menu.noDevice") : isMin ? L("latency.min", size(buffer)) : size(buffer)))
        lines.append(L("latency.tip.total", size(total)))
        return lines.joined(separator: "\n")
    }
}

extension EditViewModel {
    /// The card `pluginID` of `hostID`'s signal view, or the whole selection when it is part of it. nil = no such plugin.
    /// `hostID` may be the sender of the send that carries it.
    func pluginLatencyTip(_ pluginID: UUID, host hostID: UUID) -> LatencyTip? {
        let host = chainHost(holding: pluginID, on: hostID)
        guard let hovered = hostedPlugin(pluginID, of: host), !hovered.isGainStage else { return nil }
        let isSelected = selectedPluginHostID == host && !selectionIsImage && selectedPluginIDs.contains(pluginID)
        let shown = isSelected ? orderedSelectedPlugins().filter { !$0.isGainStage } : [hovered]

        let offBins = offFXLinkIDs
        func isOff(_ b: FXLinkBlock) -> Bool { b.isDetached ? b.local?.isEnabled == false : offBins.contains(b.linkID) }
        func latency(_ p: ObjectPlugin) -> Int? { engine?.pluginLatency(p.id.uuidString).flatMap { $0.intValue } }

        let ids = Set(shown.map(\.id))
        var live = Set<UUID>()
        func longest(_ series: [ObjectPlugin]) -> Int {
            series.reduce(0) { sum, p in
                if let b = p.fxBlock, isOff(b) { return sum }
                if p.isContainer { return sum + (p.childSeries.map(longest).max() ?? 0) }
                guard ids.contains(p.id), p.isEnabled else { return sum }
                live.insert(p.id)
                return sum + (latency(p) ?? 0)
            }
        }
        var plugins = longest(chainPlugins(host) ?? [])
        // An instrument is not in the chain: it stands before it, and is hovered alone.
        if hovered.isEnabled, !leafPlugins(objectID: host).contains(where: { $0.id == pluginID }) { plugins = longest([hovered]) }

        return latencyTip(rows: shown.map { .init(name: $0.name, samples: latency($0), isOff: !live.contains($0.id)) },
                          plugins: plugins, chosen: chosenLatency(ofChain: host))
    }

    /// An input: what it crosses to the card, its chain, its group's and the Main's. nil = nothing can be heard of it.
    func inputLatencyTip(_ delay: MonitorDelay?) -> LatencyTip? {
        delay.map { latencyTip(plugins: $0.plugins, chosen: listeningLatency) }
    }

    /// A stem: its chain, and the Main's when it goes there.
    func stemLatencyTip(_ stemID: UUID) -> LatencyTip? {
        guard let plugins = engine?.pathLatency(ofStem: stemID == mainStemID ? nil : stemID.uuidString)?.intValue else { return nil }
        return latencyTip(plugins: plugins, chosen: chosenLatency(ofChain: stemID))
    }

    private func latencyTip(rows: [LatencyTip.Row] = [], plugins: Int, chosen: Int) -> LatencyTip {
        let card = AudioDeviceStatus.shared.snapshot
        let buffer = LatencyChoice.played(chosen, card: card.bufferSize)
        return LatencyTip(rows: rows, plugins: plugins, buffer: card.bufferSize > 0 ? buffer : 0, isMin: buffer == card.bufferSize,
                          sampleRate: card.sampleRate)
    }

    /// What is heard live is computed at (M-AUD-10).
    private var listeningLatency: Int {
        let other = AudioLockKeeper.shared.other
        return other.complexLatency ? other.inputLatency : LatencyChoice.min
    }

    /// The latency a chain is computed at (S-AUD-07): the inputs' for what is heard live, else that of the bus it leaves by.
    private func chosenLatency(ofChain host: UUID) -> Int {
        let owner = chainOwnerObjectID(host)
        let heard = (engine?.monitoredGroupsLive() ?? []).compactMap { UUID(uuidString: $0) }
        if isInputHost(owner) || heard.contains(where: { g in g == owner || ancestorChain(of: g).contains { $0.id == owner } }) {
            return listeningLatency
        }
        guard AudioLockKeeper.shared.other.complexLatency else { return LatencyChoice.usual }
        // A child carries no stem of its own: its outermost group does.
        let bus = stems.first { $0.id == owner } ?? stem(for: ancestorChain(of: owner).last?.id ?? owner)
        let leaves = bus.flatMap { hasOwnLatency($0) ? $0 : nil } ?? stems.first { $0.id == mainStemID }
        return leaves?.latency ?? LatencyChoice.usual
    }
}
