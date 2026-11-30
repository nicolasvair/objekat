import SwiftUI
import Perception
import Combine

// MARK: - The content of the « MIDI mapping » window (docs/plan_midi_mapping.md, 1.1 — increment 6)
//
// Top to bottom: the bar (mapping mode, the « active objects » filter, the Expert switch — greyed until increment 7 —, the
// sources), the sentence that says what mapping mode waits for, the ACTIONS one can designate (enabled in mapping mode only:
// a list of functions that are not on screen anywhere else), and the list of the project's mappings.
//
// THE LIST IS A SNAPSHOT. The rows (labels, activity at the head, device present) are computed by the view model into @State,
// refreshed a few times a second and whenever the mappings or the filters change — never inside `body`, which `items` changing
// at every frame of a drag would otherwise re-run for nothing.
//
// STALE CLOSURES. The only long-lived closures here are those of the key handlers; they reach the model through `viewModel`
// (a reference, never stale) and the list through `rows` / `selection`, re-read at every render because the handlers are
// re-registered with the view.

struct MidiMappingView: View {
    let viewModel: EditViewModel

    @State private var rows: [ControlMappingRow] = []
    @State private var selection: UUID?
    @FocusState private var listFocused: Bool

    private let tick = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    // Column widths, shared by the header and the rows.
    private static let statusWidth: CGFloat = 26
    private static let sourceWidth: CGFloat = 230
    private static let takeoverWidth: CGFloat = 120
    private static let feedbackWidth: CGFloat = 70
    private static let deleteWidth: CGFloat = 28

    var body: some View { WithPerceptionTracking { perceivedBody } }

    private var perceivedBody: some View {
        let learn = viewModel.controlLearn
        return VStack(alignment: .leading, spacing: 10) {
            topBar(learn)
            Text(viewModel.controlLearnHint())
                .font(.callout)
                .foregroundColor(learn.pending == nil ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 18)
            actionsSection(learn)
            Divider()
            listHeader
            list(learn)
        }
        .padding(14)
        .frame(minWidth: 560, minHeight: 360)
        .onAppear { refresh() }
        .onReceive(tick) { _ in refresh() }
        .onChangeCompat(of: viewModel.controlMappings) { _, _ in refresh() }
        .onChangeCompat(of: learn.activeOnly) { _, _ in refresh() }
        .onChangeCompat(of: learn.sourceFilter) { _, _ in refresh() }
    }

    // MARK: Top bar

    private func topBar(_ learn: ControlLearn) -> some View {
        HStack(spacing: 14) {
            Button {
                if learn.active { viewModel.stopControlLearning() } else { viewModel.startControlLearning() }
            } label: {
                Label(L("mapping.window.learn"), systemImage: learn.active ? "dot.radiowaves.left.and.right" : "slider.horizontal.3")
                    .frame(minWidth: 130)
            }
            .buttonStyle(.borderedProminent)
            .tint(learn.active ? .orange : .gray)
            .disabled(viewModel.isLoadingProject)
            .help(L("mapping.window.learn.help"))

            Toggle(L("mapping.window.activeOnly"), isOn: Binding(get: { learn.activeOnly }, set: { learn.activeOnly = $0 }))
                .toggleStyle(.switch)
                .help(L("mapping.window.activeOnly.help"))

            // Increment 7's: kept in place so that the bar does not move when it arrives.
            Toggle(L("mapping.window.expert"), isOn: .constant(false))
                .toggleStyle(.switch)
                .disabled(true)
                .help(L("mapping.window.expert.soon"))

            Spacer(minLength: 8)

            Picker("", selection: Binding(get: { learn.sourceFilter }, set: { learn.sourceFilter = $0 })) {
                Text(L("mapping.window.sources.midi")).tag(ControlLearn.Sources.midi)
                Text(L("mapping.window.sources.key")).tag(ControlLearn.Sources.key)
                Text(L("mapping.window.sources.all")).tag(ControlLearn.Sources.all)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 210)
        }
    }

    // MARK: Actions

