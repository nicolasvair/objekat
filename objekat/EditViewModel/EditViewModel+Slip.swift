import Foundation

// MARK: - Slip: sliding the content INSIDE a clip's window
//
// The window (startTime / duration) does not move: only the source offset changes, so "what is
// heard at that point of the timeline" moves forwards or backwards in the file. Gesture: ⌥ + drag
// on the UPPER BAND — a time selection laid down, or simply the top half of a block: no prior
// selection is required (see TimelineView+DragHandler). Offset convention:
// `sourceOffset` is in SOURCE SECONDS, invariant of speed — a timeline delta converts to
// ×speed (see the design note on the varispeed offset).

extension EditViewModel {

    /// Repositions a clip's content within its window. The offset is bounded by the file (@see `slipRange`).
    func setSourceOffset(id: UUID, to offset: Double) {
        update(id: id) { obj in
            guard let range = Self.slipRange(obj) else { return }
            obj.sourceOffset = min(max(range.lowerBound, offset), range.upperBound)
        }
        if let obj = find(id: id) { syncPosition(obj) }
        isDirty = true
    }

    /// The offsets the content can slide through: what is PLAYED stays inside the file — the whole range the window
    /// covers, or, looping, the pattern alone (the window is longer than its matter on purpose). nil without a file.
    static func slipRange(_ obj: SoundObject) -> ClosedRange<Double>? {
        guard let r = obj.reading else { return nil }
        guard r.lap != nil, let s = r.fileSlice else {
            return 0 ... max(0, r.fileDuration - r.warp.source(at: r.duration))
        }
        let lo = min(0, -(r.isReversed ? s.start : min(s.start, r.sourceOffset)))
        let hi = max(0, r.fileDuration - (r.isReversed ? max(s.end, r.entry) : s.end))
        return r.sourceOffset + lo ... r.sourceOffset + hi
    }

    /// Clips (leaves with a file) touched by a time selection, at any depth of nesting.
    /// Groups, auxes and MIDI clips have no source offset: they do not "slip" themselves —
    /// a FOLDED group, on the other hand, hands over its content (below).
    func slippableClips(inLanes lanes: Set<Int>, from t1: Double, to t2: Double) -> [SoundObject] {
        var out: [SoundObject] = []
        for e in laneEntries where lanes.contains(e.displayLane) {
            let item = e.item
            guard e.absStart < t2, e.absStart + item.duration > t1 else { continue }
            if item.isClip, item.fileDuration > 0 { out.append(item); continue }
            // A FOLDED group: its children have no display lane of their own, its own row is what
            // stands for them — covering the group is covering its content. Without this descent,
            // a selection laid over closed groups (the common case) found nothing to slip and the
            // gesture fell back silently on drawing a selection.
            // An UNFOLDED group, on the other hand, shows its children on their own lanes: they are
            // already in `laneEntries` and only come in if the selection reaches down to them — what
            // is taken is then what is seen, no more and no less.
            if item.isGroup, !item.showsChildrenInline {
                appendSlippable(in: item, from: t1, to: t2, into: &out)
            }
        }
        return out
    }

    /// The slippable clips of ONE grabbed object: itself if it carries a file, otherwise the whole
    /// content of a group (at any depth, folded or not — it is the whole block that is being
    /// grabbed). Used by a slip taken directly on an object, with no prior time selection.
    /// An aux or a MIDI clip has no source offset: nothing to slip.
    func slippableClips(in object: SoundObject) -> [SoundObject] {
        if object.isClip, object.fileDuration > 0 { return [object] }
        guard object.isGroup else { return [] }
        var out: [SoundObject] = []
        appendSlippable(in: object, from: -.infinity, to: .infinity, into: &out)
        return out
    }

    /// Descends into an unfolded group: its clips (and those of its sub-groups) whose window
    /// crosses [t1, t2]. Children's startTimes are ABSOLUTE, as everywhere.
    private func appendSlippable(in group: SoundObject, from t1: Double, to t2: Double,
                                 into out: inout [SoundObject]) {
        guard case .group(let children, _) = group.kind else { return }
        for c in children {
            guard c.startTime < t2, c.startTime + c.duration > t1 else { continue }
            if c.isClip, c.fileDuration > 0 { out.append(c) }
            else if c.isGroup { appendSlippable(in: c, from: t1, to: t2, into: &out) }
        }
    }
}
