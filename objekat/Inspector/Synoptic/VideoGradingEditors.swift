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

struct VideoCurvesEditor: View {
    var viewModel: EditViewModel
    let objectID: UUID
    let effect: VideoEffect

    @State private var channel: VideoCurveSet.Channel = .master
    /// The point held by the drag (index in the curve shown), and whether its undo point was pushed.
    @State private var held: Int? = nil
    @State private var undoPushed = false
    @State private var hover: CGPoint? = nil
    @State private var lastDown: (at: TimeInterval, p: CGPoint)? = nil

    private let side: CGFloat = 288
    private let grab: CGFloat = 8

    var body: some View { WithPerceptionTracking { content } }

    private var curves: VideoCurveSet { effect.curves ?? .identity }
    private var points: [VideoCurvePoint] { curves[channel] }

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
        return Canvas { ctx, size in
            let r = CGRect(origin: .zero, size: size)
            ctx.fill(Path(r), with: .color(Color.black.opacity(0.25)))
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
                    .font(.system(size: 10, design: .monospaced))
                let resolved = ctx.resolve(text)
                let s = resolved.measure(in: size)
                let q = toView(p)
                var at = CGPoint(x: q.x + 10, y: q.y - s.height - 8)
                if at.x + s.width + 6 > side { at.x = q.x - s.width - 16 }
                if at.y < 2 { at.y = q.y + 10 }
                let bg = CGRect(x: at.x - 3, y: at.y - 1, width: s.width + 6, height: s.height + 2)
                ctx.fill(Path(roundedRect: bg, cornerRadius: 3), with: .color(Color.black.opacity(0.75)))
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
            .onChanged { g in
                if held == nil && g.translation == .zero { down(at: g.startLocation) }
                guard let i = held else { return }
                move(i, to: g.location)
            }
            .onEnded { _ in held = nil; undoPushed = false })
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
                viewModel.setVideoEffectCurve(effect.id, of: objectID, channel: channel, points: pts)
            } else {
                let c = toCurve(q)
                viewModel.beginVideoEffectEdit()
                pts.append(c)
                let sorted = VideoCurveMath.normalized(pts)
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

    private var content: some View {
        let failure = VideoLUTStore.shared.failure(effect.lut)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L("video.fx.lut.table")).frame(width: 100, alignment: .leading)
                Menu(currentName) {
                    ForEach(VideoLUTLook.allCases, id: \.self) { look in
                        Button(L(look.labelKey)) { viewModel.setVideoEffectLUT(effect.id, of: objectID, .look(look)) }
                    }
                    let files = projectFiles
                    if !files.isEmpty {
                        Divider()
                        ForEach(files, id: \.self) { url in
                            Button(url.deletingPathExtension().lastPathComponent) {
                                viewModel.setVideoEffectLUT(effect.id, of: objectID, .file(url.path))
                            }
                        }
                    }
                    Divider()
                    Button(L("video.fx.lut.import")) { importCube() }
                }
                .menuStyle(.borderlessButton)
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
