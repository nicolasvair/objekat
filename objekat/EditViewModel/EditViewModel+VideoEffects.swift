import Foundation

// MARK: - Image effects (the synoptic's Image mode)
//
// A picture object and a group carry `videoEffects`, a series of image effects drawn by the preview
// and the export (@see VideoEffectsRender). The engine never reads them: a change touches `items`
// only, and the picture index is rebuilt from it.

extension EditViewModel {

    /// True for a group holding a picture, at any depth.
    private static func holdsPicture(_ o: SoundObject) -> Bool {
        if o.isPicture { return true }
        if case .group(let children, _) = o.kind { return children.contains(where: holdsPicture) }
        return false
    }

    /// The object can carry image effects: a picture, or a group holding one.
    func canHaveVideoEffects(_ id: UUID) -> Bool {
        guard let o = find(id: id) else { return false }
        return o.isPicture || (o.isGroup && Self.holdsPicture(o))
    }

    /// A MIXED object — a group holding a picture: its synoptic offers the Image / Sound switch.
    /// A picture alone has no sound and opens straight onto its Image mode.
    func isMixedVideoObject(_ id: UUID) -> Bool {
        guard let o = find(id: id) else { return false }
        return o.isGroup && Self.holdsPicture(o)
    }

    func videoEffects(of id: UUID) -> [VideoEffect] {
        find(id: id)?.videoEffects ?? []
    }

    /// Inserts a new effect at `index` (clamped) of the object's series. One undo step.
    @discardableResult
    func addVideoEffect(_ kind: VideoEffect.Kind, to id: UUID, at index: Int? = nil) -> UUID? {
        guard canHaveVideoEffects(id) else { return nil }
        let effect = VideoEffect(kind: kind)
        pushUndo()
        update(id: id) { o in
            let i = min(max(index ?? o.videoEffects.count, 0), o.videoEffects.count)
            o.videoEffects.insert(effect, at: i)
        }
        return effect.id
    }

    func removeVideoEffect(_ effectID: UUID, from id: UUID) {
        guard videoEffects(of: id).contains(where: { $0.id == effectID }) else { return }
        pushUndo()
        update(id: id) { $0.videoEffects.removeAll { $0.id == effectID } }
    }

    func toggleVideoEffect(_ effectID: UUID, of id: UUID) {
        guard videoEffects(of: id).contains(where: { $0.id == effectID }) else { return }
        pushUndo()
        update(id: id) { o in
            if let i = o.videoEffects.firstIndex(where: { $0.id == effectID }) { o.videoEffects[i].isEnabled.toggle() }
        }
    }

    /// Moves an effect to `index` of the series (the index of the series WITHOUT it). One undo step.
    func moveVideoEffect(_ effectID: UUID, of id: UUID, to index: Int) {
        var list = videoEffects(of: id)
        guard let from = list.firstIndex(where: { $0.id == effectID }) else { return }
        let e = list.remove(at: from)
        list.insert(e, at: min(max(index, 0), list.count))
        guard list != videoEffects(of: id) else { return }
        pushUndo()
        update(id: id) { $0.videoEffects = list }
    }

    /// Sets one parameter (0…1). No undo point: a slider calls `beginVideoEffectEdit` once at the
    /// start of its drag.
    func setVideoEffectValue(_ effectID: UUID, of id: UUID, key: String, value: Double) {
        let v = min(max(value, 0), 1)
        update(id: id) { o in
            if let i = o.videoEffects.firstIndex(where: { $0.id == effectID }) { o.videoEffects[i].values[key] = v }
        }
        isDirty = true
    }

    func beginVideoEffectEdit() { pushUndo() }
}
