import Foundation

// Taking a send card somewhere (INC 2, step 2.10, docs/plan_sends_rework.md §D.1.A.j): the PURE half.
//
// A send is moved by dragging its card. Where it can be let go is decided here, once, for every door
// that reads a drag (the signal view's cables / cards / slots, the timeline, a stem's strip): the cursor,
// the band and the drop itself all read the same answer, so what the hand is told and what happens
// cannot drift apart (the plugin drags work the same way, @see EditViewModel.pluginDropOutcome).
//
// No modifier: one send per (object, aux), so there is no copy.

/// What a send card is dragged on, as the resolver needs to know it.
enum SendDropAim: Equatable {
    /// An insert point of the TRUNK (the root series), or the card standing just after it: the send is
    /// taken before the top-level entry `index` (markers do not count).
    case trunk(index: Int)
    /// One of the three fixed slots: `.input`, `.preFader`, `.postFader`.
    case slot(SynopticSendSlot)
    /// A branch of a parallel block (a send is never taken inside one).
    case parallelBranch
    /// An FX link's block (a send is never taken inside a bin).
    case fxBlock
    /// Another send's box — its plugins' rows, its "+", its line (INC 3): a box takes plugins, not sends.
    case sendBox
    /// Anything that is not the sender's own signal view: another object, a stem's strip, the timeline,
    /// an aux's bus head, the Main (an aux, a stem and the Main do not send).
    case elsewhere
}

/// The line the band at the bottom of the timeline says while a send card is dragged (`PluginDropHint`).
enum SendDropBanner: Hashable {
    case takenHere, takenAtInput, takenBeforeFader, takenAfterFader
    case refusedParallel, refusedFXLink, refusedElsewhere, refusedSendBox

    var isRefusal: Bool {
        switch self {
        case .refusedParallel, .refusedFXLink, .refusedElsewhere, .refusedSendBox: return true
        default: return false
        }
    }

    /// The catalogue key of the line.
    var titleKey: String {
        switch self {
        case .takenHere:         return "hud.sendDrop.here"
        case .takenAtInput:      return "hud.sendDrop.input"
        case .takenBeforeFader:  return "hud.sendDrop.preFader"
        case .takenAfterFader:   return "hud.sendDrop.postFader"
        case .refusedParallel:   return "hud.sendDrop.noParallel"
        case .refusedFXLink:     return "hud.sendDrop.noFXLink"
        case .refusedElsewhere:  return "hud.sendDrop.stays"
        case .refusedSendBox:    return "hud.sendDrop.noSendBox"
        }
    }
}

/// What a release at an aim does.
enum SendDropDecision: Equatable {
    /// The send is taken at this slot.
    case move(SynopticSendSlot, SendDropBanner)
    case refuse(SendDropBanner)

    var banner: SendDropBanner {
        switch self {
        case .move(_, let b), .refuse(let b): return b
        }
    }
    var isRefusal: Bool { if case .refuse = self { return true } else { return false } }
}

enum SendDrop {
    /// The one table (the plan's A.j): trunk insert point -> `chain(i)`; a fixed slot -> that slot; a
    /// parallel branch / an FX link / another place -> refused, each with its own line.
    static func decide(_ aim: SendDropAim) -> SendDropDecision {
        switch aim {
        case .trunk(let index):
            return .move(.chain(max(0, index)), .takenHere)
        case .slot(let slot):
            switch slot {
            case .input:      return .move(.input, .takenAtInput)
            case .preFader:   return .move(.preFader, .takenBeforeFader)
            case .postFader:  return .move(.postFader, .takenAfterFader)
            case .chain(let i): return .move(.chain(max(0, i)), .takenHere)
            }
        case .parallelBranch: return .refuse(.refusedParallel)
        case .fxBlock:        return .refuse(.refusedFXLink)
        case .sendBox:        return .refuse(.refusedSendBox)
        case .elsewhere:      return .refuse(.refusedElsewhere)
        }
    }

