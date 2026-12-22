import SwiftUI
import AppKit

struct MoveDragState {
    var ids: Set<UUID>
    var anchors: [UUID: (start: Double, lane: Int)]
    var grabbedID: UUID
    var dt: Double
    var dl: Int
    var isAltCopy: Bool = false
    var altFragmentObjects: [SoundObject]? = nil
    var timeSelectionAnchor: TimeSelection? = nil
    /// The FREE comments the gesture carries with the objects (the zone's, for a time selection
    /// that is carried): an ABSOLUTE start and a DISPLAY row, the clipboard's convention. They
    /// move — or, under ⌥, are copied — by the same (dt, dl) as the objects, and may change frame
    /// (@see EditViewModel.commentCarryPlan).
    var carriedComments: [TimelineComment] = []
    /// The COMMENT the hand holds, when it took hold of one (lot I): its two edges are then the
    /// references of the snap, as an object's are, and its row is the one the gap under the block is
    /// read from. `ids` may be empty — comments alone are moved by this very gesture — and then
    /// `grabbedID` is the comment's id.
    var heldComment: (start: Double, duration: Double, displayLane: Int)? = nil
    var sourceGroupID: UUID? = nil
    /// The DISPLAY row the grabbed block was drawn on when the hand took it: the release lands on
    /// `grabbedDisplayLane + dl`, exactly where `previewOffset` drew the block (@see
    /// MoveDropResolution). It cannot be rebuilt from the model lane — that forgets every open
    /// sub-group, piano roll or automation band standing above the object in its own group.
    /// Unused by the time-selection translate, whose anchors already hold display rows.
    var grabbedDisplayLane: Int = 0
    /// The floor at t = 0 of THIS gesture (@see ZeroFloor): every moved object, at any depth, stops
    /// at 0 — except one that started negative, while it stays negative — and remembers the
    /// objects that have reached 0 since the hand took them (sticky until the release).
    var zeroFloor = ZeroFloor.Gesture<UUID>()
    /// The INSERTION between two lanes the block is straddling right now, or nil when it is
    /// being dropped ON a lane (@see LaneInsertion). Recomputed only when `insertionProbe` — the
    /// gap and the ⌥ it was asked for — changes: an O(N) read of the model per CHANGE of gap, not
    /// per frame. The release asks again from the real model (`commitMoveDrop`), so this one only
    /// feeds the preview, the line and the HUD.
    var insertion: LaneInsertion.Plan? = nil
    var insertionProbe: (row: Int, alt: Bool)? = nil
}

struct ResizeDragState {
    var ids: Set<UUID>
    /// `room` = the source content still available AFTER the right edge, in timeline seconds
    /// (@see SoundObject.contentRoomAfter — it allows for reverse, where the two margins swap).
    /// `.infinity` = no content constraint. `looping` = the object is looping
    /// (@see SoundObject.loopEnabled): beyond the edge it REPEATS, so a dedicated cursor rather
    /// than the small 'content left' arrows (@see [[loop-item-plan]]).
    var anchors: [UUID: (start: Double, duration: Double, room: Double, looping: Bool)]
    var grabbedID: UUID
    var dDur: Double = 0
    /// The selected comments the same edge crops with the objects (Q-I4, lot I) — empty without a mixed selection.
    var comments: [EditViewModel.CommentCropAnchor] = []
}

struct TrimDragState {
    var ids: Set<UUID>
    /// `room` = the content available BEFORE the left edge (@see SoundObject.contentRoomBefore).
    var anchors: [UUID: (start: Double, duration: Double, room: Double)]
    var grabbedID: UUID
    var dStart: Double = 0
    /// The selected comments the same edge crops with the objects (Q-I4, lot I) — empty without a mixed selection.
    var comments: [EditViewModel.CommentCropAnchor] = []
}

struct TimeSelectionDragState {
    var anchorTime: Double
    var anchorLane: Int
    var currentTime: Double
    var currentLane: Int
    var existingSelection: TimeSelection? = nil

    var selection: TimeSelection {
        let lo = min(anchorLane, currentLane)
        let hi = max(anchorLane, currentLane)
        var tLo     = min(anchorTime, currentTime)
        var tHi     = max(anchorTime, currentTime)
        var laneMin = lo
        var laneMax = hi
        if let existing = existingSelection {
            tLo     = min(tLo,     existing.timeRange.lowerBound)
            tHi     = max(tHi,     existing.timeRange.upperBound)
            laneMin = min(laneMin, existing.lanes.min() ?? lo)
            laneMax = max(laneMax, existing.lanes.max() ?? hi)
        }
        return TimeSelection(timeRange: tLo...tHi, lanes: Set(laneMin...laneMax))
    }
}

/// A drag begun in the time ruler: the instant pressed, and the range ⇧ asked to grow (read once,
/// at the first frame — the modifiers decided at the first pixel are never re-read).
struct RulerSelectionDragState {
    var anchorTime: Double
    var extending: ClosedRange<Double>?
}

enum FadeSide { case `in`, out }

enum LoopMarkerSide { case start, end }

/// Dragging a loop IN/OUT marker (@see SoundObject.loopMarkerLocalRange, [[loop-item-plan]]).
/// One object at a time (no multiple selection — each object has its own pattern). The bounds are
/// in seconds LOCAL TO THE BLOCK; V1 scope: the travel stays within the object's current
/// [0, duration] (a CLIP loop point can go beyond that range through `object.set_loop_range`,
/// but not by dragging yet — @see ClipEditZone.resolve, the `loopInPx`/`loopOutPx` documentation).
struct LoopRangeDragState {
    var id: UUID
    var side: LoopMarkerSide
    /// The bounds' TRUE positions on the block's frame (the gesture reasons on screen: what is under
    /// the hand), i.e. the stored ones plus `shift` — outside the block when they are `pinned`
    /// onto its edges (@see LoopRetrim.markerFrame): the marker is drawn on the edge, but it is
    /// the bound itself that travels with the hand.
    var anchorStart: Double
    var anchorEnd: Double
    /// The distance, in seconds, between the bounds shown and the bounds stored, frozen at the start of
    /// the gesture (@see LoopRetrim.displayShift): after a left trim the stored IN lies before the
    /// block's edge and the marker is shown one cycle later. Grabbing the marker shown moves the
    /// stored bound by the same amount, hence `stored = shown − shift` (@see `storedStart`).
    var shift: Double = 0
    /// The markers were pinned onto the block's edges when the gesture began (frozen with `shift`).
    var pinned: Bool = false
    /// The V1 bound on the travel: the object's current [0, duration] — @see the type's documentation.
    var maxLocal: Double
    /// The block's ABSOLUTE start: the bounds live locally, while snapping reasons in timeline
    /// time (the grid plus object edges) — this is the bridge between the two.
    var absStart: Double
    var dDrag: Double = 0

    /// The bound grabbed, locally, at the gesture's anchor.
    var anchorLocal: Double { side == .start ? anchorStart : anchorEnd }

    var finalStart: Double {
        guard side == .start else { return anchorStart }
        // The block's left edge is the floor — unless the bound began before it (a pinned marker):
        // then it may only come back from where it is.
        return max(min(0, anchorStart), min(anchorStart + dDrag, anchorEnd - 0.01))
    }
    var finalEnd: Double {
        guard side == .end else { return anchorEnd }
        // The block's right edge is the ceiling — unless the bound began beyond it (a pinned marker).
        return max(anchorStart + 0.01, min(max(maxLocal, anchorEnd), anchorEnd + dDrag))
    }
    /// The bounds as they go to the model (`shown − shift`).
    var storedStart: Double { finalStart - shift }
    var storedEnd: Double { finalEnd - shift }
}

struct FadeDragState {
    var ids: Set<UUID>
    var grabbedID: UUID
    var side: FadeSide
    /// The DISPLAY row of the object one grabbed: the shape's threshold is that row's own edges
    /// (@see `curve`), so the gesture has to remember which row it started on.
    var grabbedLane: Int
    var anchorFade: Double
    var globalMaxFade: Double
    var dFade: Double = 0

    /// The starting geometry of the objects concerned: it serves to EXTEND the sound when the fade
    /// has been entirely absorbed and one goes on pulling outwards (see `handleCanvasDrag`).
    var edgeAnchors: [UUID: (start: Double, duration: Double)] = [:]
    /// The edge travel available (in seconds, always ≥ 0): the smallest source-content margin in
    /// the selection — the same stop as trim / resize.
    var edgeRoom: Double = 0
    /// The edge movement applied (negative = to the left for a fade in).
    var dEdge: Double = 0

    /// The ceiling follows the edge's extension: the block grows by `|dEdge|`, so the fade can
    /// take up as much.
    var finalFade: Double { max(0, min(anchorFade + dFade, globalMaxFade + abs(dEdge))) }

    // MARK: The SHAPE, read off the vertical component
    //
    // One gesture, two dimensions: the horizontal says HOW LONG, the vertical says HOW BENT. And
    // the origin is not a number of pixels but the object's own LANE — while the hand stays on the
    // block, nothing bends, and it takes leaving the block, up or down, to bend. A gesture whose
    // limit one can SEE is worth more than one calibrated in pixels: the row's edge is drawn on
    // screen, a 24 px dead zone is not.
    //
    // What leaving the row starts is a CONTINUOUS bend, not a shape: the first pixel outside
    // barely moves the curve, and it goes on opening as the hand climbs — a whole block-height of
    // travel from the straight line to the extreme. Anything else would throw away everything the
    // hand says past that first pixel, and would make the one value it did give unreachable by
    // halves.
    //
    // And the vertical is RELATIVE, which is the other half of the rule: it adds to the bend the
    // fade already had (`curveAnchors`, frozen at the gesture's start) instead of dictating one.
    // Lengthening a bulged fade therefore leaves it bulged — the curve is only ever touched by a
    // hand that leaves the row, and coming back inside puts back exactly the curve one started
    // from. An absolute reading would make every length adjustment a straightening, and one would
    // have to re-bend a fade each time one made it longer.

    /// The bend each object's dragged edge had when the gesture started: what the vertical adds
    /// to. Per object, since a selection can hold curves that differ.
    var curveAnchors: [UUID: FadeCurve] = [:]

    /// How far the cursor has left the grabbed object's lane, in px: 0 while it is still inside,
    /// negative above, positive below.
    var overshootY: Double = 0

    /// The travel, in px, that spans the WHOLE bend axis — one block-height, frozen at the
    /// gesture's start. The block's own height rather than a constant: the row is what one sees,
    /// and it is what the vertical zoom changes, so the gesture keeps the same feel whatever the
    /// height of the rows.
    var bendTravelPx: Double = 60

    /// ⌥ held: it FLIPS the S. On a plain fade it gives the S that starts with the same shape; on
    /// a fade that is already an S it takes the S back off — a toggle rather than a one-way
    /// switch, because with an anchored bend the S one starts from is as often as not already
    /// there, and there would otherwise be no way back from it.
    var sCurve: Bool = false

    /// For each object of the gesture, the sibling its grabbed edge BUTTS against — the one the
    /// fade spills onto when it is pulled out past that edge. Where there is one, the outward
    /// travel opens a CROSSFADE instead of extending the window over the neighbour and having
    /// `resolveOverlaps` eat it. Empty = nothing to spill onto, and the edge extends as it always
    /// did. @see EditViewModel.seamNeighbour.
    var seamNeighbours: [UUID: UUID] = [:]

    /// The width the zone already had, per object: pulling further widens it from there rather
    /// than restarting from nothing.
    var zoneAnchors: [UUID: Double] = [:]

    /// The gap still to be CROSSED to reach that neighbour — 0 when they already touch. A crop can
    /// push an object out of its own crossfade and leave a gap behind it; the edge then travels
    /// across that gap as an ordinary extension, and only what is left over opens a zone
    /// (@see EditViewModel.SeamApproach).
    var seamGaps: [UUID: Double] = [:]

    /// What the hand has ADDED along the signed bend axis: + bulges (upwards), − hollows. Nothing
    /// eases it — the bend one sees is proportional to the travel one makes, and an easing curve on
    /// top would only make the same amount cost a different distance depending on where one already
    /// was.
    var bendDelta: Double { -overshootY / max(1, bendTravelPx) }

    /// The curve the gesture is asking for, for one of the objects it holds: that object's own
    /// starting curve, moved along the bend axis by what the hand has travelled outside the row.
    /// A hand still INSIDE the row gives the anchor back untouched, ⌥ included — while nothing
    /// bends, nothing about the shape moves at all.
    func curve(for id: UUID) -> FadeCurve {
        let anchor = curveAnchors[id] ?? .linear
        guard overshootY != 0 else { return anchor }
        return .signed(anchor.signedAmount + bendDelta, sCurve: anchor.isS != sCurve)
    }

    /// The curve of the object under the hand: what the HUD names, and what stands for the gesture
    /// when a selection is bent as a whole.
    var grabbedCurve: FadeCurve { curve(for: grabbedID) }
}

/// Cutting by dragging (the Cut tool): the gesture's direction decides which side is KEPT.
/// A plain click = a plain split; dragging right = keep the left; dragging left = keep the right.
struct CutDragState {
    var ids: [UUID]
    var grabbedID: UUID
    var cutTime: Double
    /// The current horizontal translation (px).
    var dx: Double = 0

    /// The dead travel before a drag becomes a directed cut.
    static let engageThreshold: Double = 8

    /// ⌥ held: the cut becomes a RIPPLE — the half thrown away takes its time with it and the
    /// scope closes up behind (@see EditViewModel+Ripple). Reread on every frame, like the ⌥ of
    /// the move drag: one can arm or disarm it mid-gesture, and the preview says which it is.
    var ripple: Bool = false

    var keep: CutKeepSide? {
        guard abs(dx) >= Self.engageThreshold else { return nil }
        return dx > 0 ? .left : .right
    }
}

/// ⌥ dragging inside a time selection: it slips the CONTENT of the clips inside their window
/// — the bounds do not move, only the source offset changes.
struct SlipDragState {
    /// `reversed`: the content always follows the mouse, but a reversed clip reads its range
    /// backwards — to slip it the same way, its offset moves in the OPPOSITE direction.
    var anchors: [UUID: (sourceOffset: Double, speedRatio: Double, reversed: Bool)]
    var minDt: Double
    var maxDt: Double
    var dt: Double = 0
}

/// The three value tools' drags carry a `FineAdjustTracker`: ⇧ is read on every frame, and a flip
/// re-anchors the travel instead of jumping (@see FineAdjust). Held by reference so the frame's
/// update does not write the `@State` that holds the struct.
struct VolumeDragState {
    var ids: Set<UUID>
    var anchors: [UUID: Float]
    var grabbedID: UUID
    var fine = FineAdjustTracker()
}

struct PanDragState {
    var ids: Set<UUID>
    var anchors: [UUID: Float]
    var grabbedID: UUID
    var trackWidth: Double
    var fine = FineAdjustTracker()
}

struct SendDragState {
    var auxID: UUID
    var grabbedID: UUID            // the clip grabbed (it serves the visual focus)
    var anchors: [UUID: Float]     // objectID → the send level at the start of the drag
    var fine = FineAdjustTracker()
}

/// A mark of the band being dragged. ONE AXIS AT A TIME, and that is the whole shape of the
/// gesture: left/right moves it IN TIME, up/down moves it to another ROW, and never both at once.
///
/// WHY THE LOCK. A row of the band is 17 px tall and a marker is a hairline: a hand aiming at a
/// name a second later would cross two rows on its way, and a mark that changed layer while one
/// was only nudging its time would be a mark one had to go and find again. The axis is decided once
/// — by whichever of the two travels further in the first few pixels — and it does not change for
/// the rest of the gesture, which is what makes both halves aimable with the same hand.
///
/// A mark NEVER leaves the band: the vertical is a change of row, not a drop onto the timeline.
///
/// A REGION also crops, by either of its two ends — the gesture a clip and a comment have always
/// had, and the one the band was missing: a region is a passage, and a passage whose bounds can
/// only be set at the moment it is created is a passage one re-creates rather than adjusts. It has
/// NO vertical: cropping is an edge travelling along the time axis, and a hand that changed row
/// mid-crop would be answering two questions at once. Hence the axis being forced for it below
/// rather than read off the first few pixels.
struct MarkerBandDragState {
    enum Axis { case time, lane }
    /// What the hand took hold of. A point marker is all body — a point has no length to pull.
    enum Part { case move, resizeLeft, resizeRight }
    let markerID: UUID
    /// The row it set off from, and the one it is on NOW — the vertical half moves it for real,
    /// live, so that what one sees under the hand is the model and not a preview of it.
    let originLaneID: UUID
    var laneID: UUID
    let originTime: Double
    /// 0 for a point marker. @see `Marker.duration`, which is what tells the two kinds apart.
    let originDuration: Double
    let part: Part
    var axis: Axis? = nil
    /// Pushed at the first movement that changes anything, and once: a drag is ONE undo.
    var didPushUndo = false

    /// The band's marks of a MULTIPLE selection, when the hand took hold of one of them: the whole
    /// set then travels together — in TIME only (no change of row, no crop, whichever part was
    /// grabbed), all by the same amount, in the one undo. Empty = a single mark, the gestures above.
    struct GroupMember {
        let laneID: UUID
        let markerID: UUID
        let originTime: Double
    }
    var group: [GroupMember] = []

    // The floor a crop stops at is `Marker.minRegionDuration` — one definition for every door
    // that sets a region's length (@see Marker).
}

