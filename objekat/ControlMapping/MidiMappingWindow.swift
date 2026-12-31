import AppKit
import SwiftUI

// MARK: - The « MIDI mapping » window (docs/plan_midi_mapping.md, 1.1 / 2.12 — increment 6)
//
// Opened ONLY from the Window menu (no shortcut). By default the list is a PANEL at the bottom of the timeline
// (`ControlLearn.panelOpen`, drawn by ContentView); an icon detaches it into the window below, another one puts it back. Which
// of the two is remembered by the app (`ObjekatPreferences.mappingDocked`): `open` gives the last one. Closing closes, in both.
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
    /// The narrowest the content may be: without and with the Expert columns (Invert, Min, Max, Mode, Send back).
    static let minWidth: CGFloat = 560
    static let expertMinWidth: CGFloat = 880

    private var window: MidiMappingNSWindow?
    private weak var viewModel: EditViewModel?

    /// True while the window closes because the list goes back to the bottom of the timeline: mapping mode goes on.
    private var isMoving = false

    var isVisible: Bool { window?.isVisible ?? false }

    /// The list is on screen, as a panel or as a window.
    func isOpen(_ vm: EditViewModel) -> Bool { isVisible || vm.controlLearn.panelOpen }

    /// Opens the list where it was last (or brings its window to the front). False when there is no interface.
    @discardableResult
    func open(_ vm: EditViewModel) -> Bool {
        guard !LaunchArguments.process.headless else { return false }
        guard ObjekatPreferences.shared.mappingDocked else { return show(vm) }
        viewModel = vm
        vm.leaveMidiEditorDock()
        vm.controlLearn.panelOpen = true
        return true
    }

    /// Closes the list, wherever it is. It also leaves mapping mode.
    func closeList(_ vm: EditViewModel) {
        if vm.controlLearn.panelOpen {
            vm.controlLearn.panelOpen = false
            vm.stopControlLearning()
            releaseKeyboard()
        }
        close()
    }

    /// The MIDI editor takes the bottom of the timeline (@see EditViewModel+MidiEditor). A list in its window stays.
    func leaveDock(_ vm: EditViewModel) {
        if vm.controlLearn.panelOpen { closeList(vm) }
    }

    /// From the bottom of the timeline to a window. Mapping mode goes on.
    func detach(_ vm: EditViewModel) {
        guard !LaunchArguments.process.headless else { return }
        ObjekatPreferences.shared.mappingDocked = false
        releaseKeyboard()
        vm.controlLearn.panelOpen = false
        show(vm)
    }

    /// From the window back to the bottom of the timeline. Mapping mode goes on.
    func attach(_ vm: EditViewModel) {
        ObjekatPreferences.shared.mappingDocked = true
        isMoving = true
        close()
        isMoving = false
        vm.leaveMidiEditorDock()
        vm.controlLearn.panelOpen = true
    }

    /// Brings the window to the front (opening it if needed). False — and nothing created — when there is no interface.
    @discardableResult
    func show(_ vm: EditViewModel) -> Bool {
        guard !LaunchArguments.process.headless else { return false }   // = EditViewModel.hasInterface
        viewModel = vm
        let w = window ?? makeWindow()
        window = w
        if !w.isVisible || w.contentView == nil {
            w.contentView = NSHostingView(rootView: MidiMappingView(viewModel: vm, docked: false))
        }
        w.makeKeyAndOrderFront(nil)
        return true
    }

    func close() {
        window?.close()
    }

    /// The Expert switch changed (or the window just showed it): the window may not be narrower than its columns, and one that
    /// is gets widened — to the right, the left edge staying where the hand put it. Going back never narrows it: that is the
    /// hand's to do.
    func applyExpertLayout(_ expert: Bool) {
        guard let w = window else { return }
        let minWidth = expert ? Self.expertMinWidth : Self.minWidth
        w.contentMinSize = NSSize(width: minWidth, height: 360)
        let have = w.contentRect(forFrameRect: w.frame).width
        guard have < minWidth else { return }
        var frame = w.frame
        frame.size.width += minWidth - have
        if let screen = w.screen?.visibleFrame, frame.maxX > screen.maxX {
            frame.origin.x = max(screen.minX, screen.maxX - frame.width)
        }
        w.setFrame(frame, display: true, animate: false)
    }

    private func makeWindow() -> MidiMappingNSWindow {
        let frame = NSRect(x: 0, y: 0, width: 780, height: 560)
        let w = MidiMappingNSWindow(contentRect: frame,
                                    styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                    backing: .buffered, defer: false)
        w.title = L("mapping.window.title")
        w.isReleasedWhenClosed = false
        w.contentMinSize = NSSize(width: Self.minWidth, height: 360)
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
        if !isMoving { viewModel?.stopControlLearning() }
        releaseKeyboard()
        window?.contentView = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        releaseKeyboard()
    }

    private func releaseKeyboard() {
        KeyboardClaim.shared.release(.mappingList)
        releaseValueBox()
    }

    /// A Min / Max box of the list may hold the keyboard (`KeyboardClaim.valueField`). This window was the key one, so no other
    /// window's box can legitimately hold it: leaving, the claim goes — through `revoke`, which makes the box commit what was
    /// typed and let go of its focus — so that the digits and the arrows are the timeline's again at once, and not at the next
    /// click on its canvas.
    private func releaseValueBox() {
        if case .valueField = KeyboardClaim.shared.owner { KeyboardClaim.shared.revoke() }
    }
}
