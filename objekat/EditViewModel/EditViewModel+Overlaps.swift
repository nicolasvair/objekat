import Foundation

extension EditViewModel {

    /// What an object covered by another leaves: a piece shorter than this is deleted (M-EDI-10).
    static let shortestRemnant = 0.01

    // MARK: - Overwrite (resolving overlaps)

    /// The operation to apply to an overlapped group (the same rules as clips).
    private enum GroupOverlapOp {
        case delete(UUID)
        case trimStart(UUID, to: Double, end: Double)        // keep [to, end]
        case trimEnd(UUID, to: Double, start: Double)        // keep [start, to]
        case hole(UUID, ns: Double, ne: Double, start: Double, end: Double)
    }

    /// Resolves the overlaps for an item (clip or group), top-level or a child of
    /// a group at any depth.
    /// An object cut in two by the one laid over it LINKS its pieces, whatever the gesture chose for its copies.
    func resolveOverlaps(for id: UUID) { linkingCopies { resolveOverlap(of: id) } }

    private func resolveOverlap(of id: UUID) {
        if let new = items.first(where: { $0.id == id }) {
            _resolveTopLevel(new: new)
            return
        }
        guard let child = find(id: id),
              let parent = parentGroup(for: id),
              case .group(let children, _) = parent.kind
        else { return }
        _resolveChild(id: id, child: child, children: children, parent: parent)
    }

    /// Classifies the overlap of an existing group [es, ee] by a new item [ns, ne].
    private func _groupOp(id: UUID, es: Double, ee: Double,
                          ns: Double, ne: Double, minDur: Double) -> GroupOverlapOp {
        if ns <= es && ne >= ee { return .delete(id) }
        if ns <= es {
            return (ee - ne < minDur) ? .delete(id) : .trimStart(id, to: ne, end: ee)
        }
        if ne >= ee {
            return (ns - es < minDur) ? .delete(id) : .trimEnd(id, to: ns, start: es)
        }
        let lDur = ns - es
        let rDur = ee - ne
        if lDur >= minDur && rDur >= minDur { return .hole(id, ns: ns, ne: ne, start: es, end: ee) }
        if lDur >= minDur { return .trimEnd(id, to: ns, start: es) }
        if rDur >= minDur { return .trimStart(id, to: ne, end: ee) }
        return .delete(id)
    }

    /// Applies a group op: removal, a trim of its window (the children untouched)
    /// or a hole (split in two, then truncating the left part).
    private func _applyGroupOp(_ op: GroupOverlapOp) {
        switch op {
        case .delete(let gid):
            remove(id: gid)

        // A group overlapped on ONE side is trimmed like a hand trims it: its WINDOW moves, its children do not
        // (they are in absolute time, the window crops them). Cutting the children here, as it used to, made the
        // overlap destructive — trim group A onto group B, pull A back, and B had a hole where its matter had
        // been. Now B's edge simply waits behind A, and pulling it back gives everything back.
        case .trimStart(let gid, let to, let end):
            guard find(id: gid) != nil else { return }
            updateTrim(id: gid, newStart: to, newDuration: end - to)

        case .trimEnd(let gid, let to, let start):
            guard find(id: gid) != nil else { return }
            updateDuration(id: gid, duration: to - start)

        case .hole(let gid, let ns, let ne, let start, _):
            // Split at ne → the right part [ne, end] left intact, then truncate the
            // left part (its id kept) to [start, ns].
            guard _splitInternal(id: gid, atTime: ne) != nil else {
                // A safety net (split refused: degenerate bounds…): truncate at the hole's left
                // edge rather than leave the overlap unresolved.
                _applyGroupOp(.trimEnd(gid, to: ns, start: start))
                return
            }
            // A looping group's content is the pattern every repeat plays: only its window narrows (M-GRP-08).
            if !(find(id: gid).map(isLoopedGroupPorthole) ?? false) { _cutGroupChildren(groupID: gid, cutLo: ns, cutHi: ne) }
            update(id: gid) { obj in
                obj.duration = ns - start
                obj.fadeOut  = 0
            }
            if let obj = find(id: gid) { syncPosition(obj) }
        }
        isDirty = true
    }

