import AppKit
import Perception
import SwiftUI

// The gestures on tempo (I-TMP-02 to 07): the band under the ruler, the « Tempo » row of a group, and the changes of signature
// laid in the ruler. Resolved by the canvas, on the geometry that draws them.

extension TimelineView {

    /// A gesture under way on one of them.
    struct TempoDrag {
        enum Kind {
            case curve(TempoBandGrab)
            /// The map it was taken from, and its rank there.
            case signature(TempoMap, Int)
            /// The crotchet it is traced from.
            case zone(Double)
        }
        let carrier: UUID?
        var kind: Kind
        /// The scale the hand reads, held for the whole gesture.
        let scale: ClosedRange<Double>
        var changed = false
        var at: CGPoint
    }

    struct TempoPlace {
        let carrier: UUID?
        let rect: CGRect
        let geo: TempoBandGeometry
    }

    enum TempoTarget {
        case band(TempoPlace)
        case signature(UUID?, Int)
    }

    // MARK: Where they are

    /// The band under the ruler, in content coordinates; nil: hidden.
    var projectTempoPlace: TempoPlace? {
        guard viewModel.showsTempoBand else { return nil }
        let r = CGRect(x: 0, y: scrollOffsetY + MarkerBandGeometry.rulerCoreHeight, width: contentWidth, height: MarkerBandGeometry.tempoBandHeight)
        return TempoPlace(carrier: nil, rect: r, geo: tempoGeometry(nil, viewModel.projectFrame, r))
    }

    /// The « Tempo » row of a group whose automations are open: the last of its band.
    func tempoPlace(for e: LaneEntry) -> TempoPlace? {
        guard let own = e.item.ownTempo, let band = automationBandRect(for: e) else { return nil }
        let r = CGRect(x: band.minX, y: band.minY + Double(e.item.automationSpan - 1) * laneStep, width: band.width, height: blockHeight)
        return TempoPlace(carrier: e.item.id, rect: r, geo: tempoGeometry(e.item.id, own, r))
    }

    func tempoGeometry(_ carrier: UUID?, _ f: TempoFrame, _ r: CGRect) -> TempoBandGeometry {
        var scale = TempoBandGeometry.scale(of: f.map)
        // In the hand, the scale only opens: a point must not slide under the pointer.
        if let d = tempoDrag, d.carrier == carrier, case .curve = d.kind {
            scale = min(d.scale.lowerBound, scale.lowerBound)...max(d.scale.upperBound, scale.upperBound)
        }
        return TempoBandGeometry(frame: f, pps: pixelsPerSecond, top: r.minY, height: r.height, scale: scale)
    }

    /// The markers of signature: in the ruler for the project, in its row for a group. The one in force at `left`, where the
    /// surface begins, stands there, and those before it are not shown.
    func signatureTags(_ f: TempoFrame, from left: Double = 0, bottom: Double) -> [(rank: Int, rect: CGRect)] {
        let xs = f.map.signatures.map { f.time(at: $0.at) * pixelsPerSecond }
        return ((xs.lastIndex { $0 <= left } ?? 0)..<xs.count).map { i in
            (i, CGRect(origin: CGPoint(x: max(left, xs[i]) + 1, y: bottom - SignatureTag.size.height - 1), size: SignatureTag.size))
        }
    }

    /// `opening`: the first marker of signature too. Nothing but the right click takes hold of it: it neither moves nor goes,
    /// and the left click under it is the ruler's or the band's.
    func tempoTarget(at p: CGPoint, opening: Bool = false) -> TempoTarget? {
        if rulerBandContains(p) {
            let tags = signatureTags(viewModel.projectFrame, bottom: scrollOffsetY + MarkerBandGeometry.rulerCoreHeight)
            return tags.last { (opening || $0.rank > 0) && $0.rect.insetBy(dx: -2, dy: -2).contains(p) }.map { .signature(nil, $0.rank) }
        }
        if let place = projectTempoPlace, place.rect.contains(p) { return .band(place) }
        // The rows slide under the header.
        guard p.y > scrollOffsetY + rulerHeight else { return nil }
        for e in viewModel.laneEntries where e.item.automationOpen && e.item.ownTempo != nil {
            guard let place = tempoPlace(for: e), place.rect.contains(p) else { continue }
            let tags = signatureTags(place.geo.frame, from: place.rect.minX, bottom: place.rect.maxY)
            if let t = tags.last(where: { (opening || $0.rank > 0) && $0.rect.contains(p) }) { return .signature(place.carrier, t.rank) }
            return .band(place)
        }
        return nil
    }

