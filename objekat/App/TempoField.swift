import AppKit
import Perception
import SwiftUI

/// What sets one tempo, the project's or that of a group: the field's only way to it (@see EditViewModel.tempoHandle).
struct TempoHandle {
    /// Read when the hand asks, never the value of the last drawing.
    let read: () -> Double
    /// One undo step.
    let set: (Double) -> Void
    /// One frame of a drag or of the wheel: one step for the whole gesture, closed by `end`.
    let scrub: (inout TempoScrub, Double, Bool) -> Void
    let end: () -> Void
    var menu: ((inout [MenuActionProxy]) -> NSMenu)? = nil
}

/// The figure of a tempo (I-AUD-04, I-TMP-06): typed, ↑ ↓ (1, ⇧ 0.1, ⌘ 10), dragged or wheeled over.
struct TempoField: View {
    /// The tempo shown.
    let tempo: Double
    let handle: TempoHandle
    var fontSize: CGFloat = 11
    var minWidth: CGFloat = 0

    @State private var text = ""
    @FocusState private var focused: Bool
    /// Fallback for ⌘↑/⌘↓ (±10) while the field editor holds first responder: macOS binds Cmd+Up/Down
    /// to "move to beginning/end of document" in a text view, which can eat the event before
    /// SwiftUI's `onKeyPress` ever sees it. Active only while `focused`, and only for that
    /// exact combination — plain (±1) and ⇧ (±0.1) arrows are left to `onKeyPress` below.
    @State private var commandArrowMonitor: Any?

    var body: some View { WithPerceptionTracking { perceivedBody } }

    private var perceivedBody: some View {
        TextField(noLabel, text: $text)
            .frame(width: max(minWidth, width(for: text)))
            .multilineTextAlignment(.trailing)
            .font(.system(size: fontSize).monospacedDigit())
            .textFieldStyle(.plain)
            .padding(.horizontal, 4)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            .focused($focused)
            .overlay(TempoScrubArea(handle: handle, isTyping: focused) { focused = true })
            .help(L("transport.tempo.help"))
            .onSubmit {
                commit()
                focused = false
            }
            .onChangeCompat(of: focused) { _, now in
                if !now {
                    commit()
                    removeCommandArrowMonitor()
                } else {
                    text = TempoText.display(handle.read())
                    installCommandArrowMonitorIfNeeded()
                }
            }
            // The field follows the model EVEN when it has focus: at launch, AppKit gives first
            // responder to the window's first text field (the transport's), and the old `if !focused`
            // guard then froze '120'; on opening a project, losing focus committed that 120 over
            // the saved tempo.
            .onChangeCompat(of: tempo) { _, now in text = TempoText.display(now) }
            .onAppear { text = TempoText.display(tempo) }
            .onDisappear { removeCommandArrowMonitor() }
            .onKeyPressCompat(keys: [.upArrow, .downArrow], focused: focused) { press in
                let step: Double = press.modifiers.contains(.command) ? 10
                    : press.modifiers.contains(.shift) ? FineAdjust.step(1, fine: true)
                    : 1
                nudge(by: press.key == .upArrow ? step : -step)
                return .handled
            }
    }

    private func commit() {
        if let v = TempoText.parse(text) { handle.set(v) }
        text = TempoText.display(handle.read())
    }

    private func nudge(by delta: Double) {
        handle.set(TempoText.rounded(handle.read() + delta))
        text = TempoText.display(handle.read())
    }

    /// Width follows the content: up to 4 decimals can widen the field well past a bare "120", which should not carry that
    /// room permanently.
    private func width(for text: String) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular)
        return CGFloat(max(2, text.count)) * ("0" as NSString).size(withAttributes: [.font: font]).width + 8
    }

    private func installCommandArrowMonitorIfNeeded() {
        guard commandArrowMonitor == nil else { return }
        // The field's own window, read now (the hand has just focused it): a ⌘↑ typed in a plugin window in
        // front belongs to the plugin, even while this field keeps its focus behind it.
        let home = NSApp.keyWindow
        commandArrowMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard focused, event.window === home, event.modifierFlags.contains(.command),
                  event.keyCode == 125 || event.keyCode == 126 else { return event }
            nudge(by: event.keyCode == 126 ? 10 : -10)
            return nil
        }
    }

    private func removeCommandArrowMonitor() {
        if let m = commandArrowMonitor { NSEvent.removeMonitor(m); commandArrowMonitor = nil }
    }
}
