import SwiftUI

// MARK: - The Image / Sound switch of a mixed object's synoptic
//
// Two segments in a capsule, each a glyph and a word; the chosen one carries a filled pill that
// slides from one to the other. Drawn by hand rather than with a segmented `Picker`, whose system
// look read as a toolbar control dropped onto the synoptic's canvas.

struct MediaModeSwitch: View {
    @Binding var showsImage: Bool
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 2) {
            segment(image: false, icon: "waveform", title: L("video.fx.mode.sound"))
            segment(image: true, icon: "film", title: L("video.fx.mode.image"))
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
        .fixedSize()
    }

    private func segment(image: Bool, icon: String, title: String) -> some View {
        let on = showsImage == image
        return Button {
            withAnimation(.easeOut(duration: 0.18)) { showsImage = image }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 12, weight: on ? .semibold : .regular))
            }
            .foregroundColor(on ? .white : .secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .background {
                if on {
                    Capsule().fill(Color.accentColor)
                        .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
                        .matchedGeometryEffect(id: "pill", in: pill)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
