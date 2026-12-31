import SwiftUI
import Perception

// MARK: - Sound block

struct SoundBlockView: View {
    let object: SoundObject
    let pixelsPerSecond: Double
    /// Seconds per beat at the current tempo (60/bpm) — used to render a MIDI clip's notes.
    var secPerBeat: Double = 0.5
    let rulerHeight: Double
    let blockHeight: Double
    let laneGap: Double
    let isSelected: Bool
    let activeTool: ActiveTool
    var waveformCache: WaveformCache
    let scrollOffsetX: CGFloat
    let viewportWidth: CGFloat
    /// The EXACT scroll, for what has to sit in the part of the block one can SEE (the tool
    /// controls, the consolidation's ring): `scrollOffsetX` above only moves in 512 px notches.
    /// nil = fall back on those. @see LiveScroll
    var liveScroll: LiveScroll? = nil
    let waveformDisplayDB: Double
    /// The gain (dB) the drawn waveform follows: the fader + the serial gain stages (@see
    /// SoundObject.drawnGain(offBins:)), resolved by the caller — which knows the FX links.
    let waveformGain: DrawnGain
    let displayLane: Int
    let stemColor: Color
    /// True if the object is muted in the mix — its own mute, or its stem's — unless a direct solo.
    /// Composed by the view model, not here: @see isMutedInMix. It does not touch `object.isMuted`.
    var isMutedInMix: Bool = false
    /// True if this object's source file could not be found at the last scan: the name goes red
    /// and bold (@see MissingFileLabel). Composed by the parent out of `EditViewModel.isMissing`,
    /// exactly like `isMutedInMix` — the block stays pure presentation and asks the view model
    /// nothing itself.
    var isMissingFile: Bool = false
    /// The feature badges drawn after the name (@see ObjectFeatureBadges, EditViewModel.featureBadges(of:)).
    var featureBadges: [FeatureBadge] = []
    let previewOffset: (dx: Double, dy: Double)?

    let previewResizeDX: Double
    let previewTrimDX: Double
    /// The notes a MIDI take draws while an edge is being pulled (its window on the shared sequence, resolved for
    /// the new edges and already rebased on the new start). nil = the object's own notes.
    var previewMidiNotes: [MidiNote]? = nil
    /// The notes counted at the document's one tempo, where the tempo varies (@see EditViewModel.drawnNotes). nil: the object's own.
    var drawnMidi: (notes: [MidiNote], loop: (start: Double, end: Double)?)? = nil
    let previewFadeIn: Double?
    let previewFadeOut: Double?
    var previewFadeInCurve:  FadeCurve? = nil
    var previewFadeOutCurve: FadeCurve? = nil
    /// The widths, in px, that this block SHARES with a crossfaded neighbour at each end. The
    /// opaque white base is punched out there — two crossfaded blocks occupy the same pixels, and
    /// whichever is drawn second was hiding the other's waveform whole (it happened the moment one
    /// of them was selected, since a selected block leaves the batched Canvas for a view laid over
    /// it). The tints stay: they are translucent, so both waveforms read through them.
    var sharedLeadingPx:  Double = 0
    var sharedTrailingPx: Double = 0
    /// The loop's IN/OUT bounds in preview (seconds local to the block), @see previewLoopRange(for:)
    /// in TimelineView+DragHandler. `nil` if the object does not loop.
    var previewLoopRange: (start: Double, end: Double)? = nil
    /// The shift between the bounds stored and the ones shown while a marker is dragged
    /// (@see previewLoopShift(for:)); nil = derived from the bounds.
    var previewLoopShift: Double? = nil
    var previewLoopPinned: Bool? = nil
    var isToolHovered: Bool = false
    /// The stem the assignment tool is aiming at (nil = the tool is not armed), for the hover veil.
    var stemAssignTarget: StemAssignTarget? = nil
    var sendRows: [SendRow] = []
    var isRenaming: Bool = false
    var isBaking: Bool = false
    /// Where the bake's filling circle reads how far the render has got. Its own observable
    /// object, handed down untouched: only `RenderProgressRing` reads it, so a tick of the render
    /// re-evaluates the circle and not this block. nil = the indeterminate spinner, as before.
    var renderProgress: RenderProgressStore? = nil
    /// True if this consolidated object bake captures content that is now stale
    /// (`EditViewModel.isStale`) — a warning badge, see EditViewModel+Consolidate.
    var isStale: Bool = false
    /// True when OTHER instances are following this object live (a live mirror, for the length of
    /// the opening) — a small discreet indicator, not in the way. See EditViewModel+Consolidate.
    var isPreviewing: Bool = false
    /// True while this placement's definition is being re-baked AUTOMATICALLY in the background
    /// (a transitive cascade after a dependency changed). It replaces the frozen 'stale' flag with
    /// a transient indicator. See EditViewModel+Consolidate.cascadeRebakeStaleFixpoint.
    var isRecomputing: Bool = false
    /// True briefly (~15 s) after an instance has just been RESYNCED (the re-bake finished)
    /// — a transient ✓ taking over from the spinner. See EditViewModel.recentlyResyncedConsolidateIDs.
    var isResynced: Bool = false
    /// True if THIS instance is the OPEN consolidated object (the top of the stack): it shows the cancel
    /// button (✕) next to the live indicator. The click is resolved geometrically by the parent
    /// canvas (TimelineView+TapHandler), and the block stays pure presentation.
    var isEditing: Bool = false
    var onRename: (String?) -> Void = { _ in }

