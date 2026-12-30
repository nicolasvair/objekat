import Perception
import SwiftUI
import Combine
import UniformTypeIdentifiers

/// The input groups, at the TOP of the Inputs tab (I-MID-07, I-MID-16): one rectangle per group, like an input's — its name,
/// its meter (the loudest of its inputs), its speaker, its level, its effects behind a click — with a chevron that shows its
/// inputs, set in under it. Each of those has its own name, effects, speaker and level, independent of the list below.
///
/// A group dragged onto the timeline makes a group of recording zones; an input of a group, a zone (@see
/// EditViewModel+InputGroups). The selection is apart from the list's: a click in one lets go of the other.
struct InputGroupsSection: View {
    @Perception.Bindable var viewModel: EditViewModel
    /// The meters of the card's channels and the notes seen on each MIDI input, read by the panel: the engine clears them
    /// when they are read, so one reader serves both lists.
    let levels: [Float]
    let activity: [String: Int]
    var focusList: () -> Void = {}

    /// Smoothed level of the instrument of each MIDI input heard in a group, by its chain's host.
    @State private var instrumentLevels: [UUID: Float] = [:]
    @State private var metered: [UUID] = []
    @State private var dropTarget: InputSlot? = nil
    @State private var poll = Timer.publish(every: 0.07, on: .main, in: .common).autoconnect()
    private static let meterOwner = "inputs.groups"
    /// How far the inputs of a group are set in.
    private static let inset: CGFloat = 14

