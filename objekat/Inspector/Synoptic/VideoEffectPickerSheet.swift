import SwiftUI
import Perception

// MARK: - The image effect picker (a click on a '+' in Image mode)
//
// The plugin browser's sheet for a chain of image effects: the same header (title, Cancel), the same search
// pill, the same cards in the same columns (@see PluginBrowserView, PluginBrowserCard, PluginBrowserLayout).
// What the image has no use for — the colour tabs, the formats, the FX link and send pages, the rescan — is
// simply not there: the list is the app's own effects, a handful, known in advance, then the languages brought by
// extensions (@see ShaderLanguage), each by an empty card, then their models by groups, the user's first in each.

enum VideoEffectChoice: Hashable {
    case kind(VideoEffect.Kind)
    /// An empty card in this language.
    case shader(String)
    case model(ShaderModel)
}

struct VideoEffectPickerSheet: View {
    let title: String
    let dismiss: () -> Void
    let onSelect: (VideoEffectChoice) -> Void

    @State private var searchText = ""
    /// Read when the sheet opens: the user's are files.
    @State private var models: [ShaderModel] = []
    @State private var languages: [ShaderLanguage] = []
    @FocusState private var searchFocused: Bool

    var body: some View { WithPerceptionTracking { content } }

    private struct Listed: Identifiable {
        let name: String
        let about: String
        let choice: VideoEffectChoice
        var id: VideoEffectChoice { choice }
    }

    /// The effects and the languages a search keeps: their name, in the current language, holds every word typed.
    private var listed: [Listed] {
        let words = searchText.lowercased().split(separator: " ").map(String.init)
        let kinds = VideoEffect.Kind.allCases.filter { $0 != .shader }.map { k in
            Listed(name: L(k.labelKey), about: k.params.map { L($0.labelKey) }.joined(separator: " · "), choice: .kind(k))
        }
        let coded = languages.map { l in
            Listed(name: l.name, about: l.catalogue.about?.shown(in: Localization.current) ?? "", choice: .shader(l.id))
        }
        return (kinds + coded)
            .filter { c in words.allSatisfy { c.name.lowercased().contains($0) } }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    private struct Section: Identifiable {
        let id: String
        let title: String
        let language: String
        let models: [ShaderModel]
    }

    /// The models a search keeps: their name, or the title of their group.
    private var sections: [Section] {
        let words = searchText.lowercased().split(separator: " ").map(String.init)
        return languages.flatMap { l in
            l.catalogue.groups.compactMap { g in
                let title = g.title.shown(in: Localization.current), said = title.lowercased()
                let kept = models.filter { m in
                    m.language == l.id && m.group == g.id && words.allSatisfy { m.name.lowercased().contains($0) || said.contains($0) }
                }
                return kept.isEmpty ? nil : Section(id: l.id + "." + g.id, title: title, language: l.name, models: kept)
            }
        }
    }

    /// The first card of the sheet: what Return lays.
    private var first: VideoEffectChoice? { listed.first?.choice ?? sections.first?.models.first.map { .model($0) } }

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
                    ForEach(listed) { c in
                        card(c.name, c.about, L("video.fx.mode.image")) { pick(c.choice) }
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 10)
                ForEach(sections) { section($0) }
            }
        }
        .frame(width: PluginBrowserLayout.sheetSize().width, height: 460)
        .onAppear { searchFocused = true; languages = ShaderLanguage.installed; models = ShaderModelStore.all }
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

    @ViewBuilder private func section(_ s: Section) -> some View {
        Text(verbatim: s.title)
            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.top, 2)
        LazyVGrid(columns: columns, spacing: 6) {
            ForEach(s.models) { m in
                card(m.name, m.knobs.joined(separator: " · "), m.isMine ? L("video.fx.shader.mine") : s.language) { pick(.model(m)) }
                    .contextMenu { if m.isMine { Button(L("preset.menu.delete", m.name)) { delete(m) } } }
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 10)
    }

    private func delete(_ m: ShaderModel) {
        let alert = NSAlert()
        alert.messageText = L("video.fx.shader.model.delete.title", m.name)
        alert.informativeText = L("video.fx.shader.model.delete.message")
        alert.addButton(withTitle: L("preset.delete.ok"))
        alert.addButton(withTitle: L("common.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        try? ShaderModelStore.of(m.language).delete(m.name)
        models = ShaderModelStore.all
    }

    private func pick(_ choice: VideoEffectChoice) {
        onSelect(choice)
        dismiss()
    }
}
