import Foundation

// MARK: - The decisions that make a comment behave like an object (lot I)
//
// Each of these is one answer the user gave on 9 December 2026 to the questions of
// `docs/plan_retouches_2026-12-09_I_commentaires_objets.md`. They are constants rather than
// literals at their call sites so that reversing one is a one-line change.
enum CommentRules {
    /// Q-I5 — the edges of a comment attract the objects and the other comments (magnetism).
    static let commentsAreSnapTargets = true
    /// Q-I6 — ⌘A takes the comments of the frame as well.
    static let selectAllTakesComments = true
    /// Q-I8 — a row that holds ONLY comments, and is not selected, does not stop a container's
    /// window from shrinking or growing when a ripple runs inside it.
    static let commentRowsBlockWindowChange = false
}
