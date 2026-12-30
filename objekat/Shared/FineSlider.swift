import SwiftUI
import AppKit

/// The app's ONE slider: a native `Slider` that follows the rules of a value box (@see DragValueBox) — ⇧ held makes the
/// same travel worth a tenth (@see FineAdjust, continuous when ⇧ changes mid-gesture), a double-click puts the
/// value back to `reset`.
///
/// The double-click is read off the mouse-down that opens the native slider's own tracking (@see LastMouseDown): a
/// SwiftUI tap laid over an `NSSlider` does not arrive.
struct FineSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    /// The grid the value lands on; nil = none. ⇧ does not cut it: a declared step is a rule, not a comfort.
    var step: Double? = nil
    let reset: Double
    /// Before the first write of a gesture (an undo point, a touch).
    var onBegin: () -> Void = {}
    let onChange: (Double) -> Void

    @State private var gesture = Gesture()

    /// Held by reference: a frame of the drag must not write the view's state.
    private final class Gesture {
        var start: Double?
        var fine = FineAdjust()
        var isReset = false
    }

    var body: some View {
        Slider(value: Binding(get: { value }, set: { follow($0) }), in: range) { began in
            if began {
                begin()
                if LastMouseDown.clickCount >= 2, NSEvent.pressedMouseButtons & 1 != 0 {
                    gesture.isReset = true
                    onChange(reset)
                }
            } else {
                gesture.start = nil
                gesture.isReset = false
            }
        }
    }

    private func begin() {
        guard gesture.start == nil else { return }
        gesture.start = value
        gesture.fine = FineAdjust(fine: NSEvent.modifierFlags.contains(.shift))
        onBegin()
    }

    private func follow(_ raw: Double) {
        // A keyboard step writes with no gesture round it.
        guard let start = gesture.start else { onChange(landed(raw)); return }
        guard !gesture.isReset else { return }
        onChange(landed(start + gesture.fine.effective(raw - start, fine: NSEvent.modifierFlags.contains(.shift))))
    }

    private func landed(_ v: Double) -> Double {
        let onGrid = step.map { s in s > 0 ? range.lowerBound + ((v - range.lowerBound) / s).rounded() * s : v } ?? v
        return min(range.upperBound, max(range.lowerBound, onGrid))
    }
}
