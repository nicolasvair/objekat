import SwiftUI
import AppKit
import Perception

// MARK: - The window of a « Hydra » card (docs/spec/hydra.md, I-HYD-05 to -10)
//
// The code above (`HydraCodeText`), its knobs below. What the typing does to the document is `HydraWriting`'s.

struct VideoHydraEditor: View {
    var viewModel: EditViewModel
    let objectID: UUID
    let effect: VideoEffect
    let writing: HydraWriting
    /// The card has just been laid: the hand is about to write.
    let startsInCode: Bool

    @State private var error: HydraError? = nil

    var body: some View { WithPerceptionTracking { content } }

    private var content: some View {
        let hydra = effect.hydra ?? .empty
        return VStack(alignment: .leading, spacing: 0) {
            HydraCodeText(code: hydra.code, errorLine: error?.line, writing: writing, startsInCode: startsInCode)
                .frame(minHeight: 100)
            if let error {
                Text(verbatim: error.line.map { L("video.fx.hydra.error.line", $0) + " " + error.shown } ?? error.shown)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 5)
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
                .frame(height: min(180, CGFloat(hydra.sliders.count) * 29 + 16))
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
    }
}

extension VideoHydra.Slider {
    /// Its value as the code reads it, with the decimals its range calls for.
    func text(_ v: Double) -> String {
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