/// An infinite bus being carried to another row.
///
/// A bus has neither a start nor an end (@see EditViewModel+Infinite): its band fills the width of
/// its row, so the only thing a drag on it CAN mean is a change of row. The horizontal travel is
/// read by nobody — there is nowhere for it to go — and that is why this is a state of its own
/// rather than a `MoveDragState`, which snaps a start time, enters groups and resolves overlaps:
/// not one of those has anything to say about a band.
///
/// The row under the hand is the DISPLAY row, like every other vertical gesture in the canvas, and
/// it is converted back to a base lane at the drop. `accepted` is recomputed on every frame from
/// the model's own rule (@see EditViewModel.infiniteBlockLanding) so that the preview shows the
/// refusal while the hand can still do something about it.
///
/// Everything selected at the top level goes with it, by the same number of rows
/// (@see EditViewModel.infiniteBlockIDs).
struct InfiniteBusDragState {
    let id: UUID
    /// What travels: the grabbed bus and the rest of the selection.
    let ids: Set<UUID>
    /// The free comments of the timeline selected beside them.
    let notes: Set<UUID>
    let originDisplayLane: Int
    var targetDisplayLane: Int
    var accepted: Bool = false
    /// The same travel in BASE rows (what the release applies).
    var baseTravel: Int = 0
    /// ⌥ held: the release lays a copy and the originals stay. Reread on every frame, as a block's.
    var isAltCopy: Bool = false

    /// True once the hand has really left the row it set off from — under that, a drag is a click
    /// that trembled and nothing moves.
    var travelled: Bool { targetDisplayLane != originDisplayLane }
}

/// A comment taken by one of its EDGES — the crop.
///
/// The body of a comment no longer has a gesture of its own (lot I): it starts the object's move
/// (@see MoveDragState.heldComment, TimelineView.beginMoveFromComment), whose snap, ⌥ copy, frame
/// resolution at the release, floor at 0 and insertion between two rows it shares. What stays here
/// is what an object's two handles also do: crop. A comment is not matter and has no engine object
/// (@see TimelineComment), so the model is written on every frame, one undo for the gesture.
struct CommentDragState {
    enum Part { case move, resizeLeft, resizeRight }
    let id: UUID
    let part: Part
    /// ABSOLUTE, like every other time a gesture handles: the snap and the guide line both speak
    /// edit seconds, and a comment inside a group stores a relative one (@see TimelineComment).
    let originStart: Double
    let originDuration: Double
    /// The stored row, in the comment's OWN frame — the group's band when it has a parent.
    let originLane: Int
    /// EVERY comment this edge crops: the held one, and the other selected comments when it is one of
    /// them — the same delta of edge for all (@see CommentCrop, EditViewModel.cropComments).
    var group: [EditViewModel.CommentCropAnchor] = []
    /// The group the comment lives in, nil for the timeline. It is where the comment STARTS: the
    /// hand may take it anywhere, and the frame is decided once, at the release, by the row it
    /// lands on (@see EditViewModel.commentAnchor) — never while it travels.
    let parent: UUID?
    var didPushUndo = false

    /// @see CommentCrop.minDuration
    static let minDuration: Double = CommentCrop.minDuration
}

/// A marker carried by an OBJECT being moved.
///
/// HORIZONTAL only, and that is not a restriction but what the thing is: the mark lives in its
/// object's frame (@see SoundObject.markers), so moving it changes its RELATIVE time and there is
/// no row for it to change — the row belongs to the object underneath. Hence no axis lock either,
/// where the band's drag needs one: there is only ever one axis here.
///
/// The model is written on every frame, as the band's marks are, and for the same reason — a mark
/// is a hairline, and a preview of a hairline is a second geometry to keep in step for nothing.
struct ObjectMarkerDragState {
    let objectID: UUID
    let markerID: UUID
    /// Its time in the object's own frame when the hand took hold, and the object's ABSOLUTE
    /// start: the snap speaks edit time, the model stores relative time, and the sum is what
    /// carries a mark on a child of an open group to the right place.
    let originTime: Double
    let objectOrigin: Double
    /// Pushed at the first movement that changes anything, and once: a drag is ONE undo.
    var didPushUndo = false
}

enum DragPhase { case changed, ended }

/// What the canvas's drag handlers read of a gesture — the three fields of `DragGesture.Value`
/// they use, and nothing else. A type of our own because a `DragGesture.Value` cannot be built:
/// the drag has to be REPLAYED when the view scrolls under a hand that has not moved
/// (@see CanvasDragScrollFollow), and that replay is a value SwiftUI never sent.
struct CanvasDrag {
    var startLocation: CGPoint
    var location: CGPoint
    var translation: CGSize

    init(_ value: DragGesture.Value) {
        startLocation = value.startLocation
        location = value.location
        translation = value.translation
    }

    /// The same hand over content that has slid by `delta` under it. The start stays where it was
    /// in the content (it is the point grabbed), so the translation grows by exactly as much.
    func scrolled(by delta: CGSize) -> CanvasDrag {
        var copy = self
        copy.location.x += delta.width
        copy.location.y += delta.height
        copy.translation.width += delta.width
        copy.translation.height += delta.height
        return copy
    }
}

/// Scrolling while dragging: one hand holds an object, the other scrolls the view (the wheel, or
/// two fingers on a touch surface), and the object FOLLOWS — it stays under the hand, moving to
/// whatever lane and instant now pass beneath it. The gesture's coordinates are the CONTENT's, so a
/// scroll under a hand that has not moved is a move all the same; but no event says so, a drag
/// only hearing from the mouse. So the last drag value is kept, and replayed shifted by the scroll
/// each time the view moves (@see TimelineView.followScrollDuringDrag). The next real event
/// arrives already in the scrolled content's coordinates, and agrees.
/// A reference and not observed state: written on every frame of a drag, read by nothing on screen.
final class CanvasDragScrollFollow {
    var last: CanvasDrag?
    /// The scroll offset `last` was read at.
    var lastOffset: CGPoint = .zero
    /// The scroll offset now, mirrored from the ScrollView's geometry.
    var offset: CGPoint = .zero
}

extension TimelineView {

    /// The ruler's drag: a TimeSelection from the instant pressed to the instant under the hand,
    /// over every object lane (@see EditViewModel.allObjectLanes). Snapped as the timeline's own
    /// rubber band is (⌘ inverts it, through `snapTime`); ⇧ at the start grows the range already
    /// held. Like the rubber band, it selects the objects it encloses and lays the cursor on the
    /// selection's start when the hand lets go — playback reads the cursor and nothing else.
    func handleRulerDrag(_ value: CanvasDrag, phase: DragPhase) {
        let state = rulerSelectionDrag ?? RulerSelectionDragState(
            anchorTime: viewModel.snapTime(max(0, value.startLocation.x / pixelsPerSecond)),
            extending: NSEvent.modifierFlags.contains(.shift)
                ? viewModel.baseTimeSelection()?.timeRange : nil)
        let current = viewModel.snapTime(max(0, value.location.x / pixelsPerSecond))
        viewModel.caretLane = nil

        guard let range = RulerSelection.range(anchor: state.anchorTime, current: current,
                                               extending: state.extending) else {
            // Nothing traced (the hand is back on its start): no selection, and at the end the
            // cursor goes where the press was, as a click would have put it.
            viewModel.setTimeSelectionFromRuler(nil)
            if phase == .ended {
                rulerSelectionDrag = nil
                if NSEvent.modifierFlags.contains(.option) {
                    onJumpPlayhead(state.anchorTime)
                } else {
                    onMoveCursor(state.anchorTime)
                }
            } else {
                rulerSelectionDrag = state
            }
            return
        }

        let sel = TimeSelection(timeRange: range, lanes: viewModel.allObjectLanes())
        if phase == .ended {
            viewModel.commitRulerSelection(sel)   // drops the selected marks (@see there)
            onMoveCursor(max(0, range.lowerBound))
            rulerSelectionDrag = nil
        } else {
            viewModel.setTimeSelectionFromRuler(sel)
            rulerSelectionDrag = state
        }
    }

    /// A press on TIME — the bare canvas, or the upper half of an object or of a comment — starts
    /// tracing a range (⇧ grows the one held, ⌥ slips the content instead). `zone` / `item`: the block
    /// under the hand, nil on the canvas and on a comment.
    private func beginTimeSelectionDrag(_ value: CanvasDrag, zone: ClipEditZone?, item: SoundObject?) {
        let p = value.startLocation
        let shift = NSEvent.modifierFlags.contains(.shift)
        let t0 = viewModel.snapTime(max(0, p.x / pixelsPerSecond))
        let l0 = max(0, Int((p.y - rulerHeight) / laneStep))
        // ⌥ on the RANGE itself — a bare canvas or a block's upper band, inside the
        // rectangle: it is the range one grabs, hence a slip. An object's body, on the other
        // hand, stays an object's body: ⌥ copies the object there, whether the range covers it
        // or not (@see further down). Without that, the gesture's nature depended on whether a
        // time selection existed instead of depending on what one grabs.
        if NSEvent.modifierFlags.contains(.option),
           !NSEvent.modifierFlags.contains(.command),
           beginSlipDrag(clips: slipGrab(at: p, zone: zone, item: item)) {
            return
        }
        var existingForDrag: TimeSelection? = nil
        if shift {
            existingForDrag = viewModel.baseTimeSelection()
            if existingForDrag != nil { viewModel.selectedIDs = [] }
        }
        var state = TimeSelectionDragState(
            anchorTime: t0, anchorLane: l0,
            currentTime: t0, currentLane: l0,
            existingSelection: existingForDrag
        )
        let endX = p.x + value.translation.width
        let endY = p.y + value.translation.height
        state.currentTime = viewModel.snapTime(max(0, endX / pixelsPerSecond))
        state.currentLane = max(0, Int((endY - rulerHeight) / laneStep))
        viewModel.caretLane = nil
        viewModel.timeSelection = state.selection
        timeSelectionDrag = state
    }

    /// The undo journal, for `ClickAfterDrag`.
    var undoJournal: ClickAfterDrag.Journal {
        ClickAfterDrag.Journal(pushes: viewModel.undoPushCount, depth: viewModel.undoStack.count)
    }

    /// The hand lets go of the canvas's drag. What it held is read BEFORE the gesture is closed, so
    /// that the click SwiftUI sends with the same mouse-up can be told from a real one
    /// (@see ClickAfterDrag).
    func endCanvasDrag(_ value: CanvasDrag) {
        let traces = timeSelectionDrag != nil || rulerSelectionDrag != nil
        let grips = moveDrag != nil || resizeDrag != nil || trimDrag != nil || fadeDrag != nil
            || volumeDrag != nil || panDrag != nil || sendDrag != nil || cutDrag != nil
            || slipDrag != nil || loopRangeDrag != nil || crossfadeDrag != nil
            || markerBandDrag != nil || commentDrag != nil || objectMarkerDrag != nil
            || infiniteBusDrag != nil
        handleCanvasDrag(value, phase: .ended)
        let traced = viewModel.timeSelection.map { $0.timeRange.upperBound > $0.timeRange.lowerBound } ?? false
        clickAfterDrag.dragEnded(held: traces ? .range(traced: traced) : grips ? .grip : .nothing,
                                 travel: hypot(value.translation.width, value.translation.height),
                                 journal: undoJournal, event: NSApp.currentEvent?.timestamp)
    }

