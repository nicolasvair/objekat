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

    // MARK: The figure of a tempo (I-AUD-04, I-TMP-06)

    /// The one tempo of a carrier; nothing where it has a curve, set point by point.
    func setTempo(_ bpm: Double, of carrier: UUID?) {
        guard let map = tempoFrame(carrying: carrier)?.map, let next = map.levelled(at: bpm) else { return }
        if let carrier, ownTempoRefusal(carrier) != nil { return }
        applyTempoMap(next, to: carrier)
    }

    /// The tempo under a hand that drags or wheels over its figure. One undo step for the whole gesture.
    func scrubTempo(_ scrub: inout TempoScrub, of carrier: UUID? = nil, travel: Double, fine: Bool) {
        guard let value = scrub.value(travel: travel, fine: fine), let map = tempoFrame(carrying: carrier)?.map,
              let next = map.levelled(at: value), next != map else { return }
        if let carrier, ownTempoRefusal(carrier) != nil { return }
        if !scrub.moved { pushUndo(); scrub.moved = true }
        applyTempoMap(next, to: carrier, continuing: true)
    }

    func tempoHandle(_ carrier: UUID?) -> TempoHandle {
        TempoHandle(read: { self.tempoFrame(carrying: carrier)?.map.points[0].bpm ?? self.tempo },
                    set: { self.setTempo($0, of: carrier) },
                    scrub: { self.scrubTempo(&$0, of: carrier, travel: $1, fine: $2) },
                    end: { self.endTempoGesture(on: carrier, changed: true) },
                    menu: carrier != nil ? nil : { proxies in
                        let menu = NSMenu()
                        addTempoBandItem(menu, &proxies, vm: self)
                        return menu
                    })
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

    // MARK: Signatures and passages

    /// Where a marker of signature falls for an instant (I-TMP-05): on the grid of the zoom, a beat where it shows the beats;
    /// anywhere without the snap. `moved`: the marker in the hand, whose own bars do not count.
    func signatureBeat(at t: Double, on map: TempoMap, moved: Int? = nil, carrier: UUID?, snap: Bool) -> Double {
        let f = TempoFrame(map: moved.map { map.removingSignature($0) } ?? map, origin: tempoFrame(carrying: carrier)?.origin ?? 0)
        return max(0, (f.beat(at: tempoSnap(snap)(t, f)) * 1e6).rounded() / 1e6)
    }

    /// A marker laid at `q`, and selected.
    func addSignatureMarker(at q: Double, on carrier: UUID?) {
        guard let map = tempoFrame(carrying: carrier)?.map else { return }
        let next = map.markingSignature(at: q)
        applyTempoMap(next, to: carrier)
        tempoPick = TempoPick(carrier: carrier, signature: next.signatures.lastIndex { $0.at <= q + 1e-6 })
    }

    /// The signature chosen on marker `rank`.
    func setSignature(_ rank: Int, _ numerator: Int, _ denominator: Int, on carrier: UUID?) {
        guard let map = tempoFrame(carrying: carrier)?.map else { return }
        applyTempoMap(map.settingSignature(rank, numerator, denominator), to: carrier)
    }

    func setPassageSignature(_ range: Range<Double>, _ numerator: Int, _ denominator: Int, on carrier: UUID?) {
        guard let map = tempoFrame(carrying: carrier)?.map else { return }
        applyTempoMap(map.passage(range, bpm: nil, signature: (numerator, denominator)), to: carrier)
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

    /// « Tempo du passage… » (I-TMP-04, I-TMP-07).
    func askTempoPassage(_ range: Range<Double>, on carrier: UUID?) {
        guard let map = tempoFrame(carrying: carrier)?.map, let bpm = askTempo(TempoText.display(map.bpm(atBeat: range.lowerBound))) else { return }
        applyTempoMap(map.passage(range, bpm: bpm, signature: nil), to: carrier)
    }

    static func timeSignature(from text: String) -> (numerator: Int, denominator: Int)? {
        let parts = text.split(separator: "/").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, let n = parts[0], let d = parts[1], (1...64).contains(n), [1, 2, 4, 8, 16, 32].contains(d) else { return nil }
        return (n, d)
    }

    /// What the menus offer, beside « Autre… ».
    static let commonTimeSignatures = ["3/4", "4/4", "6/8"]

    /// « Autre… »: any signature, asked; nil: cancelled or unreadable.
    func askTimeSignature(_ now: TimeSignatureChange) -> (numerator: Int, denominator: Int)? {
        let title = L("tempo.signature.title"), info = L("tempo.signature.info")
        if cannotAsk(title, info, hint: "use project.set_tempo_map, or group.set_tempo_map") { return nil }
        guard dialogPolicy == .ask else { recordDialog(title, info, answer: "no"); return nil }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        let beats = NSTextField(string: "\(now.numerator)"), unit = NSPopUpButton()
        beats.alignment = .right
        beats.widthAnchor.constraint(equalToConstant: 44).isActive = true
        unit.addItems(withTitles: ["1", "2", "4", "8", "16", "32"])
        unit.selectItem(withTitle: "\(now.denominator)")
        let row = NSStackView(views: [beats, NSTextField(labelWithString: "/"), unit])
        row.frame = NSRect(x: 0, y: 0, width: 140, height: 28)
        alert.accessoryView = row
        alert.addButton(withTitle: L("tempo.apply"))
        alert.addButton(withTitle: L("common.cancel"))
        alert.window.initialFirstResponder = beats
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        guard let read = Self.timeSignature(from: beats.stringValue + "/" + (unit.titleOfSelectedItem ?? "")) else {
            refuse(L("tempo.signature.unread"))
            return nil
        }
        return read
    }

    /// The tempo of a passage, asked; nil: cancelled, unreadable, or left as it was shown (a ramp keeps its ramp).
    private func askTempo(_ shown: String) -> Double? {
        let title = L("tempo.passage.title"), info = L("tempo.passage.info")
        if cannotAsk(title, info, hint: "use project.set_tempo_passage, or project.set_tempo_map") { return nil }
        guard dialogPolicy == .ask else { recordDialog(title, info, answer: "no"); return nil }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        let field = NSTextField(string: shown)
        field.frame = NSRect(x: 0, y: 0, width: 90, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: L("tempo.apply"))
        alert.addButton(withTitle: L("common.cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let typed = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty, typed != shown else { return nil }
        guard let value = TempoText.parse(typed) else { refuse(L("tempo.passage.unread")); return nil }
        return TempoText.rounded(min(max(value, 20), 300))
    }

    // MARK: In words

    /// « 96 », or its two extremes when it varies: « 96–120 » (I-TMP-08).
    static func tempoLabel(_ map: TempoMap) -> String {
        let e = map.bpmExtent
        func short(_ v: Double) -> String { TempoText.display((v * 10).rounded() / 10) }
        return short(e.lowerBound) == short(e.upperBound) ? short(e.lowerBound) : short(e.lowerBound) + "–" + short(e.upperBound)
    }
}
