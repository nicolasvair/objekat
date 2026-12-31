import AppKit
import SwiftUI

// MARK: - The right click's annotation items

/// The menu of the RULER and of the marker band: creating a mark, renaming one, deleting one.
///
/// A free function rather than a method, like `addConsolidateEachItem` next door: the right-click
/// monitor's closure hands it the `proxies` array it must keep alive — an `NSMenuItem`'s target is
/// held weakly, so a proxy that went out of scope would give a menu whose items do nothing.
@MainActor
func buildMarkerBandMenu(vm: EditViewModel,
                         proxies: inout [MenuActionProxy],
                         laneID: UUID?,
                         time: Double,
                         inRuler: Bool = false,
                         hit: AnnotationSel?) -> NSMenu {
    let menu = NSMenu()

    // Aimed at a MARK — a marker or a region, which are one type (@see Marker) — the menu is the
    // mark's own and stops there. Creating belongs to the EMPTY part of a row: offered beside
    // rename / delete / colour it laid a SECOND mark under a hand that was pointing at the first,
    // and it is the one item there that never speaks about what was clicked.
    if let hit {
        addAnnotationItems(menu, &proxies, vm: vm, sels: vm.annotationsForContextMenu(hit: hit))
        return menu
    }

    addItem(menu, &proxies, L("menu.context.marker.create")) {
        if let made = vm.addMarker(laneID: laneID, at: time) {
            vm.selectAnnotation(.laneMarker(lane: made.lane, marker: made.marker))
            vm.renamingID = made.marker      // one gesture: it is created NAMED, or it is a tick
        }
    }

    // A region needs a span, and the timeline already has a way of saying one: the time selection.
    // No second gesture invented for it — you trace, you right-click, you name.
    if let sel = vm.timeSelection {
        let lo = sel.timeRange.lowerBound, hi = sel.timeRange.upperBound
        addItem(menu, &proxies, L("menu.context.region.create")) {
            if let made = vm.addMarker(laneID: laneID, at: lo, duration: hi - lo) {
                vm.selectAnnotation(.laneMarker(lane: made.lane, marker: made.marker))
                vm.renamingID = made.marker
            }
        }
        // "Insert time" is offered ONLY for a range traced in the RULER: that is the gesture which
        // names time itself rather than the matter on some lanes, and it is the one that carries the
        // marks, the comments and the loop along (@see `insertTimeAtTimeSelection`). No shortcut.
        if vm.timeSelectionFromRuler, hi - lo > 0.001 {
            addItem(menu, &proxies, L("menu.context.time.insert")) {
                vm.insertTimeAtTimeSelection()
            }
            // Its mirror, ⌥⌫ in the menu: the passage goes and what follows closes up.
            addItem(menu, &proxies, L("menu.context.time.delete"),
                    key: "\u{8}", modifiers: .option) {
                vm.rippleDeleteTimeSelection()
            }
            // The zone doubled, what follows pushed further (⌥⌘D).
            addItem(menu, &proxies, L("menu.context.time.duplicate"),
                    key: "d", modifiers: [.command, .option]) {
                vm.duplicateTimeSelectionInserting()
            }
        }
    }

    // The tempo, from the ruler (I-TMP-02, I-TMP-04, I-TMP-05).
    if inRuler {
        menu.addItem(.separator())
        if let passage = vm.rulerTempoPassage {
            addItem(menu, &proxies, L("menu.tempo.passage")) { vm.askTempoPassage(passage, on: nil) }
        }
        let bar = vm.tempoMap.barLine(near: vm.projectFrame.beat(at: time))
        addItem(menu, &proxies, L("menu.tempo.signature.create")) { vm.askTimeSignature(at: bar, on: nil) }
        addTempoBandItem(menu, &proxies, vm: vm)
    }

    // NO 'new marker lane' here. Creating a ROW is the lanes' button's alone (@see
    // MarkerLaneHeaderView.clampButton): it is where one goes to show, hide and delete them, so it
    // is where one goes to make one. Repeated in this menu, it stood beside two items that lay a
    // MARK and read as a third way of doing the same thing.
    return menu
}

