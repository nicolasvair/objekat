import SwiftUI
import AppKit
import Perception
import UniformTypeIdentifiers

// MARK: - The synoptic in Image mode
//
// The same `SynopticView` as the sound's, fed with the object's image chain instead of its plugin chain,
// and wired with the SAME gestures under the same rules (@see SynopticBoundView): cards with on/off and ✕
// (a card in the selection speaks for the whole selection), a double click that opens the effect's
// settings, a drag that reorders (⌥ = an independent copy), a parallel branch out of a '+' (a drag
// down-right) or from a card's menu, a gain and a mute per branch. Everything the sound has and a picture
// does not (sends, stems, mix, width, VU, instruments) is simply not wired, so the view does not draw it.
// A drag never leaves the object: an image effect is not a plugin, and another chain would not know it.

struct VideoSynopticView: View {
    var viewModel: EditViewModel
    let objectID: UUID
    /// The visible size of the parent's scroll view: a marquee may begin in the empty room round the chain.
    var embeddedViewport: CGSize? = nil

    /// The view-model's, as the sound's: ⌫ then takes these cards and not the object.
    private var selection: Set<UUID> {
        get { viewModel.selectedPluginHostID == objectID && viewModel.selectionIsImage ? viewModel.selectedPluginIDs : [] }
        nonmutating set { viewModel.setPluginSelection(newValue, host: objectID, isImage: true) }
    }
    @State private var selectedInstrumentID: UUID? = nil
    /// The '+' clicked: the picker is open on it (the sound's `activeSheet = .insert`).
    @State private var insertion: VideoEffectInsertion? = nil
    /// The effect the picker has just laid: its window opens once the sheet is GONE. A panel that takes the key
    /// while the sheet is still leaving may keep it attached, unseen, and the main window then hears no click.
    @State private var laid: UUID? = nil

    var body: some View {
        WithPerceptionTracking { content }
            .sheet(item: $insertion, onDismiss: {
                guard let fx = laid else { return }
                laid = nil
                VideoEffectEditorWindow.show(viewModel: viewModel, objectID: objectID, effectID: fx, isNew: true)
            }) { place in
                VideoEffectPickerSheet(title: L("video.fx.sheet.add"), dismiss: { insertion = nil }) { choice in
                    switch choice {
                    case .kind(let kind):   laid = viewModel.addVideoEffect(kind, to: objectID, into: place.location, at: place.index)
                    case .shader(let language):
                        laid = viewModel.addVideoEffect(.shader, language: language, to: objectID, into: place.location, at: place.index)
                    case .model(let model): laid = viewModel.addShaderModel(model, to: objectID, into: place.location, at: place.index)
                    }
                }
            }
    }

