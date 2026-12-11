import Foundation

// MARK: - What a right click on the LANES means — the part with no view and no model behind it
//
// The right click is decided by four facts and nothing else: whether the point lies INSIDE the
// time selection, whether a time selection exists at all, which half of the block it landed on
// (the upper half is TIME, the lower half is the OBJECT — the 50 % line the left click already
// uses, @see TimelineView.handleCanvasTap) and whether that object is already part of the
// selection. From them follow which menu is built, whether the click selects the object first, and
// which of the two annotation items it offers.
//
// It lives here so that `tools/test_context_menu_plan.swift` can compile and assert it alone, the
// way `CrossfadeGrab` / `CutSelection` are: the monitor that builds the menu is AppKit and cannot
// be driven headless, but WHAT IT DECIDES can.
//
//   • INSIDE the time selection, ON the UPPER half (time) of an object's block: the two annotation
//     items and nothing else — 'Create an object marker' (in the object, at the instant aimed at)
//     and 'Create a comment' (over the range). That zone is left exactly as it has always been.
//     The click selects nothing.
//   • INSIDE the time selection, ON the LOWER half (body) of an object's block: the OBJECT's own
//     menu, applied to the ZONE — every entry the lower half offers (group, consolidate,
//     deconsolidate, colour, scripts, FX link…) acts on the part of the objects inside the range
//     and on nothing else (@see ObjectActionScope.zone). No marker and no comment: the object's
//     menu has none. The click selects nothing — the range is what the hand is pointing at; the
//     objects are isolated by the action itself.
//   • INSIDE the time selection, on NO object: the menu the range has always had, untouched, and
//     the click selects nothing — the range is what was aimed at.
//   • Upper half of a block, outside any range: time. A marker laid inside the object at that
//     instant — and no comment (a comment is about a range, and there is none under the hand).
//     Nothing is selected and the cursor does not move: the left click on that half lays the caret,
//     this one touches nothing.
//   • Lower half: the object. The click selects it first, as the left click does (range cleared,
//     cursor moved) — unless it is already selected, in which case NOTHING changes: that is what
//     keeps a multiple selection alive for 'Consolidate N linked' and the FX link.
//   • No object under the hand (an empty lane): a time selection ANYWHERE gives the range's menu,
//     inside it or not — nothing about the range has changed for a click that lands on no object.
//     With no time selection but OBJECTS selected (clips that are not consolidated instances): the
//     'Group the selection' menu, as it always was, and nothing else — the click selects nothing.
//     With neither: no menu, the event goes on to the views.

enum ContextMenuPlan {

    /// Which half of a block the click landed on.
    enum BlockZone: Equatable {
        /// The upper half: time.
        case time
        /// The lower half: the object's body.
        case body

        /// The same 50 % line as the left click's `inUpperZone`.
        static func zone(localY: Double, blockHeight: Double) -> BlockZone {
            localY < blockHeight * 0.50 ? .time : .body
        }
    }

    /// Which menu gets built.
    enum Layout: Equatable {
        /// The range's menu (group, aux, MIDI clip, comment…): the point is on an empty lane while
        /// a time selection exists (inside it or not).
        case rangeMenu
        /// The point is inside the time selection AND on the upper half (time) of an object's
        /// block: the object marker and the comment, and nothing else.
        case rangeAnnotationsMenu
        /// The point is inside the time selection AND on the lower half (body) of an object's
        /// block: the object's own menu, applied to the zone (the part of the objects inside the
        /// range).
        case rangeObjectMenu
        /// The upper half of a block: the annotation items only.
        case objectTimeMenu
        /// The lower half of a block: the object's own menu.
        case objectBodyMenu
        /// An empty lane, no time selection, clips selected: 'Group the clip / the selection (N)'
        /// alone — the selection being what the menu is about, the click touches nothing.
        case groupSelectionMenu
        /// Nothing under the hand worth a menu.
        case nothing
    }

    struct Decision: Equatable {
        let layout: Layout
        /// The click selects the object under it first (range cleared, cursor moved) — the left
        /// click's selection. False when it is already selected: nothing is touched then.
        let selectsObject: Bool
        /// 'Create an object marker', at the instant aimed at, inside the object under the hand.
        let offersObjectMarker: Bool
        /// 'Create a comment' over the time selection.
        let offersComment: Bool
    }

    /// `pointInTimeSelection`: the point lies inside the range (its lanes AND its time span).
    /// `hasTimeSelection`: a range exists, wherever it lies (implied by `pointInTimeSelection`).
    /// `zone`: nil when there is no object under the point.
    /// `hasGroupableSelection`: the selection holds at least one clip or MIDI clip that is not a
    /// consolidated instance (only read on an empty lane with no time selection).
    /// `onAutomationRow`: the point is on a row of an open automation band — no object lane, so
    /// 'Group the selection' has nothing to say there.
    static func decide(pointInTimeSelection: Bool, hasTimeSelection: Bool, zone: BlockZone?,
                       objectAlreadySelected: Bool, hasGroupableSelection: Bool = false,
                       onAutomationRow: Bool = false) -> Decision {
        if pointInTimeSelection {
            // Upper half (time): the annotation items, as ever. Lower half (body): the object's
            // menu on the zone, which has neither the marker nor the comment. On no object: the
            // range's menu, which keeps its comment.
            switch zone {
            case .time:
                return Decision(layout: .rangeAnnotationsMenu, selectsObject: false,
                                offersObjectMarker: true, offersComment: true)
            case .body:
                return Decision(layout: .rangeObjectMenu, selectsObject: false,
                                offersObjectMarker: false, offersComment: false)
            case .none:
                return Decision(layout: .rangeMenu, selectsObject: false,
                                offersObjectMarker: false, offersComment: true)
            }
        }
        switch zone {
        case .none:
            // An empty lane: the range's menu if there is a range, wherever it lies; failing that,
            // 'Group the selection' if clips are selected (not on an automation row, where grouping
            // the clips is no answer to anything the hand aims at); failing that, nothing.
            return Decision(layout: hasTimeSelection ? .rangeMenu
                                  : (hasGroupableSelection && !onAutomationRow ? .groupSelectionMenu : .nothing),
                            selectsObject: false,
                            offersObjectMarker: false, offersComment: hasTimeSelection)
        case .time:
            return Decision(layout: .objectTimeMenu, selectsObject: false,
                            offersObjectMarker: true, offersComment: false)
        case .body:
            return Decision(layout: .objectBodyMenu, selectsObject: !objectAlreadySelected,
                            offersObjectMarker: false, offersComment: false)
        }
    }

    /// Whether a point lies inside a time selection: its DISPLAY lane is one of the range's and its
    /// instant is within the span (bounds included) — the same rule the drag applies to decide
    /// whether a grab is inside the range.
    static func contains(lane: Int, time: Double, lanes: Set<Int>,
                         range: ClosedRange<Double>) -> Bool {
        lanes.contains(lane) && range.contains(time)
    }
}
