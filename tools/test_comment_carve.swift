import Foundation

// A range removed from the timeline, cutting a comment like an object (`CommentCrop.carve`). From `tools/`:
//
//     swiftc -parse-as-library -o /tmp/t_cc ../objekat/Shared/CommentCrop.swift test_comment_carve.swift && /tmp/t_cc

var failures = 0, total = 0
func check(_ ok: Bool, _ what: String) { total += 1; if !ok { failures += 1; print("FAIL: \(what)") } }

@main
struct Main {
    static func main() {
        let c: CommentCrop.Box = (2, 3)   // 2…5
        check(CommentCrop.carve(c, lo: 0, hi: 2) == nil, "a range ending at the start does not touch it")
        check(CommentCrop.carve(c, lo: 5, hi: 6) == nil, "a range starting at the end does not touch it")
        check(CommentCrop.carve(c, lo: 1, hi: 6) == .remove, "wholly inside: it goes")
        check(CommentCrop.carve(c, lo: 2, hi: 5) == .remove, "exactly its span: it goes")
        check(CommentCrop.carve(c, lo: 4, hi: 6) == .keep(start: 2, duration: 2), "over the end: the end is cut")
        check(CommentCrop.carve(c, lo: 1, hi: 3) == .keep(start: 3, duration: 2), "over the start: the start is cut")
        check(CommentCrop.carve(c, lo: 3, hi: 4) == .hole(left: 2, leftDuration: 1, right: 4, rightDuration: 1),
              "inside it: a hole, a piece on each side")
        check(CommentCrop.carve(c, lo: 2.02, hi: 6) == .remove, "a left piece under the floor goes with the rest")
        check(CommentCrop.carve(c, lo: 2.02, hi: 4) == .keep(start: 4, duration: 1),
              "a hole whose left piece is under the floor keeps the right one only")
        check(CommentCrop.carve(c, lo: 3, hi: 3) == nil, "an empty range does nothing")
        print("\(total - failures)/\(total) comment carve checks passed")
        exit(failures == 0 ? 0 : 1)
    }
}