    @State private var editLabel: String = ""
    @FocusState private var renameFocused: Bool

    /// Everything that depends on a gesture under way — length, fades, place, source offset, loop —
    /// is read from ONE definition shared with the batched Canvas (@see BlockPreviewGeometry).
    private var geo: BlockPreviewGeometry {
        BlockPreviewGeometry(object: object, pixelsPerSecond: pixelsPerSecond,
                             previewOffset: previewOffset,
                             resizeDX: previewResizeDX, trimDX: previewTrimDX,
                             previewFadeIn: previewFadeIn, previewFadeOut: previewFadeOut,
                             previewFadeInCurve: previewFadeInCurve,
                             previewFadeOutCurve: previewFadeOutCurve,
                             previewLoopRange: previewLoopRange,
                             previewLoopShift: previewLoopShift,
                             previewLoopPinned: previewLoopPinned)
    }
    private var effectiveDuration: Double { geo.effectiveDuration }
    private var effectiveFadeIn: Double  { geo.effectiveFadeIn }
    private var effectiveFadeOut: Double { geo.effectiveFadeOut }
    private var fadeInPx: Double  { geo.fadeInPx }
    private var fadeOutPx: Double { geo.fadeOutPx }
    private var effectiveFadeInCurve:  FadeCurve { geo.effectiveFadeInCurve }
    private var effectiveFadeOutCurve: FadeCurve { geo.effectiveFadeOutCurve }
    /// The loop's IN/OUT bounds for display (px local to the block). `nil` if the object does not loop.
    private var loopMarkerPx: (start: Double, end: Double)? { geo.loopMarkerPx }

    private var laneStep: Double { blockHeight + laneGap }
    /// The block's effective colour (border, controls): a custom colour if one is assigned,
    /// otherwise the stem's. Two things do NOT follow it. The BACKGROUND splits into two zones when
    /// a custom colour is set — the name band in the custom colour, the body in the stem's colour
    /// (see `body`). And the CONTENT — the waveform, the MIDI note preview — stays in the stem's
    /// colour whatever happens: it reads on the block's body, which is precisely the stem's zone
    /// (and that is already what a group does, see GroupBlockView).
    private var effectiveColor: Color { object.customColor ?? stemColor }
    /// The name, its glyph and its meta summary are written in WHITE when the object's own colour
    /// makes a dark band (@see `SoundObject.bandWantsLightInk`; the Canvas reads the same rule).
    private var lightInk: Bool { object.bandWantsLightInk(selected: isSelected) }
    /// Rounded corners: an AUX takes the same radius as groups; otherwise the clip's radius.
    /// Defined on the model so that the link halos draw the same radius as the block
    /// (see SoundObject.blockCornerRadius).
    private var cornerRadius: Double { object.blockCornerRadius }
    private var blockWidth: Double { geo.blockWidth }
    private var xPos: Double { geo.xPos }
    /// The effective source offset (@see BlockPreviewGeometry.effectiveSourceOffset): EXACTLY
    /// `object.sourceOffset` outside a trim under way, so the waveform does not jump when the block
    /// moves between the shared Canvas and this view.
    private var effectiveSourceOffset: Double { geo.effectiveSourceOffset }
    private var yPos: Double {
        geo.yPos(rulerHeight: rulerHeight, displayLane: displayLane, laneStep: laneStep)
    }

