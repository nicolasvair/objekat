import SwiftUI
import AppKit
import Perception
import UniformTypeIdentifiers

// MARK: - The settings of the « Curves » and « LUT » image effects
//
// Shown in the effect's window above its knob (the mix, automated like any knob). The curve editor speaks
// the automation band's language (@see AutomationBandView): a double click in empty space creates a point,
// a double click on a point deletes it, a point is dragged, and a point under the hand lights up and says its
// value — the same halo, the same badge. One undo per gesture. ⌥ + double click on the box puts the curve
// shown back to the straight line (the band's ⌥ + double click straightens a segment).
// Under the curve, in grey, the intensity histogram of the picture ENTERING the effect (the effects before
// it applied), at the displayed position (@see VideoPlayerEngine.histogram, `video.effect.histogram`).

struct VideoCurvesEditor: View {
    var viewModel: EditViewModel
    let objectID: UUID
    let effect: VideoEffect

    @State private var channel: VideoCurveSet.Channel = .master
    /// The point held by the drag (index in the curve shown), and whether its undo point was pushed.
    @State private var held: Int? = nil
    @State private var undoPushed = false
    /// The curve as the gesture left it. The view's `effect` is a copy taken at the last redraw: a point
    /// created by a double click is not in it until the next one, so the drag that follows read the OLD
    /// list and moved the point AFTER the new one (the « double click shifts the next point » bug).
    @State private var working: [VideoCurvePoint]? = nil
    /// A press is under way (set at its first event, whatever that event's translation).
    @State private var pressed = false
    /// True while the drag gesture lives: a gesture CANCELLED (no `onEnded`) still resets the press.
    @GestureState private var live = false
    /// The histogram drawn under the curve (fractions per bin), nil while none is known.
    @State private var histogram: [Double]? = nil
    @State private var histogramAt: TimeInterval = 0
    @State private var hover: CGPoint? = nil
    @State private var lastDown: (at: TimeInterval, p: CGPoint)? = nil

    private let side: CGFloat = 288
    private let grab: CGFloat = 8

    var body: some View { WithPerceptionTracking { content } }

    private var curves: VideoCurveSet { effect.curves ?? .identity }
    private var points: [VideoCurvePoint] { working ?? curves[channel] }

    private static func color(_ c: VideoCurveSet.Channel) -> Color {
        switch c { case .master: return .primary; case .red: return .red
                   case .green: return .green; case .blue: return .blue }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Picker("", selection: $channel) {
                    ForEach(VideoCurveSet.Channel.allCases, id: \.self) { c in
                        Text(L("video.fx.curves.channel.\(c.rawValue)")).tag(c)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Button(L("video.fx.curves.reset")) {
                    viewModel.resetVideoEffectCurves(effect.id, of: objectID, channel: channel)
                }
                .controlSize(.small)
                .disabled(VideoCurveMath.isLine(points))
            }
            box
        }
        .task(id: histogramKey) { await refreshHistogram(histogramKey) }
    }

    // MARK: Histogram

    /// What the histogram depends on: the layers of the displayed instant, THIS effect's own settings left
    /// out (the picture entering it does not change when its curve is bent — no recompute while dragging).
    private var histogramKey: [VideoLayer] {
        guard let session = CommandContext.shared.session else { return [] }
        let t = session.displayedPosition
        return VideoResolver.layers(at: t, in: viewModel.videoObjectIndex).everyLayer
            .filter { VideoEffect.leaves($0.effects).contains { $0.id == effect.id } }
            .map { l in var l = l; l.effects = Self.neutral(l.effects, effect.id); return l }
    }

    private static func neutral(_ chain: [VideoEffect], _ id: UUID) -> [VideoEffect] {
        chain.map { e in
            var e = e
            if e.id == id { e.curves = nil; e.values = [:] }
            if var r = e.rack { r.voices = r.voices.map { neutral($0, id) }; e.rack = r }
            return e
        }
    }

    /// At most a few times a second (the playhead moves the key 20 times a second while playing): the
    /// exact frame is decoded off the main thread.
    private func refreshHistogram(_ key: [VideoLayer]) async {
        guard !key.isEmpty, let session = CommandContext.shared.session,
              let composer = session.videoPreview.composer else { histogram = nil; return }
        let wait = 0.2 - (ProcessInfo.processInfo.systemUptime - histogramAt)
        if wait > 0 {
            try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            if Task.isCancelled { return }
        }
        histogramAt = ProcessInfo.processInfo.systemUptime
        // The real layers, this effect's settings back (only what comes BEFORE it is drawn).
        let layers = VideoResolver.layers(at: session.displayedPosition, in: viewModel.videoObjectIndex)
        let fx = effect.id
        let h = await Task.detached(priority: .utility) {
            VideoPlayerEngine.histogram(layers: layers, effectID: fx, composer: composer, bins: 128, maxSide: 192)
        }.value
        histogram = h
    }