    private func picked(_ carrier: UUID?) -> EditViewModel.TempoPick? { viewModel.tempoPick.flatMap { $0.carrier == carrier ? $0 : nil } }
    private var snapsNow: Bool { viewModel.snapEnabled != NSEvent.modifierFlags.contains(.command) }

    /// The crotchet under `x`, on the grid of the place.
    private func tempoBeat(atX x: Double, _ f: TempoFrame) -> Double {
        let t = viewModel.tempoSnap(snapsNow)(x / pixelsPerSecond, f)
        return max(0, (f.beat(at: t) * 1e6).rounded() / 1e6)
    }

    /// Selecting there takes the keyboard from everything else.
    private func pickTempo(_ pick: EditViewModel.TempoPick) {
        if let id = pick.carrier { viewModel.select(id, additive: false) } else { viewModel.selectedIDs = [] }
        if viewModel.timeSelection != nil { viewModel.timeSelection = nil }
        viewModel.selectedAnnotations = []
        viewModel.selectedMidiNoteIDs = []
        viewModel.selectedAutomationPoints = []
        viewModel.caretLane = nil
        viewModel.tempoPick = pick
    }

    private func moveCursor(toBeat q: Double, _ f: TempoFrame) {
        let t = max(0, f.time(at: q))
        if !isPlaying { viewModel.seekEngineUnlessRecording(to: t) }
        onMoveCursor(t)
    }

    // MARK: Click

    func handleTempoTap(_ target: TempoTarget, at p: CGPoint) {
        let now = Date()
        let isDouble = now.timeIntervalSince(lastTapInfo.time) < 0.35 && hypot(p.x - lastTapInfo.location.x, p.y - lastTapInfo.location.y) < 20
        lastTapInfo = (now, p)
        switch target {
        case .signature(let carrier, let rank):
            pickTempo(.init(carrier: carrier, signature: rank))
        case .band(let place):
            let flags = NSEvent.modifierFlags, adds = flags.contains(.shift) || flags.contains(.command)
            var held = picked(place.carrier)?.points ?? []
            switch place.geo.hit(p) {
            case .point(let i):
                if isDouble, !adds {
                    viewModel.deleteTempoPoints([i], on: place.carrier)
                    pickTempo(.init(carrier: place.carrier))
                    lastTapInfo = (.distantPast, p)
                    return
                }
                if adds { if held.remove(i) == nil { held.insert(i) } } else { held = [i] }
                pickTempo(.init(carrier: place.carrier, points: held))
            case let hit:
                pickTempo(.init(carrier: place.carrier))
                let q = tempoBeat(atX: Double(p.x), place.geo.frame)
                moveCursor(toBeat: q, place.geo.frame)
                guard isDouble else { return }
                // On the line, the point keeps its value; elsewhere the height clicked says it.
                var bpm = place.geo.bpm(atY: Double(p.y)).rounded()
                if case .line = hit { bpm = TempoText.rounded(place.geo.map.bpm(atBeat: q)) }
                viewModel.addTempoPoint(at: q, bpm: bpm, on: place.carrier)
                lastTapInfo = (.distantPast, p)
            }
        }
    }

    // MARK: Drag