    /// Hands `content` the block's visible sub-window (in LOCAL coordinates) on which to lay the
    /// tool controls, so that they stay reachable when the block overflows the viewport — read from
    /// the EXACT scroll, like the gestures' hit-tests. See `LiveVisibleSpan`, `visibleSpan`.
    private func withToolSpan<C: View>(needed: Bool = true,
                                       @ViewBuilder _ content: @escaping ((x: Double, width: Double)) -> C) -> some View {
        LiveVisibleSpan(live: liveScroll, blockX: xPos, blockWidth: blockWidth,
                        scrollOffsetX: scrollOffsetX, viewportWidth: viewportWidth,
                        needed: needed, content: content)
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        ZStack(alignment: .leading) {
            // A pale background (= white plus a faint tint) so as to carry the colour identity without saturating.
            // With no custom colour: a uniform stem tint, the behaviour unchanged. With a custom
            // colour: the top band — the one carrying the NAME — takes the custom colour, and the
            // body keeps the stem's. The colour chosen therefore reads with the clip's title,
            // without ever losing the stem membership, which occupies all the rest.
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(Color.white)
                .mask { OpaqueBaseMask(leading: sharedLeadingPx, trailing: sharedTrailingPx) }
            if let custom = object.customColor {
                VStack(spacing: 0) {
                    UnevenRoundedRectangleCompat(topLeadingRadius: cornerRadius, topTrailingRadius: cornerRadius)
                        .fill(custom.opacity(ObjectColorChoice.bandOpacity(selected: isSelected)))
                        .frame(height: max(3, blockHeight * 0.20))
                    UnevenRoundedRectangleCompat(bottomLeadingRadius: cornerRadius, bottomTrailingRadius: cornerRadius)
                        .fill(stemColor.opacity(isSelected ? 0.55 : 0.30))
                }
            } else {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(stemColor.opacity(isSelected ? 0.55 : 0.30))
            }
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(isSelected ? effectiveColor.opacity(0.9) : effectiveColor.opacity(0.3), lineWidth: 1.5)
 
            // The waveform — an aux has no file (it only receives) → no waveform,
            // just a chequerboard of the 'receives' icon.
            if object.isAux {
                GlyphTilePattern(color: effectiveColor.opacity(0.7), tile: 30, glyphSize: 17, iconName: "arrow.down.right.circle")
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                    .allowsHitTesting(false)
            } else if object.isMIDI {
                // A MIDI clip: no audio file → a small note preview (instead of the waveform).
                MidiNotesPreview(notes: previewMidiNotes ?? drawnMidi?.notes ?? object.midiNotes, secPerBeat: secPerBeat,
                                 pixelsPerSecond: pixelsPerSecond,
                                 xOffset: previewMidiNotes == nil ? geo.midiContentDX : 0, color: stemColor,
                                 isMuted: object.isMuted,
                                 loopRange: drawnMidi.map(\.loop) ?? geo.effectiveLoopRange)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                    .allowsHitTesting(false)
            } else {
                // An image: the movie's thumbnails, the same drawing as the batched Canvas's. With the waveform below
                // when the object has a sound as well.
                let waveTop = object.showsPicture && !object.isPicture
                    ? VideoThumbnailDrawing.band(blockHeight: blockHeight).waveY : 0
                if object.showsPicture { PictureThumbnailsView(
                    picture: VideoThumbnailDrawing.Picture(
                        object, sourceOffset: effectiveSourceOffset, duration: effectiveDuration,
                        fadeIn: effectiveFadeIn, fadeOut: effectiveFadeOut,
                        curveIn: effectiveFadeInCurve, curveOut: effectiveFadeOutCurve,
                        loop: .some(geo.effectiveLoopRange), isMuted: object.isMuted || isMutedInMix),
                    xPos: xPos, scrollOffsetX: scrollOffsetX, viewportWidth: viewportWidth,
                    pixelsPerSecond: pixelsPerSecond, isBand: !object.isPicture)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                .allowsHitTesting(false) }
                if !object.isPicture { TimelineWaveformView(
                    waveformCache: waveformCache,
                    filePath: object.filePath,
                    sourceOffset: effectiveSourceOffset,
                    pixelsPerSecond: pixelsPerSecond,
                    scrollOffsetX: scrollOffsetX,
                    viewportWidth: viewportWidth,
                    xPos: xPos,
                    stemColor: stemColor,
                    isSelected: isSelected,
                    clipDuration: effectiveDuration,
                    speedRatio: object.speedRatio,
                    isReversed: object.isReversed,
                    speedWarp: geo.effectiveSpeedWarp,
                    gain: waveformGain.from(previewTrimDX / pixelsPerSecond),
                    fadeIn: effectiveFadeIn,
                    fadeOut: effectiveFadeOut,
                    curveIn: effectiveFadeInCurve,
                    curveOut: effectiveFadeOutCurve,
                    isMuted: object.isMuted,
                    waveformDisplayDB: waveformDisplayDB,
                    loopRange: geo.effectiveLoopRange,
                    channelMode: object.channelMode
                )
                .padding(.top, waveTop)
                // The same radius as the block: a block with a large radius carries its waveform, which
                // starts at x=0, and would otherwise spill out of the corners.
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius)) }
            }

