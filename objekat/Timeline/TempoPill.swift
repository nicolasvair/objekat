import SwiftUI

/// The tempo of a group that has its own, beside its name (I-TMP-08): « 96 », « 96–120 ». The two drawings of a group's block
/// share its measures; like the badges, it goes when the name and it do not both fit.
enum TempoPill {
    static let size: CGFloat = 9
    static let padding: CGFloat = 4
    static let height: CGFloat = 13
    static let gap: CGFloat = 5

    static func draw(_ label: String, into c: GraphicsContext, x: Double, midY: Double, right: Double, light: Bool) {
        let ink = BlockInk.metaColor(light: light)
        let text = c.resolve(Text(verbatim: label).font(.system(size: size, weight: .medium).monospacedDigit()).foregroundColor(ink))
        let width = text.measure(in: CGSize(width: 400, height: 40)).width + 2 * padding
        guard x + width <= right else { return }
        let r = CGRect(x: x, y: midY - height / 2, width: width, height: height)
        c.stroke(Path(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerRadius: height / 2), with: .color(ink), lineWidth: 1)
        c.draw(text, at: CGPoint(x: r.midX, y: r.midY), anchor: .center)
    }
}

struct TempoPillView: View {
    let label: String
    let light: Bool

    var body: some View {
        Text(verbatim: label)
            .font(.system(size: TempoPill.size, weight: .medium).monospacedDigit())
            .foregroundStyle(BlockInk.metaColor(light: light))
            .fixedSize()
            .padding(.horizontal, TempoPill.padding)
            .frame(height: TempoPill.height)
            .overlay(Capsule().strokeBorder(BlockInk.metaColor(light: light), lineWidth: 1))
    }
}