    func handleCanvasDrag(_ value: CanvasDrag, phase: DragPhase) {
        // "Choose object" armed: the canvas is a picker, nothing is dragged (the click decides).
        if viewModel.routePick != nil { return }
        // Remembered for a scroll that might come while the hand holds still (@see
        // CanvasDragScrollFollow). Only for the drags that PLACE something under the hand: the
        // Volume, Pan and Send tools read the travel as an amount, and a scroll would change the
        // value; the ruler and the marker band are pinned to the viewport and do not scroll with
        // the content at all.
        if phase == .changed, followsScroll(startingAt: value.startLocation) {
            scrollFollow.last = value
            scrollFollow.lastOffset = scrollFollow.offset
        } else {
            scrollFollow.last = nil
        }

        // A drag does not always start with a tap, so the keyboard is given back here too
        // (@see handleCanvasTap). Called on every frame and not just the first, there being no
        // 'began' phase here: it costs nothing, the function returning at once when there is
        // nothing left to give back. A card dropped ONTO an object does not come through here —
        // that is AppKit's drag and drop (@see TimelineDropHandler) — so the selection it lands
        // with is safe.
        viewModel.clearPluginSelection()
        KeyboardClaim.shared.revoke()

        // End of gesture: the block has moved, been trimmed, cut or ungrouped — the remembered hover
        // points at the place it was BEFORE. `defer` so as to cover this function's many early
        // returns, and `async` so as to let the gesture finish writing the model before rereading
        // the geometry (@see refreshHover).
        defer {
            if phase == .ended {
                let p = value.location
                DispatchQueue.main.async { refreshHover(at: p) }
            }
        }

        // A drag STARTED in the ruler traces a time selection over EVERY object lane (a plain click
        // there still only moves the cursor: the tap fires only when the hand did not travel, see
        // moveCursorFromRuler). Once it has set off from the ruler, the gesture goes on even if the
        // mouse comes down into the lanes: the lane the hand is over means nothing to it.
        if rulerSelectionDrag != nil || rulerBandContains(value.startLocation) {
            handleRulerDrag(value, phase: phase)
            return
        }

        // The marker band, under the ruler: its own gesture and none of the canvas's, exactly as
        // for the click (@see handleCanvasTap). Before the tools, and deliberately: even the Cut
        // tool leaves the band alone, so a mark stays draggable whatever is armed.
        //
        // A press on an EMPTY stretch of the band is the ruler's gesture, with no difference: a
        // time selection traced by the drag (snap, ⇧ to extend, the objects selected, the cursor at
        // the release). `rulerSelectionDrag` is armed by the first frame, so the branch above takes
        // the rest of the gesture. Marks and the pinned controls are untouched (@see
        // MarkerBandGesture).
        if markerBandDrag != nil || markerBandContains(value.startLocation) {
            let route = MarkerBandGesture.route(
                zoneHit: markerBandDrag == nil && markerBandZone(at: value.startLocation) != nil,
                inHeader: markerLaneHeaderContains(value.startLocation),
                inFlight: markerBandDrag != nil ? .mark : nil)
            switch route {
            case .ruler: handleRulerDrag(value, phase: phase)
            case .mark:  handleMarkerBandDrag(value, phase: phase)
            case .none:  break
            }
            return
        }

        // With 's' held: the mouse only serves to compose what is heard (see handleCanvasTap). We
        // ignore the drag, otherwise a slightly shaky click would move an object — or draw a range —
        // while one is setting what one hears. ONE exception: an edge's crop / trim handle. Adjusting
        // where a sound starts or ends is part of listening to it, and a bound one is trying to hear
        // is precisely what one wants to move without leaving the mode (@see soloLetsDragThrough).
        if viewModel.soloKeyHeld, !soloLetsDragThrough(startingAt: value.startLocation) { return }

        if viewModel.activeTool == .toolVolume {
            handleVolumeDrag(value, phase: phase)
            return
        }
        if viewModel.activeTool == .toolPan {
            handlePanDrag(value, phase: phase)
            return
        }
        if viewModel.activeTool == .toolAux {
            handleSendDrag(value, phase: phase)
            return
        }
        if viewModel.activeTool == .toolCut {
            handleCutDrag(value, phase: phase)
            return
        }
        guard viewModel.activeTool == .toolSelection else { return }

        // ── Initialising a new drag ───────────────────────────────────────────────
        // A crossfade drag already running takes the frame before anything else.
        if crossfadeDrag != nil { handleCrossfadeDrag(value, phase: phase); return }
        if commentDrag != nil { handleCommentDrag(value, phase: phase); return }
        if objectMarkerDrag != nil { handleObjectMarkerDrag(value, phase: phase); return }
        if infiniteBusDrag != nil { handleInfiniteBusDrag(value, phase: phase); return }

        if moveDrag == nil && resizeDrag == nil && trimDrag == nil
            && fadeDrag == nil && timeSelectionDrag == nil && slipDrag == nil && loopRangeDrag == nil {
            guard phase == .changed else { return }
            let p = value.startLocation
            guard p.y > rulerHeight else { return }
            // A drag started in an open piano roll → handled by PianoRollView (a rubber band / moving
            // notes); do not start a time selection on the canvas.
            if openPianoRollBandContains(p) { return }
            // The same inside an automation band: the canvas starts neither a time selection nor a move
            // there. At step 1 it has no gesture of its own yet — it is inert.
            if openAutomationBandContains(p) { return }
            // The hem sits in the LOWER half of the block, which is otherwise the `.move` zone:
            // without this guard, aiming at the selector would move the object.
            if automationBezelHit(at: p) != nil { return }

            // A COMMENT: it is drawn OVER the lanes, so it is grabbed before the block it covers —
            // the same order as the click (@see handleCanvasTap), and for the same reason. Nothing
            // under it is reachable while the hand is on it, which is the price of laying a note on
            // top of the matter it talks about.
            // Its upper half is TIME, as an object's: the range is traced there too.
            if let z = commentZone(at: p) {
                if z.part == nil {
                    beginTimeSelectionDrag(value, zone: nil, item: nil)
                } else {
                    handleCommentDrag(value, phase: phase)
                }
                return
            }
            // (The Cut tool never gets here — it is dispatched above — and its click is too:
            // a comment is not matter, so the scissors reach the object under it.)

            // A marker carried by an OBJECT: it is drawn over the block's top strip, so it is
            // grabbed before the block, exactly as a comment is and for the same reason — a mark
            // one can see and cannot move is a mark one re-creates instead of adjusting. The grab
            // zone is the strip's and nothing more (@see ObjectMarkersOverlay.grabStripHeight):
            // the rest of the block stays the object's.
            if objectMarkerHit(at: p) != nil {
                handleObjectMarkerDrag(value, phase: phase)
                return
            }

            // A CROSSFADE ZONE first: it is made of the two fade triangles that face each other,
            // and the per-block carve-up below would hand the pixel to one of them and bend that
            // side alone. Tested here for the same reason the loop markers are — a narrow target
            // before the surfaces covering the same pixels (@see TimelineView+CrossfadeDrag).
            if beginCrossfadeDragIfHit(at: p) {
                handleCrossfadeDrag(value, phase: phase)
                return
            }

            // Hit-testing unified on viewModel.items (clips AND groups). An infinite bus has no
            // start/end: its clickable surface is its whole lane (0 → the content's width).
            let hitEntry = viewModel.laneEntries.first { e in
                let by = rulerHeight + Double(e.displayLane) * laneStep
                guard p.y >= by && p.y <= by + blockHeight else { return false }
                if e.item.isInfiniteBus {
                    return p.x >= 0 && p.x <= contentWidth
                }
                let bx = e.absStart * pixelsPerSecond
                let bw = max(e.item.duration * pixelsPerSecond, 2)
                // The part of a child sticking out of its group's window lies under the veil: it
                // answers nothing (@see LaneClip).
                return p.x >= bx && p.x <= bx + bw
                    && e.isUnmasked(atX: p.x, pixelsPerSecond: pixelsPerSecond)
            }
            let hitItem = hitEntry?.item

            // An infinite bus: the band has neither a start nor an end, so there is nothing to move
            // it ALONG and nothing to resize. What is left is the one thing it does have, its ROW —
            // hence a vertical drag of its own (@see InfiniteBusDragState), and the horizontal
            // travel deliberately ignored. ⇧ = adding to the selection, like a clip; with it held
            // one is composing a selection, not carrying a band, so no drag opens.
            if let inf = hitItem, inf.isInfiniteBus {
                let additive = NSEvent.modifierFlags.contains(.shift)
                if additive {
                    if viewModel.selectedIDs.contains(inf.id) { viewModel.selectedIDs.remove(inf.id) }
                    else { viewModel.selectedIDs.insert(inf.id) }
                    return
                }
                if !viewModel.selectedIDs.contains(inf.id) { viewModel.selectIDs([inf.id]) }
                let dl = hitEntry?.displayLane ?? displayLane(for: inf.lane)
                infiniteBusDrag = InfiniteBusDragState(id: inf.id,
                                                       ids: viewModel.infiniteBlockIDs(grabbed: inf.id),
                                                       notes: Set(viewModel.selectedCommentIDs),
                                                       originDisplayLane: dl,
                                                       targetDisplayLane: dl)
                handleInfiniteBusDrag(value, phase: phase)
                return
            }
            let hitAbsStart: Double = hitEntry?.absStart ?? 0
            let hitDL: Int = hitEntry?.displayLane ?? 0
            let hitSourceGroupID: UUID? = hitEntry?.parentID

            // The editing zone aimed at inside the block — the SAME carve-up as the hover and the double
            // click (`ClipEditZone.resolve`): a fade that is set is grabbed by its whole triangle.
            let hitZone: ClipEditZone? = hitItem.map { item in
                let bx     = hitAbsStart * pixelsPerSecond
                let bw     = max(item.duration * pixelsPerSecond, 2)
                let loopLocal = item.loopMarkerDisplay   // the bounds AS SHOWN (@see LoopRetrim.displayShift)
                let loopInPx  = loopLocal.flatMap { r -> Double? in
                    let px = r.start * pixelsPerSecond
                    return (0...bw).contains(px) ? px : nil
                }
                let loopOutPx = loopLocal.flatMap { r -> Double? in
                    let px = r.end * pixelsPerSecond
                    return (0...bw).contains(px) ? px : nil
                }
                return ClipEditZone.resolve(
                    localX: p.x - bx,
                    localY: p.y - (rulerHeight + Double(hitDL) * laneStep),
                    blockWidth: bw, blockHeight: blockHeight,
                    handleW: handleWidth(blockWidth: bw),
                    fadeInPx:  min(item.fadeIn  * pixelsPerSecond, bw),
                    fadeOutPx: min(item.fadeOut * pixelsPerSecond, bw),
                    loopInPx: loopInPx, loopOutPx: loopOutPx,
                    hasFades: !GroupInstrumentRule.isEmptyClip(item))
            }

            // TimeSelection: an empty canvas OR the top-centre zone of the hit
            let startsTimeSelection: Bool = hitZone.map { $0 == .timeSelect } ?? true

            if startsTimeSelection {
                beginTimeSelectionDrag(value, zone: hitZone, item: hitItem)
                return
            }

            guard let item = hitItem, let zone = hitZone else { return }

            let clickTime = max(0, p.x / pixelsPerSecond)

            // TimeSelection interaction (display lanes — top-level AND children of groups).
            if let sel = viewModel.timeSelection {
                let clickInRect = sel.lanes.contains(hitDL)
                    && clickTime >= sel.timeRange.lowerBound
                    && clickTime <= sel.timeRange.upperBound

                if clickInRect {
                    if zone == .move {
                        if hypot(value.translation.width, value.translation.height) < 5 { return }
                        // A range that is set decides EVERYTHING one grabs inside it: without ⌥ it
                        // moves (cut plus lay down), with ⌥ it is COPIED — the original material
                        // stays in place, which is what tells a copy from a move. So ⌥ no longer
                        // copies the WHOLE object when the click falls inside the range: outside
                        // it (the common case), it still does. The slip keeps a grip of its own:
                        // the UPPER band (@see slipGrab).
                        beginZoneTranslate(sel, alt: NSEvent.modifierFlags.contains(.option),
                                           grabDisplayLane: hitDL, grabTime: clickTime)
                        return
                    } else {
                        selectInDisplayLanes(sel)
                    }
                } else {
                    viewModel.timeSelection = nil
                }
            }

            switch zone {
            case .fadeIn, .fadeOut:
                if !viewModel.selectedIDs.contains(item.id) {
                    viewModel.select(item.id, additive: false)
                }
                // Fade/trim/resize: operations independent per clip → the whole
                // selection, as at top level (children of groups included).
                let ids: Set<UUID> = viewModel.selectedIDs.union([item.id])
                let objs = ids.compactMap { viewModel.find(id: $0) }
                let globalMaxFade = objs.map(\.duration).min() ?? item.duration
                let side: FadeSide = zone == .fadeIn ? .in : .out
                // The source-content margin available beyond the edge: once the fade is absorbed, going on
                // pulling outwards EXTENDS the sound (the same stops as trim/resize).
                // Whom each object's grabbed edge touches: pulling the fade out past that edge
                // spills it onto that neighbour and makes a crossfade of the overlap.
                var neighbours: [UUID: UUID] = [:]
                var zones: [UUID: Double] = [:]
                var gaps:  [UUID: Double] = [:]
                /// How far this edge can travel at all: its own file, which is also how far it can
                /// REACH for a neighbour that is no longer touching.
                /// A fade-in pulled outwards EXTENDS the left edge, which is a trim: the floor at
                /// 0 is the trim's (@see ZeroFloor.trimLimit, R7).
                func ownRoom(_ obj: SoundObject) -> Double {
                    side == .in ? -ZeroFloor.trimLimit(start: obj.startTime, room: obj.contentRoomBefore)
                                : obj.contentRoomAfter
                }
                /// The neighbours the seam refuses by NATURE (a picture against a sound,
                /// `SeamRefusal.mixedMedia`): not a seam to spill onto but a WALL. The edge may close
                /// the gap up to them and no further — run over them, `resolveOverlaps` would eat them.
                var walls: [UUID: Double] = [:]
                for obj in objs {
                    guard let n = viewModel.seamNeighbourAndGap(of: obj.id, onRight: side == .out,
                                                                within: ownRoom(obj))
                    else { continue }
                    if let other = viewModel.find(id: n.id), EditViewModel.isMixedMedia(obj, other) {
                        walls[obj.id] = n.gap
                        continue
                    }
                    neighbours[obj.id] = n.id
                    gaps[obj.id] = n.gap
                    let pair = side == .out ? (obj.id, n.id) : (n.id, obj.id)
                    zones[obj.id] = viewModel.crossfadeZone(leftID: pair.0, rightID: pair.1)?.width ?? 0
                }
                // The outward travel available. Where the edge can reach a NEIGHBOUR the limit is
                // not this object's own file but the gap plus what the crossfade can hold: a side
                // with nothing left would otherwise forbid a zone the other side could perfectly
                // well give — which is the whole "if the matter is missing on one side, open on
                // the other".
                let room = objs.map { obj -> Double in
                    guard let n = neighbours[obj.id] else {
                        return walls[obj.id].map { min(ownRoom(obj), $0) } ?? ownRoom(obj)
                    }
                    let g = gaps[obj.id] ?? 0
                    let pair = side == .out ? (obj.id, n) : (n, obj.id)
                    let approach: EditViewModel.SeamApproach =
                        g > 0 ? (side == .out ? .leftGrows(g) : .rightGrows(g)) : .none
                    guard case .success(let hem) = viewModel.seamHem(leftID: pair.0, rightID: pair.1,
                                                                     approach: approach)
                    else { return ownRoom(obj) }
                    return g + max(0, hem.maxWidth - (zones[obj.id] ?? 0))
                }.min() ?? 0
                fadeDrag = FadeDragState(
                    ids: ids, grabbedID: item.id, side: side,
                    grabbedLane: hitDL,
                    anchorFade: side == .in ? item.fadeIn : item.fadeOut,
                    globalMaxFade: globalMaxFade,
                    edgeAnchors: Dictionary(uniqueKeysWithValues:
                        objs.map { ($0.id, (start: $0.startTime, duration: $0.duration)) }),
                    edgeRoom: max(0, room),
                    // The bend each edge starts from: the vertical ADDS to it (@see `curve(for:)`),
                    // so a drag that never leaves the row gives every object its own curve back.
                    curveAnchors: Dictionary(uniqueKeysWithValues:
                        objs.map { ($0.id, side == .in ? $0.fadeInCurve : $0.fadeOutCurve) }),
                    seamNeighbours: neighbours,
                    zoneAnchors: zones,
                    seamGaps: gaps
                )

            case .trimLeft:
                if !viewModel.selectedIDs.contains(item.id) {
                    viewModel.select(item.id, additive: false)
                }
                // A selected DESCENDANT takes no part in its ancestor's trim — the same
                // convention as the move (@see effectiveSelectedIDs), and here it is not merely a
                // double edit: the clamp below is the MINIMUM over every anchor, so a child sitting
                // at 0 s (or a clip entered at the head of its file) froze the whole gesture. A
                // group cropped to 2 s could then never be reopened to 0: its children "blocked"
                // an edge that is a framing of theirs, not a limit set by them. A group's window
                // is a frame — trimming it must not trim what it holds.
                let ids: Set<UUID> = viewModel.effectiveSelectedIDs.union([item.id])
                let anchors = Dictionary(uniqueKeysWithValues:
                    ids.compactMap { viewModel.find(id: $0) }.map { obj in
                        // A group / aux / MIDI: no source content → `.infinity`, hence
                        // minDStart = -startTime (@see SoundObject.contentRoomBefore).
                        (obj.id, (start: obj.startTime, duration: obj.duration,
                                  room: obj.contentRoomBefore))
                    }
                )
                // In a mixed selection the selected comments take the same delta of edge (Q-I4).
                trimDrag = TrimDragState(ids: ids, anchors: anchors, grabbedID: item.id,
                                         comments: viewModel.commentCropAnchors(viewModel.selectedCommentIDs))

            case .resizeRight:
                if !viewModel.selectedIDs.contains(item.id) {
                    viewModel.select(item.id, additive: false)
                }
                // The mirror of the left trim just above, and for exactly the same reason: a child
                // with nothing left after its right edge would forbid the group's end any outward
                // travel at all.
                let ids: Set<UUID> = viewModel.effectiveSelectedIDs.union([item.id])
                let anchors = Dictionary(uniqueKeysWithValues:
                    ids.compactMap { viewModel.find(id: $0) }.map { obj in
                        (obj.id, (start: obj.startTime, duration: obj.duration,
                                  room: obj.contentRoomAfter, looping: obj.loopEnabled))
                    }
                )
                resizeDrag = ResizeDragState(ids: ids, anchors: anchors, grabbedID: item.id,
                                             comments: viewModel.commentCropAnchors(viewModel.selectedCommentIDs))

            case .timeSelect:
                return   // already handled above (startsTimeSelection)

            case .loopIn, .loopOut:
                if !viewModel.selectedIDs.contains(item.id) {
                    viewModel.select(item.id, additive: false)
                }
                // The bounds AS SHOWN: a marker the left trim has pushed before the edge is grabbed on
                // the next cycle, and the gesture carries that shift to the model.
                // TRUE positions (stored + shift): a pinned marker is drawn on an edge, the bound is not.
                guard let real = item.loopMarkerLocalRange, let frame = item.loopMarkerFrame else { return }
                loopRangeDrag = LoopRangeDragState(
                    id: item.id, side: zone == .loopIn ? .start : .end,
                    anchorStart: real.start + frame.shift, anchorEnd: real.end + frame.shift,
                    shift: frame.shift, pinned: frame.pinned,
                    maxLocal: item.duration, absStart: hitAbsStart)

            case .move:
                let alt = NSEvent.modifierFlags.contains(.option)
                if !viewModel.selectedIDs.contains(item.id) {
                    viewModel.select(item.id, additive: false)
                }
                let ids: Set<UUID>
                if let sgID = hitSourceGroupID {
                    // Selected children of the SAME source group: it preserves the sourceGroupID
                    // invariant of the reparent/eject/move-in-group functions downstream.
                    ids = viewModel.selectedIDs
                        .filter { viewModel.parentGroup(for: $0)?.id == sgID }
                        .union([item.id])
                } else {
                    ids = viewModel.effectiveSelectedIDs.union([item.id])
                }
                let anchors = Dictionary(uniqueKeysWithValues:
                    ids.compactMap { viewModel.find(id: $0) }
                        .map { ($0.id, (start: $0.startTime, lane: $0.lane)) }
                )
                // A MIXED selection (objects AND comments) travels as one: the free comments
                // selected go with the objects by the same (dt, rows), and may change frame.
                let carried = viewModel.selectedCommentIDs.isEmpty ? [] :
                    viewModel.selectedFreeCommentsForCopy(
                        copiedObjectIDs: viewModel.effectiveSelectedIDs.union(ids))
                moveDrag = MoveDragState(ids: ids, anchors: anchors,
                                         grabbedID: item.id, dt: 0, dl: 0,
                                         isAltCopy: alt,
                                         carriedComments: carried,
                                         sourceGroupID: hitSourceGroupID,
                                         grabbedDisplayLane: hitDL)
            }
        }

        // ── TimeSelection drag ────────────────────────────────────────────────────
        if var state = timeSelectionDrag {
            let endX = value.startLocation.x + value.translation.width
            let endY = value.startLocation.y + value.translation.height
            state.currentTime = viewModel.snapTime(max(0, endX / pixelsPerSecond))
            state.currentLane = max(0, Int((endY - rulerHeight) / laneStep))
            viewModel.caretLane = nil

            // A rubber band traced HERE means OBJECTS, so the rows of any automation band it
            // sweeps across are dropped: a selection never mixes the two kinds (@see
            // EditViewModel.confine). Without this, dragging over a few objects whose bands happen
            // to be open would quietly turn the selection into one of automation points, and ⌘C
            // would copy a curve instead of the clips under the hand.
            var sel = state.selection
            sel.lanes = viewModel.confine(sel.lanes, to: .objects)
            guard !sel.lanes.isEmpty else {
                viewModel.timeSelection = nil
                if phase == .ended { timeSelectionDrag = nil } else { timeSelectionDrag = state }
                return
            }

            if phase == .ended {
                viewModel.timeSelection = sel
                selectInDisplayLanes(sel)
                onMoveCursor(max(0, sel.timeRange.lowerBound))
                timeSelectionDrag = nil
            } else {
                viewModel.timeSelection = sel
                timeSelectionDrag = state
            }
            return
        }

        // ── Slip (⌥ inside a time selection) ─────────────────────────────────────
        // The content slides INSIDE the clips' window: startTime/length unchanged, only the
        // source offset moves. Applied live so that the waveform follows the hand.
        if var state = slipDrag {
            let rawDt = Double(value.translation.width) / pixelsPerSecond
            state.dt = max(state.minDt, min(state.maxDt, rawDt))
            for (id, a) in state.anchors {
                // The content follows the mouse; in reverse, the source range moves the other way
                // to achieve that (it is read from its end towards its start).
                viewModel.setSourceOffset(id: id,
                                          to: a.sourceOffset + (a.reversed ? 1 : -1) * state.dt * a.speedRatio)
            }
            if phase == .ended {
                // A null gesture (⌥ plus a micro-movement): do not leave an empty undo on the stack.
                if state.dt == 0 { _ = viewModel.undoStack.popLast() }
                slipDrag = nil
            } else {
                slipDrag = state
            }
            return
        }

        // ── Fade ─────────────────────────────────────────────────────────────────
        // Inwards: the fade grows. Outwards: it is absorbed first, then — past a dead travel of
        // `fadeEdgeDeadZonePx` that guarantees one can always set a fade to exactly zero — the EDGE
        // follows the hand and extends the sound, with the same source-content stops as trim and
        // resize.
        if var state = fadeDrag {
            // The vertical component, measured against the grabbed object's ROW and not in
            // pixels: inside it the fade stays straight, above it bulges, below it hollows — and
            // it bends PROGRESSIVELY, one block-height of travel from straight to full. ⌥ turns
            // the chosen shape into the S that STARTS with it.
            let laneTop = rulerHeight + Double(state.grabbedLane) * laneStep
            let y = value.location.y
            state.overshootY = y < laneTop ? y - laneTop
                             : (y > laneTop + blockHeight ? y - (laneTop + blockHeight) : 0)
            state.bendTravelPx = blockHeight
            state.sCurve = NSEvent.modifierFlags.contains(.option)

            let rawDx    = Double(value.translation.width) / pixelsPerSecond
            let deadZone = Self.fadeEdgeDeadZonePx / pixelsPerSecond
            let outward  = state.side == .in ? -rawDx : rawDx   // the travel outwards from the block
            if outward <= 0 {
                state.dFade = -outward
                state.dEdge = 0
            } else {
                let consumed  = min(state.anchorFade, outward)
                let overshoot = min(max(0, outward - consumed - deadZone), state.edgeRoom)
                // The sound gained by the extension is FADED over its whole length: the point where the
                // sound reaches full level does not move, only the material revealed before it is added
                // — the gesture lengthens the fade instead of sticking a hard edge on.
                state.dFade = -consumed + overshoot
                state.dEdge = state.side == .in ? -overshoot : overshoot
            }

            if phase == .changed {
                // HEARD while it is being made, and not only once the hand has let go. The block
                // showed the new curve on every frame and the ear got it at the drop: one was
                // adjusting a fade by memory of what the last attempt sounded like.
                //
                // Nothing of the model moves here (@see EditViewModel.previewFade) — the gesture
                // goes on owning the value and commits it below, once, with its undo point. What
                // is pushed is what the veil draws: the same length, the same shape, per object.
                //
                // The picture gets ONE index for the whole frame (every object the hand holds), and
                // the objects whose fade has reached a neighbour are shown as the crossfade the release
                // will lay down (@see EditViewModel.crossfadeSpillCopies): same plan, same shapes.
                let previewed = state.finalFade
                var items: [EditViewModel.FadePreviewItem] = []
                var spilled: [SoundObject] = []
                for id in state.ids {
                    let curve = state.curve(for: id)
                    items.append(EditViewModel.FadePreviewItem(
                        id: id,
                        fadeIn:  state.side == .in  ? previewed : nil,
                        fadeOut: state.side == .out ? previewed : nil,
                        curve: curve))
                    // (Only where a picture window listens: the copies are worked out for nobody else.)
                    if viewModel.videoFadePreviewSink != nil, let sp = seamSpill(state, for: id) {
                        let pair = state.side == .out ? (id, sp.neighbour) : (sp.neighbour, id)
                        if let copies = viewModel.crossfadeSpillCopies(
                            leftID: pair.0, rightID: pair.1, width: sp.width, anchor: sp.anchor,
                            approach: sp.approach,
                            outCurve: state.side == .out ? curve : curve.mirrored,
                            inCurve:  state.side == .in  ? curve : curve.mirrored) {
                            spilled += copies
                        }
                    }
                }
                viewModel.previewFades(items, spilling: spilled)
            }

            if phase == .ended {
                viewModel.endFadePreview()
                viewModel.pushUndo()
                let final = state.finalFade
                for id in state.ids {
                    // The fade has SPILLED past its edge onto the neighbour: what the hand made is
                    // a crossfade, not a longer window. Opening it sets both fades to the zone's
                    // width, so the fade commit below is skipped for this object — the zone
                    // commands the edge engaged in it (@see EditViewModel+Crossfade). An edge that
                    // has NOT reached its neighbour yet falls through to the plain extension: it
                    // is crossing a gap, and crossing a gap is not making a crossfade.
                    if let sp = seamSpill(state, for: id) {
                        let pair = state.side == .out ? (id, sp.neighbour) : (sp.neighbour, id)
                        // Built FROM the fade one drew, and not shared out between the two edges:
                        // the neighbour's facing edge is the anchor and stays where it is, so the
                        // fade one lets go of is exactly the length one gave it (@see seamSpill).
                        viewModel.openCrossfade(leftID: pair.0, rightID: pair.1,
                                                width: sp.width, anchor: sp.anchor,
                                                approach: sp.approach)
                        // And exactly the SHAPE one gave it, its own starting bend included. The
                        // facing fade is created to its measure: the MIRROR of it, which is the
                        // same curve reflected through the diagonal (@see FadeCurve.mirrored) —
                        // what one side gives up the other takes back. The pair used to take ONE
                        // curve, both sides alike, which is two fades hanging back together or
                        // coming forward together; and a hand that had bent nothing straightened
                        // the fade it was pulling, which was a shape lost to a gesture about
                        // length.
                        let curve = state.curve(for: id)
                        viewModel.updateFadeCurve(id: pair.0,
                                                  fadeOut: state.side == .out ? curve : curve.mirrored)
                        viewModel.updateFadeCurve(id: pair.1,
                                                  fadeIn: state.side == .in ? curve : curve.mirrored)
                        continue
                    }
                    if state.dEdge != 0, let a = state.edgeAnchors[id] {
                        switch state.side {
                        case .in:  viewModel.updateTrim(id: id,
                                                        newStart: a.start + state.dEdge,
                                                        newDuration: a.duration - state.dEdge)
                        case .out: viewModel.updateDuration(id: id, duration: a.duration + state.dEdge)
                        }
                    }
                    switch state.side {
                    case .in:  viewModel.updateFadeIn(id: id, fadeIn: final)
                    case .out: viewModel.updateFadeOut(id: id, fadeOut: final)
                    }
                    // The shape is committed with the length — but only when the hand actually
                    // moved it: a drag kept inside the row leaves the curve alone rather than
                    // writing back what was already there, so lengthening a fade does not mark
                    // the project dirty on the shape's account.
                    let curve = state.curve(for: id)
                    if curve != state.curveAnchors[id] {
                        viewModel.updateFadeCurve(id: id,
                                                  fadeIn:  state.side == .in  ? curve : nil,
                                                  fadeOut: state.side == .out ? curve : nil)
                    }
                }
                if state.dEdge != 0 {
                    // Not for an object whose edge became a crossfade: its overlap is the feature,
                    // and `resolveOverlaps` recognises it — but there is nothing to settle either.
                    for id in state.ids where state.seamNeighbours[id] == nil {
                        viewModel.resolveOverlaps(for: id)
                    }
                    // A crossfade one has just MADE is selected, like anything else one has just
                    // made: the hand let go of a fade and what is there now is a zone, so the zone
                    // is what the eye should find under the cursor — cerned, blue, and ready for
                    // the ⌫ that undoes it. Otherwise the newborn thing had to be clicked before
                    // it would admit to existing. ALL of them: a multiple selection (several lanes)
                    // spills several fades at once, and each one that became a crossfade is
                    // selected — the hand made them together, they are held together (18 December
                    // 2026; it used to be only the grabbed object's, the others left unselected).
                    var made = Set<CrossfadeGrab.Pair>()
                    for id in state.ids {
                        guard let n = state.seamNeighbours[id] else { continue }
                        let pair = state.side == .out ? (id, n) : (n, id)
                        if let z = viewModel.crossfadeZone(leftID: pair.0, rightID: pair.1) {
                            // The zone's own ordering, not the gesture's: the overlay recognises a
                            // selected pair by (left, right) and a pair named backwards is a pair
                            // it will never light up.
                            made.insert(CrossfadeGrab.Pair(left: z.leftID, right: z.rightID))
                        }
                    }
                    if !made.isEmpty {
                        // The objects of the gesture whose fade did NOT become a crossfade stay
                        // selected beside the zones: the hand goes on with all it held.
                        let kept = viewModel.selectedIDs
                            .intersection(state.ids.filter { state.seamNeighbours[$0] == nil })
                            .subtracting(made.flatMap { [$0.left, $0.right] })
                        viewModel.selectCrossfades(made)
                        if !kept.isEmpty { viewModel.withMixedSelection { viewModel.selectedIDs = kept } }
                    }
                }
                fadeDrag = nil
            } else {
                fadeDrag = state
            }
            return
        }

        // ── Loop IN/OUT marker ───────────────────────────────────────────────────
        if var state = loopRangeDrag {
            let rawDt = Double(value.translation.width) / pixelsPerSecond
            // Snapping: a marker lands like a block edge — the same grid, the same object edges, the same
            // visual guide. `snapTime` reasons in TIMELINE time while the bounds live local to the block,
            // hence the round trip through `absStart`. Nothing is excluded from the snap: hooking the OUT
            // onto the right edge of its own block is precisely useful.
            let snappedAbs = viewModel.snapTime(state.absStart + state.anchorLocal + rawDt)
            state.dDrag = snappedAbs - state.absStart - state.anchorLocal
            TimelineCursorKeeper.set(NSCursor.resizeLeftRight)

            if phase == .ended {
                viewModel.snapGuide = nil
                viewModel.pushUndo()
                let (s, e) = (state.storedStart, state.storedEnd)
                if e > s, let obj = viewModel.find(id: state.id) {
                    let stored = obj.loopRangeFromLocal(start: s, end: e)
                    viewModel.updateLoopRange(id: state.id, start: stored.start, end: stored.end)
                } else {
                    _ = viewModel.undoStack.popLast()
                }
                loopRangeDrag = nil
            } else {
                loopRangeDrag = state
            }
            return
        }

        // ── Right resize ──────────────────────────────────────────────────────────
        if var state = resizeDrag {
            let grabbed = state.anchors[state.grabbedID]!
            let rawDt   = Double(value.translation.width) / pixelsPerSecond
            let snappedEnd = viewModel.snapTime(grabbed.start + grabbed.duration + rawDt,
                                                excluding: Set(state.anchors.keys).union(state.comments.map(\.id)),
                                                includeCaret: true)
            var dDur = snappedEnd - grabbed.start - grabbed.duration

            // The comments cropped with them hold the gesture back by their own floor (the same delta for all).
            let minDDur = max(state.anchors.values.map { 0.01 - $0.duration }.max() ?? -.infinity,
                              CommentCrop.limits(state.comments.map(\.box), edge: .end).lo)
            // The source content available beyond the right edge, as a timeline length.
            let maxDDur = state.anchors.values.map(\.room).min() ?? .infinity
            dDur = max(minDDur, min(maxDDur, dDur))
            state.dDur = dDur
            // The edge has stopped — no material left, or the minimum length reached — and the
            // guide stops with it (@see pinSnapGuide).
            viewModel.pinSnapGuide(to: grabbed.start + grabbed.duration + dDur)
            // The cursor says live how much travel is left on each side — or, while looping, that the
            // travel is unbounded and REPEATS instead of revealing new content.
            if grabbed.looping {
                TimelineCursorKeeper.set(TimelineCursors.loopEdge(open: false))
            } else {
                setEdgeCursor(open: false, room: (dDur - minDDur, maxDDur - dDur))
            }

            if phase == .ended {
                viewModel.snapGuide = nil
                // A crop moves an edge, and the zone is made of edges (@see refitCrossfade) — the selected
                // comments are cropped by the same delta, in the same undo (Q-I4).
                viewModel.commitEdgeTrim(left: false,
                                         objects: state.anchors.mapValues { ($0.start, $0.duration) },
                                         comments: state.comments, d: dDur)
                resizeDrag = nil
            } else {
                resizeDrag = state
            }
            return
        }

        // ── Left trim ─────────────────────────────────────────────────────────────
        if var state = trimDrag {
            let grabbed = state.anchors[state.grabbedID]!
            let rawDt   = Double(value.translation.width) / pixelsPerSecond
            let snappedStart = viewModel.snapTime(grabbed.start + rawDt,
                                                  excluding: Set(state.anchors.keys).union(state.comments.map(\.id)),
                                                  includeCaret: true)
            var dStart = snappedStart - grabbed.start

            // The left limit: timeline 0 for every object at any depth, and the end of the source
            // content available before the edge. An edge already before 0 is not extended at all
            // (@see ZeroFloor.trimLimit, R7).
            let commentLimits = CommentCrop.limits(state.comments.map(\.box), edge: .start)
            let minDStart: Double = max(state.anchors.values.map {
                ZeroFloor.trimLimit(start: $0.start, room: $0.room)
            }.max() ?? -.infinity, commentLimits.lo)
            let maxDStart = min(state.anchors.values.map { $0.duration - 0.01 }.min() ?? .infinity,
                                commentLimits.hi)
            dStart = max(minDStart, min(maxDStart, dStart))
            state.dStart = dStart
            // Idem: at t = 0, at the head of the file or at the minimum length, the line stays on
            // the edge's real x rather than following the pointer past it (@see pinSnapGuide).
            viewModel.pinSnapGuide(to: grabbed.start + dStart)
            setEdgeCursor(open: true, room: (dStart - minDStart, maxDStart - dStart))

            if phase == .ended {
                viewModel.snapGuide = nil
                // An edge held where it was (by the floor at 0, the head of the file or the
                // minimum length) changed nothing: no empty undo point.
                guard abs(dStart) >= ZeroFloor.epsilon else { trimDrag = nil; return }
                viewModel.commitEdgeTrim(left: true,
                                         objects: state.anchors.mapValues { ($0.start, $0.duration) },
                                         comments: state.comments, d: dStart)
                trimDrag = nil
            } else {
                trimDrag = state
            }
            return
        }

        // ── Move ──────────────────────────────────────────────────────────────────
        guard var state = moveDrag else { return }
        // What the hand holds: an object's edges, or a comment's (lot I).
        let heldStart: Double
        let grabbedDur: Double
        if let h = state.heldComment {
            heldStart = h.start; grabbedDur = h.duration
        } else if let a = state.anchors[state.grabbedID] {
            heldStart = a.start; grabbedDur = viewModel.find(id: state.grabbedID)?.duration ?? 0
        } else { return }

        // ⌥ reread on EVERY frame (not only at the start): it allows flipping move/copy during the
        // gesture. Drags that come from a TimeSelection prepare their state (fragments, slip)
        // according to ⌥⌘ AT THE START — we do not touch it, and isAltCopy stays frozen there.
        if state.timeSelectionAnchor == nil {
            state.isAltCopy = NSEvent.modifierFlags.contains(.option)
        }

        let rawDt = Double(value.translation.width) / pixelsPerSecond
        let rawDl = Int((Double(value.translation.height) / laneStep).rounded())

        let excl       = Set(state.anchors.keys).union(state.carriedComments.map(\.id))

        var dt: Double
        if viewModel.timeLocked {
            // Time locked (the toolbar's padlock): the hand's horizontal travel is read by nobody —
            // the move is vertical only (row, into/out of a group, a gap), like an infinite bus's.
            // No snap, hence no guide.
            dt = 0
            viewModel.snapGuide = nil
        } else if let anchor = state.timeSelectionAnchor {
            // A carried time selection: it is the RANGE that snaps — its start above all, which is
            // where the caret sits — and ONLY the range: the grabbed object's edges are no
            // reference (@see SelectionMoveSnap). Without ⌥ the scraps the cut leaves at the two
            // bounds are kept out of the targets; with ⌥ the originals stay in place and are targets. The guide, the
            // wall at zero (the range's own start) and its pin all come out of the one answer.
            let selExcl = state.isAltCopy ? []
                : viewModel.selectionMoveExcluded(range: anchor.timeRange, lanes: anchor.lanes, moved: excl)
            dt = viewModel.snapSelectionMove(range: anchor.timeRange, rawDt: rawDt,
                                             excluding: selExcl).dt
            // The one floor of every move (@see ZeroFloor). Cut at the bounds, the carried objects
            // all start at or after the range's start, so the range's own wall is the stronger and
            // this changes nothing — it is here so that a single rule answers for every move.
            dt = state.zeroFloor.clamp(starts: carriedStarts(state), proposedDelta: dt)
        } else {
            // The ONLY references are the grabbed object's two edges; the other moved objects
            // only follow with the same `dt`. Nothing carried by the hand is a target — the
            // children of a carried open group included (@see moveSnapExcluded). The caret is a
            // magnet here (@see CaretSnap) — for the plain move only, not for the carried time
            // selection above, which snaps by its own rules.
            let snap = viewModel.snapMove(grabbedStart: heldStart, grabbedDuration: grabbedDur,
                                          moved: excl, rawDt: rawDt)
            let useEnd = snap.useEnd
            dt = snap.dt
            // The floor at t = 0, for every moved object at any depth (@see ZeroFloor): the most
            // constraining of them stops there while the hand carries on, a GROUP carrying its
            // children with it whatever they become; an object that started negative is free until
            // it reaches 0, and held there from then on, for the rest of the gesture.
            dt = state.zeroFloor.clamp(starts: carriedStarts(state), proposedDelta: dt)
            // The guide is drawn on the grabbed object's edge, whichever of the two won the snap,
            // so it is that edge it must be pinned to (@see pinSnapGuide).
            viewModel.pinSnapGuide(to: heldStart + dt + (useEnd ? grabbedDur : 0))
        }
        var dl = rawDl
        // dl is a DISPLAY lane delta: clamped in display space (not in base lanes, otherwise it
        // would be impossible to climb above the children of an expanded group).
        if state.timeSelectionAnchor != nil {
            // Translate: the anchors already store DISPLAY lanes.
            // (A zone that holds comments only has no object row: the comments' own stop below.)
            if let top = state.anchors.values.map(\.lane).min() { dl = max(dl, -top) }
        } else if state.sourceGroupID == nil, !state.anchors.isEmpty {
            let minDisplayLane = state.anchors
                .filter { viewModel.parentGroup(for: $0.key) == nil }
                .map { displayLane(for: $0.value.lane) }
                .min() ?? 0
            dl = max(dl, -minDisplayLane)
        }

        // The carried comments stop at row 0 like the objects do.
        if let top = state.carriedComments.map(\.lane).min() { dl = max(dl, -top) }

        state.dt = dt
        state.dl = dl

        // A block straddling two rows is no longer being dropped on a lane but between two: the
        // gap is read off the CONTINUOUS row under the block's centre (not the rounded `dl`).
        // Out of scope for a carried time selection (fragments, slip) — unchanged there.
        if state.timeSelectionAnchor == nil {
            let gap = LaneInsertion.boundaryRow(
                grabbedDisplayLane: state.heldComment?.displayLane ?? state.grabbedDisplayLane,
                rawRows: Double(value.translation.height) / laneStep,
                halfBand: LaneInsertion.halfBand(laneStep: laneStep))
            if let gap {
                if state.insertionProbe?.row != gap || state.insertionProbe?.alt != state.isAltCopy {
                    state.insertion = viewModel.laneInsertionPlan(
                        row: gap, ids: state.ids, anchors: state.anchors,
                        sourceGroupID: state.sourceGroupID, isAltCopy: state.isAltCopy,
                        carried: state.carriedComments)
                    state.insertionProbe = (gap, state.isAltCopy)
                }
            } else {
                state.insertion = nil
                state.insertionProbe = nil
            }
        }

        if let anchor = state.timeSelectionAnchor {
            viewModel.caretLane = nil
            viewModel.timeSelection = TimeSelection(
                timeRange: (anchor.timeRange.lowerBound + dt)...(anchor.timeRange.upperBound + dt),
                lanes: Set(anchor.lanes.map { $0 + dl })
            )
        }

        if phase == .ended {
            viewModel.snapGuide = nil

            if state.timeSelectionAnchor != nil {
                // Translate: the final placement cut/paste style (display lanes, placeClip)
                // — it changes lane, enters a group or leaves one freely.
                if state.isAltCopy, let frags = state.altFragmentObjects {
                    // Translate-alt fragments: an absolute startTime, lane = the display lane
                    // → placement through placeClip (top-level OR the target expanded group).
                    viewModel.selectedIDs = viewModel.placeTranslatedFragments(
                        frags, dt: dt, dl: dl, comments: state.carriedComments)
                } else if !state.isAltCopy {
                    viewModel.moveTranslatedItems(state.anchors, dt: dt, dl: dl,
                                                  comments: state.carriedComments)
                }
            } else {
                // Clips, groups AND the comments carried with them (or comments alone): WHERE they
                // land is one pure rule, shared with the headless door `debug.move_drop`
                // (@see EditViewModel.commitSelectionMove, MoveDropResolution). One undo point.
                viewModel.commitSelectionMove(
                    ids: state.ids, anchors: state.anchors,
                    grabbedID: state.grabbedID,
                    grabbedDisplayLane: state.grabbedDisplayLane,
                    sourceGroupID: state.sourceGroupID,
                    carried: state.carriedComments,
                    isAltCopy: state.isAltCopy, dt: dt, dl: dl,
                    insertionRow: state.insertion?.boundaryRow)
            }
            moveDrag = nil
        } else {
            moveDrag = state
        }
    }

