import CoreGraphics
import Foundation

// MARK: - The place of a window a script asked for (I-SYS-30)

/// Where a script's window was left, by the name the script gives itself: its title, the only name every one has. A setting of
/// the app, not of a project. The panel keeps its TOP LEFT corner (its height follows its content), the canvas its size too.
///
/// PURE but for the two doors at the end: no window. Compiled alone by `tools/test_window_place.swift`.
enum WindowPlace {

    /// The frame to give a window of `size` that was last left at `saved`: its own size when it is resizable (never under
    /// `minimum`), else the one it asks for, hung from the same top left corner. nil when it would not be reachable: its title
    /// bar must stand on one of `screens` (their visible frames), so a place on a screen that is gone is forgotten.
    static func restored(saved: CGRect?, size: CGSize, minimum: CGSize = .zero, resizable: Bool, screens: [CGRect]) -> CGRect? {
        guard let saved, saved.width > 0, saved.height > 0 else { return nil }
        let w = resizable ? max(saved.width, minimum.width) : size.width
        let h = resizable ? max(saved.height, minimum.height) : size.height
        let top = CGRect(x: saved.minX, y: saved.maxY - 28, width: w, height: 28)
        guard let screen = screens.first(where: { $0.intersection(top).width >= 60 && $0.intersection(top).height >= 14 }) else { return nil }
        var frame = CGRect(x: saved.minX, y: saved.maxY - h, width: min(w, screen.width), height: min(h, screen.height))
        // Its buttons are at the bottom: it goes up rather than off the screen.
        if frame.minY < screen.minY { frame.origin.y = screen.minY }
        return frame
    }

    static func key(_ kind: String, _ name: String) -> String { "extensionWindow.\(kind).\(name)" }

    static func remembered(_ kind: String, _ name: String, in store: UserDefaults = .standard) -> CGRect? {
        guard let v = store.array(forKey: key(kind, name)) as? [Double], v.count == 4 else { return nil }
        return CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
    }

    static func remember(_ frame: CGRect, _ kind: String, _ name: String, in store: UserDefaults = .standard) {
        store.set([frame.minX, frame.minY, frame.width, frame.height].map(Double.init), forKey: key(kind, name))
    }
}
