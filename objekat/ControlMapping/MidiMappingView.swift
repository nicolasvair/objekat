import SwiftUI
import Perception
import Combine

// MARK: - The « MIDI mapping » list, in its panel or in its window (docs/plan_midi_mapping.md, 1.1 — increment 6)
//
// Top to bottom: the bar (mapping mode, the « active objects » filter, the Expert switch, the sources), the sentence that says
// what mapping mode waits for, the ACTIONS one can designate (enabled in mapping mode only: a list of functions that are not on
// screen anywhere else), and the list of the project's mappings.
//
// EXPERT (increment 7) adds the columns Invert, Min, Max (in the TARGET's units: dB for a fader or a send,
// the plain number for a pan or a plugin parameter), Mode (continuous / toggle / momentary), Takeover, and « Send back », greyed
// and marked « step 2 » (the box is saved with the mapping, nothing acts on it yet). Everything they set is the model's and the
// router's own (@see `ControlExpert`, which keeps the half that has no view): each edit is an undo point.
// Min and Max are `DragValueBox`es — they take the keyboard through `KeyboardClaim` like every value box, so that a
// digit typed into one is not the timeline's tool, nor ↑ / ↓ its arrows.
//
// THE LIST IS A SNAPSHOT. The rows (labels, activity at the head, device present) are computed by the view model into @State,
// refreshed a few times a second and whenever the mappings or the filters change — never inside `body`, which `items` changing
// at every frame of a drag would otherwise re-run for nothing.
//
// STALE CLOSURES. The only long-lived closures here are those of the key handlers and of the value boxes (a drag outlives the
// render that started it); they reach the model through `viewModel` (a reference, never stale) and change a mapping with
// `updateControlMapping { m in … }`, which hands them the CURRENT value — never the `row` they were built with, which is a
// snapshot of the previous tick.

struct MidiMappingView: View {
    let viewModel: EditViewModel
    /// At the bottom of the timeline (true) or in the window (false).
    let docked: Bool

    @State private var rows: [ControlMappingRow] = []
    @State private var selection: UUID?
    @State private var showCustomScripts = false
    @FocusState private var listFocused: Bool

    private let tick = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    // Column widths, shared by the header and the rows.
    private static let statusWidth: CGFloat = 26
    private static let deleteWidth: CGFloat = 28
    private static let invertWidth: CGFloat = 56
    private static let boundWidth: CGFloat = 68
    private static let modeWidth: CGFloat = 108
    private static let feedbackWidth: CGFloat = 84
    private static func sourceWidth(_ expert: Bool) -> CGFloat { expert ? 170 : 230 }
    private static let takeoverWidth: CGFloat = 108

    var body: some View { WithPerceptionTracking { perceivedBody.environment(\.mappingContext, viewModel) } }

    /// Docked, the width is the timeline's: narrower than the columns, the content scrolls sideways.
    @ViewBuilder private var perceivedBody: some View {
        if docked {
            GeometryReader { geo in WithPerceptionTracking {
                ScrollView(.horizontal) {
                    content.frame(width: max(geo.size.width, minWidth), height: geo.size.height)
                }
            } }
        } else {
            content.frame(minWidth: minWidth, minHeight: 360)
        }
    }

    private var minWidth: CGFloat {
        viewModel.controlLearn.expert ? MidiMappingWindow.expertMinWidth : MidiMappingWindow.minWidth
    }

