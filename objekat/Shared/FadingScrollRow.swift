import Perception
import SwiftUI

// MARK: - A row that scrolls and says so (the stem bar, the Finder's folder chips)

/// A row of strips with its "+" at the end, INSIDE what scrolls: with room for all of it the row takes its
/// natural width and no more; without, it scrolls, and an edge that hides something fades out under a chevron.
/// The "+" is then hidden with the end of the row, and comes back with it.
struct FadingScrollRow<Content: View>: View {
    /// How many strips the row holds: one more brings the END into view, so that the gesture's result is seen
    /// and the "+" stays under the hand for the next one.
    let count: Int
    /// The narrowest the row is squeezed to.
    let floorWidth: CGFloat
    /// What the edges fade into: the ground the row is laid on.
    let ground: Color
    let moreHelp: String
    /// The strip to bring into view when it changes (the `id` its `ForEach` gives it).
    var revealed: String? = nil
    @ViewBuilder let content: () -> Content

    /// The row's NATURAL size, measured inside the scroll view, where nothing constrains it horizontally.
    @State private var contentSize: CGSize = .zero
    /// Two Bools and not the raw offset: they change only when an edge is reached or left.
    @State private var overflow = RowOverflow()
    @State private var scrollPosition = ScrollPositionCompat()

    private static var fadeWidth: CGFloat { 18 }

    private struct Shown: Equatable {
        let count: Int
        let revealed: String?
    }

    // While nothing has been measured the bounds are nil — the frame passes the proposal through for that one
    // pass — rather than 0, which would lay the row out empty.
    private var maxWidth: CGFloat? { contentSize.width > 0 ? contentSize.width : nil }
    private var minWidth: CGFloat? { contentSize.width > 0 ? min(contentSize.width, floorWidth) : nil }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    /// COMPRESSIBLE and never greedy: a horizontal scroll view on its own would swallow every point it is
    /// offered, and is free to grow vertically too.
    private var perceivedBody: some View {
        let driver = ScrollDriverCompat(position: $scrollPosition, onGeometry: { geometry in
            let new = RowOverflow(geometry: geometry)
            if new != overflow { overflow = new }
        })
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                content()
                    .onGeometryChangeCompat(for: CGSize.self, of: { $0.size }) { contentSize = $0 }
                    .scrollBridgeCompat(driver)
            }
            .scrollDriverCompat(driver)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: minWidth, idealWidth: maxWidth, maxWidth: maxWidth)
            .overlay(alignment: .leading) { if overflow.leading { hint(.leading) } }
            .overlay(alignment: .trailing) { if overflow.trailing { hint(.trailing) } }
            .onChangeCompat(of: Shown(count: count, revealed: revealed)) { old, new in
                if new.count > old.count {
                    withAnimation(.easeInOut(duration: 0.2)) { scrollPosition.scrollTo(edge: .trailing) }
                } else if new.revealed != old.revealed, let id = new.revealed {
                    withAnimation { proxy.scrollTo(id) }
                }
            }
        }
    }

    /// An edge hiding content: the strips fade into the ground, and a chevron says there is more that way. The
    /// fade is deaf to the mouse (the strip under it keeps its clicks, drops and right click); the chevron goes
    /// all the way to that end — to the "+" on the right — which is what one scrolls for.
    private func hint(_ edge: HorizontalEdge) -> some View {
        let isLeading = edge == .leading
        let stops: [Color] = isLeading ? [ground, ground.opacity(0)] : [ground.opacity(0), ground]
        let symbol = isLeading ? "chevron.compact.left" : "chevron.compact.right"
        let target: Edge = isLeading ? .leading : .trailing
        return ZStack(alignment: isLeading ? .leading : .trailing) {
            LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing)
                .allowsHitTesting(false)
            Button {
                withAnimation(.easeInOut(duration: 0.25)) { scrollPosition.scrollTo(edge: target) }
            } label: {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 10)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(moreHelp)
        }
        .frame(width: Self.fadeWidth)
    }
}

/// Which edges hide something, read off the scroll view's geometry. Half a point of tolerance: a scroll resting
/// exactly on an edge can report a sub-pixel remainder, and a chevron flickering over nothing would be worse
/// than none.
/// `nonisolated` + `Sendable`: it is built inside `onScrollGeometryChange`'s transform, off the main actor.
private nonisolated struct RowOverflow: Equatable, Sendable {
    var leading = false
    var trailing = false

    init() {}

    init(geometry: ScrollGeometryCompat) {
        let offset = geometry.contentOffset.x
        leading = offset > 0.5
        trailing = offset + geometry.containerSize.width < geometry.contentSize.width - 0.5
    }
}
