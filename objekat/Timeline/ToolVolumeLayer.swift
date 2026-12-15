import SwiftUI

/// A block's horizontal sub-range (in the canvas's 'content' coordinates), bounded by the
/// visible portion of the viewport. It keeps a tool's controls (volume/pan) reachable when the
/// block overflows the view — a very wide clip, or one scrolled to the point where the edge
/// anchoring the controls is off screen. It returns the block's full range if it fits entirely
/// in the view (so it has no effect in the common case). Used identically by the rendering
/// (SoundBlockView / GroupBlockView) and by the gestures' hit-testing (tap/drag) so that they
func visibleSpan(blockX: Double, blockWidth: Double,
                 scrollOffsetX: CGFloat, viewportWidth: CGFloat) -> (x: Double, width: Double) {
    let x0 = max(blockX, Double(scrollOffsetX))
    let x1 = min(blockX + blockWidth, Double(scrollOffsetX) + Double(viewportWidth))
    guard x1 > x0 else { return (blockX, blockWidth) }
    return (x0, x1 - x0)
}

struct ToolVolumeLayer: View {
    let object: SoundObject
    var showFullOverlay: Bool = true
    // stay aligned.
    // The display is driven by the parent (toolHoveredID through updateToolHover): the block no
    var forceShow: Bool = false
    /// longer detects the hover itself. The cursor is handled by updateCursor at canvas level.
    /// The block's visible sub-window (in coordinates LOCAL to the block) on which to lay the
    var span: (x: Double, width: Double)? = nil

    private var volumeLevelString: String {
        ToolOverlayGeometry.volumeLabel(db: object.volume, compact: false)
    }

    /// A MIDI clip with no instrument: the same pad, mute alone (@see ToolOverlayGeometry.volumeZone).
    private var muteOnly: Bool { GroupInstrumentRule.isEmptyClip(object) }

    private func muteBadge(scale k: Double) -> some View {
        VStack(spacing: 1) {
            Image(systemName: object.isMuted ? "speaker.slash.fill" : "speaker.wave.2")
                .font(.system(size: 9 * k))
            Text(object.isMuted ? L("common.muteBadge") : "M")
                .font(.system(size: 8 * k, weight: .bold))
        }
        .foregroundStyle(object.isMuted ? Color.red : Color.white.opacity(0.6))
    }

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .overlay {
                if forceShow && showFullOverlay {
                    ZStack(alignment: .topLeading) {
                        // A full-block veil: it signals volume mode over the whole clip.
                        Color.black.opacity(ToolOverlayGeometry.volumeFullVeilOpacity)
                        // The controls (mute / ± / level): a pad centred in the block's visible portion.
                        GeometryReader { geo in
                            let spanX = span?.x ?? 0
                            let spanW = span?.width ?? geo.size.width
                            // The controls sit in a PAD of at most 240 px, centred in the visible
                            // span; their zones reach the span's edges (@see ToolOverlayGeometry.volumeZone).
                            let pad = ToolOverlayGeometry.volumePad(spanWidth: spanW)
                            let sw = pad.width
                            let k = ToolOverlayGeometry.volumeIsLarge(spanWidth: spanW, blockHeight: geo.size.height)
                                ? ToolOverlayGeometry.volumeLargeScale : 1
                            if muteOnly {
                                // One zone, the whole visible span: the mute centred in it.
                                ZStack {
                                    if object.isMuted {
                                        Color.red.opacity(ToolOverlayGeometry.volumeMuteTintOpacity)
                                    }
                                    muteBadge(scale: k)
                                }
                                .frame(width: spanW, height: geo.size.height)
                                .offset(x: spanX)
                            } else {
                                if object.isMuted {
                                    // Up to the first divider, from the span's left edge.
                                    Color.red.opacity(ToolOverlayGeometry.volumeMuteTintOpacity)
                                        .frame(width: pad.x + ToolOverlayGeometry.volumeDividerWidth
                                               + ToolOverlayGeometry.volumeMuteColumnWidth(padWidth: sw))
                                        .offset(x: spanX)
                                }
                                HStack(spacing: 0) {
                                    // — Mute —
                                    muteBadge(scale: k)
                                        .frame(width: ToolOverlayGeometry.volumeMuteColumnWidth(padWidth: sw))

                                    Rectangle().fill(Color.white.opacity(0.2))
                                        .frame(width: ToolOverlayGeometry.volumeDividerWidth)

                                    // — +/− (20%) —
                                    VStack(spacing: 0) {
                                        Text(verbatim: "+")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(.white)
                                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                                        Rectangle().fill(Color.white.opacity(0.2)).frame(height: 1)
                                        Text(verbatim: "−")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(.white)
                                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    }
                                    .frame(width: ToolOverlayGeometry.volumeStepColumnWidth(padWidth: sw))

                                    Rectangle().fill(Color.white.opacity(0.2))
                                        .frame(width: ToolOverlayGeometry.volumeDividerWidth)

                                    // — Drag —
                                    VStack(spacing: 2) {
                                        Text(volumeLevelString)
                                            .font(.system(size: 9 * k, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(object.isMuted ? Color.red.opacity(0.8) : Color.white)
                                        Image(systemName: "arrow.up.arrow.down")
                                            .font(.system(size: 7 * k))
                                            .foregroundStyle(Color.white.opacity(0.4))
                                    }
                                    .frame(width: ToolOverlayGeometry.volumeDragColumnWidth(padWidth: sw))
                                }
                                .frame(width: sw, height: geo.size.height)
                                .offset(x: spanX + pad.x)
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .allowsHitTesting(false)
                }
            }
    }
}

// MARK: - Minimal overlay (selected clips not hovered, or clips < 50px wide)

struct ToolVolumeLayerMinimal: View {
    let object: SoundObject
    /// The block's visible sub-window (LOCAL coordinates, @see LiveVisibleSpan): the veil covers the
    /// whole block, but the level reads in the part one can SEE — centred on the block, it sat
    /// off screen whenever the block overflowed the viewport. nil = centred on the block.
    var span: (x: Double, width: Double)? = nil

    private var volumeLevelString: String {
        ToolOverlayGeometry.volumeLabel(db: object.volume, compact: true)
    }

    private func level(large: Bool) -> some View {
        // An object with no fader of its own says only its mute.
        Text(GroupInstrumentRule.isEmptyClip(object)
             ? (object.isMuted ? L("common.muteBadge") : "")
             : volumeLevelString)
            .font(.system(size: large ? 8 * ToolOverlayGeometry.volumeLargeScale : 8,
                          weight: .semibold, design: .monospaced))
            .foregroundStyle(object.isMuted ? Color.red.opacity(0.85) : Color.white.opacity(0.9))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(.horizontal, 2)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Color.black.opacity(ToolOverlayGeometry.volumeMinimalVeilOpacity)
            if object.isMuted { Color.red.opacity(ToolOverlayGeometry.volumeMinimalMuteTintOpacity) }
            GeometryReader { geo in
                let w = span?.width ?? geo.size.width
                level(large: ToolOverlayGeometry.volumeMinimalIsLarge(spanWidth: w, blockHeight: geo.size.height))
                    .frame(width: w, height: geo.size.height)
                    .offset(x: span?.x ?? 0)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .allowsHitTesting(false)
    }
}