    private var content: some View {
        let learn = viewModel.controlLearn
        return VStack(alignment: .leading, spacing: 10) {
            topBar(learn)
            oscBar()
            Text(viewModel.controlLearnHint())
                .font(.callout)
                .foregroundColor(learn.pending == nil ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 18)
            actionsSection(learn)
            Divider()
            listHeader(learn)
            list(learn)
        }
        .padding(14)
        .onAppear {
            refresh()
            if !docked { MidiMappingWindow.shared.applyExpertLayout(learn.expert) }
        }
        // Another surface took the keyboard back (docked, the timeline is in the same window).
        .onChangeCompat(of: KeyboardClaim.shared.revocation) { _, _ in listFocused = false }
        .onReceive(tick) { _ in refresh() }
        .onChangeCompat(of: viewModel.controlMappings) { _, _ in refresh() }
        .onChangeCompat(of: learn.activeOnly) { _, _ in refresh() }
        .onChangeCompat(of: learn.expert) { _, on in
            // A habit of whoever sits here, not a setting of the project: remembered across launches, never saved in the file.
            UserDefaults.standard.set(on, forKey: ControlLearn.expertDefaultsKey)
            if !docked { MidiMappingWindow.shared.applyExpertLayout(on) }
        }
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
            .tint(learn.active ? MappingColor.tint : .gray)
            .disabled(viewModel.isLoadingProject)
            .help(L("mapping.window.learn.help"))

            Toggle(L("mapping.window.activeOnly"), isOn: Binding(get: { learn.activeOnly }, set: { learn.activeOnly = $0 }))
                .toggleStyle(.switch)
                .help(L("mapping.window.activeOnly.help"))

            Toggle(L("mapping.window.expert"), isOn: Binding(get: { learn.expert }, set: { learn.expert = $0 }))
                .toggleStyle(.switch)
                .help(L("mapping.window.expert.help"))

            Spacer(minLength: 8)

            Button(L("mapping.window.customScripts")) { showCustomScripts = true }
                .help(L("mapping.window.customScripts.help"))
                .sheet(isPresented: $showCustomScripts) {
                    CustomScriptsSheet(viewModel: viewModel) { showCustomScripts = false }
                }

            Picker("", selection: Binding(get: { learn.sourceFilter }, set: { learn.sourceFilter = $0 })) {
                Text(L("mapping.window.sources.midi")).tag(ControlLearn.Sources.midi)
                Text(L("mapping.window.sources.key")).tag(ControlLearn.Sources.key)
                Text(verbatim: "OSC").tag(ControlLearn.Sources.osc)
                Text(L("mapping.window.sources.all")).tag(ControlLearn.Sources.all)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 270)

            Button {
                // After this click is over: the move takes away the very view that carries the button.
                DispatchQueue.main.async {
                    if docked { MidiMappingWindow.shared.detach(viewModel) } else { MidiMappingWindow.shared.attach(viewModel) }
                }
            } label: {
                Image(systemName: docked ? "arrow.up.right.square" : "dock.rectangle")
            }
            .buttonStyle(.borderless)
            .help(L(docked ? "mapping.window.detach" : "mapping.window.attach"))
            if docked {
                Button { MidiMappingWindow.shared.closeList(viewModel) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help(L("mapping.window.close"))
            }
        }
    }

    // MARK: OSC (the project's, step 4)