    /// Refreshes the edge cursor during a drag: the hover no longer produces an event once the
    /// button is down, so it is here that the arrows go out when a stop is reached. `room` = the
    /// travel still possible (left, right), in seconds.
    func setEdgeCursor(open: Bool, room: (left: Double, right: Double)) {
        let eps = max(0.001, 0.5 / max(pixelsPerSecond, EditViewModel.minPixelsPerSecond))
        TimelineCursorKeeper.set(TimelineCursors.edge(open: open,
                                                      canLeft: room.left > eps,
                                                      canRight: room.right > eps))
    }

    // MARK: - Slip (⌥ on the upper band: a time selection OR a block's upper half)

    /// The clips an ⌥ plus a drag would SLIP from `point` — empty if the gesture would do
    /// something else there. A single definition for the CURSOR and for the GESTURE, the same
    /// principle as `ClipEditZone.resolve`: the ↔ never shows where the drag would not slip, and
    /// that is what makes the mode readable before engaging the hand.
    /// `zone` / `item`: the editing zone resolved under the point and the block carrying it (both
    /// nil on the bare canvas).
    func slipGrab(at point: CGPoint, zone: ClipEditZone?, item: SoundObject?) -> [SoundObject] {
        // The WINDOW is grabbed on the bare canvas or on a block's upper band; the lower half
        // belongs to the object, where ⌥ copies.
        guard zone == nil || zone == .timeSelect else { return [] }
        let dl = max(0, Int((point.y - rulerHeight) / laneStep))
        let t  = max(0, point.x / pixelsPerSecond)
        // A time selection under the point: THAT is the window — the slip covers everything it
        // covers, over all its lanes.
        if let sel = viewModel.timeSelection, sel.lanes.contains(dl),
           t >= sel.timeRange.lowerBound, t <= sel.timeRange.upperBound {
            return viewModel.slippableClips(inLanes: sel.lanes,
                                            from: sel.timeRange.lowerBound,
                                            to: sel.timeRange.upperBound)
        }
        // Outside the range (or with no range at all): it is the GRABBED BLOCK that acts as the window.
        // So slipping needs NO prior selection — an object's upper band is enough, and that is the
        // common case. If the object is part of the object selection, the whole selection slips with
        // it, like trim / fade / resize.
        guard let item else { return [] }
        let ids: Set<UUID> = viewModel.selectedIDs.contains(item.id)
            ? viewModel.selectedIDs : [item.id]
        var seen = Set<UUID>()
        return ids.compactMap { viewModel.find(id: $0) }
            .flatMap { viewModel.slippableClips(in: $0) }
            .filter { seen.insert($0.id).inserted }   // a group AND its child selected
    }

