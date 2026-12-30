import SwiftUI

/// The small value shown by the hand during a gesture in a piano roll or in the bands under its notes.
struct MidiReadout: View {
    let text: String
    let at: CGPoint
    /// The area it stays in.
    let width: Double
    let height: Double

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 9, weight: .medium)).monospacedDigit()
            .padding(.horizontal, 3)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.2)))
            .foregroundStyle(.white)
            .fixedSize()
            .offset(x: min(max(0, at.x + 8), max(0, width - 40)), y: min(max(0, at.y - 16), height - 14))
            .allowsHitTesting(false)
    }
}
