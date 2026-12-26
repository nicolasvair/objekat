import AppKit
import SwiftUI
import Perception

/// The padlock beside the close button of every editor window (@see EditViewModel+EditorLocks): the same view in
/// the JUCE title bar of a native editor and in the AppKit one of a built-in or of an image effect.
struct EditorLockButton: View {
    let viewModel: EditViewModel
    let editor: UUID

    static let size = NSSize(width: 22, height: 18)

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        let locked = viewModel.isEditorLocked(editor)
        Button { viewModel.toggleEditorLock(editor) } label: {
            Image(systemName: locked ? "lock.fill" : "lock.open")
                .font(.system(size: 11))
                .foregroundColor(locked ? .accentColor : .secondary)
                .frame(width: Self.size.width, height: Self.size.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L(locked ? "editor.lock.on.help" : "editor.lock.off.help"))
    }

    /// For the JUCE title bar, which is dark whatever the app's appearance.
    static func hosted(viewModel: EditViewModel, editor: UUID) -> NSView {
        let view = NSHostingView(rootView: EditorTitleButtons(viewModel: viewModel, editor: editor)
            .environment(\.colorScheme, .dark))
        view.appearance = NSAppearance(named: .darkAqua)
        view.frame = NSRect(origin: .zero, size: EditorTitleButtons.size(viewModel, editor))
        return view
    }

    /// For a native title bar.
    static func accessory(viewModel: EditViewModel, editor: UUID) -> NSTitlebarAccessoryViewController {
        let controller = NSTitlebarAccessoryViewController()
        let view = NSHostingView(rootView: EditorTitleButtons(viewModel: viewModel, editor: editor))
        view.frame = NSRect(origin: .zero, size: EditorTitleButtons.size(viewModel, editor))
        controller.view = view
        controller.layoutAttribute = .leading
        return controller
    }
}

/// What stands beside the close button of an editor window (I-PLG-13): the padlock, then the plugin's on/off switch —
/// the card's own (`togglePluginEnabled`), instruments and FX link instances included. An ARA source or an image effect
/// has the padlock alone.
struct EditorTitleButtons: View {
    let viewModel: EditViewModel
    let editor: UUID

    static func size(_ viewModel: EditViewModel, _ editor: UUID) -> NSSize {
        let one = EditorLockButton.size
        return viewModel.editorSwitch(editor) == nil ? one : NSSize(width: one.width * 2, height: one.height)
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        HStack(spacing: 0) {
            EditorLockButton(viewModel: viewModel, editor: editor)
            if let on = viewModel.editorSwitch(editor) {
                Button { viewModel.flipEditorSwitch(editor) } label: {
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
