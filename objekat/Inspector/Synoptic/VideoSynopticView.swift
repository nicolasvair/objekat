import SwiftUI
import AppKit
import Perception

// MARK: - The synoptic in Image mode
//
// The same `SynopticView` as the sound's, fed with the object's `videoEffects` instead of its plugin
// chain: a series of cards, with on/off, ✕, the '+' and a double click that opens the effect's
// settings. Everything the sound needs (sends, stems, mix, width, VU) is simply not wired, so the
// view does not draw it. A series only for now: no parallel branch, no drag to reorder.

struct VideoSynopticView: View {
    var viewModel: EditViewModel
    let objectID: UUID

    @State private var selection: Set<UUID> = []
    @State private var selectedInstrumentID: UUID? = nil

    var body: some View { WithPerceptionTracking { content } }

    private var content: some View {
        let effects = viewModel.videoEffects(of: objectID)
        let cards = effects.map { e in
            SynopticNode(id: e.id, kind: .plugin(SynopticPlugin(
                id: e.id, name: L(e.kind.labelKey), category: .distortion,
                isEnabled: e.isEnabled, isBuiltIn: true,
                formatLabel: L("video.fx.mode.image"), color: .purple)))
        }
        let root = SynopticNode(id: objectID, kind: .series(cards))
        let id = objectID
        let vm = viewModel
        return SynopticView(
            root: root, selection: $selection, selectedInstrumentID: $selectedInstrumentID,
            scrolls: false,
            actions: SynopticActions(
                onOpenEditor: { fx in VideoEffectEditorWindow.show(viewModel: vm, objectID: id, effectID: fx) },
                onToggleBypass: { fx in vm.toggleVideoEffect(fx, of: id) },
                onRemove: { fx in
                    vm.removeVideoEffect(fx, from: id)
                    selection.remove(fx)
                    VideoEffectEditorWindow.close(effectID: fx)
                },
                // One kind of effect so far: the '+' lays a Glitch where it was clicked.
                onInsertSeries: { _, index in
                    if let fx = vm.addVideoEffect(.glitch, to: id, at: index) {
                        VideoEffectEditorWindow.show(viewModel: vm, objectID: id, effectID: fx)
                    }
                }))
    }
}

// MARK: - The effect's settings

/// One small floating window per open effect, like a plugin's editor.
@MainActor
enum VideoEffectEditorWindow {
    private static var panels: [UUID: NSPanel] = [:]

    static func show(viewModel: EditViewModel, objectID: UUID, effectID: UUID) {
        if let p = panels[effectID] { p.makeKeyAndOrderFront(nil); return }
        guard let effect = viewModel.videoEffects(of: objectID).first(where: { $0.id == effectID }) else { return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
                            styleMask: [.titled, .closable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = L(effect.kind.labelKey)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: VideoEffectEditorView(
            viewModel: viewModel, objectID: objectID, effectID: effectID))
        panel.center()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { _ = panels.removeValue(forKey: effectID) }
        }
        panels[effectID] = panel
        panel.makeKeyAndOrderFront(nil)
    }

    static func close(effectID: UUID) {
        panels[effectID]?.close()
    }
}

private struct VideoEffectEditorView: View {
    var viewModel: EditViewModel
    let objectID: UUID
    let effectID: UUID

    var body: some View { WithPerceptionTracking { content } }

    @ViewBuilder private var content: some View {
        if let effect = viewModel.videoEffects(of: objectID).first(where: { $0.id == effectID }) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(effect.kind.params, id: \.key) { p in
                    HStack {
                        Text(L(p.labelKey))
                            .frame(width: 100, alignment: .leading)
                        Slider(value: Binding(
                                get: { effect.value(p.key) },
                                set: { viewModel.setVideoEffectValue(effectID, of: objectID, key: p.key, value: $0) }),
                               in: 0...1,
                               onEditingChanged: { began in if began { viewModel.beginVideoEffectEdit() } })
                        Text(verbatim: "\(Int((effect.value(p.key) * 100).rounded()))")
                            .monospacedDigit()
                            .frame(width: 30, alignment: .trailing)
                    }
                }
            }
            .padding(14)
            .frame(width: 320)
            .opacity(effect.isEnabled ? 1 : 0.5)
        }
    }
}
