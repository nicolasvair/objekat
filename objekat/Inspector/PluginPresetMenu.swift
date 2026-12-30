import AppKit
import SwiftUI
import Perception

/// The preset menu at the right of a plugin editor's title bar — the JUCE window of an AU / VST3
/// (@see OBJEngineCore `setPluginEditorTitleAccessoryProvider:`) and the NSWindow of a built-in
/// (@see BuiltInPluginEditorWindowController). Its label is the preset last laid or saved in this
/// session, with a "•" once a parameter moved since; its items are the type's OBJEKAT presets and what
/// one does with the library (@see EditorChrome) — kept minimal: neither the plugin's own programs (still reachable through the
/// command API) nor "set <preset> as default" (the current state as default covers it).
struct PluginPresetMenu: View {
    let chrome: any EditorChrome

    static let width: CGFloat = 200
    static let height: CGFloat = 20

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        let status = chrome.presetStatus
        Menu {
            menuContent(status)
        } label: {
            HStack(spacing: 3) {
                Image(compatSystemName: "slider.horizontal.below.square.and.square.filled", fallback: "slider.horizontal.3")
                Text(verbatim: label(status))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.system(size: 11))
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: Self.width, alignment: .trailing)
        .help(L("preset.menu.help"))
        .onHover { if $0 { chrome.act(.readPresets) } }
    }

    private func label(_ s: PluginPresetStatus?) -> String {
        guard let s else { return L("preset.menu.none") }
        return s.isModified ? s.name + " •" : s.name
    }

    @ViewBuilder
    private func menuContent(_ status: PluginPresetStatus?) -> some View {
        let list = chrome.presets
        if list.names.isEmpty {
            Text(L("preset.menu.empty"))
        }
        ForEach(list.names, id: \.self) { name in WithPerceptionTracking {
            let title = name == list.defaultName ? L("preset.menu.defaultTag", name) : name
            Button { chrome.act(.loadPreset(name)) } label: {
                if status?.name == name && status?.isFactory == false {
                    Label(title, systemImage: "checkmark")
                } else {
                    Text(verbatim: title)
                }
            }
        } }
        Divider()
        let current = (status?.isFactory == false) ? status?.name : nil
        if let current, list.names.contains(current) {
            Button(L("preset.menu.save", current)) { chrome.act(.savePreset(current)) }
        }
        Button(L("preset.menu.saveAs")) { chrome.act(.savePresetAs) }
        if let current, list.names.contains(current) {
            Button(L("preset.menu.delete", current)) { chrome.act(.deletePreset(current)) }
        }
        Divider()
        // One default per plugin type, the last chosen wins: a preset named above, or the state
        // the plugin has right now, with no name.
        Button(L("preset.menu.setCurrentDefault")) { chrome.act(.currentAsDefault) }
        if list.hasDefault {
            Button(L("preset.menu.restoreDefault")) { chrome.act(.restoreDefault) }
            Button(L("preset.menu.clearDefault")) { chrome.act(.clearDefault) }
        }
        Divider()
        Button(L("export.reveal")) { chrome.act(.revealPresets) }
    }

    // MARK: Hosting

    static func titleBarView(_ chrome: any EditorChrome) -> NSView {
        PluginPresetMenu(chrome: chrome).inEditorWindow(size: NSSize(width: width, height: height))
    }
}
