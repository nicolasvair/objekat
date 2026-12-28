import AppKit

// MARK: - A setting made in a plugin's window is a step of its own (M-EDI-30)
//
// The rule of what counts as a gesture is `Shared/PluginHand.swift`'s. Here: the window under watch, the state it had, and
// the step.
//
// THE STATE OF BEFORE. When the plugin says it has changed, it is too late to read what it was. So each open window keeps a
// REFERENCE — the state of its plugin, and of the plugins linked to it — read when it opens, after each step, and after
// anything else that may have moved it (`stale`). The point pushed is the live state with that reference in place of the
// states: undoing it is the undo of any plugin state (@see EditViewModel.adoptingPluginStates), the instances stay.
//
// THE ORDER. A gesture of the model, an undo, a save or a change of tab first makes the step that is due
// (`settlePluginHands`): the knob turned an instant before ⌘Z is what ⌘Z takes back.
//
// What the plugin does not announce is not seen: that change goes with the next step, as before.

extension EditViewModel {

    struct PluginHandWatch {
        var hand = PluginHand()
        var reference: [UUID: String] = [:]
        var stale = true
        var isAsked = false
    }

    private var handClock: Double { ProcessInfo.processInfo.systemUptime }

    // MARK: The windows

    func beginPluginHandWatch(_ plugin: UUID) {
        if pluginHands[plugin] == nil { pluginHands[plugin] = PluginHandWatch() }
        installPluginHandMonitor()
        askPluginHand(plugin, in: PluginHand.rest)
    }

    func endPluginHandWatch(_ plugin: UUID) {
        guard pluginHands[plugin] != nil else { return }
        settlePluginHands()
        dropPluginHands([plugin])
    }

    /// The windows go with their document.
    func dropPluginHands(_ ids: [UUID]? = nil) {
        for id in ids ?? Array(pluginHands.keys) { pluginHands[id] = nil }
        if let last = lastPluginHand, pluginHands[last] == nil { lastPluginHand = nil }
        if pluginHands.isEmpty, let monitor = pluginHandMonitor {
            NSEvent.removeMonitor(monitor)
            pluginHandMonitor = nil
        }
    }

