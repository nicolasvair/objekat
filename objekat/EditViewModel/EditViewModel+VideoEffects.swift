import Foundation

// MARK: - Image effects (the synoptic's Image mode)
//
// A picture object and a group carry `videoEffects`, a chain of image effects drawn by the preview and the
// export (@see VideoEffectsRender). The chain has the sound's shape — a series, parallel blocks, a gain and a
// mute per branch — and its gestures are the plugin chain's, under the same names (@see VideoEffectChain
// for the tree, SynopticModelMapping for the sound's counterparts). The engine never reads it: a change
// touches `items` only, and the picture index is rebuilt from it. ONE door writes it, `updateVideoEffects`,
// the image's `updateChainPlugins`.

extension EditViewModel {

    /// True for a group holding a picture, at any depth.
    private static func holdsPicture(_ o: SoundObject) -> Bool {
        if o.showsPicture { return true }
        if case .group(let children, _) = o.kind { return children.contains(where: holdsPicture) }
        return false
    }

    /// The object can carry image effects: a picture, or any group — a shader card on it makes an image out of
    /// nothing.
    func canHaveVideoEffects(_ id: UUID) -> Bool {
        guard let o = find(id: id) else { return false }
        return o.showsPicture || o.isGroup
    }

    /// A MIXED object — a group holding a picture, or a consolidated one.
    func isMixedVideoObject(_ id: UUID) -> Bool {
        guard let o = find(id: id) else { return false }
        return !o.isPicture && Self.holdsPicture(o)
    }

    /// The object's image chain (a tree: read it through `VideoEffectChain`).
    func videoEffects(of id: UUID) -> [VideoEffect] {
        find(id: id)?.videoEffects ?? []
    }

    /// The effect (or block) `effectID` of the object's chain, wherever it sits.
    func videoEffect(_ effectID: UUID, of id: UUID) -> VideoEffect? {
        VideoEffectChain.find(effectID, in: videoEffects(of: id))
    }

    /// The one door that writes a chain. No undo point: the caller pushes it (one per gesture).
    func updateVideoEffects(_ id: UUID, _ transform: (inout [VideoEffect]) -> Void) {
        update(id: id) { o in transform(&o.videoEffects) }
        isDirty = true
    }

    /// A whole new chain, as one gesture: one undo point, nothing when it does not change.
    @discardableResult
    private func applyVideoEffects(_ id: UUID, _ next: [VideoEffect]?) -> Bool {
        guard let next, next != videoEffects(of: id) else { return false }
        pushUndo()
        updateVideoEffects(id) { $0 = next }
        return true
    }

    // MARK: Cards

    /// Inserts a new effect at view index `index` (clamped; nil = the end) of the series `location`. One undo.
    @discardableResult
    /// `language`: a coded effect's. nil without it: the card would do nothing.
    func addVideoEffect(_ kind: VideoEffect.Kind, language: String = VideoShader.firstLanguage, to id: UUID,
                        into location: SeriesLocation = .root, at index: Int? = nil) -> UUID? {
        guard canHaveVideoEffects(id),
              let series = VideoEffectChain.seriesEntries(location, in: videoEffects(of: id)) else { return nil }
        var effect = VideoEffect.fresh(kind)
        if kind == .shader {
            guard let shader = VideoShader.fresh(language) else { return nil }
            effect.shader = shader
        }
        applyVideoEffects(id, VideoEffectChain.inserting(effect, into: location, at: index ?? series.count,
                                                         in: videoEffects(of: id)))
        return effect.id
    }

    /// Removes effects (or whole blocks), in ONE undo point. Their automation goes with them.
    func removeVideoEffects(_ effectIDs: Set<UUID>, from id: UUID) {
        let chain = videoEffects(of: id)
        let gone = Set(effectIDs.compactMap { VideoEffectChain.find($0, in: chain) }.flatMap { VideoEffect.leaves([$0]).map(\.id) + [$0.id] })
        guard !gone.isEmpty, applyVideoEffects(id, VideoEffectChain.simplified(VideoEffectChain.removing(effectIDs, from: chain)))
        else { return }
        removeVideoEffectAutomation(gone, of: id)
    }

    func removeVideoEffect(_ effectID: UUID, from id: UUID) {
        removeVideoEffects([effectID], from: id)
    }