    private var content: some View {
        let chain = viewModel.videoEffects(of: objectID)
        _ = ExtensionRegistry.shared.languagesRevision     // a coded card follows its language
        let (root, locations) = Self.build(chain, objectID: objectID)
        let id = objectID
        let vm = viewModel
        // A drop target of the view → a place of the chain (the sound's `dropSite`, without bins).
        let place: (SynopticDropTarget) -> (SeriesLocation, Int)? = { target in
            let chain = vm.videoEffects(of: id)
            switch target {
            case .series(let seriesID, let index): return locations[seriesID].map { ($0, index) }
            case .beforeCard(let cardID):          return VideoEffectChain.locate(cardID, in: chain)
            case .blockEnd:                        return nil
            }
        }
        // What a card in the hand carries: the selection when it was taken from it, in reading order.
        let carried: (UUID) -> [UUID] = { fx in
            guard selection.contains(fx) else { return [fx] }
            let order = Self.readingOrder(vm.videoEffects(of: id))
            return order.filter { selection.contains($0) }
        }
        let targets: (UUID) -> Set<UUID> = { fx in selection.contains(fx) ? selection : [fx] }
        // The picture's own file: speed, reversal and loop, by the same commands as a sound's. A group has none.
        let file = vm.find(id: id).flatMap { o in
            o.isPicture ? SynopticAudioFile(speedRatio: o.speedRatio, baseBPM: o.baseBPM, isReversed: o.isReversed,
                                            isLooping: o.loopEnabled, isPicture: true) : nil
        }
        let time = SynopticTimeCommands(viewModel: vm, objectID: id)
        return SynopticView(
            root: root, selection: Binding(get: { selection }, set: { selection = $0 }), selectedInstrumentID: $selectedInstrumentID,
            scrolls: false,
            embeddedViewport: embeddedViewport,
            audioFile: file,
            actions: SynopticActions(
                onOpenEditor: { fx in VideoEffectEditorWindow.show(viewModel: vm, objectID: id, effectID: fx) },
                onToggleBypass: { fx in vm.toggleVideoEffects(targets(fx), of: id) },
                onRemove: { fx in
                    let gone = targets(fx)
                    vm.removeVideoEffects(gone, from: id)
                    selection.subtract(gone)
                    gone.forEach { VideoEffectEditorWindow.close(effectID: $0) }
                },
                // A click on a '+': the picker, the chosen effect laid there and its settings opened.
                onInsertSeries: { seriesID, index in
                    guard let loc = locations[seriesID] else { return }
                    insertion = VideoEffectInsertion(location: loc, index: index)
                },
                onBranch: { request in
                    let made: [UUID]?
                    switch request {
                    case .plus(let seriesID, let index):
                        guard let loc = locations[seriesID] else { return }
                        made = vm.branchVideoEffects(id, location: loc, at: index, selection: selection)
                    case .plugin(let fx):
                        made = vm.branchVideoEffects(id, around: fx, selection: selection)
                    }
                    if made == nil { vm.refuse(L("refusal.branch")) }
                },
                dragProvider: { fx in
                    let payload = PluginDragPayload(sourceObjectID: id, pluginID: fx, pluginIDs: carried(fx))
                    PluginDragSession.shared.begin(payload)
                    let data = (try? JSONEncoder().encode(payload)) ?? Data()
                    let provider = NSItemProvider()
                    provider.registerDataRepresentation(forTypeIdentifier: UTType.plainText.identifier,
                                                         visibility: .all) { completion in
                        completion(data, nil); return nil
                    }
                    return provider
                },
                dropOutcome: { target, flags in
                    guard let payload = PluginDragSession.shared.current else { return nil }
                    return Self.outcome(payload, objectID: id, target: target, flags: flags,
                                        place: place(target))
                },
                onDrop: { target, payload, flags in
                    guard case .move = Self.outcome(payload, objectID: id, target: target, flags: [],
                                                     place: place(target)),
                          let (loc, index) = place(target) else { return }
                    if flags.contains(.option) {
                        if let copies = vm.copyVideoEffects(payload.ids, of: id, to: loc, at: index) {
                            selection = Set(copies)
                        }
                    } else {
                        vm.moveVideoEffects(payload.ids, of: id, to: loc, at: index)
                    }
                },
                onSetVoiceGain: { blockID, vi, dB in vm.setVideoVoiceGain(id, blockID: blockID, voiceIndex: vi, dB: dB) },
                onRemoveVoice: { blockID, vi in vm.removeVideoVoice(id, blockID: blockID, voiceIndex: vi) },
                onSetVoiceMute: { blockID, vi, muted in
                    vm.edit { vm.setVideoVoiceMute(id, blockID: blockID, voiceIndex: vi, muted: muted) }
                },
                onBeginGainEdit: { vm.pushUndo() },
                onSetSpeed: time.onSetSpeed,
                onSetBaseBPM: time.onSetBaseBPM,
                onToggleReverse: time.onToggleReverse,
                onToggleLoop: time.onToggleLoop,
                onBeginSpeedEdit: { vm.pushUndo() }))
    }

