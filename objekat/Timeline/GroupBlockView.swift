import SwiftUI
import Perception

struct GroupBlockView: View {
    let group: SoundObject   // was SoundGroup — the same top-level interface
    /// The name to draw, told by the parent (`EditViewModel.displayName(of:)`, memoised): an unnamed
    /// group composes its name from its children — a sort and a string per child — and this body
    /// runs on every pass of the timeline.
    var displayName: String
    /// A recording zone with a name of its own: the input's name, written in front of it ("[mic] Input
    /// → [folder] Name") — hidden while the name is being edited. nil = the name alone.
    var inputPrefix: String? = nil
    /// The glyph in front of that prefix: the mic of a card input, the keys of a MIDI one.
    var inputGlyph: String = ObjectKindIcon.recordInput
    let pixelsPerSecond: Double
    let rulerHeight: Double
    let blockHeight: Double
    let laneGap: Double
    let isExpanded: Bool
    let isSelected: Bool
    let activeTool: ActiveTool
    let stemColor: Color
    /// True if the group is muted in the mix — its own mute, or its stem's (the 'N + M'
    /// shortcut) — unless a direct solo. Composed by the view model, not here: @see isMutedInMix.
    var isMutedInMix: Bool = false
    /// True if ANYTHING in this group's sub-tree has lost its file (@see
    /// `EditViewModel.containsMissingDescendant`), in which case the group's own name goes red and
    /// bold like a clip's. A group MUST be able to say it: folded shut it hides its own children,
    /// and a red clip nobody can see is a red clip nobody reads. It is its own statement and not a
    /// claim about itself — the group's file is not gone, a group names none.
    var containsMissingFile: Bool = false
    /// The feature badges drawn after the name (@see ObjectFeatureBadges, EditViewModel.featureBadges(of:)).
    var featureBadges: [FeatureBadge] = []
    /// Its own tempo in words (@see TempoPill).
    var tempo: String? = nil
    /// True if this block is a CONSOLIDATED OBJECT currently open for editing. Opening one materialises
    /// its content, so its `kind` genuinely becomes `.group` for the duration and this view is
    /// what draws it — but what one opened was a consolidated object and still is, so its glyph must not
    /// turn into a folder and back. Only the view model knows (@see
    /// `EditViewModel.isInConsolidateEditStack`); a block is pure presentation and is told.
    var isOpenConsolidate: Bool = false
    let displayLane: Int         // a virtual lane (after expanded groups have shifted things)
    let scrollOffsetX: CGFloat
    let viewportWidth: CGFloat
    /// The EXACT scroll, for what has to sit in the part of the block one can SEE (the tool
    /// controls, the consolidation's ring): `scrollOffsetX` above only moves in 512 px notches.
    /// nil = fall back on those. @see LiveScroll
    var liveScroll: LiveScroll? = nil
    let waveformDisplayDB: Double
    /// The attached FX links switched off (@see EditViewModel.offFXLinkIDs): their gain stages are
    /// left out of the drawn gain of the group and of its children.
    let offBins: Set<UUID>
    /// Seconds per beat (60 / tempo), for the notes of the MIDI children the composite draws.
    let secPerBeat: Double

    let previewOffset: (dx: Double, dy: Double)?
    let previewResizeDX: Double
    let previewTrimDX: Double
    let previewFadeIn: Double?
    let previewFadeOut: Double?
    var previewFadeInCurve:  FadeCurve? = nil
    var previewFadeOutCurve: FadeCurve? = nil
    /// See `SoundBlockView.sharedLeadingPx`: the span shared with a crossfaded neighbour, where
    /// the opaque base is punched out so the other block's content still reads.
    var sharedLeadingPx:  Double = 0
    var sharedTrailingPx: Double = 0
    /// The loop's IN/OUT bounds in preview (seconds local to the block), @see previewLoopRange(for:)
    /// in TimelineView+DragHandler. `nil` if the group does not loop.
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
    /// True when OTHER instances are following this group live (a live mirror, for the length of
    /// the opening) — a small discreet indicator, not in the way. See EditViewModel+Consolidate.
    var isPreviewing: Bool = false
    /// True if THIS (materialised) group is the OPEN consolidated object: it shows the cancel button (✕).
    /// The click is resolved geometrically by the parent canvas (TimelineView+TapHandler).
    var isEditing: Bool = false
    var onRename: (String?) -> Void = { _ in }

    @State private var editLabel: String = ""
    @FocusState private var renameFocused: Bool

    var waveformCache: WaveformCache

    private var laneStep: Double { blockHeight + laneGap }
    private var effectiveColor: Color { group.customColor ?? stemColor }
    /// White ink on a dark name band (@see `SoundObject.bandWantsLightInk`).
    private var lightInk: Bool { group.bandWantsLightInk(selected: isSelected) }