    /// Arms the sliding of the CONTENT inside the window of `clips` (the blocks' bounds unchanged,
    /// only the source offset moves — @see slipGrab for what names them). It returns false if
    /// nothing can be slipped: the caller then resumes its normal course (drawing a new range).
    /// The gesture is taken on the UPPER band: a bare canvas or a block's upper half. ⌥ on an
    /// object's BODY is still a copy of that object — what one grabs decides.
    private func followsScroll(startingAt start: CGPoint) -> Bool {
        switch viewModel.activeTool {
        case .toolVolume, .toolPan, .toolAux, .toolFX: return false
        default: break
        }
        return (!viewModel.soloKeyHeld || soloLetsDragThrough(startingAt: start))
            && !rulerBandContains(start)
            && !markerBandContains(start)
            && markerBandDrag == nil
    }

    /// With 's' held, does this drag get through? Only a CROP / TRIM: a drag already running
    /// (`trimDrag` / `resizeDrag`, which must be allowed to finish and to end), or one that starts
    /// on a block's lower-half side handle (`.trimLeft` / `.resizeRight` — the same carve-up as the
    /// cursor and the gesture, `ClipEditZone.resolve`). Everything else stays ignored, as it always
    /// was in this mode: the range, the move, the fades, the loop bounds, a crossfade, a comment, an
    /// object's marker and an infinite bus's row — a shaky click must not edit while one is
    /// composing what one hears.
    ///
    /// The tests that come before the zone in the gesture (a comment, a marker, a crossfade, the
    /// automation hem, an infinite bus) are asked HERE too, in the gesture's own order: when one
    /// of them would have taken the pixel, the drag that starts is not a crop, and this must say no.
    func soloLetsDragThrough(startingAt start: CGPoint) -> Bool {
        if trimDrag != nil || resizeDrag != nil { return true }
        guard viewModel.activeTool == .toolSelection,
              moveDrag == nil, fadeDrag == nil, timeSelectionDrag == nil, slipDrag == nil,
              loopRangeDrag == nil, crossfadeDrag == nil, commentDrag == nil,
              objectMarkerDrag == nil, infiniteBusDrag == nil,
              start.y > rulerHeight,
              !openPianoRollBandContains(start), !openAutomationBandContains(start),
              automationBezelHit(at: start) == nil,
              commentZone(at: start) == nil, objectMarkerHit(at: start) == nil,
              crossfadeHit(at: start) == nil,
              let (hover, item) = selectionZoneHover(at: start), !item.isInfiniteBus
        else { return false }
        return hover.zone == .trimLeft || hover.zone == .resizeRight
    }

    /// The view has scrolled: if a drag is held, replay it over the content that slid under the
    /// hand (@see CanvasDragScrollFollow).
    func followScrollDuringDrag() {
        guard let last = scrollFollow.last else { return }
        // A drag the system cancelled never says `.ended`: without the button still down, a later
        // scroll would replay a gesture nobody is making any more.
        guard NSEvent.pressedMouseButtons & 1 != 0 else { scrollFollow.last = nil; return }
        let delta = CGSize(width: scrollFollow.offset.x - scrollFollow.lastOffset.x,
                           height: scrollFollow.offset.y - scrollFollow.lastOffset.y)
        guard delta.width != 0 || delta.height != 0 else { return }
        handleCanvasDrag(last.scrolled(by: delta), phase: .changed)
    }

    func beginSlipDrag(clips: [SoundObject]) -> Bool {
        guard !clips.isEmpty else { return false }
        viewModel.pushUndo()
        var anchors: [UUID: (sourceOffset: Double, speedRatio: Double, reversed: Bool)] = [:]
        var minDt = -Double.infinity
        var maxDt =  Double.infinity
        for c in clips {
            let sp = max(c.speedRatio, 0.0001)
            anchors[c.id] = (c.sourceOffset, sp, c.isReversed)
            // Pulling the content to the right consumes what is available BEFORE the left edge,
            // and the other way round — both margins already know how to swap in reverse
            // (@see contentRoomBefore/After).
            maxDt = min(maxDt, c.contentRoomBefore)
            minDt = max(minDt, -c.contentRoomAfter)
        }
        slipDrag = SlipDragState(anchors: anchors, minDt: minDt, maxDt: maxDt)
        return true
    }

    // MARK: - Preview helpers (clips and groups unified)

    /// The vertical travel of an infinite bus being carried, in px — the counterpart of
    /// `previewOffset` for a band (@see InfiniteBusDragState).
    ///
    /// The band itself moves under the hand, exactly as a block does: what one sees IS the thing
    /// one is carrying, at the row where letting go will leave it. It used to stay put while an
    /// empty rectangle was drawn at the target row — a preview one had to read rather than
    /// recognise, and the only gesture of the canvas that worked that way.
    func infiniteBusPreviewDY(for id: UUID) -> Double {
        guard let bd = infiniteBusDrag, !bd.isAltCopy, bd.ids.contains(id) else { return 0 }
        return Double(bd.targetDisplayLane - bd.originDisplayLane) * laneStep
    }

    /// True while the row under the hand will NOT take this bus (@see infiniteBusLanding). A block
    /// has nothing of the sort — an overlap is resolved at the drop — but a full-width band set
    /// down on somebody's matter would cover it whole, so the refusal has to be visible while the
    /// hand can still go elsewhere. It is said ON the band, which is where the eye already is.
    func infiniteBusDragRefused(_ id: UUID) -> Bool {
        guard let bd = infiniteBusDrag, !bd.isAltCopy, bd.ids.contains(id) else { return false }
        return bd.travelled && !bd.accepted
    }

    func previewOffset(for object: SoundObject) -> (dx: Double, dy: Double)? {
        // A finite object carried along with an infinite bus: the same rows, no time (the bus itself is
        // drawn by `infiniteBusPreviewDY`).
        if let bd = infiniteBusDrag, !bd.isAltCopy, bd.ids.contains(object.id), !object.isInfiniteBus {
            return (0, infiniteBusPreviewDY(for: object.id))
        }
        guard let md = moveDrag, md.ids.contains(object.id) else { return nil }
        if md.isAltCopy { return nil }
        // An infinite bus carried along changes rows, never time (@see commitMoveDrop).
        return (object.isInfiniteBus ? 0 : md.dt * pixelsPerSecond, moveDragDY(md))
    }

    /// The vertical travel of the blocks of a move, in pixels. ON a lane: the rows the hand went
    /// through (`dl`). In a GAP (@see LaneInsertion): the grabbed block is centred on the insertion
    /// line — which is where the objects will land — and the others keep their gap to it.
    func moveDragDY(_ md: MoveDragState) -> Double {
        if let ins = md.insertion {
            let laneGap = laneStep - blockHeight
            return Double(ins.boundaryRow - md.grabbedDisplayLane) * laneStep
                - laneGap / 2 - blockHeight / 2
        }
        return Double(md.dl) * laneStep
    }

    /// The preview of the gesture under way, for the layer that draws the marks the objects carry
    /// (@see ObjectMarkersOverlay.Preview). A mark lives in its object's frame: it has to travel
    /// with the block while the hand carries it, and to go in and out of sight while an edge is
    /// pulled over it — otherwise it says the wrong instant for the whole length of the gesture
    /// and only snaps back on release.
    ///
    /// Built off the SAME helpers the blocks are positioned with, deliberately: a second channel
    /// would be one more thing to keep in step. Empty while nothing is being dragged, which is
    /// what keeps the overlay's Canvas from being redrawn for nothing.
    var objectMarkerPreviews: [UUID: ObjectMarkersOverlay.Preview] {
        guard moveDrag != nil || trimDrag != nil || resizeDrag != nil || fadeDrag != nil || infiniteBusDrag != nil
                || crossfadeDrag?.shadow != nil
        else { return [:] }
        var out: [UUID: ObjectMarkersOverlay.Preview] = [:]
        for e in viewModel.laneEntries where !e.item.markers.isEmpty {
            let o = previewOffset(for: e.item)
            let p = ObjectMarkersOverlay.Preview(dx: o?.dx ?? 0, dy: o?.dy ?? 0,
                                                 dLeft: previewTrimDX(for: e.item),
                                                 dRight: previewResizeDX(for: e.item))
            if p != ObjectMarkersOverlay.Preview() { out[e.item.id] = p }
        }
        return out
    }

    /// The travel of the GROUP a comment was laid in, while that group is being carried. Same
    /// defect and same cure as the marks above: the group carries its comments, but the model only
    /// moves them at the release (@see CommentsOverlay.previewOffsets).
    /// A comment laid on the timeline itself has no parent, hence no travel — an object's move
    /// does not take it, by design (@see TimelineComment).
    var commentPreviewOffsets: [UUID: CGSize] {
        var out: [UUID: CGSize] = [:]
        if let bd = infiniteBusDrag {
            guard !bd.isAltCopy else { return out }   // ⌥: the originals stay (@see commentGhosts)
            let size = CGSize(width: 0, height: infiniteBusPreviewDY(for: bd.id))
            for p in viewModel.visibleComments {
                let carried = p.parentID.map { bd.ids.contains($0) } ?? bd.notes.contains(p.id)
                if carried { out[p.id] = size }
            }
            return out
        }
        guard let md = moveDrag else { return out }
        for p in viewModel.visibleComments {
            guard let pid = p.parentID, let g = viewModel.find(id: pid),
                  let o = previewOffset(for: g) else { continue }
            out[p.id] = CGSize(width: o.dx, height: o.dy)
        }
        // The free comments the hand carries along (a mixed selection, a time selection's zone):
        // they travel by the gesture's own (dt, rows), like the objects — except under ⌥.
        if !md.isAltCopy {
            let size = CGSize(width: md.dt * pixelsPerSecond, height: Double(md.dl) * laneStep)
            for n in md.carriedComments { out[n.id] = size }
        }
        return out
    }

    /// The copies a ⌥ gesture is about to lay down, drawn where they would land (the originals stay
    /// where they are). Empty outside such a gesture.
    var commentGhosts: [CommentGhost] {
        if let bd = infiniteBusDrag, bd.isAltCopy, bd.travelled {
            let dy = Double(bd.targetDisplayLane - bd.originDisplayLane) * laneStep
            return viewModel.visibleComments.filter { $0.parentID == nil && bd.notes.contains($0.id) }.map {
                CommentGhost(comment: $0.comment, absStart: $0.absStart, displayLane: $0.displayLane, dx: 0, dy: dy)
            }
        }
        guard let md = moveDrag, md.isAltCopy, !md.carriedComments.isEmpty else { return [] }
        let dx = md.dt * pixelsPerSecond
        let dy = Double(md.dl) * laneStep
        return md.carriedComments.map {
            CommentGhost(comment: $0, absStart: $0.startTime, displayLane: $0.lane, dx: dx, dy: dy)
        }
    }

    /// The starts a move's floor at 0 reads: the objects' and the comments carried with them.
    func carriedStarts(_ state: MoveDragState) -> [UUID: Double] {
        viewModel.timedStarts(state.anchors)
            .merging(state.carriedComments.map { ($0.id, $0.startTime) }) { a, _ in a }
    }

    /// Takes the zone by the hand: the plan comes from the model (@see
    /// EditViewModel.beginTimeSelectionTranslate), the gesture is the move's with a carried range.
    @discardableResult
    func beginZoneTranslate(_ sel: TimeSelection, alt: Bool, grabDisplayLane: Int, grabTime: Double) -> Bool {
        guard let plan = viewModel.beginTimeSelectionTranslate(
            sel, alt: alt, grabDisplayLane: grabDisplayLane, grabTime: grabTime) else { return false }
        var state = MoveDragState(ids: plan.ids, anchors: plan.anchors, grabbedID: plan.grabbedID,
                                  dt: 0, dl: 0, isAltCopy: plan.isAltCopy,
                                  altFragmentObjects: plan.fragments,
                                  timeSelectionAnchor: sel, carriedComments: plan.carried)
        state.heldComment = plan.heldComment
        moveDrag = state
        return true
    }

