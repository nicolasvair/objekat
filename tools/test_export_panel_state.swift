// The export window's logic — asserted with no screen.
//
// `ExportPanelState.swift` has no view, no view-model and no localisation behind it: which buttons are
// alive for a given state of the render and the queue (the table of the plan, row by row), how a key is
// inserted into a template field (in UTF-16, as AppKit counts), how the canonical template and the one
// the interface shows convert into each other, the live preview of the name, and where a dragged queue
// row lands.
//
//     swiftc -parse-as-library \
//         ../objekat/Export/ExportPanelState.swift ../objekat/Export/ExportNameTemplate.swift \
//         ../objekat/Export/RegionExportNaming.swift test_export_panel_state.swift \
//         -o /tmp/exportpanelstate && /tmp/exportpanelstate
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation
import CoreGraphics

var fails: [String] = []
var total = 0

func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if ok { print("ok    " + label) }
    else { fails.append(label); print("FAIL  \(label)  \(detail)") }
}

func eq<T: Equatable>(_ label: String, _ got: T, _ expected: T) {
    check(label, got == expected, "got \(got), expected \(expected)")
}

typealias B = ExportPanelButtons
typealias E = ExportTemplateEditing
typealias K = ExportNameTemplate.Key

func buttons(live: B.LiveRender = .none, active: Bool = false, running: Bool = false,
             paused: Bool = false, pending: Bool = false, items: Bool = false,
             canRun: Bool = true) -> B.Outputs {
    B.compute(B.Inputs(live: live, queueActive: active, queueHasRunning: running,
                       queuePaused: paused, queueHasPending: pending, queueHasItems: items,
                       canRun: canRun))
}

// The labels of the three interface languages, as the catalogue has them.
let fr: (K) -> String = { k in
    switch k {
    case .project: return "{projet}"; case .region: return "{région}"; case .n02: return "{n:02}"
    case .date: return "{date}"; case .time: return "{heure}"; case .format: return "{format}"
    case .rate: return "{fréq}"; case .bits: return "{bits}"
    }
}
let es: (K) -> String = { k in
    switch k {
    case .project: return "{proyecto}"; case .region: return "{región}"; case .n02: return "{n:02}"
    case .date: return "{fecha}"; case .time: return "{hora}"; case .format: return "{formato}"
    case .rate: return "{frec}"; case .bits: return "{bits}"
    }
}
let en: (K) -> String = { k in "{\(k.rawValue)}" }

let noon = Date(timeIntervalSince1970: 1_796_133_909)   // 2026-12-01 14:05:09 UTC
func ctx(region: String? = nil, number: Int? = nil, format: String = "WAV") -> ExportNameTemplate.Context {
    ExportNameTemplate.Context(project: "proj", region: region, number: number, date: noon,
                               timeZone: TimeZone(identifier: "UTC")!, format: format,
                               sampleRate: 44100, bitDepth: 24)
}

