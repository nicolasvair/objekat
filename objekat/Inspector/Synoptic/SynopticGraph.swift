import SwiftUI

// MARK: - The signal graph model (PHASE A — UI only, independent of the engine)
//
// An abstract representation of a clip's/group's plugin chain as a graph combining
// SERIES and PARALLEL, recursively (nesting). This model knows NEITHER `ObjectPlugin`
// NOR the engine: it only drives the signal view on made-up data, for as long as it
// takes to validate the ergonomics. Wiring it to the engine (phase B) will be done
// through a `SoundObject.plugins <-> SynopticNode` adapter.
//
// The invariants the mutations hold:
//  - the trunk (the root) is always a `.series`,
//  - the direct children of a `.parallel` (the 'branches') are always `.series`.
// Those invariants guarantee that an end-of-chain '+' exists everywhere a plugin can
// be added in series.

enum PluginCategory: String, CaseIterable, Codable {
    case eq, dynamics, distortion, space, modulation, utility

    var color: Color {
        switch self {
        case .eq:         return .blue
        case .dynamics:   return .green
        case .distortion: return .orange
        case .space:      return .purple
        case .modulation: return .pink
        case .utility:    return .gray
        }
    }

    var label: String {
        switch self {
        case .eq:         return L("plugins.category.eq")
        case .dynamics:   return L("plugins.category.dynamics")
        case .distortion: return L("plugins.category.distortion")
        case .space:      return L("plugins.category.space")
        case .modulation: return L("plugins.category.modulation")
        case .utility:    return L("plugins.category.utility")
        }
    }
}

struct SynopticPlugin: Identifiable, Equatable {
    let id: UUID
    var name: String
    var category: PluginCategory
    var isEnabled: Bool          // false = bypass
    var vu: Double               // 0...1 — the VU meter's level (made up in phase A)

    // Static information carried over from the chips (see ObjectPlugin), purely for display.
    var isBuiltIn: Bool = false
    var formatLabel: String = ""     // "VST3" / "AU" / "Built-in"
    /// The instance's identity colour (@see ObjectPlugin.color): its on/off, the card's
    /// halo/border and the link badge all derive from it, so that a glance is enough to tie
    /// a card in the signal view to its plugin.
    var color: Color = .gray
    /// True for an instance held by a bin's block (an FX link): the BLOCK carries the link (its frame,
    /// its header's badge), the card shows none of its own.
    var inFXBlock: Bool = false
    /// True while the bin's common on/off is OFF: the card keeps its own on/off state and its
    /// identity colours but is drawn greyed, like any state inherited from a disabled container.
    /// It never touches the plugin's own bypass (`isEnabled`).
    var greyedByBlock: Bool = false
    /// Non-nil = this plugin is a GAIN STAGE (a built-in of the app, docs/plan_synoptic_rework.md §B.0.1):
    /// the card shows that face instead of a plugin's (no power button, no editor), and is laid at that
    /// face's width (@see SynopticLayout.cardWidth).
    var gainStage: SynopticGainStageFace? = nil
    /// The trims around the plugin (dB, 0 = neutral, @see EditViewModel+Trims): a small tag under the
    /// card says them as soon as one of them is not neutral.
    var trimInDb: Float = 0
    var trimOutDb: Float = 0
    /// The compensation after the output trim (the gain match's), said by the same tag.
    var trimCompDb: Float = 0
    /// What is wrong with the card (a shader code that does not work): a sign above it, this text as its help.
    var warning: String? = nil

    init(id: UUID = UUID(), name: String, category: PluginCategory,
         isEnabled: Bool = true, vu: Double = 0,
         isBuiltIn: Bool = false, formatLabel: String = "",
         color: Color = .gray,
         inFXBlock: Bool = false, greyedByBlock: Bool = false,
         gainStage: SynopticGainStageFace? = nil,
         trimInDb: Float = 0, trimOutDb: Float = 0, trimCompDb: Float = 0,
         warning: String? = nil) {
        self.warning = warning
        self.trimInDb = trimInDb
        self.trimOutDb = trimOutDb
        self.trimCompDb = trimCompDb
        self.id = id
        self.name = name
        self.category = category
        self.isEnabled = isEnabled
        self.vu = vu
        self.isBuiltIn = isBuiltIn
        self.formatLabel = formatLabel
        self.color = color
        self.inFXBlock = inFXBlock
        self.greyedByBlock = greyedByBlock
        self.gainStage = gainStage
    }

