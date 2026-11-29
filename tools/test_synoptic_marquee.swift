// Choosing cards in the signal view — the geometry, asserted with no screen.
//
// `SynopticMarquee` depends on nothing but CoreGraphics, which is the whole reason it is a unit of
// its own: the rectangle one drags and the box ⇧ deduces are the half of this feature that has no
// model behind it, and without this file they could only be checked by eye.
//
//     swiftc -parse-as-library \
//         ../objekat/Inspector/Synoptic/SynopticMarquee.swift test_synoptic_marquee.swift \
//         -o /tmp/marquee && /tmp/marquee
//
// Exit: 0 if every assertion passes, 1 otherwise.

import CoreGraphics
import Foundation

var fails: [String] = []
var total = 0

func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if ok { print("ok    " + label) }
    else { fails.append(label); print("FAIL  \(label)  \(detail)") }
}

/// A card's id, made readable: the test speaks of "a", "b"… and prints those names back.
let names = ["a", "b", "c", "d", "e"]
let ids = names.map { _ in UUID() }
func name(_ id: UUID) -> String { ids.firstIndex(of: id).map { names[$0] } ?? "?" }
func names(_ list: [UUID]) -> [String] { list.map(name).sorted() }

// A chain shaped like the real thing: a trunk (a, then a parallel of two branches b | c, then d),
// with the cards 124 × 30 as the layout lays them.
//
//        a          x 100…224   y  0…30
//     b     c       x  20…144 / 200…324   y 60…90
//        d          x 100…224   y 120…150
//        e          x 100…224   y 180…210   (far below, to check what a box does NOT take)
let cards = [
    SynopticMarquee.Card(id: ids[0], frame: CGRect(x: 100, y: 0, width: 124, height: 30)),
    SynopticMarquee.Card(id: ids[1], frame: CGRect(x: 20, y: 60, width: 124, height: 30)),
    SynopticMarquee.Card(id: ids[2], frame: CGRect(x: 200, y: 60, width: 124, height: 30)),
    SynopticMarquee.Card(id: ids[3], frame: CGRect(x: 100, y: 120, width: 124, height: 30)),
    SynopticMarquee.Card(id: ids[4], frame: CGRect(x: 100, y: 180, width: 124, height: 30)),
]

