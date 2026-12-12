import SwiftUI

/// The two buttons at the top right of an OPEN consolidated object: ✓ (green) validates — and FORCES the
/// re-bake, because a plugin can change what it renders without the content's signature seeing it (an ARA
/// editor keeps its edits in its own document) — and ↩︎ (red) cancels the opening.
///
/// Pure presentation: the canvas hit-tests them geometrically (@see `hit(at:blockMaxX:blockMinY:)`), so the
/// drawing and the hit zones read the SAME constants.
struct EditingConsolidateButtons: View {
    /// The glyph's point size (was 14 for the lone cancel button).
    static let glyphSize: CGFloat = 20
    /// Between the two glyphs.
    static let spacing: CGFloat = 4
    /// The margin from the block's top and right edges.
    static let margin: CGFloat = 3

    enum Hit { case validate, cancel }

    /// Which button a canvas point falls on, given the block's right edge and top in the same space.
    /// Each zone is the glyph's square widened by 3 px, so a click on the rim still counts.
    static func hit(at p: CGPoint, blockMaxX: CGFloat, blockMinY: CGFloat) -> Hit? {
        let g = glyphSize, slop: CGFloat = 3
        let top = blockMinY + margin - slop
        let cancel = CGRect(x: blockMaxX - margin - g - slop, y: top, width: g + 2 * slop, height: g + 2 * slop)
        let validate = cancel.offsetBy(dx: -(g + spacing), dy: 0)
        if cancel.contains(p) { return .cancel }
        if validate.contains(p) { return .validate }
        return nil
    }

    var body: some View {
        HStack(spacing: Self.spacing) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: Self.glyphSize))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .green)
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .font(.system(size: Self.glyphSize))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .red)
        }
    }
}
