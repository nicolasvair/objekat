import SwiftUI

// MARK: - What the colour tab bars share (stems, plugin categories, Finder slots)

/// The "+" at the end of a colour tab bar, and of the stem bar.
struct AddColourTabButton: View {
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 18, height: 18)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The inline field of a tab's rename, in a popover: Return or leaving it keeps what was typed, Esc drops
/// it (`onCommit(nil)`).
struct ColourTabRenameField: View {
    let colour: Color
    let initial: String
    let onCommit: (String?) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(colour).frame(width: 10, height: 10)
            MarkerRenameField(initial: initial, font: .system(size: 12), commitsOnFocusLoss: true,
                              onCommit: onCommit)
                .frame(width: 180)
        }
        .padding(10)
    }
}

/// A tab of a row being dragged: the frames are frozen at the start of the drag (@see TabReorder).
struct ColourTabDrag {
    let from: Int
    let frames: [CGRect]
    var dx: CGFloat = 0
}

extension View {
    /// Reordering by drag, the project tabs' gesture: the dragged tab follows the hand and its neighbours
    /// slide aside to show where it would land. `space` is a coordinate space laid on the row (inside its
    /// scroll view); `frames` gives the tabs' frames in it, in row order, and `onFrame` collects them.
    /// `onDrop` receives the landing index in the row without the dragged tab.
    func colourTabReorder(position: Int, drag: Binding<ColourTabDrag?>, space: String, spacing: CGFloat,
                          frames: @escaping () -> [CGRect], onFrame: @escaping (CGRect) -> Void,
                          onDrop: @escaping (Int) -> Void) -> some View {
        var offset: CGFloat = 0
        if let d = drag.wrappedValue {
            if d.from == position {
                offset = d.dx
            } else {
                let target = TabReorder.targetIndex(frames: d.frames, dragged: d.from, dx: d.dx)
                offset = TabReorder.shift(of: position, dragged: d.from, target: target,
                                          frames: d.frames, spacing: spacing)
            }
        }
        return self
            .onGeometryChangeCompat(for: CGRect.self, of: { $0.frame(in: .named(space)) }, action: onFrame)
            .offset(x: offset)
            .zIndex(drag.wrappedValue?.from == position ? 1 : 0)
            // High priority, or the tab's tap takes a short drag over (@see ClickAfterDrag).
            .highPriorityGesture(
                DragGesture(minimumDistance: ClickAfterDrag.shakyClickPx, coordinateSpace: .named(space))
                    .onChanged {
                        if drag.wrappedValue?.from != position {
                            drag.wrappedValue = ColourTabDrag(from: position, frames: frames())
                        }
                        drag.wrappedValue?.dx = $0.translation.width
                    }
                    .onEnded { value in
                        guard let d = drag.wrappedValue, d.from == position else { drag.wrappedValue = nil; return }
                        let target = TabReorder.targetIndex(frames: d.frames, dragged: position,
                                                            dx: value.translation.width)
                        drag.wrappedValue = nil
                        onDrop(target)
                    })
    }
}
