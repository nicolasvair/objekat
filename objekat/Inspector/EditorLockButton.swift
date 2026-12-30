import AppKit
import SwiftUI
import Perception

/// The padlock beside the close button of every editor window (@see EditViewModel+EditorLocks): the same view in
/// the JUCE title bar of a native editor and in the AppKit one of a built-in or of an image effect.
struct EditorLockButton: View {
    let chrome: any EditorChrome

    static let size = NSSize(width: 22, height: 18)

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        let locked = chrome.isLocked
        Button { chrome.act(.lock) } label: {
            Image(systemName: locked ? "lock.fill" : "lock.open")
                .font(.system(size: 11))
                .foregroundColor(locked ? .accentColor : .secondary)
                .frame(width: Self.size.width, height: Self.size.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L(locked ? "editor.lock.on.help" : "editor.lock.off.help"))
    }

    /// For a native title bar.
    static func accessory(viewModel: EditViewModel, editor: UUID) -> NSTitlebarAccessoryViewController {
        let controller = NSTitlebarAccessoryViewController()
        let buttons = EditorTitleButtons(chrome: LocalEditorChrome(viewModel, plugin: editor))
        let view = NSHostingView(rootView: buttons)
        view.frame = NSRect(origin: .zero, size: buttons.size)
        controller.view = view
        controller.layoutAttribute = .leading
        return controller
    }
}

/// What stands beside the close button of an editor window (I-PLG-13): the padlock, then the plugin's on/off switch —
/// the card's own (`togglePluginEnabled`), instruments and FX link instances included. An ARA source or an image effect
/// has the padlock alone.
struct EditorTitleButtons: View {
    let chrome: any EditorChrome

    var size: NSSize {
        let one = EditorLockButton.size
        return chrome.isOn == nil ? one : NSSize(width: one.width * 2, height: one.height)
    }

    static func hosted(_ chrome: any EditorChrome) -> NSView {
        let buttons = EditorTitleButtons(chrome: chrome)
        return buttons.inEditorWindow(size: buttons.size)
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        HStack(spacing: 0) {
            EditorLockButton(chrome: chrome)
            if let on = chrome.isOn {
                Button { chrome.act(.power) } label: {
                    Image(systemName: "power")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(on ? .accentColor : .secondary)
                        .frame(width: EditorLockButton.size.width, height: EditorLockButton.size.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("synoptic.bypass"))
            }
        }
    }
}

extension EditViewModel {
    /// Whether the plugin of an editor window is on; nil when it has no switch of its own.
    func editorSwitch(_ editor: UUID) -> Bool? {
        guard let t = presetTarget(editor), !t.plugin.isGainStage, find(id: t.hostID)?.araSource?.plugin.id != editor else { return nil }
        return t.plugin.isEnabled
    }

    func flipEditorSwitch(_ editor: UUID) {
        guard editorSwitch(editor) != nil, let t = presetTarget(editor) else { return }
        togglePluginEnabled(objectID: t.hostID, pluginID: editor)
    }
}
