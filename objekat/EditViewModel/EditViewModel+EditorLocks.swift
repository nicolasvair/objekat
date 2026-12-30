import AppKit

/// LOCKED editor windows (session format 52): native, built-in, ARA and image effect alike. The rules are
/// pure (@see `EditorLockRules`); here is what they are applied to.
///
/// The lock belongs to the document, beside the plugins and not in them: a copy is not locked, and neither
/// the lock nor the place goes through the undo. Moving a locked window does not mark the project modified
/// (the place is written at the next save); locking and unlocking do.
extension EditViewModel {

    // MARK: - The lock

    func isEditorLocked(_ id: UUID) -> Bool { editorLocks[id] != nil }

    func unlockedEditorKeys(_ keys: [String]) -> [String] {
        EditorLockRules.concerned(keys, locked: Set(editorLocks.keys.map(\.uuidString)))
    }

    /// The padlock of an open window.
    func toggleEditorLock(_ id: UUID) {
        if isEditorLocked(id) {
            unlockEditor(id)
        } else if let frame = editorFrame(id) {
            lockEditor(id, topLeft: CGPoint(x: frame.minX, y: frame.maxY))
        }
    }

    func lockEditor(_ id: UUID, topLeft: CGPoint) {
        editorLocks[id] = EditorWindowLock(topLeft: topLeft, open: true)
        editorPlacedTopLefts[id] = nil
        isDirty = true
    }

    func unlockEditor(_ id: UUID) {
        guard editorLocks.removeValue(forKey: id) != nil else { return }
        lockedEditorsHeldOpen.remove(id)
        editorPlacedTopLefts[id] = nil
        isDirty = true
    }

    // MARK: - The windows

    func editorWindow(_ id: UUID) -> NSWindow? {
        builtInEditorWindows[id]?.window ?? engine?.pluginEditorNSWindow(id.uuidString)
            ?? VideoEffectEditorWindow.window(id)
    }

    /// The window of an isolated plugin is in another process: only its frame is known (@see EditorChrome).
    func editorFrame(_ id: UUID) -> CGRect? {
        if let window = editorWindow(id) { return window.frame }
        guard let away = engine?.isolatedEditorFrame(id.uuidString), !away.isEmpty else { return nil }
        return away
    }

    private func hasEditorWindow(_ id: UUID) -> Bool { editorWindow(id) != nil || engine?.isPluginEditorOpen(id.uuidString) == true }

    /// Every editor open, hidden by f + H or not.
    var openEditorIDs: [UUID] {
        Array(builtInEditorWindows.keys)
            + (engine?.openPluginEditorKeys() ?? []).compactMap { UUID(uuidString: $0) }
            + VideoEffectEditorWindow.openIDs
    }

    /// Where a locked window goes: its place, or the nearest screen when that one is gone (the place is kept).
    func lockedEditorOrigin(_ id: UUID, size: CGSize) -> CGPoint? {
        guard let lock = editorLocks[id] else { return nil }
        let areas = NSScreen.screens.map(\.visibleFrame)
        guard !areas.isEmpty else { return nil }
        let origin = EditorFramePlacement.origin(topLeft: lock.topLeft, size: size, visibleFrames: areas)
        editorPlacedTopLefts[id] = CGPoint(x: origin.x, y: origin.y + size.height)
        return origin
    }

    /// Where a native window goes as it appears: its own place, else the middle of the screen one clicked
    /// on; nil while a mosaic is about to lay it.
    func editorOrigin(_ id: UUID, size: CGSize) -> CGPoint? {
        if let own = rememberedEditorOrigin(pluginID: id, size: size) { return own }
        guard hasInterface, editorTiling?.pending.contains(id) != true else { return nil }
        return editorBirthOrigin(id, size: size)
    }

    // MARK: - The screen one clicked on

    /// The visible area of the screen holding the window the gesture was made in.
    static func clickedScreenArea() -> CGRect? {
        let screen = NSApp.currentEvent?.window?.screen ?? (NSApp.keyWindow ?? NSApp.mainWindow)?.screen
            ?? NSScreen.main
        return screen?.visibleFrame
    }

    func noteEditorBirthScreen(_ id: UUID) {
        guard hasInterface else { return }
        editorBirthAreas[id] = Self.clickedScreenArea()
    }

    func editorBirthOrigin(_ id: UUID, size: CGSize) -> CGPoint {
        guard let area = editorBirthAreas.removeValue(forKey: id) ?? Self.clickedScreenArea() else { return .zero }
        let taken = openEditorIDs.filter { $0 != id }.compactMap { editorFrame($0) }
        return EditorLockRules.birthOrigin(size: size, in: area, taken: taken)
    }

    // MARK: - The moves

