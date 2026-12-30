import Perception
import SwiftUI

/// Where a bus goes (I-AUD-14): the Main, a pair of the card; another stem, the Main too, or nowhere. A pair the card does not
/// have stays chosen and says so.
struct StemOutputPicker: View {
    let viewModel: EditViewModel
    let stem: Stem

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        let isMain = stem.id == viewModel.mainStemID
        let chosen = viewModel.output(of: stem), absent = viewModel.outputIsAbsent(stem)
        let pairs = max(1, AudioDeviceStatus.shared.snapshot.name == nil ? 1 : viewModel.cardOutputPairs)
        let locked = viewModel.audioCardLock
        SelectorChip(title: title(chosen, absent: absent), isDimmed: absent, isEnabled: locked == nil,
                     help: locked ?? L("stem.output.help")) {
            var choices = (0..<pairs).map { StemOutput.pair($0) }
            if case .pair(let k) = chosen, k >= pairs { choices.append(chosen) }
            if !isMain { choices = [.main] + choices + [.none] }
            return choices.map { choice in
                .choice(title(choice, absent: absent && choice == chosen), isOn: choice == chosen) {
                    if let why = viewModel.setStemOutput(stem.id, choice) { viewModel.refuse(why) }
                }
            }
        }
        .fixedSize()
    }

    private func title(_ output: StemOutput, absent: Bool) -> String {
        switch output {
        case .main: return L("stem.output.main")
        case .none: return L("stem.output.none")
        case .pair(let k): return L(absent ? "stem.output.pair.absent" : "stem.output.pair", StemOutput.name(ofPair: k))
        }
    }
}

/// A choice of latency (I-AUD-12, I-AUD-15): « min », the card's, then the sizes above it.
struct LatencyPicker: View {
    /// What was chosen, in samples; 0 = min (@see LatencyChoice).
    let chosen: Int
    let help: String
    /// Why it cannot be changed for now.
    let locked: String?
    let onChoose: (Int) -> Void

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        let card = AudioDeviceStatus.shared.snapshot, ticked = LatencyChoice.ticked(chosen, card: card.bufferSize)
        let tooSmall = chosen != LatencyChoice.min && chosen < card.bufferSize
        SelectorChip(title: title(ticked, card: card), isEnabled: locked == nil && card.bufferSize > 0,
                     help: locked ?? (card.bufferSize <= 0 ? L("audio.menu.noDevice") : tooSmall ? L("latency.kept", String(chosen)) : help)) {
            ([LatencyChoice.min] + LatencyChoice.sizes(card: card.bufferSize)).map { n in
                .choice(title(n, card: card), isOn: n == ticked) { onChoose(n) }
            }
        }
        .fixedSize()
    }

    private func title(_ frames: Int, card: AudioDeviceSnapshot) -> String {
        frames == LatencyChoice.min ? L("latency.min", AudioMenuModel.formatBuffer(card.bufferSize, sampleRate: card.sampleRate))
                                    : AudioMenuModel.formatBuffer(frames, sampleRate: card.sampleRate)
    }
}

/// The latency of all that is heard live, at the top of the Inputs tab, while « Latence complexe » is on.
struct InputLatencyBar: View {
    let viewModel: EditViewModel

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        let keeper = AudioLockKeeper.shared
        if keeper.other.complexLatency {
            HStack(spacing: 6) {
                Text(L("latency.inputs")).font(.system(size: 11))
                Spacer(minLength: 4)
                LatencyPicker(chosen: keeper.other.inputLatency, help: L("latency.inputs.help"),
                              locked: viewModel.audioCardLock ?? (viewModel.audioLocks.holds(.other) ? L("audio.lock.row") : nil)) { n in
                    var next = keeper.other
                    next.inputLatency = n
                    keeper.chooseOther(next, remember: true)
                }
            }
            .padding(.horizontal, InputRowStyle.horizontalPadding + 2).padding(.vertical, 6)
            Divider()
        }
    }
}
