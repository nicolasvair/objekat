import SwiftUI
import AppKit
import Perception

// MARK: - The window of a « Hydra » card (docs/spec/interface/video.md, I-HYD-05 to -10)
//
// The code above (`HydraCodeText`), its knobs below. What the typing does to the document is `HydraWriting`'s.
// A card laid from a model opens on its knobs alone: the code is one click away for who wants it.

struct VideoHydraEditor: View {
    var viewModel: EditViewModel
    let objectID: UUID
    let effect: VideoEffect
    let writing: HydraWriting
    /// The card has just been laid: the hand is about to write.
    let startsInCode: Bool

    @State private var error: HydraError? = nil
    /// nil until the hand chose: a named card then hides its code.
    @State private var showsCode: Bool? = nil

    var body: some View { WithPerceptionTracking { content } }

    private var content: some View {
        let hydra = effect.hydra ?? .empty
        let isOpen = showsCode ?? (hydra.name == nil) || hydra.sliders.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button(L(isOpen ? "video.fx.hydra.code.hide" : "video.fx.hydra.code.show")) { showsCode = !isOpen }
                    .disabled(hydra.sliders.isEmpty)
                Spacer(minLength: 0)
                Button(L("video.fx.hydra.model.save")) { saveAsModel(hydra) }
                    .disabled(hydra.isMistaken)
            }
            .controlSize(.small)
            .padding(.horizontal, 10).padding(.vertical, 7)
            Divider()
            if isOpen {
                HydraCodeText(code: hydra.code, errorLine: error?.line, writing: writing, startsInCode: startsInCode)
                    .frame(minHeight: 100)
            }
            if let error {
                Text(verbatim: error.line.map { L("video.fx.hydra.error.line", $0) + " " + error.shown } ?? error.shown)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 5)
            }
            if let p = effect.params.first(where: { $0.key == VideoHydra.mixKey }) {
                Divider()
                HStack(spacing: 8) {
                    Menu(L((hydra.mix ?? .blend).labelKey)) {
                        ForEach(VideoHydra.Mix.allCases, id: \.self) { m in
                            Button(L(m.labelKey)) { viewModel.setVideoEffectMix(effect.id, of: objectID, m) }
                        }
                    }
                    .fixedSize()
                    .help(L("video.fx.hydra.mix.help"))
                    VideoEffectParamRow(viewModel: viewModel, objectID: objectID, effect: effect, param: p,
                                        shown: "\(Int((effect.value(p.key) * 100).rounded())) %")
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
            }
            if !hydra.sliders.isEmpty {
                Divider()
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(hydra.sliders, id: \.name) { s in
                            if let p = effect.params.first(where: { $0.key == s.name }) {
                                VideoEffectParamRow(viewModel: viewModel, objectID: objectID, effect: effect, param: p,
                                                    shown: s.text(s.real(effect.value(s.name))))
                            }
                        }
                    }
                    .padding(12)
                }
                .frame(maxHeight: isOpen ? min(180, CGFloat(hydra.sliders.count) * 29 + 16) : .infinity)
            }
        }
        .frame(minWidth: 360, maxWidth: .infinity, minHeight: 220, maxHeight: .infinity)
        // One way in for the mistake, whoever changed the code: the hand, an undo, a script.
        .task(id: hydra.code) {
            let code = hydra.code
            let r = await Task.detached(priority: .userInitiated) { HydraLibrary.shared.program(code) }.value
            guard !Task.isCancelled else { return }
            if case .failure(let e) = r { error = e } else { error = nil }
        }
        // Read once: writing a name must not close the code under the hand.
        .onAppear { if showsCode == nil { showsCode = hydra.name == nil } }
    }

    /// The name, then the model: the same questions as a plugin's preset (@see PluginPresetMenu).
    private func saveAsModel(_ hydra: VideoHydra) {
        writing.flush()
        let alert = NSAlert()
        alert.messageText = L("video.fx.hydra.model.save.title")
        alert.informativeText = L("video.fx.hydra.model.save.message")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
        field.stringValue = hydra.name ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: L("preset.saveAs.ok"))
        alert.addButton(withTitle: L("common.cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn,
              let name = PluginPresetLibrary.normalisedName(field.stringValue) else { return }
        if HydraModelStore.shared.exists(name) {
            let ask = NSAlert()
            ask.messageText = L("preset.saveAs.replace", name)
            ask.addButton(withTitle: L("preset.saveAs.replaceOk"))
            ask.addButton(withTitle: L("common.cancel"))
            guard ask.runModal() == .alertFirstButtonReturn else { return }
        }
        do { _ = try viewModel.saveHydraModel(effect.id, of: objectID, name: name) }
        catch { viewModel.notify(L("preset.error.title"), String(describing: error)) }
    }
}

extension VideoHydra.Slider {
    /// Its value as the code reads it, with the decimals its range calls for.
    func text(_ v: Double) -> String {
        if let step, step == step.rounded(), min == min.rounded() { return String(format: "%.0f", v) }
        let span = abs(max - min)
        return String(format: "%.\(span >= 100 ? 0 : span >= 10 ? 1 : 2)f", v)
    }
}

extension HydraError {
    /// The mistake in the interface's language; JavaScript's own words when it is not one of the usual ones.
    var shown: String {
        guard let reason else { return message }
        switch reason {
        case .noOutput:      return L("video.fx.hydra.error.noOutput")
        case .tooLong:       return L("video.fx.hydra.error.tooLong")
        case .sliderName:    return L("video.fx.hydra.error.sliderName")
        case .sliderNumbers: return L("video.fx.hydra.error.sliderNumbers", name ?? "")
        case .unavailable:   return L("video.fx.hydra.error.unavailable", name ?? "")
        case .unknown:       return L("video.fx.hydra.error.unknown", name ?? "")
        case .shader:        return L("video.fx.hydra.error.shader", message)
        }
    }
}
