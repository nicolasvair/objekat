import Foundation

// MARK: - The undo of a controller's movements (docs/plan_midi_mapping.md, 2.10 — increment 3)
//
// A mapping itself is outside the history; what a controller DOES to its targets is not. Turning a knob that sweeps a
// volume is one gesture — one ⌘Z — however many CCs it sent. The rule is the wheel's (`TimelineKeyHandler`
// `valueScrollUndoGap`, 0.5 s), keyed by SOURCE instead of by the hand:
//
//   a write opens a NEW undo point when
//     · this source has not written yet, or
//     · it last wrote more than `gap` ago, or
//     · somebody else pushed a point since (`undoPushCount` moved), or
//     · the history changed under it with no push (a ⌘Z or a ⇧⌘Z: the stack's depth moved);
//   otherwise it joins the point already there.
//
// Pure: the caller (the view-model) reads the clock, the push counter and the stack depth, and does the pushing.
// Nothing here is saved, and nothing here is ever the model's: it is the session's memory of its own last turn.

/// A controller's sources key it; a custom script's writes key it by (token, command, targets) — the same rule for both
/// (@see CommandRegistry, the `.bus` path).
typealias ControlUndoCoalescer = UndoCoalescer<ControlRouter.Key>

struct UndoCoalescer<Key: Hashable> {

    /// Two writes of one source closer than this are one gesture (the wheel's own gap).
    static var gap: TimeInterval { 0.5 }

    struct Last: Equatable {
        var time: TimeInterval
        var pushCount: Int
        var depth: Int
    }

    private(set) var last: [Key: Last] = [:]

    init() {}

    /// Whether a write from `key`, now, has to push an undo point BEFORE it modifies anything.
    func opensPoint(key: Key, now: TimeInterval, pushCount: Int, depth: Int) -> Bool {
        guard let l = last[key] else { return true }
        return now - l.time > Self.gap || pushCount != l.pushCount || depth != l.depth
    }

    /// Records that `key` has just written (after the push, if there was one), with the counters AS THEY ARE NOW.
    mutating func wrote(key: Key, now: TimeInterval, pushCount: Int, depth: Int) {
        last[key] = Last(time: now, pushCount: pushCount, depth: depth)
    }

    mutating func reset() { last.removeAll() }
}
