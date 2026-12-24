import SwiftUI
import Perception

// MARK: - The image effect picker (a click on a '+' in Image mode)
//
// The plugin browser's sheet for a chain of image effects: the same header (title, Cancel), the same search
// pill, the same cards in the same columns (@see PluginBrowserView, PluginBrowserCard, PluginBrowserLayout).
// What the image has no use for — the colour tabs, the formats, the FX link and send pages, the rescan — is
// simply not there: the list is the app's own effects, a handful, known in advance, then the Hydra models —
// those that make an image, those that treat one, the user's first in each.

enum VideoEffectChoice: Hashable {
    case kind(VideoEffect.Kind)
    case model(HydraModel)
}

struct VideoEffectPickerSheet: View {
    let title: String
    let dismiss: () -> Void
    let onSelect: (VideoEffectChoice) -> Void

    @State private var searchText = ""
    /// Read when the sheet opens: the user's are files.
    @State private var models: [HydraModel] = []
    @FocusState private var searchFocused: Bool

    var body: some View { WithPerceptionTracking { content } }

    /// The kinds a search keeps: their name, in the current language, holds every word typed.
    private var listed: [VideoEffect.Kind] {
        let words = searchText.lowercased().split(separator: " ").map(String.init)
        return VideoEffect.Kind.allCases
            .filter { k in words.allSatisfy { L(k.labelKey).lowercased().contains($0) } }
            .sorted { L($0.labelKey).localizedCompare(L($1.labelKey)) == .orderedAscending }
    }

    /// The models a search keeps: their name, or the word « Hydra » and what they are.
    private func listed(_ isSource: Bool) -> [HydraModel] {
        let words = searchText.lowercased().split(separator: " ").map(String.init)
        let kind = title(isSource).lowercased()
        return models.filter { m in m.isSource == isSource && words.allSatisfy { m.name.lowercased().contains($0) || kind.contains($0) } }
    }

    private func title(_ isSource: Bool) -> String { L(isSource ? "video.fx.hydra.sources" : "video.fx.hydra.effects") }

    /// The first card of the sheet: what Return lays.
    private var first: VideoEffectChoice? {
        listed.first.map { .kind($0) } ?? (listed(true) + listed(false)).first.map { .model($0) }
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 6),
              count: PluginBrowserLayout.columnCount(sheetWidth: PluginBrowserLayout.sheetSize().width))
    }

    private var content: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Spacer()
                Button(L("common.cancel")) { dismiss() }
            }
            .padding(12)
            Divider()
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.tertiary).font(.system(size: 11))
                TextField(L("common.search"), text: $searchText)
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .focused($searchFocused)
                    .onSubmit { if let first { pick(first) } }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)))
            .padding(.horizontal, 10).padding(.vertical, 8)
            ScrollView {
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(listed, id: \.self) { kind in
                        card(L(kind.labelKey),
                             kind == .hydra ? L("video.fx.hydra.about") : kind.params.map { L($0.labelKey) }.joined(separator: " · "),
                             L("video.fx.mode.image")) { pick(.kind(kind)) }
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 10)
                section(true)
                section(false)
            }
        }
        .frame(width: PluginBrowserLayout.sheetSize().width, height: 460)
        .onAppear { searchFocused = true; models = HydraModelStore.shared.all }
    }

    private func card(_ name: String, _ about: String, _ tag: String, action: @escaping () -> Void) -> some View {
        PluginBrowserCard(action: action) {
            HStack(spacing: 7) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name).font(.system(size: 11)).lineLimit(1)
                    Text(verbatim: about).font(.system(size: 9)).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(verbatim: tag).font(.system(size: 9).monospacedDigit()).foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder private func section(_ isSource: Bool) -> some View {
        let shown = listed(isSource)
        if !shown.isEmpty {
            Text(verbatim: title(isSource))
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.top, 2)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(shown) { m in
                    card(m.name, m.knobs.joined(separator: " · "), L(m.isMine ? "video.fx.hydra.mine" : "video.fx.hydra")) { pick(.model(m)) }
                        .contextMenu { if m.isMine { Button(L("preset.menu.delete", m.name)) { delete(m) } } }
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 10)
        }
    }

    private func delete(_ m: HydraModel) {
        let alert = NSAlert()
        alert.messageText = L("video.fx.hydra.model.delete.title", m.name)
        alert.informativeText = L("video.fx.hydra.model.delete.message")
        alert.addButton(withTitle: L("preset.delete.ok"))
        alert.addButton(withTitle: L("common.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        try? HydraModelStore.shared.delete(m.name)
        models = HydraModelStore.shared.all
    }

    private func pick(_ choice: VideoEffectChoice) {
        onSelect(choice)
        dismiss()
    }
}
