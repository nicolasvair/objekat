import SwiftUI
import AppKit
import Perception

// MARK: - Geometry of the marker band
//
// The SINGLE source, because four places have to agree on it to the pixel: the drawing below, the
// hit-testing in the tap handler, `TimelineView.rulerHeight` (from which EVERY lane offset in the
// timeline is measured) and the two AppKit event monitors, which cannot read the view's own
// properties. A disagreement of one row between any two of them puts every block in the project
// 17 px away from where it is clicked.
enum MarkerBandGeometry {
    /// The RULER proper — graduations, loop band, its IN/OUT markers. Fixed.
    static let rulerCoreHeight: Double = 50
    /// One row of the band.
    static let rowHeight: Double = 17
    /// How far from a marker's tick a click still takes it. A point marker is a hairline: without
    /// a tolerance it could only be caught by luck.
    static let grabPx: Double = 6

    /// The whole header: the ruler, plus one row per VISIBLE row of the band. Hiding a row gives
    /// its pixels back to the content, which is the whole point of being able to hide one.
    static func headerHeight(visibleLanes: Int, tempoBand: Bool) -> Double {
        lanesTop(tempoBand: tempoBand) + Double(visibleLanes) * rowHeight
    }
    /// The « Tempo » band, between the ruler and the rows of marks.
    static let tempoBandHeight: Double = 48
    static func lanesTop(tempoBand: Bool) -> Double { rulerCoreHeight + (tempoBand ? tempoBandHeight : 0) }

    /// A rough width for a label drawn at 9 pt. Used only to widen a marker's grab zone onto its
    /// name — one aims at the word one reads, not at the hairline beside it. Being approximate
    /// costs nothing: the worst case is a click landing a few pixels outside a name.
    static func labelWidth(_ name: String) -> Double {
        name.isEmpty ? 0 : Double(name.count) * 5.2 + 6
    }
}

/// A mark's name cut down to the room it has been given, with an ellipsis when it had to give
/// ground — nil when there is not even room for that.
///
/// It exists because a mark's name is drawn FREE, beside its tick and not inside a box: zoomed out
/// far enough, two marks come within a few pixels of each other and the first name lay straight
/// across the second mark, its flag and its own name. A title takes the room available and not one
/// pixel more. Shared by the band and by the marks carried on an object — the same drawing, hence
/// the same bug, hence one fix.
///
/// Measured rather than guessed: `MarkerBandGeometry.labelWidth` approximates, which is all a grab
/// zone needs, but a drawing that is a character out shows.
func fittedMarkerLabel(_ name: String, size: Double, weight: Font.Weight,
                       maxWidth: Double, context: GraphicsContext) -> Text? {
    guard maxWidth >= 6, !name.isEmpty else { return nil }
    let box = CGSize(width: .greatestFiniteMagnitude, height: size * 3)
    func make(_ str: String) -> Text { Text(str).font(.system(size: size, weight: weight)) }
    func fits(_ t: Text) -> Bool { context.resolve(t).measure(in: box).width <= maxWidth }

    let whole = make(name)
    if fits(whole) { return whole }
    var chars = Array(name)
    while !chars.isEmpty {
        chars.removeLast()
        let t = make(String(chars) + "…")
        if fits(t) { return t }
    }
    return nil
}

// MARK: - The band

/// The rows of markers, drawn under the ruler and sticky with it.
///
/// PURE PRESENTATION, like the timeline's blocks: not one gesture lives here. Clicks are resolved
/// geometrically by the parent canvas (@see TimelineView+TapHandler), which is the project's rule
/// — the band would otherwise fight the canvas for every event that crosses it.
///
/// The one exception is the rename field, exactly as in `SoundBlockView`: a text field has to BE
/// there to take the keyboard, so it exists only for the marker being renamed and takes hits only
/// then.
struct MarkerBandView: View {
    let lanes: [MarkerLane]
    let pixelsPerSecond: Double
    let totalDuration: Double
    /// The notched culling window: the band can be thousands of markers long, and only what is on
    /// screen is worth drawing. The same mechanism as the ruler's.
    var scrollOffsetX: CGFloat = 0
    var viewportWidth: CGFloat = 0
    /// Every mark selected, of any kind (only the band's own are looked up here).
    var selected: Set<AnnotationSel> = []
    /// The marker being renamed, if any (compared against `EditViewModel.renamingID`).
    var renamingID: UUID? = nil
    var onRename: (UUID, String?) -> Void = { _, _ in }

