import Foundation

// MARK: - Which objects are under the head? (docs/plan_midi_mapping.md, 2.7 — increment 3)
//
// A controller drives only what is ACTIVE: an object is active when the position it is asked about (the head when
// rolling or paused, the caret when stopped) falls inside its window — seen from the root, through the windows of
// every group above it, and through the FOLD of every looping group on the way (« active on each lap », decided).
// An infinite bus (an aux or a group with no window) is active everywhere. A muted object is active all the same:
// being active is a matter of position and nothing else, which is what lets a controller un-mute it.
//
// PURE and model-free, like `VideoObjectIndex`: the walk that fills it from `SoundObject` is in
// `ControlActivityIndex+Items.swift`, so this file can be compiled alone by `tools/test_control_router.swift`.
//
// The index keeps ONLY the objects it was asked for (the targets of the mappings): one O(N) walk of the tree, the
// ancestors' windows copied beside each target, then `isActive(id, at:)` is O(depth) per query. It knows nothing of
// `laneEntries` (folded groups are absent from it, and it is the O(N²) trap the project already knows).
//
// THE FOLD mirrors `VideoResolver.foldGroup` (and so the engine and `GroupWaveformView.expand`) word for word: a
// looping group's window shows a pattern, so the time its children see is the group's time folded into `[IN, OUT[`.
// Two copies of that arithmetic exist on purpose (the video one lives in a file that knows pictures); the test pins
// both to the same table.

struct ControlActivityIndex: Equatable {

    /// A looping group's IN/OUT, in seconds LOCAL to the group (0 = its start).
    struct Loop: Equatable {
        var start: Double
        var end: Double
        var length: Double { end - start }
    }

    /// An object's window, absolute (a child's `startTime` is already in the timeline's time).
    struct Window: Equatable {
        var start: Double
        var duration: Double
        /// An infinite bus has no window: the whole project.
        var isInfinite: Bool
        /// Only a group has one, and only while its loop is on.
        var loop: Loop? = nil

        func contains(_ t: Double) -> Bool { isInfinite || (t >= start && t < start + duration) }
    }

    struct Entry: Equatable {
        /// The groups above the object, ROOT first.
        var ancestors: [Window]
        var own: Window
    }

    /// A group whose loop slice is shorter than this is not a loop (the floor `VideoResolver` and
    /// `GroupWaveformView.expand` share).
    static let minimumLoopLength = 0.02

    private(set) var entries: [UUID: Entry] = [:]

    init() {}
    init(entries: [UUID: Entry]) { self.entries = entries }

    var count: Int { entries.count }
    func knows(_ id: UUID) -> Bool { entries[id] != nil }

    /// The group's folded time: `t` is inside its window, the result lies in `[IN, OUT[` (absolute).
    static func fold(_ t: Double, group g: Window) -> Double {
        guard let r = g.loop, r.length > minimumLoopLength else { return t }
        let inAbs = g.start + r.start
        let origin = min(g.start, inAbs)
        return inAbs + max(0, t - origin).truncatingRemainder(dividingBy: r.length)
    }

    /// Is `id` active at `t`? nil = the index does not know it (not a target it was built for, or not in the
    /// project): the caller reads that as « target not found ».
    func isActive(_ id: UUID, at t: Double) -> Bool? {
        guard let e = entries[id] else { return nil }
        var T = t
        for g in e.ancestors {
            guard g.contains(T) else { return false }
            if !g.isInfinite { T = Self.fold(T, group: g) }
        }
        return e.own.contains(T)
    }
}