@main
enum MarqueeTest {
  static func main() {
    // MARK: - The marquee: every card it TOUCHES, a card half caught being caught

    check("a rectangle round nothing takes nothing",
          SynopticMarquee.touching(CGRect(x: 0, y: 220, width: 400, height: 40), cards: cards).isEmpty)

    check("a rectangle round one card takes it",
          names(SynopticMarquee.touching(CGRect(x: 90, y: -10, width: 150, height: 50), cards: cards)) == ["a"])

    check("a card merely brushed IS taken",
          names(SynopticMarquee.touching(CGRect(x: 90, y: -10, width: 150, height: 20), cards: cards)) == ["a"],
          "the rectangle stops at y=10 and a runs to y=30: 10 pt of it is enough")

    check("one point of a card is enough",
          names(SynopticMarquee.touching(CGRect(x: 223, y: 29, width: 40, height: 20), cards: cards)) == ["a"],
          "the corner alone: 1 pt × 1 pt of a, which is exactly what containment used to refuse")

    check("a rectangle down one branch takes the neighbour it crosses",
          names(SynopticMarquee.touching(CGRect(x: 10, y: 50, width: 210, height: 90), cards: cards))
            == ["b", "c", "d"],
          "the accepted cost of touching: c is brushed at x=200, and ⌘+click is what undoes it")

    check("a branch reached and its neighbour untouched",
          names(SynopticMarquee.touching(CGRect(x: 10, y: 50, width: 150, height: 50), cards: cards)) == ["b"],
          "b runs to x=144 and c starts at x=200: nothing is brushed, so nothing else is taken")

    check("a wide rectangle takes both branches",
          names(SynopticMarquee.touching(CGRect(x: 0, y: 50, width: 400, height: 50), cards: cards)) == ["b", "c"])

    check("a rectangle over the whole canvas takes everything",
          names(SynopticMarquee.touching(CGRect(x: -10, y: -10, width: 500, height: 300), cards: cards))
            == ["a", "b", "c", "d", "e"])

    // Drawn the other way: upwards and leftwards, the same rectangle.
    let downRight = SynopticMarquee.touching(CGRect(x: 0, y: 50, width: 400, height: 50), cards: cards)
    let upLeft    = SynopticMarquee.touching(CGRect(x: 400, y: 100, width: -400, height: -50), cards: cards)
    check("drawn upwards and leftwards reads the same", names(downRight) == names(upLeft))

    check("a rectangle with no width takes nothing",
          SynopticMarquee.touching(CGRect(x: 100, y: 0, width: 0, height: 300), cards: cards).isEmpty,
          "a click that never travelled chooses nothing, however many cards that line crosses")
    check("a rectangle with no height takes nothing",
          SynopticMarquee.touching(CGRect(x: 0, y: 15, width: 400, height: 0), cards: cards).isEmpty)

    check("a card exactly the rectangle's size is taken",
          names(SynopticMarquee.touching(CGRect(x: 100, y: 0, width: 124, height: 30), cards: cards)) == ["a"])

    check("a rectangle INSIDE a card takes it",
          names(SynopticMarquee.touching(CGRect(x: 140, y: 10, width: 20, height: 10), cards: cards)) == ["a"],
          "the short drag one makes over a single card, which containment answered with nothing")

    // MARK: - ⇧: the bounding box, and what it sweeps up on the way

    check("⇧ on an empty selection takes the target alone",
          names(SynopticMarquee.boundingBox(of: [], extendedTo: ids[0], cards: cards)) == ["a"])

    check("⇧ on an unknown card takes nothing",
          SynopticMarquee.boundingBox(of: [ids[0]], extendedTo: UUID(), cards: cards).isEmpty)

    check("⇧ from a to d takes what is between, branches included",
          names(SynopticMarquee.boundingBox(of: [ids[0]], extendedTo: ids[3], cards: cards))
            == ["a", "b", "c", "d"],
          "the box a→d spans x 20…324, so it crosses both branches — and that IS the rule")

    check("⇧ from a to d does not reach e",
          !SynopticMarquee.boundingBox(of: [ids[0]], extendedTo: ids[3], cards: cards).contains(ids[4]))

    check("⇧ from b to c takes the two branches and nothing above",
          names(SynopticMarquee.boundingBox(of: [ids[1]], extendedTo: ids[2], cards: cards)) == ["b", "c"],
          "the box spans y 60…90 only")

    check("⇧ onto a card already held changes nothing",
          names(SynopticMarquee.boundingBox(of: [ids[1], ids[2]], extendedTo: ids[1], cards: cards))
            == ["b", "c"])

    check("⇧ grows from the WHOLE selection, not from the last card",
          names(SynopticMarquee.boundingBox(of: [ids[0], ids[4]], extendedTo: ids[1], cards: cards))
            == ["a", "b", "c", "d", "e"],
          "a and e already span the canvas top to bottom")

    check("⇧ takes a card it merely touches",
          SynopticMarquee.boundingBox(of: [ids[1]], extendedTo: ids[2], cards: cards).count == 2,
          "intersection here, unlike the marquee: the box's edges fall ON the cards")

    // MARK: - Where a marquee may START: not on a card, not on a bin's header card or mix box

    // The header card (124 pt wide, straddling the top of a bin's body) and the mix box laid by the
    // layout: a drag that begins on them is theirs (the header moves the block, the mix box's boxes are
    // dragged for their value), never a rectangle's.
    let header = CGRect(x: 100, y: 240, width: 124, height: 30)
    let mix = CGRect(x: 87, y: 330, width: 150, height: 26)
    let blockers = [header, mix]

    check("a marquee may start on empty canvas",
          SynopticMarquee.startsMarquee(at: CGPoint(x: 400, y: 400), cards: cards, blockers: blockers))
    check("a marquee may start beside a block, on the body's own margin",
          SynopticMarquee.startsMarquee(at: CGPoint(x: 90, y: 280), cards: cards, blockers: blockers),
          "the body is neither the header card nor the mix box")
    check("a marquee never starts on a card",
          !SynopticMarquee.startsMarquee(at: CGPoint(x: 150, y: 15), cards: cards, blockers: blockers))
    check("a marquee never starts on a bin's header card",
          !SynopticMarquee.startsMarquee(at: CGPoint(x: 150, y: 255), cards: cards, blockers: blockers))
    check("a marquee never starts on a bin's mix box",
          !SynopticMarquee.startsMarquee(at: CGPoint(x: 160, y: 343), cards: cards, blockers: blockers))
    check("just outside the header card a marquee may start again",
          SynopticMarquee.startsMarquee(at: CGPoint(x: 150, y: 271), cards: cards, blockers: blockers),
          "the card ends at y=270")
    check("with no blockers it is the cards' rule alone",
          SynopticMarquee.startsMarquee(at: CGPoint(x: 150, y: 255), cards: cards, blockers: []))

    // MARK: - From the surface to the canvas: the room round the chain belongs to the marquee too

    // The surface is the canvas + its padding, stretched to the visible area and centred in it by the
    // scroll view (measured: a 140 × 140 content in 300 × 360 sits at x 80, y 110). A point of the
    // gesture is brought back into the canvas's own coordinates; above or left of the canvas it is negative.
    func near(_ a: CGPoint, _ x: CGFloat, _ y: CGFloat) -> Bool { abs(a.x - x) < 1e-9 && abs(a.y - y) < 1e-9 }
    let canvas100 = CGSize(width: 100, height: 100)

    let tl = SynopticMarquee.canvasPoint(CGPoint(x: 30, y: 50), surface: CGSize(width: 300, height: 360),
                                         canvas: canvas100, pad: 20, centredX: false, centredY: false)
    check("top-left: the padding alone is taken off", near(tl, 10, 30), "\(tl)")

    let ctr = SynopticMarquee.canvasPoint(CGPoint(x: 100, y: 130), surface: CGSize(width: 300, height: 360),
                                          canvas: canvas100, pad: 20, centredX: true, centredY: true)
    check("centred: the canvas's corner (100, 130 in a 300 × 360 area) is its origin", near(ctr, 0, 0), "\(ctr)")

    let ctrAbove = SynopticMarquee.canvasPoint(CGPoint(x: 150, y: 10), surface: CGSize(width: 300, height: 360),
                                               canvas: canvas100, pad: 20, centredX: true, centredY: true)
    check("centred: a point near the top of the area is 120 pt above the canvas", near(ctrAbove, 50, -120),
          "\(ctrAbove)")

    let big = SynopticMarquee.canvasPoint(CGPoint(x: 20, y: 130), surface: CGSize(width: 300, height: 360),
                                          canvas: CGSize(width: 500, height: 100), pad: 20,
                                          centredX: true, centredY: true)
    check("content wider than the area: no shift on x, still centred on y", near(big, 0, 0), "\(big)")

    let tall = SynopticMarquee.canvasPoint(CGPoint(x: 100, y: 20), surface: CGSize(width: 300, height: 360),
                                           canvas: CGSize(width: 100, height: 700), pad: 20,
                                           centredX: true, centredY: true)
    check("content taller than the area: no shift on y, still centred on x", near(tall, 0, 0), "\(tall)")

    let both = SynopticMarquee.canvasPoint(CGPoint(x: 25, y: 45), surface: CGSize(width: 300, height: 360),
                                           canvas: CGSize(width: 800, height: 900), pad: 20,
                                           centredX: true, centredY: true)
    check("content larger on both axes: the padding alone", near(both, 5, 25), "\(both)")

    let p8 = SynopticMarquee.canvasPoint(CGPoint(x: 8, y: 8), surface: CGSize(width: 116, height: 116),
                                         canvas: canvas100, pad: 8, centredX: true, centredY: true)
    check("pad 8, surface exactly the padded canvas: (8, 8) is the origin", near(p8, 0, 0), "\(p8)")

    let p8c = SynopticMarquee.canvasPoint(CGPoint(x: 100, y: 130), surface: CGSize(width: 300, height: 360),
                                          canvas: canvas100, pad: 8, centredX: true, centredY: true)
    check("pad 8, centred in a larger area: the free room is counted after the padding",
          near(p8c, 0, 0), "\(p8c)   (300 - 116) / 2 + 8 = 100 ; (360 - 116) / 2 + 8 = 130")

    let emb = SynopticMarquee.canvasPoint(CGPoint(x: 8, y: 16), surface: CGSize(width: 116, height: 132),
                                          canvas: canvas100, pad: CGSize(width: 8, height: 16),
                                          centredX: true, centredY: true)
    check("an asymmetric padding (8 across, 16 down: the inspector's) is read per axis", near(emb, 0, 0), "\(emb)")

    let flat = SynopticMarquee.canvasPoint(CGPoint(x: 10, y: 10), surface: CGSize(width: 50, height: 50),
                                           canvas: canvas100, pad: 20, centredX: true, centredY: true)
    check("an area smaller than the content never shifts the point the wrong way", near(flat, -10, -10),
          "\(flat)")

    // MARK: - Beginning above Source or below Out, which is what all this is for

    // The canvas of the chain above reaches down to y = 210 (e's bottom): well below, there is still room.
    let canvasH: CGFloat = 210

    check("a marquee may start 40 pt ABOVE the canvas",
          SynopticMarquee.startsMarquee(at: CGPoint(x: 150, y: -40), cards: cards, blockers: blockers))
    check("a marquee may start below the canvas's last pixel",
          SynopticMarquee.startsMarquee(at: CGPoint(x: 150, y: canvasH + 60), cards: cards, blockers: blockers))
    check("a marquee may start to the left of the canvas, in the margin",
          SynopticMarquee.startsMarquee(at: CGPoint(x: -15, y: 15), cards: cards, blockers: blockers),
          "the margins left and right of the chain were dead as well")

    // End to end: a hand coming down 40 pt above the canvas on a centred surface, then through the chain.
    let begin = SynopticMarquee.canvasPoint(CGPoint(x: 160, y: 50), surface: CGSize(width: 300, height: 360),
                                            canvas: CGSize(width: 330, height: 200), pad: 20,
                                            centredX: true, centredY: true)
    check("the surface point above the canvas starts a marquee once brought back",
          begin.y < 0 && SynopticMarquee.startsMarquee(at: begin, cards: cards, blockers: blockers), "\(begin)")

    check("a rectangle from y = -40 down to card a takes a",
          names(SynopticMarquee.touching(CGRect(x: 90, y: -40, width: 150, height: 50), cards: cards)) == ["a"])
    check("a rectangle from y = -40 down through a and the branches takes them",
          names(SynopticMarquee.touching(CGRect(x: 0, y: -40, width: 400, height: 130), cards: cards))
            == ["a", "b", "c"])
    check("a rectangle drawn upwards, from below the last card to above the first, takes all",
          names(SynopticMarquee.touching(CGRect(x: 400, y: 260, width: -400, height: -320), cards: cards))
            == ["a", "b", "c", "d", "e"])
    check("a rectangle entirely above the canvas takes nothing",
          SynopticMarquee.touching(CGRect(x: 0, y: -60, width: 400, height: 50), cards: cards).isEmpty)
    check("a rectangle entirely below the canvas takes nothing",
          SynopticMarquee.touching(CGRect(x: 0, y: 260, width: 400, height: 50), cards: cards).isEmpty)

    // MARK: -

    print("")
    if fails.isEmpty {
        print("\(total) assertions, all pass")
        exit(0)
    } else {
        print("\(fails.count) FAILED: \(fails.joined(separator: " · "))")
        exit(1)
    }

  }
}
