//
//  InfiniteBusBandView.swift
//  objekat
//
//  The band of an INFINITE bus (an aux or a group with no start/end) in the timeline.
//  Unlike a clip, it has no time edges: it is set on the VISIBLE WINDOW, so that its rounded
//  corners always stay at the left and right of the screen instead of going off with the start
//  of the project. The rest of the visual language is that of the matching block (a pale
//  stem-tinted background, a big radius, and for an aux the 'receives' mesh of
//  GlyphTilePattern), so that an infinite bus stays recognisable as an aux or a group.
//

import SwiftUI
import Perception

struct InfiniteBusBandView: View {
    let item: SoundObject
    /// The stem colour (or a custom colour) carried by the bus.
    let color: Color
    let isSelected: Bool
    let isMuted: Bool
    /// True if anything inside this bus has lost its file — the same statement, and the same look,
    /// a `GroupBlockView` makes (@see `MissingFileLabel`). It is needed HERE and not only there
    /// because an infinite GROUP has no ordinary block at all: this band REPLACES it, so without
    /// this the red would simply vanish the day a group was declared infinite. An aux never
    /// answers true: it has no children.
    var containsMissingFile: Bool = false
    /// The feature badges drawn after the name (@see ObjectFeatureBadges, EditViewModel.featureBadges(of:)).
    var featureBadges: [FeatureBadge] = []
    let blockHeight: Double
    /// The y of the band's top in the canvas.
    let yPos: Double
    /// Being carried onto a row that will not take it (@see EditViewModel.infiniteBusLanding):
    /// the band says so itself, since it is the band that travels under the hand.
    var dragRefused: Bool = false
    /// EXACT horizontal scrolling. The band being set on the visible window, it has to follow to
    /// the pixel: so it goes through the observable object rather than through the parent's notched
    /// culling window, which would make it lag by half a screen. Read here and not in the timeline's
    /// body, this dependency invalidates that band alone. @see TimelineScrollAnchor
    var scrollAnchor: TimelineScrollAnchor
    let viewportWidth: CGFloat

    private var scrollOffsetX: CGFloat { scrollAnchor.x }
    /// Rendering the composite of the children for an infinite GROUP (an aux has no content).
    var waveformCache: WaveformCache
    let pixelsPerSecond: Double
    let waveformDisplayDB: Double
    /// The attached FX links switched off (@see EditViewModel.offFXLinkIDs): their gain stages are
    /// left out of the drawn gain of the bus and of its children.
    let offBins: Set<UUID>
    /// Seconds per beat (60 / tempo), for the notes of the MIDI children the composite draws.
    let secPerBeat: Double
    var isRenaming: Bool = false
    var onRename: (String?) -> Void = { _ in }
    /// The Send tool's knob columns of this bus (empty = none: another tool, or nothing to send
    /// to). Laid out exactly like a block's, over the band: a bus that sends carries its buttons
    /// whether it is infinite or not (@see ToolSendLayer, SoundBlockView).
    var sendRows: [SendRow] = []

    @State private var editLabel: String = ""
    @FocusState private var renameFocused: Bool

    /// The same radius as the aux / group blocks (see SoundBlockView.cornerRadius).
    private let cornerRadius: Double = 20
    /// Where the band lies: ONE definition, shared with the hit-testing and the send links
    /// (@see InfiniteBusBandGeometry).
    private var band: (x: Double, width: Double) {
        InfiniteBusBandGeometry.span(scrollX: Double(scrollOffsetX), viewportWidth: Double(viewportWidth))
    }
    private var bandWidth: Double { band.width }

    /// The instant (s) of the band's left edge: it is set on the viewport, not on time 0.
    /// It serves as the reference for the composite of the children, which carry ABSOLUTE startTimes.
    private var bandStartTime: Double {
        pixelsPerSecond > 0 ? band.x / pixelsPerSecond : 0
    }