    private var rowHeight: Double { MarkerBandGeometry.rowHeight }

    private func color(_ lane: MarkerLane) -> Color { ObjectColorPalette.color(at: lane.colorIndex) }

    /// A mark's hue: its own if it asked for one, otherwise the row's. The fallback is what makes
    /// recolouring a row recolour everything on it (@see Marker.colorIndex).
    private func color(_ m: Marker, on lane: MarkerLane) -> Color {
        m.colorIndex.map(ObjectColorPalette.color(at:)) ?? color(lane)
    }

    private func isSelected(_ lane: MarkerLane, _ m: Marker) -> Bool {
        selected.contains(.laneMarker(lane: lane.id, marker: m.id))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                let visX0 = Double(scrollOffsetX) - 200
                let visX1 = viewportWidth > 0
                    ? Double(scrollOffsetX) + Double(viewportWidth) + 200
                    : Double.greatestFiniteMagnitude

                context.fill(Path(CGRect(origin: .zero, size: size)),
                             with: .color(Color(nsColor: .windowBackgroundColor)))

                for (row, lane) in lanes.enumerated() {
                    let y = Double(row) * rowHeight
                    let tint = color(lane)      // the ROW's hue: its ground, and the marks' default

                    // The row's own ground: enough for the eye to separate two rows, not enough to
                    // compete with the markers laid on it.
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: rowHeight)),
                                 with: .color(tint.opacity(row % 2 == 0 ? 0.07 : 0.11)))
                    var sep = Path()
                    sep.move(to: CGPoint(x: 0, y: y))
                    sep.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(sep, with: .color(.primary.opacity(0.10)), lineWidth: 0.5)

                    // Every mark's LEADING edge on this row, in reading order: the wall each name
                    // stops at. A name is drawn to the right of its tick, so what it may not reach
                    // is the next mark along, whatever kind it is — and the row's own right edge
                    // when there is no next one.
                    let edgesPx = lane.markers.map { $0.time * pixelsPerSecond }.sorted()

                    // Regions FIRST, markers over them: a point that falls inside a span must stay
                    // readable, and it is the point that is the finer mark.
                    for m in lane.sortedMarkers where m.isRegion {
                        let x0 = m.time * pixelsPerSecond
                        let x1 = m.endTime * pixelsPerSecond
                        if x1 < visX0 || x0 > visX1 { continue }
                        draw(region: m, lane: lane, x0: x0, x1: x1, y: y,
                             tint: color(m, on: lane), context: &context)
                    }
                    for m in lane.sortedMarkers where !m.isRegion {
                        let x = m.time * pixelsPerSecond
                        if x < visX0 || x > visX1 { continue }
                        let wall = edgesPx.first { $0 > x + 0.5 } ?? size.width
                        draw(marker: m, lane: lane, x: x, y: y, limitX: wall,
                             tint: color(m, on: lane), context: &context)
                    }
                }
            }
            .frame(width: totalDuration * pixelsPerSecond,
                   height: Double(lanes.count) * rowHeight)

            // The rename field: it exists only for the marker being renamed, so nothing else in the
            // band ever takes a hit (@see the note on the type).
            if let id = renamingID,
               let hit = lanes.enumerated().compactMap({ row, lane -> (Int, MarkerLane, Marker)? in
                   lane.markers.first { $0.id == id }.map { (row, lane, $0) }
               }).first {
                MarkerRenameField(initial: hit.2.name,
                                  onCommit: { onRename(id, $0) })
                    .frame(width: 130, height: rowHeight - 3)
                    .offset(x: hit.2.time * pixelsPerSecond + (hit.2.isRegion ? 4 : 8),
                            y: Double(hit.0) * rowHeight + 1.5)
            }
        }
    }

    private func draw(region m: Marker, lane: MarkerLane, x0: Double, x1: Double, y: Double,
                      tint: Color, context: inout GraphicsContext) {
        let sel = isSelected(lane, m)
        let rect = CGRect(x: x0, y: y + 2, width: max(2, x1 - x0), height: rowHeight - 4)
        let shape = Path(roundedRect: rect, cornerRadius: 4)
        context.fill(shape, with: .color(tint.opacity(sel ? 0.55 : 0.30)))
        context.stroke(shape,
                       with: .color(sel ? .accentColor : tint.opacity(0.85)),
                       lineWidth: sel ? 1.5 : 0.75)
        guard rect.width > 16,
              // A name must not run past the span it names, otherwise it would read as belonging
              // to whatever follows. Cut to fit rather than clipped flat: the ellipsis says the
              // name goes on, where a letter sliced down the middle says nothing.
              let label = fitted(m.name, weight: .medium, maxWidth: rect.width - 8,
                                 context: context)
        else { return }
        context.drawLayer { inner in
            inner.clip(to: shape)
            inner.draw(label.foregroundColor(Color.primary.opacity(0.85)),
                       at: CGPoint(x: rect.minX + 4, y: rect.midY), anchor: .leading)
        }
    }

    private func fitted(_ name: String, weight: Font.Weight, maxWidth: Double,
                        context: GraphicsContext) -> Text? {
        fittedMarkerLabel(name, size: 9, weight: weight, maxWidth: maxWidth, context: context)
    }

    /// `limitX` — where this name has to stop: the next mark on the row, or the row's end.
    private func draw(marker m: Marker, lane: MarkerLane, x: Double, y: Double,
                      limitX: Double = .greatestFiniteMagnitude,
                      tint: Color, context: inout GraphicsContext) {
        let sel = isSelected(lane, m)
        let stroke = sel ? Color.accentColor : tint
        // A pennant: the tick carries the time, the flag carries the eye. Drawn to the RIGHT of the
        // tick, in the direction the name reads, so that the mark and its name are one shape.
        var tick = Path()
        tick.move(to: CGPoint(x: x, y: y + 1))
        tick.addLine(to: CGPoint(x: x, y: y + rowHeight - 1))
        context.stroke(tick, with: .color(stroke), lineWidth: sel ? 1.8 : 1.1)

        var flag = Path()
        flag.move(to: CGPoint(x: x, y: y + 1.5))
        flag.addLine(to: CGPoint(x: x + 6, y: y + 4.5))
        flag.addLine(to: CGPoint(x: x, y: y + 7.5))
        flag.closeSubpath()
        context.fill(flag, with: .color(stroke.opacity(sel ? 1.0 : 0.85)))

        // 3 px of air before the next mark: a name that ran right into the following tick would
        // read as belonging to it.
        guard let label = fitted(m.name, weight: sel ? .semibold : .regular,
                                 maxWidth: limitX - (x + 8) - 3, context: context) else { return }
        context.draw(label.foregroundColor(sel ? Color.accentColor : Color.primary.opacity(0.8)),
                     at: CGPoint(x: x + 8, y: y + rowHeight / 2 + 2), anchor: .leading)
    }
}

