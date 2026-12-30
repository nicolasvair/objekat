import AppKit

// MARK: - The tabs' keys (I-PRJ-01)

/// ⌃⇥, ⌃⇧⇥ and ⌘1…⌘9. They have no menu entry: the Window menu only holds the app's own windows, so a
/// key monitor of its own serves them, whatever window is in front.
enum TabShortcut: Equatable {
    case next, previous
    /// 0-based.
    case go(Int)

    /// By physical key code: the digit row and the keypad, whatever the layout. `modifiers` are the HELD
    /// ones only (an arrow or keypad key also carries `.numericPad`, which the caller strips).
    static func read(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> TabShortcut? {
        if keyCode == 48 {
            if modifiers == [.control] { return .next }
            if modifiers == [.control, .shift] { return .previous }
            return nil
        }
        guard modifiers == [.command] else { return nil }
        let digits: [[UInt16]] = [[18, 83], [19, 84], [20, 85], [21, 86], [23, 87], [22, 88], [26, 89], [28, 91], [25, 92]]
        return digits.firstIndex { $0.contains(keyCode) }.map { .go($0) }
    }

    @MainActor private static var monitor: Any?

    /// App-wide and for the whole life of the app. With a single tab, or no tab of that rank, the key goes on
    /// its way.
    @MainActor
    static func install(_ workspace: @escaping @MainActor () -> Workspace?) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let consumed = MainActor.assumeIsolated { () -> Bool in
                let held = event.modifierFlags.intersection([.command, .shift, .option, .control])
                guard let key = read(keyCode: event.keyCode, modifiers: held),
                      NSApp.modalWindow == nil, let workspace = workspace() else { return false }
                return perform(key, in: workspace)
            }
            return consumed ? nil : event
        }
    }

    @MainActor
    private static func perform(_ key: TabShortcut, in workspace: Workspace) -> Bool {
        let tabs = workspace.tabs
        guard tabs.count >= 2,
              let current = tabs.firstIndex(where: { $0.id == workspace.activeTabID }) else { return false }
        let target: Int
        switch key {
        case .next:     target = (current + 1) % tabs.count
        case .previous: target = (current + tabs.count - 1) % tabs.count
        case .go(let i):
            guard i < tabs.count else { return false }
            target = i
        }
        let id = tabs[target].id
        Task {
            if case .failure(.blocked(let reasonKey)) = await workspace.select(id) {
                workspace.session.viewModel.refuse(L(reasonKey), title: L("tabs.switch.refused.title"))
            }
        }
        return true
    }
}
