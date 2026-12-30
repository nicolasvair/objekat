import AppKit

/// How many clicks the last left mouse-down counted, for a SwiftUI callback that is not handed its event.
///
/// NEVER `NSApp.currentEvent?.clickCount`: on a Force Touch trackpad the current event may be a PRESSURE one, which
/// has no click count, and AppKit raises. The exception crosses SwiftUI in the middle of an update and leaves its
/// queue of actions locked: the app still draws, and no click does anything any more. Synthetic clicks carry no
/// pressure, so no scenario shows it.
@MainActor
enum LastMouseDown {
    /// Written by `FirstClickThrough`'s monitor, which sees the event before any view.
    static var clickCount = 1
}
