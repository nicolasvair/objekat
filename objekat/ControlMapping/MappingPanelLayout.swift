import SwiftUI
import Perception

// MARK: - The mapping panel at the bottom of the timeline: its height, and the grip above it
//
// The mapping list opens either as a panel under the timeline (the default) or as a window of its own
// (@see `MidiMappingWindow`). Which of the two, and the panel's height, are the APP's (`ObjekatPreferences`), never the
// project's. Same shape as the left panel (@see Shared/LeftPanelLayout, App/LeftPanelDivider): a height we hold, and a handle
// of ours that writes it.

enum MappingPanelLayout {
    static let minHeight: Double = 200
    static let defaultHeight: Double = 340
    /// What the timeline keeps whatever the panel asks for.
    static let minTimelineHeight: Double = 160
    static let dividerHeight: Double = 5

    /// `height` brought into range. A container too short for both keeps the panel at its minimum. A number that is not
    /// finite is the default.
    static func clampedHeight(_ height: Double, containerHeight: Double) -> Double {
        let h = height.isFinite ? height : defaultHeight
        let ceiling = max(minHeight, containerHeight - minTimelineHeight - dividerHeight)
        return min(max(h, minHeight), ceiling)
    }
}

/// The line between the timeline and the mapping panel. Travel measured in GLOBAL coordinates: the handle moves under the hand.
struct MappingPanelDivider: View {
    let height: Double
    let containerHeight: Double
    let onDrag: (Double) -> Void
    let onEnd: (Double) -> Void

    @State private var startHeight: Double? = nil

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(height: 1)
            .frame(height: MappingPanelLayout.dividerHeight)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .cursorZone(.resizeUpDown)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { v in onDrag(reached(v)) }
                    .onEnded { v in
                        let h = reached(v)
                        startHeight = nil
                        onDrag(h)
                        onEnd(h)
                    }
            )
    }

    private func reached(_ v: DragGesture.Value) -> Double {
        let start = startHeight ?? MappingPanelLayout.clampedHeight(height, containerHeight: containerHeight)
        if startHeight == nil { startHeight = start }
        return MappingPanelLayout.clampedHeight(start - (v.location.y - v.startLocation.y), containerHeight: containerHeight)
    }
}

/// The zone at the bottom of the timeline, its height set by the hand: the mapping list or the MIDI editor, one at a time.
struct TimelineBottomPanel<Content: View>: View {
    let containerHeight: Double
    @ViewBuilder let content: () -> Content

    /// The height under the hand; the app's own is written when it lets go.
    @State private var held: Double? = nil

    var body: some View { WithPerceptionTracking {
        let height = held ?? ObjekatPreferences.shared.mappingPanelHeight ?? MappingPanelLayout.defaultHeight
        VStack(spacing: 0) {
            MappingPanelDivider(height: height, containerHeight: containerHeight,
                                onDrag: { held = $0 },
                                onEnd: { ObjekatPreferences.shared.mappingPanelHeight = $0; held = nil })
            content()
                .frame(height: MappingPanelLayout.clampedHeight(height, containerHeight: containerHeight))
                .clipped()
        }
    } }
}
