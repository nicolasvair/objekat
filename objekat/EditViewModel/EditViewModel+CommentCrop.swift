import Foundation

// MARK: - Cropping comments by an edge (lot I, I6)
//
// One gesture for the comments an edge handle holds: the held comment and every other SELECTED comment take
// the same delta of that edge, each held back by its own floor (@see CommentCrop). In a mixed selection the
// trim of an OBJECT does the same to the selected comments (Q-I4) — the commit is shared
// (`commitEdgeTrim`), so the hand and the API door `debug.trim_drop` write the model the same way.

extension EditViewModel {

    /// A comment as a crop gesture sees it: its ABSOLUTE start and its length when the hand took hold.
    struct CommentCropAnchor: Equatable {
        let id: UUID
        let start: Double
        let duration: Double
        var box: CommentCrop.Box { (start, duration) }
    }

    /// The anchors of these comments (the ones that still exist), in the order given.
    func commentCropAnchors(_ ids: [UUID]) -> [CommentCropAnchor] {
        ids.compactMap { id in
            commentLocation(id: id).map { CommentCropAnchor(id: id, start: $0.comment.startTime,
                                                             duration: $0.comment.duration) }
        }
    }

    /// Moves `edge` of every anchored comment by `dt` — clamped by the tightest of them — and returns the
    /// delta really applied (nil if no comment is left to crop). The model is written from the ANCHORS, not
    /// from where the comments are now, so a gesture can call it on every frame with the hand's total travel.
    /// `pushesUndo`: one undo point for a one-shot call (the API); a gesture pushes its own, once.
    @discardableResult
    func cropComments(_ anchors: [CommentCropAnchor], edge: CommentCrop.Edge, dt: Double,
                      pushesUndo: Bool = true) -> Double? {
        let live = anchors.filter { commentLocation(id: $0.id) != nil }
        guard !live.isEmpty else { return nil }
        let applied = CommentCrop.clamped(dt, live.map(\.box), edge: edge)
        if pushesUndo {
            pushUndo()
            if abs(applied) < ZeroFloor.epsilon { _ = undoStack.popLast(); return applied }
        }
        for a in live {
            let b = CommentCrop.applied(a.box, edge: edge, dt: applied)
            _ = mutateComment(id: a.id) { $0.startTime = b.start; $0.duration = b.duration }
        }
        isDirty = true
        // A one-shot crop (the API) settles at once; a gesture settles on release (@see handleCommentDrag),
        // never frame by frame — a neighbour cut by a passing frame would not come back.
        if pushesUndo { resolveCommentOverlaps(live.map(\.id)) }
        return applied
    }

    /// The release of an object's edge gesture: ONE undo point for the objects AND the selected comments that
    /// were cropped with them by the same delta (Q-I4). `left` = a left trim (`d` = the edge's travel, the
    /// duration shrinks by as much), otherwise the right edge (`d` = the change of duration). The caller has
    /// already clamped `d` over objects and comments together and refused a null gesture.
    func commitEdgeTrim(left: Bool, objects: [UUID: (start: Double, duration: Double)],
                        comments: [CommentCropAnchor], d: Double) {
        pushUndo()
        withCrossfadeRefit(around: Set(objects.keys)) {
            for (id, a) in objects {
                if left { updateTrim(id: id, newStart: a.start + d, newDuration: a.duration - d) }
                else    { updateDuration(id: id, duration: a.duration + d) }
            }
        }
        for id in objects.keys { resolveOverlaps(for: id) }
        if !comments.isEmpty {
            cropComments(comments, edge: left ? .start : .end, dt: d, pushesUndo: false)
            resolveCommentOverlaps(comments.map(\.id))
        }
    }
}
