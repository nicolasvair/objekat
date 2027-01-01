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
}

/// Its tempo, on the right of its button while it is on. Its signature is set on its « Tempo » row (I-TMP-07).
struct OwnTempoValue: View {
    let own: SynopticOwnTempo
    let handle: TempoHandle?

    var body: some View {
        Group {
            if own.varies {
                Text(verbatim: own.tempo).foregroundStyle(.tertiary).fixedSize().help(L("tempo.own.curve.help"))
            } else if let handle {
                // Another object selected is another field: what was being typed is not for it.
                TempoField(tempo: own.bpm, handle: handle, fontSize: 10, minWidth: 44).id(own.carrier)
            }
        }
        .font(.system(size: 10).monospacedDigit())
        .frame(height: 20)
    }
}