    func handleTempoDrag(_ value: CanvasDrag, phase: DragPhase) {
        let fine = NSEvent.modifierFlags.contains(.shift)
        if tempoDrag == nil {
            guard phase == .changed, let target = tempoTarget(at: value.startLocation) else { return }
            tempoDrag = beginTempoDrag(target, at: value.startLocation, fine: fine)
        }
        guard var d = tempoDrag else { return }
        d.at = value.location
        guard let frame = viewModel.tempoFrame(carrying: d.carrier) else { tempoDrag = nil; return }
        switch d.kind {
        case .curve(var grab):
            // The header does not scroll with the content, the rows do: the hand is read where the band was grabbed.
            viewModel.dragTempo(&grab, on: d.carrier, to: value.location, fine: fine, snap: snapsNow, changed: &d.changed)
            d.kind = .curve(grab)
        case .signature(let base, let rank):
            let map = base.movingSignature(rank, near: frame.beat(at: Double(value.location.x) / pixelsPerSecond))
            if map != frame.map {
                if !d.changed { viewModel.pushUndo(); d.changed = true }
                viewModel.applyTempoMap(map, to: d.carrier, continuing: true)
                // Carried past another change, it has another rank.
                let was = Set(base.signatures.map(\.at))
                viewModel.tempoPick?.signature = map.signatures.firstIndex { !was.contains($0.at) } ?? rank
            }
        case .zone(let from):
            let to = tempoBeat(atX: Double(value.location.x), frame)
            let zone = min(from, to)...max(from, to)
            let held = TempoBandGeometry(frame: frame, pps: pixelsPerSecond, top: 0, height: 1, scale: d.scale).points(in: zone)
            viewModel.tempoPick = .init(carrier: d.carrier, points: zone.lowerBound < zone.upperBound ? held : [],
                                        zone: zone.lowerBound < zone.upperBound ? zone : nil)
        }
        tempoDrag = d
        if phase == .ended {
            viewModel.endTempoGesture(on: d.carrier, changed: d.changed)
            if case .zone = d.kind, let z = viewModel.tempoPick?.zone { moveCursor(toBeat: z.lowerBound, frame) }
            tempoDrag = nil
        }
    }

    private func beginTempoDrag(_ target: TempoTarget, at p: CGPoint, fine: Bool) -> TempoDrag? {
        switch target {
        case .signature(let carrier, let rank):
            guard let map = viewModel.tempoFrame(carrying: carrier)?.map else { return nil }
            pickTempo(.init(carrier: carrier, signature: rank))
            return TempoDrag(carrier: carrier, kind: .signature(map, rank), scale: 0...1, at: p)
        case .band(let place):
            let held = picked(place.carrier)?.points ?? [], zone = picked(place.carrier)?.zone
            func grab(_ part: TempoBandGrab.Part) -> TempoDrag {
                TempoDrag(carrier: place.carrier, kind: .curve(TempoBandGrab(geo: place.geo, part: part, start: p, fine: fine)), scale: place.geo.scale, at: p)
            }
            switch place.geo.hit(p, picked: held) {
            case .grip(let h): return grab(.grip(h, held))
            case .point(let i):
                if held.count > 1, held.contains(i) { return grab(.points(held, lead: i)) }
                pickTempo(.init(carrier: place.carrier, points: [i]))
                return grab(.point(i))
            case .line(let ends):
                // The line of a selection raises all of it.
                if held.count > 1, held.isSuperset(of: ends) { return grab(.line(ends + held.subtracting(ends).sorted())) }
                pickTempo(.init(carrier: place.carrier))
                return grab(.line(ends))
            case .empty:
                var from = tempoBeat(atX: Double(p.x), place.geo.frame)
                // ⇧ draws the zone out from its far edge.
                if fine, let z = zone { from = abs(z.lowerBound - from) > abs(z.upperBound - from) ? z.lowerBound : z.upperBound }
                pickTempo(.init(carrier: place.carrier))
                return TempoDrag(carrier: place.carrier, kind: .zone(from), scale: place.geo.scale, at: p)
            }
        }
    }

    // MARK: Hover and wheel

    /// The cursor over them, and what lights up; false: the point is none of theirs.
    func updateTempoHover(at p: CGPoint) -> Bool {
        guard let target = tempoTarget(at: p) else {
            if tempoHover != nil { tempoHover = nil }
            return false
        }
        hoverStore.clearZoneAndCut()
        switch target {
        case .signature:
            TimelineCursorKeeper.set(NSCursor.openHand)
            if tempoHover != nil { tempoHover = nil }
        case .band(let place):
            let hit = place.geo.hit(p, picked: picked(place.carrier)?.points ?? [])
            switch hit {
            case .point: TimelineCursorKeeper.set(NSCursor.openHand)
            case .line: TimelineCursorKeeper.set(.resizeUpDown)
            case .grip(let h): TimelineCursorKeeper.set(h.movesTime ? .resizeLeftRight : .resizeUpDown)
            case .empty: TimelineCursorKeeper.set(.arrow)
            }
            if tempoHover?.carrier != place.carrier || tempoHover?.hit != hit { tempoHover = (place.carrier, hit) }
        }
        return true
    }