    /// The bus's own modifier: gain alone. An infinite bus has NEITHER a window NOR fades — so the
    /// composite must be neither bounded nor faded at the edges (fadeIn/Out = 0 ⇒ no gate).
    private var rootMod: WaveformShaping.Modifier {
        WaveformShaping.Modifier(absStart: 0, duration: 0, fadeIn: 0, fadeOut: 0,
                                 gain: WaveformShaping.linearGain(dB: item.waveformDisplayGainDb(offBins: offBins)))
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(Color.white)
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(color.opacity(isSelected ? 0.55 : 0.30))
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(isSelected ? Color.accentColor : color.opacity(0.5),
                              lineWidth: isSelected ? 2 : 1.5)

            // An infinite group: one sees what is INSIDE. The same composite as the group block
            // (GroupWaveformView), simply reset on the band — which starts at the viewport's left edge
            // and not at time 0, hence the `bandStartTime` reference. So it scrolls with the content
            // while the band itself stays full screen.
            if case .group(let children, _) = item.kind {
                GroupWaveformView(
                    waveformCache: waveformCache,
                    children: children,
                    groupStartTime: bandStartTime,
                    pixelsPerSecond: pixelsPerSecond,
                    stemColor: color,
                    blockXPos: band.x,
                    scrollOffsetX: scrollOffsetX,
                    viewportWidth: viewportWidth,
                    rootMod: rootMod,
                    rootMuted: item.isMuted,
                    waveformDisplayDB: waveformDisplayDB,
                    offBins: offBins,
                    secPerBeat: secPerBeat
                )
                .frame(width: bandWidth, height: blockHeight)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            }

            // An aux carries no file: it keeps its 'receives' mesh, infinite or not.
            if item.isAux {
                GlyphTilePattern(color: color.opacity(0.7), tile: 30, glyphSize: 17,
                              iconName: "arrow.down.right.circle")
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                    .allowsHitTesting(false)
            }

            // The Send tool's knobs, at the LEFT of the band — and so of the visible window, where
            // the columns of any block whose own edge is scrolled away already are. The band is
            // wholly on screen by construction (it IS the window), so no visible span to compute:
            // the hit-test reads the same geometry (@see InfiniteBusBandGeometry, sendClipHits).
            if !sendRows.isEmpty {
                ToolSendLayer(rows: sendRows, blockWidth: bandWidth, blockHeight: blockHeight,
                              leadingInset: 0, visibleX: 0, visibleWidth: bandWidth)
            }

            if isMuted {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color.black.opacity(0.38))
                    .allowsHitTesting(false)
            }

            // The refusal, laid over everything: letting go here leaves the bus where it was.
            if dragRefused {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color.red.opacity(0.22))
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .strokeBorder(Color.red, lineWidth: 2)
                    )
                    .allowsHitTesting(false)
            }

            HStack(spacing: 5) {
                Image(systemName: "infinity")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(color.opacity(0.9))
                if !item.isAux {
                    Image(systemName: "folder")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(color.opacity(0.85))
                }
                if isRenaming {
                    TextField(noLabel, text: $editLabel)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.black)
                        .textFieldStyle(.plain)
                        .focused($renameFocused)
                        .onSubmit { onRename(editLabel) }
                        .onExitCommand { onRename(nil) }
                        .onAppear { beginRename() }
                } else {
                    // The fourth drawing of a block's name, and the one most easily forgotten: it
                    // REPLACES a group's block once the bus is infinite, so an icon added to the
                    // other three and not to this one would vanish the day a group became a bus
                    // (@see `MissingFileLabel`, whose red had to learn the same lesson).
                    Image(systemName: ObjectKindIcon.name(for: item))
                        .font(.system(size: TimelineLabelMetrics.infiniteBusIconSize, weight: .medium))
                        .blockIconStyle(missingFile: containsMissingFile)
                        .layoutPriority(2)
                    Spacer().frame(width: 4)
                    // The feature badges at the name's right (@see ObjectFeatureBadges): the name
                    // keeps priority, the badges go when the two do not fit.
                    NameWithFeatureBadges(badges: featureBadges,
                                          size: TimelineLabelMetrics.featureBadgeSize,
                                          color: BlockInk.metaColor(light: false)) {
                        Text(item.displayName)
                            .blockNameStyle(missingFile: containsMissingFile)
                            .lineLimit(1)
                    }
                    .layoutPriority(1)
                }
                if item.isMuted {
                    Text(L("common.muteBadge"))
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.red)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
        }
        .frame(width: bandWidth, height: blockHeight, alignment: .topLeading)
        // Set on the viewport: the band follows the scrolling, and both its ends stay visible.
        .offset(x: band.x, y: yPos)
        // Like the other blocks: selection and dragging are resolved by the parent canvas.
        // Only the renaming field needs the events.
        .allowsHitTesting(isRenaming)
        // See SoundBlockView: `renameFocused` stays true when the field goes away, and the
        // next rename of the same bus would never get focus.
        .onChangeCompat(of: isRenaming) { _, now in
            if now { beginRename() } else { renameFocused = false }
        }
    }

    /// Starts typing a name: the initial text, then focus on the next runloop turn.
    private func beginRename() {
        editLabel = item.label ?? ""
        DispatchQueue.main.async { renameFocused = true }
    }
}

/// The green "+" of a ⌥ copy on an infinite bus's ghost, held at the left of the VISIBLE window like the
/// band itself (hence the exact scroll, read here alone — @see InfiniteBusBandView.scrollAnchor).
struct InfiniteBusCopyBadge: View {
    var scrollAnchor: TimelineScrollAnchor
    let y: Double

    var body: some View {
        WithPerceptionTracking {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.green))
                .offset(x: Double(scrollAnchor.x) + 6, y: y)
                .allowsHitTesting(false)
        }
    }
}
