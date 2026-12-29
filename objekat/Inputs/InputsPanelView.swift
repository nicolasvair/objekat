import Perception
import SwiftUI
import Combine
import UniformTypeIdentifiers

/// The "Inputs" tab of the left panel: the sound card's recording inputs, as the project names them.
///
/// Closed at launch — a button opens them (opening is what makes macOS ask for the microphone and
/// switches AirPods to the call profile, so nothing here does it on its own). Then two sections, « Stereo
/// inputs » ABOVE « Mono inputs » (a pair does not take its monos away; an empty section is not shown),
/// one RECTANGLE per input, a stem's strip (@see InputStrip): its number, its name with the badges of its effects, the
/// monitor button and the listening level, and under them the level meter (one bar for a mono, two thin ones, L and R,
/// for a pair). A click selects it and opens its popup, the synoptic of its effects (⌘ / ⇧ only select);
/// ⌘R renames it (in the popup's header while it is open, else in the rectangle).
///
/// The selection is the lists' own (@see ListClickSelection): a click selects the row alone, ⌘ adds or
/// removes it, ⇧ extends a contiguous range, ⌘A takes every row, ↑ / ↓ move it and ⇧↑ / ⇧↓ extend it — the
/// arrows and ⌘A only while this list holds the keyboard (@see KeyboardClaim, `.inputs`). A click in the
/// void under the rows empties it. The right-click menu works on the selection when the row is part of it,
/// else on the row alone: two NEIGHBOURING monos can be linked as one stereo input, a pair can be removed.
/// The names and the pairs belong to the project and are outside the undo (@see EditViewModel+Record);
/// whether an input is being heard belongs to the engine and is not saved.
///
/// Everything it shows is read from the model or from the engine on a 0.07 s poll, the stem strips'
/// cadence and ballistics (@see VUBallistics): this view stores no truth of its own. The meters are the
/// plugin cards' (@see VULevelBar, on the -60...+6 dBFS `VUScale`), fed with the PER-CHANNEL peaks of the
/// card.
struct InputsPanelView: View {
    @Perception.Bindable var viewModel: EditViewModel

    @State private var open = false
    /// Smoothed bar position 0...1 (`VUScale`, -60...+6 dBFS) of each CARD channel.
    @State private var levels: [Float] = []
    @State private var monitored: Set<InputRef> = []
    /// The selected rows live in the model (@see EditViewModel.selectedRecordInputs): ⌘R and the
    /// `input.selection` command read the same set the hand sees.
    private var selection: Set<InputRef> {
        get { viewModel.selectedRecordInputs }
        nonmutating set { viewModel.selectedRecordInputs = newValue }
    }
    @State private var failure: String? = nil
    /// The rectangle a plugin drag is hovering over (one id: a drop has one target).
    @State private var dropTarget: RecordSource? = nil
    @FocusState private var listFocused: Bool
    @State private var poll = Timer.publish(every: 0.07, on: .main, in: .common).autoconnect()

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            InputLatencyBar(viewModel: viewModel)
            if open {
                list
            } else {
                // The MIDI inputs do not need the card: they are there while the audio inputs are closed.
                MidiInputsSection(viewModel: viewModel, focusList: { listFocused = true })
                enableBar
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onReceive(poll) { _ in tick() }
        .onAppear {
            tick()
            // ⌘A while this list holds the keyboard (@see KeyboardClaim.performSelectAll).
            KeyboardClaim.shared.inputsSelectAll = { selection = ListClickSelection.all(ordered: orderedRows) }
        }
        .onDisappear {
            // The popup is another window: it does not outlive the panel that holds its rectangle.
            viewModel.openInputStrip = nil
            KeyboardClaim.shared.release(.inputs)
            KeyboardClaim.shared.inputsSelectAll = nil
        }
    }

    // MARK: Closed