            // Fades — the veil's lower edge IS the curve (@see FadeVeilShape).
            if fadeInPx > 0 {
                FadeVeilShape(curve: effectiveFadeInCurve, widthPx: fadeInPx, side: .in)
                    .fill(Color.black.opacity(0.30))
            }
            if fadeOutPx > 0 {
                FadeVeilShape(curve: effectiveFadeOutCurve, widthPx: fadeOutPx, side: .out)
                    .fill(Color.black.opacity(0.30))
            }

            // The loop's IN/OUT markers: two full-height vertical bars, with a small flag at the top
            // for the grip — @see SoundObject.loopMarkerLocalRange, [[loop-item-plan]].
            if let lm = loopMarkerPx {
                LoopRangeMarkersView(startPx: lm.start, endPx: lm.end,
                                     blockWidth: blockWidth, blockHeight: blockHeight,
                                     color: LoopRangeMarkersView.loopColor)
                    .allowsHitTesting(false)
            }

            // Volume overlay — an isolated view (the same logic as ToolCutLayer)
            if activeTool == .toolVolume {
                // The rules (narrow = < 50 px, who shows what) are ToolOverlayGeometry's, shared
                // with the gestures and the Canvas drawing.
                let plan = ToolOverlayGeometry.volumePlan(blockWidth: blockWidth, isSelected: isSelected,
                                                          isToolHovered: isToolHovered)
                // A NARROW block keeps the culling window's span (`needed: false`): its label is a
                // few pixels wide, and following the exact scroll costs a re-evaluation per frame
                // for every block a viewport edge can cut — measured on 480 narrow blocks.
                withToolSpan(needed: plan.needsExactSpan) { span in
                    if plan.showMinimal {
                        ToolVolumeLayerMinimal(object: object, span: span)
                    }
                    ToolVolumeLayer(object: object, showFullOverlay: !ToolOverlayGeometry.isNarrow(blockWidth: blockWidth),
                                    forceShow: isToolHovered, span: span)
                }
            }

            // Pan overlay — an isolated view
            if activeTool == .toolPan {
                let plan = ToolOverlayGeometry.panPlan(blockWidth: blockWidth, isSelected: isSelected,
                                                       isToolHovered: isToolHovered)
                withToolSpan(needed: plan.needsExactSpan) { span in
                    ToolPanLayer(object: object, alwaysShowOverlay: plan.shown, span: span)
                }
            }

            // Stem overlay — the hover veil naming the stem the click will assign.
            if activeTool == .toolStemAssign, let t = stemAssignTarget {
                withToolSpan(needed: isToolHovered) { span in
                    ToolStemLayer(target: t, forceShow: isToolHovered,
                                  span: span, cornerRadius: cornerRadius)
                }
            }

            // Send overlay — one send knob per aux overlapping the clip.
            if activeTool == .toolAux && !sendRows.isEmpty {
                // In the block's VISIBLE portion, read from the exact scroll (@see withToolSpan):
                // the knobs must not go off screen with the block's left edge.
                withToolSpan { span in
                    ToolSendLayer(rows: sendRows, blockWidth: blockWidth, blockHeight: blockHeight,
                                  leadingInset: sharedLeadingPx,
                                  visibleX: span.x, visibleWidth: span.width)
                }
            }

