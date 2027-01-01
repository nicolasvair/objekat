import Foundation

// MARK: - Model ↔ engine chain audit (diagnostic, 2026-12-12) — @see Shared/ChainAudit.swift

extension EditViewModel {

    /// The model's chain of `host` as audit nodes: leaves by id, parallel blocks by branch, a bin's instances
    /// inlined (the engine unfolds a bin), send markers and channel picks left out.
    static func chainAuditNodes(_ plugins: [ObjectPlugin]) -> [ChainAuditNode] {
        plugins.flatMap { p -> [ChainAuditNode] in
            if p.isSendMarker || p.isChannelPick { return [] }
            if let rack = p.rack {
                return [.parallel(p.id.uuidString.uppercased(), rack.voices.map { chainAuditNodes($0) })]
            }
            if let block = p.fxBlock { return chainAuditNodes(block.plugins) }
            return [.leaf(p.id.uuidString.uppercased())]
        }
    }

    /// The differences between the model's chain of `host` and what the engine laid (empty = in step; nil =
    /// no chain or no engine to compare with).
    func chainAudit(host: UUID) -> [String]? {
        guard var plugins = chainPlugins(host),
              let raw = engine?.engineChain(forObjectID: engineHostKey(host).uuidString) as? [[String: Any]]
        else { return nil }
        // The engine's branches begin with their instruments, which the model holds aside (@see InstrumentBranches).
        if let object = find(id: host) {
            if let i = plugins.firstIndex(where: \.isInstrumentBlock), var rack = plugins[i].rack {
                for (v, instrument) in object.instrumentsByBranch.enumerated() where rack.voices.indices.contains(v) {
                    if let instrument { rack.voices[v].insert(instrument, at: 0) }
                }
                plugins[i].rack = rack
            } else {
                plugins = object.instruments + plugins
            }
        }
        // A plugin this machine has not got is in the model only, on purpose (M-PLG-12).
        let laid = absentPluginIDs.isEmpty ? plugins : Self.removingPlugins(absentPluginIDs, from: plugins)
        return ChainAudit.compare(model: Self.chainAuditNodes(laid), engine: ChainAudit.engineNodes(raw))
    }

    /// After a compile: a difference goes to the diagnostic journal (one line per difference, prefixed so a
    /// grep finds it). Only while the journal is on; never an alert — the model stays the authority.
    func journalChainAudit(host: UUID) {
        guard Diag.isEnabled, let diffs = chainAudit(host: host), !diffs.isEmpty else { return }
        let name = find(id: host)?.displayName ?? host.uuidString
        for d in diffs {
            Diag.log(.plug, "AUDIT chaîne « \(name) » \(Diag.short(host)) : \(d)")
            NSLog("[AUDIT] chain %@ : %@", host.uuidString, d)
        }
    }
}
