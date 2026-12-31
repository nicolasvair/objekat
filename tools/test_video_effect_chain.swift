// The image effect chain as a tree (@see objekat/Video/VideoEffectChain.swift): the sound's series /
// parallel operations, on `VideoEffect` — insert, remove, move (one or several, in and out of a branch),
// copy, branch from a '+' or a card, remove / weigh / mute a branch, fold a block left with one branch,
// keep an empty branch, refuse a block dropped inside itself. Plus the old flat file still decoding, and
// a parameter's automation curve read at the owner's time (@see VideoEffectCurve).
//
// From `tools/`:
//
//     swiftc -parse-as-library \
//         ../objekat/Shared/VideoShader.swift ../objekat/Shared/VideoCurves.swift ../objekat/Shared/TempoMap.swift ../objekat/Shared/VideoTimeMap.swift ../objekat/Shared/VideoTransform.swift ../objekat/Shared/WaveformShaping.swift ../objekat/SoundObject/DrawnGain.swift \
//         ../objekat/SoundObject/FadeCurve.swift ../objekat/SoundObject/SpeedWarp.swift \
//         ../objekat/SoundObject/Automation.swift ../objekat/SoundObject/AutomationCurveMath.swift \
//         ../objekat/SoundObject/AutomationCurveShape.swift ../objekat/Shared/SeriesLocation.swift \
//         ../objekat/Inspector/Synoptic/SynopticBranchRun.swift ../objekat/Video/VideoEffectChain.swift \
//         shim_send_range.swift test_video_effect_chain.swift -o /tmp/vec && /tmp/vec
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

var fails: [String] = []
var count = 0
func check(_ ok: Bool, _ what: String) {
    count += 1
    if !ok { fails.append(what); print("FAIL  \(what)") }
}

typealias C = VideoEffectChain
func fx(_ k: VideoEffect.Kind = .glitch) -> VideoEffect { VideoEffect(kind: k) }
func ids(_ s: [VideoEffect]) -> [UUID] { s.map(\.id) }

