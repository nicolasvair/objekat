import CoreGraphics
import Foundation

// MARK: - Choosing cards in the signal view: the geometry, and nothing else
//
// No view here, no model, not even a card type of its own beyond an id and a rectangle — which is
// all the two rules below need. That is the point: the gestures that pick cards are the half of
// the feature an eye would otherwise have to check, and a unit with no dependency can be compiled
// on its own and asserted against with no screen (@see tools/test_synoptic_marquee.swift).

enum SynopticMarquee {

    /// What the two rules see of a card: where it is, and who it is.
    struct Card {
        let id: UUID
        let frame: CGRect
        init(id: UUID, frame: CGRect) { self.id = id; self.frame = frame }
    }

    /// Whether a drag that begins at `point` is a MARQUEE at all. It is not when the point is on a
    /// card (that drag is the card's own: reorder, move, copy) or on a `blocker` — the header card and
    /// the mix box of an FX link's block, which carry gestures of their own (the header's drag moves the
    /// whole block, the mix box's boxes are dragged for their value). A rectangle that started there
    /// would fight them for the same pixels. Frames are taken as they are laid: edges inclusive on the
    /// low side, as `CGRect.contains` has it.
    static func startsMarquee(at point: CGPoint, cards: [Card], blockers: [CGRect]) -> Bool {
        !cards.contains { $0.frame.contains(point) } && !blockers.contains { $0.contains(point) }
    }

    /// Brings a point of the gesture's SURFACE back into the CANVAS's own coordinates (the cards' frames
    /// live there). The surface is the canvas, its padding, and — when the visible area is larger than
    /// that — the empty space the scroll view lays round it, so that a drag may begin ANYWHERE in the
    /// view, not only on the canvas itself (a rectangle that started a little above Source, in the
    /// margin, used to be a drag of nothing).
    ///
    /// `surface` is the VISIBLE size (what the surface is at least as large as); the content, when it is
    /// the larger of the two, simply fills it and there is nothing to shift by. When it is the smaller,
    /// a surface laid with a centred alignment puts the padded canvas in the middle of the free room,
    /// and `centredX` / `centredY` say on which axis that is the case (an axis not centred hugs the
    /// leading / top edge). The result is NOT clamped: a point above or to the left of the canvas
    /// comes out negative, which `startsMarquee` and `touching` read as the plain geometry it is.
    static func canvasPoint(_ p: CGPoint, surface: CGSize, canvas: CGSize, pad: CGSize,
                            centredX: Bool, centredY: Bool) -> CGPoint {
        let freeX = centredX ? max(0, (surface.width - (canvas.width + 2 * pad.width)) / 2) : 0
        let freeY = centredY ? max(0, (surface.height - (canvas.height + 2 * pad.height)) / 2) : 0
        return CGPoint(x: p.x - pad.width - freeX, y: p.y - pad.height - freeY)
    }

    /// The same, with one padding on all four sides.
    static func canvasPoint(_ p: CGPoint, surface: CGSize, canvas: CGSize, pad: CGFloat,
                            centredX: Bool, centredY: Bool) -> CGPoint {
        canvasPoint(p, surface: surface, canvas: canvas, pad: CGSize(width: pad, height: pad),
                    centredX: centredX, centredY: centredY)
    }

    /// A MARQUEE takes every card it TOUCHES — a card half caught is caught. Containment was the
    /// first rule here (the clips' rubber band applies it, and on a canvas where parallel branches
    /// sit side by side it was meant to keep a rectangle drawn down one branch from sweeping up its
    /// neighbour); the hand said otherwise on the first day of use. A card is 124 pt wide in a
    /// narrow column, so asking for the whole of it means aiming AROUND it, and a rectangle one has
    /// to draw wider than the thing one wants is not a rectangle one aims — while what a brushed
    /// neighbour costs is one ⌘+click. So the two rules of this file agree now, and the only
    /// difference left between them is where the rectangle comes from.
    ///
    /// `rect` is taken standardised, so a rectangle drawn upwards or leftwards reads the same; a
    /// flat one (no width or no height) takes nothing, which is what a click that never travelled
    /// should do — and it is stated rather than left to `intersects`, which answers false for an
    /// empty rectangle by its own rule and not by ours.
    static func touching(_ rect: CGRect, cards: [Card]) -> [UUID] {
        let r = rect.standardized
        guard r.width > 0, r.height > 0 else { return [] }
        return cards.filter { r.intersects($0.frame) }.map(\.id)
    }

    /// ⇧+click GROWS the selection to the box that holds what was already taken plus the card
    /// aimed at, and everything that box touches comes with it. Word for word the clips' rule
    /// (@see EditViewModel.extendSelectionTo, which spans lane × time the same way) rather than a
    /// range along the chain: the signal view is a canvas, branches run side by side on it, and a
    /// hand that draws a diagonal across two branches means the two.
    ///
    /// Intersection here as in the marquee above, and for this one it was never in doubt: the box
    /// is DEDUCED from cards, so its edges fall ON them and never around them — containment would
    /// have dropped the two cards it is drawn FROM.
    ///
    /// An empty selection ⇒ the target alone, which is what ⇧ on a fresh canvas should do.
    static func boundingBox(of selected: Set<UUID>, extendedTo targetID: UUID,
                            cards: [Card]) -> [UUID] {
        guard let target = cards.first(where: { $0.id == targetID }) else { return [] }
        let held = cards.filter { selected.contains($0.id) }
        guard !held.isEmpty else { return [targetID] }
        let box = held.reduce(target.frame) { $0.union($1.frame) }
        return cards.filter { $0.frame.intersects(box) }.map(\.id)
    }
}
