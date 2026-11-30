import AppKit
import SwiftUI

// MARK: - The « MIDI mapping » window (docs/plan_midi_mapping.md, 1.1 / 2.12 — increment 6)
//
// A window of its own, opened ONLY from the Window menu (no shortcut): the project window stays where it is, one maps by
// touching a setting there and moving a controller, and reads here what exists.
//
//  - A real `NSWindow` (not a panel): it must not float over the project nor hide when the app is in the background.
//    It is a subclass of its own (`MidiMappingNSWindow`) so that the timeline's app-wide key / scroll monitors can leave
//    what is meant for the list of mappings alone (@see `TimelineKeyHandler`).
//  - Opening goes through ONE function, `show`, guarded by the same condition as `hasInterface`: `--headless` NEVER creates
//    a window (the tests run without one).
//  - A FRESH hosting view per opening, dropped when the window closes: a hidden window keeps no timer and no observation
//    running behind the project's back. Closing also leaves mapping mode (a controller must not stay « captured » by a
//    window nobody sees).
//  - The click that comes BACK from this window to the project one is given by `FirstClickThrough` (a non-panel window).

/// The window itself. Nothing in it: it is a type to be recognised by.
final class MidiMappingNSWindow: NSWindow {}

@MainActor
final class MidiMappingWindow: NSObject, NSWindowDelegate {
    static let shared = MidiMappingWindow()
    private static let autosaveName = "ObjekatMidiMappingWindow"

    private var window: MidiMappingNSWindow?
    private weak var viewModel: EditViewModel?

    var isVisible: Bool { window?.isVisible ?? false }

    /// Brings the window to the front (opening it if needed). False — and nothing created — when there is no interface.
    @discardableResult
    func show(_ vm: EditViewModel) -> Bool {
        guard !LaunchArguments.process.headless else { return false }   // = EditViewModel.hasInterface
        viewModel = vm
        let w = window ?? makeWindow()
        window = w
        if !w.isVisible || w.contentView == nil {
            w.contentView = NSHostingView(rootView: MidiMappingView(viewModel: vm))
        }
        w.makeKeyAndOrderFront(nil)
        return true
    }

    func close() {
        window?.close()
    }

    private func makeWindow() -> MidiMappingNSWindow {
        let frame = NSRect(x: 0, y: 0, width: 780, height: 560)
        let w = MidiMappingNSWindow(contentRect: frame,
                                    styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                    backing: .buffered, defer: false)
        w.title = L("mapping.window.title")
        w.isReleasedWhenClosed = false
        w.contentMinSize = NSSize(width: 560, height: 360)
        w.delegate = self
        if !w.setFrameUsingName(Self.autosaveName) {
            if let main = NSApp.windows.first(where: { $0.styleMask.contains(.titled) && !($0 is MidiMappingNSWindow) && $0.isVisible }) {
                w.setFrameOrigin(NSPoint(x: main.frame.minX + 40, y: max(main.frame.maxY - frame.height - 60, 40)))
            } else {
                w.center()
            }
        }
        w.setFrameAutosaveName(Self.autosaveName)
        return w
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        viewModel?.stopControlLearning()
        KeyboardClaim.shared.release(.mappingList)
        window?.contentView = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        KeyboardClaim.shared.release(.mappingList)
    }
}
