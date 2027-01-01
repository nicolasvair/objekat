import Perception
import SwiftUI

/// The « Tempo » band as it is drawn: the project's, under the ruler, or a group's row. Pure presentation, its gestures are the
/// timeline's (@see TimelineView+TempoBand).
struct TempoBandCanvas: View {
    let geo: TempoBandGeometry
    /// The x the band covers, in the canvas's coordinates.
    let span: ClosedRange<Double>
    let pick: EditViewModel.TempoPick?
    var hover: TempoBandGeometry.Hit? = nil
    /// The figure beside the hand.
    var readout: (at: CGPoint, bpm: Double)? = nil
    var signatures: [(rank: Int, rect: CGRect)] = []
    /// The grid behind the curve; `numbered`: its bars too, where no ruler does it above.
    var lines: [GridLine] = []
    var numbered = false
    var tint: Color = .accentColor
    let visible: ClosedRange<Double>

    var body: some View { WithPerceptionTracking { perceivedBody } }

    private var perceivedBody: some View {
        Canvas { context, _ in
            let x0 = max(span.lowerBound, visible.lowerBound), x1 = min(span.upperBound, visible.upperBound)
            guard x1 > x0 else { return }
            let band = CGRect(x: x0, y: geo.top, width: x1 - x0, height: geo.height)
            context.clip(to: Path(band))
            context.fill(Path(band), with: .color(Color(nsColor: .windowBackgroundColor)))
            context.fill(Path(band), with: .color(tint.opacity(0.06)))
            // The name of the row is at the left of what is shown: no number under it.
            for l in lines {
                let x = l.time * geo.pps
                context.fill(Path(CGRect(x: x - 0.25, y: geo.top, width: 0.5, height: geo.height)), with: .color(.primary.opacity(l.opacity)))
                guard numbered, case .bar(let number, true) = l.kind, number > 0, x > x0 + 70 else { continue }
                context.draw(Text(verbatim: "\(number)").font(.system(size: 9).monospacedDigit()).foregroundColor(.secondary.opacity(0.7)),
                             at: CGPoint(x: x + 3, y: geo.top + 3), anchor: .topLeading)
            }
            if let z = pick?.zone {
                context.fill(Path(CGRect(x: geo.x(z.lowerBound), y: geo.top, width: geo.x(z.upperBound) - geo.x(z.lowerBound), height: geo.height)),
                             with: .color(.accentColor.opacity(0.18)))
            }
            let points = geo.map.points
            var line = Path()
            line.move(to: CGPoint(x: x0, y: geo.y(geo.lineBPM(atX: x0))))
            for p in points {
                let x = geo.x(p.at)
                if x < x0 { continue }
                if x > x1 { break }
                line.addLine(to: CGPoint(x: x, y: geo.y(p.bpm)))
            }
            line.addLine(to: CGPoint(x: x1, y: geo.y(geo.lineBPM(atX: x1))))
            var lit = false
            if case .line = hover { lit = true }
            context.stroke(line, with: .color(tint.opacity(lit ? 1 : 0.8)), lineWidth: lit ? 2.5 : 1.5)
            var free = -Double.greatestFiniteMagnitude          // where the next figure may start
            for (i, p) in points.enumerated() where !geo.map.isBare {
                let x = geo.x(p.at), y = geo.y(p.bpm)
                guard x > x0 - 40, x < x1 + 10 else { continue }
                let taken = pick?.points.contains(i) == true, r = hover == .point(i) ? 5.0 : 3.5
                let dot = Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
                context.fill(dot, with: .color(taken ? .white : tint))
                context.stroke(dot, with: .color(taken ? .accentColor : .white.opacity(0.7)), lineWidth: taken ? 2 : 0.75)
                guard x > free else { continue }
                let text = context.resolve(figure(p.bpm).foregroundColor(.secondary))
                let above = y > geo.top + 16
                context.draw(text, at: CGPoint(x: x + 6, y: above ? y - 2 : y + 2), anchor: above ? .bottomLeading : .topLeading)
                free = x + 8 + Double(text.measure(in: CGSize(width: 80, height: 20)).width)
            }
            if let box = geo.box(of: pick?.points ?? []) {
                context.stroke(Path(box), with: .color(.accentColor.opacity(0.7)), lineWidth: 1)
                for (_, c) in AutomationBoxGrips.centers(of: box) {
                    let r = CGRect(x: c.x - 3, y: min(max(c.y, geo.top + 3), geo.top + geo.height - 3) - 3, width: 6, height: 6)
                    context.fill(Path(r), with: .color(.white))
                    context.stroke(Path(r), with: .color(.accentColor), lineWidth: 1)
                }
            }
            for s in signatures { SignatureTag.draw(geo.map.signatures[s.rank], in: s.rect, picked: pick?.signature == s.rank, context) }
            // The name of the row, held at the left of what is shown; the setting itself when there is no curve.
            let name = geo.map.isBare ? L("tempo.band.name") + "  " + TempoText.display(points[0].bpm) : L("tempo.band.name")
            context.draw(Text(verbatim: name).font(.system(size: 9, weight: .medium)).foregroundColor(.secondary),
                         at: CGPoint(x: x0 + 5, y: geo.top + 3), anchor: .topLeading)
            if let r = readout {
                let text = context.resolve(figure(r.bpm).foregroundColor(.white))
                let size = text.measure(in: CGSize(width: 80, height: 20))
                let at = CGRect(x: min(Double(r.at.x) + 12, x1 - Double(size.width) - 8), y: min(max(Double(r.at.y) - 18, geo.top + 1), geo.top + geo.height - Double(size.height) - 1),
                                width: Double(size.width) + 6, height: Double(size.height))
                context.fill(Path(roundedRect: at, cornerRadius: 3), with: .color(Color(white: 0.2)))
                context.draw(text, at: CGPoint(x: at.midX, y: at.midY))
            }
        }
        .allowsHitTesting(false)
    }

    private func figure(_ bpm: Double) -> Text {
        Text(verbatim: TempoText.display((bpm * 10).rounded() / 10)).font(.system(size: 9, weight: .medium).monospacedDigit())
    }
}

/// A marker of signature: « 3/4 », where its first bar opens.
enum SignatureTag {
    static let size = CGSize(width: 28, height: 12)

    static func draw(_ s: TimeSignatureChange, in r: CGRect, picked: Bool, _ context: GraphicsContext) {
        context.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(picked ? .accentColor : Color(white: 0.35)))
        context.draw(Text(verbatim: "\(s.numerator)/\(s.denominator)").font(.system(size: 9, weight: .semibold).monospacedDigit()).foregroundColor(.white),
                     at: CGPoint(x: r.midX, y: r.midY))
    }
}