    /// What a release would do: a move (⌥: a copy) within this object's chain, refused otherwise.
    private static func outcome(_ payload: PluginDragPayload, objectID: UUID, target: SynopticDropTarget,
                                flags: NSEvent.ModifierFlags, place: (SeriesLocation, Int)?) -> PluginDropOutcome {
        guard payload.sourceObjectID == objectID else { return .refuse("an image effect stays on its object") }
        if case .beforeCard(let id) = target, payload.ids.contains(id) { return .refuse("dropped on itself") }
        guard place != nil else { return .refuse("no such place in the chain") }
        return flags.contains(.option) ? .copy : .move
    }

    /// Every entry's id, depth first — the chain's reading order (a selection is carried in it).
    nonisolated private static func readingOrder(_ chain: [VideoEffect]) -> [UUID] {
        chain.flatMap { e in [e.id] + (e.rack?.voices.flatMap(readingOrder) ?? []) }
    }

    /// A shader card also says what its code makes of it.
    private static func cardName(_ e: VideoEffect) -> String {
        guard e.kind == .shader else { return L(e.kind.labelKey) }
        return e.shownName + " · " + L(e.shader?.isSource == true ? "video.fx.shader.source" : "video.fx.shader.effect")
    }

    /// The card's language is not there: greyed, whatever its own switch says.
    private static func isAbsent(_ e: VideoEffect) -> Bool { e.kind == .shader && e.shader?.reader == nil }

    private static func warning(_ e: VideoEffect) -> String? {
        guard e.kind == .shader, let shader = e.shader else { return nil }
        if shader.reader == nil { return L("video.fx.shader.absent", ShaderLanguage.name(shader.languageID)) }
        return shader.isMistaken ? L("video.fx.shader.card.error") : nil
    }

    /// The chain as the signal view draws it, and where each of its series is (the sound's
    /// `SynopticMapping.build`, the same branch ids).
    static func build(_ chain: [VideoEffect], objectID: UUID) -> (SynopticNode, [UUID: SeriesLocation]) {
        var locations: [UUID: SeriesLocation] = [:]
        func series(_ entries: [VideoEffect], id: UUID, location: SeriesLocation) -> SynopticNode {
            locations[id] = location
            return SynopticNode(id: id, kind: .series(entries.map { e in
                guard let r = e.rack else {
                    return SynopticNode(id: e.id, kind: .plugin(SynopticPlugin(
                        id: e.id, name: cardName(e), category: .distortion,
                        isEnabled: e.isEnabled, isBuiltIn: true,
                        formatLabel: L("video.fx.mode.image"), color: .gray,
                        greyedByBlock: isAbsent(e), warning: warning(e))))
                }
                let gains = ParallelVoices.paddedGains(r.wetDb, count: r.voices.count)
                let mutes = ParallelVoices.paddedMutes(r.voiceMutes, count: r.voices.count)
                return SynopticNode(id: e.id, kind: .parallel(r.voices.enumerated().map { vi, voice in
                    var node = series(voice, id: SynopticMapping.voiceSeriesID(blockID: e.id, voiceIndex: vi),
                                      location: .voice(blockID: e.id, voiceIndex: vi))
                    node.voiceGainDb = gains[vi]
                    node.voiceMuted = mutes[vi]
                    return node
                }))
            }))
        }
        let root = series(chain, id: objectID, location: .root)
        return (root, locations)
    }
}

/// Where the picker's choice lands.
struct VideoEffectInsertion: Identifiable {
    let location: SeriesLocation
    let index: Int
    var id: String { "\(location.key)#\(index)" }
}

// MARK: - The time of a file

/// What the file's zone sets on a clip, a sound or a picture: speed, base tempo, reversal, loop.
@MainActor
struct SynopticTimeCommands {
    let viewModel: EditViewModel
    let objectID: UUID