    /// A generic plugin inserted by a '+' in phase A (in phase B, the '+' will open
    /// the real plugin picker).
    static func placeholder() -> SynopticPlugin {
        SynopticPlugin(name: "FX", category: .utility, isEnabled: true, vu: 0.0)
    }
}

/// The two faces of a gain stage (docs/plan_synoptic_rework.md §B.4): one dB box, or pan · volume · mute.
/// The layout's own word for it: this file knows neither the model nor the engine.
enum SynopticGainStageFace: Equatable, Hashable {
    case gain
    case gainPanMute
}

/// What a `.series` node carries when it IS a bin's block (an FX link): the rounded rectangle drawn
/// round it, and its header card. The series inside is the block's own instances, so
/// every '+' / drop zone / card of it is laid by the ordinary series code.
struct SynopticFXLink: Equatable {
    var blockID: UUID
    var name: String
    var color: Color
    /// Out of the bin, holding its own copy of the chain (and of the output section).
    var isDetached: Bool
    /// The common on/off (the bin's while attached, the block's own while detached).
    var isEnabled: Bool
    /// How many hosts carry the bin (attached or not), for the tooltip.
    var memberCount: Int
    /// FOLDED: the block shows its header and a one-line body ("3 plugins"); the wire runs straight
    /// through (@see SynopticLayout.FXBlockPlacement.isFolded). Fed from `SynopticUIState`.
    var isFolded: Bool = false
    /// The bin's own id (`FXLink.id`), shared by every host that carries it. The fold and the rename
    /// target of `SynopticUIState` are keyed by it (@see stateKey). nil in the demo.
    var linkID: UUID? = nil

    /// The key of this block in `SynopticUIState` (the bin's id, else the block's).
    var stateKey: UUID { linkID ?? blockID }
}

extension SynopticPlugin {
    /// The card of a plugin this machine has not got (M-PLG-12): off, with its reason above it.
    func asAbsent(_ reason: String) -> SynopticPlugin {
        var p = self
        p.isEnabled = false; p.vu = 0; p.warning = reason
        return p
    }
}

extension SynopticNode {
    /// The same tree, the cards of the plugins in `ids` drawn absent.
    func markingAbsent(_ ids: Set<UUID>, reason: String) -> SynopticNode {
        var n = self
        switch kind {
        case .plugin(let p):         if ids.contains(p.id) { n.kind = .plugin(p.asAbsent(reason)) }
        case .series(let kids):      n.kind = .series(kids.map { $0.markingAbsent(ids, reason: reason) })
        case .parallel(let voices):  n.kind = .parallel(voices.map { $0.markingAbsent(ids, reason: reason) })
        }
        return n
    }
}

struct SynopticNode: Identifiable, Equatable {
    let id: UUID
    var kind: Kind
    /// Non-nil when this series is a bin's block (@see SynopticFXLink).
    var fxLink: SynopticFXLink? = nil
    /// Filled in when this node is a BRANCH of a parallel block: the dB gain at the branch's end.
    var voiceGainDb: Float? = nil
    /// The branch's mute (a parallel block): the sound is cut, the gain is kept.
    var voiceMuted: Bool = false
    /// A `.series` node: the channel choices written on its cables, by cable index (the number of cards
    /// before the pick — @see ChannelPicks.picks). Stereo = no entry.
    var cablePicks: [Int: MonoFold] = [:]
    /// The parallel block of the INSTRUMENTS' branches: fed by the cards of the MIDI zone, one wire each (@see InstrumentBranches).
    var isInstrumentBlock = false

    indirect enum Kind: Equatable {
        case plugin(SynopticPlugin)
        case series([SynopticNode])
        case parallel([SynopticNode])
    }

    init(id: UUID = UUID(), kind: Kind) {
        self.id = id
        self.kind = kind
    }

    // Handy constructors
    static func plugin(_ p: SynopticPlugin) -> SynopticNode { .init(kind: .plugin(p)) }
    static func series(_ nodes: [SynopticNode]) -> SynopticNode { .init(kind: .series(nodes)) }
    static func parallel(_ voies: [SynopticNode]) -> SynopticNode { .init(kind: .parallel(voies)) }
}