    /// On / off of effects: all OFF if any of them was on, all ON otherwise (the sound's batch rule). One undo.
    func toggleVideoEffects(_ effectIDs: Set<UUID>, of id: UUID) {
        let chain = videoEffects(of: id)
        let anyOn = effectIDs.contains { VideoEffectChain.find($0, in: chain)?.isEnabled == true }
        applyVideoEffects(id, effectIDs.reduce(chain) { c, fx in
            VideoEffectChain.mappingEntry(fx, in: c) { var e = $0; e.isEnabled = !anyOn; return e }
        })
    }

    func toggleVideoEffect(_ effectID: UUID, of id: UUID) {
        toggleVideoEffects([effectID], of: id)
    }

    /// Sets an effect's on/off. One undo when it changes.
    func setVideoEffectEnabled(_ effectID: UUID, of id: UUID, _ on: Bool) {
        applyVideoEffects(id, VideoEffectChain.mappingEntry(effectID, in: videoEffects(of: id)) {
            var e = $0; e.isEnabled = on; return e
        })
    }

    /// Moves effects (a card or a selection, in reading order) to view index `index` of `location` — the
    /// synoptic's drag. One undo. False = no movement.
    @discardableResult
    func moveVideoEffects(_ effectIDs: [UUID], of id: UUID, to location: SeriesLocation = .root, at index: Int) -> Bool {
        applyVideoEffects(id, VideoEffectChain.moving(effectIDs, to: location, at: index, in: videoEffects(of: id)))
    }

    /// Independent copies of effects at view index `index` of `location` — the ⌥ drag. One undo.
    @discardableResult
    func copyVideoEffects(_ effectIDs: [UUID], of id: UUID, to location: SeriesLocation, at index: Int) -> [UUID]? {
        guard let r = VideoEffectChain.copying(effectIDs, to: location, at: index, in: videoEffects(of: id)),
              applyVideoEffects(id, r.chain) else { return nil }
        return r.copyIDs
    }

    // MARK: Parameters

    /// Sets one parameter (0…1). No undo point: a slider calls `beginVideoEffectEdit` once at the
    /// start of its drag.
    func setVideoEffectValue(_ effectID: UUID, of id: UUID, key: String, value: Double) {
        let v = min(max(value, 0), 1)
        updateVideoEffects(id) { chain in
            chain = VideoEffectChain.mappingEntry(effectID, in: chain) { var e = $0; e.values[key] = v; return e }
        }
    }

    func beginVideoEffectEdit() { pushUndo() }

    /// The settings of a « Transform » that differ from `old`, those a curve drives left alone. No undo point:
    /// the handles push one at the start of their pull.
    func setVideoTransform(_ effectID: UUID, of id: UUID, _ new: VideoTransform, from old: VideoTransform) {
        guard let e = videoEffect(effectID, of: id), e.kind == .transform else { return }
        for (key, value) in Self.settings(new, isLocked: e.proportions != nil)
        where !isVideoEffectParamAutomated(effectID, key: key, of: id) && abs(e.value(key) - value) > 1e-9 {
            setVideoEffectValue(effectID, of: id, key: key, value: value)
        }
    }

    /// The end of a pull: what it moved is what the automation band offers next; one that moved nothing leaves
    /// no undo point.
    func endVideoTransformEdit(_ effectID: UUID, of id: UUID, from old: VideoTransform) {
        guard let e = videoEffect(effectID, of: id) else { return }
        let was = Dictionary(uniqueKeysWithValues: Self.settings(old, isLocked: e.proportions != nil))
        let moved = was.keys.sorted().filter { abs((was[$0] ?? 0) - e.value($0)) > 1e-9 && !isVideoEffectParamAutomated(effectID, key: $0, of: id) }
        for key in moved { recordAutomationTouch(id, .videoEffect(effectID: effectID, key: key)) }
        settleIdleUndoPoints()
    }

    private static func settings(_ t: VideoTransform, isLocked: Bool) -> [(String, Double)] {
        [("width", VideoTransform.value(zoom: t.width)), ("x", VideoTransform.value(offset: t.x)),
         ("y", VideoTransform.value(offset: t.y)), ("angle", VideoTransform.value(degrees: t.angle))]
            + (isLocked ? [] : [("height", VideoTransform.value(zoom: t.height))])
    }

