import SwiftUI

// The columns' geometry — `sendColWidth`, `sendToggleZoneHeight`, `sendColumnIndex` — lives in
// SendColumns.swift, where it depends on nothing and can be asserted with no screen.

/// The Send tool's overlay: one send knob per aux overlapping the clip, in columns side by
/// side (left → right, in lane order). Inside each column, the content is aligned to the
/// BOTTOM (the knob, the name plus the level, then on/off right at the bottom) for better
/// readability. Purely visual (no hit-testing) — the gestures are handled at canvas level.
///
/// The columns set off from the block's left edge EXCEPT where a crossfade holds it: a zone is
/// the span two objects SHARE (@see EditViewModel+Crossfade), so the knobs of the right-hand one
/// were drawn over pixels its neighbour occupies too — one saw them, and the click landed on
/// whichever of the pair the hit-test reached first. They start after the shared span instead,
/// which is the first pixel that belongs to this object alone.
struct ToolSendLayer: View {
    let rows: [SendRow]
    let blockWidth: Double
    let blockHeight: Double
    /// The block's leading span shared with a crossfaded neighbour, in px (0 = no crossfade
    /// there). The SAME value the hit-testing offsets by (@see sendRowHit): two readings of one
    /// geometry, so a knob one can see is a knob one can turn.
    var leadingInset: Double = 0
    /// The block's VISIBLE portion, local to the block (@see visibleSpan, LiveVisibleSpan): the
    /// columns set off from its left edge so they stay reachable when the block's own edge is
    /// scrolled away. nil = the whole block. The SAME input the hit-testing reads.
    var visibleX: Double = 0
    var visibleWidth: Double? = nil

    /// Where the columns lie: one definition, shared with the hit-testing (@see sendColumnsLayout).
    private var layout: (origin: Double, width: Double, columnWidth: Double) {
        ToolOverlayGeometry.sendLayout(blockWidth: blockWidth, leadingInset: leadingInset,
                                       count: rows.count,
                                       visibleX: visibleX, visibleWidth: visibleWidth)
    }
    private var colW: Double { layout.columnWidth }

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .overlay(alignment: .topLeading) {
                if !rows.isEmpty {
                    HStack(spacing: 0) {
                        ForEach(rows) { row in
                            sendColView(row)
                                .frame(width: colW)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, layout.origin)
                    .allowsHitTesting(false)
                }
            }
    }

    @ViewBuilder
    private func sendColView(_ row: SendRow) -> some View {
        let routed = row.enabled && row.level > sendMinDb
        let accent: Color = routed ? row.color : .white.opacity(0.35)
        let showText = ToolOverlayGeometry.sendShowsText(columnWidth: colW, blockHeight: blockHeight)
        let knobD = ToolOverlayGeometry.sendKnobDiameter(columnWidth: colW, blockHeight: blockHeight,
                                                         showText: showText)

        ZStack {
            // The column's background: emphasised if focused.
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.black.opacity(row.focused ? 0.82 : 0.66))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(row.color.opacity(row.focused ? 0.9 : 0), lineWidth: 1.5)
                )
                .padding(1)

            // The content aligned to the bottom (better readability).
            VStack(spacing: 2) {
                Spacer(minLength: 0)

                // The knob. A level driven by a CURVE is shown faded and carries the automation
                // glyph: it still SAYS what the send is doing — the value it shows is the static
                // one the curve has taken over from — but it no longer answers the hand
                // (@see EditViewModel.selectedSendersWithFreeLevel). The same reading as the signal
                // view's `automationLocked`, on the other surface one reaches a send from.
                ZStack {
                    knob(level: row.level, enabled: routed, focused: row.focused, color: row.color)
                        .opacity(row.automated ? 0.35 : 1)
                    // The glyph stays BRIGHT over the faded knob: the fading says 'this does not
                    // answer', the glyph says why, and a reason as dim as the thing it explains
                    // explains nothing.
                    if row.automated {
                        Image(systemName: FeatureIcons.automated)
                            .font(.system(size: max(7, knobD * 0.5), weight: .bold))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }
                .frame(width: knobD, height: knobD)

                // The name plus the level.
                if showText {
                    Text(row.label)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .padding(.horizontal, 2)
                    Text(levelString(row.level))
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(routed ? 1 : 0.6))
                        .opacity(row.automated ? 0.35 : 1)
                }

                // The on/off button (right at the bottom — its clickable area goes through the canvas).
                ZStack {
                    Circle().stroke(accent.opacity(0.8), lineWidth: 2)
                    if routed { Circle().fill(row.color).padding(3) }
                }
                .frame(width: 16, height: 16)
                .frame(height: sendToggleZoneHeight)
            }
            .padding(.vertical, 2)
        }
        // A send the bridge refuses although it is alive (Q-U10) reads faded, as a locked one does.
        .opacity(row.refusal == nil ? 1 : 0.4)
    }

    /// A rotary knob: a background arc plus a value arc (the aux's colour), and a pointer. A 270° sweep — drawn by
    /// `drawSendKnob` (ToolOverlayDrawing.swift), which the Canvas blocks share. The automation lock
    /// (faded knob + glyph) stays this layer's own, drawn above.
    private func knob(level: Float, enabled: Bool, focused: Bool, color: Color) -> some View {
        Canvas { ctx, size in
            drawSendKnob(ctx, level: level, enabled: enabled, focused: focused, size: size, color: color)
        }
    }

    private func levelString(_ db: Float) -> String {
        ToolOverlayGeometry.sendLevelLabel(db: db, minDb: sendMinDb)
    }
}