    /// Clicks and keys in a plugin's window, seen before the window has them. A window of the plugin's own that is not its
    /// editor (its menus, its browser) speaks for the last editor touched.
    private func installPluginHandMonitor() {
        guard pluginHandMonitor == nil, hasInterface else { return }
        pluginHandMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            guard let self, let window = event.window else { return event }
            if let own = self.pluginHands.keys.first(where: { self.editorWindow($0) === window }) {
                self.lastPluginHand = own
                self.pluginHandSeen(own)
            } else if let last = self.lastPluginHand, window !== NSApp.mainWindow {
                self.pluginHandSeen(last)
            }
            return event
        }
    }

    // MARK: What the plugin says

    /// A hand is in this plugin's window.
    func pluginHandSeen(_ plugin: UUID) {
        guard pluginHands[plugin] != nil else { return }
        refreshPluginHandIfStale(plugin)
        pluginHands[plugin]?.hand.seen(at: handClock)
    }

    /// From the engine (@see OBJEngineCore `onPluginHand`), on the main thread, `begin` before any value has moved.
    func pluginHandSaid(_ plugin: UUID, _ event: PluginHandEvent, parameter: Int) {
        guard pluginHands[plugin] != nil else { return }
        switch event {
        case .begin:
            if pluginHands[plugin]!.hand.begins(parameter, at: handClock) { makePluginStep(plugin) }
            refreshPluginHandIfStale(plugin)
            return
        case .end:   pluginHands[plugin]!.hand.ends(at: handClock)
        case .value, .state: pluginHands[plugin]!.hand.moves(at: handClock)
        }
        askPluginHand(plugin, in: PluginHand.rest)
    }

    enum PluginHandEvent: Int { case begin, end, value, state }

    /// One question on its way per window, whatever the number of values.
    private func askPluginHand(_ plugin: UUID, in delay: Double) {
        guard pluginHands[plugin]?.isAsked == false else { return }
        pluginHands[plugin]?.isAsked = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.pluginHands[plugin] != nil else { return }
            self.pluginHands[plugin]!.isAsked = false
            switch self.pluginHands[plugin]!.hand.check(at: self.handClock, held: self.hasInterface && NSEvent.pressedMouseButtons != 0) {
            case .quiet:         self.refreshPluginHandIfStale(plugin)
            case .wait(let t):   self.askPluginHand(plugin, in: t)
            case .refresh:       self.referPluginHand(plugin)
            case .step:          self.makePluginStep(plugin)
            }
        }
    }

    // MARK: The step

    /// The steps that are due, made at once. Called before anything that takes a point, gives one back or writes the file.
    func settlePluginHands() {
        guard !pluginHands.isEmpty, undoTransactionDepth == 0 else { return }
        for id in Array(pluginHands.keys) where pluginHands[id]!.hand.changed && pluginHands[id]!.hand.byHand {
            makePluginStep(id)
        }
    }

    /// Something else is about to move the plugins: every reference is read again, once it is over.
    func pluginHandsAreStale() {
        for id in Array(pluginHands.keys) {
            pluginHands[id]!.hand.settled()
            pluginHands[id]!.stale = true
            askPluginHand(id, in: PluginHand.rest)
        }
    }

    /// The same for one plugin, set from elsewhere (a controller, the command API).
    func pluginHandIsStale(_ plugin: UUID) {
        guard pluginHands[plugin] != nil else { return }
        pluginHands[plugin]!.stale = true
        askPluginHand(plugin, in: PluginHand.rest)
    }

    private func refreshPluginHandIfStale(_ plugin: UUID) {
        if pluginHands[plugin]?.stale == true, pluginHands[plugin]?.hand.changed == false { referPluginHand(plugin) }
    }

    /// The state it has now is the reference.
    private func referPluginHand(_ plugin: UUID) {
        guard let watch = pluginHands[plugin] else { return }
        pluginHands[plugin]!.reference = watch.hand.changed ? movedPluginHandStates(plugin, was: watch.reference[plugin])
                                                            : pluginHandStates(plugin)
        pluginHands[plugin]!.stale = false
        pluginHands[plugin]?.hand.settled()
    }

    /// The same once a value has moved. A state that does not say so belongs to a plugin nothing plays, which has not heard the
    /// value yet (@see objhand::hear): it is told, and read again. The head stopped, it is told in any case: of a gesture that
    /// moves several values (a band of an equaliser laid with one drag) the state may hold the first ones only.
    private func movedPluginHandStates(_ plugin: UUID, was: String?) -> [UUID: String] {
        let now = pluginHandStates(plugin)
        guard let was, let engine, now[plugin] == was || !engine.isCurrentlyPlaying(),
              engine.hearPluginValues(plugin.uuidString) else { return now }
        for id in now.keys where id != plugin { engine.hearPluginValues(id.uuidString) }
        engine.flushLinkedStateSync()
        return pluginHandStates(plugin)
    }

    /// The plugin and, on an attached bin, every instance of the same definition.
    private func pluginHandStates(_ plugin: UUID) -> [UUID: String] {
        guard let engine, !absentPluginIDs.contains(plugin) else { return [:] }
        var ids: Set<UUID> = [plugin]
        let all = allPluginRefs().map(\.plugin) + stems.flatMap { Self.flattenLeaves($0.plugins) }
            + inputChains.allPlugins
        if let group = all.first(where: { $0.id == plugin })?.linkGroupID {
            for p in all where p.linkGroupID == group { ids.insert(p.id) }
        }
        var out: [UUID: String] = [:]
        for id in ids {
            if let xml = engine.getPluginStateXML(id.uuidString), !xml.isEmpty { out[id] = xml }
        }
        return out
    }

    private func makePluginStep(_ plugin: UUID) {
        guard let watch = pluginHands[plugin], undoTransactionDepth == 0 else { return }
        defer {
            // The others of its link have followed it.
            for id in Array(pluginHands.keys) where id != plugin { pluginHands[id]!.stale = true; askPluginHand(id, in: PluginHand.rest) }
        }
        guard let was = watch.reference[plugin], !watch.stale else { return referPluginHand(plugin) }
        engine?.flushLinkedStateSync()
        let now = movedPluginHandStates(plugin, was: was)
        guard let after = now[plugin], after != was else { return referPluginHand(plugin) }

        // An instance that joined the link since the reference: it had the same settings.
        var before = watch.reference
        for id in now.keys where before[id] == nil { before[id] = Self.pluginState(was, worn: now[id]!) }
        refreshARAModelArchives()
        var point = currentSnapshot()
        point.items = point.items.map { Self.layingStates(before, on: $0) }
        point.stems = point.stems?.map { stem in
            var s = stem; s.plugins = Self.layingStates(before, in: stem.plugins); return s
        }
        if var chains = point.inputChains {
            for key in chains.audio.keys { chains.audio[key]!.plugins = Self.layingStates(before, in: chains.audio[key]!.plugins) }
            for key in chains.midi.keys {
                chains.midi[key]!.plugins = Self.layingStates(before, in: chains.midi[key]!.plugins)
                chains.midi[key]!.instrument = chains.midi[key]!.instrument.map { Self.layingStates(before, in: [$0])[0] }
            }
            point.inputChains = chains
        }
        Diag.log(.edit, "réglage dans la fenêtre du plugin \(Diag.short(plugin))")
        pushUndoPoint(point)
        pluginHands[plugin]?.reference = now
        pluginHands[plugin]?.hand.settled()
    }

    /// `state` as `other` would write it: the settings of the one, the identity of the other.
    static func pluginState(_ state: String, worn other: String) -> String {
        func id(_ s: String) -> Range<String.Index>? {
            guard let end = s.firstIndex(of: ">") ?? s.indices.last,
                  let r = s.range(of: " id=\"[^\"]*\"", options: .regularExpression, range: s.startIndex..<end) else { return nil }
            return r
        }
        guard let mine = id(state), let its = id(other) else { return state }
        return state.replacingCharacters(in: mine, with: other[its])
    }

    static func layingStates(_ states: [UUID: String], in plugins: [ObjectPlugin]) -> [ObjectPlugin] {
        ObjectPlugin.mappingAllEntries(plugins) { p in
            guard let xml = states[p.id], !p.isContainer else { return p }
            var q = p; q.stateXML = xml; return q
        }
    }

    static func layingStates(_ states: [UUID: String], on object: SoundObject) -> SoundObject {
        var o = object
        o.plugins = layingStates(states, in: o.plugins)
        o.instruments = layingStates(states, in: o.instruments)
        for i in o.sends.indices { o.sends[i].plugins = layingStates(states, in: o.sends[i].plugins) }
        if case .group(let children, let isExpanded) = o.kind {
            o.kind = .group(children: children.map { layingStates(states, on: $0) }, isExpanded: isExpanded)
        }
        return o
    }
}