    /// A comment taken by its body starts the SAME gesture an object does (lot I): a `MoveDragState`.
    /// A comment that is not selected becomes the selection (as an object does); the free comments
    /// selected travel with it, and so do the objects of a mixed selection — those by the object
    /// that starts first, as they always did, while what the hand HOLDS (its two edges for the snap,
    /// its row for the gap between two rows) is the comment it took.
    func beginMoveFromComment(_ commentID: UUID) -> Bool {
        let vm = viewModel
        guard let p = vm.visibleComments.first(where: { $0.id == commentID }) else { return false }
        if !vm.selectedCommentIDs.contains(commentID) { vm.selectAnnotation(.comment(commentID)) }
        let alt = NSEvent.modifierFlags.contains(.option)

        var ids: Set<UUID> = []
        var sgID: UUID? = p.parentID
        var grabbedID = commentID
        var grabbedRow = p.displayLane
        if !vm.selectedIDs.isEmpty,
           let first = vm.laneEntries
                .filter({ vm.effectiveSelectedIDs.contains($0.item.id) })
                .min(by: { $0.absStart < $1.absStart }) {
            // The same set of objects an ordinary grab on `first` would carry.
            sgID = vm.parentGroup(for: first.item.id)?.id
            ids = sgID.map { sg in
                vm.selectedIDs.filter { vm.parentGroup(for: $0)?.id == sg }.union([first.item.id])
            } ?? vm.effectiveSelectedIDs.union([first.item.id])
            grabbedID = first.item.id
            grabbedRow = first.displayLane
        }
        let anchors = Dictionary(uniqueKeysWithValues:
            ids.compactMap { vm.find(id: $0) }.map { ($0.id, (start: $0.startTime, lane: $0.lane)) })
        var carried = vm.selectedFreeCommentsForCopy(copiedObjectIDs: vm.effectiveSelectedIDs.union(ids))
        // The comment in hand is always carried, selected or not.
        if !carried.contains(where: { $0.id == commentID }) {
            var held = p.comment; held.lane = p.displayLane
            carried.append(held)
        }
        viewModel.snapGuide = nil       // the last gesture's line is not this one's
        var state = MoveDragState(ids: ids, anchors: anchors, grabbedID: grabbedID, dt: 0, dl: 0,
                                  isAltCopy: alt, carriedComments: carried,
                                  sourceGroupID: sgID, grabbedDisplayLane: grabbedRow)
        state.heldComment = (start: p.absStart, duration: p.comment.duration,
                             displayLane: p.displayLane)
        moveDrag = state
        return true
    }

    /// The INFINITE buses a ⌥ gesture is about to copy, each with the y of its copy's band: a band has
    /// no window to draw a block from (@see altDragGhosts, which leaves them out).
    var altBusGhosts: [(bus: SoundObject, y: Double, refused: Bool)] {
        let ids: Set<UUID>, dy: Double, refused: Bool
        if let bd = infiniteBusDrag, bd.isAltCopy, bd.travelled {
            (ids, dy, refused) = (bd.ids, Double(bd.targetDisplayLane - bd.originDisplayLane) * laneStep, !bd.accepted)
        } else if let md = moveDrag, md.isAltCopy, md.altFragmentObjects == nil {
            (ids, dy, refused) = (md.ids, moveDragDY(md), false)
        } else { return [] }
        return viewModel.laneEntries.filter { ids.contains($0.item.id) && $0.item.isInfiniteBus }.map {
            ($0.item, rulerHeight + Double($0.displayLane) * laneStep + dy, refused)
        }
    }

    var altDragGhosts: [(object: SoundObject, dx: Double, dy: Double)] {
        if let bd = infiniteBusDrag, bd.isAltCopy, bd.travelled {
            return altGhosts(of: bd.ids, dx: 0, dy: Double(bd.targetDisplayLane - bd.originDisplayLane) * laneStep)
        }
        guard let md = moveDrag, md.isAltCopy else { return [] }
        let dx = md.dt * pixelsPerSecond
        let dragDy = moveDragDY(md)

        if let frags = md.altFragmentObjects {
            // frag.lane is a DISPLAY lane: lane 0 plus a Y carried by dy (as below),
            // otherwise soundBlock would convert the display lane into a display lane again.
            return frags.map { frag in
                var disp = frag
                disp.lane = 0
                if case .group(let children, _) = disp.kind {
                    disp.kind = .group(children: children, isExpanded: false)
                }
                return (disp, dx, Double(frag.lane) * laneStep + dragDy)
            }
        }

        // Each moved object → a simple block (a group = folded), positioned at its current
        // display lane through laneEntries (robust to nesting); all the Y is carried by dy
        // (lane = 0 ⇒ displayLane(for: 0) = 0, consistent between the block and the '+' badge).
        return altGhosts(of: md.ids, dx: dx, dy: dragDy)
    }

    private func altGhosts(of ids: Set<UUID>, dx: Double,
                           dy dragDy: Double) -> [(object: SoundObject, dx: Double, dy: Double)] {
        let entries = viewModel.laneEntries
        return ids.compactMap { id -> (SoundObject, Double, Double)? in
            guard let e = entries.first(where: { $0.item.id == id }), !e.item.isInfiniteBus else { return nil }
            var disp = e.item
            disp.lane = 0
            if case .group(let children, _) = disp.kind {
                disp.kind = .group(children: children, isExpanded: false)
            }
            return (disp, dx, Double(e.displayLane) * laneStep + dragDy)
        }
    }

    /// The object as a CROSSFADE drag is leaving it — its private copy, which the model does not
    /// hold until the release (@see CrossfadeShadow). `nil` when no such gesture runs, or when this
    /// object is not one of the ones it touches. Every preview helper below asks this first: the
    /// copy's window, fades and shapes ARE what the block must draw, through the same
    /// `BlockPreviewGeometry` a trim or a fade pull goes through.
    func crossfadeShadowObject(_ id: UUID) -> SoundObject? {
        crossfadeDrag?.shadow?.objects[id]
    }

    func previewResizeDX(for object: SoundObject) -> Double {
        if let s = crossfadeShadowObject(object.id) {
            return ((s.startTime + s.duration) - (object.startTime + object.duration)) * pixelsPerSecond
        }
        if let rd = resizeDrag, rd.ids.contains(object.id) { return rd.dDur * pixelsPerSecond }
        // A spill: the pair's geometry commands both edges (@see spillPlan). The left object ends
        // where the zone ends; the right one's right edge does not move at all.
        if let sp = spillPlan(for: object.id) {
            guard sp.isLeft else { return 0 }
            return (sp.plan.end - (object.startTime + object.duration)) * pixelsPerSecond
        }
        // A fade out pulled beyond the edge: the block grows live, like a resize.
        if let fd = fadeDrag, fd.side == .out, fd.dEdge != 0, fd.ids.contains(object.id) {
            return fd.dEdge * pixelsPerSecond
        }
        return 0
    }

    /// The LEFT edge's offset during a trim (or a fade pulled beyond the edge), in WHOLE
    /// pixels. The pixel alignment is done HERE, once: the block's position, its width, a clip's
    /// source offset, a group's composite and the out-of-range masks all derive from it, so the
    /// block and its content move together and the content stays anchored in absolute terms — a
    /// trim reveals, it does not move the sound.
    ///
    /// Rounding further down, on the content's side alone (which is what `effectiveSourceOffset`
    /// and `effectiveStartTime` did), left the block at its exact position and the content at
    /// ±0.5 px: the waveform slid inside its block during the gesture then settled back on
    /// release. Very visible when the edge comes up against t = 0, where it stops against the
    /// timeline's origin — the small jump then has nothing moving to be confused with.
    func previewTrimDX(for object: SoundObject) -> Double {
        if let s = crossfadeShadowObject(object.id) {
            return ((s.startTime - object.startTime) * pixelsPerSecond).rounded()
        }
        if let td = trimDrag, td.ids.contains(object.id) {
            return (td.dStart * pixelsPerSecond).rounded()
        }
        // A spill in progress commands both edges of the pair: what the block must draw is the
        // zone's own geometry, not this object's fade growing on its own (@see spillPlan).
        if let sp = spillPlan(for: object.id) {
            return sp.isLeft ? 0 : ((sp.plan.start - object.startTime) * pixelsPerSecond).rounded()
        }
        // A fade in pulled beyond the edge: the start of the sound is revealed live, like a trim.
        if let fd = fadeDrag, fd.side == .in, fd.dEdge != 0, fd.ids.contains(object.id) {
            return (fd.dEdge * pixelsPerSecond).rounded()
        }
        return 0
    }

    /// The notes a MIDI TAKE of a recording through a loop must draw while an edge is being pulled: the window it
    /// is going to look through, resolved for the edges as they are NOW (@see `EditViewModel.previewMidiWindowNotes`).
    /// nil — draw `object.midiNotes` as usual — when no edge moves or the clip is a classic one. The notes come
    /// rebased on the new start, so the caller draws them with NO offset (a classic clip's `-trimDX`).
    func previewMidiNotes(for object: SoundObject) -> [MidiNote]? {
        guard object.isMIDI, object.midiSequence != nil else { return nil }
        let dLeft = previewTrimDX(for: object), dRight = previewResizeDX(for: object)
        guard dLeft != 0 || dRight != 0 else { return nil }
        return viewModel.previewMidiWindowNotes(of: object, startShiftSeconds: dLeft / pixelsPerSecond,
                                                duration: object.duration + (dRight - dLeft) / pixelsPerSecond)
    }

    func previewFadeIn(for object: SoundObject) -> Double? {
        if let s = crossfadeShadowObject(object.id) { return s.fadeIn }
        if let sp = spillPlan(for: object.id) { return sp.isLeft ? nil : sp.plan.width }
        if let w = reshapedCrossfadeFade(for: object.id, side: .in) { return w }
        guard let fd = fadeDrag, fd.ids.contains(object.id), fd.side == .in else { return nil }
        return fd.finalFade
    }

    func previewFadeOut(for object: SoundObject) -> Double? {
        if let s = crossfadeShadowObject(object.id) { return s.fadeOut }
        if let sp = spillPlan(for: object.id) { return sp.isLeft ? sp.plan.width : nil }
        if let w = reshapedCrossfadeFade(for: object.id, side: .out) { return w }
        guard let fd = fadeDrag, fd.ids.contains(object.id), fd.side == .out else { return nil }
        return fd.finalFade
    }

    /// The SHAPE under way, so the block draws what one is about to get — including the return to
    /// straight when the hand comes back inside the row.
    func previewFadeCurveIn(for object: SoundObject) -> FadeCurve? {
        if let s = crossfadeShadowObject(object.id) { return s.fadeInCurve }
        if let sp = spillPlan(for: object.id) { return sp.isLeft ? nil : spillCurve(isLeft: false) }
        guard let fd = fadeDrag, fd.ids.contains(object.id), fd.side == .in else { return nil }
        return fd.curve(for: object.id)
    }

    func previewFadeCurveOut(for object: SoundObject) -> FadeCurve? {
        if let s = crossfadeShadowObject(object.id) { return s.fadeOutCurve }
        if let sp = spillPlan(for: object.id) { return sp.isLeft ? spillCurve(isLeft: true) : nil }
        guard let fd = fadeDrag, fd.ids.contains(object.id), fd.side == .out else { return nil }
        return fd.curve(for: object.id)
    }

    /// The loop's IN/OUT bounds in preview while a marker is dragged (in seconds LOCAL to the
    /// block, @see SoundObject.loopMarkerLocalRange) — otherwise the bounds as they are set.
    /// `nil` if the object does not loop. @see [[loop-item-plan]]
    func previewLoopRange(for object: SoundObject) -> (start: Double, end: Double)? {
        if let ld = loopRangeDrag, ld.id == object.id { return (ld.storedStart, ld.storedEnd) }
        return object.loopMarkerLocalRange
    }

    /// The shift between the bounds stored and the ones SHOWN while a marker of `object` is dragged
    /// (@see LoopRangeDragState.shift) — `nil` otherwise, the geometry then derives it from the bounds.
    func previewLoopShift(for object: SoundObject) -> Double? {
        guard let ld = loopRangeDrag, ld.id == object.id else { return nil }
        return ld.shift
    }

    /// Frozen with the shift: whether the markers were pinned onto the block's edges.
    func previewLoopPinned(for object: SoundObject) -> Bool? {
        guard let ld = loopRangeDrag, ld.id == object.id else { return nil }
        return ld.pinned
    }

    /// The markers' positions as shown (seconds local to the block): the dragged ones, else the first
    /// cycle that starts at or after the left edge (@see SoundObject.loopMarkerDisplay). For the
    /// markers ONLY — the waveform folds on `previewLoopRange`.
    func previewLoopMarkerRange(for object: SoundObject) -> (start: Double, end: Double)? {
        if let ld = loopRangeDrag, ld.id == object.id {
            return LoopRetrim.markerPositions(start: ld.storedStart, end: ld.storedEnd,
                                              frame: .init(shift: ld.shift, pinned: ld.pinned),
                                              duration: object.duration)
        }
        return object.loopMarkerDisplay
    }

    /// True while a gesture is under way that PREVIEWS something on the blocks (a move that is not
    /// a ⌥ copy — whose originals do not budge —, a resize, a trim, a fade, a loop bound): the one
    /// test the partition makes before asking any block for its geometry. Nothing under way = no
    /// block is asked, which is what keeps a scroll's frame free of it.
    var hasPreviewGesture: Bool {
        if let md = moveDrag, !md.isAltCopy { return true }
        if let bd = infiniteBusDrag, !bd.isAltCopy, bd.ids.count > 1 { return true }
        // A crossfade drag previews its objects from the gesture's copies, once it has asked for
        // something (before that nothing differs from the model).
        if crossfadeDrag?.shadow != nil { return true }
        return resizeDrag != nil || trimDrag != nil || fadeDrag != nil || loopRangeDrag != nil
    }

    /// The geometry the batched Canvas draws `object` with while a gesture is previewing it — the
    /// SAME `BlockPreviewGeometry` the rich views build from the SAME helpers above, so the two
    /// regimes cannot disagree. `nil` when nothing is under way on this block (the Canvas then
    /// draws its stored values). A reading of the gesture, never a write: no model change, no undo.
    func blockPreviewGeometry(for object: SoundObject) -> BlockPreviewGeometry? {
        let geo = BlockPreviewGeometry(
            object: object, pixelsPerSecond: pixelsPerSecond,
            previewOffset: previewOffset(for: object),
            resizeDX: previewResizeDX(for: object), trimDX: previewTrimDX(for: object),
            previewFadeIn: previewFadeIn(for: object), previewFadeOut: previewFadeOut(for: object),
            previewFadeInCurve: previewFadeCurveIn(for: object),
            previewFadeOutCurve: previewFadeCurveOut(for: object),
            previewLoopRange: previewLoopRange(for: object),
            previewLoopShift: previewLoopShift(for: object),
            previewLoopPinned: previewLoopPinned(for: object))
        // The loop bounds do not count in `isNeutral` (they move nothing): the block whose bound is
        // being dragged is previewed all the same.
        return (!geo.isNeutral || loopRangeDrag?.id == object.id) ? geo : nil
    }

    // MARK: - Cut drag (a directed cut)

    /// The dead travel, in pixels, before a fade pulled outwards starts moving the sound's edge:
    /// without it, one could no longer set a fade to exactly zero.
    static let fadeEdgeDeadZonePx: Double = 20

    /// The objects to cut under a point, with the cut instant snapped. The 10 px at each end stay
    /// dead (a cut flush with the edge produces nothing useful). In a multiple selection, a click
    /// on a selected object cuts ALL the selected objects the instant crosses.
    func cutTargets(at point: CGPoint) -> (ids: [UUID], time: Double, entry: LaneEntry)? {
        guard point.y > rulerHeight else { return nil }
        guard let entry = viewModel.laneEntries.first(where: { e in
            let bx = e.absStart * pixelsPerSecond
            let bw = max(e.item.duration * pixelsPerSecond, 2)
            let by = rulerHeight + Double(e.displayLane) * laneStep
            return point.x >= bx && point.x <= bx + bw && point.y >= by && point.y <= by + blockHeight
                && e.isUnmasked(atX: point.x, pixelsPerSecond: pixelsPerSecond)
        }) else { return nil }

        let bx = entry.absStart * pixelsPerSecond
        let bw = max(entry.item.duration * pixelsPerSecond, 2)
        guard (point.x - bx) >= 10 && (point.x - bx) <= bw - 10 else { return nil }

        let t = viewModel.snapTime(max(0, point.x / pixelsPerSecond))
        return (viewModel.cutTargetIDs(hit: entry.item.id, atTime: t), t, entry)
    }

    /// Cutting by dragging: the gesture's direction decides which side is kept (right = keep the
    /// left). With no clear direction, it is the click's plain cut.
    func handleCutDrag(_ value: CanvasDrag, phase: DragPhase) {
        if cutDrag == nil {
            guard phase == .changed else { return }
            guard let hit = cutTargets(at: value.startLocation), !hit.ids.isEmpty else { return }
            cutDrag = CutDragState(ids: hit.ids, grabbedID: hit.entry.item.id, cutTime: hit.time)
        }
        guard var state = cutDrag else { return }
        state.dx = Double(value.translation.width)
        state.ripple = NSEvent.modifierFlags.contains(.option)

        if phase == .ended {
            if state.ripple, let keep = state.keep {
                viewModel.rippleCut(ids: state.ids, grabbedID: state.grabbedID,
                                    atTime: state.cutTime, keeping: keep)
            } else {
                viewModel.cut(ids: state.ids, atTime: state.cutTime, keeping: state.keep,
                              windowOnly: true)
            }
            cutDrag = nil
        } else {
            cutDrag = state
        }
    }

    /// The bands a ripple cut would close: the hole read off the GRABBED object, laid over the
    /// lanes the gesture really takes — those of the objects it aims at, and nothing else of the
    /// container (@see `rippleTakenLanes`). One rectangle per run of adjacent lanes, so a lane
    /// left alone between two taken ones is not painted over. Shown INSTEAD of the per-object
    /// portions, which would say nothing of the lanes about to slide.
    var cutDragRippleBands: [CGRect] {
        guard let cd = cutDrag, cd.ripple, let keep = cd.keep,
              let range = viewModel.rippleCutRange(grabbedID: cd.grabbedID,
                                                   atTime: cd.cutTime, keeping: keep)
        else { return [] }
        let lanes = Set(viewModel.laneEntries.filter { cd.ids.contains($0.item.id) }.map(\.displayLane))
        let taken = viewModel.rippleTakenLanes(forLanes: lanes).sorted()
        guard !taken.isEmpty else { return [] }
        let x0 = range.lo * pixelsPerSecond
        let x1 = range.hi * pixelsPerSecond
        var runs: [(first: Int, last: Int)] = []
        for l in taken {
            if let r = runs.last, r.last + 1 == l { runs[runs.count - 1].last = l }
            else { runs.append((l, l)) }
        }
        return runs.map { r in
            CGRect(x: x0, y: rulerHeight + Double(r.first) * laneStep,
                   width: max(1, x1 - x0),
                   height: Double(r.last - r.first) * laneStep + blockHeight)
        }
    }

