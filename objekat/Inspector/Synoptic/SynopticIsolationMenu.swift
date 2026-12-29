import Perception
import SwiftUI

/// The line « Isoler « X » » of a plugin's card (I-PLG-20): there only in the mode « specific plugins ». It is about the KIND:
/// every copy of the plugin follows, hence its name.
struct PluginIsolationMenu: Equatable {
    var name: String
    var isOn: Bool
    /// The category is locked to the project, or a recording is running: greyed, and said.
    var refusal: String?
}

struct SynopticIsolationMenuItem: View {
    let plugin: UUID
    let actions: SynopticActions

    var body: some View {
        WithPerceptionTracking {
            if let m = actions.isolationMenu?(plugin) {
                Toggle(L("synoptic.menu.isolate", m.name), isOn: Binding(get: { m.isOn }, set: { _ in actions.onToggleIsolation?(plugin) }))
                    .disabled(m.refusal != nil)
                if let why = m.refusal { Text(why) }
            }
        }
    }
}
