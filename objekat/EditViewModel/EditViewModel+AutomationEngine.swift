import Foundation

// The curves seen from the engine. It reads them in the document it is handed (@see EditViewModel+RustEngine), where
// the points are in time RELATIVE to the start of the object (@see AutomationPoint): a move or a trim touches no point.
// A muted or un-soloed object stays silent whatever its volume curve says.
//
// A STATIC FADER VS A CURVE: no offset, no composition. As soon as a parameter carries a
// point, the curve is the authority and the model's static setting is no longer heard — it stays written,
// and becomes the parameter's value again as soon as the last point goes (the engine takes the
// last explicit value back by itself). The interface greys the setting out so that this is legible
// (@see EditViewModel.isAutomated).
extension EditViewModel {

    // MARK: - Engine addressing

    /// The translation of a `ParamRef` into an engine target — the exact triple
    /// `setAutomationCurve:forObject:target:targetKey:paramID:` expects. nil for the old trims
    /// (`chainInGain` / `chainOutGain`): the engine has none any more (format 25) — their curves were
    /// moved onto gain stages at load (@see LegacyGainMigration).
    static func engineTarget(for ref: ParamRef) -> (target: OBJAutomationTarget,
                                                   key: String?, paramID: String?)? {
        switch ref {
        case .volume:          return (.volume,   nil, nil)
        case .pan:             return (.pan,      nil, nil)
        case .speed:           return nil   // not a parameter: a warp (@see EditViewModel+Speed)
        case .videoEffect:     return nil   // the picture is drawn in Swift (@see VideoEffectsRender)
        case .chainInGain, .chainOutGain: return nil
        case .send(let auxID): return (.send,     auxID.uuidString, nil)
        case .plugin(let pluginKey, let paramID):
            // `uuid` serves only the API's symmetry on the engine side: a pluginKey is unique in
            // the Edit, and it is the one that names the carrier (@see automatableParamForObject:).
            return (.plugin, pluginKey.uuidString, paramID)
        }
    }

    // MARK: - Conversion

    /// The same conversion WITHOUT the composition with listening: the curve as the model holds it,
    /// whatever mute or solo says. What a bake needs — a solo elsewhere must not take the gain curve
    /// out of a wave (@see EditViewModel.contentRenderFaders).
    func modelCurvePoints(_ ref: ParamRef, on object: SoundObject) -> [[String: Any]] {
        guard let lane = object.automation.first(where: { $0.param == ref }),
              !lane.points.isEmpty else { return [] }
        let origin = object.automationOrigin
        // Bent segments are SAMPLED into straight ones first: the engine does not know
        // the curve family the editor draws (@see AutomationCurveShape), so it is
        // only ever handed straight segments — and the ±1 steps, which both define identically.
        // Sampling in the stored unit is exact for every target: the engine reads volume, pan and
        // sends in that unit, and a plugin's denormalisation below is affine.
        let sampled = AutomationCurveShape.engineSegments(lane.sortedPoints, range: ref.valueRange)
        // Conversion into EDIT time first, bounding second: a trim of the left edge leaves
        // points at a negative RELATIVE time (matter masked, not destroyed — @see
        // AutomationLane.shifted), and they are perfectly legitimate as long as `start + t` stays
        // positive. It is even what gives the parameter the right value from the clip's very first
        // frame. Only the TIMELINE's zero cannot be crossed, and the engine would clip there in
        // silence (@see AutomationCurveMath.clippedAtZero).
        let edit = AutomationCurveMath.clippedAtZero(
            sampled.map { AutomationPoint(t: origin + $0.t, v: $0.v, c: $0.c) },
            default: ref.neutralValue)
        // A plugin parameter is stored NORMALISED 0…1 and is not necessarily so on the engine side
        // (a built-in speaks in hertz or in dB, and the engine clamps to ITS range). This is the only
        // place where the two conventions meet (@see EditViewModel+AutomationTargets).
        guard case .plugin(let pluginKey, let paramID) = ref else {
            return edit.map { ["t": $0.t, "v": $0.v, "c": $0.c] }
        }
        return edit.map {
            ["t": $0.t,
             "v": denormalizedPluginValue($0.v, pluginKey: pluginKey, paramID: paramID),
             "c": $0.c]
        }
    }

    // MARK: - The push

    // MARK: - Legibility on the interface side

    /// True if this parameter is driven by a curve — hence if its static setting is no longer
    /// heard. The views use it to grey out the corresponding control: without it, a fader that
    /// does nothing when moved would look like a breakdown.
    func isAutomated(_ ref: ParamRef, on object: SoundObject) -> Bool {
        object.automation.contains { $0.param == ref && !$0.points.isEmpty }
    }

    /// The same question by id — the convenient form for the views, which hold a selection id.
    func isAutomated(_ ref: ParamRef, on objectID: UUID) -> Bool {
        guard let obj = find(id: objectID) else { return false }
        return isAutomated(ref, on: obj)
    }
}