    private func oscBar() -> some View {
        let s = viewModel.oscSettings
        func set(_ change: (inout OSCSettings) -> Void) {
            var next = viewModel.oscSettings
            change(&next)
            guard next != viewModel.oscSettings else { return }
            viewModel.oscSettings = next
            viewModel.isDirty = true
        }
        func port(_ value: Int, _ write: @escaping (Int) -> Void) -> some View {
            TextField("", value: Binding(get: { value }, set: { v in if (1...65535).contains(v) { write(v) } }),
                      format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .frame(width: 64)
                .disabled(!s.enabled)
        }
        return HStack(spacing: 10) {
            Toggle(L("mapping.window.osc"), isOn: Binding(get: { s.enabled }, set: { on in set { $0.enabled = on } }))
                .toggleStyle(.switch)
                .help(L("mapping.window.osc.help"))
            Text(L("mapping.window.osc.listen")).foregroundColor(.secondary)
            port(s.listenPort) { v in set { $0.listenPort = v } }
            Text(L("mapping.window.osc.reply")).foregroundColor(.secondary)
            port(s.replyPort) { v in set { $0.replyPort = v } }
            Spacer()
        }
        .font(.callout)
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
                    .tint(isPending ? MappingColor.tint : nil)
                    .mappingTarget([target])
                    .disabled(!learn.active)
                }
            }
        }
    }

    // MARK: List

    private func listHeader(_ learn: ControlLearn) -> some View {
        let expert = learn.expert
        return HStack(spacing: 0) {
            Color.clear.frame(width: Self.statusWidth, height: 1)
            Text(L("mapping.window.col.source")).frame(width: Self.sourceWidth(expert), alignment: .leading)
            Text(L("mapping.window.col.target")).frame(maxWidth: .infinity, alignment: .leading)
            if expert {
                Text(L("mapping.window.col.invert")).frame(width: Self.invertWidth, alignment: .center)
                Text(L("mapping.window.col.min")).frame(width: Self.boundWidth, alignment: .center)
                Text(L("mapping.window.col.max")).frame(width: Self.boundWidth, alignment: .center)
                Text(L("mapping.window.col.mode")).frame(width: Self.modeWidth, alignment: .leading)
                Text(L("mapping.window.col.takeover")).frame(width: Self.takeoverWidth, alignment: .leading)
                Text(L("mapping.window.col.feedback"))
                    .frame(width: Self.feedbackWidth, alignment: .center)
            }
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
                        rowView(row, bound: learn.boundMappingID == row.id, expert: learn.expert)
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

    private func feedbackCell(_ row: ControlMappingRow) -> some View {
        let isKey: Bool = { if case .key = row.mapping.source { return true }; return false }()
        return Toggle("", isOn: Binding(
            get: { row.mapping.feedback },
            set: { on in
                _ = viewModel.updateControlMapping(id: row.id) { $0.feedback = on }
                refresh()
            }))
            .labelsHidden()
            .disabled(isKey)
            .help(L(isKey ? "mapping.window.row.feedback.key" : "mapping.window.row.feedback"))
    }

    private func emptyText(_ learn: ControlLearn) -> String {
        let narrowed = learn.activeOnly || learn.sourceFilter != .all
        return narrowed && !viewModel.controlMappings.isEmpty ? L("mapping.window.empty.filtered") : L("mapping.window.empty")
    }

    private func rowView(_ row: ControlMappingRow, bound: Bool, expert: Bool) -> some View {
        let selected = selection == row.id
        return HStack(spacing: 0) {
            statusCell(row).frame(width: Self.statusWidth)
            Text(row.sourceLabel)
                .lineLimit(1).truncationMode(.middle)
                .frame(width: Self.sourceWidth(expert), alignment: .leading)
            targetText(row)
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if expert {
                invertCell(row).frame(width: Self.invertWidth)
                boundCell(row, high: false).frame(width: Self.boundWidth)
                boundCell(row, high: true).frame(width: Self.boundWidth)
                modeCell(row).frame(width: Self.modeWidth, alignment: .leading)
                takeoverCell(row).frame(width: Self.takeoverWidth, alignment: .leading)
                // « Send back to the controller » (step 2): the target's value goes back to the control's LEDs.
                feedbackCell(row).frame(width: Self.feedbackWidth)
            }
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
        .background(selected ? Color.accentColor.opacity(0.28) : (bound ? MappingColor.tint.opacity(0.18) : Color.clear))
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
        if let conflict = row.conflict {
            // A key the app already uses (increment 8): the mapping is kept, and does nothing.
            Image(systemName: "exclamationmark.octagon.fill").foregroundColor(.red)
                .help(conflict.kind == "reserved"
                      ? L("mapping.window.row.keyReserved")
                      : L("mapping.window.row.keyConflict", conflict.label))
        } else if !row.targetFound {
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                .help(L("mapping.window.row.targetMissing"))
        } else if !row.sourceLive {
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                .help(L("mapping.window.row.sourceMissing"))
        } else {
            Circle()
                .fill(row.activeNow ? Color.green : Color.gray.opacity(0.35))
                .frame(width: 8, height: 8)
                .help(L(row.activeNow ? "mapping.window.row.active" : "mapping.window.row.inactive"))
        }
    }

    /// Only a mapping READ continuously has a takeover to choose (a button has no controller position to catch up on). One that
    /// COULD be continuous — a CC on a parameter — but has been put in toggle or momentary shows the choice greyed, so that the
    /// column does not jump when the mode changes; a switch, an action, a note or a key never had one: a dash.
    @ViewBuilder
    private func takeoverCell(_ row: ControlMappingRow) -> some View {
        let m = row.mapping
        if ControlMapping.allowsContinuous(source: m.source, target: m.target) {
            SelectorChip(title: takeoverLabel(m.takeover), isEnabled: ControlExpert.offersTakeover(m),
                         help: L("mapping.window.row.takeover.help")) {
                [ControlMapping.Takeover.scaled, .jump].map { t in
                    .choice(takeoverLabel(t), isOn: t == m.takeover) {
                        guard t != m.takeover else { return }
                        viewModel.updateControlMapping(id: row.id) { $0.takeover = t }
                        refreshRow(row.id)
                    }
                }
            }
            .fixedSize()
        } else {
            Text("—").foregroundColor(.secondary)
        }
    }

    // MARK: Expert cells (increment 7)

    /// « Invert »: a box on a mapping that has a travel; a dash on a switch or an action (nothing to run backwards).
    @ViewBuilder
    private func invertCell(_ row: ControlMappingRow) -> some View {
        if let t = ControlExpert.travel(of: row.mapping) {
            Toggle("", isOn: Binding(
                get: { t.inverted },
                set: { on in
                    viewModel.updateControlMapping(id: row.id) { $0 = ControlExpert.settingInverted(on, on: $0) }
                    refreshRow(row.id)
                }))
                .labelsHidden()
                .help(L("mapping.window.row.invert.help"))
        } else {
            Text("—").foregroundColor(.secondary)
        }
    }

    /// One end of the travel, in the target's own units. A drag, ↑ / ↓, a typed number, a double click (or ⌫) back to the law's
    /// default: the usual value box, so the keyboard goes through `KeyboardClaim` as everywhere else.
    @ViewBuilder
    private func boundCell(_ row: ControlMappingRow, high: Bool) -> some View {
        if let t = ControlExpert.travel(of: row.mapping),
           let style = ControlExpert.boxStyle(for: row.mapping.target),
           let limits = ControlTargetLaw.limits(for: row.mapping.target) {
            let id = row.id
            DragValueBox(value: Double(high ? t.hi : t.lo),
                         format: { ControlExpert.format(Float($0), style: style) },
                         range: Double(limits.lowerBound)...Double(limits.upperBound),
                         pointsPerStep: CGFloat(style.pointsPerStep), snap: style.snaps, width: Self.boundWidth - 8,
                         keyStep: style.keyStep, fineKeyStep: style.fineKeyStep, coarseKeyStep: style.coarseKeyStep,
                         help: L(high ? "mapping.window.row.max.help" : "mapping.window.row.min.help"),
                         onChange: { v in
                             viewModel.updateControlMapping(id: id) {
                                 $0 = high ? ControlExpert.settingHi(Float(v), on: $0) : ControlExpert.settingLo(Float(v), on: $0)
                             }
                             refreshRow(id)
                         },
                         onReset: {
                             viewModel.updateControlMapping(id: id) {
                                 $0 = high ? ControlExpert.resettingHi(on: $0) : ControlExpert.resettingLo(on: $0)
                             }
                             refreshRow(id)
                         })
        } else {
            Text("—").foregroundColor(.secondary)
        }
    }

    private func takeoverLabel(_ takeover: ControlMapping.Takeover) -> String {
        switch takeover {
        case .scaled: return L("mapping.window.row.takeover.scaled")
        case .jump:   return L("mapping.window.row.takeover.jump")
        }
    }

    /// Literal keys on purpose: `xcstrings.py orphans` reads the code for them, and a key built by concatenation is invisible to it.
    private func modeLabel(_ mode: ControlMapping.Mode) -> String {
        switch mode {
        case .continuous: return L("mapping.window.mode.continuous")
        case .toggle:     return L("mapping.window.mode.toggle")
        case .momentary:  return L("mapping.window.mode.momentary")
        }
    }

    /// How the control's value is read. `continuous` only where the pair can have it; an action runs on the rising edge
    /// whatever one says, so it shows a dash.
    @ViewBuilder
    private func modeCell(_ row: ControlMappingRow) -> some View {
        let modes = ControlExpert.offeredModes(for: row.mapping)
        if modes.isEmpty {
            Text("—").foregroundColor(.secondary)
        } else {
            let current = row.mapping.effectiveMode
            SelectorChip(title: modeLabel(current), help: L("mapping.window.row.mode.help")) {
                modes.map { mode in
                    .choice(modeLabel(mode), isOn: mode == current) {
                        guard mode != current else { return }
                        viewModel.updateControlMapping(id: row.id) { $0 = ControlExpert.settingMode(mode, on: $0) }
                        refreshRow(row.id)
                    }
                }
            }
            .fixedSize()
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

    /// Re-reads ONE mapping's settings into the row that shows it (what a value box does at every frame of a drag), keeping the
    /// labels and the activity the last full refresh computed.
    private func refreshRow(_ id: UUID) {
        guard let i = rows.firstIndex(where: { $0.id == id }), let m = viewModel.controlMapping(id: id) else { return }
        let next = rows[i].with(mapping: m)
        if next != rows[i] { rows[i] = next }
    }

    private func refresh() {
        let learn = viewModel.controlLearn
        let next = viewModel.controlMappingRows(activeOnly: learn.activeOnly, sources: learn.sourceFilter)
        if next != rows { rows = next }
        if let s = selection, !next.contains(where: { $0.id == s }) { selection = nil }
    }
}