    // ── A top-level item (clip or group) ─────────────────────────────────────────

    /// Brings the fades of a piece that survived an overwrite back inside it.
    ///
    /// A trim shortens the window, and a fade longer than what is left starts the object PART-WAY
    /// DOWN its own curve: `ObjWindowFadePlugin` measures the fade from the edge, so a 2 s fade-out
    /// left on a 0.5 s piece opens it at a quarter of its level. The group path had always done
    /// this (@see `_applyGroupOp`), the clip path never had — and a crossfade, whose whole point is
    /// a fade exactly as long as the shared zone, is what makes an overwrite land on such an edge
    /// as a matter of course rather than by accident.
    ///
    /// `clearFadeOut` is the hole's left-hand piece: its right edge is not a trim, it is the cut
    /// the new object made, so the fade that used to run to the old end has no meaning there. The
    /// mirror of the right-hand piece being born with `fadeIn: 0`.
    ///
    /// Shared with `carveTimeRange`, which shortens windows the same way and had the same hole.
    static func clampFades(_ o: inout SoundObject, clearFadeOut: Bool = false) {
        // Its SHAPE goes with its length: an edge the cut has just opened inherits nothing, and a
        // curve left on a fade of no length would come back out the first time that edge is
        // pulled (@see EditViewModel.freshCutCurve).
        if clearFadeOut { o.fadeOut = 0; o.fadeOutCurve = freshCutCurve }
        o.fadeOut = min(o.fadeOut, max(0, o.duration))
        o.fadeIn  = min(o.fadeIn, max(0, o.duration - o.fadeOut))
    }

