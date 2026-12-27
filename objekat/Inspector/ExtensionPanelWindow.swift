import AppKit
import SwiftUI
import Perception

// MARK: - The window a script asked for

/// Draws the panels scripts declare (@see ExtensionPanelStore) as floating utility panels.
///
/// Opening goes through ONE function, `show`, guarded by the same condition as `hasInterface` —
/// `--headless` opens nothing, and that is verifiable with no screen (`CGWindowListCopyWindowInfo`
/// on the headless pid). A guard at each caller would be a guard the next caller forgets; the store
/// only ever reaches a window through its two hooks, which come here.
///
/// A panel of ours, not a plugin's: a plain `NSPanel`, floating, non-activating (the project window
/// stays the active one, so the transport keys keep working while a slider is being moved), and
/// hidden when the app is. The first-click trap of `FirstClickThrough` does not concern it — a
/// panel is left alone there and takes the key on its own.
@MainActor
final class ExtensionPanelWindows: NSObject, NSWindowDelegate {

    static let shared = ExtensionPanelWindows()

    private var windows: [UUID: NSPanel] = [:]
    private var closing: Set<UUID> = []
    private weak var store: ExtensionPanelStore?
    /// The windows of the permanent panels: what their ✕ does (@see EditViewModel+ExtensionParts).
    private var slotClosed: [UUID: () -> Void] = [:]

    /// Hooks the store up to this manager. Called once, when the view-model builds its store.
    static func attach(to store: ExtensionPanelStore) {
        shared.store = store
        store.panelOpened = { id in shared.show(id, store: store) }
        store.panelEnded = { id in shared.dismiss(id) }
    }

    private func show(_ id: UUID, store: ExtensionPanelStore) {
        guard let panel = store.panels[id] else { return }
        if panel.permanent { refitSoon(id); return }
        open(id, title: panel.title.isEmpty ? L("extensionpanel.title.default") : panel.title,
             hosting: NSHostingView(rootView: ExtensionPanelView(store: store, panelID: id)))?.makeKey()
    }

    // MARK: A permanent panel's window — there before its script has declared anything, and after it ended

    func openSlot(_ slot: ExtensionPanelSlot, folder: String, viewModel: EditViewModel) {
        slotClosed[slot.id] = { [weak viewModel] in viewModel?.showExtensionPanel(folder, false) }
        open(slot.id, title: slot.title, hosting: NSHostingView(rootView: ExtensionSlotView(viewModel: viewModel, folder: folder)))
    }

    func closeSlot(_ id: UUID) {
        slotClosed[id] = nil
        close(id)
    }

    func refitSoon(_ id: UUID) { DispatchQueue.main.async { self.refit(id) } }