// MARK: - Made-up demonstration data

extension SynopticNode {
    /// An example combining series + parallel + a nested parallel (2 levels), matching the
    /// approved mock-up: Source → EQ → [ (Comp → [Delay | Reverb]) | (Sat → Drive) ] → Limiter → Out
    static var demo: SynopticNode {
        .series([
            .plugin(.init(name: "EQ", category: .eq, vu: 0.62)),
            .parallel([
                .series([
                    .plugin(.init(name: "Comp", category: .dynamics, vu: 0.7)),
                    .parallel([
                        .series([ .plugin(.init(name: "Delay", category: .modulation, vu: 0.45)) ]),
                        .series([ .plugin(.init(name: "Reverb", category: .space,
                                               isEnabled: false, vu: 0.0)) ])
                    ])
                ]),
                .series([
                    .plugin(.init(name: "Sat", category: .distortion, vu: 0.55)),
                    .plugin(.init(name: "Drive", category: .distortion, vu: 0.4))
                ])
            ]),
            .plugin(.init(name: "Limiter", category: .utility, vu: 0.8))
        ])
    }
}

// MARK: - Sends (docs/plan_sends_rework.md §D.1.A.j)

/// Where a send card hangs on its sender's signal path, as the LAYOUT needs it (the model's
/// `SendPosition` without the model: this file knows neither `SoundObject` nor `ObjectPlugin`).
/// `chain(i)`: before the top-level entry `i` of the trunk (`i == count` = after the last one, still
/// before the OUT gain).
enum SynopticSendSlot: Equatable, Hashable {
    case input
    case chain(Int)
    case end
}

extension SynopticSendSlot {
    /// The slot a send takes at the trunk's insert point `index`, the trunk holding `count` top-level
    /// entries (docs/plan_synoptic_rework.md §B.6): the head "+" ≡ `.input`, the tail "+" ≡ `.end`,
    /// the "+" between entries `index − 1` and `index` ≡ `.chain(index)`. An EMPTY trunk has one "+",
    /// both head and tail: it is `.input` (the two sound the same with nothing between them).
    static func forTrunkInsert(index: Int, count: Int) -> SynopticSendSlot {
        if index <= 0 { return .input }
        if index >= count { return .end }
        return .chain(index)
    }
}

/// One send in the signal view. At the foot of an object = a departure towards an aux (`id` = the
/// aux), drawn as a CARD beside the trunk; at the head of an aux = a received send (`id` = the
/// sending object), drawn as a row of the bus head.
struct SynopticSend: Identifiable, Equatable {
    let id: UUID
    let name: String
    /// The user's intent (the toggle) — independent of the level, which may stay at -∞.
    let enabled: Bool
    let levelDb: Float
    /// An automation CURVE drives this level: the static setting is no longer heard.
    var isAutomated: Bool = false
    /// Why the bridge refuses (or would refuse) this send — the text of a tooltip; the card is greyed.
    /// nil = the send is accepted.
    var refusal: String? = nil
    /// Where the card hangs (outgoing sends only; a received row ignores it).
    var slot: SynopticSendSlot = .end
    /// The volume and the pan of the object act on it (outgoing sends).
    var followsMix: Bool = true
    /// The plugins ON this send (INC 3), in processing order: the rows of its box, above the send's
    /// own line. For a received row only their presence matters (a small mark).
    var plugins: [SynopticSendPlugin] = []
}

/// One plugin of a send's mini-chain, as the box draws it: a CARD like any plugin of the chain (the
/// same `SynopticCardView`), laid at the box's width. Never linked (a send's plugin carries no link), so
/// the card has no link badge.
struct SynopticSendPlugin: Identifiable, Equatable {
    let id: UUID
    let name: String
    var enabled: Bool = true
    /// The plugin's identity colour (@see ObjectPlugin.color): the card's halo and its on/off. Grey until
    /// the binding feeds it.
    var color: Color = .gray
    /// Non-nil = this plugin is a GAIN STAGE (@see SynopticPlugin.gainStage): its card takes that face.
    var gainStage: SynopticGainStageFace? = nil
}