    /// Everything that depends on a gesture under way is read from ONE definition shared with the
    /// batched Canvas (@see BlockPreviewGeometry). A group shows its fades as they are (no
    /// compression), and its effective start is where the window's left edge now stands: the
    /// children do not move, the window moves over them.
    private var geo: BlockPreviewGeometry {
        BlockPreviewGeometry(object: group, pixelsPerSecond: pixelsPerSecond,
                             previewOffset: previewOffset,
                             resizeDX: previewResizeDX, trimDX: previewTrimDX,
                             previewFadeIn: previewFadeIn, previewFadeOut: previewFadeOut,
                             previewFadeInCurve: previewFadeInCurve,
                             previewFadeOutCurve: previewFadeOutCurve,
                             previewLoopRange: previewLoopRange,
                             previewLoopShift: previewLoopShift,
                             previewLoopPinned: previewLoopPinned)
    }
    private var blockWidth: Double { geo.blockWidth }
    private var xPos: Double { geo.xPos }
    private var effectiveStartTime: Double { geo.effectiveStartTime }
    private var yPos: Double {
        geo.yPos(rulerHeight: rulerHeight, displayLane: displayLane, laneStep: laneStep)
    }

    /// Hands `content` the block's visible sub-window (in LOCAL coordinates) on which to lay the
    /// tool controls. See `visibleSpan` — it keeps mute/±/pan reachable when the group overflows
    /// the viewport — and `LiveVisibleSpan`, which reads the EXACT scroll like the hit-tests do.
    private func withToolSpan<C: View>(needed: Bool = true,
                                       @ViewBuilder _ content: @escaping ((x: Double, width: Double)) -> C) -> some View {
        LiveVisibleSpan(live: liveScroll, blockX: xPos, blockWidth: blockWidth,
                        scrollOffsetX: scrollOffsetX, viewportWidth: viewportWidth,
                        needed: needed, content: content)
    }

    private var effectiveFadeIn:  Double { geo.effectiveFadeIn }
    private var effectiveFadeOut: Double { geo.effectiveFadeOut }
    private var effectiveFadeInCurve:  FadeCurve { geo.effectiveFadeInCurve }
    private var effectiveFadeOutCurve: FadeCurve { geo.effectiveFadeOutCurve }
    private var fadeInPx:  Double { geo.fadeInPx }
    private var fadeOutPx: Double { geo.fadeOutPx }

    /// The loop's IN/OUT bounds for display (px local to the block), @see SoundBlockView.loopMarkerPx.
    private var loopMarkerPx: (start: Double, end: Double)? { geo.loopMarkerPx }

    // The group's amplitude modifier (gain/fade/mute), applied to the composite of the
    // children by GroupWaveformView. Effective values (a drag preview included).
    private var rootMod: WaveformShaping.Modifier {
        let effDur = geo.effectiveDuration
        return GroupWaveformDrawing.rootModifier(
            for: group, absStart: effectiveStartTime, duration: effDur,
            fadeIn: effectiveFadeIn, fadeOut: effectiveFadeOut,
            curveIn: effectiveFadeInCurve, curveOut: effectiveFadeOutCurve, trimmed: previewTrimDX / pixelsPerSecond,
            offBins: offBins)
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 20)
                .fill(Color.white)
                .mask { OpaqueBaseMask(leading: sharedLeadingPx, trailing: sharedTrailingPx) }
            // The same split as a clip (@see SoundBlockView): the name band in the custom colour,
            // the body in the stem's colour.
            if let custom = group.customColor {
                VStack(spacing: 0) {
                    UnevenRoundedRectangleCompat(topLeadingRadius: 20, topTrailingRadius: 20)
                        .fill(custom.opacity(ObjectColorChoice.bandOpacity(selected: isSelected)))
                        .frame(height: max(3, blockHeight * 0.20))
                    UnevenRoundedRectangleCompat(bottomLeadingRadius: 20, bottomTrailingRadius: 20)
                        .fill(stemColor.opacity(isSelected ? 0.55 : 0.30))
                }
            } else {
                RoundedRectangle(cornerRadius: 20)
                    .fill(stemColor.opacity(isSelected ? 0.55 : 0.30))
            }
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(
                    isSelected ? effectiveColor.opacity(0.9) : effectiveColor.opacity(0.5),
                    lineWidth: 2
                )