    @discardableResult
    private func open(_ id: UUID, title: String, hosting: NSView) -> NSPanel? {
        guard !LaunchArguments.process.headless else { return nil }   // = EditViewModel.hasInterface
        guard windows[id] == nil else { return nil }
        let size = hosting.fittingSize
        let frame = NSRect(x: 0, y: 0, width: max(460, size.width), height: max(120, size.height))
        hosting.frame = frame

        let w = ExtensionNSPanel(contentRect: frame,
                        styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        w.title = title
        w.staysOnEscape = slotClosed[id] != nil
        w.contentView = hosting
        w.isFloatingPanel = true
        w.hidesOnDeactivate = true
        w.isReleasedWhenClosed = false
        w.delegate = self
        // Where it was left the last time (I-SYS-30); else beside the project window rather than over its middle: a hand
        // adjusting a threshold is looking at the timeline.
        if let place = WindowPlace.restored(saved: WindowPlace.remembered("panel", w.title), size: w.frame.size,
                                            resizable: false, screens: NSScreen.screens.map(\.visibleFrame)) {
            w.setFrame(place, display: false)
        } else if let main = NSApp.windows.first(where: { $0.styleMask.contains(.titled) && !($0 is NSPanel) && $0.isVisible }) {
            w.setFrameOrigin(NSPoint(x: main.frame.maxX - frame.width - 24,
                                     y: main.frame.maxY - frame.height - 80))
        } else {
            w.center()
        }
        windows[id] = w
        objc_setAssociatedObject(w, &Self.idKey, id, .OBJC_ASSOCIATION_RETAIN)
        w.orderFrontRegardless()
        return w
    }

    private static var idKey: UInt8 = 0

    /// Fits the window to its content again — the "Expert" button shows or hides rows. The top edge
    /// stays where it is (the panel grows downwards), as a disclosure would.
    func refit(_ id: UUID) {
        guard let w = windows[id], let hosting = w.contentView else { return }
        let fit = hosting.fittingSize
        let old = w.frame
        let newHeight = max(120, fit.height) + (old.height - w.contentRect(forFrameRect: old).height)
        var frame = NSRect(x: old.minX, y: old.maxY - newHeight, width: old.width, height: newHeight)
        // Never taller than the screen it is on: Validate / Cancel must stay reachable.
        if let screen = w.screen ?? NSScreen.main {
            let room = screen.visibleFrame
            frame.size.height = min(frame.height, room.height)
            frame = w.constrainFrameRect(frame, to: screen)
        }
        w.setFrame(frame, display: true, animate: true)
    }

    private func dismiss(_ id: UUID) {
        if slotClosed[id] != nil { refitSoon(id) } else { close(id) }
    }

    private func close(_ id: UUID) {
        guard let w = windows.removeValue(forKey: id) else { return }
        closing.insert(id)
        w.close()
        closing.remove(id)
    }

    // The place it is left at, for the next time this script opens it. A drag tells many times: the settings coalesce them.
    func windowDidMove(_ notification: Notification) { rememberPlace(notification) }

    private func rememberPlace(_ notification: Notification) {
        guard let w = notification.object as? NSPanel, let id = objc_getAssociatedObject(w, &Self.idKey) as? UUID,
              windows[id] === w else { return }
        WindowPlace.remember(w.frame, "panel", w.title)
    }

    /// The ✕ of the title bar is a Cancel — the script is told, and cleans up.
    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSPanel,
              let id = objc_getAssociatedObject(w, &Self.idKey) as? UUID,
              !closing.contains(id) else { return }
        windows.removeValue(forKey: id)
        if let closed = slotClosed.removeValue(forKey: id) { closed(); return }
        try? store?.input(id, values: [:], press: "cancel")
    }
}

private final class ExtensionNSPanel: NSPanel {
    /// AppKit closes a panel on Esc; a permanent one only by its ✕.
    var staysOnEscape = false
    override func cancelOperation(_ sender: Any?) { if !staysOnEscape { super.cancelOperation(sender) } }
}

// MARK: - Its content

/// A permanent panel: its script's controls, or greyed, why there are none.
struct ExtensionSlotView: View {
    let viewModel: EditViewModel
    let folder: String

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        if let slot = viewModel.extensionPanelSlots[folder] {
            if viewModel.scriptPanels.panels[slot.id]?.state == .open {
                ExtensionPanelView(store: viewModel.scriptPanels, panelID: slot.id)
            } else {
                Text(verbatim: slot.state == .running ? L("extension.panel.starting", slot.name) : slot.reason)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .frame(width: 460)
            }
        }
    }
}

struct ExtensionPanelView: View {
    let store: ExtensionPanelStore
    let panelID: UUID
    /// The window's own state: whether the `advanced` controls are drawn.
    @State private var expert = false

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        if let p = store.panels[panelID] {
            VStack(alignment: .leading, spacing: 6) {
                ExtensionControlsForm(controls: p.controls, values: p.values, expert: expert,
                                   set: { id, v, coalesced in set(id, v, coalesced: coalesced) },
                                   press: { id in press(id) })
                Divider()
                HStack(spacing: 6) {
                    if p.busy { ProgressView().controlSize(.small) }
                    Text(verbatim: p.status)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 8)
                    if p.controls.contains(where: { $0.advanced }) {
                        Button {
                            expert.toggle()
                            DispatchQueue.main.async { ExtensionPanelWindows.shared.refit(panelID) }
                        } label: {
                            Label(L("extensionpanel.expert"),
                                  systemImage: expert ? "chevron.down" : "chevron.right")
                        }
                    }
                    if p.rememberKey != nil {
                        Button(L("extensionpanel.reset")) { press("reset") }
                    }
                    if !p.permanent {
                        Button(L("common.cancel")) { press("cancel") }
                            .keyboardShortcut(.cancelAction)
                        Button(L("extensionpanel.validate")) { press("validate") }
                            .keyboardShortcut(.defaultAction)
                            .disabled(p.busy)
                    }
                }
            }
            .padding(12)
            .frame(width: 460)
        }
    }

    private func set(_ id: String, _ v: JSONValue, coalesced: Bool = false) {
        try? store.input(panelID, values: [id: v], press: nil, coalesced: coalesced)
    }

    private func press(_ id: String) {
        try? store.input(panelID, values: [:], press: id)
    }
}
