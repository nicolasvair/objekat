import CoreGraphics
import Foundation

/// A LOCKED plugin editor window (session format 52): a window one keeps under the eyes — the limiter of the
/// Main, say. Esc and f + H pass over it, it keeps its own place on the screen, out of the mosaic, and the
/// project brings it back there when it opens.
///
/// What is written is the window's TOP-LEFT corner in AppKit screen coordinates (the screen follows from it,
/// @see `EditorFramePlacement`, which also brings it back onto the nearest screen when its own is gone), and
/// whether the window was open when the project was saved.
nonisolated struct EditorWindowLock: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var open: Bool

    init(topLeft: CGPoint, open: Bool) {
        x = Double(topLeft.x); y = Double(topLeft.y); self.open = open
    }

    var topLeft: CGPoint { CGPoint(x: x, y: y) }
}

/// What the lock changes, without a window. Compiled alone by `tools/test_editor_window_lock.swift`.
nonisolated enum EditorLockRules {

    /// The windows Esc closes and f + H puts away: the open ones, the locked ones left out. Order kept.
    static func concerned<ID: Hashable>(_ open: [ID], locked: Set<ID>) -> [ID] {
        open.filter { !locked.contains($0) }
    }

    /// Whether a move of a locked window is its new place. The system itself moves a window whose screen is
    /// unplugged, and a window reopened without its screen is laid on the nearest one: neither is the hand's, and
    /// the place on the missing screen is kept. With its screen there, every move counts.
    static func acceptsMove(from stored: CGPoint, to moved: CGPoint, placed: CGPoint?,
                            byHand: Bool, screens: [CGRect]) -> Bool {
        if let placed, near(placed, moved) { return false }
        if byHand { return true }
        return screens.contains { $0.insetBy(dx: -1, dy: -1).contains(stored) }
    }

    /// Where a window that has no place of its own is born: centred in `area` (the screen one clicked on),
    /// shifted down and right until it no longer sits exactly on a window already open.
    static func birthOrigin(size: CGSize, in area: CGRect, taken: [CGRect], step: CGFloat = 24) -> CGPoint {
        // Bigger than the screen: the title bar and the left edge stay visible.
        var topLeft = CGPoint(x: max(area.minX, area.midX - size.width / 2),
                              y: min(area.maxY, area.midY + size.height / 2))
        func overlaps() -> Bool {
            let centre = CGPoint(x: topLeft.x + size.width / 2, y: topLeft.y - size.height / 2)
            return taken.contains {
                near(CGPoint(x: $0.minX, y: $0.maxY), topLeft) || near(CGPoint(x: $0.midX, y: $0.midY), centre)
            }
        }
        var i = 0
        while i < 64, overlaps() { topLeft.x += step; topLeft.y -= step; i += 1 }
        return CGPoint(x: topLeft.x, y: topLeft.y - size.height)
    }

    static func near(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 2 && abs(a.y - b.y) < 2 }
}
