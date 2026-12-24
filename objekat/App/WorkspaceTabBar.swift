import SwiftUI
import Perception

/// The project-tabs strip (INC 1) — shown by `ContentView` only once there are two tabs or more
/// (@see `ContentView.body`): with a single project open it simply is not there, costing nothing
/// to look at.
struct WorkspaceTabBar: View {
    var workspace: Workspace

    private static let barHeight: CGFloat = 24
    private static let spacing: CGFloat = 4
    // `nonisolated`: read inside `onGeometryChange`'s `@Sendable` closure.
    private nonisolated static let coordinateSpaceName = "workspaceTabBar"

    // Reordering the strip by drag. `liveFrames` tracks every tab's X-range continuously, in the
    // strip's own coordinate space; a drag FREEZES the order and those frames on its first move
    // and is judged against that snapshot to the end (@see TabReorder — the neighbours move to
    // make room, so live frames would be compared against themselves). nil the rest of the time.
    @State private var liveFrames: [UUID: CGRect] = [:]
    @State private var drag: TabDrag?

    private struct TabDrag {
        let id: UUID
        let order: [UUID]
        let frames: [CGRect]
        var dx: CGFloat = 0

        var from: Int? { order.firstIndex(of: id) }
        var target: Int? { from.map { TabReorder.targetIndex(frames: frames, dragged: $0, dx: dx) } }

        /// The dragged tab follows the hand; a neighbour slides aside by `TabReorder.shift`.
        func offset(for tabID: UUID) -> CGFloat {
            if tabID == id { return dx }
            guard let from, let target, let index = order.firstIndex(of: tabID) else { return 0 }
            return TabReorder.shift(of: index, dragged: from, target: target,
                                    frames: frames, spacing: WorkspaceTabBar.spacing)
        }
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Self.spacing) {
                ForEach(workspace.tabs) { tab in WithPerceptionTracking {
                    let isDragged = drag?.id == tab.id
                    let offset = drag?.offset(for: tab.id) ?? 0
                    TabCapsule(workspace: workspace, tab: tab)
                        .onGeometryChangeCompat(for: CGRect.self,
                                                of: { $0.frame(in: .named(Self.coordinateSpaceName)) }) { frame in
                            liveFrames[tab.id] = frame
                        }
                        .offset(x: offset)
                        // The neighbours glide aside; the dragged tab does NOT animate — it is
                        // under the hand, and an animation there would make it lag the pointer.
                        .animation(isDragged ? nil : Animation.easeOut(duration: 0.15), value: offset)
                        .zIndex(isDragged ? 1 : 0)
                        // High priority, or the capsule's tap takes a short drag over (@see ClickAfterDrag).
                        .highPriorityGesture(tabDragGesture(for: tab))
                } }

                Button {
                    // A refusal is said, as a switch's is (@see TabCapsule): dropped, the button
                    // just did nothing.
                    if case .failure(.blocked(let reasonKey)) = workspace.newTab() {
                        workspace.session.viewModel.refuse(L(reasonKey), title: L("tabs.switch.refused.title"))
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .medium))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .helpIf(L("tabs.new.help"))
            }
            .padding(.horizontal, 8)
            .coordinateSpace(name: Self.coordinateSpaceName)
        }
        .frame(height: Self.barHeight)
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    // MARK: - Reordering the strip by drag

    /// The minimum distance is what keeps the click: a hand that does not travel never starts the
    /// drag, so the capsule's tap (select) and its ✕ (close) answer exactly as before. The
    /// translation is read in the STRIP's coordinate space, which the dragged tab's own offset
    /// does not move — read in the tab's local space it would chase itself.
    private func tabDragGesture(for tab: WorkspaceTab) -> some Gesture {
        DragGesture(minimumDistance: ClickAfterDrag.shakyClickPx, coordinateSpace: .named(Self.coordinateSpaceName))
            .onChanged { value in
                if drag?.id != tab.id {
                    let order = workspace.tabs.map(\.id)
                    drag = TabDrag(id: tab.id, order: order,
                                   frames: order.map { liveFrames[$0] ?? .zero })
                }
                drag?.dx = value.translation.width
            }
            .onEnded { _ in
                guard let current = drag, current.id == tab.id, let target = current.target else {
                    drag = nil
                    return
                }
                // ONE transaction for the reorder and the end of the drag: each neighbour's
                // layout position and its shift move by equal and opposite amounts (it stays
                // put), and the dragged tab glides from where it was let go into its slot. A
                // refused move (a switch under way) simply glides it back home.
                withAnimation(.easeOut(duration: 0.15)) {
                    workspace.moveTab(tab.id, to: target)
                    drag = nil
                }
            }
    }
}

/// One capsule of the strip: the project's name, a dot while modified, a ✕ on hover to close.
private struct TabCapsule: View {
    var workspace: Workspace
    var tab: WorkspaceTab

    @State private var hovering = false

    private var isActive: Bool { tab.id == workspace.activeTabID }

    // Content + `onTapGesture` rather than a `Button`, so the strip's reordering `DragGesture`
    // can share the view (@see WorkspaceTabBar.tabDragGesture) — the same reason
    // `StemStripButton` made the same change. The ✕ stays a real `Button`: a child's gesture
    // wins over its parent's tap.
    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
            HStack(spacing: 5) {
                Text(workspace.displayName(for: tab))
                    .font(.system(size: 11, weight: isActive ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if workspace.isDirty(for: tab) {
                    Circle()
                        .fill(Color.secondary)
                        .frame(width: 5, height: 5)
                }

                // The close button takes the dirty dot's place on hover — the strip stays a fixed
                // width per tab rather than jumping as the mouse arrives.
                if hovering {
                    Button {
                        closeThisTab()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .buttonStyle(.plain)
                    .helpIf(L("tabs.close.help"))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 20)
            .contentShape(Rectangle())
        .onTapGesture {
            guard !isActive else { return }
            Task {
                if case .failure(.blocked(let reasonKey)) = await workspace.select(tab.id) {
                    workspace.session.viewModel.refuse(L(reasonKey), title: L("tabs.switch.refused.title"))
                }
            }
        }
        .accessibilityAddTraits(.isButton)
        .background(
            Capsule()
                .fill(isActive ? Color(nsColor: .selectedContentBackgroundColor).opacity(0.25)
                               : Color.clear)
        )
        .foregroundStyle(isActive ? Color.primary : Color.secondary)
        .onHover { hovering = $0 }
    }

    /// The same door as Cmd+W (`Workspace.closeWithConfirmation`), whether the tab clicked shut is
    /// the active one or not — one question, one way of saving, for both.
    private func closeThisTab() {
        workspace.closeWithConfirmation(tab.id)
    }
}