// MARK: - The rename field

/// The inline field, shared by a marker and a row's name. Split out of the band because the two
/// use it and a `@FocusState` cannot be handed around: it has to live in the view that owns the
/// field.
struct MarkerRenameField: View {
    let initial: String
    /// The text's font (a marker's name by default).
    var font: Font = .system(size: 9, weight: .medium)
    /// true = losing the keyboard focus ENDS the edit and commits what was typed, like the field's
    /// disappearance does (a field that is not taken off screen by anything else, as a row of the
    /// Inputs tab). The markers rely on the model removing the field instead.
    var commitsOnFocusLoss: Bool = false
    /// nil = cancelled (Esc). Otherwise the new text.
    let onCommit: (String?) -> Void

    @State private var text: String = ""
    /// One way out, once. Esc, Return and the field's DISAPPEARANCE all end the edit, and the
    /// last of the three fires on its way out of every other: without the latch, a Return would
    /// commit, take the field off screen and commit a second time.
    @State private var done = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField(noLabel, text: $text)
            .font(font)
            .textFieldStyle(.plain)
            .padding(.horizontal, 3)
            .background(RoundedRectangle(cornerRadius: 4).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.accentColor, lineWidth: 1))
            .focused($focused)
            .onChangeCompat(of: focused) { was, now in
                if commitsOnFocusLoss, was, !now { finish(text) }
            }
            .onSubmit { finish(text) }
            .onExitCommand { finish(nil) }
            // Deselecting takes the field away (@see EditViewModel.selectedAnnotation): what was
            // typed is KEPT rather than dropped. Clicking elsewhere is how one normally leaves a
            // field, and a click that silently threw the name away would be a trap.
            .onDisappear { finish(text) }
            .onAppear {
                text = initial
                // One turn later: the field has to EXIST before the focus reaches it, exactly as in
                // SoundBlockView — setting the flag in the same turn changes nothing and the field
                // never takes the keyboard.
                DispatchQueue.main.async {
                    focused = true
                    // The whole name SELECTED, so that typing replaces it (11 December 2026): ⌘R is asked
                    // to rename, and a rename starts from a blank slate far more often than from an edit.
                    DispatchQueue.main.async { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
                }
            }
    }

    private func finish(_ value: String?) {
        guard !done else { return }
        done = true
        onCommit(value)
    }
}

