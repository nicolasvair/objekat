// The comments a GROUP carries (lot D, session format 43), asserted with no screen: the part of the
// design that has no view-model behind it — carrying a sub-tree in time, the migration of the
// sessions written before format 43, the shape of what is written, and the START rule of a cut.
//
// It has real model types behind it (`SoundObject`), so the compile line pulls in its dependency chain (the list
// of `test_cross_project_import.swift`, less what only the view-model types need, plus
// `GroupComments.swift`):
//
//     swiftc -parse-as-library \
//         ../objekat/SoundObject/SoundObject.swift \
//         ../objekat/Video/VideoFacet.swift \
//         ../objekat/Inspector/Synoptic/SynopticGraph.swift \
//         ../objekat/Inspector/Synoptic/SynopticWidthFlow.swift \
//         ../objekat/SoundObject/ChannelPick.swift \
//         ../objekat/Shared/SendChain.swift \
//         ../objekat/SoundObject/Automation.swift \
//         ../objekat/SoundObject/AutomationCurveMath.swift \
//         ../objekat/SoundObject/AutomationCurveShape.swift \
//         ../objekat/SoundObject/Marker.swift \
//         ../objekat/SoundObject/GroupComments.swift \
//         ../objekat/SoundObject/MidiExpressions.swift ../objekat/SoundObject/MidiSequenceWindow.swift \
//         ../objekat/Shared/LoopRetrim.swift \
//         ../objekat/App/LaunchArguments.swift \
//         ../objekat/SoundObject/ChannelMode.swift \
//         ../objekat/Shared/LaneEntryIndex.swift \
//         ../objekat/SoundObject/ConsolidateDefinition.swift \
//         ../objekat/SoundObject/FadeCurve.swift \
//         ../objekat/SoundObject/ComposedName.swift \
//         ../objekat/SoundObject/FXLink.swift \
//         ../objekat/SoundObject/SendPosition.swift \
//         ../objekat/SoundObject/SendMarkerAudit.swift \
//         ../objekat/Shared/ObjekatPalette.swift \
//         ../objekat/Shared/ObjectColorChoice.swift \
//         ../objekat/Shared/Localization.swift \
//         ../objekat/SoundObject/GainStage.swift ../objekat/SoundObject/DrawnGain.swift \
//         ../objekat/ControlMapping/ControlMapping.swift \
//         ../objekat/ControlMapping/MappableAction.swift \
//         ../objekat/ControlMapping/ControlTargetLaw.swift \
//         ../objekat/SoundObject/RecordInputs.swift \
//         ../objekat/SoundObject/PluginIDUniqueness.swift \
//         ../objekat/SoundObject/PluginIDReport.swift \
//         ../objekat/Shared/BridgeScope.swift \
//         ../objekat/Shared/ExtensionCanvasMemory.swift \
//         ../objekat/Shared/FootprintRules.swift \
//         ../objekat/Shared/CommentCrop.swift \
//         test_group_comments.swift \
//         -o /tmp/grpcom && /tmp/grpcom
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails: [String] = []
var total = 0

func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if ok { print("ok    " + label) }
    else { fails.append(label); print("FAIL  \(label)  \(detail)") }
}

func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

