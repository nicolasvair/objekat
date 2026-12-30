import AppKit
import SwiftUI
import Perception

/// The bar at the bottom of a plugin's editor window, on every plugin, on ONE line: on the left the
/// sidechain controls when the plugin has a sidechain input, an instrument included (@see SidechainControls);
/// on the right the TRIMS around the plugin — each a gain box like everywhere else, and ↔ between them
/// moving both at once (+n in, −n out) — then the COMPENSATION after them, with the GAIN MATCH (=) on its
/// left, which sets it from what was played (@see EditViewModel+Trims). The bar measures only while it is
/// shown; nothing it reads is polled when the window is closed.
struct PluginExpertBar: View {
    let chrome: any EditorChrome

    static let height: CGFloat = 34

    @State private var ticked = false
    private var playing: Bool { chrome.needsTick ? ticked : chrome.isPlaying }
    @State private var dragAnchor: EditorTrims?
    /// ⇧ (fine) pressed or released mid-drag re-anchors instead of jumping (@see FineAdjust).
    @State private var dragFine = FineAdjust()

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        let trims = chrome.trims
        HStack(spacing: 8) {
            if let sidechain = chrome.sidechain {
                SidechainControls(chrome: chrome, sidechain: sidechain)
                    .layoutPriority(1)
            }
            Spacer(minLength: 4)
            trimControls(trims)
            HStack(spacing: 3) {
                matchButton
                compensationBox(chrome.compensation)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1) }
        .onAppear { chrome.shown(true) }
        .onDisappear { chrome.shown(false) }
        .task {
            // ~30 Hz: the transport state and the plugin's own bypass, never a value cached by the model.
            while chrome.needsTick, !Task.isCancelled {
                ticked = chrome.isPlaying
                chrome.tick()
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
        }
    }

    // MARK: Trims

    private func trimControls(_ t: EditorTrims) -> some View {
        HStack(alignment: .center, spacing: 4) {
            labelled(L("expert.trim.in")) {
                gainBox(t.input, help: L("expert.trim.in.help")) { v in
                    chrome.act(.trims(EditorTrims(input: v, output: chrome.trims.output)))
                }
            }
            // The coupled gesture: a horizontal drag, 0.1 dB per point, on whole-dB detents (⇧ = a tenth
            // of the travel, on detents a tenth as wide).
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 9, weight: .bold))
                .frame(width: 22, height: 18)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(dragAnchor != nil ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.08)))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { v in
                        if dragAnchor == nil { dragAnchor = t; dragFine = FineAdjust(); chrome.act(.begin) }
                        guard let a = dragAnchor else { return }
                        let fine = NSEvent.modifierFlags.contains(.shift)
                        let travel = dragFine.effective(Double(v.translation.width), fine: fine)
                        let d = Float(FineAdjust.snapped(travel * 0.1, to: 1, fine: fine))
                        let next = EditViewModel.coupledTrims(from: (a.input, a.output), delta: d)
                        chrome.act(.trims(EditorTrims(input: next.input, output: next.output)))
                    }
                    .onEnded { _ in dragAnchor = nil })
                .onTapGesture(count: 2) { chrome.act(.resetTrims) }
                .help(L("expert.trim.drive.help"))
            labelled(L("expert.trim.out")) {
                gainBox(t.output, help: L("expert.trim.out.help")) { v in
                    chrome.act(.trims(EditorTrims(input: chrome.trims.input, output: v)))
                }
            }
        }
    }

    /// The gain match's own gain, after the output trim: a gain box like the trims.
    private func compensationBox(_ v: Float) -> some View {
        gainBox(v, help: L("expert.trim.comp.help")) { chrome.act(.compensation($0)) }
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
                     onBegin: { chrome.act(.begin) },
                     onChange: { set(Float($0)) },
                     onReset: { chrome.act(.begin); set(0) })
    }

    /// Whole dB without a decimal ("+3 dB"); a tenth only when the value has one (⇧, the gain match).
    static func dbText(_ v: Float) -> String {
        let r = (v * 10).rounded() / 10
        if r == 0 { return "0 dB" }
        return r == r.rounded() ? String(format: "%+.0f dB", r) : String(format: "%+.1f dB", r)
    }

    // MARK: Gain match

    private var matchButton: some View {
        Button { chrome.act(.match) } label: {
            Image(systemName: "equal")
                .font(.system(size: 9, weight: .bold))
                .frame(width: 18, height: 18)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!playing)
        .opacity(playing ? 1 : 0.5)
        .help(playing ? L("expert.match.help.playing") : L("expert.match.help.stopped"))
    }

    // MARK: Hosting

    /// Under a native editor: one line, one height, the editor's width.
    static func bandView(_ chrome: any EditorChrome) -> NSView {
        PluginExpertBar(chrome: chrome).inEditorWindow(size: NSSize(width: 400, height: height))
    }
}
