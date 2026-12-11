import AppKit
import SwiftUI
import Perception

/// The bar at the bottom of a plugin's editor window, on every plugin, on ONE line: on the left the
/// sidechain controls when the plugin has a sidechain input and sits in a chain (@see SidechainControls);
/// on the right the TRIMS around the plugin — each a gain box like everywhere else, and ↔ between them
/// moving both at once (+n in, −n out) — then the COMPENSATION after them, with the GAIN MATCH (=) on its
/// left, which sets it from what was played (@see EditViewModel+Trims). The bar measures only while it is
/// shown; nothing it reads is polled when the window is closed.
struct PluginExpertBar: View {
    let viewModel: EditViewModel
    let plugin: UUID
    /// The chain holding the plugin, for the sidechain controls; nil = found from the plugin.
    var host: UUID? = nil

    static let height: CGFloat = 34

    @State private var playing = false
    @State private var dragAnchor: (input: Float, output: Float)?
    /// ⇧ (fine) pressed or released mid-drag re-anchors instead of jumping (@see FineAdjust).
    @State private var dragFine = FineAdjust()

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        let trims = viewModel.pluginTrims(plugin) ?? (0, 0)
        HStack(spacing: 8) {
            if let chain = host ?? viewModel.chainHost(ofPlugin: plugin),
               viewModel.showsSidechainStrip(host: chain, plugin: plugin) {
                SidechainControls(viewModel: viewModel, host: chain, plugin: plugin)
                    .layoutPriority(1)
            }
            Spacer(minLength: 4)
            trimControls(trims)
            HStack(spacing: 3) {
                matchButton
                compensationBox(viewModel.pluginCompensation(plugin) ?? 0)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1) }
        .onAppear {
            viewModel.setGainMatchMeasuring(pluginID: plugin, true)
        }
        .onDisappear { viewModel.setGainMatchMeasuring(pluginID: plugin, false) }
        .task {
            // ~30 Hz: the transport state and the plugin's own bypass, never a value cached by the model.
            while !Task.isCancelled {
                playing = viewModel.isTransportRunning
                // The plugin's own bypass: nothing is measured while it is on (@see OBJPluginProbe.h).
                viewModel.refreshGainMatchBypass(pluginID: plugin)
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
        }
    }

    // MARK: Trims

    private func trimControls(_ t: (input: Float, output: Float)) -> some View {
        HStack(alignment: .center, spacing: 4) {
            labelled(L("expert.trim.in")) {
                gainBox(t.input, help: L("expert.trim.in.help")) { v in
                    let cur = viewModel.pluginTrims(plugin) ?? t
                    try? viewModel.setPluginTrims(pluginID: plugin, input: v, output: cur.output, undo: false)
                }
            }
            // The coupled gesture: a horizontal drag, 0.1 dB per point, on whole-dB detents (⇧ = a tenth
            // of the travel, on detents a tenth as wide).
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 9, weight: .bold))
                .frame(width: 22, height: 18)
                .background(RoundedRectangle(cornerRadius: 5)
                    .fill(dragAnchor != nil ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.08)))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { v in
                        if dragAnchor == nil { dragAnchor = t; dragFine = FineAdjust(); viewModel.pushUndo() }
                        guard let a = dragAnchor else { return }
                        let fine = NSEvent.modifierFlags.contains(.shift)
                        let travel = dragFine.effective(Double(v.translation.width), fine: fine)
                        let d = Float(FineAdjust.snapped(travel * 0.1, to: 1, fine: fine))
                        let next = EditViewModel.coupledTrims(from: a, delta: d)
                        try? viewModel.setPluginTrims(pluginID: plugin, input: next.input, output: next.output, undo: false)
                    }
                    .onEnded { _ in dragAnchor = nil })
                .onTapGesture(count: 2) {
                    try? viewModel.setPluginTrims(pluginID: plugin, input: 0, output: 0)
                }
                .help(L("expert.trim.drive.help"))
            labelled(L("expert.trim.out")) {
                gainBox(t.output, help: L("expert.trim.out.help")) { v in
                    let cur = viewModel.pluginTrims(plugin) ?? t
                    try? viewModel.setPluginTrims(pluginID: plugin, input: cur.input, output: v, undo: false)
                }
            }
        }
    }

    /// The gain match's own gain, after the output trim: a gain box like the trims.
    private func compensationBox(_ v: Float) -> some View {
        gainBox(v, help: L("expert.trim.comp.help")) { db in
            try? viewModel.setPluginCompensation(pluginID: plugin, db: db, undo: false)
        }
    }

    /// A small title to the left of its box.
    private func labelled<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 3) {
            Text(title).font(.system(size: 9)).foregroundStyle(.secondary)
            content()
        }
    }

    /// The gain box of the whole app (@see DragValueBox): drag ↑/↓ by whole dB, ⇧ for tenths; a click
    /// then ↑/↓ (⇧ half a dB, ⌘ 3 dB); typing; ⌫ / double click = 0. One undo point per gesture.
    private func gainBox(_ v: Float, help: String, set: @escaping (Float) -> Void) -> some View {
        DragValueBox(value: Double(v),
                     format: { Self.dbText(Float($0)) },
                     range: Double(EditViewModel.trimRangeDb.lowerBound)...Double(EditViewModel.trimRangeDb.upperBound),
                     pointsPerStep: 6, snap: true, width: 44,
                     keyStep: 1, fineKeyStep: FineAdjust.dbFineStep, coarseKeyStep: FineAdjust.dbBigStep,
                     help: help,
                     onBegin: { viewModel.pushUndo() },
                     onChange: { set(Float($0)) },
                     onReset: { viewModel.pushUndo(); set(0) })
    }

    /// Whole dB without a decimal ("+3 dB"); a tenth only when the value has one (⇧, the gain match).
    static func dbText(_ v: Float) -> String {
        let r = (v * 10).rounded() / 10
        if r == 0 { return "0 dB" }
        return r == r.rounded() ? String(format: "%+.0f dB", r) : String(format: "%+.1f dB", r)
    }

    // MARK: Gain match

    private var matchButton: some View {
        Button {
            do { try viewModel.gainMatch(pluginID: plugin) } catch {
                viewModel.notify(L("expert.match.error.title"),
                                 (error as? EditViewModel.TrimError) == .notPlaying
                                    ? L("expert.match.help.stopped") : L("expert.match.error.signal"))
            }
        } label: {
            Image(systemName: "equal")
                .font(.system(size: 9, weight: .bold))
                .frame(width: 18, height: 18)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!playing)
        .opacity(playing ? 1 : 0.45)
        .help(playing ? L("expert.match.help.playing") : L("expert.match.help.stopped"))
    }
}

extension EditViewModel {

    /// What a native editor gets under its UI: the bar, sidechain controls included when the plugin
    /// has a sidechain input and sits in an FX chain. One line, one height.
    func editorBottomBandView(host: UUID, plugin: UUID) -> NSView {
        let view = NSHostingView(rootView: PluginExpertBar(viewModel: self, plugin: plugin, host: host)
            .environment(\.colorScheme, .dark))
        view.appearance = NSAppearance(named: .darkAqua)
        view.frame = NSRect(x: 0, y: 0, width: 400, height: PluginExpertBar.height)
        return view
    }
}
