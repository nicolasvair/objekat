// The export queue's arithmetic — asserted with no screen.
//
// `ExportQueue` depends on nothing but `RegionExportNaming.collisionKey` (no engine, no view-model,
// no localisation, no clock but the one it is handed). What is pinned down below is what the runner
// relies on: first in first out, strictly sequential; an element only ever moves forward through its
// states; two elements never write the same file (case and Unicode form included — APFS ignores
// both); a running element is cancelled, never removed; a pause keeps everything and starts nothing;
// and a failure is told ONCE, in one summary.
//
//     swiftc -parse-as-library \
//         ../objekat/Export/ExportQueue.swift ../objekat/Export/RegionExportNaming.swift \
//         ../objekat/Export/ExportNameTemplate.swift test_export_queue.swift \
//         -o /tmp/exportqueue && /tmp/exportqueue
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

typealias Q = ExportQueue<String>

func url(_ name: String, in folder: String = "/tmp/exports") -> URL {
    URL(fileURLWithPath: folder).appendingPathComponent(name)
}

func add(_ q: inout Q, _ name: String, files: [URL]? = nil, now: Date = Date()) -> Q.Item.ID {
    q.append(projectName: "P", label: name, plannedFiles: files ?? [url(name)], payload: "freeze-" + name, now: now)
}

let t0 = Date(timeIntervalSince1970: 1_000)
func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

let text = Q.SummaryText(failed: { "\($0) failed" }, cancelled: { "\($0) cancelled" })