    /// The same table, knowing the trunk holds `trunkCount` top-level entries (signal view rework, §B.6):
    /// the trunk's HEAD insert point is the input slot and its TAIL the pre-fader one (the '+' carry the
    /// same slots, @see SynopticSendSlot.forTrunkInsert), so a send let go there reads as taken at the
    /// input / before the fader. Everything else is `decide(_:)`.
    static func decide(_ aim: SendDropAim, trunkCount: Int) -> SendDropDecision {
        if case .trunk(let index) = aim {
            switch SynopticSendSlot.forTrunkInsert(index: index, count: trunkCount) {
            case .input:    return decide(.slot(.input))
            case .preFader: return decide(.slot(.preFader))
            default:        break
            }
        }
        return decide(aim)
    }
}

// A PLUGIN that cannot go where the hand holds it. The refusal is the resolver's business
// (@see EditViewModel.pluginDropOutcome, whose reasons are English, for the API); what the hand is TOLD is here,
// pure: one line per reason. Shown by the orange line of the band while the card is held.
enum PluginDropRefusal {
    static let keys: [String: String] = [
        "send_chain_leaves_only": "hud.pluginDrop.send.leavesOnly",
        "chainFull": "hud.pluginDrop.send.full",
        "an instrument only goes to an object's instrument slot": "hud.pluginDrop.refused.instrumentPlace",
        "the target has no instrument slot": "hud.pluginDrop.refused.instrumentPlace",
        "an audio input takes no instrument": "hud.pluginDrop.refused.audioInput",
        "the instrument slot takes an instrument": "hud.pluginDrop.refused.notInstrument",
        "an FX link does not go on an input": "hud.pluginDrop.refused.linkOnInput",
        "a block travels alone": "hud.pluginDrop.refused.linkAlone",
        "a bin does not hold a bin": "hud.pluginDrop.refused.linkInLink",
        "this host already holds the FX link": "hud.pluginDrop.refused.linkAlready",
        "the target already holds this FX link": "hud.pluginDrop.refused.linkAlready",
        "an FX link's plugin does not move to a send (⌥ copies it)": "hud.pluginDrop.refused.linkedToSend",
        "an FX link's plugin does not move to another host (⌥ copies it)": "hud.pluginDrop.refused.linkedToHost",
        "a drag cannot mix an FX link's plugins with plain ones": "hud.pluginDrop.refused.mixed",
        "the plugins belong to different FX links": "hud.pluginDrop.refused.mixed",
        "a plugin does not move from one FX link to another": "hud.pluginDrop.refused.linkToLink",
        "a linked plugin, or one already in a block, cannot join an FX link": "hud.pluginDrop.refused.linkedIntoLink",
        "an input's chain does not change during a recording": "hud.pluginDrop.refused.recording",
        "this strip takes no drop now": "hud.pluginDrop.refused.recording",
        "this input is not on the card now": "hud.pluginDrop.refused.inputMissing",
        "this MIDI input is not here now": "hud.pluginDrop.refused.inputMissing",
        "an image effect stays on its object": "hud.pluginDrop.refused.image",
    ]
    /// Nothing to explain: the card is back where it came from, over no place at all, or what was being dragged
    /// is gone. The cursor alone says so.
    static let silent: Set<String> = [
        "dropped on itself", "source and target are the same object", "source and target are the same host",
        "no such place in the chain", "no object under the cursor", "unknown target host", "unknown source host",
        "unknown plugin", "unknown block at the drop site", "the FX link is no longer in the registry",
    ]

    /// The catalogue key of the line for a refusal, or the reason itself when it is already a sentence for the
    /// eye (the rule on instruments and groups); nil = no line.
    static func titleKey(reason: String) -> String? {
        silent.contains(reason) ? nil : keys[reason] ?? reason
    }
}

/// A send card in the hand: the sender (so that a drop on another object is refused) and the aux (the
/// send is one per pair). JSON under `public.plain-text` like the plugin payload; it does not decode as
/// a `PluginDragPayload`, so the doors that take plugins ignore it by themselves.
nonisolated struct SendDragPayload: Codable, Equatable {
    let sendSender: UUID
    let sendAux: UUID
}
