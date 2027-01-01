import SwiftUI

/// A group's « Tempo propre » (I-TMP-06), carried by the head of its chain beside « Infini ».
struct SynopticOwnTempo: Equatable {
    var isOn: Bool
    /// Why it cannot be switched (an infinite group); nil: it can.
    var refusal: String?
    /// « 96 », « 96–120 »; and is it a curve, set on its row rather than here.
    var tempo = ""
    var varies = false
    var signature = ""
}

/// Its tempo and its signature, under the title of the head while it is on.
struct OwnTempoRow: View {
    let own: SynopticOwnTempo
    let onTempo: (Double) -> Void
    let onSignature: (Int, Int) -> Void
    let onOtherSignature: () -> Void
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(L("tempo.field.tempo")).foregroundStyle(.secondary)
            if own.varies {
                Text(verbatim: own.tempo).foregroundStyle(.tertiary).help(L("tempo.own.curve.help"))
            } else {
                TextField(noLabel, text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 44)
                    .padding(.horizontal, 4)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    .focused($typing)
                    .onSubmit { commit() }
                    .onChangeCompat(of: typing) { _, now in if !now { commit() } }
                    .onChangeCompat(of: own.tempo) { _, now in text = now }
                    .onAppear { text = own.tempo }
            }
            Menu {
                ForEach(EditViewModel.commonTimeSignatures, id: \.self) { sig in
                    Button { if let s = EditViewModel.timeSignature(from: sig) { onSignature(s.numerator, s.denominator) } } label: { Text(verbatim: sig) }
                }
                Button(L("menu.tempo.signature.other")) { onOtherSignature() }
            } label: { Text(verbatim: own.signature) }
                .menuStyle(.borderlessButton)
                .frame(width: 44)
        }
        .font(.system(size: 10).monospacedDigit())
    }

    private func commit() {
        if text != own.tempo, let v = TempoText.parse(text) { onTempo(v) }
        text = own.tempo
    }
}
