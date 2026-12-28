import SwiftUI
import Perception

/// OBJEKAT ▸ Settings… (⌘,): the machine's settings, never a project's (I-APP-05).
struct PreferencesView: View {
    @State private var prefs = ObjekatPreferences.shared

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        Form {
            Section(L("prefs.engine.section")) {
                Toggle(L("prefs.engine.rust"), isOn: Binding(get: { prefs.audioEngine == .rust },
                                                             set: { prefs.audioEngine = $0 ? .rust : .tracktion }))
                Text(L(prefs.audioEngine == AudioEngineChoice.current ? "prefs.engine.info" : "prefs.engine.restart"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .groupedFormStyleCompat()
        .padding()
        .frame(width: 380)
    }
}