    /// The portions that would disappear if one released now (a preview of the cut gesture).
    var cutDragDoomedRects: [CGRect] {
        guard let cd = cutDrag, let keep = cd.keep, !cd.ripple else { return [] }
        let cutX = cd.cutTime * pixelsPerSecond
        return cd.ids.compactMap { id -> CGRect? in
            guard let e = viewModel.laneEntries.first(where: { $0.item.id == id }) else { return nil }
            let bx = e.absStart * pixelsPerSecond
            let bw = max(e.item.duration * pixelsPerSecond, 2)
            let by = rulerHeight + Double(e.displayLane) * laneStep
            let x0 = keep == .left ? cutX : bx
            let x1 = keep == .left ? bx + bw : cutX
            guard x1 > x0 else { return nil }
            return CGRect(x: x0, y: by, width: x1 - x0, height: blockHeight)
        }
    }

    // MARK: - Volume drag

    func handleVolumeDrag(_ value: CanvasDrag, phase: DragPhase) {
        if volumeDrag == nil {
            guard phase == .changed else { return }
            let p = value.startLocation
            guard p.y > rulerHeight else { return }

            // Top level: clips AND groups
            var hitItem: SoundObject? = viewModel.items.first { obj in
                let bx = obj.startTime * pixelsPerSecond
                let bw = max(obj.duration * pixelsPerSecond, 2)
                let by = laneY(for: obj.lane)
                return p.x >= bx && p.x <= bx + bw && p.y >= by && p.y <= by + blockHeight
            }
            var hitAbsStart = hitItem?.startTime ?? 0

            // Descendants of expanded groups (clips AND subgroup headers) —
            // unified on laneEntries.
            if hitItem == nil {
                if let e = viewModel.laneEntries.first(where: { e in
                    guard e.depth > 0 else { return false }
                    let bx = e.absStart * pixelsPerSecond
                    let bw = max(e.item.duration * pixelsPerSecond, 2)
                    let by = rulerHeight + Double(e.displayLane) * laneStep
                    return p.x >= bx && p.x <= bx + bw && p.y >= by && p.y <= by + blockHeight
                        && e.isUnmasked(atX: p.x, pixelsPerSecond: pixelsPerSecond)
                }) {
                    hitItem = e.item; hitAbsStart = e.absStart
                }
            }

            guard let item = hitItem else { return }
            let bx = hitAbsStart * pixelsPerSecond
            let bw = max(item.duration * pixelsPerSecond, 2)
            // The drag zone (right of the pad's second divider, to the visible edge) — aligned on the rendering.
            let span = visibleSpan(blockX: bx, blockWidth: bw,
                                   scrollOffsetX: scrollOffsetX, viewportWidth: viewportWidth)
            // An empty MIDI clip has no volume of its own (a host plays it, plan 2.5): no drag zone.
            guard ToolOverlayGeometry.volumeZone(localX: p.x - span.x, spanWidth: span.width,
                                                 muteOnly: GroupInstrumentRule.isEmptyClip(item)) == .drag
            else { return }

            // The same logic as the volume scroll: we act on the whole selection
            // (top-level clips AND children of groups), not only on the clip grabbed.
            if !viewModel.selectedIDs.contains(item.id) {
                viewModel.select(item.id, additive: false)
            }
            let ids = viewModel.selectedIDs
            let anchors = Dictionary(uniqueKeysWithValues:
                ids.compactMap { viewModel.find(id: $0) }.map { ($0.id, $0.volume) }
            )
            // GRABBING already names the 'future automation' row, before the first dB
            // travelled (@see recordToolTouch).
            recordToolTouch(.volume)
            // The undo is pushed BEFORE the first change (like moving / trimming): pushed at the end,
            // the snapshot captured the state ALREADY changed, and the first ⌘Z gave nothing back — the
            // next one then went back to the action before (a deleted object came back at the same time
            // as the volume). Removed on release if nothing moved.
            viewModel.pushUndo()
            volumeDrag = VolumeDragState(ids: ids, anchors: anchors, grabbedID: item.id,
                                         fine: FineAdjustTracker(fine: NSEvent.modifierFlags.contains(.shift)))
        }

        guard let state = volumeDrag else { return }
        // 10 px = 1 dB bare; ⇧ = a tenth of that, re-anchored when it flips (no jump).
        let fine = NSEvent.modifierFlags.contains(.shift)
        let dDB = Float(state.fine.effective(Double(-value.translation.height), fine: fine) / 10.0)
        // One batch per frame: K `updateVolume` = K writes of `items` = K lane-entry rebuilds otherwise.
        viewModel.batchItemsMutation {
            for (id, anchorDB) in state.anchors {
                // Bare: whole dB of travel (the habit); ⇧: the tenths the model now keeps.
                let travel = fine ? dDB : dDB.rounded()
                let newDB = (anchorDB + travel).clamped(to: -96 ... min(40, anchorDB + 12))
                viewModel.updateVolume(id: id, volume: newDB)
            }
        }
        if phase == .ended {
            let unchanged = state.anchors.allSatisfy { viewModel.find(id: $0.key)?.volume == $0.value }
            if unchanged { _ = viewModel.undoStack.popLast() }
            volumeDrag = nil
        }
    }

    // MARK: - Pan drag

    func handlePanDrag(_ value: CanvasDrag, phase: DragPhase) {
        if panDrag == nil {
            guard phase == .changed else { return }
            let p = value.startLocation
            guard p.y > rulerHeight else { return }

            // Top level: clips AND groups
            var hitItem: SoundObject? = viewModel.items.first { obj in
                let bx = obj.startTime * pixelsPerSecond
                let bw = max(obj.duration * pixelsPerSecond, 2)
                let by = laneY(for: obj.lane)
                return p.x >= bx && p.x <= bx + bw && p.y >= by && p.y <= by + blockHeight
            }
            var hitAbsStart = hitItem?.startTime ?? 0
            // Descendants of expanded groups (clips AND subgroup headers) —
            // unified on laneEntries.
            if hitItem == nil {
                if let e = viewModel.laneEntries.first(where: { e in
                    guard e.depth > 0 else { return false }
                    let bx = e.absStart * pixelsPerSecond
                    let bw = max(e.item.duration * pixelsPerSecond, 2)
                    let by = rulerHeight + Double(e.displayLane) * laneStep
                    return p.x >= bx && p.x <= bx + bw && p.y >= by && p.y <= by + blockHeight
                        && e.isUnmasked(atX: p.x, pixelsPerSecond: pixelsPerSecond)
                }) {
                    hitItem = e.item; hitAbsStart = e.absStart
                }
            }

            guard let item = hitItem, !GroupInstrumentRule.isEmptyClip(item) else { return }   // no pan on an empty clip (plan 2.5)
            // Pan is independent per clip → the whole selection (children of groups included),
            // like the pan scroll.
            if !viewModel.selectedIDs.contains(item.id) {
                viewModel.select(item.id, additive: false)
            }
            let ids = viewModel.selectedIDs
            let anchors = Dictionary(uniqueKeysWithValues:
                ids.compactMap { viewModel.find(id: $0) }.map { ($0.id, $0.pan) }
            )
            recordToolTouch(.pan)
            // The track's width = the visible panel − the margin (padding.horizontal 10 × 2) — aligned on
            // ToolPanLayer's clamped rendering (@see ToolOverlayGeometry.panDragTrackWidth).
            let bx = hitAbsStart * pixelsPerSecond
            let bw = max(item.duration * pixelsPerSecond, 2)
            let span = visibleSpan(blockX: bx, blockWidth: bw,
                                   scrollOffsetX: scrollOffsetX, viewportWidth: viewportWidth)
            // The undo before the first change (see handleVolumeDrag).
            viewModel.pushUndo()
            panDrag = PanDragState(ids: ids, anchors: anchors, grabbedID: item.id,
                                   trackWidth: ToolOverlayGeometry.panDragTrackWidth(spanWidth: span.width),
                                   fine: FineAdjustTracker(fine: NSEvent.modifierFlags.contains(.shift)))
        }

        guard let state = panDrag else { return }
        // A VERTICAL gesture (up = to the right), like the wheel, the arrows and the inspector:
        // since pan is shown as a knob, it is set everywhere by the same movement. The travel stays
        // set on the block's visible width — a wide block keeps a fine adjustment.
        // ⇧ = fine: a tenth of the travel, re-anchored when it flips, and the tenth detent lifted
        // (the pan then lands on the hundredth, @see EditViewModel+Pan).
        let fine = NSEvent.modifierFlags.contains(.shift)
        let dPan = Float(state.fine.effective(Double(-value.translation.height), fine: fine)
                         / state.trackWidth * 2.0)
        // Through `applyPanDelta` and not a loop of its own: that is where the anchors, the tenth
        // detent and the two-pass propagation live, and a second implementation here is how the
        // tool and the inspector's box came to disagree.
        viewModel.applyPanDelta(dPan, from: state.anchors, fine: fine)
        if phase == .ended {
            let unchanged = state.anchors.allSatisfy { viewModel.find(id: $0.key)?.pan == $0.value }
            if unchanged { _ = viewModel.undoStack.popLast() }
            panDrag = nil
        }
    }

    // MARK: - Send drag

    /// EVERY clip (a leaf or a group, never an aux) under a point, in canvas coordinates, with the
    /// geometry the knob rows are hit-tested against. Top level AND children of expanded groups.
    ///
    /// A LIST and no longer a single answer, because a crossfade zone belongs to TWO objects at
    /// once: on those pixels `first(where:)` handed back whichever of the pair the model happened
    /// to hold first, so the neighbour's knobs were unreachable there. The caller asks each
    /// candidate in turn and keeps the one whose columns really contain the point.
    func sendClipHits(at p: CGPoint) -> [(id: UUID, bx: Double, by: Double, bw: Double)] {
        // ONE walk of `laneEntries`, whose `displayLane` is already resolved. This used to call
        // `laneY(for:)` per top-level item — `displayLane(forBase:)` is an `items.reduce`, so the
        // whole hit-test was O(N²) (2–3 times per mouse move on the Aux tool).
        // Clips AND groups (a group can feed an aux), top level first, then the descendants of
        // expanded groups (clips AND subgroups): the order the callers were always handed.
        var top: [(id: UUID, bx: Double, by: Double, bw: Double)] = []
        var nested: [(id: UUID, bx: Double, by: Double, bw: Double)] = []
        for e in viewModel.laneEntries where e.item.showsSendButtons {
            // An INFINITE bus has no window of its own any more: what it shows is a band set on the
            // visible window, and that band is what the knobs are laid out on (@see
            // InfiniteBusBandGeometry — the display and the links read it too). Its stored
            // start / duration would put phantom knobs on a span nothing is drawn at.
            let bx: Double, bw: Double
            if e.item.isInfiniteBus {
                let band = InfiniteBusBandGeometry.span(scrollX: Double(scrollOffsetX),
                                                        viewportWidth: Double(viewportWidth))
                (bx, bw) = (band.x, band.width)
            } else {
                bx = e.absStart * pixelsPerSecond
                bw = max(e.item.duration * pixelsPerSecond, 2)
            }
            let by = rulerHeight + Double(e.displayLane) * laneStep
            guard p.x >= bx && p.x <= bx + bw && p.y >= by && p.y <= by + blockHeight,
                  e.isUnmasked(atX: p.x, pixelsPerSecond: pixelsPerSecond) else { continue }
            if e.depth == 0 { top.append((e.item.id, bx, by, bw)) }
            else { nested.append((e.item.id, bx, by, bw)) }
        }
        return top + nested
    }

    /// The span of a block's LEFT edge that a crossfade holds, in px — the offset the send columns
    /// set off from. One reading for the display and for the gesture (@see ToolSendLayer), which is
    /// the whole point: the knobs are drawn there and clicked there.
    func sendLeadingInset(for id: UUID) -> Double {
        guard let obj = viewModel.find(id: id) else { return 0 }
        return crossfadeSharedPx(for: obj).leading
    }

    /// The block's visible portion, LOCAL to its left edge, read from the EXACT scroll — what the
    /// send columns set off from (@see sendColumnsLayout). The display reads the same span through
    /// `LiveVisibleSpan`.
    func sendVisibleSpan(blockX: Double, blockWidth: Double) -> (x: Double, width: Double) {
        let s = visibleSpan(blockX: blockX, blockWidth: blockWidth,
                            scrollOffsetX: scrollOffsetX, viewportWidth: viewportWidth)
        return (s.x - blockX, s.width)
    }

    /// The knob column (aux) under a point: it resolves the clip then the column by its width.
    /// The columns start AFTER the crossfade holding the left edge, so the shared span belongs to
    /// neither object's knobs — and the object whose columns are really aimed at is the one that
    /// answers, whichever of an overlapping pair the hit-test met first.
    func sendRowHit(at p: CGPoint) -> (clipID: UUID, auxID: UUID, bx: Double, by: Double, bw: Double)? {
        for hit in sendClipHits(at: p) {
            let rows = viewModel.sendRows(for: hit.id)
            let span = sendVisibleSpan(blockX: hit.bx, blockWidth: hit.bw)
            guard !rows.isEmpty,
                  let idx = sendColumnIndex(localX: p.x - hit.bx, blockWidth: hit.bw,
                                            leadingInset: sendLeadingInset(for: hit.id),
                                            count: rows.count,
                                            visibleX: span.x, visibleWidth: span.width)
            else { continue }
            return (hit.id, rows[idx].auxID, hit.bx, hit.by, hit.bw)
        }
        return nil
    }

    func handleSendDrag(_ value: CanvasDrag, phase: DragPhase) {
        if sendDrag == nil {
            guard phase == .changed else { return }
            guard let hit = sendRowHit(at: value.startLocation) else { return }
            // The clip grabbed joins/forms the selection (like the Vol/Pan drag): the send then
            // applies to the whole selection overlapping that aux.
            if !viewModel.selectedIDs.contains(hit.clipID) {
                viewModel.select(hit.clipID, additive: false)
            }
            // A send under a CURVE is not lowered by hand: the curve is what is heard, and a knob
            // that answered would be changing nothing (@see selectedSendersWithFreeLevel). The one
            // grabbed counts among the rest — grabbing a locked knob starts no gesture at all,
            // rather than silently moving its neighbours.
            guard !viewModel.isAutomated(.send(auxID: hit.auxID), on: hit.clipID) else { return }
            let anchors = Dictionary(uniqueKeysWithValues:
                viewModel.selectedSendersWithFreeLevel(toAux: hit.auxID).map {
                    ($0, viewModel.sendLevel(from: $0, to: hit.auxID))
                })
            // The undo before the first change (see handleVolumeDrag).
            viewModel.pushUndo()
            sendDrag = SendDragState(auxID: hit.auxID, grabbedID: hit.clipID, anchors: anchors,
                                     fine: FineAdjustTracker(fine: NSEvent.modifierFlags.contains(.shift)))
        }
        guard let state = sendDrag else { return }
        // Reasserted on every step: the hover must not put the accent out during the drag.
        viewModel.sendToolFocus = SendFocus(objectID: state.grabbedID, auxID: state.auxID)
        // 10 px ≈ 1 dB, upwards = +; ⇧ = a tenth of that, re-anchored when it flips (@see FineAdjust).
        let fine = NSEvent.modifierFlags.contains(.shift)
        let dDB = Float(state.fine.effective(Double(-value.translation.height), fine: fine) / 10.0)
        // The whole dB, always: the hand's door (@see setSendLevelFromHand). The anchor plus the
        // TOTAL travel, never a compounded delta — that is what lets the result be rounded.
        for (id, anchor) in state.anchors {
            viewModel.setSendLevelFromHand(from: id, to: state.auxID, levelDb: anchor + dDB, fine: fine)
        }
        if phase == .ended {
            let unchanged = state.anchors.allSatisfy {
                viewModel.sendLevel(from: $0.key, to: state.auxID) == $0.value
            }
            if unchanged { _ = viewModel.undoStack.popLast() }
            sendDrag = nil
        }
    }
}


// MARK: - The band's drag, and the comments'

extension TimelineView {

