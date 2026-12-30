import AppKit

/// The plugins that live in another process (S-PLG-10…), seen from the project. Which ones is the audio menu's « Other »
/// category (@see AudioLocks.Other); the engine does the rest (RustEngine/OBJRustIsolated.h).
extension EditViewModel {
    /// The kinds of plugins the menu offers: the project's, and those already chosen.
    var isolatablePluginKinds: [AudioMenuPluginKind] {
        let plugins = allPluginRefs().map(\.plugin) + stems.flatMap { Self.pluginLeaves($0.plugins) }
            + inputChains.audio.values.flatMap { Self.pluginLeaves($0.plugins) }
            + inputChains.midi.values.flatMap { Self.pluginLeaves($0.plugins) + ($0.instrument.map { [$0] } ?? []) }
        var seen = Set<String>(), kinds: [(id: String, name: String, format: String)] = []
        for p in plugins where !p.isBuiltIn && seen.insert(p.identifier).inserted { kinds.append((p.identifier, p.name, p.formatName)) }
        for id in AudioLockKeeper.shared.other.isolated where seen.insert(id).inserted {
            let known = availablePlugins.first { $0.identifier == id }
            kinds.append((id, known?.name ?? id, known?.formatName ?? ""))
        }
        let twins = Dictionary(grouping: kinds, by: \.name).filter { $0.value.count > 1 }
        return kinds.map { AudioMenuPluginKind(identifier: $0.id, name: twins[$0.name] == nil ? $0.name : "\($0.name) (\($0.format))") }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The line of a card's menu; nil = none: another mode, or a plugin that is never isolated.
    func pluginIsolationMenu(_ pluginID: UUID, host: UUID) -> PluginIsolationMenu? {
        let other = AudioLockKeeper.shared.other
        guard other.isolation == .chosen, let p = hostedPlugin(pluginID, of: host), !p.isBuiltIn else { return nil }
        return PluginIsolationMenu(name: p.name, isOn: other.isolated.contains(p.identifier),
                                   refusal: audioCardLock ?? (audioLocks.holds(.other) ? L("audio.lock.row") : nil))
    }

    func togglePluginIsolationFromHand(_ pluginID: UUID, host: UUID) {
        guard let menu = pluginIsolationMenu(pluginID, host: host), let p = hostedPlugin(pluginID, of: host) else { return }
        if let why = menu.refusal { refuse(why); return }
        var next = AudioLockKeeper.shared.other
        next.toggleIsolated(p.identifier)
        AudioLockKeeper.shared.chooseOther(next, remember: true)
    }

    /// Why an isolated plugin is off, nil when it is not. It is no missing plugin: opening its window turns it on again.
    func isolatedPluginOff(_ pluginID: UUID) -> String? {
        switch engine?.pluginLoadError(pluginID.uuidString) {
        case "!stopped": return L("plugins.isolated.stopped")
        case "!crashes": return L("plugins.isolated.crashes")
        default: return nil
        }
    }

    func wirePluginIsolation() {
        engine?.onPluginNotAnswering = { [weak self] request, name in
            // Out of the engine's own turn: an alert there would hold the main queue.
            RunLoop.main.perform { MainActor.assumeIsolated { self?.pluginNotAnswering(request, name: name) } }
        }
        engine?.onIsolatedEditorOpens = { [weak self] key in
            MainActor.assumeIsolated {
                guard let self, let id = UUID(uuidString: key), let host = self.nativeEditorHosts[id] else { return nil }
                self.editorChromeRelays[id]?.stop()
                let relay = EditorChromeRelay(viewModel: self, plugin: id, host: host) { [weak self] state in
                    self?.engine?.isolatedEditor(key, shows: state)
                }
                self.editorChromeRelays[id] = relay
                return relay.start()
            }
        }
        engine?.onIsolatedEditorSaid = { [weak self] key, action in
            // Same reason: a preset's name is asked in an alert.
            RunLoop.main.perform { MainActor.assumeIsolated { UUID(uuidString: key).flatMap { self?.editorChromeRelays[$0] }?.heard(action) } }
        }
        engine?.onIsolatedEditorMoved = { [weak self] key, frame, byHand in
            MainActor.assumeIsolated { if let id = UUID(uuidString: key) { self?.lockedEditorDidMove(id, frame: frame, byHand: byHand) } }
        }
    }

    /// Told a turn late: the window may have been opened again since.
    func isolatedEditorDidClose(_ id: UUID) {
        guard engine?.isPluginEditorOpen(id.uuidString) != true else { return }
        editorChromeRelays.removeValue(forKey: id)?.stop()
    }

    /// Asked again a minute after « wait ». Without a window, a script answers (`plugin.isolation`, `stop`).
    private func pluginNotAnswering(_ request: Int, name: String) {
        Diag.log(.audio, "plugin isolé sans réponse : \(name)")
        guard hasInterface, !isAskingAboutPlugin else { return }
        isAskingAboutPlugin = true
        defer { isAskingAboutPlugin = false }
        if !confirm(L("plugins.isolated.stuck.title", name), L("plugins.isolated.stuck.info"),
                    yes: L("plugins.isolated.stuck.wait"), no: L("plugins.isolated.stuck.stop")) {
            engine?.stopPluginNotAnswering(request)
        }
    }
}
