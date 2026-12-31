import AppKit
import Foundation

// MARK: - Setting the curve of tempo and the signatures (spec I-TMP-02 to 07)
//
// A CARRIER is what has a map: nil = the project, an id = a group that has its own tempo. The band under the ruler and the
// « Tempo » row of a group are one surface, and go through these.

extension EditViewModel {

    /// What is selected on a « Tempo » band; it holds the keyboard as long as it is there. Exclusive with every other
    /// selection of the timeline, transient like them.
    struct TempoPick: Equatable {
        var carrier: UUID?
        /// Ranks in the carrier's `points`.
        var points: Set<Int> = []
        /// The passage traced, in crotchets.
        var zone: ClosedRange<Double>?
        /// A change of signature, by its rank.
        var signature: Int?
    }

    func tempoFrame(carrying carrier: UUID?) -> TempoFrame? {
        guard let carrier else { return projectFrame }
        return find(id: carrier)?.ownTempo
    }

    /// The map of a carrier replaced as a user action, one undo step. `continuing`: that step is laid already.
    func applyTempoMap(_ map: TempoMap, to carrier: UUID?, continuing: Bool = false) {
        if let carrier { applyOwnTempo(carrier, map, continuing: continuing) } else { applyTempoMap(map, continuing: continuing) }
    }

    /// The grid a gesture on `frame` falls on, in the unit of the project's grid.
    func tempoSnap(_ on: Bool) -> (Double, TempoFrame) -> Double {
        guard on else { return { t, _ in t } }
        let bars = gridMode == .bpm, pps = pixelsPerSecond
        return { t, f in (bars ? SnapGrid.bars(f, pixelsPerSecond: pps) : .seconds(pixelsPerSecond: pps)).nearest(to: t) }
    }

    /// One frame of a gesture on the curve. `changed`: it has laid its undo point.
    func dragTempo(_ grab: inout TempoBandGrab, on carrier: UUID?, to p: CGPoint, fine: Bool, snap: Bool, changed: inout Bool) {
        guard let now = tempoFrame(carrying: carrier)?.map else { return }
        let map = grab.map(at: p, fine: fine, snapped: tempoSnap(snap))
        if map != now {
            if !changed { pushUndo(); changed = true }
            applyTempoMap(map, to: carrier, continuing: true)
        }
        if tempoPick?.points.isEmpty == false { tempoPick?.points = grab.held }
    }

    /// The hand lets go: what the content of a group now overlaps is settled once.
    func endTempoGesture(on carrier: UUID?, changed: Bool) {
        if changed, let carrier { resolveOverlaps(for: carrier) }
    }

    /// The points held raised by `d` beats per minute from what they were on `base`: a wheel's gesture.
    func raiseTempo(_ held: Set<Int>, on carrier: UUID?, from base: TempoMap, by d: Double, first: Bool) {
        let map = TempoBandGrab.raising(base, held, by: d)
        if first { pushUndo() }
        applyTempoMap(map, to: carrier, continuing: true)
    }

    // MARK: The keyboard

    var tempoHasKeyboard: Bool { tempoPick != nil }

    /// ⌫: the points taken, or the change of signature; never an object. The last point leaves its tempo behind.
    func deleteTempoPick() {
        guard let pick = tempoPick, let map = tempoFrame(carrying: pick.carrier)?.map else { return }
        if let i = pick.signature {
            applyTempoMap(map.removingSignature(i), to: pick.carrier)
            tempoPick = TempoPick(carrier: pick.carrier)
        } else if !pick.points.isEmpty {
            deleteTempoPoints(pick.points, on: pick.carrier)
            tempoPick?.points = []
        }
    }

    func deleteTempoPoints(_ gone: Set<Int>, on carrier: UUID?) {
        guard let map = tempoFrame(carrying: carrier)?.map else { return }
        let kept = map.points.indices.filter { !gone.contains($0) }.map { map.points[$0] }
        applyTempoMap(kept.isEmpty ? map.with(points: [.init(at: 0, bpm: map.points[0].bpm)]) : map.with(points: kept), to: carrier)
    }

    func addTempoPoint(at q: Double, bpm: Double, on carrier: UUID?) {
        guard let map = tempoFrame(carrying: carrier)?.map else { return }
        let q = max(0, (q * 1e6).rounded() / 1e6)
        applyTempoMap(map.with(points: (map.isBare ? [] : map.points) + [.init(at: q, bpm: bpm)]), to: carrier)
    }

    /// ⌘C.
    @discardableResult
    func copyTempoPick() -> Bool {
        guard let pick = tempoPick, !pick.points.isEmpty, let map = tempoFrame(carrying: pick.carrier)?.map else { return false }
        tempoClipboard = TempoPassage(map, picked: pick.points, zone: pick.zone)
        return true
    }

    /// ⌘V: at the start of the zone, else at the cursor.
    func pasteTempo() {
        guard let pick = tempoPick, let clip = tempoClipboard, let frame = tempoFrame(carrying: pick.carrier) else { return }
        let q = max(0, pick.zone?.lowerBound ?? ((frame.beat(at: cursorPosition) * 1e6).rounded() / 1e6))
        let map = clip.laid(on: frame.map, at: q)
        applyTempoMap(map, to: pick.carrier)
        let zone = q...(q + clip.length)
        tempoPick = TempoPick(carrier: pick.carrier, points: Set(map.points.indices.filter { zone.contains(map.points[$0].at) }), zone: zone)
    }

    // MARK: Signatures and passages, asked in words