            if case .group(let children, _) = group.kind {
                GroupWaveformView(
                    waveformCache: waveformCache,
                    // A looping group's left trim under way crops into the loop: the children are drawn
                    // where the model will lay them on release (@see BlockPreviewGeometry.groupContentShift).
                    children: geo.groupContentShift == 0 ? children : {
                        var kids = children
                        EditViewModel.shiftStartTimes(&kids, by: geo.groupContentShift)
                        return kids
                    }(),
                    groupStartTime: effectiveStartTime,
                    pixelsPerSecond: pixelsPerSecond,
                    stemColor: stemColor,
                    blockXPos: xPos,
                    scrollOffsetX: scrollOffsetX,
                    viewportWidth: viewportWidth,
                    rootMod: rootMod,
                    rootMuted: group.isMuted,
                    waveformDisplayDB: waveformDisplayDB,
                    loopRange: geo.effectiveLoopRange,
                    offBins: offBins,
                    secPerBeat: secPerBeat
                )
                // The same radius as the block (20): with 4, a child sitting at the very start of the group
                // spilled out of the rounded corners — the composite bled out of the border on the left.
                .clipShape(RoundedRectangle(cornerRadius: 20))
            }

            // The same veil as a clip (@see FadeVeilShape): its lower edge is the curve.
            if fadeInPx > 0 {
                FadeVeilShape(curve: effectiveFadeInCurve, widthPx: fadeInPx, side: .in)
                    .fill(Color.black.opacity(0.30))
            }

            if fadeOutPx > 0 {
                FadeVeilShape(curve: effectiveFadeOutCurve, widthPx: fadeOutPx, side: .out)
                    .fill(Color.black.opacity(0.30))
            }

            // The loop's IN/OUT markers — @see SoundBlockView (the same shared component).
            if let lm = loopMarkerPx {
                LoopRangeMarkersView(startPx: lm.start, endPx: lm.end,
                                     blockWidth: blockWidth, blockHeight: blockHeight,
                                     color: LoopRangeMarkersView.loopColor)
                    .allowsHitTesting(false)
            }