/// The menu of a marker ROW's label (the dot or the name, pinned at the viewport's right edge):
/// « Rename… », a separator, then the grid of colours that sets the row's DEFAULT hue — every mark
/// on the row follows, except those given one of their own.
///
/// « Rename… » is the same words as a stem's (`menu.context.rename`), with no key equivalent shown:
/// ⌘R renames the row once it is selected, and the menu does not advertise it.
@MainActor
func buildMarkerLaneMenu(vm: EditViewModel, proxies: inout [MenuActionProxy], laneID: UUID) -> NSMenu {
    let menu = NSMenu(title: "")
    // The menu speaks about what is lit: a right click on a label selects its row first, as the
    // Finder does.
    vm.selectMarkerLane(laneID)
    addItem(menu, &proxies, L("menu.context.rename")) {
        vm.renamingID = laneID
    }
    menu.addItem(.separator())
    let item = NSMenuItem()
    item.view = ColorSwatchGridView(currentColorIndex: vm.markerLane(id: laneID)?.colorIndex) { picked in
        Task { @MainActor in vm.setMarkerLaneColor(id: laneID, colorIndex: picked) }
    }
    menu.addItem(item)
    return menu
}

// MARK: - What every annotation shares

/// Rename, delete, recolour — the three items a marker, a region and a comment all have, built
/// once for the three menus that show them (the band's, an object's, a comment's).
///
/// `sels` is what the menu is ABOUT, settled by the caller (@see EditViewModel.annotationsForContextMenu):
/// one mark, or several when the right click landed inside a multiple selection. Several marks get
/// 'Delete N marks' and the colour — no Rename, since there is no one name to give them — each of
/// the two done in ONE undo.
///
/// The COLOUR is the reason this exists as a function rather than three copies. It is a grid, not a
/// list: sixteen hues read at a glance, in one AppKit view (@see ColorSwatchGridView), and above it
/// the one item that gives the hue BACK — a mark of the band inherits its row's colour, a mark on
/// an object and a comment are white. Inheriting is not 'no colour': it is what makes recolouring
/// a row recolour everything on it.
@MainActor
func addAnnotationItems(_ menu: NSMenu, _ proxies: inout [MenuActionProxy],
                        vm: EditViewModel, sels: [AnnotationSel]) {
    guard let sel = sels.first else { return }
    let many = sels.count > 1

    if many {
        addItem(menu, &proxies, Ln("menu.context.annotation.deleteMany", sels.count, sels.count)) {
            vm.removeAnnotations(sels)
        }
    } else {
        let isComment: Bool = { if case .comment = sel { return true }; return false }()
        // A region is named apart from a marker: 'Rename the region' says what one is pointing at.
        let isRegion = vm.marker(for: sel)?.isRegion ?? false
        let renameKey = isComment ? "menu.context.comment.edit"
                      : isRegion  ? "menu.context.region.rename" : "menu.context.marker.rename"
        let deleteKey = isComment ? "menu.context.comment.delete"
                      : isRegion  ? "menu.context.region.delete" : "menu.context.marker.delete"
        addItem(menu, &proxies, L(renameKey)) {
            vm.selectAnnotation(sel)
            vm.renamingID = sel.markerID
        }
        addItem(menu, &proxies, L(deleteKey)) {
            vm.selectAnnotation(sel)
            vm.deleteSelectedAnnotation()
        }
    }

    menu.addItem(.separator())
    // The tick shows the hue ALL of them share — none when they disagree.
    let colors = Set(sels.map { vm.annotationColor($0) })
    let current: Int? = colors.count == 1 ? colors.first! : nil
    let inherits: Bool = colors == Set<Int?>([nil])
    // 'The row's colour' only when every mark is one of the band's: a comment or a mark of an
    // object inherits white, and the two readings do not share a title.
    let allBand = sels.allSatisfy { if case .laneMarker = $0 { return true }; return false }
    let inheritTitle = allBand ? L("menu.context.marker.laneColor")
                               : L("menu.context.annotation.whiteColor")
    let pReset = MenuActionProxy { Task { @MainActor in vm.setAnnotationsColor(sels, colorIndex: nil) } }
    proxies.append(pReset)
    let reset = NSMenuItem(title: inheritTitle, action: #selector(MenuActionProxy.run), keyEquivalent: "")
    reset.target = pReset
    reset.state = inherits ? .on : .off
    menu.addItem(reset)

    let swatch = NSMenuItem()
    swatch.view = ColorSwatchGridView(currentColorIndex: current) { picked in
        Task { @MainActor in vm.setAnnotationsColor(sels, colorIndex: picked) }
    }
    menu.addItem(swatch)
}

/// The menu of an annotation laid over the LANES — a comment, or a marker carried by an object.
/// Nothing but the three shared items: there is no row to create here and no time to lay a mark at
/// that the object's own menu does not already offer.
@MainActor
func buildAnnotationMenu(vm: EditViewModel, proxies: inout [MenuActionProxy],
                         sel: AnnotationSel) -> NSMenu {
    let menu = NSMenu()
    addAnnotationItems(menu, &proxies, vm: vm, sels: vm.annotationsForContextMenu(hit: sel))
    return menu
}

/// The items the right click adds to an OBJECT's menu: a marker inside the object, at the point
/// aimed at. In the object's own frame, which is what makes it survive a move or a right trim
/// (@see the note on `SoundObject.markers`).
@MainActor
func addObjectMarkerItem(menu: NSMenu, proxies: inout [MenuActionProxy],
                         vm: EditViewModel, objectID: UUID, atAbsoluteTime time: Double) {
    if !menu.items.isEmpty { menu.addItem(.separator()) }
    addItem(menu, &proxies, L("menu.context.objectMarker.create")) {
        if let mid = vm.addObjectMarker(objectID: objectID, atAbsoluteTime: time) {
            vm.selectAnnotation(.objectMarker(object: objectID, marker: mid))
            vm.renamingID = mid
        }
    }
}

/// The item the right click adds over a TIME SELECTION: a comment on that passage. It lands on the
/// first lane of the selection, which is the one the eye was on when the range was traced.
@MainActor
func addCommentItem(menu: NSMenu, proxies: inout [MenuActionProxy],
                    vm: EditViewModel, selection: TimeSelection) {
    let lo = selection.timeRange.lowerBound
    let hi = selection.timeRange.upperBound
    // A time selection speaks in DISPLAY rows; a comment stores a BASE one, IN THE FRAME IT FALLS
    // IN (@see SoundObject.comments). A range traced over the open band of a group therefore
    // lays the comment INSIDE that group — where the eye put it — and `commentAnchor` answers the
    // frame and the row at once, on the same rule a paste and a drop already follow.
    let anchor = vm.commentAnchor(forDisplayLane: selection.lanes.min() ?? 0)
    addItem(menu, &proxies, L("menu.context.comment.create")) {
        if let id = vm.addComment(from: lo, to: hi, lane: anchor.lane, parentID: anchor.parent) {
            vm.selectAnnotation(.comment(id))
            vm.renamingID = id       // it opens on its editor: an empty comment says nothing
        }
    }
}

@MainActor
func addItem(_ menu: NSMenu, _ proxies: inout [MenuActionProxy],
                     _ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [],
                     _ action: @escaping @MainActor () -> Void) {
    let p = MenuActionProxy { Task { @MainActor in action() } }
    proxies.append(p)
    // `key` only SHOWS the timeline's shortcut beside the entry (the timeline's key handler owns it).
    let item = NSMenuItem(title: title, action: #selector(MenuActionProxy.run), keyEquivalent: key)
    item.keyEquivalentModifierMask = modifiers
    item.target = p
    menu.addItem(item)
}

/// The right click on a NOTE of a piano roll: disable / re-enable, on the note selection when it
/// holds the note, else on the note alone (@see EditViewModel.midiNotesForContextClick). Both
/// entries show for a mixed selection.
@MainActor
func buildMidiNoteMenu(vm: EditViewModel, proxies: inout [MenuActionProxy], noteID: UUID) -> NSMenu {
    let menu = NSMenu()
    let ids = vm.midiNotesForContextClick(noteID)
    let state = vm.midiNotesDisabledState(ids)
    if state.anyEnabled {
        addItem(menu, &proxies, L("menu.context.midiNote.disable")) { vm.setMidiNotesDisabled(ids, disabled: true) }
    }
    if state.anyDisabled {
        addItem(menu, &proxies, L("menu.context.midiNote.enable")) { vm.setMidiNotesDisabled(ids, disabled: false) }
    }
    let tuning = vm.midiNotesTuningState(ids)
    if tuning.following { addItem(menu, &proxies, L("menu.context.midiNote.detach")) { vm.setMidiNotesDetached(ids, true) } }
    if tuning.detached { addItem(menu, &proxies, L("menu.context.midiNote.follow")) { vm.setMidiNotesDetached(ids, false) } }
    return menu
}
