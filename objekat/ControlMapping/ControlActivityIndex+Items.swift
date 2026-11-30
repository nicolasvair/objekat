import Foundation

// MARK: - The only place where the activity index reads `SoundObject`
// (docs/plan_midi_mapping.md, 2.7). Apart from `ControlActivityIndex.swift` so that the pure half can be compiled
// without the model, and this one with it (`tools/test_control_router.swift`).

extension ControlActivityIndex {

    /// One O(N) walk of `items`, keeping — for the objects named in `targets` only — their window and the windows of
    /// the groups above them. An id that is not in the tree is simply absent (`isActive` answers nil: target not found).
    /// A group's loop is the one the engine reads (`loopMarkerLocalRange`: on, with both bounds and `end > start`).
    init(items: [SoundObject], targets: Set<UUID>) {
        var out: [UUID: Entry] = [:]
        if !targets.isEmpty {
            Self.collect(items, ancestors: [], targets: targets, into: &out)
        }
        self.init(entries: out)
    }

    static func window(of o: SoundObject) -> Window {
        var loop: Loop? = nil
        if o.isGroup, let r = o.loopMarkerLocalRange { loop = Loop(start: r.start, end: r.end) }
        return Window(start: o.startTime, duration: o.duration, isInfinite: o.isInfiniteBus, loop: loop)
    }

    private static func collect(_ objs: [SoundObject], ancestors: [Window], targets: Set<UUID>,
                                into out: inout [UUID: Entry]) {
        for o in objs {
            let w = window(of: o)
            if targets.contains(o.id) { out[o.id] = Entry(ancestors: ancestors, own: w) }
            if case .group(let children, _) = o.kind {
                collect(children, ancestors: ancestors + [w], targets: targets, into: &out)
            }
        }
    }
}
