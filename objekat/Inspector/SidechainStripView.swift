import AppKit
import SwiftUI
import Perception

/// The sidechain half of the bar at the bottom of a plugin's editor window (@see PluginExpertBar), for a
/// plugin that has a sidechain input and sits in a chain: the sidechain icon, "Choose object" (an icon
/// that arms a click on the timeline) and the picker of the key's source (none, the stems, the objects
/// playing at the same time as a tree of groups). Under the native UI of an AU/VST3 (hosted by
/// `OBJEditorHolder`, @see OBJEngineShared.mm) as under a built-in's editor.
struct SidechainControls: View {
    let chrome: any EditorChrome
    let sidechain: EditorSidechain

    @State private var pickerShown = false

    private var picking: Bool { sidechain.picking }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        let current = sidechain.current
        HStack(spacing: 6) {
            Image(systemName: FeatureIcons.sidechainReception)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
                .help(L("sidechain.strip.icon.help"))

            Button { chrome.act(.pickSource) } label: {
                Image(systemName: "scope")
                    .font(.system(size: 11))
                    .frame(width: 22, height: 18)
                    .background(RoundedRectangle(cornerRadius: 6)
                        .fill(picking ? Color.accentColor : Color.primary.opacity(0.08)))
                    .foregroundStyle(picking ? Color.white : Color.primary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(picking ? L("sidechain.strip.choosing") : L("sidechain.strip.choose.help"))

            Button {
                if pickerShown { pickerShown = false } else { chrome.readSources { pickerShown = true } }
            } label: {
                HStack(spacing: 4) {
                    Text(verbatim: current?.name ?? L("plugin.sidechain.none"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(current?.inactiveReason == nil ? Color.primary : Color.orange)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(current?.inactiveReason.map { L("plugin.sidechain.inactive", $0) } ?? L("sidechain.strip.source.help"))
            .popover(isPresented: $pickerShown, arrowEdge: .bottom) { WithPerceptionTracking {
                SidechainSourcePicker(chrome: chrome) { pickerShown = false }
            } }
        }
    }
}

/// The source picker: "None", then the stems, then the objects as a tree. A group is chosen by a
/// click on its NAME; its chevron opens its children (a native menu could not do both: a submenu's
/// title is not clickable on macOS). Refused entries stay visible, greyed, their reason as help.
/// The list and the popover are `TreePickerPopover`'s (Shared/), shared with the audio menu; this
/// type only turns a click into a key.
struct SidechainSourcePicker: View {
    let chrome: any EditorChrome
    let dismiss: () -> Void

    var body: some View {
        WithPerceptionTracking {
            TreePickerPopover(sections: { chrome.sources },
                              closesOnChoose: true,
                              onChoose: { chrome.act(.setSource(UUID(uuidString: $0))) },
                              dismiss: dismiss)
        }
    }
}

/// Pure: the picker's content, as the shared component lists it.
enum SidechainSources {
    /// The id of the « None » row; every other row carries its object's or stem's UUID string.
    private static let noneID = "none"

    static func sections(_ tree: SidechainSourceTree?) -> [TreePickerSection] {
        guard let tree else { return [] }
        func node(_ n: SidechainSourceTree.Node, _ current: UUID?) -> TreePickerNode {
            TreePickerNode(id: n.id.uuidString, name: n.name, checked: current == n.id,
                           disabledReason: n.refusal.map { EditViewModel.sidechainReasonText($0) },
                           children: n.children.map { node($0, current) })
        }
        return [
            TreePickerSection(id: "none", nodes: [TreePickerNode(id: noneID, name: L("plugin.sidechain.none"),
                                                                 checked: tree.current == nil)],
                              dividerAfter: true),
            TreePickerSection(id: "stems", title: L("plugin.sidechain.stems"),
                              nodes: tree.stems.map { node($0, tree.current) }, initiallyOpen: false,
                              emptyText: L("sidechain.picker.noStems")),
            TreePickerSection(id: "objects", title: L("sidechain.picker.objects"),
                              nodes: tree.objects.map { node($0, tree.current) }, initiallyOpen: true,
                              emptyText: L("sidechain.picker.noObjects")),
        ]
    }
}
