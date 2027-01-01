import SwiftUI

// Standalone geometry test of the signal view's OBJECT FRAME and of the '+' laid on the wire
// (docs/plan_synoptic_rework.md §B.2, §B.3, §B.5, §B.7):
//  - the frame runs from the head zone's top edge to the mixer's bottom edge; its left/right edges ARE the head
//    zone's and the mixer's (to the pixel, the FX link rule), its line is drawn inside so the outer edges
//    coincide; the chain sits fxPad inside; the stems and the sends lie outside; no frame for a stem / the
//    Main; the trims' 56 pt gaps are gone;
//  - every '+' sits ON the wire (the wire runs through it), knows the band whose hovering shows it, the
//    element a branch drag puts in parallel (D3), the gestures it offers, and what a gesture does;
//  - the audio zone folds to one row.
//
//     swiftc -parse-as-library -o /tmp/t_frame \
//         ../objekat/Inspector/Synoptic/SynopticGraph.swift \
//         ../objekat/Inspector/Synoptic/SynopticPlusGesture.swift \
//         ../objekat/Inspector/Synoptic/SynopticPlusShortcuts.swift \
//         ../objekat/Inspector/Synoptic/SynopticWidthFlow.swift \
//         ../objekat/Inspector/Synoptic/SynopticLayout.swift test_synoptic_object_frame.swift \
//         && /tmp/t_frame

func L(_ key: String, _ args: CVarArg...) -> String { key }

var failures = 0
var total = 0
func check(_ ok: Bool, _ what: String) {
    total += 1
    if !ok { failures += 1; print("FAIL: \(what)") }
}
func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 1e-6 }

func plug(_ name: String) -> SynopticNode { .plugin(SynopticPlugin(name: name, category: .utility)) }

/// True if the vertical segment x = `x`, `y0`…`y1` is covered by the union of the straight cables.
func wireCovers(_ pl: SynopticLayout.Placement, x: CGFloat, from y0: CGFloat, to y1: CGFloat) -> Bool {
    var y = y0
    while y <= y1 {
        let hit = pl.cables.contains { c in
            abs(c.from.x - x) < 0.01 && abs(c.to.x - x) < 0.01
                && min(c.from.y, c.to.y) - 0.01 <= y && y <= max(c.from.y, c.to.y) + 0.01
        }
        if !hit { return false }
        y += 0.5
    }
    return true
}

