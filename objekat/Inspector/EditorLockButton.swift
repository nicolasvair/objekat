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
        let view = NSHostingView(rootView: EditorLockButton(viewModel: viewModel, editor: editor)
            .environment(\.colorScheme, .dark))
        view.appearance = NSAppearance(named: .darkAqua)
        view.frame = NSRect(origin: .zero, size: size)
        return view
    }

    /// For a native title bar.
    static func accessory(viewModel: EditViewModel, editor: UUID) -> NSTitlebarAccessoryViewController {
        let controller = NSTitlebarAccessoryViewController()
        let view = NSHostingView(rootView: EditorLockButton(viewModel: viewModel, editor: editor))
        view.frame = NSRect(origin: .zero, size: size)
        controller.view = view
        controller.layoutAttribute = .leading
        return controller
    }
}