    /// What the wheel carries over a band: the points of the line, or the point, as they were.
    struct TempoWheel {
        let carrier: UUID?
        let held: Set<Int>
        let base: TempoMap
        let rect: CGRect
        var travel = 0.0
    }

    func tempoWheelHit(at p: CGPoint) -> TempoWheel? {
        guard case .band(let place)? = tempoTarget(at: p) else { return nil }
        let held = picked(place.carrier)?.points ?? []
        let under: Set<Int>
        switch place.geo.hit(p) {
        case .point(let i): under = [i]
        case .line(let ends): under = Set(ends)
        default: return nil
        }
        return TempoWheel(carrier: place.carrier, held: held.isSuperset(of: under) ? held : under, base: place.geo.map, rect: place.rect)
    }

    // MARK: Drawing

    private func tempoReadout(_ place: TempoPlace) -> (at: CGPoint, bpm: Double)? {
        guard let d = tempoDrag, d.carrier == place.carrier, case .curve(let grab) = d.kind,
              let lead = grab.held.min(), place.geo.map.points.indices.contains(lead) else { return nil }
        return (d.at, place.geo.map.points[lead].bpm)
    }

    func tempoBandCanvas(_ place: TempoPlace, tags: Bool, tint: Color) -> some View {
        let hover: TempoBandGeometry.Hit? = tempoHover.flatMap { $0.carrier == place.carrier ? $0.hit : nil }
        let left = Double(cullScrollX) - 1, right = Double(cullScrollX) + max(1, Double(cullViewportWidth)) + 1
        let shown = tags ? signatureTags(place.geo.frame, from: place.rect.minX, bottom: Double(place.rect.maxY)) : []
        // The row of a group is opaque: it draws the grid it hides (I-TMP-09).
        let bars = viewModel.gridMode == .bpm, x0 = max(left, place.rect.minX), x1 = min(right, place.rect.maxX)
        let lines = tags && x1 > x0 && (bars || viewModel.effectiveSnapEnabled)
            ? (bars ? SnapGrid.bars(place.geo.frame, pixelsPerSecond: pixelsPerSecond) : .seconds(pixelsPerSecond: pixelsPerSecond))
                .lines(from: x0 / pixelsPerSecond, to: x1 / pixelsPerSecond) : []
        return TempoBandCanvas(geo: place.geo, span: Double(place.rect.minX)...Double(place.rect.maxX), pick: picked(place.carrier),
                               hover: hover, readout: tempoReadout(place), signatures: shown, lines: lines, tint: tint, visible: left...right)
    }

    /// The band in the header, whose own top is its zero.
    @ViewBuilder var tempoHeaderBand: some View {
        if viewModel.showsTempoBand {
            let r = CGRect(x: 0, y: 0, width: contentWidth, height: MarkerBandGeometry.tempoBandHeight)
            tempoBandCanvas(TempoPlace(carrier: nil, rect: r, geo: tempoGeometry(nil, viewModel.projectFrame, r)), tags: false, tint: .accentColor)
                .frame(width: contentWidth, height: r.height)
        }
    }

    /// The project's markers of signature, over the ruler; the first is always there.
    var rulerSignatures: some View {
        let f = viewModel.projectFrame
        let tags = signatureTags(f, bottom: MarkerBandGeometry.rulerCoreHeight), chosen = picked(nil)?.signature
        return Canvas { context, _ in
            for t in tags { SignatureTag.draw(f.map.signatures[t.rank], in: t.rect, picked: chosen == t.rank, context) }
        }
        .frame(width: contentWidth, height: MarkerBandGeometry.rulerCoreHeight)
        .allowsHitTesting(false)
    }