    /// The signature that holds at the cursor (the transport's menu, I-TMP-05): the change that opened it takes the new one.
    func applyTimeSigAtCursor(numerator: Int, denominator: Int) {
        let q = projectFrame.beat(at: cursorPosition)
        applyTempoMap(tempoMap.changingSignature(at: tempoMap.signature(atBeat: q).at, numerator, denominator))
    }

    /// The passage of the ruler's zone, in crotchets of the project.
    var rulerTempoPassage: Range<Double>? {
        guard let r = timeSelection?.timeRange, timeSelectionFromRuler, r.upperBound - r.lowerBound > 0.001 else { return nil }
        return tempoPassage(r, of: projectFrame)
    }
    func tempoPassage(_ r: ClosedRange<Double>, of f: TempoFrame) -> Range<Double>? {
        // A zone on the grid falls on whole crotchets, and stays there.
        func clean(_ t: Double) -> Double { max(0, (f.beat(at: t) * 1e6).rounded() / 1e6) }
        let lo = clean(r.lowerBound), hi = clean(r.upperBound)
        return hi > lo ? lo..<hi : nil
    }

    /// « Tempo et mesure du passage… » (I-TMP-04, I-TMP-07).
    func askTempoPassage(_ range: Range<Double>, on carrier: UUID?) {
        guard let map = tempoFrame(carrying: carrier)?.map else { return }
        let bpm = map.bpm(atBeat: range.lowerBound), sig = map.signature(atBeat: range.lowerBound)
        guard let a = askTempo(title: L("tempo.passage.title"), info: L("tempo.passage.info"),
                               bpm: TempoText.display(bpm), signature: "\(sig.numerator)/\(sig.denominator)", bpmAsked: true) else { return }
        applyTempoMap(map.passage(range, bpm: a.bpm, signature: a.signature), to: carrier)
    }

    /// The signature from the bar line `q` on; `rank`: the change that is there already.
    func askTimeSignature(at q: Double, on carrier: UUID?) {
        guard let map = tempoFrame(carrying: carrier)?.map else { return }
        let sig = map.signature(atBeat: q)
        guard let a = askTempo(title: L("tempo.signature.title"), info: L("tempo.signature.info"), bpm: "",
                               signature: "\(sig.numerator)/\(sig.denominator)", bpmAsked: false), let s = a.signature else { return }
        applyTempoMap(map.changingSignature(at: q, s.numerator, s.denominator), to: carrier)
    }

    static func timeSignature(from text: String) -> (numerator: Int, denominator: Int)? {
        let parts = text.split(separator: "/").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, let n = parts[0], let d = parts[1], (1...64).contains(n), [1, 2, 4, 8, 16, 32].contains(d) else { return nil }
        return (n, d)
    }

    static let commonTimeSignatures = ["2/4", "3/4", "4/4", "5/4", "6/8", "7/8", "12/8"]

    /// The question itself; nil: cancelled, or nothing given that can be read. A field left empty changes nothing.
    private func askTempo(title: String, info: String, bpm: String, signature: String, bpmAsked: Bool)
        -> (bpm: Double?, signature: (numerator: Int, denominator: Int)?)? {
        if cannotAsk(title, info, hint: "use project.set_tempo_passage, or project.set_tempo_map") { return nil }
        guard dialogPolicy == .ask else { recordDialog(title, info, answer: "no"); return nil }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        let tempo = NSTextField(string: bpm), sig = NSComboBox()
        sig.addItems(withObjectValues: Self.commonTimeSignatures)
        sig.stringValue = signature
        sig.isEditable = true
        func row(_ label: String, _ field: NSTextField) -> NSStackView {
            let name = NSTextField(labelWithString: label)
            name.alignment = .right
            name.widthAnchor.constraint(equalToConstant: 70).isActive = true
            field.widthAnchor.constraint(equalToConstant: 90).isActive = true
            return NSStackView(views: [name, field])
        }
        let rows = NSStackView(views: (bpmAsked ? [row(L("tempo.field.tempo"), tempo)] : []) + [row(L("tempo.field.signature"), sig)])
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.frame = NSRect(x: 0, y: 0, width: 200, height: bpmAsked ? 60 : 28)
        alert.accessoryView = rows
        alert.addButton(withTitle: L("tempo.apply"))
        alert.addButton(withTitle: L("common.cancel"))
        alert.window.initialFirstResponder = bpmAsked ? tempo : sig
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        func typed(_ f: NSTextField) -> String { f.stringValue.trimmingCharacters(in: .whitespaces) }
        let value = bpmAsked && !typed(tempo).isEmpty ? TempoText.parse(typed(tempo)) : nil
        let read = typed(sig).isEmpty ? nil : Self.timeSignature(from: typed(sig))
        if (bpmAsked && !typed(tempo).isEmpty && value == nil) || (!typed(sig).isEmpty && read == nil) {
            refuse(L("tempo.passage.unread"))
            return nil
        }
        // What was only shown is not asked for: a passage of a ramp keeps its ramp when its tempo field was left alone.
        return (typed(tempo) == bpm ? nil : value.map { TempoText.rounded(min(max($0, 20), 300)) }, bpmAsked && typed(sig) == signature ? nil : read)
    }

    // MARK: In words

    /// « 96 », or its two extremes when it varies: « 96–120 » (I-TMP-08).
    static func tempoLabel(_ map: TempoMap) -> String {
        let e = map.bpmExtent
        func short(_ v: Double) -> String { TempoText.display((v * 10).rounded() / 10) }
        return short(e.lowerBound) == short(e.upperBound) ? short(e.lowerBound) : short(e.lowerBound) + "–" + short(e.upperBound)
    }
}
