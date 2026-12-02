import Foundation
import CoreGraphics

// The export window's LOGIC — what its buttons may do, how a name template is edited and shown, and
// how a queue row is dragged — with no view, no view-model and no localisation behind it, so that it
// compiles alone and is asserted with no screen (`tools/test_export_panel_state.swift`). The window
// (`ExportPanelView`) only reads the answers.
//
// Four small units, one file:
//   • `ExportPanelButtons`    — which buttons are alive for a given state of the render and the queue;
//   • `ExportTemplateEditing` — inserting a key into a template field (UTF-16, as AppKit counts), the
//                               canonical ↔ localised conversion, and the live preview of the name;
//   • `ExportQueueReorder`    — where a dragged queue row lands.

// MARK: - The buttons

/// What the Export / Add to queue / Cancel buttons, the settings and the queue's column may do. One
/// function, one table — the table IS the contract, and the test spells it out row by row.
///
///   state                                         settings   Add        Export     Cancel
///   nothing runs / the queue is over              editable   canRun     canRun     —
///   a LIVE render (direct or background)          greyed     off        off        the render
///   a queue element is rendering                  editable   canRun     off (help) the element
///   the queue is paused, nothing rendering        editable   canRun     canRun     —
///   the queue is paused, an element finishing     editable   canRun     off (help) the element
///   the queue is about to start its next element  editable   canRun     off (help) —
///
/// "Live" means a render launched BY HAND from the window (`rendersFromSnapshot == false`): it reads
/// the project in front, so the settings it was handed must not move under it. A queue element renders
/// from a frozen copy, and the window goes on describing the NEXT export, freely.
enum ExportPanelButtons {

    /// The render launched by hand, if any.
    enum LiveRender: Equatable {
        case none
        case direct
        case background
    }

    /// What the Cancel button would stop.
    enum CancelTarget: Equatable {
        case none
        /// The render launched by hand (`cancelExport`).
        case direct
        /// The queue's running element (`cancelExportQueueCurrent`).
        case item
    }

    /// Why Export is off, when it is for the queue's sake (its tooltip).
    enum ExportHelp: Equatable {
        case none
        /// "The queue is active: add this export to it, or pause it."
        case queueActive
    }

    struct Inputs: Equatable {
        var live: LiveRender = .none
        /// `exportQueue.isActive`: something runs, or something waits and nothing holds it.
        var queueActive = false
        var queueHasRunning = false
        var queuePaused = false
        var queueHasPending = false
        /// The queue holds anything at all, finished elements included.
        var queueHasItems = false
        /// The settings describe something to render (a range, or at least one ticked region).
        var canRun = false

        init(live: LiveRender = .none, queueActive: Bool = false, queueHasRunning: Bool = false,
             queuePaused: Bool = false, queueHasPending: Bool = false, queueHasItems: Bool = false,
             canRun: Bool = false) {
            self.live = live
            self.queueActive = queueActive
            self.queueHasRunning = queueHasRunning
            self.queuePaused = queuePaused
            self.queueHasPending = queueHasPending
            self.queueHasItems = queueHasItems
            self.canRun = canRun
        }
    }

    struct Outputs: Equatable {
        var exportEnabled: Bool
        var addEnabled: Bool
        var settingsLocked: Bool
        var showsQueueColumn: Bool
        var cancelTarget: CancelTarget
        var exportHelp: ExportHelp
    }

    static func compute(_ i: Inputs) -> Outputs {
        let live = i.live != .none
        let queueBlocksExport = i.queueActive || i.queueHasRunning

        let exportEnabled = !live && !queueBlocksExport && i.canRun
        let addEnabled = !live && i.canRun

        let cancel: CancelTarget
        if live { cancel = .direct }
        else if i.queueHasRunning { cancel = .item }
        else { cancel = .none }

        // The tooltip only explains an Export that is off BECAUSE of the queue (a missing range has
        // its own orange line in the window).
        let help: ExportHelp = (!live && queueBlocksExport) ? .queueActive : .none

        return Outputs(exportEnabled: exportEnabled, addEnabled: addEnabled, settingsLocked: live,
                       showsQueueColumn: i.queueHasItems, cancelTarget: cancel, exportHelp: help)
    }
}

// MARK: - Editing a name template

enum ExportTemplateEditing {

    /// What an insertion made of a field: its new text and where the caret goes (UTF-16 offset,
    /// as `NSRange` and `NSTextView` count).
    struct Edit: Equatable {
        var text: String
        var caret: Int
    }

    /// Inserts `piece` into `text` over `selection` (a range of UTF-16 code units — AppKit's own
    /// unit; a `Character` or a scalar count would drift on an accent or an emoji). A selection
    /// that is nil or out of bounds falls back on the END of the text (a field that has never had
    /// the focus has no selection to speak of); a partly out-of-bounds one is clamped. The caret
    /// lands right after the inserted piece.
    static func insert(_ piece: String, into text: String, selection: NSRange?) -> Edit {
        let ns = text as NSString
        let range: NSRange
        if let s = selection, s.location != NSNotFound, s.location >= 0, s.location <= ns.length {
            range = NSRange(location: s.location, length: max(0, min(s.length, ns.length - s.location)))
        } else {
            range = NSRange(location: ns.length, length: 0)
        }
        // A range that would cut a surrogate pair in two is moved onto the pair's edge: the result
        // must stay a valid string.
        let safe = Self.onScalarBoundaries(range, in: ns)
        let result = ns.replacingCharacters(in: safe, with: piece)
        return Edit(text: result, caret: safe.location + (piece as NSString).length)
    }

