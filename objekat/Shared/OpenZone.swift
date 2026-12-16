import Foundation

/// Which opening a double click asks for, read off WHERE it lands across the block's VISIBLE part:
/// left = the content, centre = the object's usual double click, right = the automation band.
///
/// Only objects with both a content and curves have zones (a group, a MIDI clip, a consolidated
/// object — @see `EditViewModel.hasOpenZones`). One definition for the click and the hover icons.
enum OpenZone: String, Equatable {
    case objects, current, automation

    /// The share of the visible span each side zone takes (30 / 40 / 30).
    static let sideShare: Double = 0.30
    /// Below this visible width there are no zones: the double click keeps its usual meaning.
    static let minSpanWidth: Double = 90

    /// `localX` in px from the visible span's left edge. nil = the span is too narrow for zones.
    static func resolve(localX: Double, spanWidth: Double) -> OpenZone? {
        guard spanWidth >= minSpanWidth else { return nil }
        if localX < spanWidth * sideShare { return .objects }
        if localX > spanWidth * (1 - sideShare) { return .automation }
        return .current
    }
}