    private var enableBar: some View {
        let snap = AudioDeviceStatus.shared.snapshot
        return VStack(alignment: .leading, spacing: 8) {
            if let card = snap.inputDeviceName {
                // Another card than the output's is chosen for the inputs (the audio menu's « Input »).
                Text(L("inputs.card", card))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if snap.inputsState == .stabilising {
                // A Bluetooth microphone: the system is switching the headset to its call profile.
                Text(L("inputs.stabilising"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if snap.inputsSeparateUnnamed {
                // AirPods and the like with no microphone to be found: the engine refuses them.
                Text(L("inputs.separateDevice"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button(L("inputs.enable")) {
                    failure = viewModel.enableRecordInputs()
                    tick()
                }
                .help(L("inputs.enable.help"))
            }
            if let failure {
                Text(L("inputs.openFailed", AudioSettingsMenu.refusalWords(failure)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if snap.inputsState == .failed, let why = snap.inputsMessage {
                // The opening failed after the click (a Bluetooth microphone that never came).
                Text(L("inputs.openFailed", AudioSettingsMenu.refusalWords(why)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }

    // MARK: Open

    /// The rows as shown, top to bottom: every pair, then every mono. What ⇧ ranges and the arrows walk.
    private var orderedRows: [InputRef] { stereoRows + monoRows }
    private var monoRows: [InputRef] { viewModel.visibleRecordInputs.filter { !$0.isStereo } }
    private var stereoRows: [InputRef] { viewModel.visibleRecordInputs.filter(\.isStereo) }

    private var list: some View {
        let monos = monoRows, pairs = stereoRows
        return ScrollViewReader { proxy in WithPerceptionTracking {
            ScrollView {
                // A VStack and not a LazyVStack: a rectangle that is not built cannot anchor its popup (`input.strip`,
                // a popup opened by a script) nor take a drop; a card has a few dozen inputs at most.
                VStack(spacing: 0) {
                    // The MIDI inputs ABOVE the card's (@see MidiInputsSection).
                    MidiInputsSection(viewModel: viewModel, focusList: { listFocused = true })
                    if !pairs.isEmpty {
                        sectionHeader(L("inputs.section.stereo"))
                        ForEach(pairs, id: \.self) { ref in WithPerceptionTracking { row(ref) } }
                    }
                    if !monos.isEmpty {
                        sectionHeader(L("inputs.section.mono"))
                        ForEach(monos, id: \.self) { ref in WithPerceptionTracking { row(ref) } }
                    }
                    // Chains whose input is not on the card now (a smaller card, a pair taken apart): kept, greyed.
                    let absent = absentAudioChains
                    if !absent.isEmpty {
                        sectionHeader(L("inputs.section.absent"))
                        ForEach(absent, id: \.key) { item in WithPerceptionTracking { absentRow(key: item.key, count: item.count) } }
                    }
                    // The void under the rows: a click there empties the selection and ends a rename
                    // (committing it), like a click on the canvas. Not an ancestor gesture, which would
                    // also fire over the field.
                    Color.clear.frame(height: 60).contentShape(Rectangle())
                        .onTapGesture { clickVoid() }
                }
            }
            // The void below the 60 pt spacer, when the rows do not fill the panel: behind the rows, so
            // a row or its field still gets its own click first.
            .background(Color.clear.contentShape(Rectangle()).onTapGesture { clickVoid() })
            .focusable()
            .focused($listFocused)
            // The timeline's key monitor must let ↑ / ↓ through while this list holds them, and take
            // them back the moment it does not (@see `KeyboardClaim`).
            .onChangeCompat(of: listFocused) { _, f in
                if f { KeyboardClaim.shared.claim(.inputs) } else { KeyboardClaim.shared.release(.inputs) }
            }
            .onKeyPressCompat(keys: [.upArrow, .downArrow], focused: listFocused) { press in
                step(press.key == .upArrow ? -1 : 1, extend: press.modifiers.contains(.shift), proxy: proxy)
                return .handled
            }
        } }
    }

    /// The FX chains of inputs that are not listed now: (key, number of cards), in key order.
    private var absentAudioChains: [(key: String, count: Int)] {
        let listed = Set(viewModel.visibleRecordInputs.map(\.key))
        return viewModel.inputChains.audio
            .filter { !$0.value.isEmpty && !listed.contains($0.key) }
            .sorted { $0.key < $1.key }
            .map { (key: $0.key, count: EditViewModel.flattenLeaves($0.value.plugins).count) }
    }

    private func absentRow(key: String, count: Int) -> some View {
        let name = InputChains.inputRef(forKey: key).map { viewModel.inputName($0) } ?? key
        return DormantInputStrip(glyph: .number(key), name: name, detail: "FX \(count)")
            .padding(.horizontal, InputRowStyle.horizontalPadding).padding(.vertical, InputRowStyle.stripSpacing / 2)
            .contextMenu {
                Button(L("inputs.fx.removeAll")) { viewModel.clearAudioInputChain(key: key) }
            }
    }

    /// A section's title: the zones' (the synoptic's) small grey semibold.
    private func sectionHeader(_ title: String) -> some View {
        VStack(spacing: 0) {
            sectionTitle(title)
            Divider()
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, InputRowStyle.horizontalPadding + 2).padding(.top, 8).padding(.bottom, 4)
    }

    // MARK: Selecting

    /// A click on a row (or on its name with ⌘ / ⇧): the modifiers read at the click.
    private func select(_ ref: InputRef) {
        let flags = NSEvent.modifierFlags
        selection = ListClickSelection.apply(current: selection, clicked: ref, ordered: orderedRows,
                                             shift: flags.contains(.shift), command: flags.contains(.command))
    }

    private func clickVoid() {
        viewModel.renamingInput = nil
        selection = []
        listFocused = true
    }

    /// ↑ / ↓ (`delta` -1 / +1), ⇧ extending: the selection moves and the list follows it.
    private func step(_ delta: Int, extend: Bool, proxy: ScrollViewProxy) {
        let ordered = orderedRows
        let next = ListClickSelection.move(current: selection, delta: delta, ordered: ordered, extend: extend)
        if next != selection { selection = next }
        if let i = ListClickSelection.edge(of: next, delta: delta, ordered: ordered) {
            proxy.scrollTo(ordered[i])
        }
    }

    private func row(_ ref: InputRef) -> some View {
        let source = RecordSource.audio(ref)
        let isOpen = viewModel.openInputStrip == source
        let heard = monitored.contains(ref)
        return InputStrip(
            tint: viewModel.mainStemColor,
            name: viewModel.inputName(ref),
            // ⌘R on a rectangle whose popup is closed; with the popup open the field is its header's.
            isRenaming: viewModel.renamingInput == ref && !isOpen,
            onRename: { value in
                if let value { viewModel.renameInput(ref, to: value) }
                if viewModel.renamingInput == ref { viewModel.renamingInput = nil }
            },
            badges: viewModel.inputStripBadges(source),
            isSelected: selection.contains(ref),
            isOpen: isOpen,
            isDropTarget: dropTarget == source,
            heard: heard,
            listenHelp: L("inputs.monitor.help"),
            listenDelay: { viewModel.monitorDelay(of: ref) },
            nameHelp: L("inputs.rename.help"),
            onListen: {
                _ = viewModel.setInputMonitor(ref, on: !heard)
                tick()
            },
            leading: { InputStripGlyphView(glyph: .number(ref.key)) },
            gain: { monitorGainBox(ref, heard: heard) },
            meter: { vuBars(ref) }
        )
        // The rectangle is dragged onto the timeline to make a recording zone, or onto a group to give it
        // this input (@see RecordZonePlanner, InputDragSession).
        .onDrag { InputDragSession.shared.begin(sources: viewModel.draggedSources(startingFrom: .audio(ref))) }
        .onTapGesture {
            listFocused = true
            viewModel.renamingInput = nil
            // A plain click on a card input lets go of the MIDI rows (⌘ / ⇧ keep them for a mixed drag).
            let flags = NSEvent.modifierFlags
            if !flags.contains(.command) && !flags.contains(.shift) { viewModel.selectedMidiInputs = [] }
            select(ref)
            viewModel.applyInputStripClick(source, shift: flags.contains(.shift), command: flags.contains(.command))
        }
        .contextMenu { WithPerceptionTracking { contextMenu(for: ref) } }
        // An effect (or a whole chain's card) dropped on the rectangle joins the input's chain; the popup is not opened by
        // it (@see PluginStripDropDelegate, EditViewModel.acceptPluginDrop).
        .onDrop(of: [.plainText], delegate: PluginStripDropDelegate(
            hintKey: "input:\(ref.key)", viewModel: viewModel,
            host: { viewModel.ensureAudioInputHost(ref) },
            onHover: { hovered in
                if hovered { dropTarget = source } else if dropTarget == source { dropTarget = nil }
            }))
        .popover(isPresented: Binding(
            // `isOpen` was read above, in the tracked row: this `get` runs outside the body's tracking on macOS 12/13.
            get: { isOpen },
            set: { if !$0 && viewModel.openInputStrip == source { viewModel.openInputStrip = nil } }
        ), arrowEdge: .trailing) {
            WithPerceptionTracking { InputStripPopup(viewModel: viewModel, source: source) }
        }
        .padding(.horizontal, InputRowStyle.horizontalPadding).padding(.vertical, InputRowStyle.stripSpacing / 2)
        .id(ref)
    }

    /// The input's level, under its name (@see InputRowStyle): one bar for a mono, two thin ones (left over right) for a
    /// pair — the plugin cards' bar, on the same scale (red past 0 dBFS).
    @ViewBuilder
    private func vuBars(_ ref: InputRef) -> some View {
        if ref.isStereo {
            VStack(spacing: 1) {
                VULevelBar(level: Double(channelLevel(ref.first)))
                VULevelBar(level: Double(channelLevel(ref.first + 1)))
            }
        } else {
            VULevelBar(level: Double(channelLevel(ref.first)), height: 3)
        }
    }

    /// The listening level of the input, in dB (@see InputMonitorGainBox).
    private func monitorGainBox(_ ref: InputRef, heard: Bool) -> some View {
        InputMonitorGainBox(value: viewModel.inputMonitorGain(ref), heard: heard,
                            onChange: { _ = viewModel.setInputMonitorGain(ref, db: $0); tick() })
    }

    /// The right-click menu: it acts on the selection when the row belongs to it, else on the row alone.
    @ViewBuilder
    private func contextMenu(for ref: InputRef) -> some View {
        let target = selection.contains(ref) ? Array(selection) : [ref]
        // Both always there, greyed with their reason (I-SYS-24); the pairs are fixed while a recording runs.
        let first = InputPairing.pairableFirst(target).flatMap { viewModel.recordInputs.pairs.contains($0) ? nil : $0 }
        let pairs = target.filter(\.isStereo)
        let locked = viewModel.inputPairsLocked
        Button(L("inputs.pair")) {
            guard let first else { return }
            viewModel.pairInputs(first: first)
            selection = []
        }
        .disabled(first == nil || locked)
        .help(locked ? L("inputs.pair.refused.recording") : first == nil ? L("inputs.pair.refused") : "")
        Button(L("inputs.unpair")) {
            for pair in pairs { viewModel.unpairInputs(first: pair.first) }
            selection.subtract(pairs)
        }
        .disabled(pairs.isEmpty || locked)
        .help(locked ? L("inputs.pair.refused.recording") : pairs.isEmpty ? L("inputs.unpair.refused") : "")
    }

    // MARK: Reading the engine

    private func channelLevel(_ channel: Int) -> Float {
        channel < levels.count ? levels[channel] : 0
    }

    private func tick() {
        guard let engine = viewModel.engine, engine.audioInputsOpen() else {
            if open { open = false }
            if !levels.isEmpty { levels = [] }
            if !monitored.isEmpty { monitored = [] }
            if !selection.isEmpty { selection = [] }
            return
        }
        if !open { open = true; failure = nil }
        let peaks = engine.audioInputPeaksDb()
        var next = levels
        if next.count != peaks.count { next = Array(repeating: 0, count: peaks.count) }
        for (i, db) in peaks.enumerated() {
            let raw = Float(VUScale.fraction(db.doubleValue))
            next[i] = VUBallistics.smoothed(previous: next[i], raw: raw)
        }
        levels = next
        let heard = Set(viewModel.monitoredInputs)
        if heard != monitored { monitored = heard }
        // A selection that no longer lists (a pairing swallowed it) is dropped.
        let listed = Set(viewModel.visibleRecordInputs)
        if !selection.isSubset(of: listed) { selection = selection.intersection(listed) }
    }
}
