import SwiftUI
// `MemberImportVisibility` is on for this target: NSWorkspace is named here, so AppKit is imported here.
import AppKit
import Perception

/// The left panel's sound list: the project's TABLE OF CONTENTS.
///
/// It has neither columns nor sort headers any more. A sort one can change is a sort one has to
/// re-establish, and the three columns it offered (track, time, length) said in figures what the
/// timeline already says in pixels — one row further right. What is left is the one order that
/// needs no explaining, the order in which things HAPPEN, and the one shape the project really
/// has: the tree of its groups. Everything read here — the fold, the selection, the colours — is
/// the timeline's own state, seen from the side. Two views, never two truths.
///
/// WHO OWNS THE ARROW KEYS while this list has focus: @see `KeyboardClaim` (`Shared/`), which
/// carries the explanation (an AppKit LOCAL monitor runs ahead of the responder chain, so a
/// focused SwiftUI view's `.onKeyPress` never sees an arrow unless the monitor lets it through).
struct SoundObjectListView: View {
    @Perception.Bindable var viewModel: EditViewModel
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool

    /// "Show only what is missing". A state of the VIEW and not of the document: it is a way of
    /// LOOKING at the project, it changes nothing in it, and it has no business surviving a save
    /// or reaching any other view.
    @State private var showOnlyMissing = false
    /// The list's width, measured. Each row is given it EXACTLY (@see `listRow`).
    @State private var listWidth: CGFloat = 0

    /// The token of the last selection made by a CLICK IN THIS LIST. The list scrolls itself onto
    /// what is selected, and a row one has just clicked is under the pointer by definition:
    /// centring it again on a re-click would move a row from under the hand that pressed it.
    @State private var ownClickToken: Int = -1

    /// Told the selection a click or an arrow IN THIS LIST has just produced, so the window does
    /// not switch the left panel away to the inspector under the hand walking the list.
    var onOwnSelection: (Set<UUID>) -> Void = { _ in }

    /// The rows actually drawn.
    ///
    /// The text filter is applied inside `soundListRows` (it reads `filterText`, which belongs to
    /// the model); the missing-files filter is applied HERE, because its switch is this view's own
    /// state. Two filters, two places — and both keep the hierarchy by the same rule: a row
    /// survives for its descendants' sake (@see `subtreeHasMissingFile`).
    private var rows: [SoundListRow] {
        // The badge is the only way back out of this filter, and it is only drawn while something
        // is missing. Relink the last missing file with the filter on and one would be left
        // staring at an empty list with no switch to turn off — so the filter answers to the
        // badge's own condition rather than to the flag alone.
        let all = viewModel.soundListRows
        guard showOnlyMissing, viewModel.missingFileCount > 0 else { return all }
        return all.filter { viewModel.subtreeHasMissingFile($0.object) }
    }

    /// The ONE row the panel should bring into view, or nil to leave the scroll alone.
    ///
    /// Nil for an empty selection and nil for a MULTIPLE one: several objects have no single row
    /// to show, and choosing one of them would be choosing for the user. Nil too when the object
    /// is not currently listed — a child of a folded group is not a row, and `scrollTo` on an id
    /// that is not there does nothing anyway; saying so here keeps the reason in writing rather
    /// than leaving it to a silent no-op.
    private var rowToReveal: UUID? { rowToReveal(in: rows) }

    /// The same, over rows already computed — the body computes `rows` ONCE and hands them here,
    /// rather than walking the tree a second time for the reveal key.
    private func rowToReveal(in rows: [SoundListRow]) -> UUID? {
        guard viewModel.selectedIDs.count == 1, let id = viewModel.selectedIDs.first else { return nil }
        return rows.contains(where: { $0.id == id }) ? id : nil
    }

    /// What the list watches to know it must scroll: the row AND the selection token, never the
    /// row alone. Clicking again, in the timeline, the object that is already the only one selected
    /// leaves `rowToReveal` exactly as it was, so an `onChange` on the row would stay silent — and
    /// a list the user has scrolled away by hand in the meantime would never come back to it.
    private struct RevealKey: Equatable {
        let id: UUID
        let token: Int
    }