    /// The padlock of a « Transform »: closing it keeps the proportions as they are. One undo when it changes.
    func setVideoTransformLocked(_ effectID: UUID, of id: UUID, _ on: Bool) {
        applyVideoEffects(id, VideoEffectChain.mappingEntry(effectID, in: videoEffects(of: id)) { $0.transformLocked(on) })
    }

    /// Sets the points of one curve of a « Curves » effect. No undo point: the editor pushes one at the
    /// start of its gesture (`beginVideoEffectEdit`), as a slider does.
    func setVideoEffectCurve(_ effectID: UUID, of id: UUID, channel: VideoCurveSet.Channel,
                             points: [VideoCurvePoint]) {
        updateVideoEffects(id) { chain in
            chain = VideoEffectChain.mappingEntry(effectID, in: chain) { e in
                var n = e
                var set = n.curves ?? .identity
                set[channel] = points
                n.curves = set.isIdentity ? nil : set
                return n
            }
        }
    }

    /// Puts every curve of a « Curves » effect back to the straight line. One undo when it changes.
    func resetVideoEffectCurves(_ effectID: UUID, of id: UUID, channel: VideoCurveSet.Channel? = nil) {
        applyVideoEffects(id, VideoEffectChain.mappingEntry(effectID, in: videoEffects(of: id)) { e in
            var n = e
            if let channel {
                var set = n.curves ?? .identity
                set[channel] = VideoCurveSet.line
                n.curves = set.isIdentity ? nil : set
            } else {
                n.curves = nil
            }
            return n
        })
    }

    /// Chooses the table of a « LUT » effect. One undo when it changes.
    func setVideoEffectLUT(_ effectID: UUID, of id: UUID, _ ref: VideoLUTRef?) {
        applyVideoEffects(id, VideoEffectChain.mappingEntry(effectID, in: videoEffects(of: id)) { e in
            var n = e; n.lut = ref; return n
        })
    }

    /// When a « Datamosh » returns to the clean picture. One undo when it changes.
    func setVideoEffectMoshReset(_ effectID: UUID, of id: UUID, _ reset: VideoMosh.Reset) {
        applyVideoEffects(id, VideoEffectChain.mappingEntry(effectID, in: videoEffects(of: id)) { e in
            var n = e; n.moshReset = reset == .never ? nil : reset; return n
        })
    }

    /// How a shader source meets the picture before it. One undo when it changes.
    func setVideoEffectMix(_ effectID: UUID, of id: UUID, _ mix: VideoShader.Mix) {
        applyVideoEffects(id, VideoEffectChain.mappingEntry(effectID, in: videoEffects(of: id)) { e in
            var n = e; n.shader?.mix = mix == .blend ? nil : mix; return n
        })
    }

    /// Sets the code of a coded card. No undo point: the caller pushes it (a writing session is one step).
    /// Compiles (0.1 to 0.2 s the first time a code is seen). A code that does not work is kept as written,
    /// and the last one that worked goes on being drawn, its knobs with it. Returns the mistake. With its language
    /// away the card is left as it is.
    @discardableResult
    func setVideoEffectCode(_ effectID: UUID, of id: UUID, _ code: String) -> ShaderError? {
        guard let shader = videoEffect(effectID, of: id)?.shader else { return nil }
        let result = ShaderLibrary.shared.program(code, shader.languageID)
        if case .failure(let e) = result, e.reason == .absent { return e }
        updateVideoEffects(id) { chain in
            chain = VideoEffectChain.mappingEntry(effectID, in: chain) { e in
                guard e.kind == .shader else { return e }
                var n = e
                var h = shader
                switch result {
                case .success(let p):
                    h.code = code; h.working = nil; h.sliders = p.sliders
                    h.isSource = p.readsInput ? nil : true
                case .failure:
                    h.working = h.drawn == code ? nil : h.drawn
                    h.code = code
                }
                n.shader = h
                return n
            }
        }
        if case .failure(let e) = result { return e }
        return nil
    }

    // MARK: Models of coded effects

