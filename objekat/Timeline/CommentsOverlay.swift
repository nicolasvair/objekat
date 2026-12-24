import SwiftUI

// MARK: - The comments laid on the timeline

/// A copy a ⌥ gesture is about to lay down: where it would land, as a box with no text.
struct CommentGhost: Identifiable {
    let comment: TimelineComment
    var id: UUID { comment.id }
    /// Where the ORIGINAL sits (absolute start, display row); `dx` / `dy` are the gesture's travel.
    let absStart: Double
    let displayLane: Int
    let dx: Double
    let dy: Double
}

/// The comments, drawn as ONE layer over the lanes.
///
/// A comment is NOT a sound object: it has no engine object behind it, it carries no matter, and
/// nothing plays it. It is a note left on the surface, over a passage, for whoever opens the
/// project next. What it does under the gestures is written above `TimelineComment`: a timeline
/// comment stays where it was put until somebody moves it, while a comment held by a GROUP behaves
/// like one of the group's children (a move or a copy carries it, a trim leaves it, a deep cut gives it
/// whole to the side where it starts). Under the hand it is a box like an object's (lot I).
///
/// Real views rather than a `Canvas`, unlike the markers, and for one reason: the text is
/// MARKDOWN, and it is edited in place. `AttributedString(markdown:)` gives the bold, the italic
/// and the code spans for free through `Text`, and a `Canvas` can draw a `Text` but cannot hold a
/// `TextEditor`. There are few comments, so the ZStack costs nothing here (the rule of thumb that
/// asks for a Canvas past ~100 items is about the BLOCKS).
struct CommentsOverlay: View {
    /// Already resolved for the screen — absolute start and display row, the frame counted
    /// (@see EditViewModel.visibleComments). A comment whose group is folded is simply not in this
    /// list: there is no row for it to be drawn on.
    let comments: [PlacedComment]
    let pixelsPerSecond: Double
    let rulerHeight: Double
    let laneStep: Double
    let blockHeight: Double
    var selected: Set<AnnotationSel> = []
    /// The comment being edited, if any (compared against `EditViewModel.renamingID`).
    var editingID: UUID? = nil
    /// commentID → the travel, in canvas px, of the GROUP a comment was laid in while that group
    /// is being carried. A comment stores its start and its row in its frame, so moving the group
    /// moves the comment — at the release. Until then the block travelled and the note stayed
    /// behind, over matter that is no longer under it. Empty outside a gesture.
    /// @see `TimelineView.commentPreviewOffsets`, `ObjectMarkersOverlay.Preview` (same defect,
    /// same cure, and the one place that holds the preview is the block's own).
    var previewOffsets: [UUID: CGSize] = [:]
    /// The copies a ⌥ gesture would lay down, drawn as hollow boxes at their landing place — the
    /// originals stay where they are. Empty outside such a gesture.
    var ghosts: [CommentGhost] = []
    /// nil = cancelled (Esc). Otherwise the new text.
    let onCommit: (UUID, String?) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(comments) { placed in
                let c = placed.comment
                let w = max(24, c.duration * pixelsPerSecond)
                // White unless it asked for a hue: a comment is not matter, and the palette it
                // would otherwise borrow from is the OBJECTS' (@see TimelineComment.colorIndex).
                let tint = c.colorIndex.map(ObjectColorPalette.color(at:)) ?? Color.white
                Group {
                    if editingID == c.id {
                        CommentEditor(initial: c.text) { onCommit(c.id, $0) }
                    } else {
                        rendered(c)
                    }
                }
                .frame(width: w, height: blockHeight, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 4).fill(tint.opacity(0.16)))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(selected.contains(.comment(c.id)) ? Color.accentColor : tint.opacity(0.7),
                                lineWidth: selected.contains(.comment(c.id)) ? 1.5 : 0.75)
                )
                // A comment must not stand in front of the object it talks about: it only takes the
                // mouse while it is being EDITED. Selecting it is the canvas's job, geometrically
                // (@see TimelineView.commentHit), like everything else here.
                // The part outside its group's window is veiled like a child's (@see
                // TimelineView.rangeMasksCanvas): the same dim, over the same side.
                .overlay(alignment: .topLeading) { veil(for: placed, width: w) }
                .allowsHitTesting(editingID == c.id)
                .offset(x: placed.absStart * pixelsPerSecond + (previewOffsets[c.id]?.width ?? 0),
                        y: rulerHeight + Double(placed.displayLane) * laneStep
                           + (previewOffsets[c.id]?.height ?? 0))
            }
            ForEach(ghosts) { g in
                let tint = g.comment.colorIndex.map(ObjectColorPalette.color(at:)) ?? Color.white
                RoundedRectangle(cornerRadius: 4)
                    .fill(tint.opacity(0.10))
                    .overlay(RoundedRectangle(cornerRadius: 4)
                        .stroke(tint.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                    .frame(width: max(24, g.comment.duration * pixelsPerSecond), height: blockHeight)
                    .allowsHitTesting(false)
                    .offset(x: g.absStart * pixelsPerSecond + g.dx,
                            y: rulerHeight + Double(g.displayLane) * laneStep + g.dy)
            }
        }
    }

    /// The dim of what lies outside the carrying group's window: before its start and after its end.
    @ViewBuilder
    private func veil(for placed: PlacedComment, width w: Double) -> some View {
        if let win = placed.window {
            let x0 = placed.absStart * pixelsPerSecond
            let before = max(0, min(w, win.lo * pixelsPerSecond - x0))
            let after  = max(0, min(w, x0 + w - win.hi * pixelsPerSecond))
            ZStack(alignment: .topLeading) {
                if before > 0 {
                    RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.28))
                        .frame(width: before, height: blockHeight)
                }
                if after > 0 {
                    RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.28))
                        .frame(width: after, height: blockHeight)
                        .offset(x: w - after)
                }
            }
            .frame(width: w, height: blockHeight, alignment: .topLeading)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func rendered(_ c: TimelineComment) -> some View {
        // Markdown that fails to parse is not an error to report: it is text somebody typed. It is
        // shown as it stands, which is also what any editor does with a stray asterisk.
        let attributed = (try? AttributedString(
            markdown: c.text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(c.text)
        Text(attributed)
            .font(.system(size: 10))
            .foregroundStyle(Color.primary.opacity(0.85))
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
    }
}

// MARK: - Editing a comment

/// The editor a double click opens over the comment. Same shape as `MarkerRenameField` — a
/// `@FocusState` cannot be handed around, so the field lives in the view that owns it — but a
/// `TextEditor` rather than a `TextField`, because a comment has several lines and a marker's name
/// has one.
private struct CommentEditor: View {
    let initial: String
    let onCommit: (String?) -> Void

    @State private var text: String = ""
    /// One way out, once — @see MarkerRenameField, same latch and same reason.
    @State private var done = false
    @FocusState private var focused: Bool

    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 10))
            .hiddenScrollBackgroundCompat()
            .padding(.horizontal, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(.regularMaterial))
            .focused($focused)
            // A TextEditor takes Return for itself — a comment has lines — so the commit is on ⌘Return
            // and on losing the focus, and Esc gives up. Same three ways out as anywhere else.
            .onExitCommand { finish(nil) }
            .onChangeCompat(of: focused) { _, now in if !now { finish(text) } }
            // Deselecting takes the editor away (@see EditViewModel.selectedAnnotation) and the
            // focus change above never arrives: the text is committed here instead, rather than
            // lost. The latch is what keeps the two from committing twice.
            .onDisappear { finish(text) }
            .onAppear {
                text = initial
                DispatchQueue.main.async { focused = true }
            }
            .overlay(alignment: .bottomTrailing) {
                Button { finish(text) } label: {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                .help(L("comment.validate.help"))
                .padding(2)
            }
    }

    private func finish(_ value: String?) {
        guard !done else { return }
        done = true
        onCommit(value)
    }
}
