import AppKit
import SwiftUI

/// A standalone window for the editor of a built-in plugin (EQ, Reverb, Compressor…).
/// The counterpart of `OBJPluginEditorWindow` on the JUCE side (@see OBJEngineShared.mm) for
/// external plugins: here the UI is 100% SwiftUI, so a real NSWindow rather than a sheet. A
/// standard native title bar (the attempt at a custom tinted bar ran into liberties AppKit takes
/// with the safe area of a hand-planted NSHostingView — abandoned), plus a thin border taking the
/// plugin's identity colour around the content.
final class BuiltInPluginEditorWindowController: NSWindowController, NSWindowDelegate {
    private let onClose: () -> Void

    init(plug: ObjectPlugin, viewModel: EditViewModel, onClose: @escaping () -> Void) {
        self.onClose = onClose

        let chrome = LocalEditorChrome(viewModel, plugin: plug.id)
        let content = VStack(spacing: 0) {
            BuiltInPluginEditorView(viewModel: viewModel, plug: plug)
            PluginExpertBar(chrome: chrome)
        }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(plug.color, lineWidth: 2)
            )

        // A fixed size rather than hosting.fittingSize: at that instant the SwiftUI view has not
        // laid out yet (onAppear, which loads the params, has not happened) — measuring it now
        // captures the empty state and squashes the real content once it is loaded.
        let initialFrame = NSRect(x: 0, y: 0, width: 344, height: 480)
        let hosting = NSHostingView(rootView: content)
        hosting.frame = initialFrame

        let window = NSWindow(
            contentRect: initialFrame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = plug.name
        window.contentView = hosting
        window.isReleasedWhenClosed = false
        window.setContentSize(initialFrame.size)
        window.contentMinSize = NSSize(width: 300, height: 200)

        // The preset menu, at the right of the native title bar (the JUCE window lays the same one).
        let presets = NSTitlebarAccessoryViewController()
        let menu = NSHostingView(rootView: PluginPresetMenu(chrome: chrome)
            .padding(.trailing, 8))
        menu.frame = NSRect(x: 0, y: 0, width: PluginPresetMenu.width + 8, height: 28)
        presets.view = menu
        presets.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(presets)
        // The padlock, beside the close button (the JUCE window lays the same one).
        window.addTitlebarAccessoryViewController(EditorLockButton.accessory(viewModel: viewModel, editor: plug.id))

        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }
}