            // Mute overlay — a semi-transparent grey, visible when the item OR its stem is muted.
            if isMutedInMix && activeTool != .toolVolume {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color.black.opacity(0.38))
                    .allowsHitTesting(false)
            }

            // A CONSOLIDATED OBJECT instance: a purple border (plus a link icon on the label).
            if object.isConsolidateInstance {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(LinkColor.consolidate.opacity(isSelected ? 0.95 : 0.6), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }

            // A freshness badge: this consolidated object bake captures content that is now stale.
            // Hidden during the automatic re-bake (`isRecomputing`) → the flag becomes
            // transient (the spinner below) instead of 'sticking'.
            if isStale && !isRecomputing {
                VStack {
                    HStack {
                        Spacer()
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.orange)
                            .padding(3)
                    }
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // OUTSIDE THE CONTENT (Q2): the shared content moved or shrank away from under this
            // instance. It keeps its place and its length and plays silence.
            if object.isOutsideConsolidateContent {
                VStack {
                    HStack {
                        Spacer()
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.orange)
                            .padding(3)
                    }
                    Spacer()
                }
                .help(L("timeline.outsideContent.help"))
                .allowsHitTesting(false)
            }

            // The definition's AUTOMATIC re-bake UNDER WAY (a transitive cascade): a small discreet
            // circle filling with the render, not in the way. The object stays editable. It is
            // keyed by the DEFINITION, so every instance of it fills in step.
            if isRecomputing && !isBaking && !isEditing {
                // At the top right of the block's VISIBLE portion, not of the block: a block wider
                // than the viewport has its real corner off screen. @see VisibleSpanCentered
                VisibleSpanCentered(live: liveScroll, blockX: xPos, blockWidth: blockWidth,
                                    blockHeight: blockHeight, scrollOffsetX: scrollOffsetX,
                                    viewportWidth: viewportWidth, alignment: .topTrailing) {
                    if let renderProgress, let defID = object.consolidateID {
                        RenderProgressRing(store: renderProgress, key: defID, diameter: 11)
                            .padding(3)
                    } else {
                        ProgressView().controlSize(.small).scaleEffect(0.7).padding(3)
                    }
                }
                .allowsHitTesting(false)
            }

            // A RESYNCED instance (the re-bake finished): a transient green ✓ (~15 s), taking over from
            // the recompute spinner. Hidden during a recompute/bake/opening under way.
            if isResynced && !isRecomputing && !isBaking && !isEditing {
                VStack {
                    HStack {
                        Spacer()
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.green)
                            .padding(3)
                    }
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // An OPEN consolidated object: ✓ (validate, forced) and ↩︎ (cancel) at the top right, preceded by
            // the preview spinner during a live auto-bake. WITHOUT a veil — the object stays editable.
            // The click on ✕ is detected geometrically by the canvas (the top-right zone).
            if isEditing && !isBaking {
                VStack {
                    HStack {
                        Spacer()
                        HStack(spacing: 3) {
                            if isPreviewing {
                                ProgressView().controlSize(.small).scaleEffect(0.7)
                            }
                            EditingConsolidateButtons()
                        }
                        .padding(3)
                    }
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // A BAKE UNDER WAY (a background render): a veil plus a circle filling as the render
            // advances (@see RenderProgressRing) plus a render icon.
            if isBaking {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color.black.opacity(0.28))
                    .allowsHitTesting(false)
                // Centred in the block's VISIBLE portion (@see VisibleSpanCentered): centred on a
                // block that overflows the viewport, the circle is where nobody is looking.
                VisibleSpanCentered(live: liveScroll, blockX: xPos, blockWidth: blockWidth,
                                    blockHeight: blockHeight, scrollOffsetX: scrollOffsetX,
                                    viewportWidth: viewportWidth) {
                    HStack(spacing: 5) {
                        if let renderProgress {
                            RenderProgressRing(store: renderProgress, key: object.id, diameter: 14)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        if blockWidth >= 80 {
                            Image(systemName: "waveform")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white.opacity(0.9))
                        }
                    }
                }
                .allowsHitTesting(false)
            }

            // The cut line is rendered at canvas level (TimelineView), uniform top-level /
            // children — the block stays pure presentation.

            // The label: hidden when the block is too narrow, so as to keep it from spilling out
            // of the frame (SwiftUI does not clip by default, and the Text plus its padding imposes
            // an intrinsic width that would make the rendering bleed on tiny blocks).
            if blockWidth >= 30 {
                // The name is anchored to the start of the block's VISIBLE part (@see StickyLabel),
                // read from the exact scroll — and only by the blocks a viewport edge can cut.
                LiveVisibleSpan(live: liveScroll, blockX: xPos, blockWidth: blockWidth,
                                scrollOffsetX: scrollOffsetX, viewportWidth: viewportWidth) { span in
                VStack {
                    HStack(spacing: 3) {
                        // The glyph that used to be drawn for a CONSOLIDATED OBJECT only, and now says
                        // the kind of every block — which is what ties this timeline to the list
                        // on the left, where the same symbol names the same object.
                        //
                        // `waveform.circle` for a consolidated object is what was already here, so the
                        // list adopted the timeline's word rather than the reverse. Its size and
                        // weight are untouched, the band having been laid out around them. The
                        // COLOUR is what changes: `LinkColor.consolidate` made it a purple badge
                        // saying "this one is special", where the glyph now says what EVERY block
                        // is and belongs with the name it introduces. The consolidated identity
                        // has not been lost with the purple — the shape itself carries it, the
                        // circle being exactly what tells it from a plain `waveform`, and the
                        // links between instances are drawn as lines in the selection anyway
                        // (@see LinkOverlay in TimelineView).
                        Image(systemName: ObjectKindIcon.name(for: object))
                            .font(.system(size: TimelineLabelMetrics.clipIconSize, weight: .bold))
                            .blockIconStyle(missingFile: isMissingFile, lightInk: lightInk)
                        if isRenaming {
                            TextField(noLabel, text: $editLabel)
                                .font(.system(size: MissingFileLabel.size, weight: .medium))
                                .foregroundStyle(BlockInk.color(light: lightInk))
                                .textFieldStyle(.plain)
                                .focused($renameFocused)
                                .onSubmit { onRename(editLabel) }
                                .onExitCommand { onRename(nil) }
                                .onAppear { beginRename(object.label) }
                        } else {
                            // The feature badges at the name's right (@see ObjectFeatureBadges): the
                            // name keeps priority, the badges go when the two do not fit.
                            NameWithFeatureBadges(badges: featureBadges,
                                                  size: TimelineLabelMetrics.featureBadgeSize,
                                                  color: BlockInk.metaColor(light: lightInk)) {
                                Text(object.displayName)
                                    .blockNameStyle(missingFile: isMissingFile, lightInk: lightInk)
                                    .lineLimit(1)
                            }
                            .layoutPriority(1)
                        }
                        if blockWidth >= 60 {
                            let meta = object.timelineMetaSummary
                            if !meta.isEmpty {
                                Text(meta)
                                    .font(.system(size: 9, weight: .regular))
                                    .foregroundStyle(BlockInk.metaColor(light: lightInk))
                                    .lineLimit(1)
                            }
                        }
                        if object.isMuted {
                            Text(L("common.muteBadge"))
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.red)
                                .lineLimit(1)
                        }
                    }
                    .padding(.leading, StickyLabel.leading(
                        natural: TimelineLabelMetrics.leading(fadeInPx: fadeInPx, blockWidth: blockWidth),
                        visibleX: span.x, blockWidth: blockWidth))
                    .padding(.trailing, 6)
                    .padding(.top, TimelineLabelMetrics.topInset)
                    Spacer()
                }
                // The label never decides the block's size. A narrow block holds a name plus its
                // meta and chevron whose intrinsic width can exceed it: that oversize content made the
                // ZStack itself wider, and the enclosing `.frame(width:)` then centred it, so the
                // block's body was drawn WIDER than its duration (by an amount that followed the
                // label's width, hence differing from one lane to the next) and overlapped its
                // neighbour. Pinning the label to the block and clipping it keeps the geometry the
                // model's.
                .frame(width: blockWidth, height: blockHeight, alignment: .topLeading)
                .clipped()
                .allowsHitTesting(isRenaming)
                // The text field disappears while keeping `renameFocused` true: on the NEXT rename of
                // the same object, setting the flag back to true changes nothing and the new field never
                // takes focus (one had to rename ANOTHER object to steal the focus and unblock this one).
                // So we reset it on the way out, and set it on the next turn so that the field already
                // exists when the focus arrives.
                .onChangeCompat(of: isRenaming) { _, now in
                    if now { beginRename(object.label) } else { renameFocused = false }
                }
                }
            }

        }
        .frame(width: blockWidth, height: blockHeight)
        .offset(x: xPos, y: yPos)
        .zIndex(isSelected ? 1 : 0)
        // Tap, drag, hover and cursor are all resolved geometrically by the parent canvas
        // (TimelineView) on laneEntries — uniform top-level / children. The block is pure
        // presentation (SwiftUI hit-tests an .offset view on its layout frame stacked at (0,0),
        // not on its visual frame, hence the dispatch on the parent's side).
    }

    /// Starts typing a name: the initial text, then focus on the next runloop turn.
    private func beginRename(_ label: String?) {
        editLabel = label ?? ""
        DispatchQueue.main.async { renameFocused = true }
    }
}