            // Volume overlay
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
                        ToolVolumeLayerMinimal(object: group, span: span)
                    }
                    ToolVolumeLayer(object: group, showFullOverlay: !ToolOverlayGeometry.isNarrow(blockWidth: blockWidth),
                                    forceShow: isToolHovered, span: span)
                }
            }

            // Pan overlay
            if activeTool == .toolPan {
                let plan = ToolOverlayGeometry.panPlan(blockWidth: blockWidth, isSelected: isSelected,
                                                       isToolHovered: isToolHovered)
                withToolSpan(needed: plan.needsExactSpan) { span in
                    ToolPanLayer(object: group, alwaysShowOverlay: plan.shown, span: span)
                }
            }

            // Stem overlay — the hover veil naming the stem the click will assign.
            if activeTool == .toolStemAssign, let t = stemAssignTarget {
                withToolSpan(needed: isToolHovered) { span in
                    ToolStemLayer(target: t, forceShow: isToolHovered,
                                  span: span, cornerRadius: 20)
                }
            }

            // Send overlay — one send knob per aux overlapping the group.
            if activeTool == .toolAux && !sendRows.isEmpty {
                // In the block's VISIBLE portion, read from the exact scroll (@see withToolSpan):
                // the knobs must not go off screen with the block's left edge.
                withToolSpan { span in
                    ToolSendLayer(rows: sendRows, blockWidth: blockWidth, blockHeight: blockHeight,
                                  leadingInset: sharedLeadingPx,
                                  visibleX: span.x, visibleWidth: span.width)
                }
            }

            // The cut line is rendered at canvas level (TimelineView).

            if isMutedInMix {
                // The same radius as the block (20): otherwise the veil spilled out of the rounded corners.
                RoundedRectangle(cornerRadius: 20)
                    .fill(Color.black.opacity(0.38))
                    .allowsHitTesting(false)
            }

            if blockWidth >= 30 {
                // The name is anchored to the start of the block's VISIBLE part (@see StickyLabel),
                // read from the exact scroll — and only by the blocks a viewport edge can cut.
                LiveVisibleSpan(live: liveScroll, blockX: xPos, blockWidth: blockWidth,
                                scrollOffsetX: scrollOffsetX, viewportWidth: viewportWidth) { span in
                VStack {
                    HStack(spacing: 0) {
                        // The glyph that was always here, now saying WHICH kind rather than
                        // always "folder": an open consolidated object is drawn by this view (its `kind`
                        // really does become `.group` while open) and must not read as a folder.
                        // Its size and its spacing are left exactly as they were — they are what
                        // the band was laid out around — and only the COLOUR changes: tinted with
                        // the block's own colour it was decoration beside the name, and it says
                        // the same kind of thing the name says, so it is coloured like the name
                        // (black, red and haloed when the file is gone).
                        // A recording zone with a name of its own: "[mic] Input → " in front of the
                        // glyph and the name (the Canvas writes the same run). Not while renaming.
                        if !isRenaming, let inputPrefix {
                            Image(systemName: inputGlyph)
                                .font(.system(size: TimelineLabelMetrics.groupIconSize, weight: .medium))
                                .foregroundStyle(BlockInk.metaColor(light: lightInk))
                            Text(verbatim: " " + inputPrefix + " \u{2192} ")
                                .font(.system(size: MissingFileLabel.size, weight: .medium))
                                .foregroundStyle(BlockInk.metaColor(light: lightInk))
                                .lineLimit(1)
                        }
                        Image(systemName: ObjectKindIcon.name(for: group, isOpenConsolidate: isOpenConsolidate))
                            .font(.system(size: TimelineLabelMetrics.groupIconSize, weight: .medium))
                            .blockIconStyle(missingFile: containsMissingFile, lightInk: lightInk)

                        Spacer().frame(width: 4)

                        if isRenaming {
                            TextField(noLabel, text: $editLabel)
                                .font(.system(size: MissingFileLabel.size, weight: .medium))
                                .foregroundStyle(BlockInk.color(light: lightInk))
                                .textFieldStyle(.plain)
                                .focused($renameFocused)
                                .onSubmit { onRename(editLabel) }
                                .onExitCommand { onRename(nil) }
                                .onAppear { beginRename(group.label) }
                        } else {
                            // The feature badges at the name's right (@see ObjectFeatureBadges): the
                            // name keeps priority, the badges go when the two do not fit.
                            NameWithFeatureBadges(badges: featureBadges,
                                                  size: TimelineLabelMetrics.featureBadgeSize,
                                                  color: BlockInk.metaColor(light: lightInk)) {
                                Text(displayName)
                                    .blockNameStyle(missingFile: containsMissingFile, lightInk: lightInk)
                                    .lineLimit(1)
                            }
                            .layoutPriority(1)
                        }

                        if blockWidth >= 80 {
                            let meta = group.timelineMetaSummary
                            if !meta.isEmpty {
                                Spacer().frame(width: 4)
                                Text(meta)
                                    .font(.system(size: 9, weight: .regular))
                                    .foregroundStyle(BlockInk.metaColor(light: lightInk))
                                    .lineLimit(1)
                            }
                        }

                        if let tempo, blockWidth >= 80 {
                            Spacer().frame(width: TempoPill.gap)
                            TempoPillView(label: tempo, light: lightInk)
                        }

                        Spacer(minLength: 4)

                        if blockWidth >= 60 {
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(BlockInk.metaColor(light: lightInk))
                                .padding(.trailing, 6)
                        }
                    }
                    .padding(.leading, StickyLabel.leading(
                        natural: TimelineLabelMetrics.leading(fadeInPx: fadeInPx, blockWidth: blockWidth),
                        visibleX: span.x, blockWidth: blockWidth))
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
                // See SoundBlockView: without this reset, `renameFocused` stays true after the field
                // disappears and the next rename of the same group never gets focus.
                //
                .onChangeCompat(of: isRenaming) { _, now in
                    if now { beginRename(group.label) } else { renameFocused = false }
                }
                }
            }

            // An OPEN consolidated object (a materialised group): ✓ / ↩︎ at the top right,
            // preceded by the preview spinner during a live auto-bake. WITHOUT a veil.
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
            } else if isPreviewing && !isBaking {
                // A consolidated object's live mirror UNDER WAY outside the current opening frame
                // (a residual case): a small discreet spinner, not in the way.
                VStack {
                    HStack {
                        Spacer()
                        ProgressView().controlSize(.small).scaleEffect(0.7).padding(5)
                    }
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // A BAKE UNDER WAY (a background render): a veil plus a circle filling as the render
            // advances (@see RenderProgressRing) plus a render icon.
            if isBaking {
                RoundedRectangle(cornerRadius: 20)
                    .fill(Color.black.opacity(0.28))
                    .allowsHitTesting(false)
                // Centred in the block's VISIBLE portion. @see VisibleSpanCentered
                VisibleSpanCentered(live: liveScroll, blockX: xPos, blockWidth: blockWidth,
                                    blockHeight: blockHeight, scrollOffsetX: scrollOffsetX,
                                    viewportWidth: viewportWidth) {
                    HStack(spacing: 5) {
                        if let renderProgress {
                            RenderProgressRing(store: renderProgress, key: group.id, diameter: 14)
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
        }
        .frame(width: blockWidth, height: blockHeight)
        .offset(x: xPos, y: yPos)
        .zIndex(isSelected ? 1 : 0)
    }

    /// Starts typing a name: the initial text, then focus on the next runloop turn.
    private func beginRename(_ label: String?) {
        editLabel = label ?? ""
        DispatchQueue.main.async { renameFocused = true }
    }
}