@main
struct TestExportQueue {
  static func main() {
    // ── First in, first out ───────────────────────────────────────────────────────────────────────
    do {
        var q = Q()
        check("an empty queue is not active, has nothing unfinished",
              !q.isActive && !q.hasUnfinished && q.nextRunnable() == nil)
        let a = add(&q, "a.wav"), b = add(&q, "b.wav"), c = add(&q, "c.wav")
        check("the first added is the next to run", q.nextRunnable() == a)
        check("a queue with waiting elements is active", q.isActive && q.hasUnfinished)
        check("start refuses a second running element", q.start(a, now: at(1)) && !q.start(b, now: at(1)))
        check("nothing is runnable while one runs", q.nextRunnable() == nil)
        check("the running element carries its start date", q.item(a)?.startedAt == at(1))
        check("an element that ran is no longer waiting", q.position(of: a) == nil && q.position(of: b) == 0
              && q.position(of: c) == 1)
        check("finish returns the element with its payload",
              q.finish(a, outcome: .done, written: [url("a.wav")], now: at(2))?.payload == "freeze-a.wav")
        check("the finished element keeps its state and end date",
              q.item(a)?.state == .done && q.item(a)?.endedAt == at(2) && q.item(a)?.writtenURLs == [url("a.wav")])
        check("then the second is next", q.nextRunnable() == b)
        _ = q.start(b); _ = q.finish(b, outcome: .done)
        _ = q.start(c); _ = q.finish(c, outcome: .done)
        check("an exhausted queue is idle again", !q.isActive && !q.hasUnfinished && q.nextRunnable() == nil)
        check("the finished elements stay in the list in order",
              q.items.map(\.label) == ["a.wav", "b.wav", "c.wav"])
    }

    // ── Transitions ───────────────────────────────────────────────────────────────────────────────
    do {
        var q = Q()
        let a = add(&q, "a.wav"), b = add(&q, "b.wav")
        check("finish refuses a waiting element", q.finish(a, outcome: .done) == nil && q.item(a)?.state == .pending)
        check("start works once", q.start(a))
        check("start refuses an element already running", !q.start(a))
        check("finish ends it", q.finish(a, outcome: .failed("disk full")) != nil)
        check("a failure keeps its message", q.item(a)?.state == .failed("disk full")
              && q.item(a)?.failureMessage == "disk full")
        check("finish refuses an element already finished", q.finish(a, outcome: .done) == nil
              && q.item(a)?.state == .failed("disk full"))
        check("start refuses a finished element", !q.start(a))
        check("start refuses an unknown element", !q.start(UUID()))
        check("finish refuses an unknown element", q.finish(UUID(), outcome: .done) == nil)
        check("a failed element is not unfinished, the waiting one is", q.hasUnfinished && q.hasPending)
        _ = q.start(b); _ = q.finish(b, outcome: .cancelled)
        check("an element can end cancelled", q.item(b)?.state == .cancelled)
        check("the region lines are frozen at the end", {
            var r = Q(); let x = add(&r, "x"); _ = r.start(x)
            let lines = [Q.RegionOutcome(name: "A", file: url("A.wav"), state: .done),
                         Q.RegionOutcome(name: "B", file: url("B.wav"), state: .cancelled)]
            _ = r.finish(x, outcome: .cancelled, regionOutcomes: lines)
            return r.item(x)?.regionOutcomes == lines
        }())
    }

    // ── Collisions ────────────────────────────────────────────────────────────────────────────────
    do {
        var q = Q()
        let first = q.resolvingCollisions(files: [url("Mix.wav")])
        check("a free name is kept", first.files == [url("Mix.wav")] && first.renamed.isEmpty)
        _ = add(&q, "Mix.wav", files: first.files)

        let second = q.resolvingCollisions(files: [url("Mix.wav")])
        check("the same name takes (2)", second.files == [url("Mix (2).wav")], "\(second.files)")
        check("the rename is announced",
              second.renamed == [Q.Renamed(from: "Mix.wav", to: "Mix (2).wav")], "\(second.renamed)")
        _ = add(&q, "Mix (2).wav", files: second.files)

        let third = q.resolvingCollisions(files: [url("Mix.wav")])
        check("a third takes (3)", third.files == [url("Mix (3).wav")], "\(third.files)")

        let byCase = q.resolvingCollisions(files: [url("MIX.WAV")])
        check("case is ignored", byCase.files == [url("MIX (3).WAV")], "\(byCase.files)")

        let nfc = "Caf\u{00E9}.wav", nfd = "Cafe\u{0301}.wav"
        var r = Q()
        _ = add(&r, nfc, files: [url(nfc)])
        let byForm = r.resolvingCollisions(files: [url(nfd)])
        check("the Unicode form is ignored", byForm.renamed.count == 1, "\(byForm.files)")

        let elsewhere = q.resolvingCollisions(files: [url("Mix.wav", in: "/tmp/other")])
        check("another folder is another file", elsewhere.renamed.isEmpty)

        let extless = Q.resolveCollisions(files: [url("take")], against: [url("take")])
        check("a file with no extension takes the suffix at the end", extless.files == [url("take (2)")],
              "\(extless.files)")

        let inCall = Q.resolveCollisions(files: [url("a.wav"), url("a.wav"), url("A.wav")], against: [])
        check("two files of one call never end up equal",
              inCall.files == [url("a.wav"), url("a (2).wav"), url("A (3).wav")], "\(inCall.files)")

        let skipsTaken = Q.resolveCollisions(files: [url("a.wav")], against: [url("a.wav"), url("a (2).wav")])
        check("the suffix skips a name that is taken too", skipsTaken.files == [url("a (3).wav")],
              "\(skipsTaken.files)")

        var done = Q()
        let d = add(&done, "Mix.wav"); _ = done.start(d); _ = done.finish(d, outcome: .done)
        check("a finished element no longer reserves its file",
              done.resolvingCollisions(files: [url("Mix.wav")]).renamed.isEmpty)

        var running = Q()
        let ru = add(&running, "Mix.wav"); _ = running.start(ru)
        check("the running element still reserves its file",
              running.resolvingCollisions(files: [url("Mix.wav")]).files == [url("Mix (2).wav")])

        check("a render outside the queue is passed in and respected",
              Q().resolvingCollisions(files: [url("Mix.wav")], alsoAgainst: [url("Mix.wav")]).files
                  == [url("Mix (2).wav")])

        let batchVsSingle = q.resolvingCollisions(files: [url("Intro.wav"), url("Mix.wav"), url("Outro.wav")])
        check("a batch's files collide with a simple element's one by one",
              batchVsSingle.files == [url("Intro.wav"), url("Mix (3).wav"), url("Outro.wav")]
              && batchVsSingle.renamed.count == 1, "\(batchVsSingle.files)")
    }

    // ── Move ──────────────────────────────────────────────────────────────────────────────────────
    do {
        var q = Q()
        let a = add(&q, "a"), b = add(&q, "b"), c = add(&q, "c"), d = add(&q, "d")
        check("move to the front", q.move(c, toPendingIndex: 0) && q.pending.map(\.label) == ["c", "a", "b", "d"])
        check("move to the end", q.move(c, toPendingIndex: 3) && q.pending.map(\.label) == ["a", "b", "d", "c"])
        check("move to the same place changes nothing", q.move(b, toPendingIndex: 1)
              && q.pending.map(\.label) == ["a", "b", "d", "c"])
        check("a negative place is refused", !q.move(a, toPendingIndex: -1))
        check("a place past the end is refused", !q.move(a, toPendingIndex: 4) && q.pending.count == 4)
        check("an unknown element is refused", !q.move(UUID(), toPendingIndex: 0))
        _ = q.start(a)
        check("the running element cannot be moved", !q.move(a, toPendingIndex: 1))
        check("the waiting ones count from 0 without it", q.move(d, toPendingIndex: 0)
              && q.pending.map(\.label) == ["d", "b", "c"])
        check("the running element keeps its place", q.running?.id == a && q.nextRunnable() == nil)
        _ = q.finish(a, outcome: .done)
        check("a finished element cannot be moved", !q.move(a, toPendingIndex: 0))
        check("after the end the moved one is next", q.nextRunnable() == d)
        _ = d
    }

    // ── Remove ────────────────────────────────────────────────────────────────────────────────────
    do {
        var q = Q()
        let a = add(&q, "a"), b = add(&q, "b"), c = add(&q, "c")
        _ = q.start(a)
        if case .running = q.remove(a) { check("a running element is not removed", q.item(a) != nil) }
        else { check("a running element is not removed", false) }
        if case .removed(let it) = q.remove(b) { check("a waiting element is removed (payload handed back)",
                                                         it.payload == "freeze-b" && q.item(b) == nil) }
        else { check("a waiting element is removed", false) }
        if case .notFound = q.remove(UUID()) { check("an unknown element is reported", true) }
        else { check("an unknown element is reported", false) }
        _ = q.finish(a, outcome: .done)
        if case .removed = q.remove(a) { check("a finished element is removed", q.items.map(\.label) == ["c"]) }
        else { check("a finished element is removed", false) }
        _ = c
    }

    // ── Clear, cancel ─────────────────────────────────────────────────────────────────────────────
    do {
        var q = Q()
        let a = add(&q, "a"), _ = add(&q, "b"), _ = add(&q, "c")
        _ = q.start(a)
        let res = q.clear(cancelRunning: false)
        check("clear without cancel keeps the running element and drops the rest",
              q.items.map(\.label) == ["a"] && !res.cancelRunning && res.released.sorted() == ["freeze-b", "freeze-c"],
              "\(q.items.map(\.label)) \(res.released)")
        check("the kept element still runs", q.running?.id == a)

        let _ = add(&q, "d")
        let res2 = q.clear(cancelRunning: true)
        check("clear with cancel flags the running element and asks to cancel it",
              res2.cancelRunning && q.items.map(\.label) == ["a"] && q.item(a)?.discardWhenFinished == true,
              "\(q.items.map(\.label))")
        check("the flagged element is still there until its render ends", q.hasRunning)
        let ended = q.finish(a, outcome: .cancelled)
        check("it leaves the list when it ends", ended?.state == .cancelled && q.items.isEmpty && !q.hasUnfinished)

        var idle = Q(); let x = add(&idle, "x"); _ = idle.start(x); _ = idle.finish(x, outcome: .done)
        _ = add(&idle, "y")
        let res3 = idle.clear(cancelRunning: true)
        check("clear with nothing running asks for no cancel and empties everything",
              !res3.cancelRunning && idle.items.isEmpty && res3.released.count == 2)
    }

    // ── Cancelling the running element, then going on ─────────────────────────────────────────────
    do {
        var q = Q()
        let a = add(&q, "a"), b = add(&q, "b"), c = add(&q, "c")
        _ = q.start(a)
        _ = q.finish(a, outcome: .cancelled)
        check("a cancelled element does not stop the queue", q.nextRunnable() == b && q.isActive)
        _ = q.start(b); _ = q.finish(b, outcome: .done); _ = q.start(c); _ = q.finish(c, outcome: .done)
        check("the others ran", q.items.map(\.state) == [.cancelled, .done, .done])
    }

    // ── Pause ─────────────────────────────────────────────────────────────────────────────────────
    do {
        var q = Q()
        let a = add(&q, "a"), b = add(&q, "b")
        q.paused = true
        check("paused with waiting elements: nothing is runnable, the queue is NOT active, it is unfinished",
              q.nextRunnable() == nil && !q.isActive && q.hasUnfinished)
        q.paused = false
        _ = q.start(a)
        q.paused = true
        check("a running element still makes the queue active when paused", q.isActive)
        check("and the next does not start", q.nextRunnable() == nil)
        _ = q.finish(a, outcome: .done)
        check("paused after the running one ended: idle but unfinished", !q.isActive && q.hasUnfinished)
        q.paused = false
        check("resumed: the next one runs", q.nextRunnable() == b && q.isActive)
        check("a paused queue still takes new elements", { var p = Q(); p.paused = true; _ = add(&p, "z")
            return p.pending.count == 1 && !p.isActive }())
    }

    // ── Summary ───────────────────────────────────────────────────────────────────────────────────
    do {
        var none = Q()
        let a = add(&none, "a"); _ = none.start(a); _ = none.finish(a, outcome: .done)
        check("no failure, no summary", none.summary(localize: text) == nil && none.deferredFailures.isEmpty)

        var one = Q()
        let b = add(&one, "b.wav"); _ = one.start(b); _ = one.finish(b, outcome: .failed("folder gone"))
        let s1 = one.summary(localize: text)
        check("one failure: its line and the count", s1 == "1 failed\n• b.wav — folder gone", "\(s1 ?? "nil")")

        var many = Q()
        let c = add(&many, "c"), d = add(&many, "d"), e = add(&many, "e"), f = add(&many, "f")
        _ = many.start(c); _ = many.finish(c, outcome: .failed("one"))
        _ = many.start(d); _ = many.finish(d, outcome: .done)
        _ = many.start(e); _ = many.finish(e, outcome: .failed("two"))
        _ = many.start(f); _ = many.finish(f, outcome: .cancelled)
        let s2 = many.summary(localize: text)
        check("several failures: each line, then the cancelled count",
              s2 == "2 failed\n• c — one\n• e — two\n1 cancelled", "\(s2 ?? "nil")")
        check("deferredFailures lists the failed ones", many.deferredFailures.map(\.label) == ["c", "e"])
        many.markSummarized()
        check("a failure is told once", many.summary(localize: text) == nil && many.deferredFailures.isEmpty)

        var cancelledOnly = Q()
        let g = add(&cancelledOnly, "g"); _ = cancelledOnly.start(g); _ = cancelledOnly.finish(g, outcome: .cancelled)
        check("cancellations alone are not an error: no summary", cancelledOnly.summary(localize: text) == nil)

        many.markSummarized()
        let h = add(&many, "h"); _ = many.start(h); _ = many.finish(h, outcome: .failed("three"))
        check("a later failure is told in the next summary only",
              many.summary(localize: text) == "1 failed\n• h — three", "\(many.summary(localize: text) ?? "nil")")
    }

    // ── Details ───────────────────────────────────────────────────────────────────────────────────
    do {
        var q = Q()
        let a = q.append(projectName: "Song", label: "3 regions",
                         plannedFiles: [url("A.wav"), url("B.wav"), url("C.wav")],
                         renamed: [Q.Renamed(from: "A.wav", to: "A (2).wav")], payload: "p", now: at(5))
        check("an element keeps what it was given", q.item(a)?.projectName == "Song"
              && q.item(a)?.plannedFiles.count == 3 && q.item(a)?.renamed.count == 1 && q.item(a)?.addedAt == at(5))
        q.addWarning("source changed", to: a)
        check("a warning is kept without failing the element", q.item(a)?.warnings == ["source changed"]
              && q.item(a)?.state == .pending)
        check("the reserved files are the unfinished elements' files", q.reservedFiles.count == 3)
        _ = q.start(a)
        q.setRegionOutcomes([Q.RegionOutcome(name: "A", file: url("A.wav"), state: .done)], for: a)
        check("region lines can be updated while running", q.item(a)?.regionOutcomes.count == 1)
        _ = q.finish(a, outcome: .done)
        check("the reserved files are released at the end", q.reservedFiles.isEmpty)
    }

    print("\n\(total - fails.count)/\(total) passed")
    if !fails.isEmpty {
        print("FAILED: " + fails.joined(separator: "; "))
        exit(1)
    }
  }
}
