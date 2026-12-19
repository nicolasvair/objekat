// Disarming and re-arming a zone during a recording — `RecordArming` and what `RecordLoopPlanner` makes of it.
//
//     swiftc -parse-as-library ../objekat/SoundObject/RecordTakePlanner.swift ../objekat/SoundObject/RecordLoopPlanner.swift \
//         ../objekat/SoundObject/RecordArming.swift test_record_arming.swift -o /tmp/tra && /tmp/tra
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails = 0, total = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> Any = "") {
    total += 1
    if !ok { fails += 1; print("FAIL  \(name)   \(detail())") }
}
func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

@main
enum Run {
    static func main() {
        typealias P = RecordLoopPlanner
        var a = RecordArming()
        check("born armed and whole", a.isArmed && a.isWhole)
        let linear = [P.Segment(fileStart: 0, length: 10, timelineStart: 5)]
        check("untouched: the segments as they are", a.cut(linear, origin: 5) == linear)

        a.set(false, at: 8)
        check("disarmed", !a.isArmed && !a.isWhole)
        a.set(false, at: 9)
        check("a second disarm changes nothing", a.stretches.count == 1 && a.stretches[0].end == 8)
        a.set(true, at: 8.2)
        check("given back at once: never happened", a.isWhole)
        a.set(false, at: 8); a.set(true, at: 11)
        let two = a.cut(linear, origin: 5)
        check("two stretches, two pieces of one pass", two.count == 2 && two.allSatisfy { $0.pass == 0 }, two)
        check("the first ends at the disarm", near(two[0].fileStart, 0) && near(two[0].length, 3) && near(two[0].timelineStart, 5), two)
        check("the second begins at the re-arm", near(two[1].fileStart, 6) && near(two[1].length, 4) && near(two[1].timelineStart, 11), two)

        let kid = UUID()
        let plan = P.plan(windowStart: 0, windowEnd: 60, children: [.init(id: kid, start: 0, end: 60, lane: 0, isMuted: false)],
                          segments: two)
        check("side by side on one lane, both heard", plan.takes.map(\.lane) == [0, 0] && plan.takes.allSatisfy(\.audible), plan)
        check("the previous take goes down by ONE lane, muted", plan.shiftBy == 1 && plan.mutedIDs == [kid])

        // Through a loop [1, 3]: passes at clock 0-3 (from 0), 3-5, 5-7, 7-8.
        let loop = P.segments(journal: [.init(clock: 0, timeline: 0), .init(clock: 3, timeline: 1), .init(clock: 5, timeline: 1),
                                        .init(clock: 7, timeline: 1)], origin: 0, length: 8)
        check("four passes", loop.count == 4)
        var b = RecordArming()
        b.set(false, at: 2); b.set(true, at: 5.5)          // disarmed over the end of pass 0, all of pass 1, the start of pass 2
        let pieces = b.cut(loop, origin: 0)
        check("pass 1 gives nothing", pieces.map(\.pass) == [0, 2, 3], pieces)
        check("pass 2 begins where the head was at the re-arm", near(pieces[1].timelineStart, 1.5) && near(pieces[1].length, 1.5), pieces)
        let lp = P.plan(windowStart: 0, windowEnd: 60, children: [], segments: pieces)
        check("one lane per pass that gave something", lp.takes.map(\.lane) == [2, 1, 0] && lp.shiftBy == 3, lp)
        check("mute: only the last pass is heard", lp.takes.map(\.audible) == [false, false, true], lp)
        check("the passes keep their own numbers", lp.takes.map(\.pass) == [0, 2, 3])
        check("the file offsets follow", near(lp.takes[1].sourceOffset, 5.5) && near(lp.takes[2].sourceOffset, 7), lp)

        var c = RecordArming()
        c.set(false, at: 7.2); c.set(true, at: 7.8)        // twice in the last pass
        let last = P.plan(windowStart: 0, windowEnd: 60, children: [], segments: c.cut(loop, origin: 0))
        check("both pieces of the last pass are heard, on the top lane",
              last.takes.suffix(2).allSatisfy { $0.audible && $0.lane == 0 && $0.pass == 3 } && last.shiftBy == 4, last)

        var d = RecordArming()
        d.set(false, at: 0)
        check("disarmed from the first instant: nothing", d.cut(loop, origin: 0).isEmpty)
        check("... and a plan of nothing gives the mutes back",
              P.plan(windowStart: 0, windowEnd: 60, children: [.init(id: kid, start: 0, end: 1, lane: 0, isMuted: true)],
                     segments: [], mutedAtStart: [kid]).unmuteIDs == [kid])
        var e = RecordArming()
        e.set(false, at: 2); e.set(true, at: 4); e.set(false, at: 4.02)
        check("a stretch too short to be a gesture leaves no take", e.cut(loop, origin: 0).map(\.pass) == [0])
        var f = RecordArming()
        f.set(false, at: 3.01)
        check("a sliver of a pass at a disarm just after the wrap leaves no take", f.cut(loop, origin: 0).map(\.pass) == [0])

        print("\(total - fails)/\(total) OK")
        exit(fails == 0 ? 0 : 1)
    }
}