@main
struct Main {
    static func main() {
        let a = plug("A"), b = plug("B"), c = plug("C")
        let trunk = SynopticNode.series([a, b, c])

        // MARK: the frame
        func object(_ root: SynopticNode, midi: Bool = false, audio: Bool = true, ara: Bool = false,
                    sends: [SynopticSend] = [], expanded: Bool = true, frame: Bool = true,
                    mix: Bool = true, infinite: Bool = false,
                    received: Int = 0) -> SynopticLayout.Diagram {
            SynopticLayout.diagram(for: root, midi: midi, audioFile: audio && !midi,
                                   araCardWidth: ara ? SynopticLayout.araCardWidth(name: "Melodyne") : nil,
                                   mix: mix, stems: true, sends: sends, sendsEnabled: true,
                                   receivedRows: received, infiniteOption: infinite,
                                   objectFrame: frame, clipOptionsExpanded: expanded)
        }
        let wide = SynopticNode.series([a, .parallel([.series([b]), .series([c]), .series([plug("D")])])])
        let oneSend = [SynopticSend(id: UUID(), name: "Rev", enabled: true, levelDb: -6)]
        let cases: [(String, SynopticLayout.Diagram)] = [
            ("audio unfolded", object(trunk)), ("audio folded", object(trunk, expanded: false)),
            ("midi", object(trunk, midi: true)), ("midi folded", object(trunk, midi: true, expanded: false)),
            ("group (Source pill)", object(trunk, audio: false)),
            ("group infinite (bus head)", object(trunk, audio: false, infinite: true)),
            ("aux receiving (bus head)", object(trunk, audio: false, received: 2)),
            ("ara", object(trunk, ara: true)), ("ara folded", object(trunk, ara: true, expanded: false)),
            ("sends", object(trunk, sends: oneSend)),
            ("empty", object(.series([]))), ("empty group", object(.series([]), audio: false)),
            ("wide chain", object(wide)), ("wide chain group", object(wide, audio: false)),
        ]
        /// Equal to the pixel: the same value once rounded to a whole point AND to the half point (retina).
        func samePixel(_ x: CGFloat, _ y: CGFloat) -> Bool { abs(x - y) < 1e-9 }
        for (tag, d) in cases {
            guard let f = d.objectFrame, let clip = d.clipZone else { check(false, "\(tag): a frame and a mixer"); continue }
            let head = d.sourcePill
            // the head zone and the mixer ARE the frame's sides (the FX link rule): same left, same right, same width
            check(samePixel(head.minX, f.minX) && samePixel(head.maxX, f.maxX), "\(tag): the head's left/right edges are the frame's")
            check(samePixel(clip.minX, f.minX) && samePixel(clip.maxX, f.maxX), "\(tag): the mixer's left/right edges are the frame's")
            check(samePixel(head.width, clip.width), "\(tag): the head and the mixer have one width")
            // the frame's outline IS the boxes' outer outline: top = the head's top, bottom = the mixer's bottom
            check(samePixel(f.minY, head.minY), "\(tag): the frame's top edge is the head's top edge")
            check(samePixel(f.maxY, clip.maxY), "\(tag): the frame's bottom edge is the mixer's bottom edge")
            check(f.contains(head.insetBy(dx: 0.5, dy: 0.5)), "\(tag): the head sits inside the frame (its intro)")
            check(f.contains(clip.insetBy(dx: 0.5, dy: 0.5)), "\(tag): the mixer sits inside the frame (its outro)")
            // the head zone the view draws is that rect
            if let z = d.audioZone { check(z == head, "\(tag): the audio zone is the head rect") }
            if let z = d.midiZone {
                check(z == head, "\(tag): the MIDI zone is the head rect")
                if let s = d.instrumentSlots.first { check(samePixel(s.midX, f.midX) && f.contains(CGPoint(x: s.midX, y: f.minY)),
                                                   "\(tag): the instrument card is centred in the frame") }
            }
            if let z = d.busHeadZone { check(z == head, "\(tag): the bus head is the head rect") }
            // the stroke: inside the frame by half its line, so its OUTER edge is the boxes' outer edge
            let sr = SynopticLayout.objectFrameStrokeRect(f)
            check(samePixel(sr.minX - SynopticLayout.objectFrameLineWidth / 2, head.minX)
                  && samePixel(sr.maxX + SynopticLayout.objectFrameLineWidth / 2, head.maxX),
                  "\(tag): the frame's line's outer edge lies on the head's and the mixer's outer edge")
            // everything is centred on ONE axis: the frame's
            check(samePixel(head.midX, f.midX) && samePixel(clip.midX, f.midX), "\(tag): head and mixer on the frame's axis")
            check(samePixel(d.outPill.midX, f.midX), "\(tag): the stems on the frame's axis")
            if let p = d.postFaderPlus { check(samePixel(p.center.x, f.midX), "\(tag): the post-fader '+' on the axis") }
            for k in d.placement.cards {
                check(f.contains(k.frame), "\(tag): card \(k.plugin.name) inside the frame")
                check(k.frame.minX >= f.minX + SynopticLayout.fxPad - 1e-6 && k.frame.maxX <= f.maxX - SynopticLayout.fxPad + 1e-6,
                      "\(tag): card \(k.plugin.name) at least fxPad from the frame's sides")
            }
            for z in d.placement.inserts { check(f.contains(z.plusRect), "\(tag): every '+' of the chain is inside the frame") }
            if let r = d.araCard {
                check(f.contains(r) && r.minX >= f.minX + SynopticLayout.fxPad - 1e-6, "\(tag): the ARA card is inside the frame")
                check(samePixel(r.midX, f.midX), "\(tag): the ARA card on the axis")
            }
            check(!f.intersects(d.outPill), "\(tag): the stems lie outside the frame")
            for s in d.sendCards { check(!f.intersects(s.frame), "\(tag): a send box lies outside the frame") }
            check(d.canvasSize.width >= f.maxX + SynopticLayout.margin - 1e-6, "\(tag): the canvas holds the frame")
            check(f.minX >= SynopticLayout.margin - 1e-6, "\(tag): the frame is inside the margin")
            if let p = d.postFaderPlus { check(p.center.y > f.maxY, "\(tag): the post-fader '+' is outside the frame") }
            // the frame is as narrow as it can be: the widest of the chain + 2·fxPad, the head, the mixer
            let chainW = d.placement.cards.map(\.frame.maxX).max().map { $0 - d.placement.cards.map(\.frame.minX).min()! } ?? 0
            check(f.width >= chainW + 2 * SynopticLayout.fxPad - 1e-6, "\(tag): the frame holds the chain with its padding")
        }
        // A group's head line, the MIDI zone under it, one wire per instrument (I-MID-44, 46, 48)
        do {
            var block = SynopticNode.parallel([.series([b]), .series([]), .series([c])])
            block.isInstrumentBlock = true
            let root = SynopticNode.series([block, a])
            func group(_ r: SynopticNode, midi: Bool, above: Bool = false, tempo: Bool = false) -> SynopticLayout.Diagram {
                SynopticLayout.diagram(for: r, midi: midi, groupHead: true, playedAbove: above, mix: true, stems: true,
                                       tempoRow: tempo, objectFrame: true)
            }
            let au = group(trunk, midi: false)
            check(au.groupHead == au.sourcePill && au.midiZone == nil && au.instrumentSlots.isEmpty, "audio group: a head, no MIDI zone")
            check(samePixel(group(trunk, midi: false, tempo: true).sourcePill.height, au.sourcePill.height + SynopticLayout.tempoRowH),
                  "the group's own tempo: one more row in the head")
            let one = group(trunk, midi: true)
            check(one.midiZone!.minY == one.groupHead!.minY && one.midiZone!.width == one.objectFrame!.width && one.instrumentSlots[0].minY >= one.groupHead!.maxY, "MIDI group: one box, the head line then the instruments")
            check(one.instrumentSlots.count == 1 && samePixel(one.instrumentSlots[0].midX, one.midiZone!.midX), "one instrument: one slot, centred")
            let sub = group(trunk, midi: true, above: true)
            check(sub.instrumentSlots.isEmpty && sub.midiZone!.height < one.midiZone!.height, "a sub-group: no slot, a short zone")
            for (tag, d) in [("group", group(root, midi: true)), ("clip", object(root, midi: true))] {
                let z = d.midiZone!, s = d.instrumentSlots
                check(s.count == 3, "\(tag): a slot per branch, the empty one included")
                check(z.contains(d.instrumentPlus!) && d.instrumentPlus!.x - SynopticLayout.plusW / 2 > s.last!.maxX && d.instrumentPlus!.x + SynopticLayout.plusW / 2 < z.maxX, "\(tag): the '+' on the right of the last")
                check(samePixel(d.instrumentBacking!.minY, z.maxY) && d.instrumentBacking!.width == z.width, "\(tag): the branches' backing comes out of the zone")
                check(d.placement.cableDrops.allSatisfy { $0.rect.minY >= z.maxY - 1e-6 }, "\(tag): no effect is dropped on the zone")
                check(s.allSatisfy { z.contains($0) }, "\(tag): the slots are in the zone")
                check(zip(s, s.dropFirst()).allSatisfy { $0.maxX <= $1.minX + 1e-6 }, "\(tag): the slots do not overlap")
                let wires = d.placement.cables.filter { w in s.contains { samePixel($0.midX, w.from.x) } && samePixel(w.from.y, z.maxY) }
                check(wires.count == 3 && wires.allSatisfy { samePixel($0.from.x, $0.to.x) && $0.to.y > $0.from.y }, "\(tag): one straight wire down from each")
                check(d.placement.cards.allSatisfy { $0.frame.minY > z.maxY }, "\(tag): every effect is below the zone")
                check(d.placement.inserts.allSatisfy { $0.plusRect.minY >= z.maxY - 1e-6 }, "\(tag): no '+' over the zone")
                check(s.first.map { samePixel($0.midX, d.placement.cards.first { $0.plugin.name == "B" }!.frame.midX) } == true,
                      "\(tag): an instrument stands over its effects")
            }
        }
        // the frame's width follows the widest of its contents
        check(near(object(trunk, audio: false).objectFrame!.width, SynopticLayout.clipZoneW),
              "a narrow group: the frame is the mixer's width (the Source pill widens to it)")
        check(near(object(trunk).objectFrame!.width, SynopticLayout.audioZoneW), "an audio clip: the audio zone's width")
        let dw = object(wide)
        check(near(dw.objectFrame!.width, SynopticLayout.measure(wide).width + 2 * SynopticLayout.fxPad),
              "a chain wider than the boxes: chain + 2·fxPad, the boxes widen to it")
        // no frame for a stem / the Main (their popover has no object): the boxes keep their own widths
        let host = SynopticLayout.diagram(for: trunk, mix: false, stems: false)
        check(host.objectFrame == nil, "no frame for a bus host")
        check(near(host.sourcePill.width, SynopticLayout.sourceW), "no frame: the Source pill keeps its width")
        let noFrame = SynopticLayout.diagram(for: trunk, audioFile: true, mix: true, stems: true)
        check(noFrame.objectFrame == nil, "no frame unless asked (the interim default)")
        check(near(noFrame.clipZone!.width, SynopticLayout.clipZoneW), "no frame: the mixer keeps its width")
        // a frame without a mixer (not laid by the app, which frames hosts with a mixer only): the foot box is
        // the one the frame's bottom crosses, so it takes the frame's sides
        let footOnly = object(trunk, mix: false)
        check(samePixel(footOnly.outPill.minX, footOnly.objectFrame!.minX) && samePixel(footOnly.outPill.maxX, footOnly.objectFrame!.maxX)
              && samePixel(footOnly.objectFrame!.maxY, footOnly.outPill.maxY), "no mixer: the foot box takes the frame's sides")
        // the frame never moves the content DOWN
        let withF = object(trunk), withoutF = object(trunk, frame: false)
        check(zip(withF.placement.cards, withoutF.placement.cards).allSatisfy { near($0.frame.minY, $1.frame.minY) },
              "the frame never moves the content down")

        // MARK: no 56 pt gap: head → trunk and trunk → mixer are short wires through the trunk's own '+'
        let d = object(trunk)
        let ri = d.placement.inserts.filter { $0.seriesID == trunk.id }.sorted { $0.insertIndex < $1.insertIndex }
        check(ri.count == 4, "four '+' on a 3-entry trunk")
        let head = ri.first!, tail = ri.last!
        check(near(head.plusRect.minY - d.sourcePill.maxY, SynopticLayout.chainGap), "head zone -> head '+': chainGap, no trim gap")
        check(near(d.clipZone!.minY - tail.plusRect.maxY, SynopticLayout.chainGap), "tail '+' -> mixer: chainGap, no trim gap")
        check(d.sourcePill.maxY + 56 > head.plusRect.minY, "the old 56 pt gap is gone")
        let cx = d.sourcePill.midX
        check(wireCovers(d.placement, x: cx, from: d.sourcePill.maxY, to: d.placement.cards[0].frame.minY),
              "an unbroken wire from the head zone into the first card, through the head '+'")
        check(wireCovers(d.placement, x: cx, from: d.placement.cards[2].frame.maxY, to: d.clipZone!.minY),
              "an unbroken wire from the last card into the mixer, through the tail '+'")
        check(wireCovers(d.placement, x: cx, from: d.clipZone!.maxY, to: d.outPill.minY),
              "an unbroken wire mixer -> stems, through the post-fader '+'")
        for z in ri { check(wireCovers(d.placement, x: z.center.x, from: z.plusRect.minY, to: z.plusRect.maxY),
                            "the wire runs THROUGH '+' \(z.insertIndex)") }
        // the arrow belongs to the segment that ARRIVES: the wires that leave a '+' towards no element are plain
        check(d.placement.cables.contains { $0.style == .plain && near($0.from.y, d.sourcePill.maxY) },
              "head zone -> trunk: no arrow of its own")
        check(d.placement.cables.contains { $0.style == .connector && near($0.to.y, d.clipZone!.minY) },
              "the wire arrives at the mixer with an arrow")

        // MARK: the audio zone folds to one row
        let unf = object(trunk, expanded: true), fol = object(trunk, expanded: false)
        check(near(fol.audioZone!.height, SynopticLayout.audioZoneFoldedH) && fol.audioZoneFolded, "folded: one row")
        check(near(unf.audioZone!.height, SynopticLayout.audioZoneH) && !unf.audioZoneFolded,
              "unfolded: the zone (no stereo row: the channels are chosen on the wire)")
        check(near(unf.placement.cards[0].frame.minY - fol.placement.cards[0].frame.minY,
                   unf.audioZone!.height - fol.audioZone!.height), "folding moves the chain up by the difference")
        check(object(trunk, midi: true, expanded: false).audioZone == nil, "a MIDI clip has no audio zone to fold")

        // MARK: the '+': hover bands, D3 branch targets, roles, gestures
        for z in ri {
            check(z.hoverRect.contains(z.center), "'+' \(z.insertIndex): its hover band holds it")
            check(z.role == .trunk, "'+' \(z.insertIndex): the trunk's")
            check(!z.alwaysVisible, "'+' \(z.insertIndex): shown on hover only (the trunk is not empty)")
            check(d.placement.insertZone(at: z.center)?.key == z.key, "'+' \(z.insertIndex): the hit test finds it")
            check(d.plusTarget(at: z.center) == z.key, "'+' \(z.insertIndex): the diagram's hit test finds it")
            check(d.plusRect(for: z.key) == z.plusRect, "'+' \(z.insertIndex): the diagram finds its rect by key")
            for k in d.placement.cards { check(!z.hoverRect.intersects(k.frame.insetBy(dx: 0.5, dy: 0.5)),
                                               "'+' \(z.insertIndex): its band does not cover a card") }
        }
        check(ri[0].branchTargetID == a.id, "D3: the head '+' branches the FIRST element")
        check(ri[1].branchTargetID == b.id && ri[2].branchTargetID == c.id, "D3: a middle '+' branches the element UNDER it")
        check(ri[3].branchTargetID == c.id, "D3: the tail '+' branches the element ABOVE it")
        for z in ri {
            check(z.allowedGestures == [.gain, .gainPanMute, .branch, .send], "'+' \(z.insertIndex): the trunk offers everything")
            check(z.command(for: CGSize(width: 2, height: 1)) == .openBrowser(.series(trunk.id, z.insertIndex)), "click: the browser")
            check(z.command(for: CGSize(width: 40, height: 0)) == .insertGainStage(z.key, .gain), "right: a gain")
            check(z.command(for: CGSize(width: 90, height: 0)) == .insertGainStage(z.key, .gainPanMute), "far right: gain + pan + mute")
            check(z.command(for: CGSize(width: 60, height: 35)) == .branch(z.key), "down-right: the branch, at this '+'")
            check(z.command(for: CGSize(width: -40, height: 0)) == .send(z.sendSlot!), "left: a send at its slot")
            check(z.command(for: CGSize(width: 60, height: -35)) == .none, "up-right: nothing any more")
            check(d.command(for: z.key, translation: CGSize(width: 60, height: 35)) == .branch(z.key),
                  "the diagram dispatches the same command by key")
        }
        // the gestures each '+' offers, by key, as the canvas asks for its zones
        for z in ri { check(d.allowedGestures(for: z.key) == z.allowedGestures, "'+' \(z.insertIndex): allowed gestures by key") }
        check(d.allowedGestures(for: .postFader) == [.send], "the post-fader '+' by key: the send")
        check(d.allowedGestures(for: .series(UUID(), 0)).isEmpty, "a '+' that is gone: nothing")
        // off the wire, no '+'
        check(d.plusTarget(at: CGPoint(x: d.objectFrame!.minX + 1, y: ri[1].center.y)) == nil, "far left of the wire: no '+'")
        check(d.plusTarget(at: CGPoint(x: d.placement.cards[1].frame.midX, y: d.placement.cards[1].frame.midY)) == nil,
              "over a card: no '+'")
        check(d.alwaysVisiblePlusKeys.isEmpty, "nothing always shown on a full trunk")

        // An EMPTY chain: one '+', always shown; a branch there is an EMPTY branch (13 October 2026); a gain, a send.
        let empty = SynopticNode.series([])
        let de = object(empty)
        let ez = de.placement.inserts.filter { $0.seriesID == empty.id }
        check(ez.count == 1 && ez[0].seriesIsEmpty && ez[0].alwaysVisible, "an empty chain: one '+', always shown")
        check(de.alwaysVisiblePlusKeys == [ez[0].key], "the diagram lists it as always shown")
        check(ez[0].branchTargetID == nil && ez[0].allowedGestures.contains(.branch), "an empty chain: a branch offered (an empty one)")
        check(ez[0].command(for: CGSize(width: 60, height: 35)) == .branch(ez[0].key), "branch on an empty chain -> an empty branch there")
        check(ez[0].command(for: CGSize(width: 40, height: 0)) == .insertGainStage(ez[0].key, .gain), "an empty chain: a gain")
        check(ez[0].command(for: CGSize(width: -60, height: 0)) == .send(.input), "an empty chain: a send at the input (left)")
        check(wireCovers(de.placement, x: ez[0].center.x, from: de.sourcePill.maxY, to: de.clipZone!.minY),
              "an empty chain: the wire runs unbroken through its '+'")

        // A parallel: its branches' '+' are `.branch` (gain + branch, no send); a nested '+' wins the hit test.
        let p1 = plug("P1"), p2 = plug("P2")
        let vA = SynopticNode.series([p1]), vB = SynopticNode.series([p2]), vC = SynopticNode.series([])
        let par = SynopticNode.parallel([vA, vB, vC])
        let withPar = SynopticNode.series([a, par])
        let dp = object(withPar)
        for v in [vA, vB] {
            let zs = dp.placement.inserts.filter { $0.seriesID == v.id }
            check(zs.count == 2, "a one-card branch: two '+'")
            for z in zs {
                check(z.role == .branch && z.sendSlot == nil, "a branch's '+': no send")
                check(z.allowedGestures == [.gain, .gainPanMute, .branch], "a branch's '+': gain and branch")
                check(z.command(for: CGSize(width: -60, height: 0)) == .none, "a branch's '+': left (a send) does nothing")
                check(dp.plusTarget(at: z.center) == z.key, "a branch's '+' wins the hit test over the trunk round it")
            }
            check(zs.first { $0.insertIndex == 1 }?.branchTargetID == (v.id == vA.id ? p1.id : p2.id),
                  "a branch's tail '+' branches the element above it")
        }
        let vz = dp.placement.inserts.filter { $0.seriesID == vC.id }
        check(vz.count == 1 && vz[0].alwaysVisible && vz[0].allowedGestures.contains(.branch), "an empty branch: '+' always shown, an (empty) branch offered")
        let rz = dp.placement.inserts.filter { $0.seriesID == withPar.id }
        check(rz.first { $0.insertIndex == 1 }?.branchTargetID == par.id, "the '+' above a parallel branches the parallel")
        check(rz.first { $0.insertIndex == 2 }?.branchTargetID == par.id, "the tail '+' under a parallel branches it")
        // the old branch button's rule is untouched (the element AFTER the '+', nil at the tail)
        check(rz.first { $0.insertIndex == 2 }?.branchElementID == nil && rz.first { $0.insertIndex == 0 }?.branchElementID == a.id,
              "branchElementID keeps its old meaning until L8")

        // insertHoverRects follows inserts
        check(dp.placement.insertHoverRects == dp.placement.inserts.map(\.hoverRect), "insertHoverRects, in the order of inserts")

        // trunk slots
        check(SynopticSendSlot.forTrunkInsert(index: 0, count: 3) == .input, "head ≡ input")
        check(SynopticSendSlot.forTrunkInsert(index: 1, count: 3) == .chain(1), "middle ≡ chain(i)")
        check(SynopticSendSlot.forTrunkInsert(index: 3, count: 3) == .end, "tail ≡ the end")
        check(SynopticSendSlot.forTrunkInsert(index: 0, count: 0) == .input, "the one '+' of an empty trunk ≡ input")

        // --- the cable points (a channel choice is written on a cable, session format 31) -----------------
        do {
            let x = plug("X"), y = plug("Y")
            let va = SynopticNode.series([plug("P")]), vb = SynopticNode.series([])
            let par = SynopticNode.parallel([va, vb])
            let trunk = SynopticNode.series([x, par, y])
            let d = SynopticLayout.diagram(for: trunk)
            let cables = d.placement.cables
            func point(_ s: WireSource) -> [CablePoint?] { cables.filter { $0.carries == s }.map(\.point) }
            func draws(_ s: WireSource) -> [Bool] { cables.filter { $0.carries == s }.map(\.drawsPick) }

            check(point(.source) == [CablePoint(seriesID: trunk.id, index: 0)] && draws(.source) == [false],
                  "the wire from the head names the head point and draws no pick")
            check(point(.into(x.id)) == [CablePoint(seriesID: trunk.id, index: 0)] && draws(.into(x.id)) == [true],
                  "the head segment draws the head point's pick")
            check(point(.into(par.id)) == [CablePoint(seriesID: trunk.id, index: 1)] && draws(.into(par.id)) == [true],
                  "a cable between two elements is the point before the second")
            check(point(.into(y.id)) == [CablePoint(seriesID: trunk.id, index: 2)], "the third")
            check(point(.after(y.id)) == [CablePoint(seriesID: trunk.id, index: 3)] && draws(.after(y.id)) == [true],
                  "the tail names the series' count, and draws it (the mixer's own copy stays after)")
            check(point(.trunk).allSatisfy { $0 == nil } && point(.bus).allSatisfy { $0 == nil },
                  "the mixer's wires carry no point")
            // Parallel: the fork is the branch's head point, the merge its tail; the branch's own series draws.
            check(point(.into(va.id)) == [CablePoint(seriesID: va.id, index: 0)] && draws(.into(va.id)) == [false],
                  "the fork names the branch's head point and draws nothing")
            check(Set(point(.after(va.id)).compactMap { $0 }) == [CablePoint(seriesID: va.id, index: 1)]
                  && draws(.after(va.id)).allSatisfy { !$0 }, "the merge names the branch's tail point and draws nothing")
            check(Set(point(.into(vb.id)).compactMap { $0 }) == [CablePoint(seriesID: vb.id, index: 0)]
                  && draws(.into(vb.id)).filter { $0 }.count == 1,
                  "an empty branch draws its pick on its one wire (the fork only names the point)")
            // Every point of the chain is a cable some segment names, and exactly ONE segment draws it.
            var drawn: [CablePoint: Int] = [:]
            for c in cables where c.drawsPick { if let p = c.point { drawn[p, default: 0] += 1 } }
            check(drawn.values.allSatisfy { $0 == 1 }, "a pick is drawn on one segment only")
            check(drawn.keys.contains(CablePoint(seriesID: va.id, index: 0)) && drawn.keys.contains(CablePoint(seriesID: va.id, index: 1)),
                  "a branch with one card has its two points drawn")

            // A bin: the cable into it is the host's point; its inside names its own (the block's series).
            let k = plug("K")
            var block = SynopticNode.series([k])
            block.fxLink = SynopticFXLink(blockID: UUID(), name: "bin", color: .red, isDetached: false,
                                          isEnabled: true, memberCount: 2)
            let host = SynopticNode.series([block])
            let db = SynopticLayout.diagram(for: host).placement.cables
            func pts(_ s: WireSource) -> [CablePoint?] { db.filter { $0.carries == s }.map(\.point) }
            check(pts(.into(block.id)).contains(CablePoint(seriesID: host.id, index: 0))
                  && pts(.into(block.id)).contains(CablePoint(seriesID: block.id, index: 0)),
                  "into the bin: the host's cable, then the bin's own head")
            check(pts(.after(block.id)) == [CablePoint(seriesID: block.id, index: 1)] || pts(.after(block.id)).contains(CablePoint(seriesID: block.id, index: 1)),
                  "out of the bin: the bin's tail point")
            block.fxLink?.isFolded = true
            let folded = SynopticLayout.diagram(for: .series([block])).placement.cables
            check(folded.filter { $0.carries == .after(block.id) && !$0.drawsPick }.allSatisfy { $0.point == nil },
                  "a folded bin offers no point (its inside is not laid)")
        }

        // MARK: the 'input' zone of a recording zone: at the very top, outside the frame
        func zone(input: Bool, sends: [SynopticSend] = []) -> SynopticLayout.Diagram {
            SynopticLayout.diagram(for: trunk, mix: true, stems: true, input: input, sends: sends, sendsEnabled: true,
                                   objectFrame: true)
        }
        let plain = zone(input: false), rec = zone(input: true)
        check(plain.inputZone == nil, "no input zone unless asked")
        if let iz = rec.inputZone, let f = rec.objectFrame, let pf = plain.objectFrame {
            check(near(iz.minY, SynopticLayout.margin), "the input zone is at the top margin")
            check(near(iz.width, SynopticLayout.stemsZoneW) && near(iz.height, SynopticLayout.inputZoneH),
                  "the input zone has the stems zone's width and its own two-row height")
            check(near(iz.midX, f.midX), "the input zone is centred on the frame")
            check(iz.maxY < f.minY, "the input zone lies OUTSIDE the frame, above it")
            check(near(f.minY - iz.maxY, SynopticLayout.inputGap), "the frame starts an inputGap under the zone")
            let shift = SynopticLayout.inputZoneH + SynopticLayout.inputGap
            check(near(f.minY - pf.minY, shift) && near(f.height, pf.height) && near(f.width, pf.width),
                  "the frame moves down by the zone and the wire, and keeps its size")
            check(near(rec.canvasSize.height - plain.canvasSize.height, shift), "the canvas grows by the same amount")
            check(near(rec.outPill.minY - plain.outPill.minY, shift) && near(rec.clipZone!.minY - plain.clipZone!.minY, shift),
                  "everything under the head moves down together")
            check(zip(rec.placement.cards, plain.placement.cards).allSatisfy { near($0.frame.minY - $1.frame.minY, shift) },
                  "the cards move down together")
            check(near(rec.sourcePill.width, plain.sourcePill.width) && near(rec.sourcePill.minX, plain.sourcePill.minX),
                  "the head keeps its width and its place across")
            let wire = rec.placement.cables.filter { $0.carries == .recordInput }
            check(wire.count == 1 && near(wire[0].from.y, iz.maxY) && near(wire[0].to.y, f.minY)
                  && near(wire[0].from.x, iz.midX) && wire[0].style == .connector,
                  "ONE wire from the zone's foot to the frame's top")
            // the send columns follow (their taps are on the trunk, which moved)
            let withSends = zone(input: true, sends: oneSend)
            check(withSends.sendCards.count == 1 && withSends.sendCards[0].frame.minY > withSends.outPill.maxY,
                  "sends still lie under the stems with an input zone above")
        } else {
            check(false, "the input zone is laid")
        }
        // the wire's look follows the input: one wire for a mono input, two for a pair, neutral without
        var flow = SynopticWidthFlow.compute(root: trunk, sourceWidth: 2, channels: [:])
        check(flow.look(.recordInput) == nil, "no input: the wire keeps the neutral line")
        flow.recordInputWidth = 1
        check(flow.look(.recordInput)?.count == 1, "a mono input: one wire")
        flow.recordInputWidth = 2
        check(flow.look(.recordInput)?.count == 2 && flow.look(.recordInput)?.isOrange == false, "a stereo pair: two plain wires")

        // MARK: a consolidated instance's header row (docs/plan_consolidate_variant.md, INC 0a)
        // The content pill hangs ABOVE the frame, outside it, and the frame's head stays the audio zone.
        func instanceDiagram(header: Bool) -> SynopticLayout.Diagram {
            SynopticLayout.diagram(for: trunk, audioFile: true, mix: true, stems: true, sends: [], sendsEnabled: true,
                                   objectFrame: true, clipOptionsExpanded: true, contentHeader: header)
        }
        let bare = instanceDiagram(header: false), inst = instanceDiagram(header: true)
        check(bare.contentHeader == nil, "no header row for an ordinary clip")
        if let h = inst.contentHeader, let f = inst.objectFrame, let bf = bare.objectFrame, let az = inst.audioZone {
            check(near(h.minY, SynopticLayout.margin) && near(h.height, SynopticLayout.contentHeaderH),
                  "the header row is at the top margin and contentHeaderH tall")
            check(h.maxY < f.minY && near(f.minY - h.maxY, SynopticLayout.contentHeaderGap),
                  "it lies OUTSIDE the frame, a contentHeaderGap above it")
            check(h.width >= SynopticLayout.contentHeaderMinW && h.width >= f.width - 1e-6 && near(h.midX, f.midX),
                  "it is at least as wide as the frame and the min width, centred on the column")
            check(SynopticLayout.contentHeaderMinW >= SynopticLayout.contentPillW + SynopticLayout.contentHeaderGap
                  + SynopticLayout.contentSelectorW && h.width >= SynopticLayout.contentPillW
                  + SynopticLayout.contentHeaderGap + SynopticLayout.contentSelectorW - 1e-6,
                  "the header row holds the pill, a gap and the edits selector to its right")
            let shift = SynopticLayout.contentHeaderH + SynopticLayout.contentHeaderGap
            check(near(f.minY - bf.minY, shift) && near(f.height, bf.height) && near(f.width, bf.width),
                  "the frame moves down by the row and keeps its size")
            check(near(inst.canvasSize.height - bare.canvasSize.height, shift), "the canvas grows by the same amount")
            check(near(az.width, bf.width) && near(az.minY, f.minY), "the frame's head is the audio zone, as for a wav")
            check(near(inst.outPill.minY - bare.outPill.minY, shift) && near(inst.clipZone!.minY - bare.clipZone!.minY, shift),
                  "everything under the head moves down together")
        } else {
            check(false, "the header row, the frame and the audio zone are laid")
        }

        print(failures == 0 ? "ALL PASS (\(total) assertions)" : "failures: \(failures) of \(total)")
        exit(failures == 0 ? 0 : 1)
    }
}