    private func _resolveTopLevel(new: SoundObject) {
        // The window an infinite bus stores is hidden: it neither overwrites nor is overwritten.
        guard !new.isInfiniteBus else { return }
        let ns = new.startTime
        let ne = ns + new.duration
        let minDur = Self.shortestRemnant

        struct Trim { let id: UUID; let startTime: Double
                      let duration: Double
                      var holeLeftPiece = false }
        var toDelete: [UUID]           = []
        var toTrim:   [Trim]           = []
        var toAdd:    [SoundObject]    = []
        var groupOps: [GroupOverlapOp] = []

        for ex in items where ex.id != new.id && ex.lane == new.lane && !ex.isInfiniteBus {
            let es = ex.startTime
            let ee = es + ex.duration
            guard ne > es && ns < ee else { continue }
            // A CROSSFADE is not an accident to settle: the common zone is the feature itself
            // (@see EditViewModel+Crossfade). Nothing marks the pair — the geometry does, the two
            // being side by side and each fading right across the zone — so a drop that merely
            // LANDS on this object has no such fades and still overwrites, policy untouched.
            if isCrossfadePair(new, ex) { continue }

            guard ex.isClip else {
                // An overlapped group: the same rules as clips.
                groupOps.append(_groupOp(id: ex.id, es: es, ee: ee, ns: ns, ne: ne, minDur: minDur))
                continue
            }

            if ns <= es && ne >= ee {
                toDelete.append(ex.id)

            } else if ns <= es {
                let d = ee - ne
                if d < minDur { toDelete.append(ex.id) }
                else { toTrim.append(Trim(id: ex.id, startTime: ne, duration: d)) }

            } else if ne >= ee {
                let d = ns - es
                if d < minDur { toDelete.append(ex.id) }
                else { toTrim.append(Trim(id: ex.id, startTime: es, duration: d)) }

            } else {
                let lDur = ns - es
                let rDur = ee - ne
                if lDur >= minDur {
                    toTrim.append(Trim(id: ex.id, startTime: es, duration: lDur,
                                       holeLeftPiece: true))
                } else {
                    toDelete.append(ex.id)
                }
                if rDur >= minDur {
                    // derivedCopy + copiedPlugins: the right-hand piece inherits the sends/chain
                    // gains/consolidated link, and its plugins are CLONED (reusing ex.plugins
                    // duplicated the UUIDs across two objects → a collision in the engine's
                    // _pluginMap, and no link).
                    toAdd.append(ex.derivedCopy(
                        startTime: ne, duration: rDur, lane: ex.lane,
                        fadeIn: 0, fadeOut: ex.fadeOut,
                        // Born on the hole's right-hand face: no fade-in, and no shape behind it
                        // either (@see freshCutCurve). The mirror of `clearFadeOut` on the left.
                        fadeInCurve: Self.freshCutCurve,
                        plugins: copiedPlugins(of: ex),
                        sends: copiedSends(of: ex),
                        // The RIGHT-hand piece: its start is `ne`, the curves rebase on it.
                        automation: ex.automation.shiftedInTime(by: -(ne - es)),
                        markers: ex.markers.shiftedInTime(by: -(ne - es)),
                        araSource: .some(copiedARASource(of: ex)),
                        kind: ex.kind
                    ))
                    toAdd[toAdd.count - 1].takeMatter(of: ex.reading, from: ne - es)
                }
            }
        }

        if !toDelete.isEmpty || !toTrim.isEmpty {
            NSLog("🔴 [overlaps] top-level new=%@ L%d @%.2f→%.2f : supprime %d, rogne %d",
                  new.displayName, new.lane, ns, ne, toDelete.count, toTrim.count)
        }
        for uid in toDelete {
            items.removeAll { $0.id == uid }
            engine?.removeSoundObject(withID: uid.uuidString)
            selectedIDs.remove(uid)
        }
        for t in toTrim {
            guard let i = items.firstIndex(where: { $0.id == t.id }) else { continue }
            // The LEFT edge may have moved: the curves realign on the matter, which has not moved.
            Self.retrim(&items[i], start: t.startTime, duration: t.duration)
            Self.clampFades(&items[i], clearFadeOut: t.holeLeftPiece)
            syncPosition(items[i])
            engine?.updateFade(in: items[i].fadeIn, fadeOut: items[i].fadeOut,
                               forID: items[i].id.uuidString)
        }
        for obj in toAdd {
            items.append(obj)
            syncAdd(obj)
        }
        for op in groupOps { _applyGroupOp(op) }
        isDirty = true
    }

    // ── A child (clip or sub-group) inside a group, at any depth ─────────────────

