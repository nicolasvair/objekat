import SwiftUI

// Standalone test of the synoptic's width rule (I-PLG-22, `SynopticLayout.widening`): with room to spare the
// content takes 75 % of the visible width; already wider, it keeps its minimum widths; heights never move; the
// branches, wires, '+', drop zones and sends follow; the input and stems zones, and a card whose name is whole, keep
// their width.
//
//     swiftc -parse-as-library -o /tmp/t_fill \
//         ../objekat/Inspector/Synoptic/SynopticGraph.swift \
//         ../objekat/Inspector/Synoptic/SynopticPlusGesture.swift \
//         ../objekat/Inspector/Synoptic/SynopticPlusShortcuts.swift \
//         ../objekat/Inspector/Synoptic/SynopticWidthFlow.swift \
//         ../objekat/Inspector/Synoptic/SynopticLayout.swift test_synoptic_fill_width.swift \
//         && /tmp/t_fill

func L(_ key: String, _ args: CVarArg...) -> String { key }

var failures = 0
var total = 0
func check(_ ok: Bool, _ what: String) {
    total += 1
    if !ok { failures += 1; print("FAIL: \(what)") }
}
func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 1e-3 }

typealias S = SynopticLayout

func card(_ name: String) -> SynopticNode {
    SynopticNode(id: UUID(), kind: .plugin(SynopticPlugin(name: name, category: .eq)))
}
func series(_ kids: [SynopticNode]) -> SynopticNode { SynopticNode(id: UUID(), kind: .series(kids)) }
func parallel(_ kids: [SynopticNode]) -> SynopticNode { SynopticNode(id: UUID(), kind: .parallel(kids)) }
func bin(_ kids: [SynopticNode]) -> SynopticNode {
    var n = series(kids)
    n.fxLink = SynopticFXLink(blockID: n.id, name: "Bin", color: .blue, isDetached: false, isEnabled: true, memberCount: 1)
    return n
}

/// From the leftmost gutter to the right edge: what the 75 % is measured on.
func contentWidth(_ d: S.Diagram) -> CGFloat { d.canvasSize.width - 2 * S.margin }

/// What must hold of any placement: the '+' on the wires, inside their bands; the cards apart.
func checkCoherent(_ d: S.Diagram, _ label: String) {
    let pl = d.placement
    for z in pl.inserts {
        check(z.hoverRect.contains(z.center) && near(z.hoverRect.midX, z.center.x), "\(label): '+' centred in its band")
        check(pl.insertZone(at: z.center)?.key == z.key, "\(label): the hit test finds the '+' under the pointer")
        check(pl.cables.contains { near($0.from.x, z.center.x) && $0.from.y <= z.center.y + 1 && $0.to.y >= z.center.y - 1 },
              "\(label): a wire runs through the '+'")
    }
    for (i, a) in pl.cards.enumerated() {
        for b in pl.cards.dropFirst(i + 1) { check(!a.frame.intersects(b.frame), "\(label): cards apart") }
        check(pl.cables.contains { near($0.to.x, a.frame.midX) && near($0.to.y, a.frame.minY) }, "\(label): a wire enters each card")
        if let f = d.objectFrame { check(f.insetBy(dx: S.fxPad - 1e-3, dy: 0).contains(a.frame), "\(label): cards inside the frame") }
    }
    for s in pl.scopes { for g in pl.voiceGains { check(s.rect.minX <= g.center.x && g.center.x <= s.rect.maxX || pl.scopes.count > 1, "\(label): gains in the area") } }
    for c in d.sendCards {
        check(near(c.chain.exit.x, c.axisX) && near(c.lineRect.midX, c.axisX), "\(label): a send's chain on its axis")
        check(c.frame.maxX <= d.canvasSize.width - S.margin + 1e-3, "\(label): a send inside the canvas")
    }
}

@main
enum FillWidthTest {
    static func main() {
        let trunk = series([card("EQ"), parallel([series([card("Comp"), card("A long plugin name")]), series([]), bin([card("Verb")])]), card("Limiter")])
        let sendList = [SynopticSend(id: UUID(), name: "Reverb", enabled: true, levelDb: 0)]
        let roots: [(String, SynopticNode)] = [("empty", series([])), ("one card", series([card("EQ")])), ("branches", trunk),
                                               ("bin", series([bin([card("A"), parallel([series([card("B")]), series([card("C")])])])]))]
        for (name, root) in roots {
            for framed in [true, false] {
                for sends in [[], sendList] {
                    let label = "\(name)\(framed ? ", object" : ", stem")\(sends.isEmpty ? "" : ", sends")"
                    func lay(_ available: CGFloat?) -> S.Diagram {
                        S.diagram(for: root, audioFile: framed, araCardWidth: framed ? 140 : nil, mix: framed, stems: framed,
                                  input: framed, sends: sends, sendsEnabled: framed, objectFrame: framed, available: available)
                    }
                    let least = lay(nil), narrow = lay(contentWidth(least) / S.fillRatio - 1), wide = lay(1600)
                    check(near(narrow.canvasSize.width, least.canvasSize.width) && near(narrow.canvasSize.height, least.canvasSize.height),
                          "\(label): no room to spare, nothing moves")
                    check(zip(narrow.placement.cards, least.placement.cards).allSatisfy { near($0.frame.width, $1.frame.width) },
                          "\(label): no room to spare, the cards keep their width")
                    check(near(contentWidth(wide), 1600 * 0.75), "\(label): 75 % of the room, got \(contentWidth(wide))")
                    check(near(wide.canvasSize.height, least.canvasSize.height), "\(label): the height does not change")
                    check(zip(wide.placement.cards, least.placement.cards).allSatisfy {
                        near($0.frame.width, $1.frame.width) && near($0.frame.height, $1.frame.height) && near($0.frame.minY, $1.frame.minY) },
                          "\(label): a card whose name is whole keeps its width, on its line")
                    check(wide.inputZone.map { near($0.width, least.inputZone!.width) } ?? true, "\(label): the input zone keeps its width")
                    if framed { check(near(wide.stemsZone!.width, least.stemsZone!.width) && near(wide.stemsZone!.midX, wide.clipZone!.midX),
                                      "\(label): the stems zone keeps its width, centred") }
                    if let f = wide.objectFrame {
                        check(near(f.width, wide.audioZone!.width) && near(f.width, wide.clipZone!.width), "\(label): head and mixer keep the frame's width")
                    }
                    checkCoherent(least, label); checkCoherent(wide, label + ", wide")
                }
            }
        }
        // A name the minimum width cuts: its card takes the room its name needs, and no more.
        let long = SynopticPlugin(name: String(repeating: "Long name ", count: 8), category: .eq)
        let cut = series([SynopticNode(id: UUID(), kind: .plugin(long))])
        func width(_ available: CGFloat?) -> CGFloat { S.diagram(for: cut, objectFrame: false, available: available).placement.cards[0].frame.width }
        check(near(width(nil), S.audioZoneW) && S.wholeCardWidth(for: long) > S.audioZoneW, "a long name is cut at the minimum")
        check(near(width(4000), S.wholeCardWidth(for: long)), "with room, the card is as wide as its name, got \(width(4000))")
        check(S.widening(content: 300, available: nil) == 1 && S.widening(content: 300, available: 0) == 1, "an unknown room widens nothing")
        print(failures == 0 ? "OK — \(total) checks" : "\(failures) of \(total) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