    private func histogramPath(_ bins: [Double]) -> Path? {
        guard bins.count >= 2 else { return nil }
        // The peak without the two ends: a letterbox's black or a burnt sky would flatten the rest.
        let inner = bins.dropFirst().dropLast()
        let peak = max(inner.max() ?? 0, 1e-9)
        var p = Path()
        p.move(to: CGPoint(x: 0, y: side))
        for (i, v) in bins.enumerated() {
            let x = CGFloat(i) / CGFloat(bins.count - 1) * side
            p.addLine(to: CGPoint(x: x, y: side - CGFloat(min(1, v / peak)) * side * 0.9))
        }
        p.addLine(to: CGPoint(x: side, y: side))
        p.closeSubpath()
        return p
    }

    // MARK: Drawing

    private func toView(_ p: VideoCurvePoint) -> CGPoint { CGPoint(x: p.x * side, y: (1 - p.y) * side) }
    private func toCurve(_ q: CGPoint) -> VideoCurvePoint {
        VideoCurvePoint(x: min(max(q.x / side, 0), 1), y: min(max(1 - q.y / side, 0), 1))
    }

    private func hit(_ q: CGPoint) -> Int? {
        let near = points.enumerated().map { ($0.offset, hypot(toView($0.element).x - q.x, toView($0.element).y - q.y)) }
            .filter { $0.1 <= grab }
        return near.min { $0.1 < $1.1 }?.0
    }

    private var box: some View {
        let shown = channel
        let set = curves
        let pts = points
        let hovered = hover.flatMap(hit)
        let histo = histogram.flatMap(histogramPath)
        return Canvas { ctx, size in
            let r = CGRect(origin: .zero, size: size)
            ctx.fill(Path(r), with: .color(Color.black.opacity(0.25)))
            if let histo { ctx.fill(histo, with: .color(Color.gray.opacity(0.35))) }
            var grid = Path()
            for i in 1..<4 {
                let k = CGFloat(i) / 4 * side
                grid.move(to: CGPoint(x: k, y: 0)); grid.addLine(to: CGPoint(x: k, y: side))
                grid.move(to: CGPoint(x: 0, y: k)); grid.addLine(to: CGPoint(x: side, y: k))
            }
            ctx.stroke(grid, with: .color(.primary.opacity(0.12)), lineWidth: 0.5)
            var diag = Path(); diag.move(to: CGPoint(x: 0, y: side)); diag.addLine(to: CGPoint(x: side, y: 0))
            ctx.stroke(diag, with: .color(.primary.opacity(0.18)), style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
            // The other curves, faint, under the one being edited.
            for c in VideoCurveSet.Channel.allCases where c != shown && !VideoCurveMath.isLine(set[c]) {
                ctx.stroke(curvePath(set[c]), with: .color(Self.color(c).opacity(0.35)), lineWidth: 1)
            }
            ctx.stroke(curvePath(pts), with: .color(Self.color(shown)), lineWidth: 1.5)
            for (i, p) in pts.enumerated() {
                let q = toView(p)
                if i == hovered || i == held {
                    ctx.fill(Path(ellipseIn: CGRect(x: q.x - 7, y: q.y - 7, width: 14, height: 14)),
                             with: .color(Self.color(shown).opacity(0.25)))
                }
                ctx.fill(Path(ellipseIn: CGRect(x: q.x - 3.5, y: q.y - 3.5, width: 7, height: 7)),
                         with: .color(Self.color(shown)))
            }
            // The badge: the point's value, as the automation band says it.
            if let i = held ?? hovered, pts.indices.contains(i) {
                let p = pts[i]
                let text = Text(verbatim: "\(Int((p.x * 255).rounded())) → \(Int((p.y * 255).rounded()))")
                    .font(.system(size: 10).monospacedDigit())
                let resolved = ctx.resolve(text)
                let s = resolved.measure(in: size)
                let q = toView(p)
                var at = CGPoint(x: q.x + 10, y: q.y - s.height - 8)
                if at.x + s.width + 6 > side { at.x = q.x - s.width - 16 }
                if at.y < 2 { at.y = q.y + 10 }
                let bg = CGRect(x: at.x - 3, y: at.y - 1, width: s.width + 6, height: s.height + 2)
                ctx.fill(Path(roundedRect: bg, cornerRadius: 4), with: .color(Color.black.opacity(0.75)))
                ctx.draw(resolved, at: at, anchor: .topLeading)
            }
        }
        .frame(width: side, height: side)
        .contentShape(Rectangle())
        .onContinuousHoverCompat { phase in
            switch phase {
            case .active(let p): hover = p
            case .ended:         hover = nil
            }
        }
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($live) { _, s, _ in s = true }
            .onChanged { g in
                if !pressed { pressed = true; down(at: g.startLocation) }
                guard let i = held else { return }
                move(i, to: g.location)
            }
            .onEnded { _ in endPress() })
        .onChangeCompat(of: live) { if !live { endPress() } }
    }

