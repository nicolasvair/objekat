import Foundation

// Two comments never lie on top of each other (18 December 2026): the overlap test of
// `resolveCommentOverlaps`, then the cut it hands to `CommentCrop.carve`. From `tools/`:
//
//     swiftc -parse-as-library -o /tmp/t_co ../objekat/Shared/CommentOverlap.swift ../objekat/Shared/CommentCrop.swift test_comment_overlap.swift && /tmp/t_co

var failures = 0, total = 0
func check(_ ok: Bool, _ what: String) { total += 1; if !ok { failures += 1; print("FAIL: \(what)") } }

@main
struct Main {
    static func main() {
        // The neighbour lies on 2…5.
        check(!CommentOverlap.covers(lo: 0, hi: 2, start: 2, duration: 3), "ending where it starts: no overlap")
        check(!CommentOverlap.covers(lo: 5, hi: 7, start: 2, duration: 3), "starting where it ends: no overlap")
        check(CommentOverlap.covers(lo: 4, hi: 7, start: 2, duration: 3), "over its end: overlap")
        check(CommentOverlap.covers(lo: 0, hi: 3, start: 2, duration: 3), "over its start: overlap")
        check(CommentOverlap.covers(lo: 3, hi: 4, start: 2, duration: 3), "inside it: overlap")
        check(CommentOverlap.covers(lo: 1, hi: 6, start: 2, duration: 3), "around it: overlap")
        check(!CommentOverlap.covers(lo: 3, hi: 3, start: 2, duration: 3), "an empty span covers nothing")
        // What the overlap then does (the carve, the object rule: the one laid wins).
        check(CommentCrop.carve((2, 3), lo: 4, hi: 7) == .keep(start: 2, duration: 2), "laid over its end: cut back")
        check(CommentCrop.carve((2, 3), lo: 1, hi: 6) == .remove, "laid over all of it: it goes")
        check(CommentCrop.carve((2, 3), lo: 3, hi: 4) == .hole(left: 2, leftDuration: 1, right: 4, rightDuration: 1),
              "laid inside it: split in two round it")
        print("\(total - failures)/\(total) comment overlap checks passed")
        exit(failures == 0 ? 0 : 1)
    }
}