    /// Lays a model as a new card: its code is copied, the card owes it nothing afterwards. One undo.
    @discardableResult
    func addShaderModel(_ model: ShaderModel, to id: UUID, into location: SeriesLocation = .root, at index: Int? = nil) -> UUID? {
        let place = index ?? VideoEffectChain.seriesEntries(location, in: videoEffects(of: id))?.count ?? 0
        guard let fx = addVideoEffect(.shader, language: model.language, to: id, into: location, at: index) else { return nil }
        setVideoEffectCode(fx, of: id, model.code)
        updateVideoEffects(id) { chain in
            chain = VideoEffectChain.mappingEntry(fx, in: chain) { var e = $0; e.shader?.name = model.name; e.values = model.values; return e }
            // After another card, a generator shows both from the start.
            if place > 0, model.isSource {
                chain = VideoEffectChain.mappingEntry(fx, in: chain) {
                    var e = $0; if e.shader?.canMix == true { e.values[VideoShader.mixKey] = 0.5 }; return e
                }
            }
        }
        return fx
    }

    /// Keeps a card as a model of the user's, its knobs where they are, and gives the card its name. A code that
    /// does not work is not kept: the last one that did is. nil when `effectID` is no shader card.
    func saveShaderModel(_ effectID: UUID, of id: UUID, name: String) throws -> ShaderModel? {
        guard let e = videoEffect(effectID, of: id), let shader = e.shader else { return nil }
        let known = Set(shader.sliders.map(\.name))
        let model = try ShaderModelStore.of(shader.languageID).save(name, code: shader.drawn, isSource: shader.isSource == true,
                                                    values: e.values.filter { known.contains($0.key) })
        renameShaderCard(effectID, of: id, model.name)
        return model
    }

    /// Names a shader card; empty = its language's name again. One undo when it changes.
    func renameShaderCard(_ effectID: UUID, of id: UUID, _ name: String) {
        applyVideoEffects(id, VideoEffectChain.mappingEntry(effectID, in: videoEffects(of: id)) {
            var e = $0; e.shader?.name = PluginPresetLibrary.normalisedName(name); return e
        })
    }

    /// The name of the card that makes a group's image, when one does.
    static func sourceCardName(_ o: SoundObject) -> String? {
        guard o.isGroup, !o.videoEffects.isEmpty,
              let e = VideoShader.cards(o.videoEffects).last(where: { $0.shader?.isSource == true }) else { return nil }
        return e.shownName
    }

    /// The folder imported `.cube` files are copied into, so that the project carries them as it carries its
    /// sounds: `<project>/luts/`. nil = a project never saved (the file is then used where it is).
    var lutFolder: URL? { projectFolder?.appendingPathComponent("luts", isDirectory: true) }

    /// Imports a `.cube` file into the effect (@see importLUTFile), then chooses it. One undo.
    /// Returns nil when done, the reason otherwise.
    @discardableResult
    func importVideoEffectLUT(_ effectID: UUID, of id: UUID, from url: URL) -> String? {
        switch importLUTFile(url) {
        case .success(let path): setVideoEffectLUT(effectID, of: id, .file(path)); return nil
        case .failure(let f): return f.reason
        }
    }