    private func curvePath(_ pts: [VideoCurvePoint]) -> Path {
        var p = Path()
        let steps = 96
        for s in 0...steps {
            let x = Double(s) / Double(steps)
            let q = toView(VideoCurvePoint(x: x, y: VideoCurveMath.value(at: x, in: pts)))
            if s == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        return p
    }

    // MARK: Gestures

    /// A mouse-down: a double click creates or deletes (⌥: straightens the curve), a press on a point holds it.
    private func down(at q: CGPoint) {
        let now = ProcessInfo.processInfo.systemUptime
        let isDouble = lastDown.map { now - $0.at <= NSEvent.doubleClickInterval && hypot($0.p.x - q.x, $0.p.y - q.y) <= 4 } ?? false
        lastDown = isDouble ? nil : (now, q)
        if isDouble {
            if NSEvent.modifierFlags.contains(.option) {
                viewModel.resetVideoEffectCurves(effect.id, of: objectID, channel: channel)
                return
            }
            var pts = points
            if let i = hit(q) {
                // The last two points stay: a curve needs two (the band's last point gives the row back).
                guard pts.count > 2 else { return }
                viewModel.beginVideoEffectEdit()
                pts.remove(at: i)
                working = nil
                viewModel.setVideoEffectCurve(effect.id, of: objectID, channel: channel, points: pts)
            } else {
                let c = toCurve(q)
                viewModel.beginVideoEffectEdit()
                pts.append(c)
                let sorted = VideoCurveMath.normalized(pts)
                working = sorted
                viewModel.setVideoEffectCurve(effect.id, of: objectID, channel: channel, points: sorted)
                // The new point stays in the hand: the press that made it can drag it straight away.
                held = sorted.firstIndex { abs($0.x - c.x) < 1e-6 }
                undoPushed = true
            }
            return
        }
        held = hit(q)
        undoPushed = false
    }

    private func endPress() { held = nil; undoPushed = false; pressed = false; working = nil }

    /// The held point to `q`, kept between its neighbours (a point never passes another).
    private func move(_ i: Int, to q: CGPoint) {
        var pts = points
        guard pts.indices.contains(i) else { return }
        var c = toCurve(q)
        let lo = i > 0 ? pts[i - 1].x + 0.01 : 0
        let hi = i < pts.count - 1 ? pts[i + 1].x - 0.01 : 1
        c.x = min(max(c.x, lo), hi)
        guard c != pts[i] else { return }
        if !undoPushed { viewModel.beginVideoEffectEdit(); undoPushed = true }
        pts[i] = c
        working = pts
        viewModel.setVideoEffectCurve(effect.id, of: objectID, channel: channel, points: pts)
    }
}

/// The table of a « LUT » effect: the app's looks, the `.cube` files of the project's `luts/` folder, and
/// « Import a .cube… ».
struct VideoLUTPicker: View {
    var viewModel: EditViewModel
    let objectID: UUID
    let effect: VideoEffect

    var body: some View { WithPerceptionTracking { content } }

    private var currentName: String {
        if let b = effect.lut?.builtin, let look = VideoLUTLook(rawValue: b) { return L(look.labelKey) }
        if let p = effect.lut?.path { return URL(fileURLWithPath: p).deletingPathExtension().lastPathComponent }
        return L("video.fx.lut.none")
    }

    /// The `.cube` files already in the project's `luts/` folder.
    private var projectFiles: [URL] {
        guard let folder = viewModel.lutFolder,
              let list = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return [] }
        return list.filter { $0.pathExtension.lowercased() == "cube" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// The looks, the project's files, then the import. Read at the click.
    private var entries: [SelectorEntry] {
        var list: [SelectorEntry] = VideoLUTLook.allCases.map { look in
            .choice(L(look.labelKey), isOn: effect.lut?.builtin == look.rawValue) {
                viewModel.setVideoEffectLUT(effect.id, of: objectID, .look(look))
            }
        }
        let files = projectFiles
        if !files.isEmpty {
            let chosen = effect.lut?.path.map { URL(fileURLWithPath: $0, isDirectory: false).standardizedFileURL.path }
            list.append(.divider)
            list += files.map { url in
                .choice(url.deletingPathExtension().lastPathComponent, isOn: url.standardizedFileURL.path == chosen) {
                    viewModel.setVideoEffectLUT(effect.id, of: objectID, .file(url.path))
                }
            }
        }
        list.append(.divider)
        list.append(.choice(L("video.fx.lut.import"), isOn: false) { importCube() })
        return list
    }

    private var content: some View {
        let failure = VideoLUTStore.shared.failure(effect.lut)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L("video.fx.lut.table")).frame(width: 100, alignment: .leading)
                SelectorChip(title: currentName) { entries }
                    .fixedSize()
                Spacer(minLength: 0)
            }
            if let failure {
                Text(verbatim: failure).font(.system(size: 10)).foregroundStyle(.red).lineLimit(2)
            }
        }
    }

    private func importCube() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if let cube = UTType(filenameExtension: "cube") { panel.allowedContentTypes = [cube] }
        panel.message = L("video.fx.lut.import.message")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let why = viewModel.importVideoEffectLUT(effect.id, of: objectID, from: url) {
            let alert = NSAlert()
            alert.messageText = L("video.fx.lut.import.failed")
            alert.informativeText = why
            alert.runModal()
        }
    }
}
