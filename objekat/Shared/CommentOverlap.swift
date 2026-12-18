import Foundation

/// The overlap test of `resolveCommentOverlaps`, alone so that `tools/test_comment_overlap.swift` can
/// assert it: a span [lo, hi) covers a comment when they share more than a hair (touching ends do not).
nonisolated enum CommentOverlap {
    static let epsilon = 1e-9

    static func covers(lo: Double, hi: Double, start: Double, duration: Double) -> Bool {
        hi - lo > epsilon && duration > epsilon
            && lo < start + duration - epsilon && hi > start + epsilon
    }
}