    /// One observer for every kind of window: a locked one is followed, the others are left alone.
    func wireEditorLocks() {
        engine?.setPluginEditorLockViewProvider { [weak self] key in
            MainActor.assumeIsolated {
                guard let self, let id = UUID(uuidString: key) else { return nil }
                return EditorTitleButtons.hosted(LocalEditorChrome(self, plugin: id))
            }
        }
        guard hasInterface, editorMoveObservers.isEmpty else { return }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            editorMoveObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let window = note.object as? NSWindow else { return }
                    self.editorWindowDidMove(window)
                }
            })
        }
    }

    private func editorWindowDidMove(_ window: NSWindow) {
        guard !editorLocks.isEmpty,
              let id = editorLocks.keys.first(where: { editorWindow($0) === window }) else { return }
        lockedEditorDidMove(id, frame: window.frame,
                            byHand: NSEvent.pressedMouseButtons != 0 || NSApp.currentEvent?.type == .leftMouseUp)
    }

    func lockedEditorDidMove(_ id: UUID, frame: CGRect, byHand: Bool) {
        guard let stored = editorLocks[id]?.topLeft else { return }
        let moved = CGPoint(x: frame.minX, y: frame.maxY)
        guard EditorLockRules.acceptsMove(from: stored, to: moved, placed: editorPlacedTopLefts[id],
                                          byHand: byHand, screens: NSScreen.screens.map(\.frame)) else { return }
        editorPlacedTopLefts[id] = nil
        editorLocks[id] = EditorWindowLock(topLeft: moved, open: true)
    }

    // MARK: - The document

    /// What a document brings (nil: none). A window that was open counts as open until it is back.
    func setEditorLocks(_ locks: [String: EditorWindowLock]?) {
        editorLocks = Dictionary((locks ?? [:]).compactMap { k, v in UUID(uuidString: k).map { ($0, v) } },
                                 uniquingKeysWith: { a, _ in a })
        lockedEditorsHeldOpen = Set(editorLocks.filter { $0.value.open }.keys)
        lockedEditorsReopening = []
        editorPlacedTopLefts = [:]
    }

    func isLockedEditorOpen(_ id: UUID) -> Bool { lockedEditorsHeldOpen.contains(id) || hasEditorWindow(id) }

    /// What the file holds: the locks whose plugin still exists (one deleted keeps its lock in memory, for an undo).
    func editorLocksForDocument() -> [String: EditorWindowLock]? {
        guard !editorLocks.isEmpty else { return nil }
        let known = lockableEditors()
        var out: [String: EditorWindowLock] = [:]
        for (id, lock) in editorLocks where known[id] != nil {
            out[id.uuidString] = EditorWindowLock(topLeft: lock.topLeft, open: isLockedEditorOpen(id))
        }
        return out.isEmpty ? nil : out
    }

    /// The document is leaving the screen: its locked windows close, and come back with it.
    func holdOpenLockedEditors() {
        for id in editorLocks.keys where hasEditorWindow(id) { lockedEditorsHeldOpen.insert(id) }
    }

    enum LockableEditor {
        case plugin(host: UUID, ObjectPlugin)
        case ara(objectID: UUID)
        case image(objectID: UUID)

        var kind: String {
            switch self { case .plugin: return "plugin"; case .ara: return "ara"; case .image: return "image" }
        }
        var host: UUID {
            switch self { case .plugin(let h, _), .ara(let h), .image(let h): return h }
        }
    }

    /// Everything in the document that can have an editor window, by the id its window goes under.
    func lockableEditors() -> [UUID: LockableEditor] {
        var out: [UUID: LockableEditor] = [:]
        for ref in allPluginRefs() { out[ref.plugin.id] = .plugin(host: ref.objectID, ref.plugin) }
        for stem in stems {
            for p in Self.flattenLeaves(stem.plugins) { out[p.id] = .plugin(host: stem.id, p) }
        }
        for c in inputChains.audio.values {
            for p in Self.flattenLeaves(c.plugins) { out[p.id] = .plugin(host: c.hostID, p) }
        }
        for c in inputChains.midi.values {
            for p in Self.flattenLeaves(c.plugins) + (c.instrument.map { [$0] } ?? []) {
                out[p.id] = .plugin(host: c.hostID, p)
            }
        }
        func walk(_ objects: [SoundObject]) {
            for o in objects {
                if let source = o.araSource { out[source.plugin.id] = .ara(objectID: o.id) }
                for e in VideoEffect.leaves(o.videoEffects) { out[e.id] = .image(objectID: o.id) }
                if case .group(let children, _) = o.kind { walk(children) }
            }
        }
        walk(items)
        return out
    }

    // MARK: - Coming back with the project

    /// Reopens the locked editors that were open at the save (or when the tab was left), each at its place.
    /// A plugin whose instance is slow to come gets a few more tries; one that never comes (missing on this
    /// Mac) stays marked open in the document.
    func reopenLockedEditors(attempt: Int = 0) {
        guard hasInterface else { return }
        let wanted = lockedEditorsHeldOpen.filter { editorLocks[$0] != nil && !hasEditorWindow($0) }
        guard !wanted.isEmpty else { return }
        let known = lockableEditors()
        engine?.opensEditorsQuietly = true
        defer { engine?.opensEditorsQuietly = false }
        for id in wanted {
            guard let editor = known[id] else { continue }
            lockedEditorsReopening.insert(id)
            switch editor {
            case .plugin(let objectID, let plug):
                let host = chainHost(holding: id, on: objectID)
                holdInputHost(host, forEditorOf: id)
                if plug.isBuiltIn { openBuiltInPluginEditor(plug: plug) }
                else { openPluginEditor(objectID: host, pluginID: id) }
            case .ara(let objectID):
                openARAEditor(objectID: objectID)
            case .image(let objectID):
                VideoEffectEditorWindow.show(viewModel: self, objectID: objectID, effectID: id)
            }
        }
        guard attempt < 4 else { return }
        let token = projectLoadToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.projectLoadToken == token else { return }
            self.reopenLockedEditors(attempt: attempt + 1)
        }
    }

    /// An editor window is there: from now on the window itself says whether it is open.
    func lockedEditorDidAppear(_ id: UUID) {
        lockedEditorsHeldOpen.remove(id)
        // Reopened by the project, not by the hand: the keyboard stays with the timeline.
        if lockedEditorsReopening.remove(id) != nil { NSApp.mainWindow?.makeKey() }
    }
}