    var onSetSpeed: (Double) -> Void { { viewModel.updateSpeed(id: objectID, ratio: $0) } }
    var onSetBaseBPM: (Double?) -> Void { { bpm in viewModel.edit { viewModel.updateBaseBPM(id: objectID, bpm: bpm) } } }
    var onToggleReverse: () -> Void { {
        let on = !(viewModel.find(id: objectID)?.isReversed ?? false)
        viewModel.edit { viewModel.updateReversed(id: objectID, reversed: on) }
    } }
    var onToggleLoop: () -> Void { {
        let on = !(viewModel.find(id: objectID)?.loopEnabled ?? false)
        viewModel.edit { viewModel.updateLoopEnabled(id: objectID, enabled: on) }
    } }
}

// MARK: - The effect's settings

/// One small floating window per open effect, like a plugin's editor.
@MainActor
enum VideoEffectEditorWindow {
    private static var panels: [UUID: NSPanel] = [:]
    /// The Transforms among them, the last one shown at the end: the preview carries its handles.
    private static var transforms: [(object: UUID, effect: UUID)] = [] {
        didSet { VideoPreviewWindow.shared.syncHandles() }
    }
    static var openTransform: (object: UUID, effect: UUID)? { transforms.last }

    static func show(viewModel: EditViewModel, objectID: UUID, effectID: UUID, isNew: Bool = false) {
        guard let effect = viewModel.videoEffect(effectID, of: objectID), !effect.isContainer else { return }
        if effect.kind == .transform { transforms = transforms.filter { $0.effect != effectID } + [(objectID, effectID)] }
        if let p = panels[effectID] { p.makeKeyAndOrderFront(nil); return }
        let height: CGFloat = effect.kind == .curves ? 420 : effect.kind == .lut ? 130 : effect.kind == .datamosh ? 230 : 200
        let shader = effect.kind == .shader
        let panel = NSPanel(contentRect: shader ? NSRect(x: 0, y: 0, width: 460, height: 360)
                                               : NSRect(x: 0, y: 0, width: 320, height: height),
                            styleMask: shader ? [.titled, .closable, .utilityWindow, .resizable]
                                             : [.titled, .closable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = effect.shownName
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: VideoEffectEditorView(
            viewModel: viewModel, objectID: objectID, effectID: effectID,
            writing: ShaderWriting(viewModel: viewModel, objectID: objectID, effectID: effectID), isNew: isNew))
        if shader { panel.contentMinSize = NSSize(width: 360, height: 220) }
        panel.addTitlebarAccessoryViewController(EditorLockButton.accessory(viewModel: viewModel, editor: effectID))
        viewModel.noteEditorBirthScreen(effectID)
        panel.setFrameOrigin(viewModel.lockedEditorOrigin(effectID, size: panel.frame.size)
                             ?? viewModel.editorBirthOrigin(effectID, size: panel.frame.size))
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel,
                                               queue: .main) { _ in
            MainActor.assumeIsolated {
                _ = panels.removeValue(forKey: effectID)
                transforms.removeAll { $0.effect == effectID }
            }
        }
        panels[effectID] = panel
        panel.makeKeyAndOrderFront(nil)
        viewModel.lockedEditorDidAppear(effectID)
    }

    static func close(effectID: UUID) {
        panels[effectID]?.close()
    }

    /// Every effect window — a bare Esc closes them with the plugin editors (@see closeAllPluginEditors).
    static var openIDs: [UUID] { Array(panels.keys) }

    static func window(_ effectID: UUID) -> NSWindow? { panels[effectID] }

    static func owns(_ window: NSWindow?) -> Bool { panels.values.contains { $0 === window } }

    static func closeAll(except kept: Set<UUID> = []) {
        for (id, p) in panels where !kept.contains(id) { p.close() }
    }
}

private struct VideoEffectEditorView: View {
    var viewModel: EditViewModel
    let objectID: UUID
    let effectID: UUID
    /// The typing of a shader code; idle for the other effects.
    let writing: ShaderWriting
    let isNew: Bool

