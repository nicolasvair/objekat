import AppKit

// MARK: - The app's keys that have no menu entry (I-PRJ-01, I-APP-06)

/// The tabs' keys (⌃⇥, ⌃⇧⇥, ⌘1…⌘9) and the windows' (⌘H, ⌥⌘H, ⌘M). Their menu entries are gone, so a key
/// monitor of their own serves them, whatever window is in front and while text is being typed.
enum AppKeyShortcut: Equatable {
    case nextTab, previousTab
    /// 0-based.
    case goToTab(Int)
    case hide, hideOthers, minimize

    /// Digits and ⇥ by physical key code, whatever the layout; letters by what they type without modifiers
    /// (⌥ composes another character). `modifiers` are the HELD ones only (a keypad key also carries
    /// `.numericPad`, which the caller strips).
    static func read(keyCode: UInt16, character: String?, modifiers: NSEvent.ModifierFlags) -> AppKeyShortcut? {
        if keyCode == 48 {
            if modifiers == [.control] { return .nextTab }
            if modifiers == [.control, .shift] { return .previousTab }
            return nil
        }
        let letter = character?.lowercased()
        if modifiers == [.command, .option] { return letter == "h" ? .hideOthers : nil }
        guard modifiers == [.command] else { return nil }
        if letter == "h" { return .hide }
        if letter == "m" { return .minimize }
        let digits: [[UInt16]] = [[18, 83], [19, 84], [20, 85], [21, 86], [23, 87], [22, 88], [26, 89], [28, 91], [25, 92]]
        return digits.firstIndex { $0.contains(keyCode) }.map { .goToTab($0) }
    }

    @MainActor private static var monitor: Any?

    /// App-wide and for the whole life of the app. A key with nothing to do goes on its way.
    @MainActor
    static func install(_ workspace: @escaping @MainActor () -> Workspace?) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let consumed = MainActor.assumeIsolated { () -> Bool in
                let held = event.modifierFlags.intersection([.command, .shift, .option, .control])
                guard let key = read(keyCode: event.keyCode, character: event.charactersIgnoringModifiers,
                                     modifiers: held) else { return false }
                return perform(key, workspace: workspace())
            }
            return consumed ? nil : event
        }
    }

    @MainActor
    private static func perform(_ key: AppKeyShortcut, workspace: Workspace?) -> Bool {
        switch key {
        case .hide:       NSApp.hide(nil)
        case .hideOthers: NSApp.hideOtherApplications(nil)
        case .minimize:
            // A window that cannot be reduced is left alone (no beep).
            if let window = NSApp.keyWindow, window.styleMask.contains(.miniaturizable) { window.miniaturize(nil) }
        case .nextTab, .previousTab, .goToTab:
            guard NSApp.modalWindow == nil, let workspace else { return false }
            return select(key, in: workspace)
        }
        return true
    }

    /// With a single tab, or no tab of that rank, nothing is taken.
    @MainActor
    private static func select(_ key: AppKeyShortcut, in workspace: Workspace) -> Bool {
        let tabs = workspace.tabs
        guard tabs.count >= 2,
              let current = tabs.firstIndex(where: { $0.id == workspace.activeTabID }) else { return false }
        let target: Int
        switch key {
        case .nextTab:     target = (current + 1) % tabs.count
        case .previousTab: target = (current + tabs.count - 1) % tabs.count
        case .goToTab(let i):
            guard i < tabs.count else { return false }
            target = i
        case .hide, .hideOthers, .minimize: return false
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