    /// The « Tempo » rows of the groups shown.
    @ViewBuilder func tempoRows(_ entries: [LaneEntry]) -> some View {
        let shown = entries.compactMap { e in e.item.automationOpen ? tempoPlace(for: e).map { (e, $0) } : nil }
        ForEach(shown, id: \.0.id) { e, place in WithPerceptionTracking {
            tempoBandCanvas(place, tags: true, tint: e.item.customColor ?? viewModel.stemColor(for: e.item.id))
                .frame(width: contentWidth, height: canvasHeight)
                .zIndex(2.57)
        } }
    }
}

// MARK: - Menus

/// The right click on a « Tempo » band, or on a marker of signature (`rank`): there, the signatures to choose from.
@MainActor
func buildTempoMenu(vm: EditViewModel, proxies: inout [MenuActionProxy], carrier: UUID?, time: Double, rank: Int?) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    guard let f = vm.tempoFrame(carrying: carrier) else { return menu }
    if let rank, f.map.signatures.indices.contains(rank) {
        addSignatureChoices(menu, &proxies, current: f.map.signatures[rank]) { vm.setSignature(rank, $0, $1, on: carrier) }
        guard rank > 0 else { return menu }
        menu.addItem(.separator())
        addItem(menu, &proxies, L("menu.tempo.signature.delete")) {
            guard let map = vm.tempoFrame(carrying: carrier)?.map else { return }
            vm.applyTempoMap(map.removingSignature(rank), to: carrier)
            vm.tempoPick = nil
        }
        return menu
    }
    let q = f.beat(at: time)
    var passage: Range<Double>?
    if let pick = vm.tempoPick, pick.carrier == carrier, let z = pick.zone, z.contains(q) { passage = z.lowerBound..<z.upperBound }
    addTempoItems(menu, &proxies, vm: vm, carrier: carrier, near: q, passage: passage)
    if carrier == nil {
        menu.addItem(.separator())
        addTempoBandItem(menu, &proxies, vm: vm)
    }
    return menu
}

/// The signatures, the one in force ticked; first, if it is none of the usual ones.
@MainActor
private func addSignatureChoices(_ menu: NSMenu, _ proxies: inout [MenuActionProxy], current: TimeSignatureChange,
                                 _ choose: @escaping @MainActor (Int, Int) -> Void) {
    let now = "\(current.numerator)/\(current.denominator)", usual = EditViewModel.commonTimeSignatures
    for text in (usual.contains(now) ? [] : [now]) + usual {
        guard let s = EditViewModel.timeSignature(from: text) else { continue }
        addItem(menu, &proxies, text) { choose(s.numerator, s.denominator) }
        menu.items.last?.state = text == now ? .on : .off
    }
}

/// What a passage is given, and the marker laid at the nearest bar line: the ruler's menu and the bands' (I-TMP-04, 05, 07).
@MainActor
func addTempoItems(_ menu: NSMenu, _ proxies: inout [MenuActionProxy], vm: EditViewModel, carrier: UUID?, near q: Double, passage: Range<Double>?) {
    guard let map = vm.tempoFrame(carrying: carrier)?.map else { return }
    if let passage {
        addItem(menu, &proxies, L("menu.tempo.passage")) { vm.askTempoPassage(passage, on: carrier) }
        let choices = NSMenu()
        addSignatureChoices(choices, &proxies, current: map.signature(atBeat: passage.lowerBound)) { vm.setPassageSignature(passage, $0, $1, on: carrier) }
        let item = NSMenuItem(title: L("menu.tempo.passage.signature"), action: nil, keyEquivalent: "")
        item.submenu = choices
        menu.addItem(item)
    }
    // One is there already: its own right click sets it.
    guard !map.hasSignature(at: map.barLine(near: q)) else { return }
    addItem(menu, &proxies, L("menu.tempo.signature.create")) { vm.addSignatureMarker(near: q, on: carrier) }
}

@MainActor
func addTempoBandItem(_ menu: NSMenu, _ proxies: inout [MenuActionProxy], vm: EditViewModel) {
    addItem(menu, &proxies, vm.showsTempoBand ? L("menu.tempo.band.hide") : L("menu.tempo.band.show")) { vm.showsTempoBand.toggle() }
}