@main
enum GroupCommentsTest {
    static func main() {

        func clip(id: UUID = UUID(), startTime: Double, lane: Int = 0) -> SoundObject {
            SoundObject(id: id, startTime: startTime, duration: 4, lane: lane,
                        kind: .clip(filePath: "a.wav", sourceOffset: 0, fileDuration: 4,
                                    speedRatio: 1, isReversed: false))
        }

        func group(id: UUID = UUID(), startTime: Double, lane: Int = 0,
                   children: [SoundObject], comments: [TimelineComment] = []) -> SoundObject {
            var g = SoundObject(id: id, startTime: startTime, duration: 8, lane: lane,
                                kind: .group(children: children, isExpanded: true))
            g.comments = comments
            return g
        }

        func note(_ text: String, at t: Double, lane: Int = 0, parent: UUID? = nil) -> TimelineComment {
            TimelineComment(startTime: t, duration: 1, lane: lane, text: text, parentID: parent)
        }

        func children(_ o: SoundObject) -> [SoundObject] {
            if case .group(let c, _) = o.kind { return c }
            return []
        }

        // MARK: U1 — carrying a sub-tree in time

        do {
            let inner = group(startTime: 12, children: [clip(startTime: 12)],
                              comments: [note("inner", at: 13)])
            let outerKids = [clip(startTime: 10), inner]
            var list = outerKids
            SoundObject.shiftingStartTimes(&list, by: 5)
            check("U1 a child clip is shifted", near(list[0].startTime, 15))
            check("U1 a sub-group is shifted", near(list[1].startTime, 17))
            check("U1 the sub-group's grandchild is shifted", near(children(list[1])[0].startTime, 17))
            check("U1 the sub-group's own comment is shifted", near(list[1].comments[0].startTime, 18))
            check("U1 a comment keeps its row and length",
                  list[1].comments[0].lane == 0 && near(list[1].comments[0].duration, 1))
            var same = outerKids
            SoundObject.shiftingStartTimes(&same, by: 0)
            check("U1 a zero shift is the identity", same == outerKids)
        }

        // MARK: U2 — shiftContent leaves the object's own start alone

        do {
            var g = group(startTime: 20, children: [clip(startTime: 20),
                                                    group(startTime: 22, children: [],
                                                          comments: [note("deep", at: 23)])],
                          comments: [note("mine", at: 21)])
            g.shiftContent(by: -3)
            check("U2 the group's own start is NOT moved", near(g.startTime, 20))
            check("U2 its comment is", near(g.comments[0].startTime, 18))
            check("U2 its child is", near(children(g)[0].startTime, 17))
            check("U2 its sub-group's comment is", near(children(g)[1].comments[0].startTime, 20))
            var c = clip(startTime: 3)
            c.shiftContent(by: 5)
            check("U2 a clip has no content to carry", near(c.startTime, 3) && c.comments.isEmpty)
        }

        // MARK: U3 — migration (format < 43)

        do {
            let gID = UUID(), subID = UUID()
            let sub = group(id: subID, startTime: 14, children: [clip(startTime: 14)])
            let g = group(id: gID, startTime: 10, children: [clip(startTime: 10), sub])
            let timelineNote = note("free", at: 2, lane: 3)
            let inG = note("in g", at: 1.5, lane: 1, parent: gID)         // relative to g (10)
            let inSub = note("in sub", at: -0.5, lane: 0, parent: subID)  // relative to sub (14), below the group's in
            let orphan = note("orphan", at: 1, parent: UUID())
            let r = SoundObject.migratingGroupComments(items: [g], comments: [timelineNote, inG, inSub, orphan])
            check("U3 the timeline keeps only its own comment",
                  r.comments.count == 1 && r.comments[0].text == "free")
            check("U3 a timeline comment is untouched", r.comments[0] == timelineNote)
            let mg = r.items[0]
            check("U3 the group received its comment", mg.comments.count == 1 && mg.comments[0].text == "in g")
            check("U3 its start is now ABSOLUTE (relative + group start)", near(mg.comments[0].startTime, 11.5))
            check("U3 its row is unchanged", mg.comments[0].lane == 1)
            check("U3 its parentID is cleared", mg.comments[0].parentID == nil)
            check("U3 its id is kept", mg.comments[0].id == inG.id)
            let msub = children(mg)[1]
            check("U3 a sub-group receives its own", msub.comments.count == 1 && msub.comments[0].text == "in sub")
            check("U3 a negative relative time stays negative relative to the group (absolute 13.5)",
                  near(msub.comments[0].startTime, 13.5))
            check("U3 the orphan is reported", r.orphans.count == 1 && r.orphans[0].text == "orphan")
            check("U3 the orphan lands nowhere",
                  !mg.commentsInSubtree.contains { $0.text == "orphan" })
            // Idempotent: a migrated model migrates to itself.
            let again = SoundObject.migratingGroupComments(items: r.items, comments: r.comments)
            check("U3 idempotent", again.items == r.items && again.comments == r.comments && again.orphans.isEmpty)
            // A group that sits below zero (a negative start) keeps the arithmetic.
            let neg = group(startTime: -2, children: [])
            let rn = SoundObject.migratingGroupComments(items: [neg], comments: [note("n", at: 1, parent: neg.id)])
            check("U3 a group before zero: absolute = relative + start", near(rn.items[0].comments[0].startTime, -1))
        }

        // MARK: U4 — what is written

        do {
            let c = note("hello", at: 2, lane: 1, parent: UUID())
            let data = try! JSONEncoder().encode(c)
            let json = String(data: data, encoding: .utf8) ?? ""
            check("U4 parentID is never written", !json.contains("parentID"), json)
            let back = try! JSONDecoder().decode(TimelineComment.self, from: data)
            check("U4 a comment round-trips (minus the legacy parent)",
                  back.id == c.id && near(back.startTime, 2) && back.lane == 1 && back.text == "hello"
                  && back.parentID == nil)
            let legacy = "{\"startTime\":1,\"duration\":0,\"lane\":0,\"text\":\"x\",\"parentID\":\"\(UUID().uuidString)\"}"
            let old = try! JSONDecoder().decode(TimelineComment.self, from: Data(legacy.utf8))
            check("U4 a legacy comment still reads its parentID", old.parentID != nil)

            let plain = group(startTime: 0, children: [])
            let plainJSON = String(data: try! JSONEncoder().encode(plain), encoding: .utf8) ?? ""
            check("U4 a group with no comment writes no `comments` key", !plainJSON.contains("\"comments\""), plainJSON)
            let holder = group(startTime: 0, children: [], comments: [note("kept", at: 3)])
            let hd = try! JSONEncoder().encode(holder)
            let hb = try! JSONDecoder().decode(SoundObject.self, from: hd)
            check("U4 a group's comments round-trip", hb.comments.count == 1 && hb.comments[0].text == "kept")
            let bare = "{\"id\":\"\(UUID().uuidString)\",\"startTime\":0,\"duration\":1,\"lane\":0}"
            let nothing = try? JSONDecoder().decode(SoundObject.self, from: Data(bare.utf8))
            check("U4 an object written before the field decodes with none", nothing == nil || nothing!.comments.isEmpty)
        }

        // MARK: U5 — signature helpers and sidecar rewrite

        do {
            let a = group(startTime: 0, children: [clip(startTime: 0),
                                                   group(startTime: 1, children: [], comments: [note("deep", at: 1)])],
                          comments: [note("top", at: 0)])
            let s = a.strippingComments
            check("U5 strippingComments empties every depth",
                  s.commentsInSubtree.isEmpty && !a.commentsInSubtree.isEmpty)
            check("U5 commentsInSubtree counts every depth", a.commentsInSubtree.count == 2)
            var b = a.strippingComments
            b.comments = [note("new top", at: 5)]
            let laid = a.strippingComments.replacingComments(from: a)
            check("U5 replacingComments lays the notes back, position by position", laid == a)
            let other = a.strippingComments.replacingComments(from: b)
            check("U5 …and takes the other tree's", other.comments.count == 1 && other.comments[0].text == "new top")
            let odd = group(startTime: 0, children: [clip(startTime: 0)])
            check("U5 a shape that does not match leaves the tree as it was",
                  odd.replacingComments(from: a).commentsInSubtree.count == 1)
        }

        // MARK: U6 — the START rule of a cut, copies, the span, time taken out and opened

        do {
            let l = note("left", at: 1), straddles = note("straddles", at: 3), r = note("right", at: 5), on = note("on", at: 4)
            let p = [l, straddles, r, on].partitioned(at: 4)
            check("U6 start < t goes left", p.left.map(\.text) == ["left", "straddles"])
            check("U6 start >= t goes right (a comment exactly on the cut)", p.right.map(\.text) == ["right", "on"])
            check("U6 a straddling note is kept whole",
                  p.left[1].duration == straddles.duration && near(p.left[1].startTime, 3))
            check("U6 the two halves are a partition", p.left.count + p.right.count == 4)

            let g = group(startTime: 10, children: [], comments: [note("a", at: 11), note("b", at: 12)])
            let cp = g.copiedComments(shiftedBy: 20)
            check("U6 a copy is shifted", near(cp[0].startTime, 31) && near(cp[1].startTime, 32))
            check("U6 a copy has fresh ids", cp[0].id != g.comments[0].id && cp[1].id != g.comments[1].id
                  && cp[0].id != cp[1].id)
            check("U6 the original is untouched", near(g.comments[0].startTime, 11))
            check("U6 text and row travel", cp[0].text == "a" && cp[0].lane == 0)

            let span = [note("x", at: 1), note("y", at: 2), note("z", at: 3)].inSpan(2, 3)
            check("U6 inSpan is [lo, hi)", span.map(\.text) == ["y"])

            // Time taken out / opened now reaches every comment of the list it is handed: a group's
            // list is its own, the `parentID` filter is gone.
            var tagged = note("tagged", at: 6); tagged.parentID = UUID()
            let spl = [note("before", at: 1), note("inside", at: 3), tagged].splicedInTime(removing: 2, to: 4)
            check("U6 splice: before stays, inside goes, after slides back",
                  spl.map(\.text) == ["before", "tagged"] && near(spl[1].startTime, 4))
            let ins = [note("before", at: 1), note("after", at: 5)].insertingTime(at: 2, length: 10)
            check("U6 insert: before stays, after slides", near(ins[0].startTime, 1) && near(ins[1].startTime, 15))
            check("U6 fresh ids", [l, r].withFreshIDs.allSatisfy { c in c.id != l.id && c.id != r.id })
        }

        // MARK: U7 — the rectangular rules over footprints (lot I)

        do {
            func fp(_ start: Double, _ end: Double, lane: Int, comment: Bool = false,
                    bus: Bool = false) -> TimelineFootprint {
                TimelineFootprint(id: UUID(), isComment: comment, absStart: start, absEnd: end,
                                  displayLane: lane, parentID: nil, isInfiniteBus: bus)
            }
            let obj = fp(2, 4, lane: 0)
            let inNote = fp(3, 5, lane: 1, comment: true)
            let touching = fp(4, 6, lane: 0, comment: true)            // ends exactly on the right bound
            let overshoot = fp(4, 6.000000001, lane: 0, comment: true) // overshoots by a hair
            let wrongRow = fp(3, 5, lane: 5, comment: true)
            let all = [obj, inNote, touching, overshoot, wrongRow]
            let band = FootprintRules.enclosed(all, lo: 2, hi: 6, lanes: [0, 1])
            check("U7 enclosed: an object and comments in the rows", band.map(\.id) == [obj.id, inNote.id, touching.id])
            check("U7 enclosed: a comment touching the right bound is in, one overshooting by 1e-9 is not",
                  band.contains { $0.id == touching.id } && !band.contains { $0.id == overshoot.id })
            check("U7 enclosed: a row outside the zone is not", !band.contains { $0.id == wrongRow.id })
            check("U7 enclosed: the left bound is included",
                  FootprintRules.enclosed([fp(2, 3, lane: 0)], lo: 2, hi: 6, lanes: [0]).count == 1
                  && FootprintRules.enclosed([fp(1.999999999, 3, lane: 0)], lo: 2, hi: 6, lanes: [0]).isEmpty)

            let hit = FootprintRules.intersecting(all, timeMin: 4, timeMax: 5, laneMin: 0, laneMax: 1)
            check("U7 intersecting: open at both ends (a box ending on timeMin / starting on timeMax is out)",
                  hit.map(\.id) == [inNote.id, touching.id, overshoot.id].filter { id in hit.contains { $0.id == id } }
                  && !hit.contains { $0.id == obj.id } && hit.contains { $0.id == inNote.id })
            check("U7 intersecting: a row range excludes the others", !hit.contains { $0.id == wrongRow.id })

            let env = FootprintRules.envelope(of: [obj, inNote, wrongRow])
            check("U7 envelope: first start, last end, rows of objects AND comments",
                  env != nil && near(env!.start, 2) && near(env!.end, 5) && env!.laneLo == 0 && env!.laneHi == 5)
            let bus = fp(0, 1e9, lane: 9, bus: true)
            let env2 = FootprintRules.envelope(of: [obj, bus])
            check("U7 envelope: an infinite bus is left out", env2 != nil && near(env2!.end, 4) && env2!.laneHi == 0)
            check("U7 envelope: nothing but a bus -> nil", FootprintRules.envelope(of: [bus]) == nil)
            check("U7 envelope: nothing -> nil", FootprintRules.envelope(of: []) == nil)

            let sp = FootprintRules.split([obj, inNote, touching])
            check("U7 split tells objects from comments", sp.ids == [obj.id] && sp.comments == [inNote.id, touching.id])
        }

        // MARK: U8 — joining the notes of two healed halves (lot I, Q-I1)

        do {
            func n(_ text: String, _ start: Double, dur: Double = 1, lane: Int = 0) -> TimelineComment {
                TimelineComment(startTime: start, duration: dur, lane: lane, text: text)
            }
            func fresh(_ c: TimelineComment) -> TimelineComment { var x = c; x.id = UUID(); return x }
            // A window-only cut gave BOTH halves the same note, the right one under a fresh id.
            let orig = n("A", 5)
            let twin = fresh(orig)
            let both = TimelineComment.joined([orig], [twin], junction: 3)
            check("U8 twins: one note, the ORIGINAL id", both.count == 1 && both[0].id == orig.id, "\(both)")
            // Its text: the half whose window shows it (starts after the junction -> the right's version).
            var edited = twin; edited.text = "A, edited on the right"
            let j2 = TimelineComment.joined([orig], [edited], junction: 3)
            check("U8 starts after the junction: the right half's version, under the original id",
                  j2.count == 1 && j2[0].id == orig.id && j2[0].text == "A, edited on the right", "\(j2)")
            var editedLeft = orig; editedLeft.text = "A, edited on the left"
            let j3 = TimelineComment.joined([editedLeft], [twin], junction: 8)
            check("U8 starts before the junction: the left half's version",
                  j3.count == 1 && j3[0].text == "A, edited on the left", "\(j3)")
            // A deep cut shared the notes out: nothing is a twin, nothing is lost, the left leads.
            let l = n("L", 1), r = n("R", 6)
            let dj = TimelineComment.joined([l], [r], junction: 4)
            check("U8 no twins: all kept, left first", dj.map(\.text) == ["L", "R"])
            // Same place but another row is NOT a twin.
            let other = n("A", 5, lane: 2)
            check("U8 another row: not a twin", TimelineComment.joined([orig], [other], junction: 3).count == 2)
            // One twin per left note: two identical on the left take two of the right.
            let a1 = n("x", 5), a2 = n("x", 5)
            check("U8 each twin is taken once",
                  TimelineComment.joined([a1, a2], [fresh(a1)], junction: 3).count == 2)
        }

        // MARK: U9 — the crop of several comments by one edge (lot I, I6)

        do {
            let boxes: [CommentCrop.Box] = [(2, 1), (4, 0.4)]
            check("U9 end: the shortest sets the lower limit (0.05 - 0.4)",
                  near(CommentCrop.limits(boxes, edge: .end).lo, -0.35) && CommentCrop.limits(boxes, edge: .end).hi == .infinity)
            check("U9 end: clamped", near(CommentCrop.clamped(-0.6, boxes, edge: .end), -0.35)
                  && near(CommentCrop.clamped(0.5, boxes, edge: .end), 0.5))
            let ls = CommentCrop.limits(boxes, edge: .start)
            check("U9 start: floor at 0 from the earliest (-2), the minimum length from the shortest (0.35)",
                  near(ls.lo, -2) && near(ls.hi, 0.35))
            check("U9 start before 0: no extension at all", near(CommentCrop.limits([(-1, 2)], edge: .start).lo, 0))
            let b = CommentCrop.applied((2, 1), edge: .start, dt: 0.25)
            check("U9 applied start: the start advances, the end stays", near(b.start, 2.25) && near(b.duration, 0.75))
            let e = CommentCrop.applied((2, 1), edge: .end, dt: 0.5)
            check("U9 applied end: the length changes, the start stays", near(e.start, 2) && near(e.duration, 1.5))
            check("U9 no comment: no limit", CommentCrop.limits([], edge: .end).lo == -.infinity)
        }

        print("\(total - fails.count)/\(total) passed")
        exit(fails.isEmpty ? 0 : 1)
    }
}
