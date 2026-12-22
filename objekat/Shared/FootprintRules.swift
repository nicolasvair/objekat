import Foundation

// MARK: - What a rectangle of the timeline says about the things in it (pure — no model, no view)
//
// An object and a comment both OCCUPY a rectangle of the timeline: a span of absolute time on one
// display row. Three gestures of the timeline are rectangular rules over those boxes — the rubber
// band takes what it ENCLOSES, a ⇧-click takes what the span between the selection and the target
// INTERSECTS, and ↑ / ↓ adopt the ENVELOPE of what is selected. They were written for objects
// (`LaneEntry`) and a comment was left out of each; reading them over `TimelineFootprint` is what
// makes a comment an element of the same rank, with the one rule written once.
//
// Pure (no `SoundObject`, no `EditViewModel`), compiled alone by `tools/test_group_comments.swift`.

struct TimelineFootprint: Identifiable, Equatable {
    let id: UUID
    /// A comment (the selection puts it in `selectedAnnotations`) as opposed to an object.
    let isComment: Bool
    let absStart: Double
    let absEnd: Double
    let displayLane: Int
    /// The group that holds it (an object's parent, a comment's carrier); nil = the timeline.
    let parentID: UUID?
    /// An infinite bus: its stored window is not a passage anybody traced (the envelope leaves it out).
    var isInfiniteBus: Bool = false
}

enum FootprintRules {

    /// The footprints a rubber band ENCLOSES: both edges inside `[lo, hi]` (bounds included, with
    /// NO tolerance — a box that overshoots by a hair is not enclosed), on one of `lanes`.
    static func enclosed(_ fps: [TimelineFootprint], lo: Double, hi: Double,
                         lanes: Set<Int>) -> [TimelineFootprint] {
        fps.filter { lanes.contains($0.displayLane) && $0.absStart >= lo && $0.absEnd <= hi }
    }

    /// The footprints a ⇧-extension TOUCHES: the rectangle `[timeMin, timeMax] × [laneMin, laneMax]`,
    /// open at the ends (a box that merely touches the edge of the span is not in it).
    static func intersecting(_ fps: [TimelineFootprint], timeMin: Double, timeMax: Double,
                             laneMin: Int, laneMax: Int) -> [TimelineFootprint] {
        fps.filter { $0.absStart < timeMax && $0.absEnd > timeMin
                     && $0.displayLane >= laneMin && $0.displayLane <= laneMax }
    }

    /// A crossfade as the ⇧-extension reads it: the two objects, and the span they share.
    struct SharedSpan {
        let leftID: UUID
        let rightID: UUID
        let start: Double
        let end: Double
    }

    /// `hits` without the objects the span `[timeMin, timeMax]` only reaches through a CROSSFADE: what it
    /// covers of them is nothing but the part shared with a neighbour that is really in it. An object that
    /// has matter of its own in the span stays, and so does a pair of which only the shared part is
    /// covered (neither is more there than the other).
    static func droppingCrossfadeTails(_ hits: [TimelineFootprint], spans: [SharedSpan],
                                       timeMin: Double, timeMax: Double) -> [TimelineFootprint] {
        guard !spans.isEmpty else { return hits }
        let byID = Dictionary(hits.filter { !$0.isComment }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let eps = 1e-6
        func onlyShared(_ f: TimelineFootprint, _ s: SharedSpan) -> Bool {
            max(f.absStart, timeMin) >= s.start - eps && min(f.absEnd, timeMax) <= s.end + eps
        }
        var dropped = Set<UUID>()
        for s in spans {
            guard let l = byID[s.leftID], let r = byID[s.rightID] else { continue }
            switch (onlyShared(l, s), onlyShared(r, s)) {
            case (true, false): dropped.insert(l.id)
            case (false, true): dropped.insert(r.id)
            default: break
            }
        }
        return hits.filter { $0.isComment || !dropped.contains($0.id) }
    }

    /// The frame a set of footprints FILLS: first start to last end, over the rows they sit on.
    /// An infinite bus is left out (@see `TimelineFootprint.isInfiniteBus`); nil when nothing is left.
    static func envelope(of fps: [TimelineFootprint])
        -> (start: Double, end: Double, laneLo: Int, laneHi: Int)? {
        let boxes = fps.filter { !$0.isInfiniteBus }
        guard let t0 = boxes.map(\.absStart).min(), let t1 = boxes.map(\.absEnd).max(),
              let lo = boxes.map(\.displayLane).min(), let hi = boxes.map(\.displayLane).max()
        else { return nil }
        return (t0, t1, lo, hi)
    }

    /// The selection a set of footprints stands for, objects and comments told apart.
    static func split(_ fps: [TimelineFootprint]) -> (ids: Set<UUID>, comments: [UUID]) {
        var ids = Set<UUID>()
        var notes: [UUID] = []
        for f in fps { if f.isComment { notes.append(f.id) } else { ids.insert(f.id) } }
        return (ids, notes)
    }
}
