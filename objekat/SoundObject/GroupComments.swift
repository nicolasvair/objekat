import Foundation

// MARK: - The comments a GROUP carries (pure model arithmetic — no view-model, no engine)
//
// A group holds its comments in `SoundObject.comments`, in ABSOLUTE time like its children. What
// follows is the part of that design that needs no `EditViewModel`, so that it can be compiled and
// asserted alone (`tools/test_group_comments.swift`): the carrying of a sub-tree in time, and the
// migration of the sessions written before format 43, where a comment laid in a group sat in the
// timeline's list with a `parentID` and a start RELATIVE to the group.

extension SoundObject {

    /// Shifts by `delta` the ABSOLUTE starts of every object of `items`, sub-groups included — and
    /// the comments each group carries, which are absolute too and ride with it. The one place that
    /// knows a group's comments travel with its content.
    ///
    /// Note what it does NOT do for the CALLER's own group: a caller that shifts the children of a
    /// group G (`shiftStartTimes(&children, …)`) holds G apart from the list, so G's own comments
    /// are shifted by `shiftContent(by:)` on G, or by hand — never twice.
    static func shiftingStartTimes(_ items: inout [SoundObject], by delta: Double) {
        guard delta != 0 else { return }
        for i in items.indices {
            items[i].startTime += delta
            items[i].shiftContent(by: delta)
        }
    }

    /// The content of THIS object carried by `delta` seconds, the object's own `startTime` left
    /// alone: its comments and its children (recursively). For a group whose window moves by other
    /// means, or one that stays put while what it holds slides (a ripple inside it).
    mutating func shiftContent(by delta: Double) {
        guard delta != 0, case .group(var children, let expanded) = kind else { return }
        comments = comments.shiftedInTime(by: delta)
        ownTempo?.origin += delta
        SoundObject.shiftingStartTimes(&children, by: delta)
        kind = .group(children: children, isExpanded: expanded)
    }

    /// A copy whose children the caller has already carried by `delta`: its own tempo goes with them.
    func carryingTempo(by delta: Double) -> SoundObject {
        var o = self
        o.ownTempo?.origin += delta
        return o
    }

    /// A deep copy of the COMMENTS of this sub-tree under fresh identities and moved by `dt` —
    /// what a copy of a group needs for its own list, one level at a time (the children copy
    /// theirs through their own `makeCopy`).
    func copiedComments(shiftedBy dt: Double) -> [TimelineComment] {
        comments.shiftedInTime(by: dt).withFreshIDs
    }

    /// Every comment of this object's sub-tree, itself included.
    var commentsInSubtree: [TimelineComment] {
        var out = comments
        if case .group(let children, _) = kind { for c in children { out += c.commentsInSubtree } }
        return out
    }

    /// This sub-tree with every comment removed, at every depth — for the signature that decides
    /// whether a consolidated object's content changed: a note is not heard, so editing one must
    /// never cost a re-bake.
    var strippingComments: SoundObject {
        var copy = self
        copy.comments = []
        if case .group(let children, let expanded) = kind {
            copy.kind = .group(children: children.map { $0.strippingComments }, isExpanded: expanded)
        }
        return copy
    }

    /// This sub-tree with the comments of `other` — a tree of the SAME shape (same children in the
    /// same order) — laid on it position by position. What a consolidated object does to its sidecar
    /// when only the notes changed: the shapes are equal by construction (the signature that said
    /// "nothing to re-bake" ignores them), the ids are not (an opening gives its copy fresh ones).
    /// A shape that does not match leaves this tree as it is.
    func replacingComments(from other: SoundObject) -> SoundObject {
        var copy = self
        copy.comments = other.comments
        if case .group(let mine, let expanded) = kind, case .group(let theirs, _) = other.kind,
           mine.count == theirs.count {
            copy.kind = .group(children: zip(mine, theirs).map { $0.replacingComments(from: $1) },
                               isExpanded: expanded)
        }
        return copy
    }

    // MARK: Migration (session format < 43)

    /// Brings the comments of a session written before format 43 into the new model: every
    /// comment that names a group (`parentID`) leaves the timeline's list, its start becomes
    /// ABSOLUTE (`+ the group's own absolute start`) and it joins that group's `comments`. The
    /// row is unchanged — it was already a base row of the group's band.
    ///
    /// The comments of the timeline itself pass through untouched. A comment whose group no longer
    /// exists (an orphan: invisible already, since a group that is gone has no band) is NOT carried
    /// along: it comes back in `orphans` for the caller to journal.
    ///
    /// Pure, and idempotent: a model with no `parentID` left comes out as it went in.
    static func migratingGroupComments(items: [SoundObject], comments: [TimelineComment])
        -> (items: [SoundObject], comments: [TimelineComment], orphans: [TimelineComment]) {

        guard comments.contains(where: { $0.parentID != nil }) else { return (items, comments, []) }

        var pending: [UUID: [TimelineComment]] = [:]
        var free: [TimelineComment] = []
        for c in comments {
            if let p = c.parentID { pending[p, default: []].append(c) } else { free.append(c) }
        }

        func walk(_ list: [SoundObject]) -> [SoundObject] {
            list.map { o in
                var g = o
                if case .group(let children, let expanded) = g.kind {
                    g.kind = .group(children: walk(children), isExpanded: expanded)
                }
                if let mine = pending.removeValue(forKey: g.id) {
                    for var c in mine {
                        c.startTime += g.startTime
                        c.parentID = nil
                        g.comments.append(c)
                    }
                }
                return g
            }
        }
        let migrated = walk(items)
        let orphans = pending.values.flatMap { $0 }
        return (migrated, free, orphans)
    }
}


extension TimelineComment {
    /// The notes of two pieces joined at `junction`. The left list leads and keeps its identities; a
    /// note of the right list that is the TWIN of one of the left's (same row, same start, same
    /// length — the copy a window-only cut gave the right half) is not added again: the pair stays one
    /// note, with the left's id, carrying the text and colour of the version the window of its
    /// half shows (it starts before the junction → the left's, otherwise the right's). Notes with no
    /// twin — everything a deep cut shared out, or a note moved since — are all kept, none lost.
    static func joined(_ l: [TimelineComment], _ r: [TimelineComment],
                        junction: Double) -> [TimelineComment] {
        var out: [TimelineComment] = []
        var taken = Set<UUID>()
        for lc in l {
            let twin = r.first { rc in
                !taken.contains(rc.id) && rc.lane == lc.lane
                    && abs(rc.startTime - lc.startTime) < 1e-6 && abs(rc.duration - lc.duration) < 1e-6
            }
            guard let rc = twin else { out.append(lc); continue }
            taken.insert(rc.id)
            var kept = lc.startTime < junction ? lc : rc
            kept.id = lc.id
            out.append(kept)
        }
        out.append(contentsOf: r.filter { !taken.contains($0.id) })
        return out
    }
}