    private func actionsSection(_ learn: ControlLearn) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(L("mapping.window.actions.title")).font(.subheadline.weight(.semibold))
                if !learn.active {
                    Text(L("mapping.window.actions.needLearn")).font(.caption).foregroundColor(.secondary)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(MappableAction.catalogue, id: \.id) { action in
                    let target = ControlTarget.action(action)
                    let isPending = learn.pending == target
                    Button {
                        viewModel.pickControlTarget(target)
                    } label: {
                        Text(viewModel.controlActionLabel(action)).lineLimit(1).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(isPending ? .orange : nil)
                    .disabled(!learn.active)
                }
            }
        }
    }

    // MARK: List

    private var listHeader: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: Self.statusWidth, height: 1)
            Text(L("mapping.window.col.source")).frame(width: Self.sourceWidth, alignment: .leading)
            Text(L("mapping.window.col.target")).frame(maxWidth: .infinity, alignment: .leading)
            Text(L("mapping.window.col.takeover")).frame(width: Self.takeoverWidth, alignment: .leading)
            Text(L("mapping.window.col.feedback")).frame(width: Self.feedbackWidth, alignment: .center)
            Color.clear.frame(width: Self.deleteWidth, height: 1)
        }
        .font(.caption.weight(.semibold))
        .foregroundColor(.secondary)
    }

    private func list(_ learn: ControlLearn) -> some View {
        ScrollView {
            if rows.isEmpty {
                Text(emptyText(learn))
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 28)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        rowView(row, bound: learn.boundMappingID == row.id)
                        Divider()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.textBackgroundColor).opacity(0.5))
        .cornerRadius(4)
        .focusable()
        .focused($listFocused)
        .onChangeCompat(of: listFocused) { _, f in
            if f { KeyboardClaim.shared.claim(.mappingList) } else { KeyboardClaim.shared.release(.mappingList) }
        }
        .onKeyPressCompat(.upArrow, focused: listFocused) { moveSelection(-1); return .handled }
        .onKeyPressCompat(.downArrow, focused: listFocused) { moveSelection(+1); return .handled }
        .onKeyPressCompat(keys: [.delete, .deleteForward], focused: listFocused) { press in
            guard press.modifiers.isEmpty || press.modifiers == [.numericPad] else { return .ignored }
            deleteSelected()
            return .handled
        }
    }

    private func emptyText(_ learn: ControlLearn) -> String {
        let narrowed = learn.activeOnly || learn.sourceFilter != .all
        return narrowed && !viewModel.controlMappings.isEmpty ? L("mapping.window.empty.filtered") : L("mapping.window.empty")
    }

    private func rowView(_ row: ControlMappingRow, bound: Bool) -> some View {
        let selected = selection == row.id
        return HStack(spacing: 0) {
            statusCell(row).frame(width: Self.statusWidth)
            Text(row.sourceLabel)
                .lineLimit(1).truncationMode(.middle)
                .frame(width: Self.sourceWidth, alignment: .leading)
            targetText(row)
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            takeoverCell(row).frame(width: Self.takeoverWidth, alignment: .leading)
            // « Send back to the controller »: the box is saved with the mapping but nothing acts on it before step 2.
            Toggle("", isOn: .constant(row.mapping.feedback))
                .labelsHidden()
                .disabled(true)
                .help(L("mapping.window.row.feedback.soon"))
                .frame(width: Self.feedbackWidth)
            Button {
                viewModel.deleteControlMapping(id: row.id)
                if selection == row.id { selection = nil }
                refresh()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .foregroundColor(.secondary)
            .help(L("mapping.window.row.delete"))
            .frame(width: Self.deleteWidth)
        }
        .padding(.vertical, 5)
        .background(selected ? Color.accentColor.opacity(0.28) : (bound ? Color.orange.opacity(0.18) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture {
            selection = row.id
            listFocused = true
        }
    }

    private func targetText(_ row: ControlMappingRow) -> Text {
        if row.owner.isEmpty { return Text(row.what) }
        return Text(row.owner).bold() + Text(" · " + row.what)
    }

    @ViewBuilder
    private func statusCell(_ row: ControlMappingRow) -> some View {
        if !row.targetFound {
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.yellow)
                .help(L("mapping.window.row.targetMissing"))
        } else if !row.sourceLive {
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.yellow)
                .help(L("mapping.window.row.sourceMissing"))
        } else {
            Circle()
                .fill(row.activeNow ? Color.green : Color.gray.opacity(0.35))
                .frame(width: 8, height: 8)
                .help(L(row.activeNow ? "mapping.window.row.active" : "mapping.window.row.inactive"))
        }
    }

    /// Only a continuous mapping has a takeover to choose (a switch, a button, an action has no travel to catch up on).
    @ViewBuilder
    private func takeoverCell(_ row: ControlMappingRow) -> some View {
        if row.mapping.effectiveMode == .continuous {
            Picker("", selection: Binding(
                get: { row.mapping.takeover },
                set: { new in
                    viewModel.updateControlMapping(id: row.id) { $0.takeover = new }
                    refresh()
                })) {
                Text(L("mapping.window.row.takeover.scaled")).tag(ControlMapping.Takeover.scaled)
                Text(L("mapping.window.row.takeover.jump")).tag(ControlMapping.Takeover.jump)
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .help(L("mapping.window.row.takeover.help"))
        } else {
            Text("—").foregroundColor(.secondary)
        }
    }

    // MARK: Keyboard

    private func moveSelection(_ delta: Int) {
        guard !rows.isEmpty else { return }
        if let s = selection, let i = rows.firstIndex(where: { $0.id == s }) {
            selection = rows[min(max(i + delta, 0), rows.count - 1)].id
        } else {
            selection = delta > 0 ? rows.first?.id : rows.last?.id
        }
    }

    private func deleteSelected() {
        guard let s = selection, let i = rows.firstIndex(where: { $0.id == s }) else { return }
        let next = rows.indices.contains(i + 1) ? rows[i + 1].id : (i > 0 ? rows[i - 1].id : nil)
        viewModel.deleteControlMapping(id: s)
        selection = next
        refresh()
    }

    // MARK: Snapshot

    private func refresh() {
        let learn = viewModel.controlLearn
        let next = viewModel.controlMappingRows(activeOnly: learn.activeOnly, sources: learn.sourceFilter)
        if next != rows { rows = next }
        if let s = selection, !next.contains(where: { $0.id == s }) { selection = nil }
    }
}
