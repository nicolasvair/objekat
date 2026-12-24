import SwiftUI
import Perception

// MARK: - Mapping mode, seen
//
// While mapping mode is on: a pink border round the window and a « MAPPING » banner (ContentView), and on every control a
// controller can drive — an outline under the pointer, a fill once it is the function waiting for a controller, a small tag
// (« CC 12 ») when it is already mapped. Off, a control costs one flag read.
//
// `.mappingTarget(…)` goes INSIDE `.automationLocked` / `.disabled`: a control that does not answer the hand is not outlined.
// The view model comes through the environment (`mappingContext`), set by the surfaces that show such controls.

/// Mapping mode's own colour: orange says a warning.
enum MappingColor { static let tint = Color.pink }

private struct MappingContextKey: EnvironmentKey {
    static let defaultValue: EditViewModel? = nil
}

extension EnvironmentValues {
    var mappingContext: EditViewModel? {
        get { self[MappingContextKey.self] }
        set { self[MappingContextKey.self] = newValue }
    }
}

extension View {
    /// The functions this control drives (several for a control that speaks for a whole selection). Evaluated in mapping mode only.
    func mappingTarget(_ targets: @escaping @autoclosure () -> [ControlTarget?]) -> some View {
        modifier(MappingTargetModifier(targets: targets))
    }
}

private struct MappingTargetModifier: ViewModifier {
    let targets: () -> [ControlTarget?]
    @Environment(\.mappingContext) private var viewModel
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering = $0 }
            .overlay {
                if let viewModel {
                    MappingHighlight(viewModel: viewModel, targets: targets, hovering: hovering, enabled: isEnabled)
                        .allowsHitTesting(false)
                }
            }
            .zIndex(1)
    }
}

private struct MappingHighlight: View {
    let viewModel: EditViewModel
    let targets: () -> [ControlTarget?]
    let hovering: Bool
    let enabled: Bool

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        if viewModel.controlLearn.active {
            let mine = targets().compactMap { $0 }.filter { viewModel.controlTargetIsLearnable($0) }
            if !mine.isEmpty { highlight(mine) }
        }
    }

    private func highlight(_ mine: [ControlTarget]) -> some View {
        let learn = viewModel.controlLearn
        let pending = learn.pending.map { mine.contains($0) } ?? false
        let waiting = pending && learn.boundMappingID == nil
        let tag = viewModel.controlMappingTag(mine)
        return ZStack {
            RoundedRectangle(cornerRadius: 4).fill(MappingColor.tint.opacity(pending ? 0.35 : 0))
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(MappingColor.tint, lineWidth: 1.5)
                .opacity(pending || (hovering && enabled) ? 1 : 0)
        }
        .overlay(alignment: .top) {
            if waiting {
                label(Text(L("mapping.mode.moveController"))).offset(y: -16)
            } else if let tag {
                label(Text(verbatim: tag)).offset(y: -9)
            }
        }
    }

    private func label(_ text: Text) -> some View {
        text.font(.system(size: 8, weight: .bold))
            .foregroundColor(.black)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Capsule().fill(MappingColor.tint))
            .fixedSize()
    }
}

extension EditViewModel {
    /// « CC 12 », « C3 », « ⌥F5 », « /fader1 » — the controller of the first mapping onto one of `targets`, « +1 » for each
    /// other. nil when none is mapped.
    func controlMappingTag(_ targets: [ControlTarget]) -> String? {
        let mapped = controlMappings.filter { targets.contains($0.target) }
        guard let first = mapped.first else { return nil }
        let name: String
        switch first.source {
        case .midiCC(_, _, let number):  name = "CC \(number)"
        case .midiNote(_, _, let note):  name = Self.midiNoteName(note)
        case .osc(let address):          name = "/" + (address.split(separator: "/").last.map(String.init) ?? "")
        case .key:                       name = controlSourceLabel(first.source)
        }
        return mapped.count > 1 ? "\(name) +\(mapped.count - 1)" : name
    }

    /// The function a parameter of `hostID` is, `hostID` being an object or a BUS (which only offers its plugins).
    func controlTarget(host hostID: UUID, _ ref: ParamRef) -> ControlTarget? {
        guard stems.contains(where: { $0.id == hostID }) else { return .param(objectID: hostID, ref: ref) }
        guard case .plugin(let key, let paramID) = ref else { return nil }
        return .stemPlugin(stemID: hostID, pluginKey: key, paramID: paramID)
    }

    /// The function a parameter of a plugin is, whoever carries the plugin.
    func controlTarget(plugin key: UUID, _ paramID: String) -> ControlTarget? {
        guard let host = objectIDOwningPlugin(key)
                ?? stems.first(where: { SoundObject.containsPlugin(key, in: $0.plugins) })?.id else { return nil }
        return controlTarget(host: host, .plugin(pluginKey: key, paramID: paramID))
    }
}

/// « MAPPING — what is waited for », across the window while mapping mode is on.
struct MappingModeBanner: View {
    let viewModel: EditViewModel

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        if viewModel.controlLearn.active {
            HStack(spacing: 10) {
                Text(L("mapping.mode.title")).font(.system(size: 12, weight: .heavy))
                Text(viewModel.controlLearnHint()).font(.callout).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .foregroundColor(.black)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity)
            .background(MappingColor.tint)
        }
    }
}

/// The pink border of the window while mapping mode is on.
struct MappingModeBorder: View {
    let viewModel: EditViewModel

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        if viewModel.controlLearn.active {
            Rectangle().strokeBorder(MappingColor.tint, lineWidth: 3).allowsHitTesting(false)
        }
    }
}
