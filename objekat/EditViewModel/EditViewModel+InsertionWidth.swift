import Foundation

// MARK: - The channel width is DECIDED ONCE, when a plugin is inserted (M-LIE-08)
//
// An external plugin comes out of its catalogue entry in the width it likes best (a reverb: 1 -> 2, 2 -> 2…). It is put
// in STEREO (2 -> 2), whatever sound arrives, a mono one included: going mono is the hand's choice (the Channels menu).
// A plugin that REFUSES stereo keeps its own width: one that exists only in mono stays mono. A default preset that
// carries a width does not count: the width decided here wins.
//
// DECIDED ONCE: no continuous recalculation, no persistent "auto" flag, no format change. The width is the
// plugin's own `layout` (its state), saved and undone with it like any manual choice. Nothing already in a
// project moves.
//
// WHEN: an AudioUnit / VST3 instance loads asynchronously, and the engine refuses a width while the instance
// is not loaded. The decision therefore WAITS (a polling task on the main actor, 100 ms, 30 s at most; it
// gives up if the project is reloaded or the plugin goes) and is applied as soon as every instance of the
// group is there. It is part of the insertion's own undo step (no point of its own), and `Quiescence`
// reports it (`insertionWidthsPending`) so a script's `wait_idle` covers it.
//
// DURING PLAYBACK the change is applied at once, with a brief audio cut (the transport stops, the bus is
// changed, the transport resumes at the same position — @see OBJEngineCore), like the Channels menu's and the
// API's own doors since 27 November 2026. Only a RECORDING refuses it.

extension EditViewModel {

    /// Decides the width of the plugin just inserted as `pluginID` on host `host` (and of every instance
    /// linked to it). A built-in / in-house plugin, an instrument or an unknown key: nothing to do.
    func decideWidthAtInsertion(pluginID: UUID, host: UUID) {
        guard engine != nil, let plug = hostedPlugin(pluginID, of: host),
              !plug.isBuiltIn, !plug.isContainer, !isInstrument(pluginID, of: host)
        else { return }
        let token = projectLoadToken
        insertionWidthsPending += 1
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.insertionWidthsPending -= 1 }
            await self.settleInsertionWidth(pluginID: pluginID, host: host, token: token)
        }
    }

    /// The same for a plugin inserted in an FX link's bin: `definitionID` is the DEFINITION's id, every
    /// attached member's instance carries it as `linkGroupID`.
    func decideWidthAtInsertion(definitionID: UUID) {
        guard let anchor = allPluginRefs().first(where: { $0.plugin.linkGroupID == definitionID }) else { return }
        decideWidthAtInsertion(pluginID: anchor.plugin.id,
                               host: chainHost(holding: anchor.plugin.id, on: anchor.objectID))
    }

    // MARK: Waiting for the instances

    private enum InsertionReadiness { case ready, loading, notExternal }

    private func insertionReadiness(_ pluginID: UUID) -> InsertionReadiness {
        guard let d = engine?.pluginChannelInfo(pluginID.uuidString, probeVariants: false),
              (d["external"] as? NSNumber)?.boolValue == true
        else { return .notExternal }
        return (d["loaded"] as? NSNumber)?.boolValue == true ? .ready : .loading
    }

    private func settleInsertionWidth(pluginID: UUID, host: UUID, token: Int) async {
        for _ in 0..<300 {
            guard projectLoadToken == token, hostedPlugin(pluginID, of: host) != nil else { return }
            let members = [(plugin: pluginID, host: host)] + channelGroupPeers(of: pluginID, on: host)
            let states = members.map { insertionReadiness($0.plugin) }
            // Not an external plugin (a built-in, a service plugin): nothing to negotiate.
            if states.first == .notExternal { return }
            if states.allSatisfy({ $0 == .ready || $0 == .notExternal }) {
                applyInsertionWidth(pluginID: pluginID, host: host)
                return
            }
            try? await Task.compatSleep(.milliseconds(100))
        }
        NSLog("[WIDTH] plugin %@ never finished loading: its width is left as it is", pluginID.uuidString)
    }

    // MARK: Deciding

    private func applyInsertionWidth(pluginID: UUID, host: UUID) {
        let outcome = setChannelVariant(.stereo, pluginID: pluginID, host: host, recordUndo: false)
        Diag.log(.plug, "largeur à l'insertion : stéréo plugin=\(Diag.short(pluginID)) → \(outcome)")
    }
}