// MARK: - MIDI note preview (a mini piano roll inside the block)

/// A compact representation of a MIDI clip's notes, drawn in place of the waveform.
/// The pitch range adjusts itself automatically to the notes present (with a margin), so that
/// the melodic contour fills the block's height. A single Canvas (efficient); no interaction
/// (fine editing goes through the unfolded piano roll).
struct MidiNotesPreview: View {
    let notes: [MidiNote]
    let secPerBeat: Double
    let pixelsPerSecond: Double
    /// The horizontal offset (px) of the CONTENT inside the block, during a live left trim:
    /// the edge moves, the notes do not. Negative when the edge comes into the clip.
    /// The MIDI equivalent of `effectiveSourceOffset` for the waveform. Outside a gesture: 0.
    var xOffset: Double = 0
    var color: Color = .accentColor
    var isMuted: Bool = false
    /// Looping: the [IN,OUT] slice (in seconds LOCAL to the block) repeats from the block's LEFT
    /// edge, for as long as the clip's window exceeds it — the same folding as the waveform and as
    /// the engine. `nil` = no loop. @see SoundObject.loopMarkerLocalRange, [[loop-item-plan]]
    var loopRange: (start: Double, end: Double)? = nil

    /// The drawing itself is `MidiNotesDrawing`'s, which the timeline's batched Canvas calls too:
    /// one definition for the rich view and for the Canvas, so the two cannot drift apart.
    var body: some View {
        Canvas { ctx, size in
            var batches: [MidiNotesDrawing.FillKey: Path] = [:]
            MidiNotesDrawing.append(to: &batches, origin: .zero, notes: notes, secPerBeat: secPerBeat,
                                    pixelsPerSecond: pixelsPerSecond, xOffset: xOffset, size: size,
                                    loopRange: loopRange, color: color, muted: isMuted, dim: false)
            MidiNotesDrawing.fill(batches, into: ctx)
        }
    }
}

