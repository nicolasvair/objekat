import CoreGraphics

/// What a zoom in width keeps still (I-TIM-38), read once when the gesture opens: the insertion point, wherever it
/// is. On screen it stays where it stands; off screen it is brought to the middle. With no insertion point at all,
/// the middle of the screen. Pure: asserted by `tools/test_zoom_anchor.swift`.
enum ZoomAnchor {
    static func horizontal(cursor: Double?, pixelsPerSecond pps: Double, scrollX: CGFloat,
                           viewportWidth: CGFloat) -> (time: Double, viewportX: CGFloat) {
        let middle = viewportWidth / 2
        guard let cursor else { return (Double(scrollX + middle) / pps, middle) }
        let x = CGFloat(cursor * pps) - scrollX
        return (cursor, x >= 0 && x <= viewportWidth ? x : middle)
    }
}