    /// A `.cube` file checked, then copied into `luts/` (a file already there is used as is, one of the same
    /// name and other content gets a numbered name). The path to store, or why not.
    func importLUTFile(_ url: URL) -> Result<String, VideoCubeParser.Failure> {
        if let why = VideoLUTStore.validate(url) { return .failure(.init(reason: why)) }
        guard let folder = lutFolder,
              !url.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") else {
            return .success(url.path)
        }
        let fm = FileManager.default
        do {
            try Self.createFolder(folder, inProject: folder.deletingLastPathComponent())
            let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
            var dest = folder.appendingPathComponent(url.lastPathComponent)
            var n = 2
            while fm.fileExists(atPath: dest.path), !fm.contentsEqual(atPath: dest.path, andPath: url.path) {
                dest = folder.appendingPathComponent("\(base) \(n).\(ext)"); n += 1
            }
            if !fm.fileExists(atPath: dest.path) { try fm.copyItem(at: url, to: dest) }
            return .success(dest.path)
        } catch {
            return .failure(.init(reason: error.localizedDescription))
        }
    }

    // MARK: Parallel blocks (the sound's `synopticBranch` / `removeVoice` / `setVoiceGain` / `setVoiceMute`)

    /// A drag down-right out of a '+': the run under it, the selection deciding (@see SynopticBranchRun).
    /// One undo. nil = refused.
    @discardableResult
    func branchVideoEffects(_ id: UUID, location: SeriesLocation, at index: Int, selection: Set<UUID>) -> [UUID]? {
        let chain = videoEffects(of: id)
        guard let series = VideoEffectChain.seriesEntries(location, in: chain) else { return nil }
        let run = SynopticBranchRun.forPlus(at: index,
                                            in: VideoEffectChain.branchRunElements(series, selection: selection))
        guard applyVideoEffects(id, VideoEffectChain.branching(run: run, at: location, insertIndex: index, in: chain))
        else { return nil }
        return run
    }

    /// "Create a parallel branch" from a card's menu: the selected run round the card, or the card alone.
    @discardableResult
    func branchVideoEffects(_ id: UUID, around effectID: UUID, selection: Set<UUID>) -> [UUID]? {
        let chain = videoEffects(of: id)
        guard let (location, _) = VideoEffectChain.locate(effectID, in: chain),
              let series = VideoEffectChain.seriesEntries(location, in: chain),
              let run = SynopticBranchRun.around(effectID,
                                                 in: VideoEffectChain.branchRunElements(series, selection: selection)),
              applyVideoEffects(id, VideoEffectChain.branching(run: run, at: location, insertIndex: 0, in: chain))
        else { return nil }
        return run
    }

    /// Removes a branch (and what it holds). One undo; a block left with one branch is folded back.
    func removeVideoVoice(_ id: UUID, blockID: UUID, voiceIndex: Int) {
        let chain = videoEffects(of: id)
        let voice = VideoEffectChain.seriesEntries(.voice(blockID: blockID, voiceIndex: voiceIndex), in: chain) ?? []
        guard applyVideoEffects(id, VideoEffectChain.removingVoice(blockID, voiceIndex, in: chain)) else { return }
        removeVideoEffectAutomation(Set(VideoEffect.leaves(voice).map(\.id)), of: id)
    }

    /// A branch's weight in dB. No undo point: the box pushes one at the start of its drag (`onBeginGainEdit`).
    func setVideoVoiceGain(_ id: UUID, blockID: UUID, voiceIndex: Int, dB: Float) {
        updateVideoEffects(id) { $0 = VideoEffectChain.settingVoiceGain(blockID, voiceIndex, dB, in: $0) }
    }

    /// A branch's mute. No undo point of its own: the caller wraps it (`edit {}`), as the sound's does.
    func setVideoVoiceMute(_ id: UUID, blockID: UUID, voiceIndex: Int, muted: Bool) {
        updateVideoEffects(id) { $0 = VideoEffectChain.settingVoiceMute(blockID, voiceIndex, muted, in: $0) }
    }

    // MARK: Automation

    /// The automation rows of effects that have just left the chain go with them — and their touch memory,
    /// which would otherwise offer a row for a parameter that is gone.
    func removeVideoEffectAutomation(_ effectIDs: Set<UUID>, of id: UUID) {
        guard !effectIDs.isEmpty else { return }
        func names(_ ref: ParamRef) -> Bool {
            if case .videoEffect(let fx, _) = ref { return effectIDs.contains(fx) }
            return false
        }
        guard let o = find(id: id),
              o.automation.contains(where: { names($0.param) }) || o.automationTouchOrder.contains(where: names)
        else { return }
        update(id: id) { o in
            o.automation.removeAll { names($0.param) }
            o.automationTouchOrder.removeAll(where: names)
        }
    }

    /// The parameter carries a curve: the curve rules, the slider no longer answers (the sound's rule).
    func isVideoEffectParamAutomated(_ effectID: UUID, key: String, of id: UUID) -> Bool {
        find(id: id)?.hasAutomationPoints(.videoEffect(effectID: effectID, key: key)) ?? false
    }
}

extension VideoEffectParam {
    /// What the interface calls it.
    var label: String { isNamed ? labelKey : L(labelKey) }
}

extension VideoEffect {
    /// The name on its card: its own, its language's, or its kind's.
    var shownName: String {
        guard kind == .shader, let shader else { return L(kind.labelKey) }
        return shader.name ?? ShaderLanguage.name(shader.languageID)
    }
}