@main
struct Main {
    static func main() {
        let a = fx(.glitch), b = fx(.blur), c = fx(.color), d = fx(.grain)
        let chain = [a, b, c]

        // Insert, clamp.
        check(ids(C.inserting(d, into: .root, at: 1, in: chain)) == [a.id, d.id, b.id, c.id], "insert at 1")
        check(ids(C.inserting(d, into: .root, at: 99, in: chain)) == [a.id, b.id, c.id, d.id], "insert clamped")

        // Move within the trunk: the index is the drawn one.
        check(C.moving([a.id], to: .root, at: 3, in: chain).map(ids) == [b.id, c.id, a.id], "move a to the end")
        check(C.moving([c.id], to: .root, at: 0, in: chain).map(ids) == [c.id, a.id, b.id], "move c to the head")
        check(C.moving([a.id], to: .root, at: 1, in: chain) == nil, "same place = no move")
        check(C.moving([a.id], to: .root, at: 0, in: chain) == nil, "same place (before itself)")
        check(C.moving([a.id, b.id], to: .root, at: 3, in: chain).map(ids) == [c.id, a.id, b.id], "move a run")
        check(C.moving([UUID()], to: .root, at: 0, in: chain) == nil, "unknown entry")

        // Branch from a card: a 2-branch block, the card and an empty branch.
        let br = C.branching(run: [b.id], at: .root, insertIndex: 0, in: chain)!
        check(br.count == 3 && br[1].isContainer, "card branch → block in place")
        let block = br[1]
        check(block.rack!.voices.count == 2 && ids(block.rack!.voices[0]) == [b.id] && block.rack!.voices[1].isEmpty,
              "block = [b] | []")
        check(block.rack!.wetDb == [0, 0], "gains 0 dB")

        // Branch of a run, from a '+' with a selection.
        let els = C.branchRunElements(chain, selection: [a.id, b.id])
        let run = SynopticBranchRun.forPlus(at: 0, in: els)
        check(run == [a.id, b.id], "run of the selection")
        let br2 = C.branching(run: run, at: .root, insertIndex: 0, in: chain)!
        check(br2.count == 2 && ids(br2[0].rack!.voices[0]) == [a.id, b.id], "run becomes one branch")
        check(C.branching(run: [a.id, c.id], at: .root, insertIndex: 0, in: chain) == nil, "non-consecutive run refused")
        let empty = C.branching(run: [], at: .root, insertIndex: 1, in: [])!
        check(empty.count == 1 && empty[0].rack!.voices.allSatisfy { $0.isEmpty }, "empty series → two empty branches")

        // One more branch on a block.
        let br3 = C.branchingEmpty(block.id, in: br)
        check(C.find(block.id, in: br3)!.rack!.voices.count == 3, "block → 3 branches")
        check(C.find(block.id, in: br3)!.rack!.wetDb?.count == 3, "gains padded")

        // Insert into a branch, locate.
        let v1: SeriesLocation = .voice(blockID: block.id, voiceIndex: 1)
        let br4 = C.inserting(d, into: v1, at: 0, in: br)
        check(C.seriesEntries(v1, in: br4).map(ids) == [d.id], "insert into the empty branch")
        check(C.locate(d.id, in: br4)! == (v1, 0), "locate in a branch")
        check(C.locate(c.id, in: br4)! == (.root, 2), "locate in the trunk")

        // Move out of a branch into the trunk: the block keeps its (now empty) branch.
        let out = C.moving([d.id], to: .root, at: 0, in: br4)!
        check(ids(out).first == d.id && C.find(block.id, in: out)!.rack!.voices.count == 2, "move out keeps the branch")
        // Move into a branch.
        let into = C.moving([a.id], to: v1, at: 0, in: br)!
        check(C.seriesEntries(v1, in: into).map(ids) == [a.id] && ids(into).first == block.id, "move into a branch")
        // A block never goes inside itself.
        check(C.moving([block.id], to: v1, at: 0, in: br) == nil, "block into itself refused")

        // Remove a branch: under 2 → folded back in place.
        let fold = C.removingVoice(block.id, 1, in: br)
        check(ids(fold) == [a.id, b.id, c.id], "fold back on removing a branch")
        let fold2 = C.removingVoice(block.id, 0, in: br)
        check(ids(fold2) == [a.id, c.id], "removing the full branch leaves the empty one's (nothing)")

        // Removing a card keeps the emptied branch.
        let rm = C.removing([b.id], from: br)
        check(C.find(block.id, in: rm)!.rack!.voices.count == 2, "emptied branch kept")
        // Removing the block goes whole.
        check(ids(C.removing([block.id], from: br)) == [a.id, c.id], "block removed whole")

        // Gains and mutes.
        let g = C.settingVoiceGain(block.id, 1, -6, in: br)
        check(C.find(block.id, in: g)!.rack!.wetDb == [0, -6], "voice gain")
        let m = C.settingVoiceMute(block.id, 0, true, in: br)
        check(C.find(block.id, in: m)!.rack!.voiceMutes == [true, false], "voice mute padded")

        // Copy: fresh ids, all the way down.
        let cp = C.copying([block.id], to: .root, at: 0, in: br)!
        check(cp.chain.count == 4 && cp.copyIDs.count == 1 && cp.copyIDs[0] != block.id, "copy a block")
        let copied = C.find(cp.copyIDs[0], in: cp.chain)!
        check(copied.rack!.voices[0][0].id != b.id && copied.rack!.voices[0][0].kind == .blur, "copy renews inner ids")

        // Simplify: a 1-branch block (hand-made) folds back.
        var bad = VideoEffect.rackCarrier(voices: [[a]])
        bad.rack!.wetDb = nil
        check(ids(C.simplified([bad, c])) == [a.id, c.id], "1-branch block folded")

        // Leaves, activity.
        check(ids(VideoEffect.leaves(br)) == [a.id, b.id, c.id], "leaves depth first")
        var off = a; off.isEnabled = false
        check(!off.isActive && a.isActive && !block.isActive, "activity")
        check(!fx(.color).isActive, "neutral colour does nothing")
        var col = fx(.color); col.values["saturation"] = 0
        check(col.isActive, "colour desaturated is active")

        // Codable: an old flat file (format 44) decodes; a tree round-trips.
        let old = #"[{"id":"\#(a.id.uuidString)","kind":"glitch","isEnabled":true,"values":{"amount":0.7}}]"#
        let dec = try? JSONDecoder().decode([VideoEffect].self, from: Data(old.utf8))
        check(dec?.count == 1 && dec?[0].rack == nil && dec?[0].value("amount") == 0.7, "flat format 44 decodes")
        let enc = try! JSONEncoder().encode(br)
        check((try? JSONDecoder().decode([VideoEffect].self, from: enc)) == br, "tree round-trips")

        // Params: every kind has keys with labels under its own name.
        for k in VideoEffect.Kind.allCases where k != .shader {   // its code declares them
            check(!k.params.isEmpty && k.params.allSatisfy { $0.labelKey.hasPrefix("video.fx.\(k.rawValue).") },
                  "params of \(k)")
        }

        // Automation: a curve read at the owner's local time, clamped 0…1, nothing without points.
        var blur = fx(.blur); blur.values["amount"] = 0.2
        let curve = VideoEffectCurve(effectID: blur.id, key: "amount",
                                     points: [AutomationPoint(t: 1, v: 0), AutomationPoint(t: 3, v: 1)])
        let tree = [VideoEffect.rackCarrier(voices: [[blur], []])]
        func amount(_ c: [VideoEffect]) -> Double { VideoEffect.leaves(c)[0].value("amount") }
        check(amount(VideoEffectCurve.resolving(tree, [curve], at: 0)) == 0, "before the first point: its value")
        check(abs(amount(VideoEffectCurve.resolving(tree, [curve], at: 2)) - 0.5) < 1e-6, "midway: 0.5 (inside a branch)")
        check(amount(VideoEffectCurve.resolving(tree, [curve], at: 9)) == 1, "after the last point: its value")
        check(amount(VideoEffectCurve.resolving(tree, [VideoEffectCurve(effectID: blur.id, key: "amount", points: [])],
                                                at: 2)) == 0.2, "no point: the setting rules")
        check(VideoEffectCurve.resolving(tree, [], at: 2) == tree, "no curve: the chain untouched")

        print(fails.isEmpty ? "ALL PASS (\(count))" : "\(fails.count)/\(count) FAILED")
        exit(fails.isEmpty ? 0 : 1)
    }
}
