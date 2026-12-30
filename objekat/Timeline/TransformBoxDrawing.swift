import SwiftUI

/// The transform box as it is drawn, for the automation points and for the notes of a piano roll alike: a dashed outline,
/// and the grips as small squares when the hand is over it.
enum TransformBoxDrawing {

    static func draw(outline quad: [CGPoint], grips: [CGPoint], color: Color = .white, in ctx: GraphicsContext) {
        var outline = Path()
        outline.addLines(quad)
        outline.closeSubpath()
        ctx.stroke(outline, with: .color(color.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        for c in grips {
            let s = 2.5
            let square = Path(CGRect(x: c.x - s, y: c.y - s, width: s * 2, height: s * 2))
            ctx.fill(square, with: .color(.white.opacity(0.92)))
            ctx.stroke(square, with: .color(.black.opacity(0.55)), lineWidth: 0.5)
        }
    }
}