@main
enum ExportPanelStateTest {
  static func main() {

    // ───────────────────────────── THE BUTTONS ─────────────────────────────

    // Nothing runs, the queue is empty.
    let idle = buttons()
    check("idle: settings editable", !idle.settingsLocked)
    check("idle: Export on", idle.exportEnabled)
    check("idle: Add on", idle.addEnabled)
    check("idle: no queue column", !idle.showsQueueColumn)
    eq("idle: nothing to cancel", idle.cancelTarget, .none)
    eq("idle: no help", idle.exportHelp, .none)

    // Nothing to render: both buttons off, whatever the queue.
    let empty = buttons(canRun: false)
    check("no range: Export off", !empty.exportEnabled)
    check("no range: Add off", !empty.addEnabled)
    eq("no range: no queue help (the orange line says it)", empty.exportHelp, .none)

    // A queue that is over (done and failed elements stay in the list): editable, column shown.
    let over = buttons(items: true)
    check("queue over: settings editable", !over.settingsLocked)
    check("queue over: Export on", over.exportEnabled)
    check("queue over: Add on", over.addEnabled)
    check("queue over: the column stays", over.showsQueueColumn)
    eq("queue over: nothing to cancel", over.cancelTarget, .none)

    // A LIVE direct render.
    let direct = buttons(live: .direct, items: false)
    check("direct: settings locked", direct.settingsLocked)
    check("direct: Export off", !direct.exportEnabled)
    check("direct: Add off", !direct.addEnabled)
    eq("direct: Cancel = the render", direct.cancelTarget, .direct)
    check("direct: no queue column when the queue is empty", !direct.showsQueueColumn)
    eq("direct: no queue help (it is not the queue's doing)", direct.exportHelp, .none)

    // A LIVE background render, window reopened.
    let background = buttons(live: .background)
    check("background: settings locked", background.settingsLocked)
    check("background: Export off", !background.exportEnabled)
    check("background: Add off", !background.addEnabled)
    eq("background: Cancel = the render", background.cancelTarget, .direct)

    // A live render over a queue that still holds elements (paused): the column stays, the live render wins.
    let liveOverQueue = buttons(live: .direct, paused: true, pending: true, items: true)
    check("live over a paused queue: column shown", liveOverQueue.showsQueueColumn)
    eq("live over a paused queue: Cancel = the render", liveOverQueue.cancelTarget, .direct)
    check("live over a paused queue: locked", liveOverQueue.settingsLocked)

    // A queue element is rendering: settings stay EDITABLE (it renders from a frozen copy).
    let element = buttons(active: true, running: true, pending: true, items: true)
    check("element rendering: settings editable", !element.settingsLocked)
    check("element rendering: Add on", element.addEnabled)
    check("element rendering: Export off", !element.exportEnabled)
    eq("element rendering: help says the queue is active", element.exportHelp, .queueActive)
    eq("element rendering: Cancel = the element", element.cancelTarget, .item)
    check("element rendering: column shown", element.showsQueueColumn)
    let elementNoRange = buttons(active: true, running: true, items: true, canRun: false)
    check("element rendering, nothing to render: Add off", !elementNoRange.addEnabled)

    // Paused with nothing rendering: Export is ALIVE (it runs outside the queue, which waits).
    let pausedIdle = buttons(active: false, paused: true, pending: true, items: true)
    check("paused, nothing rendering: Export on", pausedIdle.exportEnabled)
    check("paused, nothing rendering: Add on", pausedIdle.addEnabled)
    check("paused, nothing rendering: editable", !pausedIdle.settingsLocked)
    eq("paused, nothing rendering: nothing to cancel", pausedIdle.cancelTarget, .none)
    eq("paused, nothing rendering: no help", pausedIdle.exportHelp, .none)

    // Paused, but an element is finishing its render: Export off again.
    let pausedFinishing = buttons(active: true, running: true, paused: true, pending: true, items: true)
    check("paused, an element finishing: Export off", !pausedFinishing.exportEnabled)
    eq("paused, an element finishing: Cancel = the element", pausedFinishing.cancelTarget, .item)
    eq("paused, an element finishing: help", pausedFinishing.exportHelp, .queueActive)

    // Waiting and not paused, nothing rendering yet (the runner starts it a turn later): Export off.
    let aboutToStart = buttons(active: true, pending: true, items: true)
    check("about to start: Export off", !aboutToStart.exportEnabled)
    eq("about to start: help", aboutToStart.exportHelp, .queueActive)
    eq("about to start: nothing to cancel yet", aboutToStart.cancelTarget, .none)

    // ───────────────────────────── INSERTING A KEY ─────────────────────────────

    var r = E.insert("{date}", into: "abc", selection: NSRange(location: 1, length: 0))
    eq("insert at the caret: text", r.text, "a{date}bc")
    eq("insert at the caret: caret after", r.caret, 1 + 6)

    r = E.insert("{date}", into: "abcdef", selection: NSRange(location: 1, length: 3))
    eq("insert over a selection replaces it", r.text, "a{date}ef")
    eq("insert over a selection: caret", r.caret, 7)

    r = E.insert("{date}", into: "abc", selection: nil)
    eq("no selection: at the end", r.text, "abc{date}")
    eq("no selection: caret", r.caret, 9)

    r = E.insert("{date}", into: "abc", selection: NSRange(location: NSNotFound, length: 0))
    eq("NSNotFound: at the end", r.text, "abc{date}")

    r = E.insert("{date}", into: "abc", selection: NSRange(location: 99, length: 0))
    eq("a caret past the end: at the end", r.text, "abc{date}")

    r = E.insert("{date}", into: "abc", selection: NSRange(location: 2, length: 50))
    eq("a selection running past the end is clamped", r.text, "ab{date}")

    r = E.insert("{date}", into: "", selection: NSRange(location: 0, length: 0))
    eq("empty field", r.text, "{date}")
    eq("empty field: caret", r.caret, 6)

    // UTF-16: "é" (1 unit, precomposed), "e\u{301}" (2 units), "😀" (2 units, a surrogate pair).
    r = E.insert("X", into: "é😀z", selection: NSRange(location: 3, length: 0))
    eq("after an emoji (UTF-16 offset 3)", r.text, "é😀Xz")
    eq("…caret", r.caret, 4)
    r = E.insert("X", into: "e\u{301}z", selection: NSRange(location: 2, length: 0))
    eq("after a decomposed accent (offset 2)", r.text, "e\u{301}Xz")
    r = E.insert("X", into: "😀z", selection: NSRange(location: 1, length: 0))
    check("inside a surrogate pair: moved onto the pair's edge, the string stays valid",
          r.text == "X😀z", "got \(r.text)")
    r = E.insert("{é}", into: "ab", selection: NSRange(location: 1, length: 0))
    eq("an inserted piece with an accent: the caret counts UTF-16 units", r.caret, 4)

    // ─────────────────── CANONICAL ↔ LOCALISED ───────────────────

    let canonical = "{project} - {region} {n:02} {date}_{time} {format}{rate}{bits}"
    for (name, labels) in [("fr", fr), ("en", en), ("es", es)] {
        let shown = E.displayed(canonical: canonical, label: labels)
        eq("\(name): shown → canonical round trip", E.canonical(fromDisplayed: shown), canonical)
    }
    eq("fr shows French keys",
       E.displayed(canonical: "{project} - {region}", label: fr), "{projet} - {région}")
    eq("es shows Spanish keys",
       E.displayed(canonical: "{rate}", label: es), "{frec}")
    eq("en shows the canonical keys",
       E.displayed(canonical: "{project}", label: en), "{project}")
    eq("a text typed in French is stored canonical",
       E.canonical(fromDisplayed: "{Projet} – {RÉGION}"), "{project} – {region}")
    eq("a text typed in Spanish is stored canonical",
       E.canonical(fromDisplayed: "{proyecto}_{fecha}"), "{project}_{date}")
    eq("a language's alias typed in another language is accepted",
       E.canonical(fromDisplayed: "{heure}"), "{time}")
    eq("an unknown key is kept as typed, both ways",
       E.displayed(canonical: "{project} {foo}", label: fr), "{projet} {foo}")
    eq("…and stored as typed", E.canonical(fromDisplayed: "{projet} {foo}"), "{project} {foo}")
    eq("a stray brace is text", E.displayed(canonical: "a{b", label: fr), "a{b")
    eq("canonical is idempotent", E.canonical(fromDisplayed: E.canonical(fromDisplayed: "{projet}")), "{project}")

    // ───────────────────────────── THE CHIPS ─────────────────────────────

    let all = E.chipKeys(regionsScope: true)
    eq("regions scope offers every key", all, K.allCases)
    let notRegions = E.chipKeys(regionsScope: false)
    check("outside the regions scope {region} and {n:02} are left out",
          !notRegions.contains(.region) && !notRegions.contains(.n02))
    eq("…the others stay, in order", notRegions, [.project, .date, .time, .format, .rate, .bits])

    // ───────────────────────────── THE PREVIEW ─────────────────────────────

    var p = E.preview(template: "{project} {date}", context: ctx(), fallback: "Export")
    eq("preview: name", p.name, "proj 2026-12-01")
    check("preview: nothing unknown, no fallback", p.unknownKeys.isEmpty && !p.fellBack)

    p = E.preview(template: "{project}_{foo}_{bar}_{foo}", context: ctx(), fallback: "Export")
    eq("unknown keys are listed once each, as typed", p.unknownKeys, ["foo", "bar"])
    eq("…and kept in the name", p.name, "proj_{foo}_{bar}_{foo}")

    p = E.preview(template: "{region}", context: ctx(), fallback: "Export")
    check("a template that resolves to nothing takes the fallback", p.name == "Export" && p.fellBack)

    p = E.preview(template: "", context: ctx(), fallback: "Export")
    check("an empty template takes the fallback", p.name == "Export" && p.fellBack)

    p = E.preview(template: "{project} - {region}", context: ctx(region: "Verse", number: 2),
                  fallback: "Export")
    eq("a regions context fills {region}", p.name, "proj - Verse")

    p = E.preview(template: "{project}_{format}_{bits}", context: ctx(format: "MP3"), fallback: "Export")
    eq("MP3 has no {bits}", p.name, "proj_MP3")

    // ───────────────────────────── REORDERING ─────────────────────────────

    // Rows: A done (0), B running (1), C waiting (2), D waiting (3), E waiting (4). Heights 20, 40, 20, 30, 20,
    // 4 pt apart.
    let rows = [false, false, true, true, true]
    var y: CGFloat = 0
    var frames: [CGRect] = []
    for h in [20, 40, 20, 30, 20] as [CGFloat] {
        frames.append(CGRect(x: 0, y: y, width: 100, height: h)); y += h + 4
    }
    // mids: A 10, B 44, C 78, D 107, E 136

    eq("a drag that goes nowhere stays", ExportQueueReorder.rowIndex(frames: frames, dragged: 3, dy: 0), 3)
    eq("a small drag stays", ExportQueueReorder.rowIndex(frames: frames, dragged: 3, dy: -10), 3)
    eq("dragging D up past C's midpoint", ExportQueueReorder.rowIndex(frames: frames, dragged: 3, dy: -30), 2)
    eq("dragging D to the very top", ExportQueueReorder.rowIndex(frames: frames, dragged: 3, dy: -500), 0)
    eq("dragging D down past E", ExportQueueReorder.rowIndex(frames: frames, dragged: 3, dy: 40), 4)
    eq("dragging D far down", ExportQueueReorder.rowIndex(frames: frames, dragged: 3, dy: 500), 4)
    eq("an unknown dragged index answers itself", ExportQueueReorder.rowIndex(frames: frames, dragged: 9, dy: 5), 9)

    eq("D stays: place 1 among the waiting", ExportQueueReorder.pendingIndex(rows: rows, dragged: 3, proposedRow: 3), 1)
    eq("D onto C's row: place 0", ExportQueueReorder.pendingIndex(rows: rows, dragged: 3, proposedRow: 2), 0)
    eq("D above the running row: still place 0",
       ExportQueueReorder.pendingIndex(rows: rows, dragged: 3, proposedRow: 1), 0)
    eq("D to the very top: still place 0",
       ExportQueueReorder.pendingIndex(rows: rows, dragged: 3, proposedRow: 0), 0)
    eq("D to the end: place 2", ExportQueueReorder.pendingIndex(rows: rows, dragged: 3, proposedRow: 4), 2)
    eq("C to the end: place 2", ExportQueueReorder.pendingIndex(rows: rows, dragged: 2, proposedRow: 4), 2)
    eq("E to the front of the waiting: place 0",
       ExportQueueReorder.pendingIndex(rows: rows, dragged: 4, proposedRow: 2), 0)
    eq("a proposed row past the end is clamped",
       ExportQueueReorder.pendingIndex(rows: rows, dragged: 2, proposedRow: 99), 2)
    eq("a negative proposed row is clamped",
       ExportQueueReorder.pendingIndex(rows: rows, dragged: 4, proposedRow: -3), 0)
    check("the running row cannot be dragged",
          ExportQueueReorder.pendingIndex(rows: rows, dragged: 1, proposedRow: 3) == nil)
    check("a finished row cannot be dragged",
          ExportQueueReorder.pendingIndex(rows: rows, dragged: 0, proposedRow: 3) == nil)
    check("an unknown dragged row cannot be dragged",
          ExportQueueReorder.pendingIndex(rows: rows, dragged: 7, proposedRow: 3) == nil)
    eq("a single waiting row", ExportQueueReorder.pendingIndex(rows: [false, true], dragged: 1, proposedRow: 0), 0)

    // The whole chain, as the window runs it: a drag of D by dy.
    for (dy, expected) in [(-500, 0), (-30, 0), (-10, 1), (0, 1), (40, 2), (500, 2)] as [(CGFloat, Int)] {
        let row = ExportQueueReorder.rowIndex(frames: frames, dragged: 3, dy: dy)
        let place = ExportQueueReorder.pendingIndex(rows: rows, dragged: 3, proposedRow: row)
        eq("chain: D dragged by \(dy)", place ?? -1, expected)
    }

    // Shifts: D (waiting place 1) aimed at place 0 → C slides DOWN by D's height + spacing; E, A, B stay.
    let spacing: CGFloat = 4
    func shifts(dragged: Int, target: Int) -> [CGFloat] {
        (0..<rows.count).map { ExportQueueReorder.shift(of: $0, dragged: dragged, target: target,
                                                        rows: rows, frames: frames, spacing: spacing) }
    }
    eq("D aimed at place 0: only C slides, down by 34", shifts(dragged: 3, target: 0), [0, 0, 34, 0, 0])
    eq("D aimed at its own place: nobody slides", shifts(dragged: 3, target: 1), [0, 0, 0, 0, 0])
    eq("D aimed at place 2: E slides UP by 34", shifts(dragged: 3, target: 2), [0, 0, 0, 0, -34])
    eq("C aimed at place 2: D and E slide up by 24", shifts(dragged: 2, target: 2), [0, 0, 0, -24, -24])
    eq("E aimed at place 0: C and D slide down by 24", shifts(dragged: 4, target: 0), [0, 0, 24, 24, 0])

    print("\(total - fails.count)/\(total) passed")
    if !fails.isEmpty {
        print("FAILED: " + fails.joined(separator: " | "))
        exit(1)
    }
  }
}
