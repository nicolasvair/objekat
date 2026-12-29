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
        Picker(selection: Binding(get: { chosen }, set: { if let why = viewModel.setStemOutput(stem.id, $0) { viewModel.refuse(why) } })) {
            if !isMain { Text(L("stem.output.main")).tag(StemOutput.main) }
            ForEach(0..<pairs, id: \.self) { k in Text(L("stem.output.pair", StemOutput.name(ofPair: k))).tag(StemOutput.pair(k)) }
            if case .pair(let k) = chosen, k >= pairs {
                let name = StemOutput.name(ofPair: k)
                Text(absent ? L("stem.output.pair.absent", name) : L("stem.output.pair", name)).tag(chosen)
            }
            if !isMain { Text(L("stem.output.none")).tag(StemOutput.none) }
        } label: { EmptyView() }
        .labelsHidden()
        .pickerStyle(.menu)
        .controlSize(.small)
        .fixedSize()
        .disabled(locked != nil)
        .opacity(locked == nil ? 1 : 0.5)
        .help(locked ?? L("stem.output.help"))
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
        Picker(selection: Binding(get: { ticked }, set: onChoose)) {
            Text(L("latency.min", AudioMenuModel.formatBuffer(card.bufferSize, sampleRate: card.sampleRate))).tag(LatencyChoice.min)
            ForEach(LatencyChoice.sizes(card: card.bufferSize), id: \.self) { n in
                Text(verbatim: AudioMenuModel.formatBuffer(n, sampleRate: card.sampleRate)).tag(n)
            }
        } label: { EmptyView() }
        .labelsHidden()
        .pickerStyle(.menu)
        .controlSize(.small)
        .fixedSize()
        .disabled(locked != nil || card.bufferSize <= 0)
        .opacity(locked == nil && card.bufferSize > 0 ? 1 : 0.5)
        .help(locked ?? (card.bufferSize <= 0 ? L("audio.menu.noDevice") : tooSmall ? L("latency.kept", String(chosen)) : help))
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