    private var groups: [InputGroup] { viewModel.inputChains.groups }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        Group {
            if !groups.isEmpty {
                VStack(spacing: 0) {
                    InputSectionHeader(title: L("inputs.section.groups"))
                    ForEach(groups) { group in WithPerceptionTracking {
                        row(InputSlot(group: group.id), in: group)
                        if viewModel.openInputGroups.contains(group.id) {
                            ForEach(group.inputs, id: \.self) { source in WithPerceptionTracking {
                                row(InputSlot(group: group.id, source: source), in: group).padding(.leading, Self.inset)
                            } }
                        }
                    } }
                }
            }
        }
        .onReceive(poll) { _ in tick() }
        .onDisappear {
            if !metered.isEmpty { viewModel.setMidiInstrumentMetering(owner: Self.meterOwner, ids: []); metered = [] }
        }
    }

    private func row(_ slot: InputSlot, in group: InputGroup) -> some View {
        // Read here, tracked: the popover's `get` runs outside the body's tracking on macOS 12/13.
        let isOpen = viewModel.openInputStrip == slot
        let heard = viewModel.isGroupInputHeard(slot)
        let canListen = slot.source == nil
            ? group.inputs.contains { viewModel.groupInputRefusal(InputSlot(group: group.id, source: $0)) == nil }
            : viewModel.groupInputRefusal(slot) == nil
        return InputStrip(
            tint: viewModel.mainStemColor,
            name: viewModel.inputSlotName(slot),
            isRenaming: viewModel.renamingInput == slot && !isOpen,
            onRename: { value in
                if let value { viewModel.renameInput(slot, to: value) }
                if viewModel.renamingInput == slot { viewModel.renamingInput = nil }
            },
            badges: viewModel.inputStripBadges(slot),
            isSelected: viewModel.selectedGroupSlots.contains(slot),
            isOpen: isOpen,
            isDropTarget: dropTarget == slot,
            heard: heard,
            canListen: canListen,
            listenHelp: slot.source == nil ? L("inputs.group.monitor.help") : L("inputs.monitor.help"),
            latency: { viewModel.inputLatencyTip(viewModel.monitorDelay(ofGroupInput: slot)) },
            nameHelp: viewModel.canRenameInput(slot) ? L("inputs.rename.help") : "",
            onListen: { viewModel.setGroupInputMonitor(slot, on: !heard) },
            leading: { leading(slot) },
            gain: {
                InputMonitorGainBox(value: viewModel.groupInputGains[slot] ?? 0, heard: heard || anyHeard(slot),
                                    onChange: { viewModel.setGroupInputGain(slot, db: $0) })
            },
            meter: { meter(slot, in: group) }
        )
        .onDrag { InputDragSession.shared.begin(viewModel.draggedInputs(startingFrom: slot)) }
        .onTapGesture { click(slot) }
        .contextMenu { WithPerceptionTracking { contextMenu(for: slot, in: group) } }
        .onDrop(of: [.plainText], delegate: PluginStripDropDelegate(
            hintKey: "input:\(group.id)\(slot.source.map { InputChains.key($0) } ?? "")", viewModel: viewModel,
            host: { viewModel.ensureInputHost(slot) },
            onHover: { hovered in
                if hovered { dropTarget = slot } else if dropTarget == slot { dropTarget = nil }
            }))
        .popover(isPresented: Binding(
            get: { isOpen },
            set: { if !$0 && viewModel.openInputStrip == slot { viewModel.openInputStrip = nil } }
        ), arrowEdge: .trailing) {
            WithPerceptionTracking { InputStripPopup(viewModel: viewModel, slot: slot) }
        }
        .padding(.horizontal, InputRowStyle.horizontalPadding).padding(.vertical, InputRowStyle.stripSpacing / 2)
    }

    private func anyHeard(_ slot: InputSlot) -> Bool {
        slot.source == nil && viewModel.heardGroupInputs.contains { $0.group == slot.group }
    }

    @ViewBuilder
    private func leading(_ slot: InputSlot) -> some View {
        switch slot.source {
        case .audio(let ref)?: InputStripGlyphView(glyph: .number(ref.key))
        case .midi?: InputStripGlyphView(glyph: .keys)
        case nil:
            let open = slot.group.map { viewModel.openInputGroups.contains($0) } ?? false
            Button {
                guard let id = slot.group else { return }
                if open { viewModel.openInputGroups.remove(id) } else { viewModel.openInputGroups.insert(id) }
            } label: {
                Image(systemName: open ? "chevron.down" : "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: InputRowStyle.leadingWidth, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(open ? L("inputs.group.close.help") : L("inputs.group.open.help"))
        }
    }

    // MARK: Meters

    private func level(_ channel: Int) -> Double { channel < levels.count ? Double(levels[channel]) : 0 }

    private func level(_ source: RecordSource, in group: InputGroup) -> Double {
        switch source {
        case .audio(let ref): return ref.channels.map { level($0) }.max() ?? 0
        case .midi: return Double(viewModel.inputHostID(InputSlot(group: group.id, source: source)).flatMap { instrumentLevels[$0] } ?? 0)
        }
    }

    @ViewBuilder
    private func meter(_ slot: InputSlot, in group: InputGroup) -> some View {
        switch slot.source {
        case .audio(let ref)? where ref.isStereo:
            VStack(spacing: 1) {
                VULevelBar(level: level(ref.first))
                VULevelBar(level: level(ref.first + 1))
            }
        case .midi(let ref)?:
            MidiActivityMeter(activity: viewModel.resolvedMidiInput(ref).map { (activity[$0.id] ?? 0) > 0 } ?? false,
                              level: viewModel.inputHostID(slot).flatMap { instrumentLevels[$0] }.map { Double($0) })
        case let source?:
            VULevelBar(level: level(source, in: group), height: 3)
        case nil:
            VULevelBar(level: group.inputs.map { level($0, in: group) }.max() ?? 0, height: 3)
        }
    }

    private func tick() {
        let heard = viewModel.heardGroupInputs.compactMap { slot -> (host: UUID, plugin: UUID)? in
            guard case .midi? = slot.source, let host = viewModel.inputHostID(slot), let plugin = viewModel.inputInstrument(host) else { return nil }
            return (host, plugin.id)
        }.sorted { $0.host.uuidString < $1.host.uuidString }
        let ids = heard.map(\.plugin)
        if ids != metered { viewModel.setMidiInstrumentMetering(owner: Self.meterOwner, ids: ids); metered = ids }
        var next: [UUID: Float] = [:]
        for h in heard {
            next[h.host] = VUBallistics.smoothed(previous: instrumentLevels[h.host] ?? 0,
                                                 raw: Float(viewModel.pluginAudioLevel(objectID: h.host, pluginID: h.plugin)))
        }
        if next != instrumentLevels { instrumentLevels = next }
    }

    // MARK: Clicks

    private func click(_ slot: InputSlot) {
        focusList()
        viewModel.renamingInput = nil
        let flags = NSEvent.modifierFlags
        let shift = flags.contains(.shift), command = flags.contains(.command)
        viewModel.selectedRecordInputs = []; viewModel.selectedMidiInputs = []
        viewModel.selectedGroupSlots = ListClickSelection.apply(current: viewModel.selectedGroupSlots, clicked: slot,
                                                                ordered: viewModel.shownGroupSlots, shift: shift, command: command)
        viewModel.applyInputStripClick(slot, shift: shift, command: command)
    }

    @ViewBuilder
    private func contextMenu(for slot: InputSlot, in group: InputGroup) -> some View {
        let locked = viewModel.isRecording
        if slot.source == nil {
            Button(L("menu.context.disbandGroup")) { viewModel.ungroupInputs(group.id) }
                .disabled(locked)
                .help(locked ? L("inputs.pair.refused.recording") : "")
        } else if case .audio(let ref)? = slot.source {
            // The pairs of this group alone (I-MID-08): the list keeps its own.
            let selected = viewModel.selectedGroupSlots
            let target = selected.contains(slot) ? group.audioInputs.filter { selected.contains(InputSlot(group: group.id, source: .audio($0))) } : [ref]
            InputPairMenu(first: InputPairing.pairableFirst(target), pairs: target.filter(\.isStereo), locked: locked,
                          pair: { viewModel.pairInputs(first: $0, in: group.id) },
                          unpair: { for pair in $0 { viewModel.unpairInputs(first: pair.first, in: group.id) } })
        }
    }
}

/// « Link as stereo » and « Remove the pair », in the list and in a group: always there, greyed with their reason (I-SYS-24).
struct InputPairMenu: View {
    let first: Int?
    let pairs: [InputRef]
    let locked: Bool
    let pair: (Int) -> Void
    let unpair: ([InputRef]) -> Void

    var body: some View {
        Button(L("inputs.pair")) { if let first { pair(first) } }
            .disabled(first == nil || locked)
            .help(locked ? L("inputs.pair.refused.recording") : first == nil ? L("inputs.pair.refused") : "")
        Button(L("inputs.unpair")) { unpair(pairs) }
            .disabled(pairs.isEmpty || locked)
            .help(locked ? L("inputs.pair.refused.recording") : pairs.isEmpty ? L("inputs.unpair.refused") : "")
    }
}

/// « Group » on the rows of the list: it takes the selection when the row is part of it.
struct InputGroupMenuItem: View {
    let viewModel: EditViewModel
    let row: RecordSource

    var body: some View { WithPerceptionTracking {
        let sources = viewModel.draggedSources(startingFrom: row)
        let locked = viewModel.isRecording
        Button(L("inputs.group")) { viewModel.groupInputs(sources) }
            .disabled(sources.count < 2 || locked)
            .help(locked ? L("inputs.pair.refused.recording") : sources.count < 2 ? L("inputs.group.refused") : "")
    } }
}

/// A section's title in the Inputs tab: small, grey, semibold.
struct InputSectionHeader: View {
    let title: String

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, InputRowStyle.horizontalPadding + 2).padding(.top, 8).padding(.bottom, 4)
            Divider()
        }
    }
}