// MARK: - The rows' labels, pinned to the viewport's right edge

/// The labels of the band's rows (« Name ● »), and the button that governs them.
///
/// PINNED, not scrolled: a row's name is its identity, and an identity that goes off with the
/// horizontal scroll stops naming anything. It therefore lives in the timeline's overlay layer —
/// the same one the tool indicator uses — and not in the canvas.
///
/// Pinned to the RIGHT edge, just before the flag button: a region or a marker that starts at the
/// very beginning of the project used to sit under the pill and could be neither taken, dragged
/// nor cropped by its own edge. The label is drawn here and resolved by the CANVAS — it takes no
/// click of its own (`allowsHitTesting(false)`, except while its rename field is up): the click
/// that selects the row and the right click that opens its menu are read geometrically, off the
/// SAME arithmetic (@see MarkerLaneHeaderGeometry, TimelineView.markerLaneLabelHit). An AppKit
/// local monitor sees a right click before the view hierarchy does, so a view laid here could never
/// be reached by it — and a label SwiftUI hit-tests on its own is a label whose drawn edge and
/// whose answering edge are two things that can drift.
struct MarkerLaneHeaderView: View {
    let lanes: [MarkerLane]
    let allLanes: [MarkerLane]
    /// Where the rows start in the header.
    let lanesTop: Double
    /// The band's scale and the scroll, which together say where a row's marks stand next to these
    /// pinned labels. @see `drawnNameWidth`.
    var pixelsPerSecond: Double = 1
    /// The LIVE scroll, read here and nowhere else in a body: passed as the object, its `x` is
    /// touched inside this view, so a scrolling frame invalidates these few rows and not the
    /// timeline. Exactly what `StickyToViewportTop` does with the vertical. @see TimelineScrollAnchor
    var anchor: TimelineScrollAnchor? = nil
    /// The viewport's width: the labels are measured from its right edge.
    var viewportWidth: Double = 0
    var renamingID: UUID? = nil
    /// The row selected (its label was clicked): drawn with an accent outline.
    var selectedLaneID: UUID? = nil
    var onToggle: (UUID) -> Void = { _ in }
    var onCreate: () -> Void = {}
    var onDelete: (UUID) -> Void = { _ in }
    var onRename: (UUID, String?) -> Void = { _, _ in }
    var onRecolor: (UUID, Int) -> Void = { _, _ in }

    private var rowHeight: Double { MarkerBandGeometry.rowHeight }

    /// The natural width of a name, as drawn (9 pt medium).
    static func measuredNameWidth(_ name: String) -> Double {
        Double((name as NSString).size(withAttributes:
            [.font: NSFont.systemFont(ofSize: 9, weight: .medium)]).width)
    }

