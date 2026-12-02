import SwiftUI

// A CARD with its title in a CAPSULE straddling the top edge — the look of the synoptic's cards
// (`SynopticCardViews`: a tag sitting on the border, 10 pt semibold, the card's own ground and
// stroke), lifted out so that another window can wear it. The synoptic keeps its own code: its tags
// are four different things hanging on a card of a fixed size, this one is a container of any
// height with ONE title.
//
// Everything is the system's: `controlBackgroundColor` for the ground, `separatorColor` for the 1 pt
// stroke, so the card follows light and dark with nothing of ours. The capsule sits at x = 10 and is
// centred on the edge; the content is pushed down by the half of it that falls inside.

struct CapsuleCard<Content: View>: View {
    let title: String
    private let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    private static var radius: CGFloat { 8 }
    private static var capsuleHeight: CGFloat { 14 }

    var body: some View {
        content
            .padding(.horizontal, 12)
            .padding(.top, 14)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Self.radius)
                .fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: Self.radius)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
            .overlay(alignment: .topLeading) {
                Text(verbatim: title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .frame(height: Self.capsuleHeight)
                    .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
                    .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
                    .fixedSize()
                    .offset(x: 10, y: -Self.capsuleHeight / 2)
            }
    }
}
