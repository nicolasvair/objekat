import SwiftUI
import Perception

// MARK: - The image effect picker (a click on a '+' in Image mode)
//
// The plugin browser's sheet for a chain of image effects: the same header (title, Cancel), the same search
// pill, the same cards in the same columns (@see PluginBrowserView, PluginBrowserCard, PluginBrowserLayout).
// What the image has no use for — the colour tabs, the formats, the FX link and send pages, the rescan — is
// simply not there: the list is the app's own effects, a handful, known in advance.

struct VideoEffectPickerSheet: View {
    let title: String
    let dismiss: () -> Void
    let onSelect: (VideoEffect.Kind) -> Void

    @State private var searchText = ""
    @FocusState private var searchFocused: Bool

    var body: some View { WithPerceptionTracking { content } }

    /// The kinds a search keeps: their name, in the current language, holds every word typed.
    private var listed: [VideoEffect.Kind] {
        let words = searchText.lowercased().split(separator: " ").map(String.init)
        return VideoEffect.Kind.allCases
            .filter { $0 != .hydra }   // reached by the API only, until its code has a window (docs/spec/hydra.md, step 2)
            .filter { k in words.allSatisfy { L(k.labelKey).lowercased().contains($0) } }
            .sorted { L($0.labelKey).localizedCompare(L($1.labelKey)) == .orderedAscending }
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
                    .onSubmit { if let first = listed.first { pick(first) } }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)))
            .padding(.horizontal, 10).padding(.vertical, 8)
            ScrollView {
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(listed, id: \.self) { kind in
                        PluginBrowserCard(action: { pick(kind) }) {
                            HStack(spacing: 7) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(L(kind.labelKey)).font(.system(size: 11)).lineLimit(1)
                                    Text(kind.params.map { L($0.labelKey) }.joined(separator: " · "))
                                        .font(.system(size: 9)).foregroundStyle(.tertiary).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Text(L("video.fx.mode.image"))
                                    .font(.system(size: 9).monospacedDigit()).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 10)
            }
        }
        .frame(width: PluginBrowserLayout.sheetSize().width, height: 300)
        .onAppear { searchFocused = true }
    }

    private func pick(_ kind: VideoEffect.Kind) {
        onSelect(kind)
        dismiss()
    }
}
