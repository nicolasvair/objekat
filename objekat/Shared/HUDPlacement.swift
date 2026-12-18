import CoreGraphics

/// Where a help panel sits in the timeline's viewport, so that it never covers the pointer nor the
/// zone being edited. Pure geometry, in viewport coordinates (origin top-left).
/// Tested by `tools/test_hud_placement.swift`.
enum HUDPlacement {
    /// In order of preference.
    enum Slot: CaseIterable {
        case bottom, top, bottomTrailing, bottomLeading, topTrailing, topLeading
    }

    /// The room kept around the pointer.
    static let pointerClearance: CGFloat = 32
    private static let sideMargin: CGFloat = 8

    /// `topInset` is the sticky ruler: the top slots sit under it.
    static func frame(_ slot: Slot, panel: CGSize, viewport: CGSize, topInset: CGFloat) -> CGRect {
        let x: CGFloat
        switch slot {
        case .bottom, .top:                 x = (viewport.width - panel.width) / 2
        case .bottomLeading, .topLeading:   x = sideMargin
        case .bottomTrailing, .topTrailing: x = viewport.width - panel.width - sideMargin
        }
        let y: CGFloat
        switch slot {
        case .bottom, .bottomLeading, .bottomTrailing: y = viewport.height - panel.height
        case .top, .topLeading, .topTrailing:          y = topInset + sideMargin
        }
        return CGRect(x: max(0, x), y: max(0, y), width: panel.width, height: panel.height)
    }

    /// Covering the pointer is the worst; then the least area of the edited zone covered wins.
    /// `current` is kept as long as no slot does better, so the panel does not wander.
    static func choose(panel: CGSize, viewport: CGSize, topInset: CGFloat,
                       pointer: CGPoint?, avoid: [CGRect], current: Slot) -> Slot {
        func score(_ slot: Slot) -> (Int, CGFloat) {
            let f = frame(slot, panel: panel, viewport: viewport, topInset: topInset)
            let hit = pointer.map {
                f.insetBy(dx: -pointerClearance, dy: -pointerClearance).contains($0)
            } ?? false
            let covered = avoid.reduce(CGFloat(0)) { sum, r in
                let i = f.intersection(r)
                return i.isNull ? sum : sum + i.width * i.height
            }
            return (hit ? 1 : 0, covered)
        }
        var best = current
        var bestScore = score(current)
        for slot in Slot.allCases {
            let s = score(slot)
            if s < bestScore { best = slot; bestScore = s }
        }
        return best
    }
}
