import SwiftUI

/// A group's « Tempo propre » (I-TMP-06), carried by the head of its chain beside « Infini ».
struct SynopticOwnTempo: Equatable {
    var isOn: Bool
    var carrier: UUID?
    /// Why it cannot be switched (an infinite group); nil: it can.
    var refusal: String?
    /// « 96 », « 96–120 »; and is it a curve, set on its row rather than here.
    var tempo = ""
    var bpm = 120.0
    var varies = false
    var signature = ""
}

/// Its tempo and its signature, under the title of the head while it is on.
struct OwnTempoRow: View {
    let own: SynopticOwnTempo
    let handle: TempoHandle?
    let onSignature: (Int, Int) -> Void
    let onOtherSignature: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(L("tempo.field.tempo")).foregroundStyle(.secondary)
            if own.varies {
                Text(verbatim: own.tempo).foregroundStyle(.tertiary).help(L("tempo.own.curve.help"))
            } else if let handle {
                // Another object selected is another field: what was being typed is not for it.
                TempoField(tempo: own.bpm, handle: handle, fontSize: 10, minWidth: 44).id(own.carrier)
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
}
