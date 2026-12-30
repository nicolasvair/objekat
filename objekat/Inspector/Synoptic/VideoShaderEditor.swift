import SwiftUI
import AppKit
import Perception

// MARK: - The window of a coded card (docs/spec/interface/video.md, I-HYD-05 to -10, -15)
//
// The code above (`ShaderCodeText`), its knobs below. What the typing does to the document is `ShaderWriting`'s.
// A card laid from a model opens on its knobs alone: the code is one click away for who wants it.

struct VideoShaderEditor: View {
    var viewModel: EditViewModel
    let objectID: UUID
    let effect: VideoEffect
    let writing: ShaderWriting
    /// The card has just been laid: the hand is about to write.
    let startsInCode: Bool

    @State private var error: ShaderError? = nil
    /// nil until the hand chose: a named card then hides its code.
    @State private var showsCode: Bool? = nil

    var body: some View { WithPerceptionTracking { content } }

    private var content: some View {
        let shader = effect.shader ?? VideoShader(code: "")
        let languages = ExtensionRegistry.shared.languagesRevision
        let isThere = shader.reader != nil
        let isOpen = showsCode ?? (shader.name == nil) || shader.sliders.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button(L(isOpen ? "video.fx.shader.code.hide" : "video.fx.shader.code.show")) { showsCode = !isOpen }
                    .disabled(shader.sliders.isEmpty)
                Spacer(minLength: 0)
                Button(L("video.fx.shader.model.save")) { saveAsModel(shader) }
                    .disabled(shader.isMistaken || !isThere)
            }
            .controlSize(.small)
            .padding(.horizontal, 10).padding(.vertical, 7)
            Divider()
            if !isThere {
                Text(verbatim: L("video.fx.shader.absent", ShaderLanguage.name(shader.languageID)))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 6)
            }
            if isOpen {
                ShaderCodeText(code: shader.code, errorLine: error?.line, writing: writing, startsInCode: startsInCode, isEditable: isThere)
                    .frame(minHeight: 100)
            }
            if isThere, let error {
                let said = error.shown(in: shader.languageID)
                Text(verbatim: error.line.map { L("video.fx.shader.error.line", $0) + " " + said } ?? said)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 5)
            }
            if let p = effect.params.first(where: { $0.key == VideoShader.mixKey }) {
                Divider()
                HStack(spacing: 8) {
                    let mix = shader.mix ?? .blend
                    SelectorChip(title: L(mix.labelKey), help: L("video.fx.shader.mix.help")) {
                        VideoShader.Mix.allCases.map { m in
                            .choice(L(m.labelKey), isOn: m == mix) { viewModel.setVideoEffectMix(effect.id, of: objectID, m) }
                        }
                    }
                    .fixedSize()
                    VideoEffectParamRow(viewModel: viewModel, objectID: objectID, effect: effect, param: p,
                                        shown: "\(Int((effect.value(p.key) * 100).rounded())) %")
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .disabled(!isThere)
            }
            if !shader.sliders.isEmpty {
                Divider()
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(shader.sliders, id: \.name) { s in
                            if let p = effect.params.first(where: { $0.key == s.name }) {
                                VideoEffectParamRow(viewModel: viewModel, objectID: objectID, effect: effect, param: p,
                                                    shown: s.text(s.real(effect.value(s.name))))
                            }
                        }
                    }
                    .padding(12)
                    .disabled(!isThere)
                }
                .frame(maxHeight: isOpen ? min(180, CGFloat(shader.sliders.count) * 29 + 16) : .infinity)
            }
        }
        .frame(minWidth: 360, maxWidth: .infinity, minHeight: 220, maxHeight: .infinity)
        // One way in for the mistake, whoever changed the code: the hand, an undo, a script, or its language.
        .task(id: "\(languages) \(shader.code)") {
            let code = shader.code, language = shader.languageID
            let r = await Task.detached(priority: .userInitiated) { ShaderLibrary.shared.program(code, language) }.value
            guard !Task.isCancelled else { return }
            if case .failure(let e) = r { error = e } else { error = nil }
        }
        // Read once: writing a name must not close the code under the hand.
        .onAppear { if showsCode == nil { showsCode = shader.name == nil } }
    }

    /// The name, then the model: the same questions as a plugin's preset (@see PluginPresetMenu).
    private func saveAsModel(_ shader: VideoShader) {
        writing.flush()
        let alert = NSAlert()
        alert.messageText = L("video.fx.shader.model.save.title")
        alert.informativeText = L("video.fx.shader.model.save.message")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
        field.stringValue = shader.name ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: L("preset.saveAs.ok"))
        alert.addButton(withTitle: L("common.cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn,
              let name = PluginPresetLibrary.normalisedName(field.stringValue) else { return }
        if ShaderModelStore.of(shader.languageID).exists(name) {
            let ask = NSAlert()
            ask.messageText = L("preset.saveAs.replace", name)
            ask.addButton(withTitle: L("preset.saveAs.replaceOk"))
            ask.addButton(withTitle: L("common.cancel"))
            guard ask.runModal() == .alertFirstButtonReturn else { return }
        }
        do { _ = try viewModel.saveShaderModel(effect.id, of: objectID, name: name) }
        catch { viewModel.notify(L("preset.error.title"), String(describing: error)) }
    }
}

extension VideoShader.Slider {
    /// Its value as the code reads it, with the decimals its range calls for.
    func text(_ v: Double) -> String {
        if let step, step == step.rounded(), min == min.rounded() { return String(format: "%.0f", v) }
        let span = abs(max - min)
        return String(format: "%.\(span >= 100 ? 0 : span >= 10 ? 1 : 2)f", v)
    }
}

extension ShaderError {
    /// The mistake in the interface's language, in the words of the code's language if it has some; JavaScript's own when it
    /// is not one of the usual ones.
    func shown(in language: String) -> String {
        guard let reason else { return message }
        let own = (ShaderLanguages.reader(language) as? ShaderLanguage)?.catalogue.errors?[reason.rawValue]
        if let own { return own.shown(in: Localization.current) }
        switch reason {
        case .noOutput:      return L("video.fx.shader.error.noOutput")
        case .tooLong:       return L("video.fx.shader.error.tooLong")
        case .sliderName:    return L("video.fx.shader.error.sliderName")
        case .sliderNumbers: return L("video.fx.shader.error.sliderNumbers", name ?? "")
        case .unavailable:   return L("video.fx.shader.error.unavailable", name ?? "")
        case .unknown:       return L("video.fx.shader.error.unknown", name ?? "")
        case .shader:        return L("video.fx.shader.error.shader", message)
        case .absent:        return L("video.fx.shader.absent", ShaderLanguage.name(language))
        }
    }
}