// MARK: - Icon chequerboard

/// An icon pattern repeated in a staggered chequerboard over the whole surface — it serves to
/// mark at a glance the nature of a block with no waveform (a 'receives' aux, an infinite bus).
/// Drawn through a Canvas (a single layer, efficient even on a long clip).
struct GlyphTilePattern: View {
    var color: Color = .secondary
    var tile: CGFloat = 22
    var glyphSize: CGFloat = 11
    var iconName: String = "arrow.down.right.circle"

    var body: some View {
        Canvas { ctx, size in
            GlyphTileDrawing.draw(into: ctx, size: size, color: color, tile: tile,
                                  glyphSize: glyphSize, iconName: iconName)
        }
    }
}

/// A rich block's thumbnails (@see VideoThumbnailDrawing): local coordinates, x = 0 at the block's
/// left edge, bounded to the viewport like the waveform.
struct PictureThumbnailsView: View {
    let picture: VideoThumbnailDrawing.Picture?
    let xPos: Double
    let scrollOffsetX: CGFloat
    let viewportWidth: CGFloat
    let pixelsPerSecond: Double
    /// Above a waveform, instead of filling the block.
    var isBand = false

    var body: some View {
        PerceivedCanvas { ctx, size in
            guard let picture else { return }
            VideoThumbnailDrawing.draw(
                into: ctx, picture: picture, originX: 0,
                bandY: VideoThumbnailDrawing.nameBand,
                bandH: isBand ? VideoThumbnailDrawing.band(blockHeight: size.height).height
                              : size.height - VideoThumbnailDrawing.nameBand - 2,
                clipLo: 0, clipHi: size.width,
                visibleLo: Double(scrollOffsetX) - xPos - 1,
                visibleHi: Double(scrollOffsetX + viewportWidth) - xPos + 1,
                pixelsPerSecond: pixelsPerSecond)
        }
    }
}