    var body: some View { WithPerceptionTracking { content } }

    @ViewBuilder private var content: some View {
        if let effect = viewModel.videoEffect(effectID, of: objectID), effect.kind == .shader {
            VideoShaderEditor(viewModel: viewModel, objectID: objectID, effect: effect, writing: writing,
                             startsInCode: isNew && effect.shader?.name == nil)
                .opacity(effect.isEnabled ? 1 : 0.5)
        } else if let effect = viewModel.videoEffect(effectID, of: objectID) {
            VStack(alignment: .leading, spacing: 8) {
                switch effect.kind {
                case .curves: VideoCurvesEditor(viewModel: viewModel, objectID: objectID, effect: effect)
                case .lut:    VideoLUTPicker(viewModel: viewModel, objectID: objectID, effect: effect)
                default:      EmptyView()
                }
                ForEach(effect.params, id: \.key) { p in
                    VideoEffectParamRow(viewModel: viewModel, objectID: objectID, effect: effect, param: p,
                                        shown: effect.kind == .transform ? VideoTransform.text(p.key, effect.value(p.key))
                                            : "\(Int((effect.value(p.key) * 100).rounded()))")
                }
                if effect.kind == .transform {
                    let isLocked = effect.proportions != nil
                    Button { viewModel.setVideoTransformLocked(effectID, of: objectID, !isLocked) } label: {
                        Label { Text(L("video.fx.transform.lock")) } icon: { Image(systemName: isLocked ? "lock" : "lock.open") }
                    }
                    .buttonStyle(.plain)
                    .help(L(isLocked ? "video.fx.transform.lock.help.on" : "video.fx.transform.lock.help.off"))
                }
                if effect.kind == .datamosh {
                    let reset = effect.moshReset ?? .never
                    HStack {
                        Text(L("video.fx.datamosh.reset")).frame(width: 100, alignment: .leading)
                        Menu(L(reset.labelKey)) {
                            ForEach(VideoMosh.Reset.allCases, id: \.self) { r in
                                Button(L(r.labelKey)) {
                                    viewModel.setVideoEffectMoshReset(effectID, of: objectID, r)
                                }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(14)
            .frame(width: 320)
            .opacity(effect.isEnabled ? 1 : 0.5)
        } else {
            // The effect is gone (an undo, the API): its window goes too. Left with nothing to show, the panel
            // would shrink to 0 × 0 and stay there, unseen, holding the keyboard.
            Color.clear.frame(width: 1, height: 1)
                .onAppear { DispatchQueue.main.async { VideoEffectEditorWindow.close(effectID: effectID) } }
        }
    }
}

/// One knob of an effect: its name, its slider, its value.
struct VideoEffectParamRow: View {
    var viewModel: EditViewModel
    let objectID: UUID
    let effect: VideoEffect
    let param: VideoEffectParam
    /// The value, as it is said.
    let shown: String

    var body: some View { WithPerceptionTracking { content } }

    private var content: some View {
        let ref = ParamRef.videoEffect(effectID: effect.id, key: param.key)
        return HStack {
            Text(verbatim: param.label)
                .lineLimit(1)
                .frame(width: 100, alignment: .leading)
            FineSlider(value: effect.value(param.key), range: 0...1, reset: param.defaultValue,
                       onBegin: {
                           // Touching = grabbing: the parameter becomes the automation band's next row.
                           viewModel.recordAutomationTouch(objectID, ref)
                           viewModel.beginVideoEffectEdit()
                       },
                       onChange: { viewModel.setVideoEffectValue(effect.id, of: objectID, key: param.key, value: $0) })
            .automationLocked(viewModel.isVideoEffectParamAutomated(effect.id, key: param.key, of: objectID))
            Text(verbatim: shown)
                .monospacedDigit()
                .frame(minWidth: 30, alignment: .trailing)
        }
    }
}