    /// Moving a mark of the band — in time, or to another row, one axis at a time
    /// (@see MarkerBandDragState for why the lock) — and CROPPING a region by either of its ends.
    ///
    /// Everything is applied LIVE to the model, with ONE undo pushed at the first movement that
    /// changes something. No preview state: a marker is a hairline and a row is 17 px, so there is
    /// nothing here worth the second geometry a preview would mean keeping in step.
    func handleMarkerBandDrag(_ value: CanvasDrag, phase: DragPhase) {
        if markerBandDrag == nil {
            guard phase == .changed, pixelsPerSecond > 0,
                  let z = markerBandZone(at: value.startLocation),
                  let m = viewModel.markerLane(id: z.lane)?.markers.first(where: { $0.id == z.marker })
            else { return }
            // Grabbing selects, as it does on a block: one sees what the hand has. A mark that is
            // already one of SEVERAL selected marks of the band keeps the selection instead, and
            // takes the others along: that is how a group is moved.
            let members: [MarkerBandDragState.GroupMember] = viewModel.selectedAnnotations.compactMap { sel in
                guard case .laneMarker(let l, let mid) = sel,
                      let mk = viewModel.markerLane(id: l)?.markers.first(where: { $0.id == mid })
                else { return nil }
                return .init(laneID: l, markerID: mid, originTime: mk.time)
            }
            let grabbedAGroup = members.count > 1 && members.contains { $0.markerID == z.marker }
            if !grabbedAGroup {
                viewModel.selectAnnotation(.laneMarker(lane: z.lane, marker: z.marker))
            }
            // Whatever the last gesture left behind: the guide belongs to the gesture running, and
            // a stale line would show the moment `dragActive` turned true again.
            viewModel.snapGuide = nil
            var fresh = MarkerBandDragState(markerID: z.marker, originLaneID: z.lane,
                                            laneID: z.lane, originTime: m.time,
                                            originDuration: m.duration, part: z.part)
            if grabbedAGroup { fresh.group = members }
            markerBandDrag = fresh
        }
        guard var st = markerBandDrag else { return }
        defer {
            markerBandDrag = phase == .ended ? nil : st
            if phase == .ended { viewModel.snapGuide = nil }
        }

        // The axis, decided once and for the whole gesture. Under the threshold nothing has been
        // said yet, and nothing moves: a click that trembles is still a click. A CROP has no
        // choice to make — an edge travels in time and nowhere else.
        if st.axis == nil {
            if !st.group.isEmpty {
                // A group has only the time axis, but it still waits for the hand to mean it.
                guard max(abs(value.translation.width), abs(value.translation.height)) >= 4 else { return }
                st.axis = .time
            } else if st.part != .move { st.axis = .time }
            else {
                let dx = abs(value.translation.width), dy = abs(value.translation.height)
                guard max(dx, dy) >= 4 else { return }
                st.axis = dx >= dy ? .time : .lane
            }
        }

        // The mark is left OUT of its own targets. The model is written on every frame, so it
        // stands where the hand last put it: kept in the list it would be its own magnet, within
        // the tolerance and therefore winning every time (@see EditViewModel.snapTargets).
        let mine: Set<UUID> = [st.markerID]
        let dt = value.translation.width / pixelsPerSecond

        // A GROUP: every selected mark of the band moves by the SAME amount, the grabbed one
        // leading — it is the one that snaps, and the others keep their distance from it. All of
        // them are left out of the snap's targets (they are written on every frame, so each would
        // be a magnet for the others), and the travel is walled at the earliest of them reaching
        // zero: a mark pushed under 0 would be clamped alone and the set would change shape.
        if !st.group.isEmpty {
            let ids = Set(st.group.map(\.markerID))
            let floor = st.originTime - (st.group.map(\.originTime).min() ?? st.originTime)
            let t = max(viewModel.snapTime(max(floor, st.originTime + dt), excluding: ids), floor)
            viewModel.pinSnapGuide(to: t)   // the wall at zero is a wall (@see pinSnapGuide)
            if !st.didPushUndo { viewModel.pushUndo(); st.didPushUndo = true }
            for g in st.group {
                viewModel.moveMarker(laneID: g.laneID, markerID: g.markerID,
                                     to: g.originTime + (t - st.originTime), pushesUndo: false)
            }
            return
        }

        switch st.axis {
        case .time where st.part != .move:
            // Cropping. The OTHER end is the anchor, exactly as on a clip and on a comment: pulling
            // the left one moves the start and shortens by as much, pulling the right one only
            // changes the length.
            let originEnd = st.originTime + st.originDuration
            let minD = Marker.minRegionDuration
            if !st.didPushUndo { viewModel.pushUndo(); st.didPushUndo = true }
            if st.part == .resizeLeft {
                let t = min(viewModel.snapTime(max(0, st.originTime + dt), excluding: mine),
                            originEnd - minD)
                viewModel.pinSnapGuide(to: t)   // the minimum length is a wall (@see pinSnapGuide)
                viewModel.moveMarker(laneID: st.laneID, markerID: st.markerID, to: t,
                                     duration: originEnd - t, pushesUndo: false)
            } else {
                let t = max(viewModel.snapTime(max(0, originEnd + dt), excluding: mine),
                            st.originTime + minD)
                viewModel.pinSnapGuide(to: t)
                viewModel.moveMarker(laneID: st.laneID, markerID: st.markerID, to: st.originTime,
                                     duration: t - st.originTime, pushesUndo: false)
            }

        case .time:
            // The snap is the timeline's own: the grid when it is armed, nothing when it is not —
            // a mark is placed against the music, and the music's grid is already defined.
            let t = viewModel.snapTime(max(0, st.originTime + dt), excluding: mine)
            if !st.didPushUndo { viewModel.pushUndo(); st.didPushUndo = true }
            viewModel.moveMarker(laneID: st.laneID, markerID: st.markerID, to: t, pushesUndo: false)

        case .lane:
            let lanes = viewModel.visibleMarkerLanes
            guard !lanes.isEmpty else { return }
            // Clamped rather than wrapped: dragging past the last row leaves the mark on the last
            // row. The band is a stack of rows, not a carousel.
            let top = Double(scrollOffsetY) + MarkerBandGeometry.rulerCoreHeight
            let row = Int((Double(value.location.y) - top) / MarkerBandGeometry.rowHeight)
                .clamped(to: 0...(lanes.count - 1))
            let target = lanes[row].id
            guard target != st.laneID else { return }
            if !st.didPushUndo { viewModel.pushUndo(); st.didPushUndo = true }
            viewModel.moveMarkerToLane(from: st.laneID, markerID: st.markerID, to: target,
                                       pushesUndo: false)
            st.laneID = target

        case nil:
            break
        }
    }

    /// Moving a marker carried by an object. Live, one undo for the gesture — the same shape as
    /// the band's drag above, minus the vertical (@see ObjectMarkerDragState).
    ///
    /// It is CLAMPED to the object's window, which the model itself is not: a mark dragged past an
    /// edge would be pushed behind it, where it is deliberately neither drawn nor clickable, and a
    /// mark that vanishes under the hand moving it has no way back but ⌘Z. It stops at the edge
    /// instead; a trim is what puts a mark behind one.
    func handleObjectMarkerDrag(_ value: CanvasDrag, phase: DragPhase) {
        if objectMarkerDrag == nil {
            guard phase == .changed, pixelsPerSecond > 0,
                  case .objectMarker(let oid, let mid)? = objectMarkerHit(at: value.startLocation),
                  let m = viewModel.find(id: oid)?.markers.first(where: { $0.id == mid })
            else { return }
            // Grabbing selects, as it does on a block and on a mark of the band: one sees what the
            // hand has, and ⌫ then means this mark.
            viewModel.selectAnnotation(.objectMarker(object: oid, marker: mid))
            viewModel.snapGuide = nil     // the last gesture's line is not this one's
            objectMarkerDrag = ObjectMarkerDragState(
                objectID: oid, markerID: mid, originTime: m.time,
                objectOrigin: viewModel.absoluteStart(of: oid) ?? 0)
        }
        guard var st = objectMarkerDrag else { return }
        defer {
            objectMarkerDrag = phase == .ended ? nil : st
            if phase == .ended { viewModel.snapGuide = nil }
        }

        // The snap is the timeline's own, asked in EDIT time — a mark is placed against the
        // material around it, which is where the grid and the other marks are. And it is left out
        // of its OWN targets: the model is written on every frame, so it stands where the hand
        // last put it and would be its own magnet (@see EditViewModel.snapTargets).
        let dt = Double(value.translation.width) / pixelsPerSecond
        let t  = viewModel.snapTime(max(0, st.objectOrigin + st.originTime + dt),
                                    excluding: [st.markerID])
        let window = viewModel.find(id: st.objectID)?.markerWindow ?? 0...0
        let rel = (t - st.objectOrigin).clamped(to: window)
        // Clamped to the object's window: past an edge the mark stops, so the line stops too
        // (@see pinSnapGuide).
        viewModel.pinSnapGuide(to: st.objectOrigin + rel)
        if !st.didPushUndo { viewModel.pushUndo(); st.didPushUndo = true }
        viewModel.moveObjectMarker(objectID: st.objectID, markerID: st.markerID,
                                   toRelativeTime: rel, pushesUndo: false)
    }

    /// The cursor of a comment's edge: an OBJECT's edge cursor (the `[` / `]` bracket and the arrows
    /// of where it can still go), not the system ↔ it used to wear — one vocabulary for every edge,
    /// and an image of another size than the open hand of the body, which the screen would
    /// otherwise not redraw (@see TimelineCursors.button). The room is the crop's own (@see
    /// CommentCrop.limits), over the comments the edge would take: every selected one when it is
    /// one of several, itself otherwise — the drag's rule.
    func commentEdgeCursor(id: UUID, part: CommentDragState.Part) -> NSCursor {
        let ids = viewModel.selectedCommentIDs.contains(id) && viewModel.selectedCommentIDs.count > 1
            ? viewModel.selectedCommentIDs : [id]
        let boxes = viewModel.commentCropAnchors(ids).map(\.box)
        let left = part == .resizeLeft
        let lim = CommentCrop.limits(boxes, edge: left ? .start : .end)
        let eps = max(0.001, 0.5 / max(pixelsPerSecond, EditViewModel.minPixelsPerSecond))
        return TimelineCursors.edge(open: left, canLeft: -lim.lo > eps, canRight: lim.hi > eps)
    }

    /// The part of a comment a point lands on: its body, one of its two ends, or nil for its upper
    /// half, which is TIME. An object's own carve-up (@see ClipEditZone.resolve), read as an object
    /// with no fades: the same handles, the same 50 % line, hence the same gestures.
    func commentZone(at point: CGPoint) -> (id: UUID, part: CommentDragState.Part?)? {
        guard pixelsPerSecond > 0 else { return nil }
        for p in viewModel.visibleComments.reversed() {  // the last laid is the one on top
            let x0 = p.absStart * pixelsPerSecond
            let x1 = p.absEnd * pixelsPerSecond
            // Resolved, never raw: a comment's frame may be a group's band (@see commentHit).
            let y0 = rulerHeight + Double(p.displayLane) * laneStep
            guard point.x >= x0, point.x <= x1, point.y >= y0, point.y <= y0 + blockHeight,
                  p.isUnmasked(atX: point.x, pixelsPerSecond: pixelsPerSecond)
            else { continue }
            let w = max(x1 - x0, 2)
            switch ClipEditZone.resolve(localX: point.x - x0, localY: point.y - y0,
                                        blockWidth: w, blockHeight: blockHeight,
                                        handleW: handleWidth(blockWidth: w),
                                        fadeInPx: 0, fadeOutPx: 0, hasFades: false) {
            case .trimLeft:    return (p.id, .resizeLeft)
            case .resizeRight: return (p.id, .resizeRight)
            case .timeSelect:  return (p.id, nil)
            default:           return (p.id, .move)
            }
        }
        return nil
    }

    /// The infinite bus whose BAND a point falls on, or nil. A bus has no start and no end: its
    /// surface is the whole width of its row, exactly as the click and the drag read it.
    func infiniteBusBandHit(at p: CGPoint) -> SoundObject? {
        guard p.x >= 0, p.x <= contentWidth else { return nil }
        return viewModel.laneEntries.first { e in
            guard e.item.isInfiniteBus else { return false }
            let by = rulerHeight + Double(e.displayLane) * laneStep
            return p.y >= by && p.y <= by + blockHeight
        }?.item
    }

    /// Carrying an infinite bus onto another row (@see InfiniteBusDragState).
    ///
    /// Nothing is applied until the hand lets go, unlike the band's marks: a row change here can
    /// SWAP two buses, and a swap replayed on every frame would have the pair flickering past each
    /// other all the way down the timeline. So the gesture previews and the drop commits — one
    /// undo point, pushed only for a move that really happens.
    func handleInfiniteBusDrag(_ value: CanvasDrag, phase: DragPhase) {
        guard var state = infiniteBusDrag else { return }
        let dl = Int((Double(value.translation.height) / laneStep).rounded())
        let travel = viewModel.infiniteBlockTravel(grabbed: state.id, ids: state.ids, dl: dl)
        state.targetDisplayLane = state.originDisplayLane + travel.display
        state.baseTravel = travel.base
        setInfiniteBusCopy(&state, NSEvent.modifierFlags.contains(.option))

        guard phase == .ended else { infiniteBusDrag = state; return }
        infiniteBusDrag = nil
        guard state.travelled, state.accepted else { return }
        viewModel.pushUndo()
        let done = state.isAltCopy
            ? viewModel.copyInfiniteBlock(ids: state.ids, by: travel.base, notes: state.notes)
            : viewModel.moveInfiniteBlock(ids: state.ids, by: travel.base, notes: state.notes)
        // Refused after all (the model is the authority, not the preview): the point just pushed
        // would be an undo that undoes nothing.
        if !done { _ = viewModel.undoStack.popLast() }
    }

    /// Move or ⌥ copy, and whether the row under the hand takes it: the two do not refuse the same rows.
    func setInfiniteBusCopy(_ state: inout InfiniteBusDragState, _ copying: Bool) {
        state.isAltCopy = copying
        state.accepted = copying
            ? viewModel.canCopyInfiniteBlock(ids: state.ids, by: state.baseTravel)
            : viewModel.infiniteBlockLanding(ids: state.ids, by: state.baseTravel) != nil
    }

    /// A comment taken by hand: its BODY starts the object's own move gesture (`beginMoveFromComment`
    /// — one gesture for everything that travels, lot I), its two ENDS crop it. The crop writes the
    /// model on every frame, one undo for the gesture — the same shape as the band's drag.
    func handleCommentDrag(_ value: CanvasDrag, phase: DragPhase) {
        if commentDrag == nil {
            guard phase == .changed, pixelsPerSecond > 0,
                  let z = commentZone(at: value.startLocation), let part = z.part,
                  let p = viewModel.visibleComments.first(where: { $0.id == z.id })
            else { return }
            if part == .move {
                // A comment grabbed inside a zone that STARTS in it is part of what the zone
                // carries: the zone is taken, as an object's body inside it would take it (the
                // comment's body is an object's body — lot I). The ends stay crop handles.
                let clickTime = max(0, value.startLocation.x / pixelsPerSecond)
                if let sel = viewModel.timeSelection, sel.lanes.contains(p.displayLane),
                   clickTime >= sel.timeRange.lowerBound, clickTime <= sel.timeRange.upperBound,
                   p.absStart >= sel.timeRange.lowerBound, p.absStart < sel.timeRange.upperBound {
                    if hypot(value.translation.width, value.translation.height) < 5 { return }
                    if beginZoneTranslate(sel, alt: NSEvent.modifierFlags.contains(.option),
                                          grabDisplayLane: p.displayLane, grabTime: clickTime) {
                        handleCanvasDrag(value, phase: phase)
                    }
                    return
                }
                if beginMoveFromComment(p.id) { handleCanvasDrag(value, phase: phase) }
                return
            }
            // An edge held on one of SEVERAL selected comments crops them all; held on another one, it
            // takes the selection (as an object's handle does).
            if !(viewModel.selectedCommentIDs.contains(p.id) && viewModel.selectedCommentIDs.count > 1) {
                viewModel.selectAnnotation(.comment(p.id))
            }
            viewModel.snapGuide = nil       // the last gesture's line is not this one's
            commentDrag = CommentDragState(id: p.id, part: part, originStart: p.absStart,
                                           originDuration: p.comment.duration,
                                           originLane: p.comment.lane,
                                           group: viewModel.commentCropAnchors(viewModel.selectedCommentIDs),
                                           parent: p.parentID)
        }
        guard var st = commentDrag, st.part != .move else { commentDrag = nil; return }
        defer {
            commentDrag = phase == .ended ? nil : st
            if phase == .ended {
                viewModel.snapGuide = nil
                // Released over a neighbour: the cropped ones win, the other is cut back (one undo, the
                // gesture's — @see resolveCommentOverlaps).
                if st.didPushUndo {
                    let ids = st.group.contains(where: { $0.id == st.id }) && st.group.count > 1
                        ? st.group.map(\.id) : [st.id]
                    viewModel.resolveCommentOverlaps(ids)
                }
            }
        }

        let dt = Double(value.translation.width) / pixelsPerSecond
        let originEnd = st.originStart + st.originDuration
        let minD = CommentDragState.minDuration
        // The comments are not targets of their own crop: the model holds them where the hand last put them.
        let me = Set(st.group.map(\.id)).union([st.id])
        // The comments cropped together: the held one alone, or every selected one (same delta for all).
        let anchors = st.group.contains { $0.id == st.id } ? st.group
            : [EditViewModel.CommentCropAnchor(id: st.id, start: st.originStart, duration: st.originDuration)]

        let edge: CommentCrop.Edge
        var wanted: Double
        switch st.part {
        case .move:
            return
        case .resizeLeft:
            // The right edge is the anchor: cropping from the left moves the start AND shortens by
            // as much, exactly like a clip's left handle.
            edge = .start
            wanted = min(viewModel.snapTime(max(0, st.originStart + dt), excluding: me), originEnd - minD)
                - st.originStart
        case .resizeRight:
            edge = .end
            wanted = viewModel.snapTime(max(0, originEnd + dt), excluding: me) - originEnd
        }
        // The same delta for all, held back by the tightest: the held edge's real place pins the guide
        // (the minimum width is a wall — @see pinSnapGuide).
        let applied = CommentCrop.clamped(wanted, anchors.map(\.box), edge: edge)
        viewModel.pinSnapGuide(to: edge == .start ? st.originStart + applied : originEnd + applied)
        // The object's edge cursor, kept live: its arrows go out at the stops (0, the minimum length).
        let lim = CommentCrop.limits(anchors.map(\.box), edge: edge)
        setEdgeCursor(open: edge == .start, room: (applied - lim.lo, lim.hi - applied))

        if !st.didPushUndo { viewModel.pushUndo(); st.didPushUndo = true }
        viewModel.cropComments(anchors, edge: edge, dt: applied, pushesUndo: false)
    }
}