    private func revealKey(in rows: [SoundListRow]) -> RevealKey? {
        guard let id = rowToReveal(in: rows) else { return nil }
        return RevealKey(id: id, token: viewModel.listRevealToken)
    }

    /// True only while one is REALLY typing in the search field. SwiftUI's `searchFocused` can
    /// stay true after the focus has gone to the timeline's canvas (which is not a SwiftUI
    /// focusable view, so nothing tells the flag), and a list that trusted it would stop following
    /// every selection for as long as the flag was stale. The truth is the window's first
    /// responder: a field editor is what a focused text field puts there.
    private var isTypingInSearch: Bool {
        guard searchFocused else { return false }
        return (NSApp.keyWindow?.firstResponder as? NSTextView)?.isFieldEditor == true
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        // ONE walk of the tree per pass: `rows` was evaluated for the `ForEach` and again for the
        // reveal key.
        let rows = self.rows
        VStack(spacing: 0) {
            if viewModel.missingFileCount > 0 {
                missingBadge
                Divider()
            }

            searchBar

            Divider()

            ScrollViewReader { scroller in WithPerceptionTracking {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in WithPerceptionTracking {
                        // The relink menu is attached only when it has something to say. An
                        // `.contextMenu` whose builder yields nothing still opens an empty box on
                        // macOS, and a group row with nothing missing anywhere offers exactly
                        // nothing — so the modifier itself is what branches. The condition moves
                        // only when a file goes or comes back, which already rebuilds the row.
                        let plan = RelinkUI.MenuPlan(vm: viewModel, object: row.object)
                        let revealable = Self.revealablePath(row.object) != nil
                        if plan.isEmpty && !revealable {
                            listRow(row)
                        } else {
                            listRow(row)
                                .contextMenu {
                                    RelinkContextMenuItems(viewModel: viewModel, object: row.object)
                                    revealItem(row.object, afterRelinkItems: !plan.isEmpty)
                                }
                        }
                        Divider()
                    } }
                }
            }
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { listWidth = g.size.width }
                    .onChangeCompat(of: g.size.width) { _, w in listWidth = w }
            })
            .simultaneousGesture(TapGesture().onEnded {
                searchFocused = false
                NSApp.keyWindow?.makeFirstResponder(nil)
            })
            .focusable()
            .focused($listFocused)
            // Everything repaired: the filter goes OFF, not merely dormant. Left on, it would
            // switch itself back in, unasked, the next time a single file went missing.
            .onChangeCompat(of: viewModel.missingFileCount) { _, n in
                if n == 0 { showOnlyMissing = false }
            }
            // The timeline's monitor must let the arrows through while this list holds them
            // (@see `KeyboardClaim`), and take them back the moment it does not.
            .onChangeCompat(of: listFocused) { _, f in
                if f { KeyboardClaim.shared.claim(.soundList) } else { KeyboardClaim.shared.release(.soundList) }
            }
            .onKeyPressCompat(.upArrow, focused: listFocused)    { moveCursor(-1);    return .handled }
            .onKeyPressCompat(.downArrow, focused: listFocused)  { moveCursor(+1);    return .handled }
            .onKeyPressCompat(.leftArrow, focused: listFocused)  { collapseOrParent(); return .handled }
            .onKeyPressCompat(.rightArrow, focused: listFocused) { expandOrFirstChild(); return .handled }
            // SELECTING AN OBJECT ANYWHERE BRINGS IT INTO VIEW HERE. A table of contents that
            // does not follow the hand stops being one: with a project taller than the panel, a
            // click in the timeline highlighted a row nobody could see, and the list said less
            // the more there was in it.
            //
            // Three things this deliberately does NOT do. It does not scroll on every change of
            // `selectedIDs` but only when the object one should be looking at CHANGES
            // (`rowToReveal`), so extending a selection with ⇧ or ⌘ leaves the view where the eye
            // is. It does not scroll for a selection of SEVERAL objects — there is no one row to
            // show, and picking one would be picking for the user. And it never steals the view
            // while one is typing in the search field, where the rows under the hand are the
            // result of the search and not of any selection.
            .onChangeCompat(of: revealKey(in: rows)) { old, new in
                guard let new else { return }
                // A click in THIS list on the row that was already the one to show: it is under
                // the pointer, there is nothing to bring into view.
                if new.token == ownClickToken, old?.id == new.id { return }
                if isTypingInSearch { return }
                // The flag was stale (see `isTypingInSearch`): put it right so the next gesture
                // does not have to work it out again.
                if searchFocused { searchFocused = false }
                revealRow(new.id, in: scroller)
            }
            } }

            // The disk line: only for a project that has a folder (@see `DiskUsageFooterView`).
            if viewModel.projectFolder != nil {
                Divider()
                DiskUsageFooterView(viewModel: viewModel)
            }
        }
        .frame(minWidth: 240)
        .onDisappear { KeyboardClaim.shared.release(.soundList) }
    }

    /// Scrolls the list so the row sits at the centre — `.center` rather than the nearest edge: a
    /// row revealed flush against the top or the bottom of the panel is a row with no neighbours
    /// shown, and what one wants of a table of contents is precisely what sits around the thing
    /// one selected.
    ///
    /// Two scrolls, and both are deliberate. The first is DEFERRED by one turn of the run loop:
    /// the selection can arrive in the very transaction that unfolds a group or filters the list,
    /// and a row that the `ForEach` has not been given yet cannot be scrolled to. The second, a
    /// quarter of a second later and unanimated, is for the `LazyVStack`: a `scrollTo` towards a
    /// row that has not been realised lands on the height the stack ESTIMATED for everything it
    /// has not laid out, which is not where the row ends up. Once the animation has brought the
    /// row into being the target is exact, and the second call is a no-op on a list that got it
    /// right the first time. Both give way if the selection has moved on in the meantime (a key
    /// held down walks it faster than either lands).
    private func revealRow(_ id: UUID, in scroller: ScrollViewProxy) {
        DispatchQueue.main.async {
            guard rowToReveal == id else { return }
            withAnimation(.easeOut(duration: 0.18)) { scroller.scrollTo(id, anchor: .center) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard rowToReveal == id else { return }
            scroller.scrollTo(id, anchor: .center)
        }
    }

    // MARK: - One row, with its gestures

    /// The row and what a hand may do to it, pulled out of the `ForEach` so that the relink menu
    /// can be attached or withheld without the two branches repeating the whole thing.
    private func listRow(_ row: SoundListRow) -> some View {
        SoundListRowView(
            row: row,
            // A recording zone nobody named is called after its input (the view model knows it).
            nameText: row.object.recordSource != nil ? viewModel.displayName(of: row.object)
                                                : row.object.displayName,
            isSelected: viewModel.isSelected(row.id),
            isDimmed: !viewModel.selectedIDs.isEmpty && !viewModel.isSelected(row.id),
            isMissing: viewModel.isMissing(row.object),
            featureBadges: viewModel.featureBadges(of: row.object),
            isExpanded: row.object.isExpanded,
            isOpenConsolidate: viewModel.isInConsolidateEditStack(row.id),
            stemColor: viewModel.stemColor(of: row.object),
            filterText: viewModel.filterText,
            onToggleExpand: { viewModel.toggleGroupExpansion(id: row.id) },
            // ⌘R while this list holds the keyboard: the name is typed HERE (@see EditViewModel.renamingListID).
            renameInitial: viewModel.renamingListID == row.id ? (row.object.label ?? row.object.displayName) : nil,
            onRenameCommit: { value in
                if let value { viewModel.renameObject(id: row.id, label: value) }
                if viewModel.renamingListID == row.id { viewModel.renamingListID = nil }
            }
        )
        // The row gets the list's width EXACTLY, not a proposal it may ignore: after a group above it was
        // unfolded and folded again, the `LazyVStack` re-laid the rows it brought back at their IDEAL width —
        // a long name no longer truncated, the row wider than the panel and centred, cut at both ends
        // (11 December 2026, seen on a real project). The rows with badges escaped it by luck.
        .frame(width: listWidth > 0 ? listWidth : nil, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            searchFocused = false
            // Clicking a row is the ordinary way of saying "I am working in this list now", so it
            // is what claims the arrows — the same reading the plugin selection makes of a click
            // in the signal view.
            listFocused = true
            selectRow(row.id)
        }
        .simultaneousGesture(
            TapGesture(count: 2).onEnded { activate(row) }
        )
    }

    // MARK: - Selecting, alone or by the handful
    //
    // **The list's selection IS the app's**: it is written into `viewModel.selectedIDs` through
    // the very doors a click in the timeline uses (`select(_:additive:)`, `selectIDs`), so
    // selecting here highlights the blocks over there, the inspector follows, and ⌫ ⌘C ⌘D mean
    // what they always meant. There is no second selection to keep in step, which is the whole
    // point of the panel being a table of contents rather than a browser.
    //
    // The two modifiers say what they say everywhere else in the app (@see
    // `TimelineView+TapHandler`): ⌘ adds or removes ONE, ⇧ extends to a contiguous range. The one
    // thing that is this list's own is what CONTIGUOUS means — the timeline's
    // `extendSelectionTo` spans a rectangle of display lanes × time, which is what "between" means
    // on a canvas, while between two ROWS of a flattened tree is the rows one sees in between.
    // Same reading of the modifier, taken in the space the eye is actually working in; and like
    // the timeline's, it needs NO anchor of its own — the range is taken from the ends of what is
    // already selected, so nothing has to be remembered between two clicks.

    /// A click on a row, the modifiers honoured.
    private func selectRow(_ id: UUID) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift) { extendSelection(to: id) }
        else { viewModel.select(id, additive: flags.contains(.command)) }
        ownClickToken = viewModel.listRevealToken
        onOwnSelection(viewModel.selectedIDs)
        // ⌘ that took the row OUT of the selection has nothing to show.
        if viewModel.isSelected(id) { viewModel.revealInTimeline(ids: viewModel.selectedIDs) }
    }

    /// A plain selection made by the arrow keys: the timeline's view follows it (@see
    /// `EditViewModel.revealInTimeline`), the way it follows a click on the row.
    private func selectAndReveal(_ id: UUID) {
        viewModel.select(id, additive: false)
        onOwnSelection(viewModel.selectedIDs)
        viewModel.revealInTimeline(ids: [id])
    }

    /// ⇧ — everything from the end of the current selection to the row clicked, over the rows
    /// currently SHOWN: a range that swept up rows hidden by a fold or by the search would select
    /// objects nobody can see, which is the one thing the arrows are careful not to do either.
    ///
    /// With nothing selected (or with a selection that is nowhere in this list — a child of a
    /// folded group, say) there is nothing to extend FROM, so it behaves as a plain click.
    private func extendSelection(to id: UUID) {
        let shown = rows
        guard let target = shown.firstIndex(where: { $0.id == id }) else { return }
        let chosen = shown.indices.filter { viewModel.isSelected(shown[$0].id) }
        guard let lo = chosen.min(), let hi = chosen.max() else {
            viewModel.select(id, additive: false)
            return
        }
        let range = min(lo, target)...max(hi, target)
        viewModel.selectIDs(Set(range.map { shown[$0].id }))
    }

    // MARK: - Header

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.tertiary)
                .font(.system(size: 11))
            TextField(L("objectList.filter"), text: $viewModel.filterText)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .focused($searchFocused)
            if !viewModel.filterText.isEmpty {
                Button {
                    viewModel.filterText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help(L("objectList.filter.clear"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// The "N missing files" badge, at the very top of the panel and shown ONLY while something is
    /// missing: a permanent row saying "nothing is missing" would be one more thing to read every
    /// day for the sake of an exception. A click narrows the list down to what is broken — an
    /// accident comes by the handful, and repairing is done in one pass rather than by hunting one
    /// red name at a time down a list of hundreds.
    private var missingBadge: some View {
        Button {
            showOnlyMissing.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                Text(Ln("soundList.missing.count",
                        viewModel.missingFileCount, viewModel.missingFileCount))
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                // The filter's state, said in WORDS on the badge: it is the switch, so it is also
                // the lamp. An eye (crossed out = filter ON) read backwards — a crossed-out eye
                // says "hidden", and it was the rest of the project that was hidden, not these.
                // So the right-hand pill names the ACTION the click will perform, and the filled
                // funnel + the stronger ground + the border say the filter is on.
                HStack(spacing: 3) {
                    Image(systemName: showOnlyMissing
                          ? "line.3.horizontal.decrease.circle.fill"
                          : "line.3.horizontal.decrease.circle")
                        .font(.system(size: 10))
                    Text(L(showOnlyMissing ? "soundList.missing.showAll" : "soundList.missing.filter"))
                        .font(.system(size: 9, weight: .medium))
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    Capsule().fill(MissingFileLabel.color.opacity(showOnlyMissing ? 0.30 : 0.0))
                )
                .overlay(Capsule().stroke(MissingFileLabel.color.opacity(0.6), lineWidth: 0.5))
            }
            .foregroundStyle(MissingFileLabel.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MissingFileLabel.color.opacity(showOnlyMissing ? 0.22 : 0.10))
            .overlay(alignment: .bottom) {
                // Filter ON: a line under the badge, where the list it narrows begins.
                if showOnlyMissing {
                    Rectangle().fill(MissingFileLabel.color.opacity(0.7)).frame(height: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L(showOnlyMissing ? "soundList.missing.help.on" : "soundList.missing.help"))
    }

    // MARK: - Gestures

    /// A double click ACTIVATES a row, and what that means depends on what the row is. A single
    /// click only ever selects — as it does in the timeline.
    // MARK: - Walking the list with the arrows
    //
    // Finder's four keys, and Finder's meanings: ↑ ↓ walk the rows one sees, → opens a group and
    // then goes into it, ← closes it and then comes back out of it. They act on `rows` — what is
    // VISIBLE after the filter and the folds — and never on the underlying tree, because a key
    // that moved the selection onto a row nobody can see would be a key that loses the selection.
    //
    // Every one of them goes through `viewModel.select`, the same door a click uses: the rest of
    // the app then follows for free (the timeline's own highlight, the inspector, the scroll that
    // brings the row into view just above).

    /// The index of the selected row in what is currently shown, or nil.
    private var cursorIndex: Int? {
        guard viewModel.selectedIDs.count == 1, let id = viewModel.selectedIDs.first else { return nil }
        return rows.firstIndex { $0.id == id }
    }

    /// ↑ / ↓ — one visible row at a time.
    ///
    /// With nothing selected the first press takes the END the key points at (↓ the first row,
    /// ↑ the last), which is what makes the keyboard usable without reaching for the mouse first.
    /// At either end it STOPS rather than wrapping: a selection that jumps from the last row to
    /// the first is a selection one then has to go looking for.
    private func moveCursor(_ delta: Int) {
        guard !rows.isEmpty else { return }
        guard let i = cursorIndex else {
            selectAndReveal(delta > 0 ? rows[0].id : rows[rows.count - 1].id)
            return
        }
        let next = min(max(i + delta, 0), rows.count - 1)
        if next != i { selectAndReveal(rows[next].id) }
    }

    /// → — open a folded group, then step into it.
    ///
    /// Two presses rather than one doing both: the first says "show me what is in there" and the
    /// second "now let us go in". On anything that is not a group, or on an empty one, it does
    /// nothing — there is nowhere to go, and moving to the next row instead would make → a second
    /// ↓ that nobody asked for.
    private func expandOrFirstChild() {
        guard let i = cursorIndex else { return }
        let row = rows[i]
        guard row.hasChildren else { return }
        if !row.object.isExpanded {
            viewModel.toggleGroupExpansion(id: row.id)
            return
        }
        // The first child is the row just below, the list being a flattened tree in order — but
        // it is checked and not assumed: a filter can hide a child, and the row below would then
        // belong to somebody else entirely.
        if i + 1 < rows.count, rows[i + 1].parentID == row.id {
            selectAndReveal(rows[i + 1].id)
        }
    }

    /// ← — close an open group, then come back out to its parent.
    ///
    /// The mirror of →, and the same two steps in reverse. On a row that is not an open group it
    /// goes UP to the parent, which is how one climbs out of a deep nest without aiming at the
    /// chevrons.
    private func collapseOrParent() {
        guard let i = cursorIndex else { return }
        let row = rows[i]
        if row.hasChildren && row.object.isExpanded {
            viewModel.toggleGroupExpansion(id: row.id)
            return
        }
        if let parent = row.parentID { selectAndReveal(parent) }
    }

    /// The file a row can show in the Finder, or nil.
    ///
    /// A GROUP, an aux and a MIDI clip own no file, so they are not offered the entry rather than
    /// being offered one that does nothing. A file that is MISSING is not offered either, and
    /// that is the case worth stating: the Finder would open on the folder that no longer holds
    /// it, which reads as "it is there" at the exact moment the app is saying it is not — the
    /// relink entries just above are the answer to a missing file, and this one would contradict
    /// them.
    static func revealablePath(_ object: SoundObject) -> String? {
        guard case .clip(let fp, _, _, _, _) = object.kind, !fp.isEmpty else { return nil }
        return FileManager.default.fileExists(atPath: fp) ? fp : nil
    }

    /// Reuses the export bar's own key: it is the same sentence about the same gesture, and the
    /// three languages already carry it (@see `docs/glossary.md`).
    @ViewBuilder
    private func revealItem(_ object: SoundObject, afterRelinkItems: Bool) -> some View {
        if let path = Self.revealablePath(object) {
            if afterRelinkItems { Divider() }
            Button(L("export.reveal")) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
        }
    }

    private func activate(_ row: SoundListRow) {
        let object = row.object
        if object.isGroup {
            // "Entering" a group is unfolding it, and the list's chevron IS the timeline's fold:
            // one state, two views. Hence the very function the timeline's own fold calls — two
            // ways in, never two implementations. It also knows what this call site has no
            // business knowing: that a group showing its automation band must be given its
            // content back before anything is toggled at all.
            viewModel.toggleGroupExpansion(id: object.id)
        } else if object.consolidateID != nil {
            // A consolidated object (a placement of a definition): entering it means EDITING it — it
            // leaves the baked regime for the live one and the other instances become mirrors of
            // this placement. The guards on what can be opened are inside `openConsolidate`.
            viewModel.openConsolidate(viaPlacementID: object.id)
        } else {
            // A plain sound: go and listen to it where it is.
            viewModel.seekEngineUnlessRecording(to: row.absStart)
        }
    }
}

// MARK: - One row

/// The red and the bold are NOT spelled here: they come from `MissingFileLabel`, the unit the
/// timeline's four drawings of a name already read. The same object is called broken in two
/// windows at once, so it is called broken in one voice — a red re-typed on this side is the
/// drift that unit exists to prevent.
///
/// The colours are the BLOCK's rule turned through 90°: what the timeline says from top to bottom
/// (the name band in the object's own colour, the body in the stem's) a row says from left to
/// right. @see SoundBlockView.effectiveColor — the reasoning and the opacities are its, to the
/// digit, so that a sound reads the same in both views.
private struct SoundListRowView: View {
    /// @see `edgeColor` for why it is this wide, and why it is often empty.
    static let edgeStripWidth: CGFloat = 5

    let row: SoundListRow
    /// The name to write (`displayName`, or the zone's default name — the model cannot know an input's).
    let nameText: String
    let isSelected: Bool
    /// Something is selected and this row is not: it steps back so the selection reads at a glance.
    let isDimmed: Bool
    let isMissing: Bool
    /// The feature badges after the name — the same glyphs, order and rule as the timeline's blocks
    /// (@see ObjectFeatureBadges, `NameWithFeatureBadges`).
    let featureBadges: [FeatureBadge]
    let isExpanded: Bool
    /// Open for editing — @see `ObjectKindIcon.name(for:isOpenConsolidate:)`.
    let isOpenConsolidate: Bool
    let stemColor: Color
    let filterText: String
    let onToggleExpand: () -> Void
    /// Non-nil while the row's name is being typed (⌘R): the field opens on it, the whole text selected.
    var renameInitial: String? = nil
    var onRenameCommit: (String?) -> Void = { _ in }

    /// The strip down the left edge, the counterpart of the block's name band: the object's own
    /// colour when it has been given one, the stem's otherwise. It replaces the 6 px dot, which
    /// said the stem and never the object.
    ///
    /// FIVE pixels, and drawn ONLY when the object carries a colour of its own.
    ///
    /// The strip started at 3 px showing `customColor ?? stemColor`, which meant every row had
    /// one — and a mark every row carries marks nothing. The row's ground is ALREADY the stem's
    /// colour (@see the `.background` below), so a strip repeating it said a second time, in a
    /// hairline, what the whole row was saying in full. What it is FOR is the exception: an object
    /// deliberately given a colour of its own, which the ground cannot show because the ground
    /// belongs to the stem. So it appears only there, and at a width that lets the colour be
    /// recognised rather than merely detected.
    ///
    /// `nil` = nothing to say. The row keeps the 5 px anyway, as clear space: the names of every
    /// row must line up, and an indentation that shifted with whether somebody had recoloured an
    /// object would be an indentation saying something it does not mean.
    private var edgeColor: Color? {
        guard let own = row.object.customColor, own != stemColor else { return nil }
        return own
    }

    /// The kind, at a glance — ONE definition, shared with the four places the timeline draws a
    /// block's name (@see `ObjectKindIcon`), because tying this list to the timeline is the whole
    /// point of the glyph. `isOpenConsolidate` is what keeps a consolidated object reading as one while it is
    /// open for editing, its `kind` having genuinely become `.group` for the duration.
    private var iconName: String {
        ObjectKindIcon.name(for: row.object, isOpenConsolidate: isOpenConsolidate)
    }

    var body: some View {
        HStack(spacing: 0) {
            // The counterpart of the block's name band, so drawn the same way: over a white base, at
            // the band's opacity (60 %, 85 % selected — @see `ObjectColorChoice`). Over the row's own
            // stem-tinted ground the colour would be mixed with it and no longer match the timeline.
            ZStack {
                if let edge = edgeColor {
                    Color.white
                    edge.opacity(ObjectColorChoice.bandOpacity(selected: isSelected))
                }
            }
            .frame(width: SoundListRowView.edgeStripWidth)

            HStack(spacing: 4) {
                chevron
                Image(systemName: iconName)
                    .font(.system(size: 10))
                    .frame(width: 13, alignment: .center)
                    .foregroundStyle(isMissing ? MissingFileLabel.color : Color.secondary)
                // The name keeps priority: the badges go when the two do not fit whole.
                if let initial = renameInitial {
                    MarkerRenameField(initial: initial, font: .system(size: 10),
                                      commitsOnFocusLoss: true, onCommit: onRenameCommit)
                        .layoutPriority(1)
                } else {
                    NameWithFeatureBadges(badges: featureBadges, size: 9, color: Color.secondary) {
                        name
                    }
                    // The room left, as a hard limit rather than a Spacer's suggestion (@see listRow).
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
                }
            }
            // The depth is drawn and not computed: one indent per level, from the strip.
            .padding(.leading, 5 + Double(row.depth) * 11)
            .padding(.trailing, 6)
            .padding(.vertical, 4)
        }
        .background(stemColor.opacity(isSelected ? 0.55 : 0.30))
        .saturation(isDimmed ? 0 : 1)
        .opacity(isDimmed ? 0.5 : 1)
    }

    @ViewBuilder
    private var chevron: some View {
        if row.hasChildren {
            Button(action: onToggleExpand) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 10, height: 10)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            // The same width whatever happens: without it the icons of a level would not line up,
            // and the indentation would stop saying anything.
            Color.clear.frame(width: 10, height: 10)
        }
    }

    /// The name. RED and BOLD when the file is missing — the one thing in this list that is not a
    /// matter of taste: the sound is not there, and it has to be seen without being looked for.
    private var name: some View {
        highlightedName
            .font(.system(size: 10, weight: isMissing ? MissingFileLabel.weight : .regular))
            .foregroundStyle(isMissing ? MissingFileLabel.color : Color.primary)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    @ViewBuilder
    private var highlightedName: some View {
        let text = nameText
        // The match is picked out in the accent colour — except on a missing file, where RED is
        // the message and a second colour inside the same word would blunt it.
        let hit: Color = isMissing ? MissingFileLabel.color : .accentColor
        if filterText.isEmpty {
            Text(text)
        } else if let range = text.range(of: filterText, options: .caseInsensitive) {
            Text(text[text.startIndex..<range.lowerBound])
            + Text(text[range]).bold().foregroundColor(hit)
            + Text(text[range.upperBound..<text.endIndex])
        } else {
            // Dimmed rather than absent: this row is a parent kept for a descendant that DOES
            // match (or an ancestor of one). Removing it would leave its children indented under
            // nothing — dimming it says "this is the way, not the destination".
            Text(text).opacity(0.45)
        }
    }
}