    /// The width a row's name is really drawn at, for a given scale, scroll and viewport width —
    /// THE shared function: the view frames its `Text` to exactly this, and the canvas's hit-test
    /// reads it too, so what one sees is what answers.
    ///
    /// The name gives way to the marks, progressively (the room there is, then an ellipsis, then
    /// nothing). What pulls on it is a mark's RIGHT edge — a region's END, a marker's instant
    /// (decision C): a region that starts at 0 and runs on under the label is no reason for the
    /// name to leave. The dot stays whatever happens: it carries the row's colour.
    static func drawnNameWidth(_ lane: MarkerLane, renaming: Bool,
                               pps: Double, scrollX: Double, vw: Double) -> Double {
        let edges = lane.markers.map { ($0.isRegion ? $0.endTime : $0.time) * pps - scrollX }
        let room = MarkerLaneHeaderGeometry.nameRoom(edgesX: edges, vw: vw)
        return MarkerLaneHeaderGeometry.drawnNameWidth(measured: measuredNameWidth(lane.name),
                                                       room: room, renaming: renaming)
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        // The live scroll, touched here and nowhere else (@see `anchor`).
        let scroll = Double(anchor?.x ?? 0)
        HStack(alignment: .top, spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(lanes) { lane in
                    row(lane, scroll: scroll)
                        .frame(height: rowHeight, alignment: .trailing)
                }
            }
            clampButton
        }
        .padding(.top, lanesTop)
    }

    @ViewBuilder
    private func row(_ lane: MarkerLane, scroll: Double) -> some View {
        let renaming = renamingID == lane.id
        let selected = selectedLaneID == lane.id
        let w = Self.drawnNameWidth(lane, renaming: renaming, pps: pixelsPerSecond,
                                    scrollX: scroll, vw: viewportWidth)
        HStack(spacing: MarkerLaneHeaderGeometry.gap) {
            if renaming {
                // A field keeps its full width whatever is under it: one is TYPING, and a box that
                // shrank to nothing would leave the keyboard with nowhere to go. It is transient,
                // and the mark it covers comes back the moment the name is committed.
                MarkerRenameField(initial: lane.name) { onRename(lane.id, $0) }
                    .frame(width: MarkerLaneHeaderGeometry.nameMaxWidth)
            } else if w > 0 {
                // Cut to EXACTLY the width the hit-test reads.
                Text(lane.name)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(selected ? HierarchicalShapeStyle.primary
                                              : HierarchicalShapeStyle.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: w, alignment: .trailing)
            }
            // The dot IS the row's colour, so it is where one goes to change it: a RIGHT CLICK on
            // the label opens the row's menu (Rename…, then the palette), and what the palette sets
            // is the row's DEFAULT — every mark on the row follows, except those given a hue of
            // their own.
            Circle()
                .fill(ObjectColorPalette.color(at: lane.colorIndex))
                .frame(width: MarkerLaneHeaderGeometry.dotSize, height: MarkerLaneHeaderGeometry.dotSize)
                .help(L("markers.lane.color.help"))
        }
        .padding(.horizontal, MarkerLaneHeaderGeometry.pillPad)
        .padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 4).fill(.regularMaterial).opacity(0.92))
        // The selected row: an accent outline round the pill (the band itself does not change).
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 4).stroke(Color.accentColor, lineWidth: 1.5)
            }
        }
        .padding(.trailing, MarkerLaneHeaderGeometry.rowTrailingPad)
        // Not a hit target — the canvas answers for it — except while the rename field is up: that
        // field has to take the keyboard and the mouse.
        .allowsHitTesting(renaming)
    }

    private var clampButton: some View {
        Menu {
            // A Toggle rather than a Button with a tick glued in front of the name: AppKit then
            // draws the checkmark itself, and — the real reason — an interpolated string handed to
            // a `Label`/`Button` is read as a translation KEY and poured into the catalogue by
            // Xcode's extraction (@see CLAUDE.md, the `%@%@` trap).
            ForEach(allLanes) { lane in
                Toggle(isOn: Binding(get: { lane.isVisible },
                                     set: { _ in onToggle(lane.id) })) {
                    Text(verbatim: lane.name)
                }
            }
            if !allLanes.isEmpty { Divider() }
            Button(L("markers.lane.new")) { onCreate() }
            if !allLanes.isEmpty {
                Menu(L("markers.lane.deleteMenu")) {
                    ForEach(allLanes) { lane in
                        Button(lane.name) { onDelete(lane.id) }
                    }
                }
            }
        } label: {
            // A flag: the band's own sign, the shape already drawn on every point marker in it.
            // The filter glyph it replaced said 'narrow a list down', which is not what this does.
            Image(systemName: "flag.square.fill")
                .font(.system(size: 12, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 26)
        .padding(.trailing, 6)
        .help(L("markers.lane.menu.help"))
    }
}
