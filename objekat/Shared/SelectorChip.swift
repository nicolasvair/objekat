import AppKit
import SwiftUI

// MARK: - The selector: one choice among several, said on a chip (I-SYS-43)
//
// THE selector of the app: every drop-down choice (a stem, an output, a latency, a mode of an effect…). The value on
// the left, the double chevron on the right. A click drops the menu with the current choice ticked, laid over the
// chip.
//
// WHY NOT `Menu` OR `Picker`. On macOS the borderless style of a `Menu` keeps only an image and a text of its
// label: the background and the colour drawn there never showed, and the chevron went to the LEFT. A `Picker`
// draws the system's own button. The chip is therefore drawn here, and the menu is an `NSMenu` built at the click.

/// One line of a selector's menu.
enum SelectorEntry {
    case choice(String, isOn: Bool, isEnabled: Bool = true, run: () -> Void)
    /// The name of the choices that follow, or a word that cannot be chosen.
    case header(String)
    case divider
}

struct SelectorChip: View {
    let title: String
    var icon: String? = nil
    /// What is chosen is not there: its name stays, greyed.
    var isDimmed = false
    var isEnabled = true
    /// Takes all the width it is given, instead of its text's.
    var fills = false
    var help = ""
    /// Smaller in a strip that has no room for the usual one.
    var height = SelectorChip.height
    /// Read at the click, so that the menu says what is true then.
    let entries: () -> [SelectorEntry]

    static let height: CGFloat = 20

    /// A `.disabled` set higher up greys the chip as well: the press surface is AppKit's and would not see it.
    @Environment(\.isEnabled) private var environmentEnabled
    private var isLive: Bool { isEnabled && environmentEnabled }

    var body: some View {
        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon).font(.system(size: 9)).foregroundStyle(.secondary)
            }
            Text(verbatim: title)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(isDimmed ? Color.secondary : Color.primary)
            if fills { Spacer(minLength: 0) }
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 7)
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.18)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.45)))
        .opacity(isLive ? 1 : 0.5)
        .accessibilityHidden(true)      // the press surface speaks for it
        .overlay(SelectorPressSurface(title: title, isEnabled: isLive, help: help, entries: entries))
    }
}

/// The surface that takes the press: the menu opens on the mouse DOWN, as every pop-up button's does, so that one can
/// press, slide to a line and let go.
private struct SelectorPressSurface: NSViewRepresentable {
    let title: String
    let isEnabled: Bool
    let help: String
    let entries: () -> [SelectorEntry]

    func makeNSView(context: Context) -> PressView { PressView() }

    func updateNSView(_ v: PressView, context: Context) {
        v.entries = entries
        v.isEnabled = isEnabled
        let tip: String? = help.isEmpty ? nil : help
        if v.toolTip != tip { v.toolTip = tip }
        v.setAccessibilityElement(true)
        v.setAccessibilityRole(.popUpButton)
        v.setAccessibilityEnabled(isEnabled)
        v.setAccessibilityValue(title)
        v.setAccessibilityHelp(help)
    }

    final class PressView: NSView {
        var entries: () -> [SelectorEntry] = { [] }
        var isEnabled = true

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { open() }
        override func accessibilityPerformPress() -> Bool { open(); return isEnabled }

        private func open() {
            guard isEnabled else { return }
            let menu = SelectorMenu.menu(entries())
            menu.minimumWidth = bounds.width
            let ticked = menu.items.first { $0.state == .on }
            // The ticked line comes over the chip; with none ticked, the menu hangs below it.
            menu.popUp(positioning: ticked, at: NSPoint(x: 0, y: ticked == nil ? -2 : bounds.height), in: self)
        }
    }
}

enum SelectorMenu {
    /// A line's action, kept alive by the line itself (`representedObject`: an item's target is weak).
    private final class Action: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }

    static func menu(_ entries: [SelectorEntry]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in entries {
            switch entry {
            case .divider:
                menu.addItem(.separator())
            case .header(let title):
                let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                it.isEnabled = false
                menu.addItem(it)
            case .choice(let title, let isOn, let isEnabled, let run):
                let action = Action(run)
                let it = NSMenuItem(title: title, action: #selector(Action.fire), keyEquivalent: "")
                it.target = action
                it.representedObject = action
                it.state = isOn ? .on : .off
                it.isEnabled = isEnabled
                menu.addItem(it)
            }
        }
        return menu
    }

    /// The stems, each with its keyboard number (1 = Main, 2 = the 2nd stem…).
    static func stems(_ list: [(id: UUID, name: String)], current: UUID?, choose: @escaping (UUID) -> Void) -> [SelectorEntry] {
        list.enumerated().map { i, stem in
            .choice((i < 9 ? "\(i + 1)  " : "") + stem.name, isOn: stem.id == current) { choose(stem.id) }
        }
    }
}