    private static func onScalarBoundaries(_ r: NSRange, in ns: NSString) -> NSRange {
        var start = r.location, end = r.location + r.length
        func isLow(_ i: Int) -> Bool {
            i > 0 && i < ns.length && (0xDC00...0xDFFF).contains(ns.character(at: i)) &&
                (0xD800...0xDBFF).contains(ns.character(at: i - 1))
        }
        if isLow(start) { start -= 1 }
        if isLow(end) { end -= 1 }
        return NSRange(location: start, length: max(0, end - start))
    }

    // MARK: Canonical ↔ localised

    /// The template as the INTERFACE shows it: every key written with `label` (`{projet}` in French),
    /// the rest — literals, unknown `{keys}` — exactly as stored.
    static func displayed(canonical: String, label: (ExportNameTemplate.Key) -> String) -> String {
        ExportNameTemplate.parse(canonical).map { token -> String in
            switch token {
            case .literal(let s): return s
            case .key(let k):     return label(k)
            case .unknown(let s): return "{\(s)}"
            }
        }.joined()
    }

    /// What is STORED for a text typed in the field: canonical English keys (any language's aliases
    /// are accepted). The same function the project's preferences go through.
    static func canonical(fromDisplayed text: String) -> String {
        ExportNameTemplate.canonicalized(text)
    }

    /// The keys offered as chips, in the order of `ExportNameTemplate.Key.allCases`: `{region}` and
    /// `{n:02}` only mean something in the regions scope and are left out elsewhere.
    static func chipKeys(regionsScope: Bool) -> [ExportNameTemplate.Key] {
        ExportNameTemplate.Key.allCases.filter { regionsScope || ($0 != .region && $0 != .n02) }
    }

    // MARK: The preview

    struct Preview: Equatable {
        /// The file's name, extension excluded.
        var name: String
        /// The `{keys}` that name nothing known, as typed.
        var unknownKeys: [String]
        /// The template resolved to nothing and `name` is the fallback.
        var fellBack: Bool
    }

    /// The name a template gives now, with what to flag. `fallback` is what a template that resolves
    /// to nothing takes (the default export name — localised by the caller).
    static func preview(template: String, context: ExportNameTemplate.Context,
                        fallback: String) -> Preview {
        let resolved = ExportNameTemplate.resolve(template, context: context)
        return Preview(name: resolved.isEmpty ? fallback : resolved,
                       unknownKeys: ExportNameTemplate.unknownKeys(template),
                       fellBack: resolved.isEmpty)
    }
}

// MARK: - Reordering the queue

/// Dragging a WAITING row of the queue. The rows are of different heights (a running element carries a
/// progress line, a batch its regions), so — like the project tabs (`TabReorder`) — the dragged row
/// follows the hand and is judged by its CENTRE against the frames FROZEN when the drag began.
///
/// Two steps, kept apart because the second is the queue's own vocabulary: `rowIndex` says where the
/// dragged row would sit in the list, `pendingIndex` turns that into what `ExportQueue.move` takes —
/// the place among the WAITING elements only (the running and the finished rows do not take part).
enum ExportQueueReorder {

    /// The row index the dragged row lands at when its centre has travelled `dy`: how many of the
    /// OTHER rows have their midpoint above the dragged row's centre. A rank among the rows that stay
    /// put, hence the insertion index once the dragged row is taken out.
    static func rowIndex(frames: [CGRect], dragged: Int, dy: CGFloat) -> Int {
        guard frames.indices.contains(dragged) else { return dragged }
        let centre = frames[dragged].midY + dy
        var count = 0
        for i in frames.indices where i != dragged && frames[i].midY < centre { count += 1 }
        return count
    }

    /// The 0-based place among the WAITING rows for a dragged row proposed at row `proposedRow`.
    /// `rows[i]` says whether row `i` is waiting. The dragged row is taken out, the proposed row index
    /// (clamped into the remaining list) is where it is put back, and the answer is how many waiting
    /// rows lie before that spot. A dragged row that is not waiting answers nil (nothing to move).
    static func pendingIndex(rows: [Bool], dragged: Int, proposedRow: Int) -> Int? {
        guard rows.indices.contains(dragged), rows[dragged] else { return nil }
        var others = rows
        others.remove(at: dragged)
        let q = min(max(0, proposedRow), others.count)
        return others[0..<q].filter { $0 }.count
    }

    /// How far the row at `index` slides aside while the dragged row is aimed at the waiting place
    /// `target`: by the dragged row's height plus the list's `spacing`, upwards for the waiting rows it
    /// has passed going down, downwards for those it has passed going up. Rows that are not waiting
    /// never move, and the dragged row answers 0 (its offset is the hand's).
    static func shift(of index: Int, dragged: Int, target: Int, rows: [Bool],
                      frames: [CGRect], spacing: CGFloat) -> CGFloat {
        guard index != dragged, rows.indices.contains(index), rows[index],
              rows.indices.contains(dragged), frames.indices.contains(dragged) else { return 0 }
        let from = rows[0..<dragged].filter { $0 }.count       // the dragged row's place among the waiting
        let mine = rows[0..<index].filter { $0 }.count         // this row's place among the waiting
        let step = frames[dragged].height + spacing
        if from < mine && mine <= target { return -step }
        if target <= mine && mine < from { return step }
        return 0
    }
}