    private func _resolveChild(id: UUID, child: SoundObject,
                               children: [SoundObject], parent: SoundObject) {
        let ns = child.startTime
        let ne = ns + child.duration
        let minDur = Self.shortestRemnant

        struct Trim { let old: SoundObject; let startTime: Double
                      let duration: Double
                      var holeLeftPiece = false }
        var toDelete: [UUID]           = []
        var toTrim:   [Trim]           = []
        var toAdd:    [SoundObject]    = []
        var groupOps: [GroupOverlapOp] = []

        for ex in children where ex.id != id && ex.lane == child.lane {
            let es = ex.startTime
            let ee = es + ex.duration
            guard ne > es && ns < ee else { continue }
            // The same crossfade guard as at the top level, and for the same reason.
            if isCrossfadePair(child, ex) { continue }

            guard ex.isClip else {
                // An overlapped sibling sub-group: the same rules as clips.
                groupOps.append(_groupOp(id: ex.id, es: es, ee: ee, ns: ns, ne: ne, minDur: minDur))
                continue
            }

            if ns <= es && ne >= ee {
                toDelete.append(ex.id)

            } else if ns <= es {
                let d = ee - ne
                if d < minDur { toDelete.append(ex.id) }
                else { toTrim.append(Trim(old: ex, startTime: ne, duration: d)) }

            } else if ne >= ee {
                let d = ns - es
                if d < minDur { toDelete.append(ex.id) }
                else { toTrim.append(Trim(old: ex, startTime: es, duration: d)) }

            } else {
                let lDur = ns - es
                let rDur = ee - ne
                if lDur >= minDur {
                    toTrim.append(Trim(old: ex, startTime: es, duration: lDur,
                                       holeLeftPiece: true))
                } else {
                    toDelete.append(ex.id)
                }
                if rDur >= minDur {
                    // derivedCopy + copiedPlugins: the same reasons as _resolveTopLevel
                    // (inheriting the attributes + cloning the plugins, no shared UUIDs).
                    toAdd.append(ex.derivedCopy(
                        startTime: ne, duration: rDur, lane: ex.lane,
                        fadeIn: 0, fadeOut: ex.fadeOut,
                        // Born on the hole's right-hand face: no fade-in, and no shape behind it
                        // either (@see freshCutCurve). The mirror of `clearFadeOut` on the left.
                        fadeInCurve: Self.freshCutCurve,
                        plugins: copiedPlugins(of: ex),
                        sends: copiedSends(of: ex),
                        // The RIGHT-hand piece: its start is `ne`, the curves rebase on it.
                        automation: ex.automation.shiftedInTime(by: -(ne - es)),
                        markers: ex.markers.shiftedInTime(by: -(ne - es)),
                        araSource: .some(copiedARASource(of: ex)),
                        kind: ex.kind
                    ))
                    toAdd[toAdd.count - 1].takeMatter(of: ex.reading, from: ne - es)
                }
            }
        }

        // Engine: removals, repositionings and additions of the sibling clips. Folder model:
        // a child = its own track at an ABSOLUTE position → a trim = updatePosition (no
        // remove/re-add, so the plugin instances survive).
        let deleteSet = Set(toDelete)
        for uid in toDelete {
            engine?.removeSoundObject(withID: uid.uuidString)
            selectedIDs.remove(uid)
        }
        for t in toTrim {
            // The piece AS TRIMMED: its curves realigned on the matter, what it reads, its fades — a window that has
            // just shrunk can no longer hold the fade it had (@see `clampFades`).
            var piece = t.old
            Self.retrim(&piece, start: t.startTime, duration: t.duration)
            Self.clampFades(&piece, clearFadeOut: t.holeLeftPiece)
            pushWindow(piece)
            engine?.updateFade(in: piece.fadeIn, fadeOut: piece.fadeOut, forID: piece.id.uuidString)
            // And its SHAPES, which `updateFade` says nothing of: the hole's left-hand piece has
            // just had its fade-out curve cleared, and this path goes through no `syncPosition`.
            pushFadeCurveTree(piece)
            pushAutomation(piece)
        }
        for obj in toAdd {
            engineAddClip(obj)
            engine?.assignObject(obj.id.uuidString, toGroupFolder: parent.id.uuidString)
            syncSends(obj)
            pushAutomation(obj)   // carriers in place → the right-hand piece's curves
            pushFadeCurveTree(obj)   // …and its fade shapes, born with the window plugin
        }

        // Model: a single pass over the parent's CURRENT children (not the snapshot)
        update(id: parent.id) { obj in
            guard case .group(var current, let isExpanded) = obj.kind else { return }
            current.removeAll { deleteSet.contains($0.id) }
            for t in toTrim {
                guard let i = current.firstIndex(where: { $0.id == t.old.id }) else { continue }
                Self.retrim(&current[i], start: t.startTime, duration: t.duration)
                Self.clampFades(&current[i], clearFadeOut: t.holeLeftPiece)
            }
            current.append(contentsOf: toAdd)
            obj.kind = .group(children: current, isExpanded: isExpanded)
        }

        // Sibling sub-groups: removal / truncation / hole (they handle model + engine)
        for op in groupOps { _applyGroupOp(op) }
        isDirty = true
    }
}
